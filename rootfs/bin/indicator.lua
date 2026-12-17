-- bin/indicator.lua
-- indicator [WHICH] [WHAT] [HOW]   lists or sets Indicator Poles.
--
-- A tool for the game's buildings, so it reads like plain words (the same
-- pattern as other such tools), while behaving like any other command:
-- --help, an exit status, errors on stderr, output you can grep.
--   indicator                      the indicators, numbered, and their colours
--   indicator red                  every indicator (WHICH left out: all)
--   indicator 2 green              number 2 in the list
--   indicator "Main Gate" off      by the nickname you gave it in the game
--   indicator led0 blue            by its device name (see lshw)
--   indicator 2 blink red          blinks until Ctrl+C or another colour;
--                                  end with & to keep it blinking
--   indicator all orange bright    brightness: dim, normal, bright, max
-- WHAT is a colour name, #RRGGBB, three numbers like 1,0.5,0 (0 to 1) or
-- 255,128,0, or off. HOW is blink (fast or slow too), and a brightness.
-- Flags work as well, for scripts: --blink, --interval SECONDS,
-- --brightness 0-5, -q to print nothing.
--
-- Stacked poles each count as one indicator, even the ones above that
-- aren't connected by cable: they are found through the pole below. Each
-- light module on a Modular Indicator Pole counts as one too.
local leds = require("leds")
local modpole = require("modpole")

local insert, concat = table.insert, table.concat
local OK, FAIL, USAGE, INTERRUPTED = 0, 1, 2, 130

local HELP = [[usage: indicator [WHICH] [WHAT] [HOW]

Lists or sets the Indicator Poles on the network, and the light modules
on Modular Indicator Poles.

  indicator                    list them, numbered, with their colours
  indicator red                set every indicator
  indicator 2 green            set number 2 from the list
  indicator "Main Gate" off    set the one with that nickname
  indicator 2 blink red        blink until Ctrl+C (add & to keep it going)
  indicator all orange bright  set every one, brightly

WHICH   a nickname (set it in the game), a number from the list, all,
        or a device name like led0 or pole0. Left out: all.
WHAT    a colour: ]] .. "%s" .. [[,
        #RRGGBB, or numbers like 1,0.5,0 or 255,128,0. Or off.
HOW     blink, fast, slow; dim, normal, bright, max

Flags (for scripts): --blink  --interval SECONDS  --brightness 0-5
                     -q --quiet (print nothing)   -h --help]]

local COLORS = {
    {"red", 1, 0, 0}, {"orange", 1, 0.35, 0}, {"yellow", 1, 0.85, 0}, {"green", 0, 1, 0}, {"cyan", 0, 1, 1},
    {"blue", 0, 0.2, 1}, {"purple", 0.55, 0, 1}, {"magenta", 1, 0, 1}, {"pink", 1, 0.4, 0.7},
    {"white", 1, 1, 1}
}
local BRIGHTNESS = {dim = 0.3, normal = 1, bright = 3, max = 5}
local BLINK = {blink = 0.5, fast = 0.25, slow = 1}

local function colorNames()
    local names = {}
    for _, c in ipairs(COLORS) do
        insert(names, c[1])
    end
    return concat(names, " ")
end

--- r, g, b (0 to 1) from a word, or nil.
local function parseColor(word)
    local lower = word:lower()
    for _, c in ipairs(COLORS) do
        if c[1] == lower then
            return c[2], c[3], c[4]
        end
    end
    if lower == "grey" or lower == "gray" then
        return 0.5, 0.5, 0.5
    end
    local hex = lower:match("^#(%x%x%x%x%x%x)$")
    if hex then
        return tonumber(hex:sub(1, 2), 16) / 255, tonumber(hex:sub(3, 4), 16) / 255, tonumber(hex:sub(5, 6), 16) / 255
    end
    local a, b, c = lower:match("^([%d.]+),([%d.]+),([%d.]+)$")
    a, b, c = tonumber(a), tonumber(b), tonumber(c)
    if a and b and c then
        if a > 1 or b > 1 or c > 1 then
            return math.min(a, 255) / 255, math.min(b, 255) / 255, math.min(c, 255) / 255
        end
        return a, b, c
    end
    return nil
end

--- How a colour reads: its name if it has one, else #RRGGBB.
local function describeColor(r, g, b, glow)
    if glow <= 0 or (r <= 0 and g <= 0 and b <= 0) then
        return "off"
    end
    for _, c in ipairs(COLORS) do
        if math.abs(c[2] - r) < 0.02 and math.abs(c[3] - g) < 0.02 and math.abs(c[4] - b) < 0.02 then
            return c[1]
        end
    end
    local function byte(v)
        return math.floor(v * 255 + 0.5)
    end
    return ("#%02X%02X%02X"):format(byte(r), byte(g), byte(b))
end

local function describeBrightness(glow)
    if glow <= 0 then
        return "-"
    elseif glow < 0.65 then
        return "dim"
    elseif glow < 2 then
        return "normal"
    elseif glow < 4 then
        return "bright"
    end
    return "max"
end

local function nickOf(object)
    local ok, nick = pcall(function()
        return object.nick
    end)
    return ok and type(nick) == "string" and nick ~= "" and nick or nil
end

--- Every indicator, numbered: the cabled poles and the poles stacked on
--- them, bottom first. Each: {object, number, nick, device, place}.
local function indicators()
    local list = {}
    local function known(object)
        for _, entry in ipairs(list) do
            if entry.object == object then
                return true
            end
        end
        return false
    end
    for _, light in ipairs(leds.lights) do
        if light.dev.class == "ModularIndicatorPole" then
            -- Each light module on the pole is an indicator; they share
            -- the pole's nickname, so the nickname sets them all.
            local lights, total = modpole.modulesOf(light.object, "light")
            local nick = nickOf(light.object)
            for _, m in ipairs(lights) do
                insert(list, {
                    object = m.object,
                    nick = nick,
                    device = light.dev.name,
                    place = total > 1 and ("module " .. m.number .. " of " .. total) or nil
                })
            end
        else
            local stack = leds.stack(light.object)
            for i, object in ipairs(stack) do
                if not known(object) then
                    local cabled = leds:find(object)
                    insert(list, {
                        object = object,
                        nick = nickOf(object),
                        device = cabled and cabled.dev.name or nil,
                        place = #stack > 1 and ("pole " .. i .. " of " .. #stack) or nil
                    })
                end
            end
        end
    end
    for i, entry in ipairs(list) do
        entry.number = i
        entry.name = entry.nick or ("indicator " .. i)
    end
    return list
end

--- The indicators a WHICH word means, or nil if it means none.
local function pick(list, word)
    local lower = word:lower()
    if lower == "all" then
        return list
    end
    local n = tonumber(word)
    if n and list[n] and n == math.floor(n) then
        return {list[n]}
    end
    local found = {}
    for _, entry in ipairs(list) do
        if entry.device == lower or (entry.nick and entry.nick:lower() == lower) then
            insert(found, entry)
        end
    end
    return #found > 0 and found or nil
end

--- Reads the words and flags: {which, color = {r, g, b} | "off", glow,
--- blink = seconds, quiet, help}, or nil and what is wrong.
local function parseArgs(args, list)
    local o = {}
    local words = {}
    local i = 1
    while i <= #args do
        local a = args[i]
        if a == "-h" or a == "--help" then
            o.help = true
        elseif a == "-q" or a == "--quiet" then
            o.quiet = true
        elseif a == "--blink" then
            o.blink = o.blink or BLINK.blink
        elseif a == "--interval" or a == "--brightness" then
            local v = tonumber(args[i + 1])
            if not v or v < 0 then
                return nil, a .. " needs a number"
            end
            if a == "--interval" then
                o.blink = math.max(0.1, v)
            else
                o.glow = math.min(leds.MAX_GLOW, v)
            end
            i = i + 1
        elseif a:sub(1, 2) == "--" or (a:sub(1, 1) == "-" and not tonumber(a)) then
            return nil, "unknown option " .. a
        else
            insert(words, a)
        end
        i = i + 1
    end
    -- The first word is WHICH if it names indicators (else WHICH is all).
    if words[1] then
        local chosen = pick(list, words[1])
        if chosen then
            o.which, o.whichWord = chosen, words[1]
            table.remove(words, 1)
        elseif tonumber(words[1]) then
            return nil, "there is no indicator " .. words[1] .. " (" .. #list .. " found)"
        end
    end
    for _, w in ipairs(words) do
        local lower = w:lower()
        if lower == "off" then
            o.color = "off"
        elseif BLINK[lower] then
            o.blink = BLINK[lower]
        elseif BRIGHTNESS[lower] then
            o.glow = BRIGHTNESS[lower]
        else
            local r, g, b = parseColor(w)
            if not r then
                return nil, "'" .. w .. "' isn't an indicator, a colour or a word I know (try indicator --help)"
            end
            o.color = {r, g, b}
        end
    end
    return o
end

--- Prints the list.
local function show(list, entries, shell)
    shell.print(("%-3s %-20s %-9s %-10s %s"):format("#", "NAME", "COLOUR", "BRIGHTNESS", "WHERE"))
    for _, entry in ipairs(entries) do
        local r, g, b, glow = leds.getColor(entry.object)
        local color, brightness = "?", "?"
        if r then
            color, brightness = describeColor(r, g, b, glow), describeBrightness(glow)
            if color == "off" then
                brightness = "-"
            end
        end
        local where = entry.device or "stacked"
        if entry.place then
            where = where .. ", " .. entry.place
        end
        shell.print(("%-3d %-20s %-9s %-10s %s"):format(entry.number, entry.name, color, brightness, where))
    end
end

--- Names a group for messages: "Main Gate", "indicator 2", "3 indicators".
local function groupName(entries, list)
    if #entries == 1 then
        return entries[1].name
    elseif #entries == #list then
        return #entries == 2 and "both indicators" or ("all " .. #entries .. " indicators")
    end
    return #entries .. " indicators"
end

return function(args, shell)
    local list = indicators()
    local o, err = parseArgs(args, list)
    if not o then
        shell.eprint("indicator: " .. err)
        return USAGE
    end
    if o.help then
        shell.print(HELP:format(colorNames()))
        return OK
    end
    if #list == 0 then
        shell.eprint("indicator: no indicators found (connect an Indicator Pole, or a Modular Indicator Pole with a light module, to this computer's network)")
        return FAIL
    end
    local entries = o.which or list

    -- Nothing to set: show them.
    if not o.color and not o.blink and not o.glow then
        show(list, entries, shell)
        return OK
    end

    -- What to set: the colour given, or each one's own colour (for "2 blink"
    -- or "2 bright"); the brightness given, or each one's own, or normal.
    local targets = {}
    for _, entry in ipairs(entries) do
        local r, g, b, glow = leds.getColor(entry.object)
        local color = o.color
        if color == nil then
            if r and describeColor(r, g, b, glow) ~= "off" then
                color = {r, g, b}
            else
                color = {1, 1, 1} -- an unlit pole: white
            end
        end
        local level = o.glow or ((glow and glow > 0) and glow or BRIGHTNESS.normal)
        insert(targets, {entry = entry, color = color, glow = level, token = leds:claim(entry.object)})
    end
    local function apply(t, lit)
        if t.color == "off" or not lit then
            return leds.setColor(t.entry.object, 0, 0, 0, 0)
        end
        return leds.setColor(t.entry.object, t.color[1], t.color[2], t.color[3], t.glow)
    end
    local status = OK
    for _, t in ipairs(targets) do
        local ok, why = apply(t, true)
        if not ok then
            shell.eprint("indicator: " .. t.entry.name .. ": " .. tostring(why))
            status = FAIL
        end
    end
    local name = groupName(entries, list)
    local first = targets[1]
    local colorWord = first.color == "off" and "off" or describeColor(first.color[1], first.color[2], first.color[3], 1)

    if not o.blink or first.color == "off" then
        if not o.quiet and status == OK then
            local plural = #entries > 1
            if colorWord == "off" then
                shell.print(name .. (plural and " are" or " is") .. " now off.")
            else
                local same = true
                for _, t in ipairs(targets) do
                    same = same and t.color == first.color
                end
                local brightness = o.glow and (" (" .. describeBrightness(first.glow) .. ")") or ""
                shell.print(name .. (plural and " are" or " is") .. " now " .. (same and colorWord or "lit") .. brightness ..
                                ".")
            end
        end
        return status
    end

    -- Blink until Ctrl+C, a kill, or another command setting the light.
    if not o.quiet then
        shell.print(("Blinking %s %s. Ctrl+C stops it (leaving it lit)."):format(name, colorWord))
    end
    local lit, last = true, computer.millis()
    while true do
        if not shell.tick() then
            for _, t in ipairs(targets) do
                if leds:owns(t.entry.object, t.token) then
                    apply(t, true)
                end
            end
            return INTERRUPTED
        end
        if computer.millis() - last >= o.blink * 1000 then
            last, lit = computer.millis(), not lit
            local mine = 0
            for _, t in ipairs(targets) do
                if leds:owns(t.entry.object, t.token) then
                    mine = mine + 1
                    apply(t, lit)
                end
            end
            if mine == 0 then
                return OK -- something else set them: stop blinking
            end
        end
    end
end
