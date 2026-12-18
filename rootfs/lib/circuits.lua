-- lib/circuits.lua
-- The game's power circuits, as a computer sees them through FicsIt-
-- Networks: every power pole on the network (lib/modules/power/power_pole.lua)
-- and every recipe machine (lib/machines.lua) has a power connector, and
-- each connector leads to its circuit. This finds the circuits through them,
-- numbers them in the order they were found, follows their production,
-- consumption and fuse, and logs when a fuse blows or comes back. The power
-- command reads them here.
--
-- Seen in-game with a Mk1 power pole (2026-12-18, /root/probe-power.lua):
--   - Power poles have no FicsIt-Networks class of their own: the pole is
--     Build_PowerPoleMk1_C, only a Buildable, with one PowerConnection
--     (connections 2, maxConnections 4) and no PowerInfo (getPower() nil).
--   - PowerConnection:getCircuit() gives a PowerCircuit. Its numbers are in
--     MW: production 10000, consumption 2164 (rising while a Particle
--     Accelerator ramped up), capacity 10000, maxPowerConsumption 5049 (the
--     most its machines could draw), isFuesed false (FicsIt-Networks' own
--     spelling). With no batteries, batteryStorePercent is NaN.
--   - The docs also list resetFuse() and a PowerFuseChanged signal on the
--     circuit.
-- And with two Mk1 batteries (2026-12-18): a battery is
-- Build_PowerStorageMk1_C, FicsIt-Networks class PowerStorage (and Factory),
-- found by lib/modules/power/battery.lua. On the circuit, with batteries:
-- batteryStore and batteryCapacity in MWh (200 for two), batteryInput in MW
-- (200 while charging; the docs' batteryIn and batteryOut aren't there),
-- batteryStorePercent a fraction (0.0102 is 1%, despite its name), and
-- batteryTimeUntilFull/Empty in seconds, inf when it never will be. Each
-- battery: powerStore (MWh), powerStorePercent (a fraction too),
-- timeUntilFull/Empty, batteryStatus (0 idle, 1 empty, 2 full, 3 charging,
-- 4 draining); its PowerInfo says hasPower false and draws 0.
-- And with a Power Switch and a Priority Power Switch (2026-12-18): both are
-- FicsIt-Networks class CircuitSwitch (Build_PowerSwitch_C,
-- Build_PriorityPowerSwitch_C), found by lib/modules/power/switch.lua, with
-- isSwitchOn and two PowerConnections, one for each side (getPower() fails
-- on them). The docs add setIsSwitchOn(state), buildingTag and
-- hasBuildingTag (the name a player gives a switch), and on
-- CircuitSwitchPriority a writable priority; no signals, so changes are
-- seen by looking.
--
-- self.list: {number, key, object, made, used, capacity, max, fuse (true =
--   blown), batteries = {store, capacity, fraction, input, full, empty} or
--   nil, poles = {dev...}, machines = {{m, draw}...}, cells = {battery...},
--   switches = {switch...}}
-- self.batteries: {dev, store, capacity, fraction, status, full, empty}
-- self.switches: {dev, on, priority (priority switches), tag, sides = {circuit
--   number or false, ...}}
local objects = require("objects")
local log = require("log")

local insert, remove = table.insert, table.remove

local circuits = {
    EVENTS = 100,
    REFRESH_MS = 1000,
    poles = {}, -- pole devices (from the driver)
    batteries = {}, -- batteries (from the driver): {dev, store, ...}
    switches = {}, -- power switches (from the driver): {dev, on, ...}
    list = {},
    events = {}
}

local function read(object, name)
    local ok, value = pcall(function()
        return object[name]
    end)
    if ok then
        return value
    end
    return nil
end

local function call(object, name, ...)
    local args = table.pack(...)
    local ok, value = pcall(function()
        return object[name](object, table.unpack(args, 1, args.n))
    end)
    if ok then
        return value
    end
    return nil
end
circuits.read, circuits.call = read, call

--- A real number, or nil for NaN and inf (FicsIt-Networks gives those for a
--- battery that will never be full or empty, and for no batteries).
function circuits.number(value)
    if type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge then
        return value
    end
    return nil
end

--- "100 MWh", "2.05 MWh", "1.5 GWh", from MWh.
function circuits.mwh(value)
    if type(value) ~= "number" or value ~= value then
        return "?"
    end
    if math.abs(value) >= 1000 then
        return (("%.2f"):format(value / 1000):gsub("%.?0+$", "") .. " GWh")
    end
    return (("%.2f"):format(value):gsub("%.?0+$", "") .. " MWh")
end

--- "45 s", "59 min", "2 h 5 min", from seconds; nil for never.
function circuits.duration(seconds)
    seconds = circuits.number(seconds)
    if not seconds or seconds <= 0 then
        return nil
    end
    if seconds < 90 then
        return ("%d s"):format(math.floor(seconds + 0.5))
    elseif seconds < 3600 then
        return ("%d min"):format(math.floor(seconds / 60 + 0.5))
    end
    local h = math.floor(seconds / 3600)
    local m = math.floor((seconds - h * 3600) / 60 + 0.5)
    return m > 0 and ("%d h %d min"):format(h, m) or ("%d h"):format(h)
end

circuits.BATTERY_STATUS = {[0] = "idle", [1] = "empty", [2] = "full", [3] = "charging", [4] = "draining"}

--- "10 GW", "2.16 GW", "5.05 GW", "450 MW", "4.5 MW", from MW.
function circuits.mw(value)
    if type(value) ~= "number" or value ~= value then
        return "?"
    end
    if math.abs(value) >= 1000 then
        return (("%.2f"):format(value / 1000):gsub("%.?0+$", "") .. " GW")
    elseif math.abs(value) >= 10 then
        return ("%.0f MW"):format(value)
    end
    return (("%.1f MW"):format(value):gsub("%.0 MW$", " MW"))
end

local seq = 0

local function record(c, what, extra)
    seq = seq + 1
    local ev = {seq = seq, at = computer.millis(), what = what, circuit = c}
    for k, v in pairs(extra or {}) do
        ev[k] = v
    end
    insert(circuits.events, ev)
    while #circuits.events > circuits.EVENTS do
        remove(circuits.events, 1)
    end
    return ev
end

--- The latest event number, so a command can wait for newer ones.
function circuits.seq()
    return seq
end

--- Events newer than `after`, oldest first.
function circuits.eventsAfter(after)
    local found = {}
    for _, ev in ipairs(circuits.events) do
        if ev.seq > after then
            insert(found, ev)
        end
    end
    return found
end

-- The circuit an object's power connectors lead to (the first one), and its
-- PowerInfo if it has one.
local function circuitOf(object)
    local conns = call(object, "getPowerConnectors")
    for _, pc in ipairs(type(conns) == "table" and conns or {}) do
        local circuit = call(pc, "getCircuit")
        if circuit ~= nil then
            return circuit, call(pc, "getPower")
        end
    end
    return nil
end

-- The entry for a circuit object: the same key (tostring), or the same
-- object by FicsIt-Networks' ==.
local function findEntry(list, circuit, key)
    for _, c in ipairs(list) do
        if c.key == key or objects.same(c.object, circuit) then
            return c
        end
    end
    return nil
end

-- Reads a circuit's numbers into its entry; returns whether the fuse is blown.
local function readStats(c)
    local o = c.object
    c.made, c.used = read(o, "production"), read(o, "consumption")
    c.capacity, c.max = read(o, "capacity"), read(o, "maxPowerConsumption")
    c.fuse = read(o, "isFuesed") == true
    if read(o, "hasBatteries") == true then
        local b = c.batteries or {}
        b.store, b.capacity = read(o, "batteryStore"), read(o, "batteryCapacity")
        b.fraction = circuits.number(read(o, "batteryStorePercent"))
        b.input = read(o, "batteryInput")
        b.full = circuits.number(read(o, "batteryTimeUntilFull"))
        b.empty = circuits.number(read(o, "batteryTimeUntilEmpty"))
        c.batteries = b
    else
        c.batteries = nil
    end
end

--- Looks at every circuit again (at most once a second unless forced):
--- which ones there are, their numbers, and what changed.
function circuits.refresh(self, force)
    local now = computer.millis()
    if not force and self.refreshed and now - self.refreshed < self.REFRESH_MS then
        return
    end
    self.refreshed = now
    local found = {}
    local function entryFor(circuit)
        local okKey, key = pcall(tostring, circuit)
        key = okKey and key or "?"
        local c = findEntry(found, circuit, key)
        if not c then
            c = findEntry(self.list, circuit, key) or {key = key, object = circuit, new = true}
            c.object, c.key = circuit, key
            c.poles, c.machines, c.cells, c.switches = {}, {}, {}, {}
            insert(found, c)
        end
        return c
    end
    local function visit(object, kind, owner)
        if not objects.valid(object) then
            return
        end
        local circuit, info = circuitOf(object)
        if circuit == nil then
            return
        end
        local c = entryFor(circuit)
        if kind == "pole" then
            insert(c.poles, owner)
        elseif kind == "battery" then
            insert(c.cells, owner)
        else
            insert(c.machines, {m = owner, draw = info and read(info, "targetConsumption") or nil})
        end
    end
    for _, dev in ipairs(self.poles) do
        visit(dev.object, "pole", dev)
    end
    for _, b in ipairs(self.batteries) do
        circuits.readBattery(b)
        visit(b.dev.object, "battery", b)
    end
    local okM, machines = pcall(require, "machines")
    if okM then
        for _, m in ipairs(machines.list) do
            visit(m.object, "machine", m)
        end
    end
    -- A switch has a connector on each side, each with its own circuit
    -- while the switch is off.
    for _, sw in ipairs(self.switches) do
        sw.sideEntries, sw.nsides = {}, 0
        if objects.valid(sw.dev.object) then
            local conns = call(sw.dev.object, "getPowerConnectors")
            conns = type(conns) == "table" and conns or {}
            sw.nsides = #conns
            for i, pc in ipairs(conns) do
                local circuit = call(pc, "getCircuit")
                if circuit ~= nil then
                    local c = entryFor(circuit)
                    sw.sideEntries[i] = c
                    local there = false
                    for _, other in ipairs(c.switches) do
                        there = there or other == sw
                    end
                    if not there then
                        insert(c.switches, sw)
                    end
                end
            end
        end
    end
    -- Gone: nothing on the network leads to it any more.
    for _, old in ipairs(self.list) do
        if not findEntry(found, old.object, old.key) and old.number then
            log.info("power", "Circuit ", old.number, " is gone (nothing on the network leads to it now",
                #self.switches > 0 and "; a switch may have joined it to another)" or ")")
            record(old, "gone")
        end
    end
    -- Numbered in the order they were found, kept while they last.
    table.sort(found, function(a, b)
        return (a.number or math.huge) < (b.number or math.huge)
    end)
    for i, c in ipairs(found) do
        -- Once the fuse blows the game reads 0 used, so the highest of the
        -- looks in the 10 s before says how much was wanted (a machine
        -- like the Quantum Encoder swings, and a look comes once a second).
        local wasFuse = c.fuse
        readStats(c)
        c.recent = c.recent or {}
        while c.recent[1] and now - c.recent[1].at > circuits.BEFORE_MS do
            remove(c.recent, 1)
        end
        if c.fuse and not wasFuse then
            local peak
            for _, r in ipairs(c.recent) do
                peak = math.max(peak or 0, r.used)
            end
            c.usedBeforeFuse = peak and peak > 0 and peak or nil
            c.recent = {}
        elseif not c.fuse and circuits.number(c.used) then
            insert(c.recent, {at = now, used = c.used})
        end
        c.number = i
        for _, cell in ipairs(c.cells) do
            cell.circuit = i
        end
        if c.new then
            c.new = nil
            log.info("power", "Found circuit ", i, ": ", circuits.mw(c.used), " used of ", circuits.mw(c.capacity),
                c.fuse and ", fuse blown" or "")
            record(c, "found")
        elseif c.fuse ~= wasFuse then
            if c.fuse then
                log.warn("power", "Circuit ", i, ": the fuse blew (", circuits.fuseText(c), ")")
            else
                log.info("power", "Circuit ", i, ": the fuse is back on")
            end
            record(c, "fuse", {value = c.fuse and "blown" or "ok"})
        end
    end
    self.list = found
    for _, sw in ipairs(self.switches) do
        sw.sides = {}
        for i = 1, math.max(sw.nsides or 0, 2) do
            local c = sw.sideEntries and sw.sideEntries[i]
            sw.sides[i] = c and c.number or false
        end
        sw.sideEntries = nil
        circuits.readSwitch(sw)
    end
end

--- How far back a blown fuse looks for what was used.
circuits.BEFORE_MS = 10000

--- "up to 10.7 GW used in the 10 s before; its machines can draw 21.5 GW at
--- most; 15 GW capacity", about a fuse that blew.
function circuits.fuseText(c)
    return (c.usedBeforeFuse and ("up to " .. circuits.mw(c.usedBeforeFuse) .. " used in the " ..
               math.floor(circuits.BEFORE_MS / 1000) .. " s before; ") or "") .. "its machines can draw " ..
               circuits.mw(c.max) .. " at most; " .. circuits.mw(c.capacity) .. " capacity"
end

--- Driver API: a pole was found.
function circuits.addPole(self, dev)
    insert(self.poles, dev)
    self:refresh(true)
    local c
    for _, entry in ipairs(self.list) do
        for _, p in ipairs(entry.poles) do
            if p == dev then
                c = entry
            end
        end
    end
    log.status("OK", "power", "Found ", circuits.poleName(dev), " ", dev.name,
        c and (" on circuit " .. c.number) or " (on no circuit)")
end

--- Driver API: a pole is gone.
function circuits.removePole(self, dev)
    for i, p in ipairs(self.poles) do
        if p == dev then
            remove(self.poles, i)
            log.status("WARN", "power", circuits.poleName(dev), " ", dev.name, " was removed")
            break
        end
    end
    self:refresh(true)
end

--- "Power Pole Mk1", "Power Pole Wall Double", "Power Tower", from the type.
function circuits.poleName(dev)
    local t = (dev.type or ""):gsub("^Build_", ""):gsub("_C$", "")
    t = t:gsub("_", " "):gsub("(%l)(%u)", "%1 %2"):gsub("Mk(%d)", " Mk%1"):gsub("%s+", " ")
    return (t:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- Reads one battery's numbers, and logs when its status settles on a new
--- one (it has to hold for STEADY_MS, so idle and charging taking turns
--- doesn't flood the log).
circuits.STEADY_MS = 3000
function circuits.readBattery(b)
    local o = b.dev.object
    if not objects.valid(o) then
        return
    end
    b.store = read(o, "powerStore")
    b.fraction = circuits.number(read(o, "powerStorePercent"))
    b.full = circuits.number(read(o, "timeUntilFull"))
    b.empty = circuits.number(read(o, "timeUntilEmpty"))
    local status = circuits.BATTERY_STATUS[read(o, "batteryStatus")] or "?"
    local now = computer.millis()
    if status ~= b.status then
        if b.pending ~= status then
            b.pending, b.pendingAt = status, now
        end
        if b.status == nil or now - b.pendingAt >= circuits.STEADY_MS then
            local first = b.status == nil
            b.status, b.pending = status, nil
            if not first then
                log.info("power", b.dev.name, ": ", status, " (", circuits.mwh(b.store), ", ",
                    ("%d%%"):format(math.floor((b.fraction or 0) * 100 + 0.5)), ")")
                record({number = b.circuit}, "battery", {value = status, battery = b})
            end
        end
    else
        b.pending = nil
    end
end

--- Driver API: a battery was found.
function circuits.addBattery(self, dev)
    local b = {dev = dev}
    insert(self.batteries, b)
    self:refresh(true)
    local on
    for _, c in ipairs(self.list) do
        for _, cell in ipairs(c.cells) do
            if cell == b then
                on = c.number
            end
        end
    end
    b.circuit = on
    log.status("OK", "power", "Found Battery ", dev.name, ": ", circuits.mwh(b.store), " (",
        ("%d%%"):format(math.floor((b.fraction or 0) * 100 + 0.5)), "), ", b.status or "?",
        on and (", on circuit " .. on) or "")
end

--- Driver API: a battery is gone.
function circuits.removeBattery(self, dev)
    for i, b in ipairs(self.batteries) do
        if b.dev == dev then
            remove(self.batteries, i)
            log.status("WARN", "power", "Battery ", dev.name, " was removed")
            break
        end
    end
    self:refresh(true)
end

circuits.buildingName = circuits.poleName

--- "between circuit 1 and nothing", "circuit 1 on both sides".
function circuits.sidesText(sw)
    local a, b = sw.sides and sw.sides[1], sw.sides and sw.sides[2]
    local function one(n)
        return n and ("circuit " .. n) or "nothing"
    end
    if a and a == b then
        return "circuit " .. a .. " on both sides"
    end
    return "between " .. one(a) .. " and " .. one(b)
end

--- 'sw0 "Pumps"', or sw0 when it has no name.
function circuits.switchName(sw)
    return sw.dev.name .. (sw.tag and sw.tag ~= "" and (' "' .. sw.tag .. '"') or "")
end

-- How long a change this computer asked for still counts as its own.
local OWN_MS = 5000

--- Reads one switch: on or off, its priority and its name, and logs
--- changes (a priority switch also turns off by itself when power runs
--- short).
function circuits.readSwitch(sw)
    local o = sw.dev.object
    if not objects.valid(o) then
        return
    end
    local on = read(o, "isSwitchOn") == true
    if read(o, "hasBuildingTag") == true then
        local tag = read(o, "buildingTag")
        sw.tag = type(tag) == "string" and tag ~= "" and tag or nil
    end
    local priority = sw.isPriority and read(o, "priority") or nil
    local now = computer.millis()
    local ours = sw.wanted ~= nil and now - (sw.wantedAt or 0) < OWN_MS
    local where = {number = sw.sides and (sw.sides[1] or sw.sides[2]) or nil}
    if sw.on ~= nil and on ~= sw.on then
        if ours and sw.wanted == on then
            log.info("power", circuits.switchName(sw), ": turned ", on and "on" or "off", " by this computer")
        elseif not on and sw.isPriority then
            log.warn("power", circuits.switchName(sw), ": turned off, not by this computer (a priority switch ",
                "turns off by itself when its circuit runs short of power)")
        else
            log.info("power", circuits.switchName(sw), ": turned ", on and "on" or "off", ", not by this computer")
        end
        record(where, "switch", {value = on and "on" or "off", switch = sw})
    end
    if sw.priority ~= nil and priority ~= nil and priority ~= sw.priority then
        log.info("power", circuits.switchName(sw), ": priority ", tostring(priority), " (was ",
            tostring(sw.priority), ")")
        record(where, "priority", {value = priority, switch = sw})
    end
    if ours and sw.wanted == on then
        sw.wanted = nil
    end
    sw.on, sw.priority = on, priority
end

--- Driver API: a switch was found.
function circuits.addSwitch(self, dev)
    local sw = {dev = dev}
    sw.isPriority = (dev.type or ""):find("Priority") ~= nil
    if classes and classes.CircuitSwitchPriority then
        local ok, yes = pcall(function()
            return dev.object:isA(classes.CircuitSwitchPriority)
        end)
        if ok then
            sw.isPriority = yes == true
        end
    end
    insert(self.switches, sw)
    self:refresh(true)
    log.status("OK", "power", "Found ", circuits.buildingName(dev), " ", circuits.switchName(sw), ": ",
        sw.on and "on" or "off", sw.priority ~= nil and (", priority " .. tostring(sw.priority)) or "", ", ",
        circuits.sidesText(sw))
end

--- Driver API: a switch is gone.
function circuits.removeSwitch(self, dev)
    for i, sw in ipairs(self.switches) do
        if sw.dev == dev then
            remove(self.switches, i)
            log.status("WARN", "power", circuits.buildingName(dev), " ", dev.name, " was removed")
            break
        end
    end
    self:refresh(true)
end

--- Turns a switch on or off. The game may take a moment to show it, so
--- the caller looks again; true, or false and why.
function circuits.setSwitch(self, sw, on)
    local ok, err = pcall(function()
        return sw.dev.object:setIsSwitchOn(on == true)
    end)
    if not ok then
        return false, tostring(err)
    end
    sw.wanted, sw.wantedAt = on == true, computer.millis()
    self:refresh(true)
    return true
end

--- Puts a priority switch in a priority group; true, or false and why.
function circuits.setPriority(self, sw, n)
    if not sw.isPriority then
        return false, "it isn't a priority switch"
    end
    local ok, err = pcall(function()
        sw.dev.object.priority = n
    end)
    if not ok then
        return false, tostring(err)
    end
    self:refresh(true)
    return true
end

--- Resets a blown fuse; true, or false and why.
function circuits.resetFuse(self, c)
    local ok, err = pcall(function()
        return c.object:resetFuse()
    end)
    if not ok then
        return false, tostring(err)
    end
    self:refresh(true)
    return true
end

return circuits
