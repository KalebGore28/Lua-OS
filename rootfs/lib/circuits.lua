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
--     circuit; batteries are batteryStore, batteryCapacity, batteryIn,
--     batteryOut and batteryTimeUntilFull/Empty (read only when
--     hasBatteries is true, as they are untested).
--
-- self.list: {number, key, object, made, used, capacity, max, fuse (true =
--   blown), batteries = {store, capacity, percent, input, output, full, empty}
--   or nil, poles = {dev...}, machines = {{m, draw}...}}
local objects = require("objects")
local log = require("log")

local insert, remove = table.insert, table.remove

local circuits = {
    EVENTS = 100,
    REFRESH_MS = 1000,
    poles = {}, -- pole devices (from the driver)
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
        b.percent = read(o, "batteryStorePercent")
        b.input, b.output = read(o, "batteryIn"), read(o, "batteryOut")
        b.full, b.empty = read(o, "batteryTimeUntilFull"), read(o, "batteryTimeUntilEmpty")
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
    local function visit(object, kind, owner)
        if not objects.valid(object) then
            return
        end
        local circuit, info = circuitOf(object)
        if circuit == nil then
            return
        end
        local okKey, key = pcall(tostring, circuit)
        key = okKey and key or "?"
        local c = findEntry(found, circuit, key)
        if not c then
            c = findEntry(self.list, circuit, key) or {key = key, object = circuit, new = true}
            c.object, c.key = circuit, key
            c.poles, c.machines = {}, {}
            insert(found, c)
        end
        if kind == "pole" then
            insert(c.poles, owner)
        else
            insert(c.machines, {m = owner, draw = info and read(info, "targetConsumption") or nil})
        end
    end
    for _, dev in ipairs(self.poles) do
        visit(dev.object, "pole", dev)
    end
    local okM, machines = pcall(require, "machines")
    if okM then
        for _, m in ipairs(machines.list) do
            visit(m.object, "machine", m)
        end
    end
    -- Gone: no pole or machine leads to it any more.
    for _, old in ipairs(self.list) do
        if not findEntry(found, old.object, old.key) and old.number then
            log.info("power", "Circuit ", old.number, " is gone (no pole or machine on the network leads to it)")
            record(old, "gone")
        end
    end
    -- Numbered in the order they were found, kept while they last.
    table.sort(found, function(a, b)
        return (a.number or math.huge) < (b.number or math.huge)
    end)
    for i, c in ipairs(found) do
        local wasFuse = c.fuse
        readStats(c)
        c.number = i
        if c.new then
            c.new = nil
            log.info("power", "Found circuit ", i, ": ", circuits.mw(c.used), " used of ", circuits.mw(c.capacity),
                c.fuse and ", fuse blown" or "")
            record(c, "found")
        elseif c.fuse ~= wasFuse then
            if c.fuse then
                log.warn("power", "Circuit ", i, ": the fuse blew (", circuits.mw(c.used), " used, ",
                    circuits.mw(c.max), " at most, ", circuits.mw(c.capacity), " capacity)")
            else
                log.info("power", "Circuit ", i, ": the fuse is back on")
            end
            record(c, "fuse", {value = c.fuse and "blown" or "ok"})
        end
    end
    self.list = found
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
