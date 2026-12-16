-- bin/shell.lua
-- The shell: a prompt on the screen that runs commands from bin/.
--
-- A command is a file bin/<name>.lua that returns function(args, shell):
--   args   the words typed after the command name ("quoted words" stay whole)
--   shell  shell.print(...)        writes a line on the screen
--          shell.cwd               the current folder
--          shell.resolve(path)     turns a path into an absolute one
--          shell.setCwd(path)      changes the current folder
-- Commands are loaded fresh each time they run, so an edited command works
-- without restarting the computer.

local log = require("log")

local insert, remove, concat = table.insert, table.remove, table.concat

-- Key codes from OnKeyDown (Windows virtual-key codes).
local KEY_BACKSPACE, KEY_ENTER = 8, 13
local FG, BG = {1, 1, 1, 1}, {0, 0, 0, 1}
local MAX_LINES = 200 -- scrollback kept in memory

--- Splits a command line into words. "Quoted words" may contain spaces.
local function splitWords(line)
    local words, i = {}, 1
    while true do
        local s = line:find("%S", i)
        if not s then
            return words
        end
        if line:sub(s, s) == '"' then
            local e = line:find('"', s + 1, true) or #line + 1
            insert(words, line:sub(s + 1, e - 1))
            i = e + 1
        else
            local e = line:find("%s", s) or #line + 1
            insert(words, line:sub(s, e - 1))
            i = e
        end
    end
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

return function(process)
    local gpuLib = require("gpu")
    local _, gpu = gpuLib:add_lessor(process)
    local width, height = gpu:getSize()

    local lines = {} -- output so far, already cut to the screen width
    local input = "" -- the line being typed
    local dirty = true -- the screen needs redrawing

    local shell = {cwd = OS_ROOT}

    local function prompt()
        return shell.cwd .. "> "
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
        if not filesystem.isDir(full) then
            return false, "no such folder: " .. full
        end
        shell.cwd = full
        return true
    end

    -- Commands built into the shell, because they change the shell itself.
    local builtins = {}

    function builtins.clear()
        lines = {}
        dirty = true
    end

    function builtins.help()
        local names = {}
        for name in pairs(builtins) do
            insert(names, name)
        end
        for _, file in ipairs(filesystem.children(OS_ROOT .. "/bin")) do
            local name = file:match("^(.+)%.lua$")
            if name and name ~= "shell" then
                insert(names, name)
            end
        end
        table.sort(names)
        shell.print("Commands: " .. concat(names, "  "))
    end

    local function run(line)
        shell.print(prompt() .. line)
        local words = splitWords(line)
        local name = remove(words, 1)
        if not name then
            return
        end
        if builtins[name] then
            builtins[name](words)
            return
        end

        local path = OS_ROOT .. "/bin/" .. name .. ".lua"
        if name == "shell" or not name:match("^[%w_%-]+$") or not filesystem.isFile(path) then
            shell.print(name .. ": command not found (try 'help')")
            return
        end
        local ok, err = pcall(function()
            filesystem.doFile(path)(words, shell)
        end)
        if not ok then
            shell.print(name .. ": " .. tostring(err))
            log.warn("shell", "'", line, "' failed: ", err)
        end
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

    shell.print("Lua-OS. Type 'help' for commands.")
    while true do
        local e = process:pullEvent()
        while e do
            if e[1] == "OnKeyChar" then
                -- e[2] is the character typed. Control characters are handled below.
                local ch = e[2]
                if type(ch) == "string" and ch ~= "" and ch:byte(1) >= 32 then
                    input = input .. ch
                    dirty = true
                end
            elseif e[1] == "OnKeyDown" then
                -- e[3] is the key code.
                if e[3] == KEY_ENTER then
                    local line = input
                    input = ""
                    run(line)
                    dirty = true
                elseif e[3] == KEY_BACKSPACE and input ~= "" then
                    input = input:sub(1, -2)
                    dirty = true
                end
            end
            e = process:pullEvent()
        end
        if dirty then
            draw()
        end
        coroutine.yield()
    end
end
