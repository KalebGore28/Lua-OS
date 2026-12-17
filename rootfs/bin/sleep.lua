-- bin/sleep.lua
-- sleep NUMBER[SUFFIX]...   waits, like coreutils sleep. Ctrl+C stops it.
local command = require("command")

local sleep = command("sleep", "Pause for NUMBER seconds.",
    "SUFFIX may be 's' for seconds (the default), 'm' for minutes, 'h' for hours or 'd' for days. " ..
    "NUMBER can have a decimal point. Given several arguments, sleep waits for their sum.")
sleep:argument("number", "How long to wait, like 5, 0.5 or 2m."):args("+")

local UNITS = {s = 1, m = 60, h = 3600, d = 86400}

function sleep.run(opts, shell)
    local total = 0
    for _, arg in ipairs(opts.number) do
        local number, suffix = arg:match("^(%d*%.?%d+)([smhd]?)$")
        if not number then
            shell.eprint("sleep: invalid time interval '" .. arg .. "'")
            shell.eprint("Try 'sleep --help' for more information.")
            return command.FAILURE
        end
        total = total + tonumber(number) * UNITS[suffix ~= "" and suffix or "s"]
    end
    if not shell.sleep(total) then
        return command.INTERRUPTED
    end
end

return sleep
