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
-- Commands are files in the folders listed in $PATH (just /bin for now),
-- named <command>.lua. Most build one with /lib/command.lua (flags,
-- --help and errors for free) and return it; the shell calls
-- cmd:execute(args, shell). A file may also return a plain
-- function(args, shell). Commands load fresh each run, so an edited command
-- works without restarting the computer.
--
-- What a command gets as `shell`:
--   shell.print(...)        write a line on the screen
--   shell.env               variables: HOME, PATH, PWD, OLDPWD, USER, HOSTNAME, ...
--   shell.cwd               the current folder (same as env.PWD)
--   shell.resolve(path)     turn a path into an absolute one
--   shell.setCwd(path)      change folder; updates PWD and OLDPWD
--   shell.width             the screen width in characters

local log = require("log")

local insert, remove, concat = table.insert, table.remove, table.concat

-- Key codes from OnKeyDown (Windows virtual-key codes).
local KEY_BACKSPACE, KEY_ENTER, KEY_UP, KEY_DOWN = 8, 13, 38, 40
local FG, BG = {1, 1, 1, 1}, {0, 0, 0, 1}
local MAX_LINES = 200 -- scrollback kept in memory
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

--- The host name: /etc/hostname, else the computer case's nick, else "lua-os".
local function hostname()
    local name = (readFile("/etc/hostname") or ""):match("^%s*(%S+)")
    if name then
        return name
    end
    local ok, nick = pcall(function()
        return computer.getInstance().nick
    end)
    if ok and type(nick) == "string" and nick:match("%S") then
        return (nick:gsub("%s+", "-"))
    end
    return "lua-os"
end

--- PRETTY_NAME from /etc/os-release.
local function osName()
    local text = readFile("/etc/os-release") or ""
    return text:match('PRETTY_NAME="([^"]*)"') or text:match("PRETTY_NAME=(%S+)") or "Lua-OS"
end

return function(process)
    local gpuLib = require("gpu")
    local _, gpu = gpuLib:add_lessor(process)
    local width, height = gpu:getSize()

    local lines = {} -- output so far, already cut to the screen width
    local input = "" -- the line being typed
    local history, history_pos = {}, nil
    local dirty = true -- the screen needs redrawing

    local shell = {
        width = width,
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
        return "[" .. env.USER .. "@" .. env.HOSTNAME .. " " .. folder .. "]" .. sign .. " "
    end

    --- Cuts text into pieces no wider than the screen.
    local function wrap(text, into)
        repeat
            insert(into, text:sub(1, width))
            text = text:sub(width + 1)
        until text == ""
        return into
    end

    function shell.print(...)
        local parts = {}
        for i = 1, select("#", ...) do
            parts[i] = tostring((select(i, ...)))
        end
        for line in (concat(parts, " ") .. "\n"):gmatch("(.-)\n") do
            wrap(line, lines)
        end
        while #lines > MAX_LINES do
            remove(lines, 1)
        end
        dirty = true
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

    function builtins.help()
        local names = {}
        for name in pairs(builtins) do
            insert(names, name)
        end
        local seen = {}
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
        shell.print("Commands: " .. concat(names, "  "))
        shell.print("Run 'command --help' to see how to use one.")
        return 0
    end

    --- Runs one command line and returns its exit status.
    local function runLine(words)
        local name = remove(words, 1)
        if builtins[name] then
            return builtins[name](words)
        end

        local path = findCommand(name)
        if not path then
            shell.print(name .. ": command not found")
            return 127
        end

        local ok, status = pcall(function()
            local cmd = filesystem.doFile(path)
            if type(cmd) == "table" and cmd.execute then
                return cmd:execute(words, shell)
            elseif type(cmd) == "function" then
                return cmd(words, shell)
            end
            error(path .. " doesn't return a command")
        end)
        if not ok then
            shell.print(name .. ": " .. tostring(status))
            log.warn("shell", "'", name, "' failed: ", status)
            return 1
        end
        return tonumber(status) or 0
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

        local words = splitWords(line, shell.env)
        if #words == 0 then
            return
        end
        shell.env["?"] = runLine(words)
    end

    local function draw()
        gpu:fill(0, 0, width, height, " ", FG, BG)
        local input_lines = wrap(prompt() .. input .. "_", {})
        -- Show as much of the end of the output as fits above the input.
        local first = math.max(1, #lines - (height - #input_lines) + 1)
        local y = 0
        for i = first, #lines do
            gpu:setText(0, y, lines[i], FG, BG)
            y = y + 1
        end
        for _, text in ipairs(input_lines) do
            gpu:setText(0, y, text, FG, BG)
            y = y + 1
        end
        gpu:flush()
        dirty = false
    end

    local function onKeyDown(key)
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
        dirty = true
    end

    shell.print(osName() .. ". Type 'help' for commands.")
    while true do
        local e = process:pullEvent()
        while e do
            if e[1] == "OnKeyChar" then
                -- e[2] is the character typed. Control characters come
                -- through OnKeyDown instead.
                local ch = e[2]
                if type(ch) == "string" and ch ~= "" and ch:byte(1) >= 32 then
                    input = input .. ch
                    dirty = true
                end
            elseif e[1] == "OnKeyDown" then
                onKeyDown(e[3]) -- e[3] is the key code
            end
            e = process:pullEvent()
        end
        if dirty then
            draw()
        end
        coroutine.yield()
    end
end
