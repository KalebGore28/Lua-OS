-- bin/power.lua
-- power [WHICH] [WHAT]   shows the game's power circuits: what is made and
-- used, the capacity, the most the machines could draw, batteries and the
-- fuse; resets a blown fuse; and waits for or follows changes.
--
-- A tool for the game's buildings, so it reads like plain words (the same
-- pattern as machine and panel), while behaving like any other command:
-- --help, an exit status, errors on stderr, output you can grep. wait and
-- watch are made for scripts:
--   power 1 wait fuse && power 1 reset
--   power watch | while read line; do ...; done
local circuits = require("circuits")

local insert, concat = table.insert, table.concat
local OK, FAIL, USAGE, INTERRUPTED = 0, 1, 2, 130
local mw = circuits.mw

local HELP = [[usage: power [WHICH] [WHAT]

Shows the power circuits this computer's network reaches: through a power
pole connected by network cable, or a recipe machine.

  power                        every circuit: used, capacity, fuse
  power 1                      circuit 1 in detail: made, used, the most its
                               machines could draw, batteries, fuse, and the
                               poles and machines on it
  power 1 reset                turn a blown fuse back on
  power 1 watch                print what happens (fuse, circuits found or
                               gone), and the numbers every 10 s (-i SECONDS)
  power 1 wait fuse            until the fuse blows (wait ok: until it is on)
  power 1 wait used above 80%  until it uses more than 80% of its capacity
                               (or below 50%)
  power 1 wait battery full    until its batteries are full (or empty)

WHICH is a circuit's number, or all. With one circuit it can be left out.

In scripts:
  power 1 wait fuse && power 1 reset
  if power 1 wait used above 90% --timeout 60; then echo "nearly full"; fi

Flags: --timeout SECONDS (wait gives up, exit 1)  -i --interval SECONDS
       (watch)  -q --quiet  -h --help]]

local ACTIONS = {reset = "reset", watch = "watch", wait = "wait"}

local function percent(x)
    if type(x) ~= "number" or x ~= x then
        return "?"
    end
    return ("%d%%"):format(math.floor(x * 100 + 0.5))
end

local function share(c)
    if type(c.used) == "number" and type(c.capacity) == "number" and c.capacity > 0 then
        return c.used / c.capacity
    end
    return nil
end

local function fuseText(c)
    return c.fuse and "BLOWN" or "ok"
end

local function batteryText(c)
    local b = c.batteries
    if not b then
        return "none"
    end
    local text = ("%s of %s (%s)"):format(mw(b.store), mw(b.capacity), percent((b.percent or 0) / 100))
    if type(b.input) == "number" and b.input > 0 then
        text = text .. (", charging %s"):format(mw(b.input))
    elseif type(b.output) == "number" and b.output > 0 then
        text = text .. (", draining %s"):format(mw(b.output))
    end
    return text
end

--- One line about a circuit, for the list and for watch.
local function summary(c)
    return ("circuit %d: %s used of %s (%s), made %s, fuse %s"):format(c.number, mw(c.used), mw(c.capacity),
        percent(share(c)), mw(c.made), fuseText(c))
end

local function show(list, shell)
    shell.print(("%-3s %-10s %-10s %-6s %-10s %-10s %-6s %s"):format("#", "USED", "CAPACITY", "LOAD", "MADE",
        "MAX DRAW", "FUSE", "POLES"))
    for _, c in ipairs(list) do
        local names = {}
        for _, p in ipairs(c.poles) do
            insert(names, p.name)
        end
        shell.print(("%-3d %-10s %-10s %-6s %-10s %-10s %-6s %s"):format(c.number, mw(c.used), mw(c.capacity),
            percent(share(c)), mw(c.made), mw(c.max), fuseText(c), #names > 0 and concat(names, ", ") or "-"))
    end
end

local function details(c, shell)
    shell.print(("Circuit %d"):format(c.number))
    shell.print("  used:          " .. mw(c.used) .. " (" .. percent(share(c)) .. " of its capacity)")
    shell.print("  capacity:      " .. mw(c.capacity))
    shell.print("  made:          " .. mw(c.made))
    local warn = ""
    if type(c.max) == "number" and type(c.capacity) == "number" and c.max > c.capacity then
        warn = " (more than its capacity: the fuse can blow)"
    end
    shell.print("  max draw:      " .. mw(c.max) .. ", if every machine on it ran at once" .. warn)
    shell.print("  fuse:          " .. (c.fuse and ("BLOWN (power " .. c.number .. " reset turns it back on)") or "ok"))
    shell.print("  batteries:     " .. batteryText(c))
    local names = {}
    for _, p in ipairs(c.poles) do
        insert(names, p.name .. " (" .. circuits.poleName(p) .. ")")
    end
    shell.print("  poles:         " .. (#names > 0 and concat(names, ", ") or "none on this network"))
    local okM, machines = pcall(require, "machines")
    local ms = {}
    for _, entry in ipairs(c.machines) do
        local number
        for i, m in ipairs(okM and machines.list or {}) do
            if m == entry.m then
                number = i
            end
        end
        insert(ms, ("%s %s (%s now)"):format(entry.m.name, number and tostring(number) or "?", mw(entry.draw)))
    end
    shell.print("  machines:      " .. (#ms > 0 and concat(ms, ", ") or "none on this network"))
end

local function parseArgs(args, list)
    local o, words = {interval = 10}, {}
    local i = 1
    while i <= #args do
        local a = args[i]
        if a == "-h" or a == "--help" then
            o.help = true
        elseif a == "-q" or a == "--quiet" then
            o.quiet = true
        elseif a == "--timeout" or a == "-t" or a == "-i" or a == "--interval" then
            local v = tonumber(args[i + 1])
            if not v or v <= 0 then
                return nil, a .. " needs a number of seconds"
            end
            if a == "-i" or a == "--interval" then
                o.interval = v
            else
                o.timeout = v
            end
            i = i + 1
        elseif a:sub(1, 1) == "-" and #a > 1 and not tonumber(a) then
            return nil, "unknown option " .. a
        else
            insert(words, a)
        end
        i = i + 1
    end
    if words[1] and not ACTIONS[words[1]:lower()] then
        local w = words[1]:lower():gsub("^circuit", "")
        if w == "all" then
            o.which = list
        else
            local n = tonumber(w)
            local c = n and list[n]
            if not c then
                return nil, n and ("there is no circuit " .. words[1] .. " (" .. #list .. " found)") or
                           ("'" .. words[1] .. "' isn't a circuit or a word I know (try power --help)")
            end
            o.which = {c}
        end
        table.remove(words, 1)
    end
    if words[1] then
        o.action = ACTIONS[words[1]:lower()]
        if not o.action then
            return nil, "'" .. words[1] .. "' isn't something power can do (try power --help)"
        end
        table.remove(words, 1)
    end
    o.rest = words
    return o
end

-- What `wait` waits for: a test of a circuit, and what to print when it holds.
local function waitTest(rest)
    local w = {}
    for _, word in ipairs(rest) do
        insert(w, word:lower())
    end
    local first = w[1]
    if first == "fuse" or first == "blown" or first == "blow" or first == "blows" then
        return function(c)
            return c.fuse
        end, "the fuse blew"
    elseif first == "ok" or first == "on" or first == "reset" then
        return function(c)
            return not c.fuse
        end, "the fuse is on"
    elseif first == "used" or first == "load" then
        local dir, num = w[2], tonumber(((w[3] or ""):gsub("%%$", "")))
        if (dir == "above" or dir == "over" or dir == "below" or dir == "under") and num then
            local above = dir == "above" or dir == "over"
            return function(c)
                local s = share(c)
                return s ~= nil and (above and s * 100 > num or (not above and s * 100 < num))
            end, nil
        end
    elseif first == "battery" or first == "batteries" then
        if w[2] == "full" then
            return function(c)
                return c.batteries ~= nil and (c.batteries.percent or 0) >= 99.5
            end, nil
        elseif w[2] == "empty" then
            return function(c)
                return c.batteries ~= nil and (c.batteries.percent or 100) <= 0.5
            end, nil
        end
    end
    return nil
end

return function(args, shell)
    circuits:refresh(true)
    local list = circuits.list
    local o, err = parseArgs(args, list)
    if not o then
        shell.eprint("power: " .. err)
        return USAGE
    end
    if o.help then
        shell.print(HELP)
        return OK
    end
    if #list == 0 then
        shell.eprint("power: no power circuits found (run a network cable from this computer's network to a power " ..
                         "pole, or to a machine on the circuit)")
        return FAIL
    end
    local entries = o.which or list

    if not o.action then
        if (o.which and #entries == 1) or #list == 1 then
            details(entries[1], shell)
        else
            show(entries, shell)
        end
        return OK
    end

    if o.action == "reset" then
        if not o.which and #list > 1 then
            shell.eprint(("power: which circuit? There are %d (see power)"):format(#list))
            return USAGE
        end
        local status = OK
        for _, c in ipairs(entries) do
            if not c.fuse then
                if not o.quiet then
                    shell.print(("circuit %d: the fuse is already on"):format(c.number))
                end
            else
                local ok, why = circuits:resetFuse(c)
                if not ok then
                    shell.eprint(("power: circuit %d: could not reset the fuse: %s"):format(c.number, why))
                    status = FAIL
                elseif not o.quiet then
                    shell.print(("circuit %d: the fuse is %s"):format(c.number, c.fuse and
                        "still blown (more is wanted than it can make: turn something off first)" or "back on"))
                end
                if c.fuse then
                    status = FAIL
                end
            end
        end
        return status
    end

    local deadline = o.timeout and (computer.millis() + o.timeout * 1000) or nil
    local function inScope(c)
        for _, e in ipairs(entries) do
            if e == c or e.number == c.number then
                return true
            end
        end
        return false
    end

    if o.action == "watch" then
        if not o.quiet then
            for _, c in ipairs(entries) do
                shell.print(("[%8.1f] %s"):format(computer.millis() / 1000, summary(c)))
            end
        end
        local seen = circuits.seq()
        local nextStats = computer.millis() + o.interval * 1000
        while true do
            circuits:refresh()
            for _, ev in ipairs(circuits.eventsAfter(seen)) do
                if o.which == nil or inScope(ev.circuit) then
                    local c = ev.circuit
                    local text
                    if ev.what == "fuse" then
                        text = ("circuit %d: the fuse %s"):format(c.number, ev.value == "blown" and "blew" or
                            "is back on")
                    elseif ev.what == "found" then
                        text = "found " .. summary(c)
                    else
                        text = ("circuit %s is gone"):format(tostring(c.number))
                    end
                    shell.print(("[%8.1f] %s"):format(ev.at / 1000, text))
                end
            end
            seen = circuits.seq()
            if computer.millis() >= nextStats then
                nextStats = computer.millis() + o.interval * 1000
                if not o.quiet then
                    for _, c in ipairs(circuits.list) do
                        if o.which == nil or inScope(c) then
                            shell.print(("[%8.1f] %s"):format(computer.millis() / 1000, summary(c)))
                        end
                    end
                end
            end
            if not shell.tick() then
                return INTERRUPTED
            end
            if deadline and computer.millis() >= deadline then
                return OK
            end
        end
    end

    -- wait
    local test, said = waitTest(o.rest)
    if not test then
        shell.eprint("power: wait for what? (wait fuse, wait ok, wait used above 80%, wait used below 50%, " ..
                         "wait battery full, wait battery empty)")
        return USAGE
    end
    local lastLook = 0
    while true do
        if computer.millis() - lastLook >= 500 then
            lastLook = computer.millis()
            circuits:refresh(true)
            for _, c in ipairs(circuits.list) do
                if inScope(c) and test(c) then
                    if not o.quiet then
                        shell.print(said and ("circuit %d: %s"):format(c.number, said) or summary(c))
                    end
                    return OK
                end
            end
        end
        if not shell.tick() then
            return INTERRUPTED
        end
        if deadline and computer.millis() >= deadline then
            return FAIL
        end
    end
end
