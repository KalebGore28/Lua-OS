-- bin/arp-scan.lua
-- arp-scan [-l] [-x] [-I DEV] [-t TIMEOUT]   lists every computer on the
-- network, like arp-scan --localnet.
--
-- It asks the whole network who is there (a scan, see lib/network.lua) and
-- waits for the answers: each Lua-OS computer gives its host name, its
-- Lua-OS version and the ports it listens on, named from /etc/services
-- (ssh, luaos-update). The answers are also learned, so `ip neigh` lists
-- them and Tab completes their names (ssh, nc, ping).
--
-- Routers let the scan through unless they block port 1 ("names"), so
-- computers behind routers answer too. Computers from before build 63 don't
-- understand the question and aren't listed.
local command = require("command")
local network = require("network")

local scan = command("arp-scan", "List every computer on the network.",
    "Lists each computer's host name, network card address, Lua-OS version and the services it offers " ..
    "(the ports it listens on, named in /etc/services). Computers behind routers answer too, unless the " ..
    "router blocks the names port (1).")
scan:flag("-l --localnet", "Scan the whole network (what arp-scan always does here).")
scan:flag("-x --plain", "Print only the computers, one a line with tabs between fields, for scripts.")
scan:option("-I --interface", "Scan from this network card only, like eth1."):argname("<interface>")
scan:option("-t --timeout", "Wait TIMEOUT milliseconds for answers (default 1000)."):argname("<timeout>"):convert(
    tonumber)

--- "ssh luaos-update 1234" for a computer's ports.
local function servicesText(entry)
    local names = {}
    for _, port in ipairs(entry.ports or {}) do
        names[#names + 1] = network.serviceName(port) or tostring(port)
    end
    return table.concat(names, " ")
end

local function versionText(entry)
    return ("%s build %d"):format(entry.version or "-", entry.build or 0)
end

function scan.run(opts, shell)
    local timeout = opts.timeout or network.SCAN_MS
    if timeout < 1 or timeout % 1 ~= 0 then
        shell.eprint("arp-scan: invalid timeout: " .. tostring(opts.timeout))
        return command.USAGE
    end
    local card
    if opts.interface then
        card = network:card(opts.interface)
        if not card then
            shell.eprint("arp-scan: " .. opts.interface .. ": No such device")
            return command.USAGE
        end
    elseif #network.netcards == 0 then
        shell.eprint("arp-scan: no network card (see ip link)")
        return command.FAILURE
    end

    local cards = card and {card} or network.netcards
    if not opts.plain then
        local names = {}
        for i, c in ipairs(cards) do
            names[i] = c.dev.name
        end
        shell.print(("Interface: %s, scanning for %g seconds"):format(table.concat(names, ", "), timeout / 1000))
    end
    local started = computer.millis()
    local found, err = network:scan(shell.tick, timeout, card)
    if not found then
        return err == "interrupted" and command.INTERRUPTED or command.FAILURE
    end
    local elapsed = (computer.millis() - started) / 1000

    if opts.plain then
        for _, entry in ipairs(found) do
            shell.print(table.concat({entry.name, entry.address, versionText(entry), servicesText(entry)}, "\t"))
        end
        return command.OK
    end

    local rows = {{"NAME", "ADDRESS", "VERSION", "SERVICES"}}
    for _, entry in ipairs(found) do
        rows[#rows + 1] = {entry.name, entry.address, versionText(entry), servicesText(entry)}
    end
    local widths = {}
    for _, row in ipairs(rows) do
        for i = 1, 3 do
            widths[i] = math.max(widths[i] or 0, #row[i])
        end
    end
    if #found > 0 then
        shell.print("")
        for _, row in ipairs(rows) do
            local line = ""
            for i = 1, 3 do
                line = line .. row[i] .. (" "):rep(widths[i] - #row[i] + 2)
            end
            local text = (line .. row[4]):gsub("%s+$", "")
            shell.print(text)
        end
    end
    shell.print("")
    shell.print(("%d %s answered in %.2f seconds."):format(#found, #found == 1 and "computer" or "computers",
        elapsed))
    return command.OK
end

return scan
