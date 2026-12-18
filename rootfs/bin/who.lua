-- bin/who.lua
-- who   who is logged in: the console (tty1) and each ssh session (pts/N),
-- with how long ago they logged in and the computer they came from.
local utmp = require("utmp")

-- "12 min", "2 h 5 min", from milliseconds.
local function ago(ms)
    local m = math.floor(ms / 60000)
    if m < 1 then
        return ("%d s"):format(math.floor(ms / 1000))
    elseif m < 60 then
        return m .. " min"
    end
    return ("%d h %d min"):format(math.floor(m / 60), m % 60)
end

return function(args, shell)
    if args[1] == "-h" or args[1] == "--help" then
        shell.print("usage: who")
        shell.print("Shows who is logged in: the console (tty1) and ssh sessions (pts/0, ...), when they logged")
        shell.print("in, and the computer each ssh session came from. w also shows what each one is doing.")
        return 0
    elseif args[1] then
        shell.eprint("who: extra operand '" .. args[1] .. "'")
        return 1
    end
    local now = computer.millis()
    for _, r in ipairs(utmp.list()) do
        shell.print(("%-8s %-8s %-16s %s"):format(r.user, r.tty, ago(now - r.login) .. " ago",
            r.from and ("(" .. r.from .. ")") or "(console)"))
    end
    return 0
end
