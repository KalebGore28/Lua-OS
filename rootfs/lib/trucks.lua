-- lib/trucks.lua
-- Truck Stations and Fluid Truck Stations, and the vehicles that dock at
-- them. The truck_station driver hands the stations here; the truck
-- command reads them.
--
-- A truck station sends no signals (FicsIt-Networks 1.3.0 gives
-- DockingStation none), and vehicles are not on the network, so the driver
-- looks once a second at what each station has docked (getDocked: one trip
-- into the game a station). It holds a vehicle only while loading or
-- unloading it, about ten seconds a visit. A vehicle seen docked is kept,
-- so the truck command can read its fuel, cargo and speed anywhere on the
-- road afterwards.
--
-- self.stations: {dev, object, fluid, load, docked = {vehicle, truck, at}
--   or nil, arrived, left, events = {{seq, at, what = "arrived"|"left",
--   truck (its number), stayed (ms)}...}} (the last EVENTS of them).
-- self.trucks: {object, key, number, kind, seen (ms), station (the last
--   one), docked (true while docked)}, in the order they were first seen.
local objects = require("objects")
local log = require("log")

local insert, remove, concat = table.insert, table.remove, table.concat
local read, call = objects.read, objects.call

local trucks = {
    EVENTS = 50,
    stations = {},
    trucks = {},
    byKey = {}
}

local KINDS = {BP_Truck_C = "Truck", BP_Tractor_C = "Tractor", BP_Explorer_C = "Explorer",
               BP_GolfCart_C = "Factory Cart", BP_GolfCartGold_C = "Golden Factory Cart"}

--- A vehicle's kind for people: "Truck", "Tractor", or its type tidied up.
function trucks.kind(vehicle)
    local t = objects.internalType(vehicle) or objects.typeName(vehicle)
    return KINDS[t] or (t:gsub("^BP_", ""):gsub("_C$", ""):gsub("_", " "))
end

local seq = 0

--- The latest event number, so a command can wait for newer ones.
function trucks.seq()
    return seq
end

local function record(s, what, truck, stayed)
    seq = seq + 1
    insert(s.events, {seq = seq, at = computer.millis(), what = what, truck = truck, stayed = stayed})
    while #s.events > trucks.EVENTS do
        remove(s.events, 1)
    end
end

--- The truck for a vehicle, added the first time it is seen.
function trucks.truck(self, vehicle)
    local k = objects.key(vehicle)
    if not k then
        return nil
    end
    local t = self.byKey[k]
    if not t then
        t = {object = vehicle, key = k, number = #self.trucks + 1, kind = trucks.kind(vehicle)}
        insert(self.trucks, t)
        self.byKey[k] = t
    end
    return t
end

--- The trucks seen so far that still exist (a dismantled one is dropped;
--- the others keep their numbers).
function trucks.list(self)
    local found = {}
    for _, t in ipairs(self.trucks) do
        if objects.valid(t.object) then
            insert(found, t)
        elseif not t.gone then
            t.gone = true
            self.byKey[t.key] = nil
        end
    end
    return found
end

function trucks.find(self, dev)
    for _, s in ipairs(self.stations) do
        if s.dev == dev then
            return s
        end
    end
    return nil
end

--- What a station is for people: "items, loads" or "fluid, unloads".
function trucks.stationKind(s)
    return (s.fluid and "fluid" or "items") .. ", " .. (s.load and "loads" or "unloads")
end

local function look(self, s)
    local vehicle = call(s.object, "getDocked")
    local d = s.docked
    if d and (vehicle == nil or not objects.same(vehicle, d.vehicle)) then
        s.docked = nil
        s.left = s.left + 1
        d.truck.docked = nil
        d.truck.seen = computer.millis()
        record(s, "left", d.truck.number, computer.millis() - d.at)
        d = nil
    end
    if vehicle ~= nil and d == nil then
        local t = self:truck(vehicle)
        if t then
            s.docked = {vehicle = vehicle, truck = t, at = computer.millis()}
            t.station, t.docked, t.seen = s, true, computer.millis()
            s.arrived = s.arrived + 1
            record(s, "arrived", t.number)
        end
    end
end

--- Driver API: a station was found.
function trucks.add(self, dev)
    local s = {dev = dev, object = dev.object, fluid = dev.type == "Build_FluidTruckStation_C",
               load = read(dev.object, "isLoadMode") == true, arrived = 0, left = 0, events = {}}
    insert(self.stations, s)
    look(self, s)
    log.status("OK", "truck", "Found ", dev.label, " ", dev.name, " (", trucks.stationKind(s), ")")
end

--- Driver API: it is gone.
function trucks.remove(self, dev)
    for i, s in ipairs(self.stations) do
        if s.dev == dev then
            remove(self.stations, i)
            for _, t in ipairs(self.trucks) do
                if t.station == s then
                    t.station, t.docked = nil, nil
                end
            end
            log.status("WARN", "truck", dev.label, " ", dev.name, " was removed")
            return
        end
    end
end

--- Driver API: about once a second.
function trucks.tick(self, dev)
    local s = self:find(dev)
    if s then
        look(self, s)
    end
end

--- What an inventory holds, summed by item: {{name, count, form}...}.
--- quick: read only the first item and count the rest (a truck usually
--- carries one thing, and each slot read is a trip into the game).
function trucks.contents(inv, quick)
    local items, byName = {}, {}
    if inv == nil then
        return items
    end
    local count = tonumber(read(inv, "itemCount")) or 0
    if count <= 0 then
        return items
    end
    for i = 0, (tonumber(read(inv, "size")) or 0) - 1 do
        local st = call(inv, "getStack", i)
        local item = st and read(st, "item")
        local itype = item and read(item, "type")
        local n = st and read(st, "count")
        if itype ~= nil and type(n) == "number" and n > 0 then
            local name = tostring(read(itype, "name") or "?")
            if quick then
                insert(items, {name = name, count = count, form = read(itype, "form")})
                break
            end
            if byName[name] then
                byName[name].count = byName[name].count + n
            else
                byName[name] = {name = name, count = n, form = read(itype, "form")}
                insert(items, byName[name])
            end
        end
    end
    return items
end

--- "1194 Diamonds", "3200 m³ Nitrogen Gas".
function trucks.itemsText(items)
    local parts = {}
    for _, it in ipairs(items) do
        if it.form == 2 or it.form == 3 then
            insert(parts, ("%g m³ %s"):format(math.floor(it.count / 100 + 0.5) / 10, it.name))
        else
            insert(parts, ("%d %s"):format(it.count, it.name))
        end
    end
    return #parts > 0 and concat(parts, ", ") or "empty"
end

--- What can be read about a truck: {speed (km/h), hasFuel, fuel, cargo};
--- autopilot too when asked (that read waits for the game's next frame).
function trucks.info(t, full, autopilot)
    local v = t.object
    local info = {}
    local speed = read(v, "speed")
    info.speed = type(speed) == "number" and math.abs(speed) * 0.036 or nil -- cm/s
    info.hasFuel = read(v, "hasFuel")
    info.fuel = trucks.contents(call(v, "getFuelInv"), not full)
    info.cargo = trucks.contents(call(v, "getStorageInv"), not full)
    if autopilot then
        info.autopilot = read(v, "isAutopilotEnabled")
    end
    return info
end

return trucks
