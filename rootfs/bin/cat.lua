-- bin/cat.lua
-- cat [-n] [FILE...]   prints files, like coreutils cat.
--
-- With no FILE (or "-"), it prints the lines you type until Ctrl+D on an
-- empty line, so "cat > notes.txt" writes a file from the keyboard.
local command = require("command")

local cat = command("cat", "Concatenate files and print them.",
    "With no FILE, or when FILE is -, read the lines you type until Ctrl+D.")
cat:argument("file", "Files to print."):args("*")
cat:flag("-n --number", "Number all output lines.")

local function readFile(path)
    local ok, f = pcall(filesystem.open, path, "r")
    if not ok or not f then
        return nil
    end
    local parts = {}
    while true do
        local chunk = f:read(4096)
        if not chunk then
            break
        end
        parts[#parts + 1] = chunk
    end
    f:close()
    return table.concat(parts)
end

function cat.run(opts, shell)
    local number = 0
    local function out(line)
        if opts.number then
            number = number + 1
            shell.print(("%6d\t%s"):format(number, line))
        else
            shell.print(line)
        end
    end

    local files = #opts.file > 0 and opts.file or {"-"}
    local status = 0
    for _, name in ipairs(files) do
        if name == "-" then
            while true do
                local line, eof = shell.readLine()
                if line then
                    out(line)
                elseif eof then
                    break
                elseif not shell.tick() then
                    return command.INTERRUPTED
                end
            end
        else
            local path = shell.resolve(name)
            local text
            if filesystem.isDir(path) then
                shell.eprint("cat: " .. name .. ": Is a directory")
                status = command.FAILURE
            elseif not filesystem.isFile(path) then
                shell.eprint("cat: " .. name .. ": No such file or directory")
                status = command.FAILURE
            else
                text = readFile(path)
                if not text then
                    shell.eprint("cat: " .. name .. ": Permission denied")
                    status = command.FAILURE
                end
            end
            if text and text ~= "" then
                text = text:gsub("\r\n", "\n")
                if text:sub(-1) == "\n" then
                    text = text:sub(1, -2)
                end
                for line in (text .. "\n"):gmatch("(.-)\n") do
                    out(line)
                end
            end
        end
    end
    return status
end

return cat
