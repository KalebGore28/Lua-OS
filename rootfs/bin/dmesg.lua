-- bin/dmesg.lua
-- dmesg [-C] [-c] [-x] [-l LIST]   prints the kernel ring buffer, like
-- util-linux's dmesg.
--
-- Lua-OS's ring buffer is the last lines written to the log (see lib/log.lua),
-- without print() output. The full log is /var/log/HOSTNAME.log.
local command = require("command")
local log = require("log")

local dmesg = command("dmesg", "Print the kernel ring buffer.",
    "Levels: emerg, alert, crit, err, warn, notice, info, debug. Lua-OS uses err, warn, info and debug. " ..
    "The whole log for this boot is in " .. log.dir .. "/" .. tostring(log.file) .. ".")
dmesg:flag("-C --clear", "Clear the ring buffer.")
dmesg:flag("-c --read-clear", "Clear the ring buffer after printing it.")
dmesg:flag("-x --decode", "Show the facility and level of each line.")
dmesg:option("-l --level", "Only print these levels (comma-separated), e.g. err,warn.")

-- log.lua levels as syslog level names.
local LEVEL_NAMES = {ERROR = "err", WARN = "warn", INFO = "info", DEBUG = "debug"}
local KNOWN = {emerg = true, alert = true, crit = true, err = true, warn = true, notice = true, info = true,
               debug = true}

function dmesg.run(opts, shell)
    if opts.clear then
        log.clearRing()
        return
    end

    local wanted = nil
    if opts.level then
        wanted = {}
        for name in opts.level:gmatch("[^,]+") do
            if not KNOWN[name] then
                shell.eprint("dmesg: unknown level '" .. name .. "'")
                return command.FAILURE
            end
            wanted[name] = true
        end
    end

    local c = shell.colors
    for _, entry in ipairs(log.ring()) do
        local level = LEVEL_NAMES[entry.level] or "notice"
        if not wanted or wanted[level] then
            local spans = {}
            if opts.decode then
                spans[#spans + 1] = {("%-6s:%-6s: "):format("kern", level), c.white}
            end
            spans[#spans + 1] = {("[%12.6f] "):format(entry.ms / 1000), c.green}
            spans[#spans + 1] = {entry.source .. ": ", c.yellow}
            local color = level == "err" and c.red or level == "warn" and c.yellow or c.white
            spans[#spans + 1] = {entry.text, color}
            shell.printSpans(spans)
        end
    end

    if opts.read_clear then
        log.clearRing()
    end
end

return dmesg
