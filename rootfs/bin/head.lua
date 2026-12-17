-- bin/head.lua
-- head [-n NUM] [-qv] [FILE]...   prints the first lines, like coreutils head.
--
-- Reads standard input with no FILE ("journalctl | head"). It stops reading
-- once it has its lines, so in "ping host | head -3" ping is stopped too.
local command = require("command")
local input = require("input")

local head = command("head", "Print the first 10 lines of each FILE.",
    "With no FILE, or when FILE is -, read standard input. NUM may start with -: print all but the last NUM " ..
        "lines. head -5 is short for head -n 5.")
head:argument("file", "Files to read."):args("*")
head:option("-n --lines", "Print the first NUM lines instead of 10."):argname("NUM"):default("10")
head:flag("-q --quiet --silent", "Never print headers with file names.")
head:flag("-v --verbose", "Always print headers with file names.")
input.acceptCounts(head)

function head.run(opts, shell)
    local count = tonumber(opts.lines)
    if not count or not tostring(opts.lines):match("^%-?%d+$") then
        shell.eprint("head: invalid number of lines: '" .. tostring(opts.lines) .. "'")
        return command.FAILURE
    end
    local names = input.names(opts.file)
    local headers = opts.verbose or (#names > 1 and not opts.quiet)
    local status = command.OK
    for index, name in ipairs(names) do
        local reader, err = input.open(shell, name)
        if not reader then
            shell.eprint("head: cannot open '" .. name .. "' for reading: " .. err:sub(#name + 3))
            status = command.FAILURE
        else
            if headers then
                if index > 1 then
                    shell.print("")
                end
                shell.print("==> " .. (reader.stdin and "standard input" or name) .. " <==")
            end
            if count >= 0 then
                for _ = 1, count do
                    local line = reader.next()
                    if not line then
                        break
                    end
                    shell.print(line)
                end
            else
                -- All but the last -count lines: hold that many back.
                local held, first, last = {}, 1, 0
                while true do
                    local line = reader.next()
                    if not line then
                        break
                    end
                    last = last + 1
                    held[last] = line
                    if last - first + 1 > -count then
                        shell.print(held[first])
                        held[first], first = nil, first + 1
                    end
                end
            end
            if reader.interrupted then
                return command.INTERRUPTED
            end
        end
    end
    return status
end

return head
