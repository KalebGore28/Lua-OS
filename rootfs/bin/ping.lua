-- bin/ping.lua
-- ping [-c COUNT] [-i INTERVAL] [-W TIMEOUT] [-I DEV] [-q] DESTINATION
-- sends echo requests to another computer on the network, like iputils ping.
--
-- DESTINATION is a host name, a name from /etc/hosts or a card address. A
-- host name is looked up by asking the network (see lib/network.lua); every
-- Lua-OS computer answers for its own name and answers pings by itself.
--
-- The network card only reaches computers on the same in-game network, so
-- there is no pinging the real internet; use the internet card for that
-- (curl). Times are in whole milliseconds, and include up to one tick of the
-- OS's main loop (50 ms) on each side.
local command = require("command")
local network = require("network")

local ping = command("ping", "Send echo requests to a computer on the network.",
    "DESTINATION is a host name, a name from /etc/hosts or a network card address (see 'ip link'). " ..
    "Ctrl+C stops it and prints the statistics.")
ping:argument("destination", "The computer to ping.")
ping:option("-c --count", "Stop after sending COUNT requests."):argname("<count>"):convert(tonumber)
ping:option("-i --interval", "Wait INTERVAL seconds between requests (default 1, at least 0.2)."):argname(
    "<interval>"):convert(tonumber)
ping:option("-W --timeout", "After the last request, wait up to TIMEOUT seconds for replies (default 2)."):argname(
    "<timeout>"):convert(tonumber)
ping:option("-I --interface", "Send from this network card, like eth1."):argname("<interface>")
ping:flag("-q --quiet", "Print only the summary at the end.")

-- How long to wait for an answer to a name lookup.
local RESOLVE_TIMEOUT = 2
local millis = computer.millis

--- The card named `name` (like "eth0"), or nil.
local function cardNamed(name)
    for _, card in ipairs(network.netcards) do
        if card.dev.name == name then
            return card
        end
    end
    return nil
end

--- Finds where `name` is. Returns the address and the card to use (nil for
--- this computer or "any card"), or nil and an error. "interrupted" means
--- Ctrl+C was pressed while waiting.
local function resolve(shell, name)
    local lower = name:lower()
    if lower == "localhost" or lower == network:hostname():lower() then
        local own = network.netcards[1]
        return own and own.address or "localhost", nil
    end
    if network.isAddress(name) then
        return name:upper(), nil
    end
    local listed = network:hostsFile(name)
    if listed then
        return listed:upper(), nil
    end
    local known = network:neighbour(name)
    if known and millis() - known.updated < network.REACHABLE_MS then
        return known.address, known.card
    end
    if #network.netcards == 0 then
        return nil, "Temporary failure in name resolution"
    end

    -- Ask the network, and wait for an answer newer than the question.
    local asked = millis()
    network:query(name)
    while millis() - asked < RESOLVE_TIMEOUT * 1000 do
        if not shell.tick() then
            return nil, "interrupted"
        end
        local found = network:neighbour(name)
        if found and found.updated >= asked then
            return found.address, found.card
        end
    end
    -- Nobody answered: an old entry is still worth a try, as on Linux.
    if known then
        return known.address, known.card
    end
    return nil, "Name or service not known"
end

local function stats(shell, label, transmitted, rtts, elapsed)
    local received = #rtts
    local loss = transmitted > 0 and (transmitted - received) * 100 / transmitted or 0
    shell.print("")
    shell.print("--- " .. label .. " ping statistics ---")
    shell.print(("%d packets transmitted, %d received, %s%% packet loss, time %dms"):format(transmitted, received,
        ("%g"):format(loss), elapsed))
    if received > 0 then
        local min, max, sum, squares = math.huge, -math.huge, 0, 0
        for _, rtt in ipairs(rtts) do
            min, max = math.min(min, rtt), math.max(max, rtt)
            sum, squares = sum + rtt, squares + rtt * rtt
        end
        local avg = sum / received
        local mdev = math.sqrt(math.max(0, squares / received - avg * avg))
        shell.print(("rtt min/avg/max/mdev = %.3f/%.3f/%.3f/%.3f ms"):format(min, avg, max, mdev))
    end
end

function ping.run(opts, shell)
    local count, interval, timeout = opts.count, opts.interval or 1, opts.timeout or 2
    if count and (count < 1 or count % 1 ~= 0) then
        shell.print("ping: invalid argument: '" .. tostring(count) .. "': out of range: 1 <= value")
        return command.FAILURE
    end
    if interval < 0.2 then
        shell.print("ping: cannot flood; minimal interval allowed is 200ms")
        return command.FAILURE
    end
    if timeout < 0 then
        shell.print("ping: bad linger time: " .. tostring(timeout))
        return command.FAILURE
    end

    local card
    if opts.interface then
        card = cardNamed(opts.interface)
        if not card then
            shell.print("ping: SO_BINDTODEVICE " .. opts.interface .. ": No such device")
            return command.USAGE
        end
    end

    local name = opts.destination
    local address, found = resolve(shell, name)
    if not address then
        if found == "interrupted" then
            return command.INTERRUPTED
        end
        shell.print("ping: " .. name .. ": " .. found)
        return command.USAGE
    end
    card = card or found
    if not card and not network:isLocal(address) and address ~= "localhost" and #network.netcards == 0 then
        shell.print("ping: connect: Network is unreachable")
        return command.USAGE
    end

    local label = name
    shell.print(("PING %s (%s)"):format(name, address))

    local id = network:newId()
    local started = millis()
    local next_send = started
    local transmitted, last_sent = 0, started
    local outstanding, rtts = {}, {}
    while true do
        local now = millis()
        if (not count or transmitted < count) and now >= next_send then
            transmitted = transmitted + 1
            local ok, err = network:echo(address, id, transmitted, card)
            if ok then
                outstanding[transmitted] = now
            elseif not opts.quiet then
                shell.print("ping: sendmsg: " .. tostring(err))
            end
            last_sent = now
            next_send = math.max(next_send + interval * 1000, now)
        end
        for seq, sent in pairs(outstanding) do
            local at = network:takeReply(id, seq)
            if at then
                outstanding[seq] = nil
                local rtt = math.max(0, at - sent)
                rtts[#rtts + 1] = rtt
                if not opts.quiet then
                    shell.print(("from %s: icmp_seq=%d time=%d ms"):format(label, seq, rtt))
                end
            end
        end
        if count and transmitted >= count and (next(outstanding) == nil or millis() - last_sent >= timeout * 1000) then
            break
        end
        if not shell.tick() then
            break
        end
    end
    network:dropReplies(id)
    stats(shell, label, transmitted, rtts, millis() - started)
    if #rtts == 0 then
        return command.FAILURE
    end
end

return ping
