-- bin/tail.lua
-- tail [-n NUM] [-f] [-qv] [FILE]...   prints the last lines, like coreutils tail.
--
-- -f keeps the files open and prints what is added to them, until Ctrl+C:
-- "tail -f /var/log/lua-os-74c4.log". It looks for new text twice a second.
local command = require("command")
local input = require("input")

local tail = command("tail", "Print the last 10 lines of each FILE.",
    "With no FILE, or when FILE is -, read standard input. -n +NUM prints from line NUM on. tail -5 is short " ..
        "for tail -n 5, and tail +5 for tail -n +5.")
tail:argument("file", "Files to read."):args("*")
tail:option("-n --lines", "Print the last NUM lines instead of 10; +NUM starts at line NUM."):argname("NUM"):default(
    "10")
tail:flag("-f --follow", "Keep printing what is added to the files, until Ctrl+C.")
tail:flag("-q --quiet --silent", "Never print headers with file names.")
tail:flag("-v --verbose", "Always print headers with file names.")
input.acceptCounts(tail, true)

local POLL = 0.5 -- seconds between looks at followed files

--- The size of a file, and its bytes from `offset` (0-based) on.
local function readFrom(path, offset)
    local ok, f = pcall(filesystem.open, path, "rb")
    if not ok or not f then
        return nil
    end
    local result = {pcall(function()
        local size = tonumber(f:seek("end", 0)) or 0
        if size <= offset then
            return size, ""
        end
        f:seek("set", offset)
        local parts, got = {}, 0
        while got < size - offset do
            local chunk = f:read(4096)
            if not chunk or chunk == "" then
                break
            end
            parts[#parts + 1] = chunk
            got = got + #chunk
        end
        return size, table.concat(parts)
    end)}
    pcall(f.close, f)
    if not result[1] then
        return nil
    end
    return result[2], result[3]
end

function tail.run(opts, shell)
    local text = tostring(opts.lines)
    local from_start = text:sub(1, 1) == "+"
    local count = tonumber(text:match("^[-+]?(%d+)$"))
    if not count then
        shell.eprint("tail: invalid number of lines: '" .. text .. "'")
        return command.FAILURE
    end
    local names = input.names(opts.file)
    local headers = opts.verbose or (#names > 1 and not opts.quiet)
    local status = command.OK
    local followed = {} -- {name, path, size, pending}
    local last_header = nil

    local function header(name, stdin)
        if headers and last_header ~= name then
            if last_header ~= nil then
                shell.print("")
            end
            shell.print("==> " .. (stdin and "standard input" or name) .. " <==")
            last_header = name
        end
    end

    for _, name in ipairs(names) do
        local reader, err = input.open(shell, name)
        if not reader then
            shell.eprint("tail: cannot open '" .. name .. "' for reading: " .. err:sub(#name + 3))
            status = command.FAILURE
        else
            header(name, reader.stdin)
            local number = 0
            local held, first, last = {}, 1, 0
            while true do
                local line = reader.next()
                if not line then
                    break
                end
                number = number + 1
                if from_start then
                    if number >= count then
                        shell.print(line)
                    end
                elseif count > 0 then
                    last = last + 1
                    held[last] = line
                    if last - first + 1 > count then
                        held[first], first = nil, first + 1
                    end
                end
            end
            if reader.interrupted then
                return command.INTERRUPTED
            end
            for i = first, last do
                shell.print(held[i])
            end
            if opts.follow and reader.path then
                -- A last line without "\n" is printed; what is added to it
                -- later comes as a line of its own.
                followed[#followed + 1] = {name = name, path = reader.path, size = #reader.data, pending = ""}
            end
        end
    end

    if not opts.follow or #followed == 0 then
        return status
    end
    while true do
        if not shell.sleep(POLL) then
            return command.INTERRUPTED
        end
        for _, file in ipairs(followed) do
            local size, data = readFrom(file.path, file.size)
            if size and size < file.size then
                shell.eprint("tail: " .. file.name .. ": file truncated")
                size, data = readFrom(file.path, 0)
                file.pending = ""
            end
            if size and data ~= "" then
                file.size = size
                header(file.name)
                data = file.pending .. data
                local complete = data:match("^(.*)\n") -- up to the last "\n"
                if complete then
                    for line in (complete .. "\n"):gmatch("(.-)\n") do
                        shell.print((line:gsub("\r$", "")))
                    end
                    file.pending = data:sub(#complete + 2)
                else
                    file.pending = data
                end
            elseif size then
                file.size = size
            end
        end
    end
end

return tail
