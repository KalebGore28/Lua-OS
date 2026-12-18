-- bin/w.lua
-- w   who is logged in and what they are doing: like Linux's w, the
-- uptime, then each login (the console and ssh sessions) with where it came
-- from, when it logged in, how long since a key was pressed there, and the
-- command running in its foreground.
local utmp = require("utmp")
local processLib = require("process")

local function ago(ms)
    local m = math.floor(ms / 60000)
    if m < 1 then
        return ("%ds"):format(math.floor(ms / 1000))
    elseif m < 60 then
        return m .. "m"
    end
    return ("%dh%02dm"):format(math.floor(m / 60), m % 60)
end

-- What a terminal's foreground runs: the command line of the process there
-- that is in the foreground (state with +), or its shell.
local function what(tty)
    local shell_args
    for _, entry in ipairs(processLib.list()) do
        if entry.tty == tty then
            local ok, state = pcall(entry.state)
            if ok and type(state) == "string" and state:find("+", 1, true) then
                return entry.args or entry.comm
            end
            if entry.comm == "sh" and not shell_args then
                shell_args = entry.args
            end
        end
    end
    return shell_args or "-sh"
end

return function(args, shell)
    if args[1] == "-h" or args[1] == "--help" then
        shell.print("usage: w")
        shell.print("Shows the uptime, who is logged in (the console and ssh sessions), where from, when, how long")
        shell.print("each has been idle, and what it is running.")
        return 0
    end
    local now = computer.millis()
    local list = utmp.list()
    local m = math.floor(now / 60000)
    shell.print((" up %d:%02d,  %d user%s"):format(math.floor(m / 60), m % 60, #list, #list == 1 and "" or "s"))
    shell.print(("%-8s %-8s %-16s %-8s %-6s %s"):format("USER", "TTY", "FROM", "ON FOR", "IDLE", "WHAT"))
    for _, r in ipairs(list) do
        local text = ("%-8s %-8s %-16s %-8s %-6s %s"):format(r.user, r.tty, r.from or "-", ago(now - r.login),
            ago(now - r.input), what(r.tty))
        shell.print(text:sub(1, math.max(40, shell.width or 80)))
    end
    return 0
end
