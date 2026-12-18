-- bin/journalctl.lua
-- journalctl [-u UNIT] [-n N] [-f] [--disk-usage] [--rotate]   shows the
-- journal, like systemd's journalctl.
--
-- With -u, what a service printed and the service manager's lines about it
-- (the last 200, kept in memory; see lib/services.lua). Without -u, every
-- recent log line (the ring buffer dmesg shows).
local command = require("command")
local services = require("services")
local log = require("log")

local journalctl = command("journalctl", "Show the journal.",
    "The full log of this boot is in " .. log.dir .. "/" .. tostring(log.file) .. ".")
journalctl:option("-u --unit", "Only this service's lines."):argname("<unit>")
journalctl:option("-n --lines", "Only the last N lines."):argname("<n>")
journalctl:flag("-f --follow", "Keep printing new lines until Ctrl+C.")
journalctl:flag("--disk-usage", "Show how much space the log files take, and the limits.")
journalctl:flag("--rotate", "Start a new log file now (the current one becomes .1).")

local function size(n)
    if n >= 1024 * 1024 then
        return ("%.1fM"):format(n / 1024 / 1024)
    end
    return ("%.1fK"):format(n / 1024)
end

function journalctl.run(opts, shell)
    if opts.rotate then
        log.rotate()
        return
    end
    if opts.disk_usage then
        local total = 0
        local files = log.files()
        for _, f in ipairs(files) do
            total = total + f.size
        end
        shell.print("Archived and active journals take up " .. size(total) .. " in the file system.")
        for _, f in ipairs(files) do
            shell.print(("  %-24s %8s"):format(f.name, size(f.size)))
        end
        shell.print("Limits: " .. log.max_files .. " files of " .. size(log.max_file_size) .. " at most (" ..
            size(log.max_files * log.max_file_size) .. "); see " .. log.conf .. ".")
        return
    end
    local entries, format
    if opts.unit then
        local name = services.unitName(opts.unit)
        if not name then
            shell.print("Invalid unit name \"" .. opts.unit .. "\".")
            return command.FAILURE
        end
        local short = name:gsub("%.service$", "")
        format = function(e)
            return ("[%9.3f] %s[%s]: %s"):format(e.ms / 1000, short, tostring(e.pid or "-"), e.text)
        end
        entries = function()
            local unit = services.units[name]
            return unit and unit.journal or {}
        end
    else
        format = function(e)
            return ("[%9.3f] %s: %s"):format(e.ms / 1000, e.source, e.text)
        end
        entries = log.ring
    end

    local list = entries()
    if #list == 0 and not opts.follow then
        shell.print("-- No entries --")
        return
    end
    -- Like journalctl, -f starts with the last 10 lines.
    local n = tonumber(opts.lines) or (opts.follow and 10 or nil)
    local first = n and math.max(1, #list - n + 1) or 1
    for i = first, #list do
        shell.print(format(list[i]))
    end
    if not opts.follow then
        return
    end
    -- Follow: entries may be dropped from the front, so track the last one.
    local last = list[#list]
    while shell.tick() do
        list = entries()
        local start = 1
        for i = #list, 1, -1 do
            if list[i] == last then
                start = i + 1
                break
            end
        end
        for i = start, #list do
            shell.print(format(list[i]))
        end
        last = list[#list] or last
    end
    return command.INTERRUPTED
end

return journalctl
