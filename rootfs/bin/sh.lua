-- /bin/sh.lua
-- The shell: a prompt on the screen that runs commands found in $PATH.
--
-- The language is POSIX sh's (lib/sh: parse.lua reads it, expand.lua
-- expands words, exec.lua runs it), the same for typed lines and scripts:
--   'single quotes'   everything inside is literal
--   "double quotes"   spaces are kept; $VAR and $(...) are still expanded
--   \x                the next character is literal (outside single quotes)
--   $NAME ${NAME} $?  variables ($? is the last exit status); NAME=value
--   $(cmd) $((1+2))   a command's output; arithmetic
--   ~  *.lua          $HOME; file names
--   a; b   a && b   a || b   ! a       one after another; b if a worked; if
--                                     it failed; the opposite status
--   if/then/elif/else/fi  while/until/do/done  for x in ...; do ...; done
--   case $x in a|b) ...;; *) ...;; esac   name() { ...; }   { ...; }  ( ... )
-- A line that isn't finished (an open quote, if without fi, a line ending
-- in | or &&) asks for more with "> ", like bash. Ctrl+C cancels it.
-- Scripts: sh FILE, sh -c 'COMMANDS', ./script.sh, or a script in $PATH.
-- At start, /etc/profile and ~/.profile run, if they exist.
--
-- Output redirection works like bash's: "command > FILE" writes what the
-- command prints to FILE (emptying it first), ">> FILE" adds to the end,
-- and "command < FILE" gives it FILE to read instead of the keyboard.
-- Error messages (shell.eprint) are a second stream, like stderr: they stay
-- on the screen unless redirected with "2> FILE" or "2>> FILE", or sent
-- where the output goes with "2>&1". ">&2" sends the output to the errors'
-- place. /dev/null (only in redirections) throws away what goes to it.
--
-- Pipelines work like bash's: "a | b | c" runs the commands together as
-- one job, and what each prints, the next reads with shell.readLine(). The
-- job's exit status is the last command's. When a command ends, the one
-- before it is told to stop (shell.tick() returns false), as SIGPIPE stops
-- it on Linux, so "ping host | head -3" ends after three lines.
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
--   shell.eprint(...)       write an error message (stderr): it goes to the
--                           screen even when the output is piped or in a file
--   shell.colors            colours to use: green, red, yellow, blue, magenta,
--                           cyan, gray, white
--   shell.env               variables: HOME, PATH, PWD, OLDPWD, USER, HOSTNAME, ...
--   shell.cwd               the current folder (same as env.PWD)
--   shell.resolve(path)     turn a path into an absolute one
--   shell.setCwd(path)      change folder; updates PWD and OLDPWD
--   shell.width             the screen width in characters
--   shell.isatty()          false when the output goes to a file or a pipe
--   shell.tick()            wait one tick; false if Ctrl+C was pressed
--   shell.sleep(seconds)    wait; false if Ctrl+C was pressed
--   shell.readLine()        the next line of input: one the user typed (and
--                           pressed Enter on), or from a pipe or < FILE; nil
--                           if none is waiting; nil, true at the end of input
--                           (Ctrl+D on an empty line). Doesn't wait: call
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
    blue = {0.09, 0.58, 0.82, 1},
    magenta = {0.85, 0.4, 0.85, 1},
    cyan = {0.3, 0.8, 0.85, 1}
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

return function(process, api)
    if type(process) == "table" and type(api) == "table" and api.print then
        -- Run as a command (sh FILE, sh -c '...'), not as the login shell.
        return require("sh/exec").shCommand(process, api)
    end
    local gpuLib = require("gpu")
    local utmp = require("utmp")
    -- A remote login (an ssh session, from bin/sshd): it draws on a
    -- pseudo-terminal (lib/pty.lua) instead of a GPU, its keys come from the
    -- other computer, and it ends with exit (or Ctrl+D) or when the
    -- connection goes. term = {gpu, tty ("pts/0"), ppid, from, hungUp()}.
    local term = type(api) == "table" and api.terminal or nil
    local tty = term and term.tty or "tty1"
    local logout = nil -- the exit status, once exit asks to end a remote login
    -- The shell in the process table: a login shell on its terminal. Like an
    -- interactive bash it ignores TERM, INT and HUP on the console; it can't
    -- be killed or stopped there, as nothing would give the terminal back. A
    -- remote one ends on HUP, TERM or KILL, as a dropped connection would.
    if process and process.entry then
        local entry = process.entry
        entry.comm, entry.args, entry.tty = "sh", "-sh", tty
        if term then
            entry.ppid = term.ppid or entry.ppid
        end
        entry.state = function()
            return "Ss"
        end
        entry.signal = function(name)
            if term and (name == "HUP" or name == "TERM" or name == "KILL") then
                logout = logout or 129
                return true
            end
            if name == "KILL" or name == "STOP" then
                return false, "Operation not permitted"
            end
            return true
        end
    end
    local gpu
    if term then
        gpu = term.gpu
    else
        -- Wait for a GPU with a screen (a Screen Driver card or a networked
        -- screen). The main loop looks for new hardware every second.
        local has_screen
        has_screen, gpu = gpuLib:add_lessor(process)
        if not has_screen then
            log.status("WARN", "sh", "No GPU with a screen yet; waiting for one")
            repeat
                coroutine.yield()
                has_screen, gpu = gpuLib:add_lessor(process)
            until has_screen
        end
    end
    utmp.login(tty, term and term.from)
    local width, height = gpu:getSize()

    local lines = {} -- output so far: each line is a list of {text, color}, cut to the screen width
    local input = "" -- the line being typed
    local pending = nil -- an unfinished command (if without fi...), waiting for more lines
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
    --   job: {id, pid, name, line, co, stages, state = Running|Stopped|Done,
    --         reason (why stopped), status, interrupted, killed, reading}
    --   stage: one command of the job (a pipeline has several):
    --         {name, words, path or builtin, input (a pipe, or nil for the
    --         keyboard), out (a pipe or a file, or nil for the screen), api}
    local fg = nil -- the foreground job
    local jobs = {} -- [job number] = job, for background and stopped jobs
    local recent = {} -- job numbers, most recently started or stopped last (%+ and %-)
    local notes = {} -- job status lines to print before the next prompt
    local stdin = {} -- lines typed for the foreground job, oldest first
    local stdin_eof = false -- Ctrl+D was pressed on an empty line
    local refresh, handleEvent -- defined further down
    local addJob, newJob, waitForeground, closeOutputs -- the job functions below
    local signalJob, signalStage -- kill, below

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
        if pending then
            return "> " -- the rest of an unfinished command, like bash's PS2
        end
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

    --- Error messages: on the screen, like stderr on a terminal.
    function shell.eprint(...)
        shell.print(...)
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
        for name in pairs(require("sh/exec").builtins) do
            if not seen[name] then
                seen[name] = true
                insert(names, name)
            end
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

    -- How each command's words complete (Tab), set with `complete` like
    -- bash: "directory", "file" or "hostname". A command's setting is read
    -- the first time Tab is pressed for it, from its file in
    -- COMPLETIONS_DIR (as bash-completion does), so a package that ships
    -- /usr/share/bash-completion/completions/NAME with, say,
    -- "complete -A hostname NAME" gets host names completed.
    local COMPLETIONS_DIR = "/usr/share/bash-completion/completions"
    local completions = {cd = "directory"}
    local completions_read = {} -- commands whose file was looked for
    local COMPLETE_ACTIONS = {directory = true, file = true, hostname = true}
    local completionFor -- below, with Tab completion

    function builtins.complete(args)
        local action, remove_, print_, names = nil, false, false, {}
        local i = 1
        while i <= #args do
            local arg = args[i]
            if arg == "-A" then
                action = args[i + 1]
                i = i + 1
                if not COMPLETE_ACTIONS[action or ""] then
                    shell.eprint("sh: complete: " .. tostring(action) .. ": invalid action name")
                    return 2
                end
            elseif arg == "-d" then
                action = "directory"
            elseif arg == "-f" then
                action = "file"
            elseif arg == "-r" then
                remove_ = true
            elseif arg == "-p" then
                print_ = true
            elseif arg:sub(1, 1) == "-" then
                shell.eprint("sh: complete: " .. arg .. ": invalid option")
                shell.eprint("complete: usage: complete [-dfpr] [-A ACTION] [NAME ...]")
                return 2
            else
                insert(names, arg)
            end
            i = i + 1
        end
        if remove_ or action then
            for _, name in ipairs(names) do
                completions[name] = not remove_ and action or false
                completions_read[name] = true
            end
            return 0
        end
        -- -p, or nothing: print the settings, as commands that set them.
        local shown = #names > 0 and names or {}
        if #names == 0 then
            for name, how in pairs(completions) do
                if how then
                    insert(shown, name)
                end
            end
            table.sort(shown)
        end
        local status = 0
        for _, name in ipairs(shown) do
            local how = #names > 0 and completionFor(name) or completions[name]
            if how then
                shell.print(("complete -A %s %s"):format(how, name))
            else
                shell.eprint("sh: complete: " .. name .. ": no completion specification")
                status = 1
            end
        end
        return status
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

    --- Closes the files and pipes a job's commands print to, and takes
    --- its commands out of the process table.
    function closeOutputs(job)
        for _, stage in ipairs(job.stages or {}) do
            if stage.out then
                stage.out.close()
            end
            if stage.err and stage.err ~= stage.out then
                stage.err.close()
            end
            if stage.pid then
                processLib.unregister(stage.pid)
            end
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
        -- open are closed, and so are the files and pipes it printed to.
        require("socket"):closeOwnedBy(job)
        closeOutputs(job)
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
        closeOutputs(job)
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

    --- What one command of a job gets as `shell`: the shell's own
    --- functions, plus waiting, input and output that belong to it.
    local function jobApi(job, stage)
        local api = setmetatable({}, {__index = shell})

        -- Output goes to the screen, or to the file (> or >>) or pipe (|).
        function api.isatty()
            return stage.out == nil
        end

        --- The sink for output (nil: the screen).
        local function sink(which)
            return stage[which]
        end

        -- NAME=value before a command: just for it.
        if stage.env then
            api.env = setmetatable(stage.env, {__index = shell.env})
        end
        api.tty = tty
        api.pid = stage.pid

        --- True after Ctrl+C or kill (without waiting, unlike tick()).
        function api.stopped()
            local out = sink("out")
            return (job.interrupted or job.killed or stage.interrupted or stage.killed or (out and out.broken)) == true
        end

        function api.print(...)
            local out = sink("out")
            if out then
                out.print(...)
            else
                shell.print(...)
            end
        end

        function api.printSpans(spans)
            local out = sink("out")
            if out then
                out.printSpans(spans)
            else
                shell.printSpans(spans)
            end
        end

        --- Errors: the screen, unless 2> or 2>&1 sent them elsewhere.
        function api.eprint(...)
            local err = sink("err")
            if err then
                err.print(...)
            else
                shell.print(...)
            end
        end

        --- False after Ctrl+C or kill, and when the command reading this
        --- one's output has ended (SIGPIPE on Linux).
        function api.tick()
            coroutine.yield()
            return not api.stopped()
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
            if stage.input then
                return stage.input.readLine() -- from a pipe or < FILE
            end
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

    --- Runs one command of a job, in its own coroutine: a .lua command, or
    --- a function from lib/sh/exec.lua (a built-in in a pipeline, a script,
    --- a compound command, "command not found").
    local function runStage(stage)
        if stage.fn then
            return stage.fn(stage.api)
        end
        local cmd = filesystem.doFile(stage.path)
        if type(cmd) == "table" and cmd.execute then
            return cmd:execute(stage.words, stage.api)
        elseif type(cmd) == "function" then
            return cmd(stage.words, stage.api)
        end
        error(stage.path .. " doesn't return a command")
    end

    --- Makes a job for a command, or for the commands of a pipeline, not
    --- yet started. Its coroutine runs every command once per tick, in
    --- order, until all have ended, and returns the last one's status.
    function newJob(line, stages)
        local job = {
            name = stages[1].name or "sh",
            line = line,
            stages = stages,
            state = "Running"
        }
        for _, stage in ipairs(stages) do
            stage.api = jobApi(job, stage)
            stage.co = coroutine.create(function()
                return runStage(stage)
            end)
            -- Every command has its own PID, as if forked; the job's is
            -- the last one's, as bash shows for a pipeline.
            stage.pid = processLib:newPid()
            stage.api.pid = stage.pid
            job.pid = stage.pid
            local args = {stage.name or "sh"}
            for _, word in ipairs(stage.words) do
                args[#args + 1] = word
            end
            stage.entry = processLib.register({
                pid = stage.pid,
                ppid = process and process.pid or 1,
                comm = stage.name or "sh",
                args = concat(args, " "),
                tty = tty,
                state = function()
                    local state = "S"
                    if job.state == "Stopped" then
                        state = "T"
                    elseif processLib.running() == stage.entry then
                        state = "R"
                    end
                    return state .. (fg == job and "+" or "")
                end,
                signal = function(name)
                    return signalStage(job, stage, name)
                end
            })
        end
        job.co = coroutine.create(function()
            while true do
                local running = false
                for _, stage in ipairs(stages) do
                    if not stage.done then
                        processLib.enter(stage.entry)
                        local ok, result = coroutine.resume(stage.co)
                        processLib.leave()
                        if coroutine.status(stage.co) == "dead" then
                            stage.done = true
                            processLib.unregister(stage.pid)
                            if stage.killed and ok then
                                stage.status = 143 -- 128 + SIGTERM
                            elseif ok then
                                stage.status = tonumber(result) or 0
                            else
                                shell.print(tostring(stage.name) .. ": " .. tostring(result))
                                log.warn("shell", "'", stage.name, "' failed: ", result)
                                stage.status = 1
                            end
                            -- The next command reads to the end; the one
                            -- before is told to stop.
                            if stage.out then
                                stage.out.close()
                            end
                            if stage.err and stage.err ~= stage.out then
                                stage.err.close()
                            end
                            if stage.input then
                                stage.input.broken = true
                            end
                        else
                            running = true
                        end
                    end
                end
                if not running then
                    return stages[#stages].status
                end
                coroutine.yield()
            end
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
                -- Any process: a command, a service, the shell, init.
                local ok, problem = processLib.signal(tonumber(target), signal)
                if not ok then
                    err = "(" .. target .. ") - " .. tostring(problem)
                end
            else
                job, err = findJob(target)
            end
            if job then
                signalJob(job, signal)
            elseif err then
                shell.eprint("sh: kill: " .. err)
                status = 1
            end
        end
        return status
    end

    --- Sends a signal to every command of a job (kill %N).
    function signalJob(job, signal)
        if signal == "KILL" then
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
        return true
    end

    --- Sends a signal to one command of a job (kill PID). A job of one
    --- command is the same as kill %N; in a pipeline only that command
    --- ends (STOP and CONT stop or continue the whole job).
    function signalStage(job, stage, signal)
        if #job.stages == 1 or signal == "STOP" or signal == "CONT" then
            return signalJob(job, signal)
        end
        if stage.done then
            return false, "No such process"
        end
        if signal == "KILL" then
            stage.done, stage.status, stage.co = true, 137, nil
            processLib.unregister(stage.pid)
            if stage.out then
                stage.out.close()
            end
            if stage.input then
                stage.input.broken = true
            end
        elseif signal == "INT" then
            stage.interrupted = true
        else
            stage.killed = true
        end
        if job.state == "Stopped" and signal ~= "INT" then
            job.state, job.reason = "Running", nil
        end
        return true
    end

    ---------------------------------------------------------------------
    -- The shell language (lib/sh): typed lines run in this context. Its
    -- variables are shell.env; pipelines become jobs (below).

    local parse = require("sh/parse")
    local exec = require("sh/exec")

    -- Variables commands and scripts started from here see (export).
    shell.exported = {}
    for name in pairs(shell.env) do
        if name ~= "?" then
            shell.exported[name] = true
        end
    end

    local host = {interactive = true, builtins = {}}
    local ctx = exec.newContext({
        vars = shell.env,
        exported = shell.exported,
        host = host,
        positional = {[0] = "sh"},
        pid = process and process.pid,
        interactive = true
    })
    local running = false -- a typed line is running (for Ctrl+C)

    local screenOut = {
        screen = true,
        tty = true,
        print = function(...)
            shell.print(...)
        end,
        printSpans = function(spans)
            shell.printSpans(spans)
        end,
        close = function()
        end
    }
    local screenErr = {
        screen = true,
        print = function(...)
            shell.eprint(...)
        end,
        printSpans = function(spans)
            shell.printSpans(spans)
        end,
        close = function()
        end
    }
    function host.screenOut()
        return screenOut
    end
    function host.screenErr()
        return screenErr
    end
    function host.input()
        return nil -- the keyboard: only a job can read it
    end
    function host.resolve(_, path)
        return shell.resolve(path)
    end
    function host.setCwd(_, path)
        return shell.setCwd(path)
    end
    --- Lets the screen and the background jobs run (a long loop typed at
    --- the prompt). False after Ctrl+C.
    function host.idle(c)
        resumeJobs()
        refresh()
        coroutine.yield()
        pumpEvents()
        return not c.interrupted
    end

    --- How a command shows in jobs: as typed.
    local function describe(cmd)
        return cmd.shown or exec.describe(cmd)
    end

    --- Runs a pipeline as a job: in the foreground (waiting for it) or in
    --- the background (&).
    function host.runPipeline(c, commands, background, prepared)
        local generic, err = exec.buildStages(c, commands, prepared)
        if not generic then
            c:eprint("sh: " .. err)
            return 1
        end
        local stages, shown = {}, {}
        for k, g in ipairs(generic) do
            stages[k] = {
                name = g.name,
                words = g.args or {},
                path = g.kind == "lua" and g.path or nil,
                fn = g.fn,
                out = not g.io.out.screen and g.io.out or nil,
                err = not g.io.err.screen and g.io.err or nil,
                input = g.io.input,
                env = g.env
            }
            shown[k] = describe(commands[k])
        end
        local job = newJob(concat(shown, " | "), stages)
        if background then
            addJob(job)
            shell.print(("[%d] %d"):format(job.id, job.pid))
            c.lastBg = job.pid
            return 0
        end
        local status = waitForeground(job)
        if job.interrupted then
            c.interrupted = true -- Ctrl+C ends the whole line, as in bash
        end
        c.last_yield = computer.millis()
        return status
    end

    -- The shell's own built-ins, for the language: their output follows
    -- redirections (jobs > file).
    for name, fn in pairs(builtins) do
        host.builtins[name] = function(c, args)
            local out, err = c:outSink(), c:errSink()
            local saved = {shell.print, shell.printSpans, shell.isatty, shell.eprint}
            if not out.screen then
                shell.print, shell.printSpans = out.print, out.printSpans
                shell.isatty = function()
                    return false
                end
            end
            if not err.screen then
                shell.eprint = err.print
            end
            local ok, status = pcall(fn, args)
            shell.print, shell.printSpans, shell.isatty, shell.eprint = saved[1], saved[2], saved[3], saved[4]
            if not ok then
                error(status, 0)
            end
            return status
        end
    end
    -- exit: the console's login shell can't end (nothing would give a
    -- prompt back); a remote one logs out.
    host.builtins.exit = function(c, args)
        if term then
            local n = tonumber(args and args[1])
            logout = n and math.floor(n) % 256 or (c.status or 0)
            return logout
        end
        c:eprint("sh: exit: this is the login shell; use poweroff or reboot")
        return 1
    end
    -- wait: until every background job has ended (Ctrl+C stops waiting).
    host.builtins.wait = function(c)
        while true do
            local any = false
            for _, job in pairs(jobs) do
                if job.state == "Running" then
                    any = true
                end
            end
            if not any then
                return 0
            end
            if not host.idle(c) then
                return 130
            end
        end
    end

    --- Runs typed text in the shell's context. Returns the exit status.
    local function runSource(source)
        local tree, err = parse.parse(source)
        if not tree then
            shell.eprint("sh: " .. err)
            return 2
        end
        ctx.interrupted, ctx.last_yield = false, computer.millis()
        running = true
        local ok, status = pcall(exec.runTop, ctx, tree)
        running = false
        if not ok then
            shell.eprint("sh: " .. tostring(status))
            log.warn("shell", "'", source, "' failed: ", status)
            status = 1
        end
        ctx.status = status
        shell.env["?"] = status
        return status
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
        local source = pending and (pending .. "\n" .. line) or line
        local tree, err, incomplete = parse.parse(source)
        if not tree and incomplete then
            pending = source -- ask for the rest with "> "
            return
        end
        pending = nil
        if not tree then
            shell.eprint("sh: " .. err)
            ctx.status, shell.env["?"] = 2, 2
            return
        end
        if #tree.items > 0 then
            runSource(source)
        end
    end

    --- Runs /etc/profile and ~/.profile, like a login shell.
    local function profile()
        for _, file in ipairs({"/etc/profile", (shell.env.HOME or "/root") .. "/.profile"}) do
            if filesystem.isFile(file) then
                runSource(". " .. exec.quote(file))
            end
        end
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
    --   - a command set to hostname (see builtins.complete) completes the
    --     names of computers on the network (ssh, nc, ping)

    --- How `name`'s words complete: "directory", "file", "hostname" or nil.
    completionFor = function(name)
        name = name:match("([^/]+)$") or name
        name = name:gsub("%.lua$", "")
        if not completions_read[name] then
            completions_read[name] = true
            local file = COMPLETIONS_DIR .. "/" .. name
            if filesystem.isFile(file) then
                -- Reading it isn't a command the user ran: keep $?.
                local status, question = ctx.status, shell.env["?"]
                runSource(". " .. exec.quote(file))
                ctx.status, shell.env["?"] = status, question
            end
        end
        return completions[name] or nil
    end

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

        local how = completionFor(before:match("^%s*(%S+)") or "")
        if how == "hostname" and not raw:match("^[/.~]") then
            for _, name in ipairs(require("network"):names()) do
                if name:sub(1, #raw) == raw then
                    insert(found, {word = name, show = name})
                end
            end
            return found
        end
        local folders_only = how == "directory"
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
        elseif running then
            -- A typed loop of built-ins: stop it.
            shell.print("^C")
            ctx.interrupted = true
        else
            shell.print(prompt() .. input .. "^C")
            input, history_pos, pending = "", nil, nil
            shell.env["?"] = 130
            ctx.status = 130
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
        if term and not fg and not pending and key == KEY_D and held(modifiers, MOD_CTRL) and input == "" then
            -- Ctrl+D at an empty prompt logs out of a remote login, like bash.
            shell.print(prompt() .. "logout")
            logout = ctx.status or 0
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

    --- A remote login's greeting: /etc/motd (the logo) and where it is.
    local function greetRemote()
        local motd = readFile("/etc/motd")
        if motd then
            for line in (motd:gsub("\n+$", "") .. "\n"):gmatch("(.-)\n") do
                shell.printSpans({{line, COLORS.blue}})
            end
            shell.print("")
        end
        local u = require("release").uname()
        shell.print(("%s on %s (%s), from %s."):format(u.pretty or u.sysname or "Lua-OS", shell.env.HOSTNAME, tty,
            tostring(term.from or "?")))
        shell.print("Type exit (or Ctrl+D) to log out. Type 'help' for commands.")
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
                           n = shell.env.HOSTNAME, l = tty, ["\\"] = "\\"}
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
        if e[1] == "OnKeyDown" or e[1] == "OnKeyChar" then
            utmp.touch(tty)
        end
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
        if not term then
            printStatuses() -- hardware added or removed since the last tick (the console's)
        end
        if dirty and not raw then
            draw()
        end
    end

    --- A remote login ends: like SIGHUP when a terminal goes, every job
    --- is told to stop (tick() returns false), and killed if it hasn't
    --- after 2 s.
    local function hangUp()
        local all = {}
        if fg then
            insert(all, fg)
        end
        for _, job in pairs(jobs) do
            if job ~= fg then
                insert(all, job)
            end
        end
        for _, job in ipairs(all) do
            signalJob(job, "HUP")
        end
        local deadline = computer.millis() + 2000
        while computer.millis() < deadline do
            resumeJobs()
            local left = false
            for _, job in ipairs(all) do
                left = left or (job.state ~= "Done" and job.co ~= nil)
            end
            if not left then
                break
            end
            coroutine.yield()
        end
        for _, job in ipairs(all) do
            if job.state ~= "Done" then
                killJob(job)
            end
        end
    end

    if term then
        greetRemote()
    else
        greet()
    end
    profile()
    while true do
        if term and (logout or term.hungUp()) then
            hangUp()
            utmp.logout(tty)
            return logout or 129
        end
        pumpEvents()
        resumeJobs() -- background jobs run while the prompt waits
        printNotes()
        refresh()
        coroutine.yield()
    end
end
