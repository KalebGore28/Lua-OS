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
-- And with a Coal Generator and a Biomass Burner (2026-12-19,
-- /root/probe-generator.lua): FicsIt-Networks 1.3.0 has no generator class;
-- they are Factory (Build_GeneratorCoal_C, Build_GeneratorBiomass_Automated_C),
-- found by lib/modules/power/generator.lua. progress and cycleTime stay 0.
-- Their PowerInfo has dynProduction (MW made now) and maxDynProduction (the
-- most it can make now: it follows the clock speed, 187.5 MW for coal at
-- 250% and 37.5 at 50%, and is 0 on standby); baseProduction 0, hasPower
-- false. getInventories(): the fuel (a coal generator's has Coal and Water,
-- in litres) and the power shard slots. A coal generator burned its fuel at
-- full output; a biomass burner holding fuel made 0 MW while the circuit
-- had plenty (it burns only what is wanted), so that is "standing by".
-- With the other power taken away it made what the circuit lacked (60.75 MW
-- of its 75, the coal generator making 187.5 of 248 used) and its fuel
-- went down. While the fuse is blown both read 0 now and 0 at most.
--
-- Watching (2026-12-19): the circuits are read every second only while a
-- program subscribed to a power device (the power drivers are on demand,
-- see lib/devices.lua; circuits:subscribe takes them all). The power
-- command reads them itself when it runs. A refresh after a gap (GAP_MS)
-- reads everything again, as a forced one does, and forgets what was used
-- before (for a fuse that blows: see BEFORE_MS); a change that happened
-- in the gap (a fuse, a switch) is logged when it is found.
--
-- self.list: {number, key, object, made, used, capacity, max, fuse (true =
--   blown), batteries = {store, capacity, fraction, input, full, empty} or
--   nil, poles = {dev...}, machines = {{m, draw, ...}...} (each machine's m.power), cells = {battery...},
--   switches = {switch...}, generators = {generator...}}
-- self.batteries: {dev, store, capacity, fraction, status, full, empty}
-- self.switches: {dev, on, priority (priority switches), tag, sides = {circuit
--   number or false, ...}}
-- self.generators: {dev, name, made (MW now), most (MW it can make now),
--   fuel = {items}, water (litres or nil), state, circuit (number)}
local objects = require("objects")
local log = require("log")

local insert, remove = table.insert, table.remove

local circuits = {
    EVENTS = 100,
    REFRESH_MS = 1000,
    STANDBY_MS = 5000, -- how often a still generator's standby is read again (see readGenerator)
    SWITCH_MS = 5000, -- how often a switch's isSwitchOn is read again (see readSwitch)
    MACHINE_MS = 10000, -- how often each machine's circuit and draw are read again (see refresh)
    GAP_MS = 3000, -- a refresh this long after the last one starts afresh (nobody was watching)
    poles = {}, -- pole devices (from the driver)
    batteries = {}, -- batteries (from the driver): {dev, store, ...}
    switches = {}, -- power switches (from the driver): {dev, on, ...}
    generators = {}, -- generators (from the driver): {dev, made, most, ...}
    list = {},
    events = {}
}

local read, call = objects.read, objects.call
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

-- The entry for a circuit, by its key (tostring: the same for every handle
-- to one circuit, see objects.key). objects.same compares the same keys,
-- so asking it too only cost two more trips into the game for every entry
-- that wasn't the one.
local function findEntry(list, circuit, key)
    if key == "?" then
        return nil
    end
    for _, c in ipairs(list) do
        if c.key == key then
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
    -- What Alien Power Augmenters add to it (in MW, and 0.3 for 30%).
    c.boost, c.boostFraction = circuits.number(read(o, "productionBoost")), circuits.number(read(o,
        "productionBoostPercent"))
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
    -- After a gap what was read is old: read it all again.
    local gap = self.refreshed ~= nil and now - self.refreshed >= self.GAP_MS
    if gap then
        force = true
        for _, c in ipairs(self.list) do
            c.recent = nil
        end
    end
    self.refreshed = now
    local found = {}
    local function entryFor(circuit, key)
        if key == nil then
            local okKey, text = pcall(tostring, circuit)
            key = okKey and text or "?"
        end
        local c = findEntry(found, circuit, key)
        if not c then
            c = findEntry(self.list, circuit, key) or {key = key, object = circuit, new = true}
            c.object, c.key = circuit, key
            c.poles, c.machines, c.cells, c.switches, c.generators = {}, {}, {}, {}, {}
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
        elseif kind == "generator" then
            insert(c.generators, owner)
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
    for _, g in ipairs(self.generators) do
        circuits.readGenerator(g)
        visit(g.dev.object, "generator", g)
    end
    -- Machines: which circuit each is on (and what it draws) takes six trips
    -- into the game and seldom changes, and even going over every machine
    -- in Lua costs (seen in-game: 9 ms a second for 26 machines, FicsIt
    -- Lua being slow). So each machine keeps what was read (m.power), the
    -- machines are kept grouped by circuit (self.machineGroups), and a
    -- refresh only hands each circuit its group. A forced refresh reads
    -- every machine again; otherwise a share of them is read each time, in
    -- turn, so each is read every MACHINE_MS. The groups are made again
    -- only when a machine is on another circuit than before, machines came
    -- or went, or a switch changed (machinesStale).
    local okM, machines = pcall(require, "machines")
    if okM then
        local list = machines.list
        local regroup = self.machinesStale or machines.version ~= self.machineVersion or self.machineGroups == nil
        self.machinesStale = nil
        local function readMachine(m)
            local p = m.power
            local circuit, info
            if objects.valid(m.object) then
                circuit, info = circuitOf(m.object)
            end
            if circuit == nil then
                regroup = regroup or p ~= nil
                m.power = nil
                return
            end
            local okKey, key = pcall(tostring, circuit)
            key = okKey and key or "?"
            local draw = info and read(info, "targetConsumption") or nil
            if p and p.key == key then
                p.circuit, p.draw = circuit, draw
            else
                m.power = {m = m, circuit = circuit, key = key, draw = draw}
                regroup = true
            end
        end
        if force then
            for _, m in ipairs(list) do
                readMachine(m)
            end
        else
            if regroup then
                for _, m in ipairs(list) do
                    if m.power == nil then
                        readMachine(m) -- new, or lost its circuit: read it now
                    end
                end
            end
            local n = #list
            if n > 0 then
                local share = math.ceil(n * self.REFRESH_MS / circuits.MACHINE_MS)
                local at = self.machineCursor or 0
                for _ = 1, math.min(share, n) do
                    at = at % n + 1
                    readMachine(list[at])
                end
                self.machineCursor = at
            end
        end
        if regroup then
            -- In the order of the machines, so circuits get the same
            -- numbers each boot.
            local groups, byKey = {}, {}
            for _, m in ipairs(list) do
                local p = m.power
                if p then
                    local g = byKey[p.key]
                    if not g then
                        g = {key = p.key, machines = {}}
                        byKey[p.key] = g
                        insert(groups, g)
                    end
                    insert(g.machines, p)
                end
            end
            self.machineGroups, self.machineVersion = groups, machines.version
        end
        for _, g in ipairs(self.machineGroups) do
            local c = entryFor(g.machines[1].circuit, g.key)
            c.machines = g.machines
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
        for _, g in ipairs(c.generators) do
            g.circuit = i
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
        -- A switch that is on joins its sides into one grid, and each side
        -- then reads the whole grid's numbers; off, they part. When that
        -- changes, the switch is read at once (see readSwitch).
        local a, b = sw.sideEntries and sw.sideEntries[1], sw.sideEntries and sw.sideEntries[2]
        local joined = a ~= nil and b ~= nil and a.capacity == b.capacity and a.used == b.used and
                           a.made == b.made
        if sw.joined ~= nil and joined ~= sw.joined then
            sw.onStale = true
        end
        sw.joined = joined
        sw.sideEntries = nil
        circuits.readSwitch(sw, force)
    end
end

--- Subscribes to every power device (lib/devices.lua), so the circuits
--- are read every second for as long as the process runs (or until each is
--- given back with devices:unsubscribe). The subscriptions, in a list.
function circuits.subscribe(self)
    local devices = require("devices")
    local subs = {}
    for _, dev in ipairs(devices.list) do
        if dev.driver and dev.driver.ondemand and dev.driver.tick and
            (dev.driver.name == "power_pole" or dev.driver.name == "power_switch" or dev.driver.name == "generator" or
                dev.driver.name == "battery") then
            insert(subs, devices:subscribe(dev))
        end
    end
    return subs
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

-- Generator names, from the type.
local GENERATORS = {
    Build_GeneratorBiomass_Automated_C = "Biomass Burner", Build_GeneratorBiomass_C = "Biomass Burner",
    Build_GeneratorIntegratedBiomass_C = "Biomass Burner (HUB)", Build_GeneratorCoal_C = "Coal Generator",
    Build_GeneratorFuel_C = "Fuel Generator", Build_GeneratorNuclear_C = "Nuclear Power Plant",
    Build_GeneratorGeoThermal_C = "Geothermal Generator", Build_AlienPowerBuilding_C = "Alien Power Augmenter"
}
-- The Alien Power Augmenter (seen in-game 2026-12-19): a Factory whose
-- power connection gives baseProduction 500 MW (dynProduction stays 0) and
-- boosts its whole circuit (PowerCircuit.productionBoost, 30% with Alien
-- Power Matrix in it). It burns one matrix a cycle (cycleTime 12 s), works
-- without one, and has no standby.
local AUGMENTER = {Build_AlienPowerBuilding_C = true}
circuits.AUGMENTER = AUGMENTER
-- The ones that need water as well as fuel; and the one that needs neither.
local NEEDS_WATER = {Build_GeneratorCoal_C = true, Build_GeneratorNuclear_C = true}
local NO_FUEL = {Build_GeneratorGeoThermal_C = true, Build_AlienPowerBuilding_C = true}

--- "Coal Generator", or the type tidied up.
function circuits.generatorName(dev)
    return GENERATORS[dev.type or ""] or circuits.poleName(dev)
end

-- An inventory's items: {name, count, max, form}, empty slots left
-- out.
local function stacks(inv)
    local found = {}
    local size = tonumber(read(inv, "size")) or 0
    for i = 0, size - 1 do
        local s = call(inv, "getStack", i)
        local item = s ~= nil and read(s, "item") or nil
        local itype = item ~= nil and read(item, "type") or nil
        local count = s ~= nil and read(s, "count") or 0
        if itype ~= nil and type(count) == "number" and count > 0 then
            insert(found, {name = tostring(read(itype, "name") or "?"), count = count, max = read(itype, "max"),
                           form = read(itype, "form")})
        end
    end
    return found
end

-- What each fuel gives, in MJ an item (a fluid: MJ a cubic metre), as the
-- game's own descriptors have it. FicsIt-Networks 1.3.0 can't say: its
-- ItemType.energy returns the item's form (1 solid, 2 fluid) instead.
-- A fuel missing here gets no "lasts" rather than a wrong one.
local FUEL_MJ = {
    ["Leaves"] = 15, ["Wood"] = 100, ["Mycelia"] = 20, ["Biomass"] = 180, ["Solid Biofuel"] = 450,
    ["Packaged Liquid Biofuel"] = 750, ["Coal"] = 300, ["Compacted Coal"] = 630, ["Petroleum Coke"] = 180,
    ["Packaged Fuel"] = 750, ["Packaged Turbofuel"] = 2000, ["Fuel"] = 750, ["Liquid Biofuel"] = 750,
    -- The packager's recipes: 2 m³ of Rocket Fuel make 1 package, 4 m³ of
    -- Ionized Fuel 2 packages.
    ["Packaged Rocket Fuel"] = 7200, ["Packaged Ionized Fuel"] = 10000,
    ["Turbofuel"] = 2000, ["Rocket Fuel"] = 3600, ["Ionized Fuel"] = 5000, ["Uranium Fuel Rod"] = 750000,
    ["Plutonium Fuel Rod"] = 1500000, ["Ficsonium Fuel Rod"] = 150000
}
circuits.FUEL_MJ = FUEL_MJ

-- How long a change this computer asked for still counts as its own.
local GENERATOR_OWN_MS = 5000

--- Reads one generator: what it makes now and at most, its fuel and water,
--- and its state (working, standing by, paused, out of fuel, no water),
--- logged once it holds for STEADY_MS.
function circuits.readGenerator(g)
    local o = g.dev.object
    if not objects.valid(o) then
        return
    end
    local conns = call(o, "getPowerConnectors")
    local pc = type(conns) == "table" and conns[1] or nil
    local info = pc ~= nil and call(pc, "getPower") or nil
    g.made = info ~= nil and circuits.number(read(info, "dynProduction")) or nil
    g.most = info ~= nil and circuits.number(read(info, "maxDynProduction")) or nil
    g.augmenter = AUGMENTER[g.dev.type or ""] == true
    if g.augmenter then
        g.made = info ~= nil and circuits.number(read(info, "baseProduction")) or nil
        g.most = g.made
    end
    -- standby is read on the game's own thread, so each read waits for the
    -- next frame (see machines.STANDBY_MS): a generator that makes power
    -- isn't paused, and a still one is read again at most every
    -- STANDBY_MS, or at once after this computer paused or started it.
    local now = computer.millis()
    if g.augmenter then
        g.standby = false -- it has none
    elseif g.made and g.made > 0.01 then
        g.standby, g.standbyAt = false, now
    elseif g.standbyStale or not g.standbyAt or now - g.standbyAt >= circuits.STANDBY_MS then
        g.standby, g.standbyAt, g.standbyStale = read(o, "standby") == true, now, nil
    end
    local circuit = pc ~= nil and call(pc, "getCircuit") or nil
    g.fuse = circuit ~= nil and read(circuit, "isFuesed") == true
    -- The fuel inventory is the one that doesn't hold power shards.
    local shards = read(o, "potentialInventory")
    g.fuel, g.water = {}, nil
    for _, inv in ipairs(call(o, "getInventories") or {}) do
        if not (shards ~= nil and objects.same(inv, shards)) then
            for _, it in ipairs(stacks(inv)) do
                if it.name == "Water" then
                    g.water = (g.water or 0) + it.count
                else
                    insert(g.fuel, it)
                end
            end
        end
    end
    -- How long the fuel in it lasts at what it makes now (MW is MJ a second;
    -- a fluid's count is in litres).
    local energy, known = 0, #g.fuel > 0
    for _, it in ipairs(g.fuel) do
        local mj = FUEL_MJ[it.name]
        if mj then
            energy = energy + mj * ((it.form == 2 or it.form == 3) and it.count / 1000 or it.count)
        else
            known = false
        end
    end
    g.lasts = known and g.made and g.made > 0.01 and energy > 0 and energy / g.made or nil
    if g.augmenter then
        -- One matrix a cycle.
        local cycle, count = read(o, "cycleTime"), 0
        for _, it in ipairs(g.fuel) do
            count = count + it.count
        end
        g.lasts = type(cycle) == "number" and cycle > 0 and count > 0 and count * cycle or nil
    end
    local t = g.dev.type or ""
    local state
    if g.standby then
        state = "paused"
    elseif g.fuse then
        state = "fuse blown"
    elseif g.made and g.made > 0.01 then
        state = "working"
    elseif #g.fuel == 0 and not NO_FUEL[t] then
        state = "out of fuel"
    elseif NEEDS_WATER[t] and not g.water then
        state = "no water"
    else
        -- It has what it needs but nothing is wanted of it (a biomass
        -- burner saves its fuel then).
        state = "standing by"
    end
    now = computer.millis()
    -- A pause, a blown fuse and running again after a pause show at once;
    -- other changes once they have held for STEADY_MS (a burner between
    -- two loads of fuel doesn't flicker out of fuel).
    local quick = state == "paused" or state == "fuse blown" or (state == "working" and g.state == "paused")
    if state ~= g.state then
        if g.pending ~= state then
            g.pending, g.pendingAt = state, now
        end
        if g.state == nil or quick or now - g.pendingAt >= circuits.STEADY_MS then
            local first = g.state == nil
            g.state, g.pending = state, nil
            if not first then
                local log_ = (state == "out of fuel" or state == "no water") and log.warn or log.info
                -- A change this computer asked for in the last OWN_MS + STEADY_MS.
                local ours = g.changedAt and now - g.changedAt < GENERATOR_OWN_MS + circuits.STEADY_MS
                log_("power", g.dev.name, " (", g.name, "): ", state,
                    ours and (state == "paused" or state == "working" or state == "standing by") and
                        " (by this computer)" or "")
                record({number = g.circuit}, "generator", {value = state, generator = g})
            end
        end
    else
        g.pending = nil
    end
end

--- Driver API: a generator was found.
function circuits.addGenerator(self, dev)
    local g = {dev = dev, name = circuits.generatorName(dev)}
    insert(self.generators, g)
    self:refresh(true)
    log.status("OK", "power", "Found ", g.name, " ", dev.name, ": ", g.state or "?", ", ", circuits.mw(g.made),
        " of ", circuits.mw(g.most), g.circuit and (", on circuit " .. g.circuit) or "")
end

--- Driver API: a generator is gone.
function circuits.removeGenerator(self, dev)
    for i, g in ipairs(self.generators) do
        if g.dev == dev then
            remove(self.generators, i)
            log.status("WARN", "power", g.name, " ", dev.name, " was removed")
            break
        end
    end
    self:refresh(true)
end

--- Pauses (standby) or runs a generator; true, or false and why.
function circuits.setGeneratorStandby(self, g, on)
    if g.augmenter then
        return false, "an Alien Power Augmenter can't be paused (the game has no standby for it)"
    end
    local ok, err = pcall(function()
        g.dev.object.standby = on == true
    end)
    if not ok then
        return false, tostring(err)
    end
    g.standbyStale = true
    g.changedAt = computer.millis()
    log.info("power", g.dev.name, " (", g.name, "): ", on and "pause" or "start", " asked by this computer")
    self:refresh(true)
    return true
end

--- Sets a generator's clock speed (1 = 100%); true, or false and why.
function circuits.setGeneratorClock(self, g, p)
    local o = g.dev.object
    local lo, hi = read(o, "minPotential"), read(o, "maxPotential")
    if read(o, "canChangePotential") == false then
        return false, "its clock speed can't be changed"
    end
    if type(lo) == "number" and type(hi) == "number" and (p < lo - 1e-6 or p > hi + 1e-6) then
        return false, ("its clock speed goes from %d%% to %d%%%s"):format(math.floor(lo * 100 + 0.5),
            math.floor(hi * 100 + 0.5), hi <= 1 and " (power shards raise it)" or "")
    end
    -- One number, always (a call with too few crashes the game).
    local ok, err = pcall(function()
        o:setPotential(p)
    end)
    if not ok then
        return false, tostring(err)
    end
    g.changedAt = computer.millis()
    log.info("power", g.dev.name, " (", g.name, "): clock speed ", math.floor(p * 100 + 0.5),
        "% asked by this computer")
    self:refresh(true)
    return true
end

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
--- short). isSwitchOn waits for the game's next frame (about 16 ms, seen
--- in-game: 5% of a computer's time for two switches read every second),
--- so unless `force` it is read again only every SWITCH_MS, after this
--- computer set the switch, or when its two sides join or part (refresh
--- sets onStale); the rest is read each time.
function circuits.readSwitch(sw, force)
    local o = sw.dev.object
    if not objects.valid(o) then
        return
    end
    local now = computer.millis()
    local on = sw.on
    local asked = sw.wanted ~= nil and now - (sw.wantedAt or 0) < OWN_MS
    if force or on == nil or sw.onStale or asked or not sw.onAt or now - sw.onAt >= circuits.SWITCH_MS then
        on = read(o, "isSwitchOn") == true
        sw.onAt, sw.onStale = now, nil
    end
    if read(o, "hasBuildingTag") == true then
        local tag = read(o, "buildingTag")
        sw.tag = type(tag) == "string" and tag ~= "" and tag or nil
    end
    local priority = sw.isPriority and read(o, "priority") or nil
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
        -- Machines may be on another circuit now.
        circuits.machinesStale = true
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
