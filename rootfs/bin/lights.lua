-- bin/lights.lua
-- lights [WHICH] [WHAT]   shows and sets Lights Control Panels: on or off,
-- intensity, colour slot, and whether the lights follow the time of day.
--
-- A tool for the game's buildings, so it reads like plain words (the same
-- pattern as indicator and scanner), while behaving like any other command:
-- --help, an exit status, errors on stderr, output you can grep. A panel
-- controls every light on its power circuit behind it.
--   lights                     the panels, numbered
--   lights off                 every panel's lights off (on, toggle)
--   lights 2 40%               panel 2 at 40% intensity
--   lights color 1             use colour slot 1 (red, unless changed in the game)
--   lights nightmode on        only light up at night
local columns = require("columns")
local objects = require("objects")

local insert = table.insert
local read = objects.read
local OK, FAIL, USAGE = 0, 1, 2
-- The game's light colour slots and their colours until a player changes
-- them (the colours can't be read from a panel).
local SLOTS = {[0] = "white", "red", "yellow", "green", "light blue", "blue", "purple"}

local HELP = [[usage: lights [WHICH] [WHAT]

Shows and sets the Lights Control Panels on the network. Each controls the
lights wired to it with a Light Connector, as a group.

  lights                       list them, numbered
  lights 1                     one panel
  lights off                   lights off (on, toggle)
  lights 40%                   intensity, 0% to 100%
  lights color 1               use colour slot 1 (0 to 6; their colours are
                               the game's, shared by every light using the
                               slot: white, red, yellow, green, light blue,
                               blue, purple until changed in the game)
  lights nightmode on          the game's night mode: light only at night
                               (nightmode off: light all the time)

WHICH   a nickname (set it in the game), a number from the list, all, or a
        device name like lights0. Left out: all of them.

Flags: -q --quiet  -h --help]]

--- The panels, numbered: {dev, object, number, nick, name}.
local function list()
    local found = {}
    for _, dev in ipairs(require("devices").list) do
        if dev.driver and dev.driver.name == "lights_panel" then
            local nick = read(dev.object, "nick")
            nick = type(nick) == "string" and nick ~= "" and nick or nil
            insert(found, {dev = dev, object = dev.object, number = #found + 1, nick = nick,
                           name = nick or ("panel " .. (#found + 1))})
        end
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
    for _, e in ipairs(all) do
        if e.dev.name == lower or (e.nick and e.nick:lower() == lower) then
            insert(found, e)
        end
    end
    return #found > 0 and found or nil
end

--- "slot 1 (red by default)"
local function slotText(slot)
    return "slot " .. tostring(slot) .. (SLOTS[slot] and (" (" .. SLOTS[slot] .. " by default)") or "")
end

--- What a panel is set to now: {on, intensity (0 to 1), slot, nightmode}.
local function state(e)
    local o = e.object
    return {on = read(o, "isLightEnabled"), intensity = read(o, "intensity"), slot = read(o, "colorSlot"),
            nightmode = read(o, "isTimeOfDayAware")}
end

local function percent(x)
    return type(x) == "number" and ("%d%%"):format(math.floor(x * 100 + 0.5)) or "?"
end

local function onText(v)
    return v == true and "on" or (v == false and "off" or "?")
end

local function show(entries, shell)
    local rows = {{"#", "NAME", "LIGHTS", "INTENSITY", "COLOUR", "NIGHT MODE", "DEVICE"}}
    for _, e in ipairs(entries) do
        local s = state(e)
        insert(rows, {e.number, e.name, onText(s.on), percent(s.intensity), slotText(s.slot),
                      s.nightmode == true and "on" or (s.nightmode == false and "off" or "?"), e.dev.name})
    end
    for _, line in ipairs(columns.format(rows, {width = shell.width or 80, shrink = {2}})) do
        shell.print(line)
    end
end

local function details(e, shell)
    local s = state(e)
    shell.print(e.nick and ("%s (panel %d, %s)"):format(e.nick, e.number, e.dev.name) or
                    ("panel %d (%s)"):format(e.number, e.dev.name))
    shell.print("  lights:     " .. onText(s.on))
    shell.print("  intensity:  " .. percent(s.intensity))
    shell.print("  colour:     " .. slotText(s.slot))
    shell.print("  night mode: " .. (s.nightmode == true and "on (lights only at night)" or
                    (s.nightmode == false and "off (lights all the time)" or "?")))
end

--- Reads the words: {which, set = {field, value} or {toggle = true}, quiet,
--- help}, or nil and what is wrong.
local function parseArgs(args, all)
    local o, words = {}, {}
    for _, a in ipairs(args) do
        if a == "-h" or a == "--help" then
            o.help = true
        elseif a == "-q" or a == "--quiet" then
            o.quiet = true
        elseif a:sub(1, 1) == "-" and #a > 1 then
            return nil, "unknown option " .. a
        else
            insert(words, a)
        end
    end
    local first = words[1] and words[1]:lower()
    local WORDS = {on = true, off = true, toggle = true, color = true, colour = true, nightmode = true}
    if first and not WORDS[first] and not first:find("%%$") then
        local chosen = pick(all, words[1])
        if not chosen then
            return nil, tonumber(words[1]) and ("there is no panel " .. words[1] .. " (" .. #all .. " found)") or
                       ("'" .. words[1] .. "' isn't a panel or a word I know (try lights --help)")
        end
        o.which = chosen
        table.remove(words, 1)
        first = words[1] and words[1]:lower()
    end
    if not first then
        return o
    end
    local second = words[2] and words[2]:lower()
    if words[3] or (second and first ~= "color" and first ~= "colour" and first ~= "nightmode") then
        return nil, "too many words (try lights --help)"
    end
    if first == "on" or first == "off" then
        o.set = {field = "isLightEnabled", value = first == "on"}
    elseif first == "toggle" then
        o.set = {toggle = true}
    elseif first:find("%%$") then
        local n = tonumber(first:sub(1, -2))
        if not n or n < 0 or n > 100 then
            return nil, "intensity goes from 0% to 100%"
        end
        o.set = {field = "intensity", value = n / 100}
    elseif first == "color" or first == "colour" then
        local n = tonumber(second)
        if not n or not SLOTS[n] or n ~= math.floor(n) then
            return nil, "color takes a colour slot from 0 to 6, like color 1 (red by default)"
        end
        o.set = {field = "colorSlot", value = n}
    elseif first == "nightmode" then
        if second ~= "on" and second ~= "off" then
            return nil, "nightmode on (light only at night) or nightmode off (light all the time)"
        end
        o.set = {field = "isTimeOfDayAware", value = second == "on"}
    end
    return o
end

local function describe(field, value)
    if field == "isLightEnabled" then
        return "lights " .. onText(value)
    elseif field == "intensity" then
        return "intensity " .. percent(value)
    elseif field == "colorSlot" then
        return "colour " .. slotText(value)
    end
    return value and "night mode on: lights only at night" or "night mode off: lights all the time"
end

return function(args, shell)
    local all = list()
    local o, err = parseArgs(args, all)
    if not o then
        shell.eprint("lights: " .. err)
        return USAGE
    end
    if o.help then
        shell.print(HELP)
        return OK
    end
    if #all == 0 then
        shell.eprint("lights: no Lights Control Panels found (connect one to this computer's network)")
        return FAIL
    end
    local entries = o.which or all
    if not o.set then
        if o.which and #entries == 1 then
            details(entries[1], shell)
        else
            show(entries, shell)
        end
        return OK
    end
    local status = OK
    for _, e in ipairs(entries) do
        local field, value = o.set.field, o.set.value
        if o.set.toggle then
            field, value = "isLightEnabled", read(e.object, "isLightEnabled") ~= true
        end
        local ok, why = pcall(function()
            e.object[field] = value
        end)
        local now = read(e.object, field)
        local same = now == value or (type(now) == "number" and type(value) == "number" and math.abs(now - value) < 1e-3)
        if not ok or not same then
            shell.eprint("lights: " .. e.name .. ": " .. (ok and ("the game kept " .. describe(field, now)) or tostring(why)))
            status = FAIL
        elseif not o.quiet then
            shell.print(e.name .. ": " .. describe(field, now) .. ".")
        end
    end
    return status
end
