-- bin/train.lua
-- train [WHICH] [WHAT]   lists the trains and train stations, stops and
-- starts trains, and waits for them.
--
-- A tool for the game's trains, so it reads like plain words (the same
-- pattern as machine and scanner), while behaving like any other command:
-- --help, an exit status, errors on stderr, output you can grep. Trains are
-- found through the train stations connected to this computer: the trains
-- on their tracks. wait is made for scripts:
--   while train 1 wait docked at Skövde; do indicator 2 green; train 1 wait left; indicator 2 off; done
local columns = require("columns")
local objects = require("objects")
local trains = require("trains")

local insert, concat = table.insert, table.concat
local OK, FAIL, USAGE, INTERRUPTED = 0, 1, 2, 130
local POLL_S = 0.5 -- how often wait looks at the train

local HELP = [[usage: train [WHICH] [WHAT]

Lists the trains on the tracks of the train stations connected to this
computer, and the stations; stops and starts trains, and waits for them.

  train                        list the trains, numbered
  train 1                      everything about it: cars, cargo, timetable
  train 1 stop                 self-driving off: it brakes and stays put
  train 1 start                self-driving on: it follows its timetable
  train stations               list the stations, numbered
  train station 2              one station: its platforms and what they hold
  train watch                  a line each time a train docks or leaves,
                               until Ctrl+C
  train 1 wait docked          until it docks (wait docked at Skövde: at a
                               station whose name has that in it)
  train 1 wait left            until it leaves the station it is at

WHICH   a train's name (set it in the game), a number from the list, or all.
        A station: its name or part of it, a number, or a device like rail0.

Flags: --timeout SECONDS (wait gives up, exit 1)  -q --quiet  -h --help]]

--- The trains, numbered: {t, number, name}.
local function list()
    local found = {}
    for i, t in ipairs(trains:list()) do
        insert(found, {t = t, number = i, name = trains.name(t)})
    end
    return found
end

--- The stations, numbered: {s, number, name, device}.
local function stationList()
    local found = {}
    for i, s in ipairs(trains.stations) do
        insert(found, {s = s, number = i, name = s.name, device = s.dev.name})
    end
    return found
end

local function wholeNumber(word, all)
    local n = tonumber(word)
    if n and all[n] and n == math.floor(n) then
        return {all[n]}
    end
    return nil
end

local function pickTrain(all, word)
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
        if entry.name:lower() == lower then
            insert(found, entry)
        end
    end
    return #found > 0 and found or nil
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
    local exact, part = {}, {}
    for _, entry in ipairs(all) do
        local name = entry.name:lower()
        if entry.device == lower or name == lower then
            insert(exact, entry)
        elseif name:find(lower, 1, true) then
            insert(part, entry)
        end
    end
    return (#exact > 0 and exact) or (#part > 0 and part) or nil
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

local function speedText(info)
    if not info.speed or info.speed < 1 then
        return "-"
    end
    return ("%d km/h"):format(math.floor(info.speed + 0.5))
end

local function show(entries, shell)
    local rows = {{"#", "NAME", "WHERE", "SPEED", "CARGO"}}
    for _, entry in ipairs(entries) do
        local info = trains.info(entry.t, true)
        insert(rows, {entry.number, entry.name, trains.whereText(info), speedText(info),
                      trains.itemsText(trains.cargo(info))})
    end
    for _, line in ipairs(columns.format(rows, {width = shell.width or 80, shrink = {2, 3, 5}})) do
        shell.print(line)
    end
end

local function carsText(cars)
    local counts, order = {}, {}
    for _, car in ipairs(cars) do
        if not counts[car.kind] then
            insert(order, car.kind)
        end
        counts[car.kind] = (counts[car.kind] or 0) + 1
    end
    local parts = {}
    for _, kind in ipairs(order) do
        insert(parts, counts[kind] == 1 and ("1 " .. kind) or (counts[kind] .. " " .. kind .. "s"))
    end
    return concat(parts, ", ")
end

local function details(entry, shell)
    local info = trains.info(entry.t, true, true)
    shell.print(("%s (train %d)"):format(entry.name, entry.number))
    local where = trains.whereText(info)
    if info.speed and info.speed >= 1 then
        where = where .. (", %d km/h"):format(math.floor(info.speed + 0.5))
    end
    shell.print("  where:        " .. where)
    shell.print("  self-driving: " .. (info.playerDriven and "no, a player drives it" or
                    (info.selfDriving and "on" or "off (train " .. entry.number .. " start turns it on)")))
    if info.maxSpeed then
        shell.print(("  top speed:    %d km/h"):format(math.floor(info.maxSpeed + 0.5)))
    end
    shell.print("  cars:         " .. carsText(info.cars))
    for i, car in ipairs(info.cars) do
        local cargo = car.kind ~= "locomotive" and (": " .. trains.itemsText(car.cargo)) or ""
        shell.print(("    %d %s%s"):format(i, car.kind, cargo))
    end
    if #info.stops == 0 then
        shell.print("  timetable:    none")
        return
    end
    shell.print("  timetable:    (> where it goes next)")
    local rows = {}
    for i, stop in ipairs(info.stops) do
        insert(rows, {i == info.current and "  >" or "   ", i, stop.station, "leaves " .. trains.ruleText(stop)})
    end
    for _, line in ipairs(columns.format(rows, {width = shell.width or 80, shrink = {3, 4}})) do
        shell.print(line)
    end
end

local function platformsText(platforms)
    local parts = {}
    for _, p in ipairs(platforms) do
        if p.kind ~= "station" then
            insert(parts, p.load == nil and p.kind or (p.kind .. (p.load and " loads" or " unloads")))
        end
    end
    return #parts > 0 and concat(parts, ", ") or "none"
end

local function showStations(entries, shell)
    local rows = {{"#", "STATION", "PLATFORMS", "DOCKED", "DEVICE"}}
    for _, entry in ipairs(entries) do
        local s = entry.s
        insert(rows, {entry.number, entry.name, platformsText(trains.platforms(s)), s.docked and s.docked.name or "-",
                      entry.device})
    end
    for _, line in ipairs(columns.format(rows, {width = shell.width or 80, shrink = {2, 3, 4}})) do
        shell.print(line)
    end
end

local function stationDetails(entry, shell)
    local s = entry.s
    shell.print(("%s (station %d, %s)"):format(entry.name, entry.number, entry.device))
    shell.print("  docked:    " .. (s.docked and (s.docked.name .. ", for " .. seconds(computer.millis() - s.docked.at))
                    or "nothing"))
    local platforms = trains.platforms(s, true)
    shell.print("  platforms: " .. platformsText(platforms))
    for i, p in ipairs(platforms) do
        if p.kind ~= "station" then
            local what = p.kind .. (p.load == nil and "" or (p.load and ", loads cars" or ", unloads cars"))
            local status = trains.STATUS[p.status] or ""
            local holds = p.cargo and (": " .. trains.itemsText(p.cargo)) or ""
            shell.print(("    %d %s%s%s"):format(i, what, status ~= "" and (" (" .. status .. ")") or "", holds))
        end
    end
    shell.print(("  trains:    %d arrived, %d left (since boot)"):format(s.arrived, s.left))
    if #s.events > 0 then
        shell.print("  recent:")
        for i = #s.events, math.max(1, #s.events - 4), -1 do
            local ev = s.events[i]
            local what = ev.what == "arrived" and "arrived" or (ev.what == "left" and "left" or "could not dock")
            shell.print(("    %s %s %s"):format(ev.train, what, ago(ev.at)))
        end
    end
end

--- Reads the words and flags: {which, stations, action = "stop"|"start"|
--- "watch"|"wait", ["until"] = "docked"|"left", at, timeout, quiet,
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
    if first == "stations" or first == "station" then
        o.stations = true
        if words[2] then
            local name = concat(words, " ", 2)
            o.which = pickStation(stationsAll, name)
            if not o.which then
                return nil, tonumber(name) and ("there is no station " .. name .. " (" .. #stationsAll .. " found)") or
                           ("no station is called '" .. name .. "' (train stations lists them)")
            end
        end
        return o
    end
    local WORDS = {stop = true, start = true, watch = true, wait = true}
    if first and not WORDS[first] then
        local chosen = pickTrain(all, words[1])
        if not chosen then
            return nil, tonumber(words[1]) and ("there is no train " .. words[1] .. " (" .. #all .. " found)") or
                       ("'" .. words[1] .. "' isn't a train or a word I know (try train --help)")
        end
        o.which = chosen
        table.remove(words, 1)
        first = words[1] and words[1]:lower()
    end
    if first == "stop" or first == "start" or first == "watch" then
        if words[2] then
            return nil, first .. " takes no more words"
        end
        o.action = first
    elseif first == "wait" then
        o.action = "wait"
        local what = words[2] and words[2]:lower()
        if what == "docked" or what == "dock" or what == "arrived" then
            o["until"] = "docked"
            local at = words[3] and words[3]:lower()
            if at == "at" then
                o.at = concat(words, " ", 4):lower()
                if o.at == "" then
                    return nil, "wait docked at which station?"
                end
            elseif at then
                return nil, "wait docked takes at and a station's name"
            end
        elseif what == "left" or what == "leaves" or what == "gone" or what == "departed" then
            if words[3] then
                return nil, "wait left takes no more words"
            end
            o["until"] = "left"
        else
            return nil, "wait for what? (wait docked, or wait left)"
        end
    elseif first then
        return nil, "'" .. words[1] .. "' isn't a word I know (try train --help)"
    end
    return o
end

--- The station a docked train is at, or nil (moving, or no timetable).
local function dockedAt(t)
    if objects.read(t, "dockState") ~= 2 then
        return nil
    end
    local stops, current = trains.stops(t)
    return trains:dockedAt(t, stops, current) or "?"
end

return function(args, shell)
    if #trains.stations == 0 then
        local o = parseArgs(args, {}, {})
        if o and o.help then
            shell.print(HELP)
            return OK
        end
        shell.eprint("train: no train stations found (run a network cable from this computer's network to a " ..
                         "Train Station; it finds the trains on its tracks)")
        return FAIL
    end
    local all, stationsAll = list(), stationList()
    local o, err = parseArgs(args, all, stationsAll)
    if not o then
        shell.eprint("train: " .. err)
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
            shell.print("No trains on the tracks of " .. (#stationsAll == 1 and "the station" or "the stations") ..
                            " (train stations lists them).")
        elseif o.which and #entries == 1 then
            details(entries[1], shell)
        else
            show(entries, shell)
        end
        return OK
    end

    if o.action == "stop" or o.action == "start" then
        if #entries == 0 then
            shell.eprint("train: no trains to " .. o.action)
            return FAIL
        end
        local on = o.action == "start"
        local status = OK
        for _, entry in ipairs(entries) do
            local ok = pcall(function()
                entry.t:setSelfDriving(on)
            end)
            local now = trains.info(entry.t)
            if not ok or now.selfDriving ~= on then
                shell.eprint("train: " .. entry.name .. " did not turn self-driving " .. (on and "on" or "off") ..
                                 (now.playerDriven and " (a player drives it)" or ""))
                status = FAIL
            elseif not o.quiet then
                shell.print(entry.name .. (on and (" drives itself again: " .. trains.whereText(now) .. ".") or
                                " stops: self-driving is off (train " .. entry.number .. " start goes on)."))
            end
        end
        return status
    end

    local deadline = o.timeout and computer.millis() + o.timeout * 1000
    local wanted = {}
    for _, entry in ipairs(entries) do
        wanted[entry.name] = true
    end

    if o.action == "watch" then
        if not o.quiet then
            shell.print("Watching " .. (o.which and #entries == 1 and entries[1].name or "the trains") ..
                            " at " .. #stationsAll .. (#stationsAll == 1 and " station" or " stations") ..
                            ". Ctrl+C stops.")
        end
        local seen = trains.seq()
        while true do
            if not shell.tick() then
                return INTERRUPTED
            end
            if deadline and computer.millis() >= deadline then
                return OK
            end
            if trains.seq() > seen then
                local new = {}
                for _, s in ipairs(trains.stations) do
                    for _, ev in ipairs(s.events) do
                        if ev.seq > seen and (not o.which or wanted[ev.train]) then
                            insert(new, ev)
                        end
                    end
                end
                table.sort(new, function(a, b)
                    return a.seq < b.seq
                end)
                for _, ev in ipairs(new) do
                    local text
                    if ev.what == "arrived" then
                        text = ev.train .. " arrived at " .. ev.station
                    elseif ev.what == "left" then
                        text = ev.train .. " left " .. ev.station .. (ev.stayed and
                                   (" (docked " .. seconds(ev.stayed) .. ")") or "")
                    else
                        text = ev.train .. " could not dock at " .. ev.station
                    end
                    shell.print(("[%8.1f] %s"):format(ev.at / 1000, text))
                end
                seen = trains.seq()
            end
        end
    end

    -- wait: until any of them is docked (at the station asked for), or
    -- until none of them is docked.
    if #entries == 0 then
        shell.eprint("train: no trains to wait for")
        return FAIL
    end
    local function done()
        for _, entry in ipairs(entries) do
            local at = dockedAt(entry.t)
            if o["until"] == "docked" then
                if at and (not o.at or at:lower():find(o.at, 1, true)) then
                    return true, entry.name .. " is docked at " .. at
                end
            elseif at then
                return false
            end
        end
        return o["until"] == "left"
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
