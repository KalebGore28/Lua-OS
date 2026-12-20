-- lib/trains.lua
-- Train stations, and the trains on their tracks. The train_station driver
-- hands the stations here; the train command reads them.
--
-- A station says when a train starts docking (StartDocking: whether it
-- could, the locomotive, where it stopped), when the train is done and may
-- leave (FinishDocking), and when docking was cancelled (CancelDocking).
-- Trains are not on the network themselves: they are found through a
-- station's track graph, so a computer sees the trains on the tracks its
-- stations are on.
--
-- self.stations: {dev, object, name, docked = {train, name, at} or nil,
--   arrived, left, events = {{seq, at, what = "arrived"|"left"|"cancelled",
--   train, station, stayed (ms)}...}} (the last EVENTS of them; seq counts
--   up, so a command can tell what is new).
--
-- Reading a train costs: each property or call is a trip into the game
-- (about 0.03 ms when the game is quiet, several times that when it is
-- busy), getVehicles about six of them, and a freight car's 32 slots 32.
-- Nothing here reads anything on its own: only events and commands do.
local objects = require("objects")
local log = require("log")

local insert, remove, concat = table.insert, table.remove, table.concat
local read, call = objects.read, objects.call

local trains = {
    EVENTS = 50,
    stations = {}
}

-- Train.selfDrivingError
trains.ERRORS = {[1] = "no power", [2] = "no timetable", [3] = "its next stop is gone",
                 [4] = "its locomotives face the wrong way", [5] = "no way to its next stop"}
-- TrainPlatform.status
trains.STATUS = {[0] = "", [1] = "waiting", [2] = "loading", [3] = "unloading", [4] = "waiting to transfer",
                 [5] = "done"}
-- TrainDockingRuleSet.definition
trains.RULES = {[0] = "when one load or unload is done", [1] = "when fully loaded or unloaded"}

-- What a car or platform is, from its internal name ("BP_Locomotive_C_2146649277").
local CARS = {BP_Locomotive_C = "locomotive", BP_FreightWagon_C = "freight car"}
local PLATFORMS = {Build_TrainStation_C = "station", Build_TrainDockingStation_C = "freight",
                   Build_TrainDockingStationLiquid_C = "fluid", Build_TrainPlatformEmpty_C = "empty",
                   Build_TrainPlatformEmpty_02_C = "empty"}

local function typeOf(object)
    local name = read(object, "internalName")
    if type(name) ~= "string" then
        return nil
    end
    return (name:gsub("_%d+$", ""))
end

--- A car's kind: "locomotive", "freight car", or its type tidied up.
function trains.carKind(vehicle)
    local t = typeOf(vehicle) or "?"
    return CARS[t] or (t:gsub("^BP_", ""):gsub("_C$", ""):gsub("_", " "):lower())
end

--- A platform's kind: "station", "freight", "fluid", "empty", or its type.
function trains.platformKind(platform)
    local t = typeOf(platform) or objects.typeName(platform)
    return PLATFORMS[t] or (t:gsub("^Build_", ""):gsub("_C$", ""))
end

--- A train's name, as the game shows it.
function trains.name(train)
    local name = call(train, "getName")
    return type(name) == "string" and name ~= "" and name or "a train"
end

--- km/h, from the game's cm/s.
function trains.kmh(cms)
    return type(cms) == "number" and math.abs(cms) * 0.036 or nil
end

local seq = 0

--- The latest event number, so a command can wait for newer ones.
function trains.seq()
    return seq
end

local function record(s, what, name, stayed)
    seq = seq + 1
    insert(s.events, {seq = seq, at = computer.millis(), what = what, train = name, station = s.name, stayed = stayed})
    while #s.events > trains.EVENTS do
        remove(s.events, 1)
    end
end

function trains.find(self, dev)
    for _, s in ipairs(self.stations) do
        if s.dev == dev then
            return s
        end
    end
    return nil
end

--- Driver API: a station was found.
function trains.add(self, dev)
    local s = {dev = dev, object = dev.object, name = tostring(read(dev.object, "name") or "?"), arrived = 0,
               left = 0, events = {}}
    -- A train already docked when the computer started.
    local loco = call(dev.object, "getDockedLocomotive")
    local train = loco and call(loco, "getTrain")
    if train then
        s.docked = {train = train, name = trains.name(train), at = computer.millis()}
    end
    insert(self.stations, s)
    pcall(event.listen, dev.object)
    log.status("OK", "train", "Found ", dev.label, " ", dev.name, " (", s.name, ")")
end

--- Driver API: it is gone.
function trains.remove(self, dev)
    for i, s in ipairs(self.stations) do
        if s.dev == dev then
            pcall(event.ignore, dev.object)
            remove(self.stations, i)
            log.status("WARN", "train", dev.label, " ", dev.name, " (", s.name, ") was removed")
            return
        end
    end
end

--- Driver API: a train came, finished, or gave up.
function trains.event(self, dev, name, ok, loco)
    local s = self:find(dev)
    if not s then
        return
    end
    s.name = tostring(read(s.object, "name") or s.name)
    if name == "StartDocking" then
        local train = loco and call(loco, "getTrain")
        local trainName = train and trains.name(train) or "a train"
        if ok == false then
            record(s, "cancelled", trainName)
            log.warn("train", trainName, " could not dock at ", s.name)
            return
        end
        s.docked = {train = train, name = trainName, at = computer.millis()}
        s.arrived = s.arrived + 1
        record(s, "arrived", trainName)
    elseif name == "FinishDocking" or name == "CancelDocking" then
        local d = s.docked
        s.docked = nil
        local trainName = d and d.name or "a train"
        if name == "CancelDocking" then
            record(s, "cancelled", trainName)
            log.warn("train", trainName, " stopped docking at ", s.name)
        else
            s.left = s.left + 1
            record(s, "left", trainName, d and computer.millis() - d.at)
        end
    end
end

--- The trains on the tracks of the stations, each once, in the order the
--- game lists them: {objects}.
function trains.list(self)
    local found, seen = {}, {}
    for _, s in ipairs(self.stations) do
        local graph = call(s.object, "getTrackGraph")
        for _, t in ipairs(graph and call(graph, "getTrains") or {}) do
            local k = objects.key(t)
            if k and not seen[k] then
                seen[k] = true
                insert(found, t)
            end
        end
    end
    return found
end

--- What an item stack is: {name, count, form}, or nil for an empty slot.
local function stack(inv, i)
    local st = call(inv, "getStack", i)
    local item = st and read(st, "item")
    local itype = item and read(item, "type")
    local count = st and read(st, "count")
    if itype == nil or type(count) ~= "number" or count <= 0 then
        return nil
    end
    return {name = tostring(read(itype, "name") or "?"), count = count, form = read(itype, "form")}
end

--- What an inventory holds, summed by item: {{name, count, form}...}.
--- quick: stop at the first item found (a freight car usually holds one).
function trains.contents(inv, quick)
    local items, byName = {}, {}
    if inv == nil then
        return items
    end
    local size = tonumber(read(inv, "size")) or 0
    if quick and (tonumber(read(inv, "itemCount")) or 0) <= 0 then
        return items
    end
    for i = 0, size - 1 do
        local it = stack(inv, i)
        if it then
            local have = byName[it.name]
            if have then
                have.count = have.count + it.count
            else
                byName[it.name] = it
                insert(items, it)
            end
            if quick then
                -- The rest of the car is counted, not read.
                it.count = tonumber(read(inv, "itemCount")) or it.count
                it.partial = true
                break
            end
        end
    end
    return items
end

--- "6400 Plastic", "2400 m³ Water".
function trains.amountText(it)
    if it.form == 2 or it.form == 3 then
        return ("%g m³ %s"):format(math.floor(it.count / 100 + 0.5) / 10, it.name)
    end
    return ("%d %s"):format(it.count, it.name)
end

function trains.itemsText(items)
    local parts = {}
    for _, it in ipairs(items) do
        insert(parts, trains.amountText(it))
    end
    return #parts > 0 and concat(parts, ", ") or "empty"
end

--- A timetable's stops: {{station (name), rule}...}, and the index (from 1)
--- of the one the train goes to now, or is docked at.
function trains.stops(train)
    local tt = call(train, "getTimeTable")
    if tt == nil then
        return {}, nil
    end
    local stops = {}
    for _, stop in ipairs(call(tt, "getStops") or {}) do
        local st = read(stop, "station")
        local rule = call(stop, "getRuleSet")
        insert(stops, {station = st and tostring(read(st, "name") or "?") or "?",
                       definition = rule and read(rule, "definition"), duration = rule and read(rule, "duration"),
                       both = rule and read(rule, "isDurationAndRule")})
    end
    local current = call(tt, "getCurrentStop")
    return stops, type(current) == "number" and current + 1 or nil
end

--- When a train leaves a stop: "after 15 s or when fully loaded or unloaded".
function trains.ruleText(stop)
    local rule = trains.RULES[stop.definition] or "?"
    if type(stop.duration) ~= "number" or stop.duration <= 0 then
        return rule
    end
    return ("after %g s %s %s"):format(stop.duration, stop.both and "and" or "or", rule)
end

--- The name of the station a docked train is at: the station it docked
--- at, when this computer saw it; else the stop before the one its
--- timetable points to (that moves on to the next stop as the train docks).
function trains.dockedAt(self, train, stops, current)
    for _, s in ipairs(self.stations) do
        if s.docked and s.docked.train and objects.same(s.docked.train, train) then
            return s.name
        end
    end
    if current and #stops > 0 then
        return stops[(current - 2) % #stops + 1].station
    end
    return nil
end

--- What can be read about a train: {object, name, selfDriving,
--- playerDriven, error, docked, at (the station, when docked), speed
--- (km/h), stops, current, cars} (cars
--- only when `cars` is true: {kind, reversed, cargo = {items}}; `full`
--- reads every slot of each car).
function trains.info(train, cars, full)
    local info = {object = train, name = trains.name(train)}
    info.selfDriving = read(train, "isSelfDriving") == true
    info.playerDriven = read(train, "isPlayerDriven") == true
    local err = read(train, "selfDrivingError")
    info.error = type(err) == "number" and err ~= 0 and err or nil
    info.docked = read(train, "dockState") == 2
    local first = call(train, "getFirst")
    local movement = first and call(first, "getMovement")
    info.speed = movement and trains.kmh(read(movement, "speed"))
    info.maxSpeed = movement and trains.kmh(read(movement, "maxSpeed"))
    info.stops, info.current = trains.stops(train)
    if info.docked then
        info.at = trains:dockedAt(train, info.stops, info.current)
    end
    if cars then
        info.cars = {}
        for _, v in ipairs(call(train, "getVehicles") or {}) do
            local car = {object = v, kind = trains.carKind(v), reversed = read(v, "isReversed") == true, cargo = {}}
            for _, inv in ipairs(call(v, "getInventories") or {}) do
                for _, it in ipairs(trains.contents(inv, not full)) do
                    insert(car.cargo, it)
                end
            end
            insert(info.cars, car)
        end
    end
    return info
end

--- Where a train is: "docked at Skövde Station 2", "to Dordrecht Station 1",
--- "stopped (self-driving off)", "can't drive: no power".
function trains.whereText(info)
    local stop = info.current and info.stops[info.current]
    local to = stop and stop.station
    if info.playerDriven then
        return "driven by a player"
    elseif info.docked then
        return "docked" .. (info.at and (" at " .. info.at) or "") .. (info.selfDriving and "" or ", self-driving off")
    elseif info.error then
        return "can't drive: " .. (trains.ERRORS[info.error] or ("error " .. info.error))
    elseif not info.selfDriving then
        return (info.speed and info.speed >= 1) and "self-driving off, slowing" or "stopped (self-driving off)"
    end
    return to and ("to " .. to) or "driving"
end

--- A train's cargo, all cars together: {items}.
function trains.cargo(info)
    local items, byName = {}, {}
    for _, car in ipairs(info.cars or {}) do
        for _, it in ipairs(car.cargo) do
            local have = byName[it.name]
            if have then
                have.count = have.count + it.count
            else
                byName[it.name] = {name = it.name, count = it.count, form = it.form}
                insert(items, byName[it.name])
            end
        end
    end
    return items
end

--- A station's platforms, in order (the station itself first): {{object,
--- kind, load (true: loads cars, false: unloads), status, flowIn, flowOut,
--- cargo}}. `full` reads what each holds.
function trains.platforms(s, full)
    local found = {}
    for _, p in ipairs(call(s.object, "getAllConnectedPlatforms") or {}) do
        local kind = trains.platformKind(p)
        local pf = {object = p, kind = kind, status = read(p, "status")}
        if kind == "freight" or kind == "fluid" then
            pf.load = read(p, "isInLoadMode") == true
            pf.flowIn, pf.flowOut = read(p, "inputFlow"), read(p, "outputFlow")
            if full then
                pf.cargo = {}
                for _, inv in ipairs(call(p, "getInventories") or {}) do
                    for _, it in ipairs(trains.contents(inv)) do
                        insert(pf.cargo, it)
                    end
                end
            end
        end
        insert(found, pf)
    end
    return found
end

return trains
