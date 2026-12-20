-- bin/drone.lua
-- drone [WHICH] [WHAT]   lists the Drone Ports, what they send and
-- receive, and waits for drones.
--
-- A tool for the game's drones, so it reads like plain words (the same
-- pattern as train and truck), while behaving like any other command:
-- --help, an exit status, errors on stderr, output you can grep. The game
-- tells a computer nothing about drones themselves: a trip is seen as a
-- load leaving one port's outbox or arriving in another's inbox. wait is
-- made for scripts:
--   while drone 2 wait received; do indicator 1 green; sleep 5; indicator 1 off; done
local columns = require("columns")
local drones = require("drones")

local insert = table.insert
local OK, FAIL, USAGE, INTERRUPTED = 0, 1, 2, 130
local POLL_S = 0.5 -- how often wait looks (the ports are read once a second)

local HELP = [[usage: drone [WHICH] [WHAT]

Lists the Drone Ports connected to this computer: what each has to send,
what it received, its drone's fuel and the trips seen; waits for drones.

  drone                        list the ports, numbered
  drone 1                      one port: its outbox, inbox, fuel and loads
  drone watch                  a line each time a drone picks up or drops a
                               load, until Ctrl+C
  drone 1 wait sent            until a drone picks up a load there
  drone 1 wait received        until a drone drops a load there

WHICH   a nickname (set it in the game), a number from the list, all, or a
        device name like drone0. Left out: all of them.

The game tells a computer nothing about the drones themselves: a trip is
seen as a load leaving a port's outbox (sent) or arriving in its inbox
(received), read once a second. The count is what changed in that second,
so it can be short by what the belts moved meanwhile.

Flags: --timeout SECONDS (wait gives up, exit 1)  -q --quiet  -h --help]]

local function nickOf(object)
    local ok, nick = pcall(function()
        return object.nick
    end)
    return ok and type(nick) == "string" and nick ~= "" and nick or nil
end

--- The ports, numbered: {p, number, nick, name, device}.
local function list()
    local found = {}
    for i, p in ipairs(drones.ports) do
        local nick = nickOf(p.object)
        insert(found, {p = p, number = i, nick = nick, name = nick or ("port " .. i), device = p.dev.name})
    end
    return found
end

local function pick(all, word)
    local lower = word:lower()
    if lower == "all" then
        return all
    end
    local n = tonumber(word)
    if n and all[n] and n == math.floor(n) then
        return {all[n]}
    end
    local found = {}
    for _, entry in ipairs(all) do
        if entry.device == lower or (entry.nick and entry.nick:lower() == lower) then
            insert(found, entry)
        end
    end
    return #found > 0 and found or nil
end

local function ago(ms)
    local s = math.floor((computer.millis() - ms) / 1000)
    if s < 60 then
        return s .. " s ago"
    elseif s < 3600 then
        return math.floor(s / 60) .. " min ago"
    end
    return math.floor(s / 3600) .. " h ago"
end

local function seconds(ms)
    local s = math.floor(ms / 1000 + 0.5)
    return s < 120 and (s .. " s") or (math.floor(s / 60 + 0.5) .. " min")
end

local function loadText(ev)
    return drones.itemsText({{name = ev.item or "items", count = ev.count, form = ev.form}})
end

local function lastText(p)
    local ev = p.events[#p.events]
    if not ev then
        return "-"
    end
    return ev.what .. " " .. ago(ev.at)
end

--- How often loads go: the time between the last few events of one kind.
local function every(p, what)
    local times = {}
    for _, ev in ipairs(p.events) do
        if ev.what == what then
            insert(times, ev.at)
        end
    end
    if #times < 2 then
        return nil
    end
    local first = math.max(1, #times - 4)
    return (times[#times] - times[first]) / (#times - first)
end

local function show(entries, shell)
    local rows = {{"#", "PORT", "TO SEND", "RECEIVED", "FUEL", "SENT", "RCVD", "LAST", "DEVICE"}}
    for _, entry in ipairs(entries) do
        local p = entry.p
        local c = drones.contents(p)
        insert(rows, {entry.number, entry.name, drones.itemsText(c.out), drones.itemsText(c.inbox),
                      drones.itemsText(c.fuel), p.sent, p.received, lastText(p), entry.device})
    end
    for _, line in ipairs(columns.format(rows, {width = shell.width or 80, shrink = {2, 3, 4, 5, 8},
                                                right = {[6] = true, [7] = true}})) do
        shell.print(line)
    end
end

local function details(entry, shell)
    local p = entry.p
    local c = drones.contents(p, true)
    shell.print(entry.nick and ("%s (port %d, %s)"):format(entry.nick, entry.number, entry.device) or
                    ("port %d (%s)"):format(entry.number, entry.device))
    shell.print("  to send:  " .. drones.itemsText(c.out))
    shell.print("  received: " .. drones.itemsText(c.inbox))
    shell.print("  fuel:     " .. drones.itemsText(c.fuel) .. " (for its drone)")
    local parts = {}
    for _, what in ipairs({"sent", "received"}) do
        local n = what == "sent" and p.sent or p.received
        local gap = every(p, what)
        insert(parts, ("%d %s%s"):format(n, what, gap and (", every " .. seconds(gap)) or ""))
    end
    shell.print("  loads:    " .. table.concat(parts, "; ") .. " (since boot)")
    if #p.events > 0 then
        shell.print("  recent:")
        for i = #p.events, math.max(1, #p.events - 4), -1 do
            local ev = p.events[i]
            shell.print(("    %s %s %s"):format(ev.what, loadText(ev), ago(ev.at)))
        end
    end
end

--- Reads the words and flags: {which, action = "watch"|"wait", ["until"] =
--- "sent"|"received", timeout, quiet, help}, or nil and what is wrong.
local function parseArgs(args, all)
    local o, words = {}, {}
    local i = 1
    while i <= #args do
        local a = args[i]
        if a == "-h" or a == "--help" then
            o.help = true
        elseif a == "-q" or a == "--quiet" then
            o.quiet = true
        elseif a == "--timeout" or a == "-t" then
            local v = tonumber(args[i + 1])
            if not v or v < 0 then
                return nil, a .. " needs a number of seconds"
            end
            o.timeout = v
            i = i + 1
        elseif a:sub(1, 1) == "-" and #a > 1 then
            return nil, "unknown option " .. a
        else
            insert(words, a)
        end
        i = i + 1
    end
    local first = words[1] and words[1]:lower()
    if first and first ~= "watch" and first ~= "wait" then
        local chosen = pick(all, words[1])
        if not chosen then
            return nil, tonumber(words[1]) and ("there is no port " .. words[1] .. " (" .. #all .. " found)") or
                       ("'" .. words[1] .. "' isn't a port or a word I know (try drone --help)")
        end
        o.which = chosen
        table.remove(words, 1)
        first = words[1] and words[1]:lower()
    end
    if first == "watch" then
        if words[2] then
            return nil, "watch takes no more words"
        end
        o.action = "watch"
    elseif first == "wait" then
        o.action = "wait"
        local what = words[2] and words[2]:lower()
        if what == "sent" or what == "send" or what == "pickup" or what == "picked" then
            o["until"] = "sent"
        elseif what == "received" or what == "receive" or what == "delivered" or what == "arrived" then
            o["until"] = "received"
        else
            return nil, "wait for what? (wait sent, or wait received)"
        end
        if words[3] then
            return nil, "wait " .. o["until"] .. " takes no more words"
        end
    elseif first then
        return nil, "'" .. words[1] .. "' isn't a word I know (try drone --help)"
    end
    return o
end

return function(args, shell)
    local all = list()
    local o, err = parseArgs(args, all)
    if not o then
        shell.eprint("drone: " .. err)
        return USAGE
    end
    if o.help then
        shell.print(HELP)
        return OK
    end
    if #all == 0 then
        shell.eprint("drone: no Drone Ports found (run a network cable from this computer's network to one)")
        return FAIL
    end
    local entries = o.which or all

    if not o.action then
        if o.which and #entries == 1 then
            details(entries[1], shell)
        else
            show(entries, shell)
        end
        return OK
    end

    local deadline = o.timeout and computer.millis() + o.timeout * 1000
    local wanted = {}
    for _, entry in ipairs(entries) do
        wanted[entry.p] = entry
    end
    local seen = drones.seq()

    local function newEvents()
        local new = {}
        for _, p in ipairs(drones.ports) do
            if wanted[p] then
                for _, ev in ipairs(p.events) do
                    if ev.seq > seen then
                        insert(new, {ev = ev, entry = wanted[p]})
                    end
                end
            end
        end
        table.sort(new, function(a, b)
            return a.ev.seq < b.ev.seq
        end)
        seen = drones.seq()
        return new
    end

    if o.action == "watch" then
        if not o.quiet then
            shell.print("Watching " .. (#entries == 1 and entries[1].name or (#entries .. " ports")) ..
                            ". Ctrl+C stops.")
        end
        while true do
            if not shell.tick() then
                return INTERRUPTED
            end
            if deadline and computer.millis() >= deadline then
                return OK
            end
            if drones.seq() > seen then
                for _, n in ipairs(newEvents()) do
                    local ev = n.ev
                    shell.print(("[%8.1f] %s: %s %s"):format(ev.at / 1000, n.entry.name, ev.what == "sent" and
                        "a drone picked up" or "a drone dropped", loadText(ev)))
                end
            end
        end
    end

    -- wait: until a drone picks up (or drops) a load at one of them.
    while true do
        if drones.seq() > seen then
            for _, n in ipairs(newEvents()) do
                if n.ev.what == o["until"] then
                    if not o.quiet then
                        shell.print(("%s: a drone %s %s."):format(n.entry.name, n.ev.what == "sent" and "picked up" or
                            "dropped", loadText(n.ev)))
                    end
                    return OK
                end
            end
        end
        if deadline and computer.millis() >= deadline then
            return FAIL
        end
        if not shell.sleep(POLL_S) then
            return INTERRUPTED
        end
    end
end
