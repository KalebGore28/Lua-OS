-- lib/scanners.lua
-- Vehicle Scanners. The vehicle_scanner driver hands them here; the scanner
-- command reads them. A scanner says when a vehicle comes in
-- (OnVehicleEnter) and when it leaves (OnVehicleExit), and has a light.
--
-- self.list: {dev, object, inside = {vehicle objects}, entered, left,
--   events = {{seq, at, what = "entered"|"left", name, vehicle}...}} (the
--   last EVENTS of them; seq counts up, so a command can tell what is new).
local objects = require("objects")
local log = require("log")

local insert, remove = table.insert, table.remove

local scanners = {
    EVENTS = 50,
    list = {}
}

-- Vehicle names, from the object's type.
local NAMES = {
    BP_Truck_C = "Truck", BP_Tractor_C = "Tractor", BP_Explorer_C = "Explorer", BP_GolfCart_C = "Factory Cart",
    BP_GolfCartGold_C = "Golden Factory Cart", BP_Locomotive_C = "Electric Locomotive",
    BP_FreightWagon_C = "Freight Car", BP_CyberWagon_C = "Cyber Wagon"
}

--- A vehicle's name for people: "Truck", or its type tidied up.
function scanners.vehicleName(vehicle)
    if vehicle == nil then
        return nil
    end
    local typeName = objects.typeName(vehicle)
    if NAMES[typeName] then
        return NAMES[typeName]
    end
    local name = typeName:gsub("^BP_", ""):gsub("^Build_", ""):gsub("_C$", ""):gsub("_", " ")
    return name
end

local function read(object, name)
    local ok, value = pcall(function()
        return object[name]
    end)
    if ok then
        return value
    end
    return nil
end

--- What can be read about a vehicle: {name, selfDriving, hasFuel, speed
--- (km/h), health (%)}; a field is nil when the vehicle can't say.
function scanners.vehicleInfo(vehicle)
    local info = {name = scanners.vehicleName(vehicle)}
    local selfDriving = read(vehicle, "isSelfDriving")
    if type(selfDriving) == "boolean" then
        info.selfDriving = selfDriving
    end
    local fuel = read(vehicle, "hasFuel")
    if type(fuel) == "boolean" then
        info.hasFuel = fuel
    end
    local speed = read(vehicle, "speed")
    if type(speed) == "number" then
        info.speed = math.abs(speed) * 0.036 -- the game measures cm/s
    end
    local health, max = read(vehicle, "health"), read(vehicle, "maxHealth")
    if type(health) == "number" and type(max) == "number" and max > 0 then
        info.health = math.floor(health / max * 100 + 0.5)
    end
    return info
end

--- A short note about a vehicle: "self-driving, 42 km/h".
function scanners.vehicleNote(info)
    local parts = {}
    if info.selfDriving ~= nil then
        insert(parts, info.selfDriving and "self-driving" or "driven")
    end
    if info.speed then
        insert(parts, ("%d km/h"):format(math.floor(info.speed + 0.5)))
    end
    if info.hasFuel == false then
        insert(parts, "out of fuel")
    end
    return table.concat(parts, ", ")
end

local seq = 0

local function record(s, what, vehicle)
    seq = seq + 1
    local info = scanners.vehicleInfo(vehicle)
    insert(s.events, {seq = seq, at = computer.millis(), what = what, name = info.name or "a vehicle", info = info})
    while #s.events > scanners.EVENTS do
        remove(s.events, 1)
    end
    log.info("scanner", s.dev.name, ": ", info.name or "a vehicle", " ", what)
end

--- The latest event number, so a command can wait for newer ones.
function scanners.seq()
    return seq
end

--- Driver API: a scanner was found.
function scanners.add(self, dev)
    insert(self.list, {dev = dev, object = dev.object, inside = {}, entered = 0, left = 0, events = {}})
    pcall(event.listen, dev.object)
    log.status("OK", "scanner", "Found ", dev.label, " ", dev.name)
end

--- Driver API: it is gone.
function scanners.remove(self, dev)
    for i, s in ipairs(self.list) do
        if objects.same(s.object, dev.object) then
            pcall(event.ignore, dev.object)
            remove(self.list, i)
            log.status("WARN", "scanner", dev.label, " ", dev.name, " was removed")
            return
        end
    end
end

function scanners.find(self, dev)
    for _, s in ipairs(self.list) do
        if objects.same(s.object, dev.object) then
            return s
        end
    end
    return nil
end

--- Driver API: a vehicle came in or left.
function scanners.event(self, dev, name, vehicle)
    local s = self:find(dev)
    if not s then
        return
    end
    if name == "OnVehicleEnter" then
        s.entered = s.entered + 1
        local known = false
        for _, v in ipairs(s.inside) do
            known = known or objects.same(v, vehicle)
        end
        if not known then
            insert(s.inside, vehicle)
        end
        record(s, "entered", vehicle)
    elseif name == "OnVehicleExit" then
        s.left = s.left + 1
        for i = #s.inside, 1, -1 do
            if objects.same(s.inside[i], vehicle) then
                remove(s.inside, i)
            end
        end
        record(s, "left", vehicle)
    end
end

--- The vehicles in a scanner now. Checked against the scanner itself:
--- getLastVehicle() is nil once every vehicle has left, in case a leave
--- was missed.
function scanners.inside(s)
    local ok, last = pcall(function()
        return s.object:getLastVehicle()
    end)
    if ok and last == nil and #s.inside > 0 then
        s.inside = {}
    end
    return s.inside
end

return scanners
