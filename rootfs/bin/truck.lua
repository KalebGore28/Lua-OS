-- bin/truck.lua
-- truck [WHICH] [WHAT]   lists the truck stations and the trucks seen at
-- them, and waits for trucks.
--
-- A tool for the game's trucks, so it reads like plain words (the same
-- pattern as train and scanner), while behaving like any other command:
-- --help, an exit status, errors on stderr, output you can grep. Trucks are
-- not on the network: the computer gets to know one when it docks at a
-- truck station connected to it, and numbers them in that order. wait is
-- made for scripts:
--   while truck wait docked at 2; do indicator 1 green; truck wait left at 2; indicator 1 off; done
local columns = require("columns")
local objects = require("objects")
local trucks = require("trucks")

local insert, concat = table.insert, table.concat
local OK, FAIL, USAGE, INTERRUPTED = 0, 1, 2, 130
local POLL_S = 0.5 -- how often wait looks (the stations are looked at once a second)

local HELP = [[usage: truck [WHICH] [WHAT]

Lists the Truck Stations and Fluid Truck Stations connected to this
computer, and the trucks (and tractors and explorers) seen docking at them
since it started; waits for them.

  truck                        list the trucks, numbered as they were first
                               seen
  truck 1                      everything about it: fuel, cargo, autopilot
  truck stations               list the stations, numbered
  truck station 2              one station: what it holds, its fuel, the
                               trucks that came
  truck watch                  a line each time a truck docks or leaves,
                               until Ctrl+C
  truck 1 wait docked          until it docks (wait docked at 2: at station
                               2; truck wait docked: any truck)
  truck 1 wait left            until it leaves the station it is at

WHICH   a truck: a number from the list, or all. A station: its nickname
        (set it in the game), a number, or a device like truck0.

Trucks send nothing to the network: each is seen only while a station loads
or unloads it, so a truck is found the first time it docks. The game has no
way for a computer to turn a truck's autopilot on or off.

Flags: --timeout SECONDS (wait gives up, exit 1)  -q --quiet  -h --help]]

local function nickOf(object)
    local ok, nick = pcall(function()
        return object.nick
    end)
    return ok and type(nick) == "string" and nick ~= "" and nick or nil
end

--- The stations, numbered: {s, number, nick, name, device}.
local function stationList()
    local found = {}
    for i, s in ipairs(trucks.stations) do
        local nick = nickOf(s.object)
        insert(found, {s = s, number = i, nick = nick, name = nick or ("station " .. i), device = s.dev.name})
    end
    return found
end

local function stationName(s, stationsAll)
    for _, entry in ipairs(stationsAll) do
        if entry.s == s then
            return entry.name
        end
    end
    return "a station that is gone"
end

local function wholeNumber(word, all)
    local n = tonumber(word)
    if n and n == math.floor(n) then
        for _, entry in ipairs(all) do
            if entry.number == n then
                return {entry}
            end
        end
    end
    return nil
end

local function pickTruck(all, word)
    if word:lower() == "all" then
        return all
    end
    return wholeNumber(word, all)
end

local function pickStation(all, word)
    local lower = word:lower()
    if lower == "all" then
        return all
    end
    local found = wholeNumber(word, all)
    if found then
        return found
    end
    found = {}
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

local function whereText(t, stationsAll)
    if not t.station then
        return "not seen at a station that is here now"
    end
    local name = stationName(t.station, stationsAll)
    if t.docked then
        return "docked at " .. name .. " (" .. (t.station.load and "loading" or "unloading") .. ")"
    end
    return "left " .. name .. " " .. ago(t.seen)
end

local function speedText(info)
    if not info.speed or info.speed < 1 then
        return "-"
    end
    return ("%d km/h"):format(math.floor(info.speed + 0.5))
end

local function fuelText(info)
    if info.hasFuel == false then
        return "out of fuel"
    end
    return trucks.itemsText(info.fuel)
end

local function show(entries, stationsAll, shell)
    local rows = {{"#", "KIND", "WHERE", "SPEED", "FUEL", "CARGO"}}
    for _, t in ipairs(entries) do
        local info = trucks.info(t)
        insert(rows, {t.number, t.kind, whereText(t, stationsAll), speedText(info), fuelText(info),
                      trucks.itemsText(info.cargo)})
    end
    for _, line in ipairs(columns.format(rows, {width = shell.width or 80, shrink = {3, 5, 6}})) do
        shell.print(line)
    end
end

local function details(t, stationsAll, shell)
    local info = trucks.info(t, true, true)
    shell.print(("%s (truck %d)"):format(t.kind, t.number))
    local where = whereText(t, stationsAll)
    if info.speed and info.speed >= 1 then
        where = where .. (", %d km/h"):format(math.floor(info.speed + 0.5))
    end
    shell.print("  where:     " .. where)
    shell.print("  autopilot: " .. (info.autopilot == true and "on" or (info.autopilot == false and "off" or "?")))
    shell.print("  fuel:      " .. fuelText(info))
    shell.print("  cargo:     " .. trucks.itemsText(info.cargo))
end

local function showStations(entries, shell)
    local rows = {{"#", "STATION", "KIND", "HOLDS", "FUEL", "DOCKED", "DEVICE"}}
    for _, entry in ipairs(entries) do
        local s = entry.s
        insert(rows, {entry.number, entry.name, trucks.stationKind(s),
                      trucks.itemsText(trucks.contents(objects.call(s.object, "getInv"), true)),
                      trucks.itemsText(trucks.contents(objects.call(s.object, "getFuelInv"), true)),
                      s.docked and ("truck " .. s.docked.truck.number) or "-", entry.device})
    end
    for _, line in ipairs(columns.format(rows, {width = shell.width or 80, shrink = {2, 4, 5}})) do
        shell.print(line)
    end
end

local function stationDetails(entry, shell)
    local s = entry.s
    shell.print(entry.nick and ("%s (station %d, %s)"):format(entry.nick, entry.number, entry.device) or
                    ("station %d (%s)"):format(entry.number, entry.device))
    shell.print("  kind:      " .. (s.fluid and "Fluid Truck Station" or "Truck Station") .. ", " ..
                    (s.load and "loads trucks" or "unloads trucks"))
    shell.print("  holds:     " .. trucks.itemsText(trucks.contents(objects.call(s.object, "getInv"))))
    shell.print("  fuel:      " .. trucks.itemsText(trucks.contents(objects.call(s.object, "getFuelInv"))) ..
                    " (it fuels the trucks that dock)")
    shell.print("  docked:    " .. (s.docked and ("truck " .. s.docked.truck.number .. ", for " ..
                    seconds(computer.millis() - s.docked.at)) or "nothing"))
    shell.print(("  trucks:    %d docked, %d left (since boot)"):format(s.arrived, s.left))
    if #s.events > 0 then
        shell.print("  recent:")
        for i = #s.events, math.max(1, #s.events - 4), -1 do
            local ev = s.events[i]
            shell.print(("    truck %d %s %s"):format(ev.truck, ev.what == "arrived" and "docked" or "left", ago(ev.at)))
        end
    end
end

--- Reads the words and flags: {which, stations, action = "watch"|"wait",
--- ["until"] = "docked"|"left", at = {station entries}, timeout, quiet,
--- help}, or nil and what is wrong.
local function parseArgs(args, all, stationsAll)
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
    local function station(name)
        local found = pickStation(stationsAll, name)
        if not found then
            return nil, tonumber(name) and ("there is no station " .. name .. " (" .. #stationsAll .. " found)") or
                       ("'" .. name .. "' isn't a station (truck stations lists them)")
        end
        return found
    end
    if first == "stations" or first == "station" then
        o.stations = true
        if words[2] then
            local found, err = station(concat(words, " ", 2))
            if not found then
                return nil, err
            end
            o.which = found
        end
        return o
    end
    if first and first ~= "watch" and first ~= "wait" then
        local chosen = pickTruck(all, words[1])
        if not chosen then
            return nil, tonumber(words[1]) and ("there is no truck " .. words[1] .. " (" .. #all ..
                       " seen so far; a truck is seen when it docks)") or
                       ("'" .. words[1] .. "' isn't a truck number or a word I know (try truck --help)")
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
        if what == "docked" or what == "dock" or what == "arrived" then
            o["until"] = "docked"
        elseif what == "left" or what == "leaves" or what == "gone" then
            o["until"] = "left"
        else
            return nil, "wait for what? (wait docked, or wait left)"
        end
        local at = words[3] and words[3]:lower()
        if at == "at" then
            if not words[4] then
                return nil, "wait " .. o["until"] .. " at which station?"
            end
            local found, err = station(concat(words, " ", 4))
            if not found then
                return nil, err
            end
            o.at = found
        elseif at then
            return nil, "wait " .. o["until"] .. " takes at and a station"
        end
    elseif first then
        return nil, "'" .. words[1] .. "' isn't a word I know (try truck --help)"
    end
    return o
end

return function(args, shell)
    if #trucks.stations == 0 then
        local o = parseArgs(args, {}, {})
        if o and o.help then
            shell.print(HELP)
            return OK
        end
        shell.eprint("truck: no truck stations found (run a network cable from this computer's network to a " ..
                         "Truck Station or a Fluid Truck Station)")
        return FAIL
    end
    local all, stationsAll = trucks:list(), stationList()
    local o, err = parseArgs(args, all, stationsAll)
    if not o then
        shell.eprint("truck: " .. err)
        return USAGE
    end
    if o.help then
        shell.print(HELP)
        return OK
    end

    if o.stations then
        local entries = o.which or stationsAll
        if o.which and #entries == 1 then
            stationDetails(entries[1], shell)
        else
            showStations(entries, shell)
        end
        return OK
    end

    local entries = o.which or all
    if not o.action then
        if #all == 0 then
            shell.print("No trucks seen yet: a truck is found when it docks at one of the " .. #stationsAll ..
                            " stations (truck stations lists them).")
        elseif o.which and #entries == 1 then
            details(entries[1], stationsAll, shell)
        else
            show(entries, stationsAll, shell)
        end
        return OK
    end

    local deadline = o.timeout and computer.millis() + o.timeout * 1000
    local wanted = {}
    for _, t in ipairs(entries) do
        wanted[t.number] = true
    end
    local atStation = {}
    for _, entry in ipairs(o.at or {}) do
        atStation[entry.s] = true
    end

    if o.action == "watch" then
        if not o.quiet then
            shell.print("Watching " .. (o.which and #entries == 1 and ("truck " .. entries[1].number) or "the trucks") ..
                            " at " .. #stationsAll .. (#stationsAll == 1 and " station" or " stations") ..
                            ". Ctrl+C stops.")
        end
        local seen = trucks.seq()
        while true do
            if not shell.tick() then
                return INTERRUPTED
            end
            if deadline and computer.millis() >= deadline then
                return OK
            end
            if trucks.seq() > seen then
                local new = {}
                for _, s in ipairs(trucks.stations) do
                    for _, ev in ipairs(s.events) do
                        if ev.seq > seen and (not o.which or wanted[ev.truck]) then
                            insert(new, {ev = ev, s = s})
                        end
                    end
                end
                table.sort(new, function(a, b)
                    return a.ev.seq < b.ev.seq
                end)
                for _, n in ipairs(new) do
                    local ev, name = n.ev, stationName(n.s, stationsAll)
                    local kind = trucks.stationKind(n.s)
                    local text = ev.what == "arrived" and
                                     ("truck " .. ev.truck .. " docked at " .. name .. " (" .. kind .. ")") or
                                     ("truck " .. ev.truck .. " left " .. name ..
                                         (ev.stayed and (" (docked " .. seconds(ev.stayed) .. ")") or ""))
                    shell.print(("[%8.1f] %s"):format(ev.at / 1000, text))
                end
                seen = trucks.seq()
            end
        end
    end

    -- wait: until one of the trucks (any truck, with no WHICH) is docked
    -- (at the station asked for), or until none of them is. Trucks first
    -- seen while waiting count when no WHICH was given.
    local function done()
        local any = false
        for _, s in ipairs(trucks.stations) do
            local d = s.docked
            if d and (not o.which or wanted[d.truck.number]) and (not o.at or atStation[s]) then
                any = true
                if o["until"] == "docked" then
                    return true, "truck " .. d.truck.number .. " is docked at " .. stationName(s, stationsAll)
                end
            end
        end
        return o["until"] == "left" and not any
    end
    while true do
        local finished, text = done()
        if finished then
            if text and not o.quiet then
                shell.print(text .. ".")
            end
            return OK
        end
        if deadline and computer.millis() >= deadline then
            return FAIL
        end
        if not shell.sleep(POLL_S) then
            return INTERRUPTED
        end
    end
end
