-- bin/scanner.lua
-- scanner [WHICH] [WHAT]   lists Vehicle Scanners, waits for vehicles and
-- sets the scanners' lights.
--
-- A tool for the game's buildings, so it reads like plain words (the same
-- pattern as indicator and splitter), while behaving like any other command:
-- --help, an exit status, errors on stderr, output you can grep. wait is
-- made for scripts:
--   while scanner 1 wait; do indicator 2 green; scanner 1 wait until empty; done
--
--   scanner                      the scanners, numbered
--   scanner 1                    what is in it, and what went through
--   scanner 1 green bright       its light (a colour, a brightness, off)
--   scanner watch                a line for each vehicle, until Ctrl+C
--   scanner 1 wait               until a vehicle is in it (exit 0)
--   scanner 1 wait until empty   until no vehicle is in it
-- WHICH left out means all of them: wait returns when any has a vehicle,
-- or when all are empty.
local colors = require("colors")
local scanners = require("scanners")

local insert, concat = table.insert, table.concat
local OK, FAIL, USAGE, INTERRUPTED = 0, 1, 2, 130

local HELP = [[usage: scanner [WHICH] [WHAT]

Lists the Vehicle Scanners on the network, waits for vehicles, and sets the
scanners' lights.

  scanner                      list them, numbered
  scanner 1                    what is in it, and what went through
  scanner 1 green bright       its light: a colour, a brightness, or off
  scanner watch                a line for each vehicle, until Ctrl+C
  scanner 1 wait               until a vehicle is in it
  scanner 1 wait until empty   until no vehicle is in it

wait is for scripts, like this one (run it as a service to keep it going):
  while scanner 1 wait; do
      indicator 2 green
      scanner 1 wait until empty
      indicator 2 red
  done

WHICH   a nickname (set it in the game), a number from the list, all, or a
        device name like scan0. Left out: all of them.
Colours: %s,
        #RRGGBB, or numbers like 1,0.5,0. Brightness: dim normal bright max

Flags: --timeout SECONDS (wait gives up, exit 1)  -q --quiet  -h --help]]

local function nickOf(object)
    local ok, nick = pcall(function()
        return object.nick
    end)
    return ok and type(nick) == "string" and nick ~= "" and nick or nil
end

--- The scanners, numbered: {s, number, nick, name, device}.
local function list()
    local found = {}
    for i, s in ipairs(scanners.list) do
        local nick = nickOf(s.object)
        insert(found, {s = s, number = i, nick = nick, name = nick or ("scanner " .. i), device = s.dev.name})
    end
    return found
end

local function pick(all, word)
    local lower = word:lower()
    if lower == "all" then
        return all
    end
    local n = tonumber(word)
    if n and all[n] and n == math.floor(n) then
        return {all[n]}
    end
    local found = {}
    for _, entry in ipairs(all) do
        if entry.device == lower or (entry.nick and entry.nick:lower() == lower) then
            insert(found, entry)
        end
    end
    return #found > 0 and found or nil
end

local function lightOf(s)
    local ok, r, g, b, e = pcall(function()
        return s.object:getColor()
    end)
    if not ok or type(r) ~= "number" then
        return "?", nil
    end
    local color = colors.describe(r, g or 0, b or 0, e or 0)
    if color == "off" then
        return "off", {r, g, b, e}
    end
    return color .. " (" .. colors.describeBrightness(e or 0) .. ")", {r, g, b, e}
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

local function insideText(s)
    local names = {}
    for _, vehicle in ipairs(scanners.inside(s)) do
        local info = scanners.vehicleInfo(vehicle)
        local note = scanners.vehicleNote(info)
        insert(names, (info.name or "a vehicle") .. (note ~= "" and (" (" .. note .. ")") or ""))
    end
    return #names > 0 and concat(names, "; ") or nil
end

local function show(entries, shell)
    shell.print(("%-3s %-20s %-16s %-18s %-6s %s"):format("#", "NAME", "LIGHT", "INSIDE", "PASSED", "DEVICE"))
    for _, entry in ipairs(entries) do
        local s = entry.s
        local inside = scanners.inside(s)
        local text = #inside == 0 and "-" or (#inside == 1 and scanners.vehicleName(inside[1]) or (#inside .. " vehicles"))
        shell.print(("%-3d %-20s %-16s %-18s %-6d %s"):format(entry.number, entry.name, (lightOf(s)), text, s.entered,
            entry.device))
    end
end

local function details(entry, shell)
    local s = entry.s
    shell.print(("%s (scanner %d, %s)"):format(entry.name, entry.number, entry.device))
    shell.print("  light:   " .. (lightOf(s)))
    shell.print("  inside:  " .. (insideText(s) or "nothing"))
    shell.print(("  passed:  %d came in, %d left (since boot)"):format(s.entered, s.left))
    if #s.events > 0 then
        shell.print("  recent:")
        for i = #s.events, math.max(1, #s.events - 4), -1 do
            local ev = s.events[i]
            shell.print(("    %s %s %s"):format(ev.name, ev.what == "entered" and "came in" or "left", ago(ev.at)))
        end
    end
end

--- Reads the words and flags: {which, action = "light"|"watch"|"wait",
--- color, glow, off, until = "vehicle"|"empty", timeout, quiet, help}, or
--- nil and what is wrong.
local function parseArgs(args, all)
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
    if words[1] then
        local lower = words[1]:lower()
        local isWord = lower == "watch" or lower == "wait" or lower == "off" or colors.parse(lower) or
                           colors.BRIGHTNESS[lower]
        if not isWord then
            local chosen = pick(all, words[1])
            if not chosen then
                return nil, tonumber(words[1]) and ("there is no scanner " .. words[1] .. " (" .. #all .. " found)") or
                           ("'" .. words[1] .. "' isn't a scanner or a word I know (try scanner --help)")
            end
            o.which = chosen
            table.remove(words, 1)
        end
    end
    local first = words[1] and words[1]:lower()
    if first == "watch" then
        if words[2] then
            return nil, "watch takes no more words"
        end
        o.action = "watch"
    elseif first == "wait" then
        o.action = "wait"
        local text = concat(words, " ", 2):lower()
        if text:find("empty") or text:find("clear") or text:find("leave") or text:find("gone") or text:find("left") then
            o["until"] = "empty"
        elseif text == "" or text:find("vehicle") or text:find("come") or text:find("enter") or text:find("arrive") then
            o["until"] = "vehicle"
        else
            return nil, "wait for what? (wait, or wait until empty)"
        end
    elseif first then
        o.action = "light"
        for _, w in ipairs(words) do
            local lower = w:lower()
            if lower == "off" then
                o.off = true
            elseif colors.BRIGHTNESS[lower] then
                o.glow = colors.BRIGHTNESS[lower]
            else
                local r, g, b = colors.parse(w)
                if not r then
                    return nil, "'" .. w .. "' isn't a colour, a brightness or a word I know (try scanner --help)"
                end
                o.color = {r, g, b}
            end
        end
    end
    return o
end

return function(args, shell)
    local all = list()
    local o, err = parseArgs(args, all)
    if not o then
        shell.eprint("scanner: " .. err)
        return USAGE
    end
    if o.help then
        shell.print(HELP:format(colors.names()))
        return OK
    end
    if #all == 0 then
        shell.eprint("scanner: no Vehicle Scanners found (connect one to this computer's network)")
        return FAIL
    end
    local entries = o.which or all

    if not o.action then
        if o.which and #entries == 1 then
            details(entries[1], shell)
        else
            show(entries, shell)
        end
        return OK
    end

    if o.action == "light" then
        local status = OK
        for _, entry in ipairs(entries) do
            local _, now = lightOf(entry.s)
            local r, g, b, e
            if o.off then
                r, g, b, e = 0, 0, 0, 0
            else
                local color = o.color or (now and {now[1], now[2], now[3]}) or {1, 1, 1}
                if not o.color and now and colors.describe(now[1], now[2], now[3], 1) == "off" then
                    color = {1, 1, 1}
                end
                r, g, b = color[1], color[2], color[3]
                e = o.glow or ((now and now[4] and now[4] > 0) and now[4] or colors.BRIGHTNESS.normal)
            end
            -- All four values, always: a call missing one crashes the game.
            local ok, why = pcall(function()
                entry.s.object:setColor(r, g, b, math.min(e, colors.MAX_GLOW))
            end)
            if not ok then
                shell.eprint("scanner: " .. entry.name .. ": " .. tostring(why))
                status = FAIL
            end
        end
        if status == OK and not o.quiet then
            if #entries == 1 then
                shell.print(entries[1].name .. "'s light is now " .. (lightOf(entries[1].s)) .. ".")
            else
                shell.print("The lights of " .. #entries .. " scanners are now " .. (lightOf(entries[1].s)) .. ".")
            end
        end
        return status
    end

    local deadline = o.timeout and computer.millis() + o.timeout * 1000

    if o.action == "watch" then
        if not o.quiet then
            shell.print("Watching " .. (#entries == 1 and entries[1].name or (#entries .. " scanners")) ..
                            ". Ctrl+C stops.")
        end
        local seen = scanners.seq()
        while true do
            if not shell.tick() then
                return INTERRUPTED
            end
            if deadline and computer.millis() >= deadline then
                return OK
            end
            if scanners.seq() > seen then
                local new = {}
                for _, entry in ipairs(entries) do
                    for _, ev in ipairs(entry.s.events) do
                        if ev.seq > seen then
                            insert(new, {ev = ev, entry = entry})
                        end
                    end
                end
                table.sort(new, function(a, b)
                    return a.ev.seq < b.ev.seq
                end)
                for _, n in ipairs(new) do
                    local note = scanners.vehicleNote(n.ev.info)
                    shell.print(("[%8.1f] %s: %s %s%s"):format(n.ev.at / 1000, n.entry.name, n.ev.name,
                        n.ev.what == "entered" and "came in" or "left", note ~= "" and (" (" .. note .. ")") or ""))
                end
                seen = scanners.seq()
            end
        end
    end

    -- wait: until any of them has a vehicle, or until all are empty.
    local function done()
        if o["until"] == "vehicle" then
            for _, entry in ipairs(entries) do
                if #scanners.inside(entry.s) > 0 then
                    return true
                end
            end
            return false
        end
        for _, entry in ipairs(entries) do
            if #scanners.inside(entry.s) > 0 then
                return false
            end
        end
        return true
    end
    while not done() do
        if not shell.tick() then
            return INTERRUPTED
        end
        if deadline and computer.millis() >= deadline then
            return FAIL
        end
    end
    if not o.quiet and o["until"] == "vehicle" then
        for _, entry in ipairs(entries) do
            local text = insideText(entry.s)
            if text then
                shell.print(entry.name .. ": " .. text)
            end
        end
    end
    return OK
end
