-- lib/input.lua
-- Reading text for commands that take FILE arguments or read standard
-- input, like grep, head, tail and wc. As in coreutils, no FILE (or "-")
-- means standard input: what a pipe or < FILE sends, or the lines you type
-- (until Ctrl+D on an empty line).
--
--   local reader, err = input.open(shell, name)
--   while true do
--       local line = reader.next()   -- without "\n"; nil at the end
--       if not line then break end
--   end
--   if reader.interrupted then return command.INTERRUPTED end
local files = require("files")

local input = {}

--- Opens FILE, or standard input for "-". Returns a reader, or nil and an
--- error like coreutils' ("NAME: No such file or directory").
---   reader.next()       the next line, or nil at the end (or after Ctrl+C)
---   reader.interrupted  true if Ctrl+C ended it
---   reader.name         NAME, or "(standard input)"
---   reader.data         a file's whole text, exactly as on the drive
function input.open(shell, name)
    if name == "-" then
        local reader = {name = "(standard input)", stdin = true}
        function reader.next()
            while true do
                local line, eof = shell.readLine()
                if line then
                    return line
                elseif eof then
                    return nil
                elseif not shell.tick() then
                    reader.interrupted = true
                    return nil
                end
            end
        end
        return reader
    end
    local path = shell.resolve(name)
    if filesystem.isDir(path) then
        return nil, name .. ": Is a directory"
    elseif not filesystem.isFile(path) then
        return nil, name .. ": No such file or directory"
    end
    local data = files.read(path)
    if not data then
        return nil, name .. ": Permission denied"
    end
    local reader = {name = name, data = data, path = path}
    local pos = 1
    function reader.next()
        if pos > #data then
            return nil
        end
        local stop = data:find("\n", pos, true)
        local line
        if stop then
            line, pos = data:sub(pos, stop - 1), stop + 1
        else
            line, pos = data:sub(pos), #data + 1
        end
        return (line:gsub("\r$", ""))
    end
    return reader
end

--- The FILE arguments, or {"-"} (standard input) when there are none.
function input.names(list)
    if list and #list > 0 then
        return list
    end
    return {"-"}
end

--- Rewrites the count forms coreutils accepts that argparse doesn't:
--- "head -5" (and "tail +5" with `plus`) as -n 5 / -n +5, and
--- "-n -5" as -n-5. Returns a new list of arguments.
function input.countArgs(args, plus)
    local out = {}
    local i = 1
    while i <= #args do
        local arg = args[i]
        if arg == "--" then
            for j = i, #args do
                out[#out + 1] = args[j]
            end
            break
        end
        local value = args[i + 1]
        if (arg == "-n" or arg == "--lines") and value and value:match("^[-+]%d+$") then
            out[#out + 1] = arg .. (arg == "-n" and "" or "=") .. value
            i = i + 1
        elseif i == 1 and (arg:match("^%-%d+$") or (plus and arg:match("^%+%d+$"))) then
            out[#out + 1] = "-n" .. (arg:sub(1, 1) == "+" and arg or arg:sub(2))
        else
            out[#out + 1] = arg
        end
        i = i + 1
    end
    return out
end

--- Makes a command (from lib/command.lua) accept those count forms.
function input.acceptCounts(cmd, plus)
    local execute = cmd.execute
    function cmd.execute(self, args, shell)
        return execute(self, input.countArgs(args, plus), shell)
    end
    return cmd
end

return input
