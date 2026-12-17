-- /bin/sh.lua
-- The shell: a prompt on the screen that runs commands found in $PATH.
--
-- Command lines are split into words much like bash does:
--   'single quotes'   everything inside is literal
--   "double quotes"   spaces are kept; $VAR is still expanded
--   \x                the next character is literal (outside single quotes)
--   $NAME ${NAME} $?  shell variables ($? is the last exit status)
--   ~  ~/path         at the start of a word: $HOME
--
-- Output redirection works like bash's: "command > FILE" writes what the
-- command prints to FILE (emptying it first), ">> FILE" adds to the end.
-- Lua-OS has one output stream, so error messages go to the file as well.
--
-- Job control works like bash's:
--   command &         runs it in the background: "[1] 5" (job number, PID)
--   Ctrl+Z            stops the foreground command
--   jobs [-lp]        lists background and stopped jobs
--   fg [%N], bg [%N]  continue a job in the foreground or background
--   kill [-9|-STOP|-CONT|-INT] %N|PID   ends (or stops, continues) a job
-- A background job that reads the keyboard (or takes the full screen) stops
-- until it is brought to the foreground, like SIGTTIN on Linux.
--
-- Commands are files in the folders listed in $PATH (just /bin for now),
-- named <command>.lua. Most build one with /lib/command.lua (flags,
-- --help and errors for free) and return it; the shell calls
-- cmd:execute(args, shell). A file may also return a plain
-- function(args, shell). Commands load fresh each run, so an edited command
-- works without restarting the computer.
--
-- What a command gets as `shell`:
--   shell.print(...)        write a line on the screen
--   shell.printSpans(spans) write one line in colours: {{"text", color}, ...}
--   shell.colors            colours to use: green, red, yellow, blue, gray, white
--   shell.env               variables: HOME, PATH, PWD, OLDPWD, USER, HOSTNAME, ...
--   shell.cwd               the current folder (same as env.PWD)
--   shell.resolve(path)     turn a path into an absolute one
--   shell.setCwd(path)      change folder; updates PWD and OLDPWD
--   shell.width             the screen width in characters
--   shell.isatty()          false when the output goes to a file (> or >>)
--   shell.tick()            wait one tick; false if Ctrl+C was pressed
--   shell.sleep(seconds)    wait; false if Ctrl+C was pressed
--   shell.readLine()        a line the user typed (and pressed Enter on), or
--                           nil if none is waiting; nil, true after Ctrl+D on
--                           an empty line (end of input). Doesn't wait: call
--                           it between shell.tick()s. Until a command first
--                           calls it, typing while it runs is kept for the
--                           next prompt instead.
--   shell.fullscreen()      take the whole screen, like a terminal's
--                           alternate screen; returns the screen (setText,
--                           fill, getSize, flush)
--   shell.readEvent()       full screen: wait for the next screen event,
--                           {name, ...}; every key comes raw, Ctrl+C too
--   shell.eventsWaiting()   full screen: how many events are queued
--   shell.exitFullscreen()  give the screen back; the shell's output returns
--
-- Waiting commands: a command that takes time (ogg123, sleep) calls
-- shell.tick() or shell.sleep() in a loop. The screen keeps updating while
-- it waits. Ctrl+C works like SIGINT on Linux: tick() returns false, and the
-- command should clean up and return 130 (command.INTERRUPTED).

local log = require("log")

local insert, remove, concat = table.insert, table.remove, table.concat

-- Key codes from OnKeyDown (Windows virtual-key codes).
local KEY_BACKSPACE, KEY_TAB, KEY_ENTER, KEY_UP, KEY_DOWN = 8, 9, 13, 38, 40
local KEY_PAGEUP, KEY_PAGEDOWN, KEY_END, KEY_HOME = 33, 34, 35, 36
-- The modifiers argument of a key event is a bit field: 1 left mouse,
-- 2 right mouse, 4 Ctrl, 8 Shift, 16 Alt, 32 Cmd.
local MOD_CTRL, MOD_SHIFT = 4, 8
local KEY_C, KEY_D, KEY_Z = 67, 68, 90

--- True if `bit` is set in a key event's modifiers.
local function held(modifiers, bit)
    return math.floor((tonumber(modifiers) or 0) / bit) % 2 == 1
end

local function shiftHeld(modifiers)
    return held(modifiers, MOD_SHIFT)
end
-- Colours, roughly a terminal's ANSI palette. blue is Arch's.
local COLORS = {
    white = {1, 1, 1, 1},
    gray = {0.6, 0.6, 0.6, 1},
    green = {0.3, 0.85, 0.3, 1},
    red = {0.95, 0.3, 0.3, 1},
    yellow = {0.95, 0.85, 0.3, 1},
    blue = {0.09, 0.58, 0.82, 1}
}
local FG, BG = COLORS.white, {0, 0, 0, 1}

-- How each status from log.status() is shown, like systemd at boot.
local STATUS_TAGS = {
    OK = {"  OK  ", COLORS.green},
    FAILED = {"FAILED", COLORS.red},
    WARN = {" WARN ", COLORS.yellow}
}
local MAX_LINES = 1000 -- scrollback kept in memory
local MAX_HISTORY = 100 -- command lines kept for Up/Down

--- Splits a command line into words, expanding variables and ~.
---@param line string
---@param vars table shell variables
---@return string[]
local function splitWords(line, vars)
    local words = {}
    local word, inWord, quoted = {}, false, false
    local i, n = 1, #line

    -- Expands the variable whose "$" is at position i. Returns its value
    -- and how many characters it used.
    local function expand()
        local name, len
        local c = line:sub(i + 1, i + 1)
        if c == "{" then
            local close = line:find("}", i + 2, true)
            if close then
                name, len = line:sub(i + 2, close - 1), close - i + 1
            end
        elseif c == "?" then
            name, len = "?", 2
        else
            name = line:match("^[%a_][%w_]*", i + 1)
            len = name and #name + 1
        end
        if not name then
            return "$", 1
        end
        return tostring(vars[name] or ""), len
    end

    local function finish()
        -- Like bash, an unquoted word that expands to nothing disappears.
        if inWord then
            local text = concat(word)
            if text ~= "" or quoted then
                insert(words, text)
            end
        end
        word, inWord, quoted = {}, false, false
    end

    while i <= n do
        local c = line:sub(i, i)
        if c == "'" then
            local close = line:find("'", i + 1, true) or n + 1
            insert(word, line:sub(i + 1, close - 1))
            inWord, quoted = true, true
            i = close + 1
        elseif c == '"' then
            inWord, quoted = true, true
            i = i + 1
            while i <= n and line:sub(i, i) ~= '"' do
                local d = line:sub(i, i)
                if d == "\\" and line:sub(i + 1, i + 1):match('[%$"\\]') then
                    insert(word, line:sub(i + 1, i + 1))
                    i = i + 2
                elseif d == "$" then
                    local value, len = expand()
                    insert(word, value)
                    i = i + len
                else
                    insert(word, d)
                    i = i + 1
                end
            end
            i = i + 1
        elseif c == "\\" then
            insert(word, line:sub(i + 1, i + 1))
            inWord, quoted = true, true
            i = i + 2
        elseif c == "$" then
            local value, len = expand()
            insert(word, value)
            inWord = true
            i = i + len
        elseif c:match("%s") then
            finish()
            i = i + 1
        elseif c == "~" and not inWord and (i == n or line:sub(i + 1, i + 1):match("[/%s]")) then
            insert(word, vars.HOME or "~")
            inWord = true
            i = i + 1
        else
            insert(word, c)
            inWord = true
            i = i + 1
        end
    end
    finish()
    return words
end

--- Takes the output redirections (> FILE and >> FILE) out of a command line,
--- as bash does before splitting it into words. A quoted or escaped > is
--- left alone. Returns the rest of the line and the redirections
--- {{append = bool, target = text}}, or nil and a syntax error.
local function takeRedirects(line)
    local rest, redirects = {}, {}
    local i, n = 1, #line
    local quote = nil
    while i <= n do
        local c = line:sub(i, i)
        if quote then
            insert(rest, c)
            if c == quote then
                quote = nil
            elseif c == "\\" and quote == '"' and i < n then
                insert(rest, line:sub(i + 1, i + 1))
                i = i + 1
            end
            i = i + 1
        elseif c == "\\" then
            insert(rest, line:sub(i, i + 1))
            i = i + 2
        elseif c == "'" or c == '"' then
            quote = c
            insert(rest, c)
            i = i + 1
        elseif c == ">" then
            local append = line:sub(i + 1, i + 1) == ">"
            i = i + (append and 2 or 1)
            while i <= n and line:sub(i, i):match("%s") do
                i = i + 1
            end
            -- The target is one word; quotes are allowed in it.
            local start, q = i, nil
            while i <= n do
                local d = line:sub(i, i)
                if q then
                    if d == q then
                        q = nil
                    elseif d == "\\" and q == '"' then
                        i = i + 1
                    end
                elseif d == "'" or d == '"' then
                    q = d
                elseif d == "\\" then
                    i = i + 1
                elseif d:match("[%s<>&|;]") then
                    break
                end
                i = i + 1
            end
            local target = line:sub(start, i - 1)
            if target == "" then
                local token = line:sub(i, i)
                return nil, "syntax error near unexpected token `" .. (token == "" and "newline" or token) .. "'"
            end
            insert(redirects, {append = append, target = target})
            insert(rest, " ")
        else
            insert(rest, c)
            i = i + 1
        end
    end
    return concat(rest), redirects
end

--- Where a redirected command's output goes: a file. print() and
--- printSpans() write lines to it (colours dropped); close() finishes it.
local function fileSink(f)
    local sink = {}
    function sink.print(...)
        local parts = {}
        for i = 1, select("#", ...) do
            parts[i] = tostring((select(i, ...)))
        end
        f:write(concat(parts, " ") .. "\n")
    end
    function sink.printSpans(spans)
        local parts = {}
        for i, span in ipairs(spans) do
            parts[i] = tostring(span[1])
        end
        f:write(concat(parts) .. "\n")
    end
    function sink.close()
        pcall(f.close, f)
    end
    return sink
end

--- Resolves "." and ".." in an absolute path.
local function normalize(path)
    local parts = {}
    for part in path:gmatch("[^/]+") do
        if part == ".." then
            remove(parts)
        elseif part ~= "." then
            insert(parts, part)
        end
    end
    return "/" .. concat(parts, "/")
end

--- Reads a whole (small) file, or returns nil.
local function readFile(path)
    if not filesystem.isFile(path) then
        return nil
    end
    local ok, text = pcall(function()
        local f = filesystem.open(path, "r")
        local data = f:read(65536)
        f:close()
        return data
    end)
    return ok and text or nil
end

--- The host name (see lib/hostname.lua). `hostname NAME` can change it.
local function hostname()
    return require("network"):hostname()
end

return function(process)
    local gpuLib = require("gpu")
    -- Wait for a GPU with a screen (a Screen Driver card or a networked
    -- screen). The main loop looks for new hardware every second.
    local has_screen, gpu = gpuLib:add_lessor(process)
    if not has_screen then
        log.status("WARN", "sh", "No GPU with a screen yet; waiting for one")
        repeat
            coroutine.yield()
            has_screen, gpu = gpuLib:add_lessor(process)
        until has_screen
    end
    local width, height = gpu:getSize()

    local lines = {} -- output so far: each line is a list of {text, color}, cut to the screen width
    local input = "" -- the line being typed
    local history, history_pos = {}, nil
    local dirty = true -- the screen needs redrawing
    local scroll = 0 -- how many lines the view is scrolled up from the bottom
    local last_tab = false -- the last key was Tab (a second Tab lists the matches)
    local raw = nil -- events for a full-screen program, or nil when the shell has the screen
    -- Job control, like bash's. Every command runs as a job: a coroutine
    -- the shell resumes once per tick. The foreground job gets the keyboard;
    -- the shell waits for it (as bash waits for a child) before showing the
    -- prompt again. Jobs started with & or stopped with Ctrl+Z are kept in
    -- `jobs` by job number.
    --   job: {id, pid, name, line, co, api, state = Running|Stopped|Done,
    --         reason (why stopped), status, interrupted, killed, reading}
    local fg = nil -- the foreground job
    local jobs = {} -- [job number] = job, for background and stopped jobs
    local recent = {} -- job numbers, most recently started or stopped last (%+ and %-)
    local notes = {} -- job status lines to print before the next prompt
    local stdin = {} -- lines typed for the foreground job, oldest first
    local stdin_eof = false -- Ctrl+D was pressed on an empty line
    local refresh, handleEvent -- defined further down
    local addJob, newJob, waitForeground -- the job functions below
    local openRedirect -- for > and >>, below

    local shell = {
        width = width,
        colors = COLORS,
        env = {
            HOME = "/root",
            PATH = "/bin",
            USER = "root",
            HOSTNAME = hostname(),
            SHELL = "/bin/sh",
            ["?"] = 0
        }
    }
    shell.env.PWD = shell.env.HOME
    shell.cwd = shell.env.PWD

    --- The prompt, like Arch's default: [user@host folder]# for root.
    local function prompt()
        local env = shell.env
        local folder
        if env.PWD == env.HOME then
            folder = "~"
        elseif env.PWD == "/" then
            folder = "/"
        else
            folder = env.PWD:match("([^/]+)$")
        end
        local sign = env.USER == "root" and "#" or "$"
        return "[" .. env.USER .. "@" .. hostname() .. " " .. folder .. "]" .. sign .. " "
    end

    --- Cuts a line of coloured spans into screen-wide lines and adds them to `into`.
    local function wrap(spans, into)
        local line, used = {}, 0
        for _, span in ipairs(spans) do
            local text, color = tostring(span[1]), span[2] or FG
            if text:find("\t", 1, true) then
                -- A tab moves to the next multiple of 8 columns, as in a terminal.
                local expanded, col = {}, used
                for piece, tab in text:gmatch("([^\t]*)(\t?)") do
                    insert(expanded, piece)
                    col = col + #piece
                    if tab ~= "" then
                        local n = 8 - col % 8
                        insert(expanded, (" "):rep(n))
                        col = col + n
                    end
                end
                text = concat(expanded)
            end
            while text ~= "" do
                if used == width then
                    insert(into, line)
                    line, used = {}, 0
                end
                local piece = text:sub(1, width - used)
                insert(line, {piece, color})
                used = used + #piece
                text = text:sub(#piece + 1)
            end
        end
        insert(into, line)
        return into
    end

    local function trimScrollback()
        while #lines > MAX_LINES do
            remove(lines, 1)
        end
        scroll = 0 -- new output jumps back to the bottom, like the Linux console
        dirty = true
    end

    function shell.printSpans(spans)
        wrap(spans, lines)
        trimScrollback()
    end

    function shell.print(...)
        local parts = {}
        for i = 1, select("#", ...) do
            parts[i] = tostring((select(i, ...)))
        end
        for line in (concat(parts, " ") .. "\n"):gmatch("(.-)\n") do
            wrap({{line, FG}}, lines)
        end
        trimScrollback()
    end

    --- Shows status lines from log.status(), e.g. "[  OK  ] Found Network Card 1".
    local function printStatuses()
        for _, status in ipairs(log.takeStatuses()) do
            local name = status.state == "WELCOME" and status.text:match("^Welcome to (.-)!$")
            if name then
                -- systemd's greeting, with the name in the distribution's colour.
                shell.printSpans({{"Welcome to ", FG}, {name, COLORS.blue}, {"!", FG}})
                shell.print("")
            else
                local tag = STATUS_TAGS[status.state] or {status.state, FG}
                shell.printSpans({{"[", FG}, tag, {"] " .. status.text, FG}})
            end
        end
    end

    --- True if output goes to the screen (false when redirected to a file).
    function shell.isatty()
        return true
    end

    function shell.resolve(path)
        if path == nil or path == "" then
            return shell.cwd
        end
        if path:sub(1, 1) ~= "/" then
            path = shell.cwd .. "/" .. path
        end
        return normalize(path)
    end

    function shell.setCwd(path)
        local full = shell.resolve(path)
        if not filesystem.exists(full) then
            return false, "No such file or directory"
        end
        if not filesystem.isDir(full) then
            return false, "Not a directory"
        end
        shell.env.OLDPWD = shell.env.PWD
        shell.env.PWD = full
        shell.cwd = full
        return true
    end

    --- Finds a command's file in $PATH, or returns nil.
    local function findCommand(name)
        if name == "sh" or not name:match("^[%w_%-%.]+$") then
            return nil
        end
        for dir in (shell.env.PATH or ""):gmatch("[^:]+") do
            local path = dir .. "/" .. name .. ".lua"
            if filesystem.isFile(path) then
                return path
            end
        end
        return nil
    end

    -- Commands built into the shell, because they change the shell itself.
    local builtins = {}

    function builtins.clear()
        lines = {}
        dirty = true
        return 0
    end

    --- Every command name: the built-ins and the .lua files in $PATH, sorted.
    local function commandNames()
        local names, seen = {}, {}
        for name in pairs(builtins) do
            seen[name] = true
            insert(names, name)
        end
        for dir in (shell.env.PATH or ""):gmatch("[^:]+") do
            if filesystem.isDir(dir) then
                for _, file in ipairs(filesystem.children(dir)) do
                    local name = file:match("^(.+)%.lua$")
                    if name and name ~= "sh" and not seen[name] then
                        seen[name] = true
                        insert(names, name)
                    end
                end
            end
        end
        table.sort(names)
        return names
    end

    function builtins.help()
        shell.print("Commands: " .. concat(commandNames(), "  "))
        shell.print("Run 'command --help' to see how to use one.")
        return 0
    end

    ---------------------------------------------------------------------
    -- Jobs

    --- The process and job ID tables a job's sockets are owned by (see
    --- lib/socket.lua): the job itself, which has name and pid.
    local processLib = require("process")

    --- A job's place in `recent`, for the + and - marks.
    local function touch(job)
        for i = #recent, 1, -1 do
            if recent[i] == job.id then
                remove(recent, i)
            end
        end
        insert(recent, job.id)
    end

    --- Gives a job a number and keeps it in `jobs`.
    function addJob(job)
        if not job.id then
            local id = 0
            for n in pairs(jobs) do
                id = math.max(id, n)
            end
            job.id = id + 1
            jobs[job.id] = job
        end
        touch(job)
    end

    local function dropJob(job)
        if job.id and jobs[job.id] == job then
            jobs[job.id] = nil
            for i = #recent, 1, -1 do
                if recent[i] == job.id then
                    remove(recent, i)
                end
            end
        end
    end

    --- "+" for the current job, "-" for the previous one, else " ".
    local function mark(job)
        if recent[#recent] == job.id then
            return "+"
        elseif recent[#recent - 1] == job.id then
            return "-"
        end
        return " "
    end

    --- What `jobs` shows for a job's state.
    local function stateText(job)
        if job.state == "Stopped" then
            return job.reason and "Stopped (" .. job.reason .. ")" or "Stopped"
        elseif job.state == "Done" then
            if job.signal then
                return job.signal
            end
            return job.status == 0 and "Done" or "Exit " .. job.status
        end
        return "Running"
    end

    --- A line like "[1]+  Running                 nc -l 1234 &".
    local function jobLine(job, with_pid)
        local text = job.line
        if job.state == "Running" then
            text = text .. " &"
        end
        return ("[%d]%s  %s%-24s%s"):format(job.id, mark(job), with_pid and job.pid .. " " or "", stateText(job), text)
    end

    --- Stops a job (Ctrl+Z, or a background job wanting the terminal).
    local function stopJob(job, reason)
        if job.state ~= "Running" then
            return
        end
        job.state, job.reason = "Stopped", reason
        if fg == job then
            fg = nil -- waitForeground reports it
        else
            addJob(job)
            insert(notes, jobLine(job))
        end
    end

    --- A job ended: tidy up after it.
    local function finishJob(job, ok, result)
        job.state = "Done"
        if not ok then
            shell.print(job.name .. ": " .. tostring(result))
            log.warn("shell", "'", job.name, "' failed: ", result)
            job.status = 1
        elseif job.killed then
            job.status, job.signal = 143, "Terminated"
        else
            job.status = tonumber(result) or 0
        end
        -- Like Linux closing a finished program's files: sockets it left
        -- open are closed, and so is the file its output went to.
        require("socket"):closeOwnedBy(job)
        if job.out then
            job.out.close()
        end
        if fg == job then
            if raw then
                -- The program ended (or crashed) without giving the screen back.
                raw, dirty = nil, true
            end
        elseif job.id then
            insert(notes, jobLine(job))
            dropJob(job)
        end
    end

    --- kill -9: ends a job without letting it run again.
    local function killJob(job)
        job.co = nil
        job.state, job.status, job.signal = "Done", 137, "Killed"
        require("socket"):closeOwnedBy(job)
        if job.out then
            job.out.close()
        end
        if fg == job then
            fg = nil
        end
        if job.id then
            insert(notes, jobLine(job))
            dropJob(job)
        end
    end

    local function resumeJob(job)
        local before = process.job
        process.job = job
        local ok, result = coroutine.resume(job.co)
        process.job = before
        if coroutine.status(job.co) == "dead" then
            finishJob(job, ok, result)
        end
    end

    --- Runs every running job once: the foreground one first.
    local function resumeJobs()
        if fg and fg.state == "Running" then
            resumeJob(fg)
        end
        for _, id in ipairs((function()
            local ids = {}
            for n in pairs(jobs) do
                insert(ids, n)
            end
            table.sort(ids)
            return ids
        end)()) do
            local job = jobs[id]
            if job and job ~= fg and job.state == "Running" then
                resumeJob(job)
            end
        end
    end

    --- Prints the job status lines waiting to be shown.
    local function printNotes()
        for _, note in ipairs(notes) do
            shell.print(note)
        end
        notes = {}
    end

    --- Takes events from the process's queue and handles them.
    local function pumpEvents()
        local e = process:pullEvent()
        while e do
            handleEvent(e)
            e = process:pullEvent()
        end
    end

    --- What a job gets as `shell`: the shell's own functions, plus waiting
    --- and input that belong to the job.
    local function jobApi(job)
        local api = setmetatable({}, {__index = shell})

        -- Output goes to the screen, or to the file given with > or >>.
        function api.isatty()
            return job.out == nil
        end

        function api.print(...)
            if job.out then
                job.out.print(...)
            else
                shell.print(...)
            end
        end

        function api.printSpans(spans)
            if job.out then
                job.out.printSpans(spans)
            else
                shell.printSpans(spans)
            end
        end

        function api.tick()
            coroutine.yield()
            return not (job.interrupted or job.killed)
        end

        function api.sleep(seconds)
            local deadline = computer.millis() + seconds * 1000
            while computer.millis() < deadline do
                if not api.tick() then
                    return false
                end
            end
            return true
        end

        --- A background job that wants the terminal stops until fg, like
        --- SIGTTIN/SIGTTOU on Linux.
        local function waitForTerminal(reason)
            while fg ~= job do
                if job.killed then
                    return false
                end
                stopJob(job, reason)
                coroutine.yield()
            end
            return true
        end

        function api.readLine()
            if not waitForTerminal("tty input") then
                return nil, true
            end
            job.reading = true
            if #stdin > 0 then
                return remove(stdin, 1)
            end
            if stdin_eof then
                stdin_eof = false
                return nil, true
            end
            return nil, false
        end

        function api.fullscreen()
            if not waitForTerminal("tty output") then
                error("killed", 0)
            end
            raw = {}
            return gpu
        end

        function api.exitFullscreen()
            if fg == job then
                raw, scroll, dirty = nil, 0, true
            end
        end

        function api.eventsWaiting()
            return raw and #raw or 0
        end

        function api.readEvent()
            while not raw or #raw == 0 or fg ~= job do
                coroutine.yield()
            end
            return remove(raw, 1)
        end

        return api
    end

    --- Makes a job for a command, not yet started.
    function newJob(name, path, words, line)
        local job = {
            name = name,
            pid = processLib:newPid(),
            line = line,
            state = "Running"
        }
        job.api = jobApi(job)
        job.co = coroutine.create(function()
            local cmd = filesystem.doFile(path)
            if type(cmd) == "table" and cmd.execute then
                return cmd:execute(words, job.api)
            elseif type(cmd) == "function" then
                return cmd(words, job.api)
            end
            error(path .. " doesn't return a command")
        end)
        return job
    end

    --- Gives `job` the terminal and waits until it ends or is stopped, like
    --- bash waiting for a foreground job. Returns its exit status.
    function waitForeground(job)
        fg, stdin, stdin_eof = job, {}, false
        job.interrupted, job.reading = false, false
        dirty = true
        while true do
            resumeJobs()
            if fg ~= job or job.state ~= "Running" then
                break
            end
            refresh()
            coroutine.yield()
            pumpEvents()
        end
        if fg == job then
            fg = nil
        end
        stdin, stdin_eof = {}, false
        if raw then
            raw = nil
        end
        dirty = true
        if job.state == "Stopped" then
            addJob(job)
            shell.print("")
            shell.print(jobLine(job))
            return 148 -- 128 + SIGTSTP
        end
        if job.id then
            dropJob(job)
        end
        printNotes()
        return job.status or 0
    end

    --- Finds a job from %N, %+, %-, %%, %name or a PID. Returns the job or
    --- nil and an error.
    local function findJob(spec)
        if spec == nil or spec == "%+" or spec == "%%" or spec == "%" then
            local job = jobs[recent[#recent]]
            return job, job == nil and "current: no such job" or nil
        end
        if spec == "%-" then
            local job = jobs[recent[#recent - 1]]
            return job, job == nil and "previous: no such job" or nil
        end
        local n = spec:match("^%%(%d+)$")
        if n then
            local job = jobs[tonumber(n)]
            return job, job == nil and spec .. ": no such job" or nil
        end
        local prefix = spec:match("^%%(.+)$")
        if prefix then
            for _, id in ipairs(recent) do
                if jobs[id].line:sub(1, #prefix) == prefix then
                    return jobs[id]
                end
            end
            return nil, spec .. ": no such job"
        end
        return nil, spec .. ": no such job"
    end

    function builtins.jobs(args)
        local with_pid, only_pid = false, false
        for _, arg in ipairs(args) do
            if arg == "-l" then
                with_pid = true
            elseif arg == "-p" then
                only_pid = true
            else
                shell.print("sh: jobs: " .. arg .. ": invalid option")
                shell.print("jobs: usage: jobs [-lp]")
                return 2
            end
        end
        local ids = {}
        for id in pairs(jobs) do
            insert(ids, id)
        end
        table.sort(ids)
        for _, id in ipairs(ids) do
            local job = jobs[id]
            shell.print(only_pid and tostring(job.pid) or jobLine(job, with_pid))
        end
        return 0
    end

    function builtins.fg(args)
        local job, err = findJob(args[1])
        if not job then
            shell.print("sh: fg: " .. err)
            return 1
        end
        shell.print(job.line)
        job.state, job.reason = "Running", nil
        return waitForeground(job)
    end

    function builtins.bg(args)
        local job, err = findJob(args[1])
        if not job then
            shell.print("sh: bg: " .. err)
            return 1
        end
        if job.state == "Running" then
            shell.print("sh: bg: job " .. job.id .. " already in background")
            return 0
        end
        job.state, job.reason = "Running", nil
        touch(job)
        shell.print(("[%d]%s %s &"):format(job.id, mark(job), job.line))
        return 0
    end

    local SIGNALS = {HUP = 1, INT = 2, KILL = 9, TERM = 15, CONT = 18, STOP = 19}

    function builtins.kill(args)
        local signal = "TERM"
        local targets = {}
        local i = 1
        while i <= #args do
            local arg = args[i]
            if arg == "-l" then
                shell.print(" 1) SIGHUP   2) SIGINT   9) SIGKILL 15) SIGTERM 18) SIGCONT 19) SIGSTOP")
                return 0
            elseif arg == "-s" or arg == "-n" then
                i = i + 1
                signal = args[i]
            elseif arg:match("^%-") and not arg:match("^%-%d+$") or arg:match("^%-%d+$") then
                signal = arg:sub(2)
            else
                insert(targets, arg)
            end
            i = i + 1
        end
        signal = tostring(signal or ""):upper():gsub("^SIG", "")
        if tonumber(signal) then
            for name, number in pairs(SIGNALS) do
                if number == tonumber(signal) then
                    signal = name
                end
            end
        end
        if not SIGNALS[signal] then
            shell.print("sh: kill: " .. tostring(signal) .. ": invalid signal specification")
            return 1
        end
        if #targets == 0 then
            shell.print("kill: usage: kill [-s sigspec | -n signum | -sigspec] pid | jobspec ... or kill -l")
            return 2
        end
        local status = 0
        for _, target in ipairs(targets) do
            local job, err
            if target:match("^%d+$") then
                for _, j in pairs(jobs) do
                    if j.pid == tonumber(target) then
                        job = j
                    end
                end
                if not job then
                    err = "(" .. target .. ") - " ..
                              (tonumber(target) == process.pid and "Operation not permitted" or "No such process")
                end
            else
                job, err = findJob(target)
            end
            if not job then
                shell.print("sh: kill: " .. err)
                status = 1
            elseif signal == "KILL" then
                killJob(job)
            elseif signal == "STOP" then
                stopJob(job, "signal")
            elseif signal == "CONT" then
                job.state, job.reason = "Running", nil
            elseif signal == "INT" then
                job.interrupted = true
            else -- TERM, HUP: the program gets to clean up (tick() returns false)
                job.killed = true
                job.state, job.reason = "Running", nil
            end
        end
        return status
    end

    --- Runs one command line and returns its exit status. With `background`
    --- (a line ending in &) it starts the command as a job and returns.
    local function runLine(words, line, background, output)
        local name = remove(words, 1)
        if builtins[name] then
            if not output then
                return builtins[name](words)
            end
            local print, printSpans, isatty = shell.print, shell.printSpans, shell.isatty
            shell.print, shell.printSpans = output.print, output.printSpans
            shell.isatty = function()
                return false
            end
            local ok, status = pcall(builtins[name], words)
            shell.print, shell.printSpans, shell.isatty = print, printSpans, isatty
            output.close()
            if not ok then
                shell.print("sh: " .. name .. ": " .. tostring(status))
                return 1
            end
            return status
        end

        local path = findCommand(name)
        if not path then
            if output then
                output.close()
            end
            shell.print(name .. ": command not found")
            return 127
        end

        local job = newJob(name, path, words, line)
        job.out = output
        if background then
            addJob(job)
            shell.print(("[%d] %d"):format(job.id, job.pid))
            return 0
        end
        return waitForeground(job)
    end

    --- Opens the file of one redirection. Returns the file, or nil and an
    --- error like bash's.
    function openRedirect(redirect)
        local names = splitWords(redirect.target, shell.env)
        if #names ~= 1 then
            return nil, redirect.target .. ": ambiguous redirect"
        end
        local path = shell.resolve(names[1])
        if filesystem.isDir(path) then
            return nil, names[1] .. ": Is a directory"
        end
        -- "a" may not create a file, so a new file is opened with "w".
        -- Binary mode ("b"): text mode would write each "\n" as "\r\n".
        local mode = redirect.append and filesystem.isFile(path) and "ab" or "wb"
        local ok, f = pcall(filesystem.open, path, mode)
        if not ok or not f then
            return nil, names[1] .. ": No such file or directory"
        end
        return f
    end

    local function run(line)
        shell.print(prompt() .. line)
        if line:match("%S") and history[#history] ~= line then
            insert(history, line)
            if #history > MAX_HISTORY then
                remove(history, 1)
            end
        end
        history_pos = nil

        -- A trailing & (not &&, not escaped) runs the command in the background.
        local command_line, background = line, false
        local before = line:match("^(.-)%s*&%s*$")
        if before and not before:match("[&\\]$") then
            command_line, background = before, true
        end
        local stripped, redirects = takeRedirects(command_line)
        if not stripped then
            shell.print("sh: " .. redirects)
            shell.env["?"] = 2
            return
        end
        local words = splitWords(stripped, shell.env)
        if #words == 0 and #redirects == 0 then
            if background then
                shell.print("sh: syntax error near unexpected token `&'")
                shell.env["?"] = 2
            end
            return
        end
        -- Open the files like bash: each is created (or emptied for >); the
        -- last one gets the output.
        local output
        for _, redirect in ipairs(redirects) do
            local f, err = openRedirect(redirect)
            if not f then
                if output then
                    output.close()
                end
                shell.print("sh: " .. err)
                shell.env["?"] = 1
                return
            end
            if output then
                output.close()
            end
            output = fileSink(f)
        end
        if #words == 0 then
            output.close() -- "> file" alone just creates (or empties) the file
            shell.env["?"] = 0
            return
        end
        shell.env["?"] = runLine(words, (command_line:gsub("^%s+", "")), background, output)
    end

    --- Draws one row. A one-colour row is written once at full width (the
    --- GPU T2 driver has a fast path for that); others are cleared first.
    local function drawLine(y, line)
        if line and #line == 1 then
            local text = line[1][1]
            gpu:setText(0, y, text .. (" "):rep(width - #text), line[1][2], BG)
            return
        end
        gpu:setText(0, y, (" "):rep(width), FG, BG)
        local x = 0
        for _, span in ipairs(line or {}) do
            gpu:setText(x, y, span[1], span[2], BG)
            x = x + #span[1]
        end
    end

    --- The prompt and what is being typed. While a command runs there is no
    --- prompt, only what has been typed ahead.
    local function inputLines()
        return wrap({{(fg and "" or prompt()) .. input .. "_", FG}}, {})
    end

    --- Scrolls the view up (positive) or down (negative) by `by` lines.
    local function scrollBy(by)
        local most = math.max(0, #lines + #inputLines() - height)
        local new = math.max(0, math.min(most, scroll + by))
        if new ~= scroll then
            scroll = new
            dirty = true
        end
    end

    local function draw()
        -- The screen shows the output followed by the prompt, scrolled so
        -- its last row is `scroll` lines above the bottom.
        local input_lines = inputLines()
        local total = #lines + #input_lines
        local last = total - scroll
        local first = math.max(1, last - height + 1)
        for i = first, last do
            drawLine(i - first, lines[i] or input_lines[i - #lines])
        end
        for y = last - first + 1, height - 1 do
            drawLine(y, nil)
        end
        gpu:flush()
        dirty = false
    end

    --- Scrolling keys, like the Linux console and terminal emulators:
    --- (Shift+)Page Up/Down move half a screen, Shift+Up/Down one line,
    --- Shift+Home/End go to the top or bottom. Returns true if the key scrolled.
    local function onScrollKey(key, modifiers)
        local shift = shiftHeld(modifiers)
        local half = math.max(1, math.floor(height / 2))
        if key == KEY_PAGEUP then
            scrollBy(half)
        elseif key == KEY_PAGEDOWN then
            scrollBy(-half)
        elseif shift and key == KEY_UP then
            scrollBy(1)
        elseif shift and key == KEY_DOWN then
            scrollBy(-1)
        elseif shift and key == KEY_HOME then
            scrollBy(MAX_LINES * 2)
        elseif shift and key == KEY_END then
            scrollBy(-scroll)
        else
            return false
        end
        return true
    end

    -- Tab completion, like bash ---------------------------------------------
    --   - the first word completes command names; later words complete paths
    --   - one match is filled in (with "/" for a folder, else a space)
    --   - several matches fill in what they share; a second Tab lists them
    --   - names starting with "." show only once a "." is typed
    --   - cd completes folders only, like bash-completion

    local COMPLETE_FOLDERS_ONLY = {cd = true}

    --- Splits the input into the text before the word being completed and
    --- the word. A backslash-escaped space belongs to the word.
    local function currentWord()
        local i = #input
        while i > 0 and not (input:sub(i, i) == " " and input:sub(i - 1, i - 1) ~= "\\") do
            i = i - 1
        end
        return input:sub(1, i), input:sub(i + 1)
    end

    local function escape(text)
        return (text:gsub("([ \\'\"$])", "\\%1"))
    end

    local function unescape(word)
        return (word:gsub("\\(.)", "%1"))
    end

    local function commonPrefix(list)
        local prefix = list[1]
        for i = 2, #list do
            local other, n = list[i], 0
            while n < #prefix and prefix:sub(n + 1, n + 1) == other:sub(n + 1, n + 1) do
                n = n + 1
            end
            prefix = prefix:sub(1, n)
        end
        return prefix
    end

    --- What `word` could become: {word = full word, show = name to list, folder = bool}.
    local function candidates(before, word)
        local raw, found = unescape(word), {}
        if not before:match("%S") and not raw:find("/", 1, true) then
            for _, name in ipairs(commandNames()) do
                if name:sub(1, #raw) == raw then
                    insert(found, {word = name, show = name})
                end
            end
            return found
        end

        local folders_only = COMPLETE_FOLDERS_ONLY[before:match("^%s*(%S+)") or ""]
        local dir_part, base = raw:match("^(.*/)([^/]*)$")
        if not dir_part then
            dir_part, base = "", raw
        end
        local listing = dir_part
        if listing:sub(1, 1) == "~" then
            listing = (shell.env.HOME or "/") .. listing:sub(2)
        end
        local dir = shell.resolve(listing)
        if not filesystem.isDir(dir) then
            return found
        end
        local names = filesystem.children(dir)
        if base:sub(1, 1) == "." then
            insert(names, ".")
            insert(names, "..")
        end
        for _, name in ipairs(names) do
            if name:sub(1, #base) == base and (name:sub(1, 1) ~= "." or base:sub(1, 1) == ".") then
                local is_folder = name == "." or name == ".." or filesystem.isDir((dir == "/" and "" or dir) .. "/" .. name)
                if is_folder or not folders_only then
                    insert(found, {word = dir_part .. name, show = name .. (is_folder and "/" or ""), folder = is_folder})
                end
            end
        end
        table.sort(found, function(a, b)
            return a.show < b.show
        end)
        return found
    end

    --- Prints names in columns, filled top to bottom like bash and ls.
    local function printColumns(names)
        local widest = 0
        for _, name in ipairs(names) do
            widest = math.max(widest, #name)
        end
        local cols = math.max(1, math.floor((width + 2) / (widest + 2)))
        local rows = math.ceil(#names / cols)
        for r = 1, rows do
            local parts = {}
            for c = 1, cols do
                local name = names[(c - 1) * rows + r]
                if name then
                    insert(parts, name .. (" "):rep(widest - #name))
                end
            end
            shell.print((concat(parts, "  "):gsub("%s+$", "")))
        end
    end

    local function onTab()
        local before, word = currentWord()
        local found = candidates(before, word)
        if #found == 0 then
            last_tab = true
            return
        end
        local new
        if #found == 1 then
            new = escape(found[1].word) .. (found[1].folder and "/" or " ")
        else
            local words = {}
            for i, f in ipairs(found) do
                words[i] = f.word
            end
            new = escape(commonPrefix(words))
        end
        if new ~= word and #new >= #word then
            input = before .. new
        elseif #found > 1 and last_tab then
            -- Second Tab: list the matches, then the prompt again, like bash.
            shell.print(prompt() .. input)
            local shown = {}
            for i, f in ipairs(found) do
                shown[i] = f.show
            end
            printColumns(shown)
        end
        last_tab = true
        scroll = 0
        dirty = true
    end

    --- Ctrl+C: interrupts a running command, or throws away the line being
    --- typed, like bash.
    local function onInterrupt()
        if fg then
            -- Shown straight away, so a command that prints a summary when
            -- stopped (like ping) prints it after the ^C.
            if not fg.interrupted then
                shell.print("^C")
            end
            fg.interrupted = true
        else
            shell.print(prompt() .. input .. "^C")
            input, history_pos = "", nil
            shell.env["?"] = 130
        end
        scroll = 0
        dirty = true
    end

    local function onKeyDown(key, modifiers)
        if key ~= KEY_TAB then
            last_tab = false
        end
        if onScrollKey(key, modifiers) then
            return
        end
        if key == KEY_C and held(modifiers, MOD_CTRL) then
            onInterrupt()
            return
        end
        if fg and key == KEY_Z and held(modifiers, MOD_CTRL) then
            -- Ctrl+Z: stop the foreground job (SIGTSTP); fg or bg resume it.
            shell.print("^Z")
            stopJob(fg)
            return
        end
        if fg and fg.reading and key == KEY_ENTER then
            -- The line goes to the command, and stays on the screen like a
            -- terminal's echo.
            shell.print(input)
            insert(stdin, input)
            input = ""
            scroll = 0
            dirty = true
            return
        end
        if fg and fg.reading and key == KEY_D and held(modifiers, MOD_CTRL) and input == "" then
            stdin_eof = true -- Ctrl+D: end of input
            return
        end
        if fg and key ~= KEY_BACKSPACE then
            -- While a command runs, only typing ahead is allowed.
            return
        end
        if key == KEY_TAB then
            onTab()
            return
        end
        if key == KEY_ENTER then
            local line = input
            input = ""
            run(line)
        elseif key == KEY_BACKSPACE then
            input = input:sub(1, -2)
        elseif key == KEY_UP and #history > 0 then
            history_pos = math.max(1, (history_pos or #history + 1) - 1)
            input = history[history_pos]
        elseif key == KEY_DOWN and history_pos then
            history_pos = history_pos + 1
            input = history[history_pos] or ""
            if history_pos > #history then
                history_pos = nil
            end
        else
            return
        end
        scroll = 0 -- typing jumps back to the bottom
        dirty = true
    end

    --- Boot screen: status lines, /etc/issue, then /etc/motd (the logo).
    local function greet()
        printStatuses()
        shell.print("")
        local issue = readFile("/etc/issue")
        if issue then
            -- The escapes agetty understands that make sense here: \s system
            -- name, \S pretty name, \r release, \v version (build), \m
            -- machine, \n hostname, \l terminal.
            local u = require("release").uname()
            local codes = {s = u.sysname, S = u.pretty, r = u.release, v = u.version, m = u.machine,
                           n = shell.env.HOSTNAME, l = "tty1", ["\\"] = "\\"}
            issue = issue:gsub("\\(.)", function(c)
                return codes[c] or ("\\" .. c)
            end)
            shell.print((issue:gsub("\n+$", "")))
            shell.print("")
        end
        local motd = readFile("/etc/motd")
        if motd then
            for line in (motd:gsub("\n+$", "") .. "\n"):gmatch("(.-)\n") do
                shell.printSpans({{line, COLORS.blue}})
            end
            shell.print("")
        end
        shell.print("Type 'help' for commands.")
    end

    function handleEvent(e)
        if raw then
            insert(raw, e)
            return
        end
        if e[1] == "OnKeyChar" then
            -- e[2] is the character typed, e[3] the modifiers. Control
            -- characters (and Ctrl+key) come through OnKeyDown instead.
            local ch = e[2]
            if type(ch) == "string" and ch ~= "" and ch:byte(1) >= 32 and not held(e[3], MOD_CTRL) then
                input = input .. ch
                last_tab = false
                scroll = 0
                dirty = true
            end
        elseif e[1] == "OnKeyDown" then
            onKeyDown(e[3], e[4]) -- key code, modifiers
        elseif e[1] == "OnMouseWheel" then
            -- Only the GPU T2 sends this: position, wheel delta, modifiers.
            local delta = tonumber(e[3]) or 0
            scrollBy(delta > 0 and 3 or delta < 0 and -3 or 0)
        end
    end

    --- Shows what changed since the last tick: new status lines, then the screen.
    function refresh()
        printStatuses() -- hardware added or removed since the last tick
        if dirty and not raw then
            draw()
        end
    end

    greet()
    while true do
        pumpEvents()
        resumeJobs() -- background jobs run while the prompt waits
        printNotes()
        refresh()
        coroutine.yield()
    end
end
