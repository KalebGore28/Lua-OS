-- bin/power.lua
-- power [WHICH] [WHAT]   shows the game's power circuits: what is made and
-- used, the capacity, the most the machines could draw, batteries, switches,
-- generators and the fuse; resets a blown fuse; turns power switches on and
-- off; sets generators' clock speed and pauses them; and waits for or
-- follows changes.
--
-- A tool for the game's buildings, so it reads like plain words (the same
-- pattern as machine and panel), while behaving like any other command:
-- --help, an exit status, errors on stderr, output you can grep. wait and
-- watch are made for scripts:
--   power 1 wait fuse && power 1 reset
--   power watch | while read line; do ...; done
local circuits = require("circuits")
local files = require("files")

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
  power batteries              every battery: charge, status, time until
                               full or empty
  power 1 reset                turn a blown fuse back on
  power 1 watch                print what happens (fuse, circuits found or
                               gone), and the numbers every 10 s (-i SECONDS)
  power 1 wait fuse            until the fuse blows (wait ok: until it is on)
  power 1 wait used above 80%  until it uses more than 80% of its capacity
                               (or below 50%)
  power 1 wait battery full    until its batteries are full (or empty)

  power switches               every power switch: on or off, its priority
                               and the circuits on each side
  power switch 1 on            turn switch 1 on (or off, or toggle)
  power switch 1 priority 3    put a priority switch in priority group 3
  power switch 1 wait off      until it turns off (wait on: until it is on)

  power generators             every generator: what it makes now and at
                               most, its fuel and how long it lasts
  power generator 1            one in detail
  power generator 1 clock 50   clock speed in percent (power shards raise
                               the most it takes)
  power generator 1 pause      standby; start runs it again (when what is left
                               can't cover what the circuit uses, it asks
                               first: -y doesn't)
  power generator 1 wait stopped   until it stops making power (out of
                               fuel, no water, paused); wait working

WHICH is a circuit's number, or all. With one circuit it can be left out.
A switch is its number in power switches, its name (sw0), or the name you
gave it in the game. With one switch it can be left out. A generator is
its number in power generators, its name (gen0), its nickname, or a kind
like coal or biomass; with one it can be left out.

Power is read only while something watches it: this command while it runs,
power watch or wait, or a service that subscribes. Nobody watching, it
costs nothing, and a fuse that blows or a switch that turns off is logged
only when it is next read.

In scripts:
  power 1 wait fuse && power 1 reset
  if power 1 wait used above 90% --timeout 60; then echo "nearly full"; fi
  power switch pumps wait off && echo "the pumps lost power"

Flags: --timeout SECONDS (wait gives up, exit 1)  -i --interval SECONDS
       (watch)  -y --yes (don't ask before a change that may blow the fuse)
       -q --quiet  -h --help]]

local ACTIONS = {reset = "reset", watch = "watch", wait = "wait", batteries = "batteries", battery = "batteries",
                 switches = "switches", switch = "switch", sw = "switch", generators = "generators",
                 generator = "generator", gen = "generator"}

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

local mwh, duration = circuits.mwh, circuits.duration

-- ", full in 59 min" or ", empty in 2 h", when the game says it will be.
local function untilText(full, empty, status)
    if status == "charging" and duration(full) then
        return ", full in " .. duration(full)
    elseif status == "draining" and duration(empty) then
        return ", empty in " .. duration(empty)
    end
    return ""
end

-- The circuit's batteries together: charging or draining, from the flow
-- (batteryInput: in while charging; less than 0 is taken as draining).
local function batteryText(c)
    local b = c.batteries
    if not b then
        return "none"
    end
    local text = ("%s of %s (%s)"):format(mwh(b.store), mwh(b.capacity), percent(b.fraction))
    local status
    if type(b.input) == "number" and b.input > 0.01 then
        status, text = "charging", text .. (", charging at %s"):format(mw(b.input))
    elseif type(b.input) == "number" and b.input < -0.01 then
        status, text = "draining", text .. (", draining at %s"):format(mw(-b.input))
    end
    return text .. untilText(b.full, b.empty, status)
end

-- One battery: "bat0: 1.02 MWh (1%), charging, full in 59 min".
local function cellText(b)
    return ("%s: %s (%s), %s%s"):format(b.dev.name, mwh(b.store), percent(b.fraction), b.status or "?",
        untilText(b.full, b.empty, b.status))
end

-- One switch: 'sw1 "Pumps": on, priority 3, Priority Power Switch, circuit 1
-- on both sides'.
local function switchText(sw)
    return ("%s: %s%s, %s, %s"):format(circuits.switchName(sw), sw.on and "on" or "off",
        sw.priority ~= nil and (", priority " .. tostring(sw.priority)) or "", circuits.buildingName(sw.dev),
        circuits.sidesText(sw))
end

-- "50 m³" from litres.
local function cubic(litres)
    return (("%.1f"):format(litres / 1000):gsub("%.0$", "")) .. " m³"
end

-- "100 Coal", "12 m³ Fuel".
local function stackText(it)
    if it.form == 2 or it.form == 3 then
        return cubic(it.count) .. " " .. it.name
    end
    return ("%d %s"):format(it.count, it.name)
end

local function fuelText(g)
    local parts = {}
    for _, it in ipairs(g.fuel or {}) do
        insert(parts, stackText(it))
    end
    if g.water then
        insert(parts, cubic(g.water) .. " Water")
    end
    return #parts > 0 and concat(parts, " + ") or "no fuel"
end

local function nickOf(object)
    local ok, nick = pcall(function()
        return object.nick
    end)
    return ok and type(nick) == "string" and nick ~= "" and nick or nil
end

-- 'gen0 "Main" (Coal Generator)'.
local function generatorName(g)
    local nick = nickOf(g.dev.object)
    return g.dev.name .. (nick and (' "' .. nick .. '"') or "") .. " (" .. g.name .. ")"
end

-- One generator, in two lines (one is too wide for the screen):
--   'gen0 (Coal Generator): working, 188 MW of 188 MW, clock 250%'
--   '100 Coal + 50 m³ Water, lasts 3 min'
local function generatorLines(g)
    local most = g.state == "working" and (" of " .. mw(g.most)) or
                     (g.state == "standing by" and g.most and g.most > 0 and (", " .. mw(g.most) .. " ready")) or ""
    return ("%s: %s%s%s, clock %s"):format(generatorName(g), g.state or "?",
        g.state == "working" and (", " .. mw(g.made)) or "", most, percent(circuits.read(g.dev.object, "potential"))),
           fuelText(g) .. (g.lasts and (", lasts " .. (duration(g.lasts) or "?")) or "")
end

-- Both lines as one, for watch and wait (a line each event).
local function generatorText(g)
    local first, second = generatorLines(g)
    return first .. "; " .. second
end

--- One line about a circuit, for the list and for watch.
local function summary(c)
    return ("circuit %d: %s used of %s (%s), made %s, fuse %s%s"):format(c.number, mw(c.used), mw(c.capacity),
        percent(share(c)), mw(c.made), fuseText(c), c.batteries and (", batteries " .. percent(c.batteries.fraction))
        or "")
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
    if c.fuse then
        shell.print("  fuse:          BLOWN (power " .. c.number .. " reset turns it back on)")
        if c.usedBeforeFuse then
            shell.print("                 up to " .. mw(c.usedBeforeFuse) .. " was used in the " ..
                            math.floor(circuits.BEFORE_MS / 1000) .. " s before it blew")
        end
    else
        shell.print("  fuse:          ok")
    end
    shell.print("  batteries:     " .. batteryText(c))
    for _, cell in ipairs(c.cells) do
        shell.print("                 " .. cellText(cell))
    end
    local names = {}
    for _, p in ipairs(c.poles) do
        insert(names, p.name .. " (" .. circuits.poleName(p) .. ")")
    end
    shell.print("  poles:         " .. (#names > 0 and concat(names, ", ") or "none on this network"))
    if #c.generators > 0 then
        local gens = {}
        for _, g in ipairs(c.generators) do
            insert(gens, ("%s %s"):format(g.dev.name, g.state == "working" and mw(g.made) or (g.state or "?")))
        end
        shell.print("  generators:    " .. concat(gens, ", "))
    end
    if type(c.boostFraction) == "number" and c.boostFraction > 0 then
        shell.print(("  boost:         +%s (%s) from Alien Power Augmenters"):format(percent(c.boostFraction),
            mw(c.boost)))
    end
    if #c.switches > 0 then
        local sws = {}
        for _, sw in ipairs(c.switches) do
            insert(sws, ("%s (%s%s)"):format(circuits.switchName(sw), sw.on and "on" or "off",
                sw.priority ~= nil and (", priority " .. tostring(sw.priority)) or ""))
        end
        shell.print("  switches:      " .. concat(sws, ", "))
    end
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
        elseif a == "-y" or a == "--yes" then
            o.yes = true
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
        if o.action == "switch" and o.which then
            return nil, "a switch isn't on one circuit (try power switch 1 on, or power 1 switches)"
        end
        if o.action == "generator" and o.which then
            return nil, "give the generator after the word (try power generator 1, or power 1 generators)"
        end
        if not o.action then
            return nil, "'" .. words[1] .. "' isn't something power can do (try power --help)"
        end
        table.remove(words, 1)
    end
    o.rest = words
    return o
end

local SWITCH_ACTIONS = {on = true, off = true, toggle = true, priority = true, wait = true}

-- The switch a word names: its number in power switches, its device name,
-- or the name the player gave it.
local function findSwitch(word, list)
    local w = word:lower()
    local n = tonumber(w)
    if n then
        return list[math.floor(n)]
    end
    for _, sw in ipairs(list) do
        if sw.dev.name:lower() == w or (sw.tag and sw.tag:lower() == w) then
            return sw
        end
    end
    return nil
end

-- Waits up to `ms` for a switch to read `on` (the game can take a moment).
local function settle(sw, on, ms, shell)
    local deadline = computer.millis() + ms
    while sw.on ~= on and computer.millis() < deadline do
        if not shell.tick() then
            return false
        end
        circuits.readSwitch(sw, true)
    end
    return sw.on == on
end

-- power switch [WHICH] [on|off|toggle|priority N|wait on|off]
local function switchCommand(o, shell)
    local list, words = circuits.switches, o.rest
    if #list == 0 then
        shell.eprint("power: no power switches found (run a network cable from this computer's network to a " ..
                         "Power Switch)")
        return FAIL
    end
    local sw
    if words[1] and not (SWITCH_ACTIONS[words[1]:lower()] and #list == 1) then
        sw = findSwitch(words[1], list)
        if not sw and SWITCH_ACTIONS[words[1]:lower()] then
            shell.eprint(("power: which switch? There are %d (see power switches)"):format(#list))
            return USAGE
        elseif not sw then
            shell.eprint(("power: there is no switch '%s' (%d found: see power switches)"):format(words[1], #list))
            return USAGE
        end
        table.remove(words, 1)
    elseif #list == 1 then
        sw = list[1]
    else
        shell.eprint(("power: which switch? There are %d (see power switches)"):format(#list))
        return USAGE
    end
    local what = words[1] and words[1]:lower()
    if not what then
        shell.print(switchText(sw))
        return OK
    end
    if what == "on" or what == "off" or what == "toggle" then
        local on = what == "on" or (what == "toggle" and not sw.on)
        if sw.on == on then
            if not o.quiet then
                shell.print(("%s is already %s"):format(circuits.switchName(sw), on and "on" or "off"))
            end
            return OK
        end
        local ok, why = circuits:setSwitch(sw, on)
        if not ok then
            shell.eprint(("power: %s: could not turn it %s: %s"):format(circuits.switchName(sw), on and "on" or
                "off", why))
            return FAIL
        end
        if not settle(sw, on, 2000, shell) then
            shell.eprint(("power: %s: the game still shows it %s"):format(circuits.switchName(sw), sw.on and "on" or
                "off"))
            return FAIL
        end
        if not o.quiet then
            shell.print(switchText(sw))
        end
        return OK
    elseif what == "priority" then
        local n = tonumber(words[2] or "")
        if not n or n ~= math.floor(n) or n < 0 then
            shell.eprint("power: priority needs a whole number, like power switch 1 priority 3")
            return USAGE
        end
        local ok, why = circuits:setPriority(sw, n)
        if not ok then
            shell.eprint(("power: %s: could not set its priority: %s"):format(circuits.switchName(sw), why))
            return FAIL
        end
        if sw.priority ~= n then
            shell.eprint(("power: %s: the game kept priority %s"):format(circuits.switchName(sw),
                tostring(sw.priority)))
            return FAIL
        end
        if not o.quiet then
            shell.print(switchText(sw))
        end
        return OK
    elseif what == "wait" then
        local want = words[2] and words[2]:lower()
        if want ~= "on" and want ~= "off" then
            shell.eprint("power: wait for what? (power switch 1 wait on, or wait off)")
            return USAGE
        end
        local on = want == "on"
        local deadline = o.timeout and (computer.millis() + o.timeout * 1000) or nil
        local lastLook = 0
        while true do
            if computer.millis() - lastLook >= 500 then
                lastLook = computer.millis()
                circuits:refresh(true)
                if sw.on == on then
                    if not o.quiet then
                        shell.print(switchText(sw))
                    end
                    return OK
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
    shell.eprint("power: '" .. words[1] .. "' isn't something a switch can do (on, off, toggle, priority N, " ..
                     "wait on, wait off)")
    return USAGE
end

local GEN_ACTIONS = {clock = "clock", speed = "clock", pause = "pause", standby = "pause", stop = "pause",
                     start = "start", resume = "start", run = "start", wait = "wait"}

-- The generator a word names: its number in power generators, its device
-- name, its nickname, or a kind ("coal", "biomass").
local function findGenerator(word, list)
    local w = word:lower()
    local n = tonumber(w)
    if n then
        return list[math.floor(n)] and {list[math.floor(n)]} or nil
    end
    local found = {}
    for _, g in ipairs(list) do
        local nick = nickOf(g.dev.object)
        local name = g.name:lower()
        if g.dev.name:lower() == w or (nick and nick:lower() == w) or name == w or name:find(w, 1, true) == 1 or
            name .. "s" == w then
            insert(found, g)
        end
    end
    return #found > 0 and found or nil
end

local function generatorDetails(g, shell)
    local o = g.dev.object
    shell.print(generatorName(g) .. (g.circuit and (", on circuit " .. g.circuit) or ""))
    shell.print("  state:         " .. (g.state or "?"))
    shell.print("  making:        " .. mw(g.made) .. " now, " .. mw(g.most) .. " at most at this clock speed")
    local fuel = {}
    for _, it in ipairs(g.fuel or {}) do
        insert(fuel, stackText(it))
    end
    shell.print("  fuel:          " .. (#fuel > 0 and concat(fuel, " + ") or "none") ..
                    (g.lasts and (", lasts " .. (duration(g.lasts) or "?") .. " at this rate (more if it is fed)") or ""))
    if g.water then
        shell.print("  water:         " .. cubic(g.water))
    end
    if g.augmenter then
        for _, c in ipairs(circuits.list) do
            if c.number == g.circuit and type(c.boostFraction) == "number" then
                shell.print(("  boost:         circuit %d gets +%s (%s), from every augmenter on it"):format(c.number,
                    percent(c.boostFraction), mw(c.boost)))
            end
        end
    end
    local lo, hi = circuits.read(o, "minPotential"), circuits.read(o, "maxPotential")
    shell.print("  clock speed:   " .. percent(circuits.read(o, "potential")) ..
                    ((type(lo) == "number" and type(hi) == "number") and (" (" .. percent(lo) .. " to " .. percent(hi) ..
                        (hi <= 1 and "; power shards raise it" or "") .. ")") or ""))
end

-- power generator [WHICH] [clock N|pause|start|wait working|stopped]
local function generatorCommand(o, shell)
    local list, words = circuits.generators, o.rest
    if #list == 0 then
        shell.eprint("power: no generators found (run a network cable from this computer's network to a generator)")
        return FAIL
    end
    local chosen
    if words[1] and not GEN_ACTIONS[words[1]:lower()] then
        chosen = findGenerator(words[1], list)
        if not chosen then
            shell.eprint(("power: there is no generator '%s' (%d found: see power generators)"):format(words[1],
                #list))
            return USAGE
        end
        table.remove(words, 1)
    elseif #list == 1 then
        chosen = {list[1]}
    elseif words[1] then
        shell.eprint(("power: which generator? There are %d: give a number, a name or a kind like coal " ..
                         "(see power generators)"):format(#list))
        return USAGE
    else
        chosen = list
    end
    local what = words[1] and GEN_ACTIONS[words[1]:lower()]
    if words[1] and not what then
        shell.eprint("power: '" .. words[1] .. "' isn't something a generator can do (clock N, pause, start, " ..
                         "wait working, wait stopped)")
        return USAGE
    end
    if not what then
        if #chosen == 1 then
            generatorDetails(chosen[1], shell)
        else
            for _, g in ipairs(chosen) do
                local first, second = generatorLines(g)
                shell.print(first)
                shell.print("    " .. second)
            end
        end
        return OK
    end
    if what == "wait" then
        local want = words[2] and words[2]:lower()
        if want ~= "working" and want ~= "stopped" then
            shell.eprint("power: wait for what? (power generator 1 wait working, or wait stopped)")
            return USAGE
        end
        local deadline = o.timeout and (computer.millis() + o.timeout * 1000) or nil
        local lastLook = 0
        while true do
            if computer.millis() - lastLook >= 500 then
                lastLook = computer.millis()
                circuits:refresh(true)
                for _, g in ipairs(chosen) do
                    if (g.state == "working") == (want == "working") and g.state ~= nil then
                        if not o.quiet then
                            shell.print(generatorText(g))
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
    local status = OK
    for _, g in ipairs(chosen) do
        local ok, why, done
        -- What its circuit uses and has before the change, to warn when what
        -- is left can't cover it (the fuse blows).
        local c
        for _, entry in ipairs(circuits.list) do
            if entry.number == g.circuit then
                c = entry
            end
        end
        local before = {most = g.most, potential = circuits.read(g.dev.object, "potential"),
                        used = c and c.used, capacity = c and c.capacity}
        -- What the most it makes will be: 0 when paused; it follows the
        -- clock speed.
        local after, n
        if what == "clock" then
            n = tonumber(((words[2] or ""):gsub("%%$", "")))
            if not n then
                shell.eprint("power: clock needs a percent, like power generator 1 clock 50")
                return USAGE
            end
            if type(before.most) == "number" and type(before.potential) == "number" and before.potential > 0 then
                after = before.most / before.potential * n / 100
            end
        elseif what == "pause" then
            after = 0
        end
        -- Asked before the change, while the fuse still holds. With no one
        -- to answer (a script), the answer is no; -y says yes.
        local go = true
        if after and type(before.most) == "number" and type(before.used) == "number" and
            type(before.capacity) == "number" then
            local left = before.capacity - before.most + after
            if after < before.most and before.used > left + 0.5 then
                shell.eprint(("power: warning: circuit %d uses %s and will have %s without what %s gives up, so " ..
                                 "the fuse may blow"):format(g.circuit, mw(before.used), mw(left), g.dev.name))
                if not o.yes then
                    go = files.ask(shell, what == "pause" and ("Pause %s anyway? [y/N]"):format(g.dev.name) or
                        ("Set %s to %s anyway? [y/N]"):format(g.dev.name, percent(n / 100)))
                end
            end
        end
        if not go then
            ok, why = false, "left as it was"
        elseif what == "clock" then
            ok, why = circuits:setGeneratorClock(g, n / 100)
            done = "clock speed " .. percent(circuits.read(g.dev.object, "potential"))
        else
            ok, why = circuits:setGeneratorStandby(g, what == "pause")
            done = what == "pause" and "paused (standby)" or "running again"
        end
        if ok then
            if not o.quiet then
                shell.print(generatorName(g) .. ": " .. done .. ".")
            end
        else
            shell.eprint("power: " .. generatorName(g) .. ": " .. tostring(why))
            status = FAIL
        end
    end
    return status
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
                return c.batteries ~= nil and (c.batteries.fraction or 0) >= 0.995
            end, "its batteries are full"
        elseif w[2] == "empty" then
            return function(c)
                return c.batteries ~= nil and (c.batteries.fraction or 1) <= 0.005
            end, "its batteries are empty"
        end
    end
    return nil
end

local function main(args, shell, held)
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
    if o.action == "switch" then
        return switchCommand(o, shell)
    end
    if o.action == "generator" then
        return generatorCommand(o, shell)
    end
    if o.action == "generators" then
        local any = false
        for i, g in ipairs(circuits.generators) do
            local inScope = not o.which
            for _, c in ipairs(o.which or {}) do
                inScope = inScope or g.circuit == c.number
            end
            if inScope then
                any = true
                local first, second = generatorLines(g)
                shell.print(("%-2d %s%s"):format(i, first, (#list > 1 and g.circuit) and (", circuit " .. g.circuit) or
                    ""))
                shell.print("   " .. second)
            end
        end
        if not any then
            shell.eprint(#circuits.generators == 0 and
                             "power: no generators found (run a network cable from this computer's network to a " ..
                             "generator)" or "power: no generators on that circuit")
            return FAIL
        end
        return OK
    end
    if o.action == "switches" and not o.which then
        if #circuits.switches == 0 then
            shell.eprint("power: no power switches found (run a network cable from this computer's network to a " ..
                             "Power Switch)")
            return FAIL
        end
        for i, sw in ipairs(circuits.switches) do
            shell.print(("%d  %s"):format(i, switchText(sw)))
        end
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

    if o.action == "batteries" then
        local any = false
        for _, c in ipairs(entries) do
            for _, cell in ipairs(c.cells) do
                any = true
                shell.print(cellText(cell) .. (#list > 1 and (" (circuit " .. c.number .. ")") or ""))
            end
        end
        if not any then
            shell.eprint("power: no batteries found (run a network cable from this computer's network to a " ..
                             "Power Storage)")
            return FAIL
        end
        return OK
    end

    if o.action == "switches" then
        local any = false
        for i, sw in ipairs(circuits.switches) do
            for _, c in ipairs(entries) do
                local on = false
                for _, other in ipairs(c.switches) do
                    on = on or other == sw
                end
                if on then
                    any = true
                    shell.print(("%d  %s"):format(i, switchText(sw)))
                    break
                end
            end
        end
        if not any then
            shell.eprint("power: no power switches on that circuit")
            return FAIL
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
                -- Machines that pick up where they stopped can blow it again
                -- at once.
                if not c.fuse and type(c.max) == "number" and type(c.capacity) == "number" and
                    c.max > c.capacity then
                    shell.eprint(("power: circuit %d: its machines can draw %s, more than its %s capacity, so " ..
                                     "the fuse may blow again (pause some, or lower their clock speed or boost)")
                        :format(c.number, mw(c.max), mw(c.capacity)))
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
        -- Watched while it runs: shared with anything else that is.
        for _, sub in ipairs(circuits:subscribe()) do
            insert(held, sub)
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
                    elseif ev.what == "battery" then
                        text = cellText(ev.battery)
                    elseif ev.what == "switch" or ev.what == "priority" then
                        text = switchText(ev.switch)
                    elseif ev.what == "generator" then
                        text = generatorText(ev.generator)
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
            -- Once a second at most (a forced refresh reads every machine).
            circuits:refresh()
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

return function(args, shell)
    -- Subscriptions end with the process anyway; given back at once here.
    local held = {}
    local status = main(args, shell, held)
    local devices = require("devices")
    for _, sub in ipairs(held) do
        devices:unsubscribe(sub)
    end
    return status
end
