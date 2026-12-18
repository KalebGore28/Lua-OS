-- lib/panels.lua
-- Control panels and their modules, like the Linux input subsystem. The
-- control_panel driver hands it Large Control Panels and Large Vertical
-- Control Panels (panel0, panel1, ...); the panel command uses it.
--
-- Only the panel is connected by cable, but each module sends its own
-- signals, so the panel's modules are registered with the device manager
-- as parts of it (devices.addChild) and their signals come here. The
-- modules are looked at again once a second, so modules built or taken
-- off in the game are noticed.
--
-- Each module gets a kind and a number on its panel, in the panel's own
-- order: button 1, button 2, lever 1, knob 1, display 1, screen 1, ...
-- What happens (a press, a flip, a turn, a tap) is kept as events with a
-- sequence number, so commands can wait for or follow new ones.
--
-- self.list: {dev, object, vertical, modules = {entry...}, size = {x, y}}
-- a module entry: {object, kind, label, number, class, pos = "x,y"|nil,
--   turns (an endless knob: + right, - left), state (last known)}
local objects = require("objects")
local devices = require("devices")
local gpu = require("gpu")
local log = require("log")

local insert, remove = table.insert, table.remove

local panels = {
    EVENTS = 100,
    list = {},
    -- The kinds, as the panel command names them.
    KINDS = {"button", "stop", "lever", "switch", "knob", "encoder", "display", "gauge", "clock", "light", "buzzer",
             "screen", "plug", "module"},
    NOUNS = {button = "button", stop = "stop button", lever = "lever", switch = "switch", knob = "knob",
             encoder = "encoder", display = "display", gauge = "gauge", clock = "clock", light = "light",
             buzzer = "buzzer", screen = "screen", plug = "blank plug", module = "module"},
    -- setBackgroundColor's number of arguments, per class: it differs (a
    -- call with too few crashes the game), so only these are used.
    BACKGROUND_ARGS = {GaugeModule = 3, MediumGaugeModule = 4, ClockModule = 4}
}

-- What each module class has, from FicsIt-Networks' docs. Only these are
-- used: asking a module for something it doesn't have puts a warning in
-- the game's console, even inside pcall.
-- The mushroom buttons, the big gauge and the large clock have no page in
-- the docs: they are given their smaller siblings' members (seen in-game:
-- a mushroom button sends Trigger(true) like a push button), leaving out
-- anything whose number of arguments differs between sizes.
local MEMBERS = {
    ModuleButton = {"trigger", "setColor"},
    MushroomPushbuttonModule = {"setColor", "state", "enabled", "operationalMode"},
    MushroomPushbuttonModuleBig = {"setColor", "state", "enabled", "operationalMode"},
    EncoderModule = {"enabled", "setColor"},
    BuzzerModule = {"beep", "stop", "frequency", "volume", "attackTime", "attackCurve", "decayTime", "decayCurve",
                    "isPlaying"},
    GaugeModule = {"percent", "limit", "setColor", "setBackgroundColor"},
    MediumGaugeModule = {"percent", "limit", "setColor", "setBackgroundColor"},
    BigGaugeModule = {"percent", "limit", "setColor"},
    -- A clock has setColor in the docs, but in-game it changes nothing on
    -- either clock (the user tried both), so it is left out: its colours
    -- are the face and the hands.
    ClockModule = {"hand1", "hand2", "manualMode", "setBackgroundColor", "setHand1Color", "setHand2Color"},
    LargeClockModule = {"hand1", "hand2", "manualMode"},
    Build_ModulePlug_C = {},
    PushbuttonModule = {"Trigger", "setColor", "state", "enabled", "operationalMode"},
    ModuleStopButton = {"trigger"},
    ModuleSwitch = {"state"},
    SwitchModule2Position = {"state", "enabled", "setColor"},
    SwitchModule3Position = {"state", "enabled", "setColor"},
    ModulePotentiometer = {"rotate"},
    PotentiometerModule = {"value", "min", "max", "enabled", "setColor"},
    PotWDisplayModule = {"value", "min", "max", "enabled", "autovalue", "setText", "setColor"},
    ModuleTextDisplay = {"text", "size", "monospace"},
    LargeMicroDisplayModule = {"setText", "setColor"},
    SquareMicroDisplayModule = {"setText", "setColor"},
    MicroDisplayModule = {"setText", "setColor"},
    IndicatorModule = {"setColor"}
}
for class, list in pairs(MEMBERS) do
    local set = {}
    for _, member in ipairs(list) do
        set[member] = true
    end
    MEMBERS[class] = set
end

--- True if module entry `m` has `member` (a property or a function). A
--- module of a class Lua-OS doesn't know is assumed to (it is tried).
function panels.has(m, member)
    local set = m.class and MEMBERS[m.class]
    if not set then
        return m.class == nil
    end
    return set[member] == true
end

-- FicsIt-Networks module classes, a subclass before its parent.
local CLASSES = {
    {class = "ModuleStopButton", kind = "stop", label = "Stop button"},
    {class = "MushroomPushbuttonModuleBig", kind = "button", label = "Big mushroom button"},
    {class = "MushroomPushbuttonModule", kind = "button", label = "Mushroom button"},
    {class = "EncoderModule", kind = "encoder", label = "Encoder"},
    {class = "BuzzerModule", kind = "buzzer", label = "Buzzer"},
    {class = "BigGaugeModule", kind = "gauge", label = "Big gauge"},
    {class = "MediumGaugeModule", kind = "gauge", label = "Medium gauge"},
    {class = "GaugeModule", kind = "gauge", label = "Gauge"},
    {class = "LargeClockModule", kind = "clock", label = "Large clock"},
    {class = "ClockModule", kind = "clock", label = "Clock"},
    {class = "Build_ModulePlug_C", kind = "plug", label = "Blank plug"},
    {class = "PushbuttonModule", kind = "button", label = "Push button"},
    {class = "ModuleButton", kind = "button", label = "Button"},
    {class = "SwitchModule3Position", kind = "switch", label = "3-position switch"},
    {class = "SwitchModule2Position", kind = "lever", label = "Switch"},
    {class = "ModuleSwitch", kind = "lever", label = "Lever"},
    {class = "PotWDisplayModule", kind = "knob", label = "Potentiometer with display"},
    {class = "PotentiometerModule", kind = "knob", label = "Potentiometer"},
    {class = "ModulePotentiometer", kind = "knob", label = "Potentiometer (endless)", endless = true},
    {class = "ModuleTextDisplay", kind = "display", label = "Text display"},
    {class = "LargeMicroDisplayModule", kind = "display", label = "Large micro display"},
    {class = "SquareMicroDisplayModule", kind = "display", label = "Square micro display"},
    {class = "MicroDisplayModule", kind = "display", label = "Micro display"},
    {class = "IndicatorModule", kind = "light", label = "Indicator"},
    {class = "ModuleScreen", kind = "screen", label = "Screen"},
    {class = "FINModuleScreen", kind = "screen", label = "Screen"}
}

-- When a class can't be asked: words in the type's name, in this order.
local WORDS = {
    {"encoder", "encoder", "Encoder"}, {"buzzer", "buzzer", "Buzzer"}, {"gauge", "gauge", "Gauge"},
    {"clock", "clock", "Clock"}, {"plug", "plug", "Blank plug"},
    {"stop", "stop", "Stop button"}, {"screen", "screen", "Screen"}, {"textdisplay", "display", "Text display"},
    {"microdisplay", "display", "Micro display"}, {"potw", "knob", "Potentiometer with display"},
    {"potentiometer", "knob", "Potentiometer"}, {"3position", "switch", "3-position switch"},
    {"lever", "lever", "Lever"}, {"switch", "lever", "Switch"}, {"button", "button", "Button"},
    {"display", "display", "Display"}, {"indicator", "light", "Indicator"}
}

local seen = {} -- unknown type names already logged

local function typeName(object)
    return objects.typeName(object)
end

--- What a module is: kind, label, class (nil if not known), endless.
function panels.identify(module)
    -- Its type is its class name (Object<ModuleSwitch>), seen in-game.
    local name = typeName(module)
    for _, c in ipairs(CLASSES) do
        if c.class == name then
            return c.kind, c.label, c.class, c.endless
        end
    end
    for _, c in ipairs(CLASSES) do
        local ok, is = pcall(function()
            local class = classes[c.class]
            return class ~= nil and module:isA(class)
        end)
        if ok and is then
            return c.kind, c.label, c.class, c.endless
        end
    end
    local lower = typeName(module):lower():gsub("[^%w]", "")
    for _, w in ipairs(WORDS) do
        if lower:find(w[1], 1, true) then
            return w[2], w[3], nil, nil
        end
    end
    if not seen[typeName(module)] then
        seen[typeName(module)] = true
        log.info("panel", "A module Lua-OS doesn't know yet: ", typeName(module))
    end
    return "module", "Module (" .. typeName(module) .. ")", nil, nil
end

local seq = 0

--- The latest event number, so a command can wait for newer ones.
function panels.seq()
    return seq
end

local function record(p, m, what, value, raw, quiet)
    seq = seq + 1
    -- quiet: shown only by panel watch --raw (a release, a mouse move).
    insert(p.events, {seq = seq, at = computer.millis(), module = m, what = what, value = value, raw = raw,
                      quiet = quiet})
    while #p.events > panels.EVENTS do
        remove(p.events, 1)
    end
end

local function call(object, method, ...)
    local args = table.pack(...)
    local ok, a, b = pcall(function()
        return object[method](object, table.unpack(args, 1, args.n))
    end)
    if ok then
        return a, b
    end
    return nil
end

local function read(object, name)
    local ok, value = pcall(function()
        return object[name]
    end)
    if ok then
        return value -- false stays false
    end
    return nil
end

--- Where each module sits ("x,y", 0,0 bottom left), for a Large Control
--- Panel. A vertical panel has several faces and isn't asked (its face
--- count isn't known, and asking past the end may not be safe).
local function positions(p)
    local found = {}
    if p.vertical then
        return found
    end
    local sx, sy = call(p.object, "getPanelSize")
    sx, sy = tonumber(sx) or 0, tonumber(sy) or 0
    p.size = {sx, sy}
    for x = 0, math.min(sx, 32) - 1 do
        for y = 0, math.min(sy, 32) - 1 do
            local module = call(p.object, "getModule", x, y)
            if module ~= nil and objects.valid(module) then
                local known = false
                for _, f in ipairs(found) do
                    known = known or objects.same(f.object, module)
                end
                if not known then
                    insert(found, {object = module, pos = x .. "," .. y})
                end
            end
        end
    end
    return found
end

local function screenDev(p, m)
    -- m.type was saved when it was added: a removed screen can't be asked.
    return {name = p.dev.name .. "-screen" .. m.number, object = m.object, type = m.type, label = "Screen module"}
end

--- Looks at a panel's modules again; numbers them and listens to new ones.
function panels.refresh(self, p)
    local ok, modules = pcall(function()
        return p.object:getModules()
    end)
    if not ok or type(modules) ~= "table" then
        return
    end
    -- A module just taken off can still be listed for a moment, as an
    -- invalid handle: leave it out.
    local live = {}
    for _, object in ipairs(modules) do
        if objects.valid(object) then
            insert(live, object)
        end
    end
    modules = live
    -- Nothing added or taken off: keep everything as it is.
    if #modules == #p.modules then
        local same = true
        for _, object in ipairs(modules) do
            local found = false
            for _, m in ipairs(p.modules) do
                found = found or objects.same(m.object, object)
            end
            same = same and found
        end
        if same then
            return
        end
    end
    local old = p.modules
    local function previous(object)
        for _, m in ipairs(old) do
            if objects.same(m.object, object) then
                return m
            end
        end
        return nil
    end
    local where = positions(p)
    -- A module keeps its number while it is on the panel, so "screen 1"
    -- stays the same screen when others are built or taken off; a new one
    -- gets the lowest number its kind has free.
    local counts, list, fresh = {}, {}, {}
    for _, object in ipairs(modules) do
        local m = previous(object)
        if not m then
            local kind, label, class, endless = panels.identify(object)
            m = {object = object, kind = kind, label = label, class = class, endless = endless, turns = 0,
                 type = typeName(object)}
            devices:addChild(p.dev, object)
            insert(fresh, m)
        end
        counts[m.kind] = (counts[m.kind] or 0) + 1
        m.pos = nil
        for _, w in ipairs(where) do
            if objects.same(w.object, object) then
                m.pos = w.pos
            end
        end
        insert(list, m)
    end
    for _, m in ipairs(fresh) do
        local n = 1
        while true do
            local taken = false
            for _, other in ipairs(list) do
                taken = taken or (other ~= m and other.kind == m.kind and other.number == n)
            end
            if not taken then
                break
            end
            n = n + 1
        end
        m.number = n
    end
    -- Listed by kind, then number.
    local order = {}
    for i, kind in ipairs(panels.KINDS) do
        order[kind] = i
    end
    table.sort(list, function(a, b)
        if a.kind ~= b.kind then
            return (order[a.kind] or 99) < (order[b.kind] or 99)
        end
        return a.number < b.number
    end)
    -- Modules taken off.
    for _, m in ipairs(old) do
        local kept = false
        for _, n in ipairs(list) do
            kept = kept or objects.same(n.object, m.object)
        end
        if not kept then
            log.info("panel", p.dev.name, ": removed ", m.kind, " ", m.number, " (", m.type, ")")
            -- Each step on its own, so one failing can't keep a GPU taken.
            local function try(what, f)
                local ok_rm, err = xpcall(f, function(e)
                    return debug.traceback(tostring(e), 2)
                end)
                if not ok_rm then
                    log.warn("panel", p.dev.name, ": could not ", what, " ", m.kind, " ", m.number, ": ", err)
                end
            end
            try("stop listening to", function()
                devices:removeChild(p.dev, m.object)
            end)
            if m.kind == "screen" then
                try("free the GPU of", function()
                    gpu:removeScreen(screenDev(p, m))
                end)
            end
        end
    end
    p.modules = list
    for _, m in ipairs(fresh) do
        log.info("panel", p.dev.name, ": added ", m.kind, " ", m.number, " (", m.type, ")",
            m.pos and (" at " .. m.pos) or "")
    end
    -- New screens join the graphics subsystem (a spare GPU pairs with them).
    for _, m in ipairs(list) do
        if m.kind == "screen" and not m.screen then
            m.screen = true
            gpu:addScreen(screenDev(p, m), function(name, ...)
                panels.screenEvent(p, m, name, ...)
            end)
        end
    end
    local parts = {}
    for _, kind in ipairs(panels.KINDS) do
        if counts[kind] then
            insert(parts, counts[kind] .. " " .. panels.NOUNS[kind] .. (counts[kind] > 1 and "s" or ""))
        end
    end
    log.info("panel", p.dev.name, ": ", #list > 0 and table.concat(parts, ", ") or "no modules")
end

--- Driver API: a panel was found.
function panels.add(self, dev, vertical)
    local p = {dev = dev, object = dev.object, vertical = vertical, modules = {}, events = {}}
    insert(self.list, p)
    log.status("OK", "panel", "Found ", dev.label, " ", dev.name)
    self:refresh(p)
end

--- Driver API: it is gone.
function panels.remove(self, dev)
    for i, p in ipairs(self.list) do
        if objects.same(p.object, dev.object) then
            for _, m in ipairs(p.modules) do
                if m.kind == "screen" then
                    gpu:removeScreen(screenDev(p, m))
                end
            end
            remove(self.list, i)
            log.status("WARN", "panel", dev.label, " ", dev.name, " was removed")
            return
        end
    end
end

function panels.find(self, dev)
    for _, p in ipairs(self.list) do
        if objects.same(p.object, dev.object) then
            return p
        end
    end
    return nil
end

--- Driver API: once a second.
function panels.tick(self, dev)
    local p = self:find(dev)
    if p then
        self:refresh(p)
    end
end

local function moduleOf(p, object)
    for _, m in ipairs(p.modules) do
        if objects.same(m.object, object) then
            return m
        end
    end
    return nil
end

--- Driver API: a module sent a signal. Each is kept as it came too (raw:
--- "Trigger(true)"), for panel watch --raw and the journal.
function panels.moduleEvent(self, dev, object, name, ...)
    local p = self:find(dev)
    local m = p and moduleOf(p, object)
    if not m then
        return
    end
    local args = table.pack(...)
    local shown = {}
    for i = 1, args.n do
        shown[i] = log.str(args[i])
    end
    local raw = name .. "(" .. table.concat(shown, ", ") .. ")"
    log.debug("panel", dev.name, " ", m.kind, " ", m.number, ": ", raw)
    local a = args[1]
    if name == "Trigger" then
        -- A push button in a two-signal mode says pressed (true) and
        -- released (false); the others only say pressed.
        record(p, m, a == false and "released" or "pressed", nil, raw)
    elseif name == "ChangeState" then
        if type(a) == "number" then
            m.state = a
            record(p, m, "position", a, raw)
        else
            m.state = a and true or false
            record(p, m, a and "on" or "off", nil, raw)
        end
    elseif name == "PotRotate" then
        m.turns = m.turns + (a and -1 or 1)
        record(p, m, a and "left" or "right", m.turns, raw)
    elseif name == "value" and m.kind == "encoder" then
        -- An encoder says how far it turned since its last signal, not
        -- where it is; the total is kept here.
        if type(a) == "number" then
            m.turns = m.turns + a
        end
        record(p, m, "turned", a, raw)
    elseif name == "valueChanged" or name == "value" then
        m.state = a
        record(p, m, "value", a, raw)
    else
        -- A signal Lua-OS doesn't know yet: still shown, as it came.
        record(p, m, "sent", raw, raw)
    end
end

--- An event for a screen module from the GPU that drives it (it has no
--- cable of its own). Seen in-game: a screen module on a computer's GPU T2
--- sends OnMouseEnter when a player starts pointing at it, OnMouseMove
--- (where, in pixels) while they do, OnMouseLeave when they look away, and
--- OnMouseDown / OnMouseUp for a click, whose second value says the
--- buttons (1 left, 2 right, 3 both). So: "looked at", "clicked X,Y left",
--- "looked away"; releases and moves only in raw (moves come many a
--- second).
function panels.screenEvent(p, m, name, ...)
    local args = table.pack(...)
    local function where(v)
        if type(v) == "number" then
            return nil
        end
        local x, y = read(v, "x"), read(v, "y")
        if type(x) == "number" and type(y) == "number" then
            return math.floor(x) .. "," .. math.floor(y)
        end
        return nil
    end
    -- The GPU T2 gives a Vector2D; the GPU T1 gives x, y.
    local at = where(args[1])
    if not at and type(args[1]) == "number" and type(args[2]) == "number" then
        at = math.floor(args[1]) .. "," .. math.floor(args[2])
    end
    local shown = {}
    for i = 1, args.n do
        shown[i] = (i == 1 and at and where(args[1])) and ("(" .. at .. ")") or log.str(args[i])
    end
    local raw = name .. "(" .. table.concat(shown, ", ") .. ")"
    if name == "OnMouseEnter" then
        m.looking, m.at = true, at
        record(p, m, "looked at", at, raw)
    elseif name == "OnMouseLeave" then
        m.looking = false
        record(p, m, "looked away", nil, raw)
    elseif name == "OnMouseMove" then
        m.looking, m.at = true, at
        record(p, m, "pointed", at, raw, true)
        return -- many a second: not written to the journal
    elseif name == "OnMouseDown" then
        -- T2: (Vector2D, buttons); T1: (x, y, buttons).
        local buttons = tonumber(where(args[1]) and args[2] or args[3]) or 0
        local which = (buttons % 4 == 3) and "both" or ((buttons % 4 == 2) and "right" or "left")
        record(p, m, "clicked", (at and (at .. " ") or "") .. which, raw)
    elseif name == "OnMouseUp" then
        record(p, m, "released", at, raw, true)
    else
        record(p, m, "sent", raw, raw, true)
    end
    log.debug("panel", p.dev.name, " screen ", m.number, ": ", raw)
end

--- Driver API: the panel itself sent a signal. Kept as it came (panel
--- watch --raw), as one of its modules may speak through it.
function panels.panelEvent(self, dev, name, ...)
    local p = self:find(dev)
    if not p then
        return
    end
    local args = table.pack(...)
    local shown, from = {}, nil
    for i = 1, args.n do
        shown[i] = log.str(args[i])
        from = from or moduleOf(p, args[i]) -- an argument that is one of its modules
    end
    local raw = name .. "(" .. table.concat(shown, ", ") .. ")"
    log.debug("panel", dev.name, ": ", raw)
    local m = from or {kind = "panel", number = 0, label = "the panel itself"}
    record(p, m, "sent", raw, raw)
end

--- What a module shows or is set to now, in a few words.
function panels.state(m)
    local o = m.object
    local function read(_, name)
        if not panels.has(m, name) then
            return nil
        end
        return panels.read(o, name)
    end
    if m.kind == "lever" then
        local s = read(o, "state")
        if type(s) == "boolean" then
            return s and "on" or "off"
        end
    elseif m.kind == "switch" then
        local s = read(o, "state")
        if type(s) == "number" then
            return "position " .. s
        end
    elseif m.kind == "knob" then
        if m.endless then
            return "turned " .. m.turns
        end
        local v, lo, hi = read(o, "value"), read(o, "min"), read(o, "max")
        if type(v) == "number" then
            return tostring(v) .. ((type(lo) == "number" and type(hi) == "number") and (" (" .. lo .. "-" .. hi .. ")") or "")
        end
        return m.state ~= nil and tostring(m.state) or "turned " .. m.turns
    elseif m.kind == "display" then
        local t = read(o, "text")
        if type(t) == "string" then
            t = t:gsub("\n", " / ")
            return t == "" and "(blank)" or ('"' .. (#t > 24 and (t:sub(1, 23) .. "~") or t) .. '"')
        end
        return m.shown and ('"' .. m.shown .. '"') or ""
    elseif m.kind == "button" then
        local s = read(o, "state")
        if type(s) == "boolean" then
            return s and "held" or ""
        end
    elseif m.kind == "encoder" then
        return "turned " .. m.turns .. " in all"
    elseif m.kind == "gauge" then
        local v, limit = read(o, "percent"), read(o, "limit")
        if type(v) == "number" then
            return ("%d%%"):format(math.floor(v * 100 + 0.5)) ..
                       (type(limit) == "number" and (", limit %d%%"):format(math.floor(limit * 100 + 0.5)) or "")
        end
    elseif m.kind == "clock" then
        -- The hands as the clock gives them (their units aren't in the docs).
        local h1, h2, manual = read(o, "hand1"), read(o, "hand2"), read(o, "manualMode")
        local hands = (type(h1) == "number" and type(h2) == "number") and
                          ("hands %.3g %.3g"):format(h1, h2) or ""
        if type(manual) == "boolean" then
            return hands .. (hands ~= "" and ", " or "") .. (manual and "set by hand" or "game time")
        end
        return hands
    elseif m.kind == "buzzer" then
        local hz, playing = read(o, "frequency"), read(o, "isPlaying")
        return (type(hz) == "number" and (("%g Hz"):format(hz)) or "") .. (playing == true and ", playing" or "")
    elseif m.kind == "screen" then
        local g = gpu:gpuFor(o)
        local looked = m.looking and (", looked at" .. (m.at and (" (" .. m.at .. ")") or "")) or ""
        return (g and ("driven by " .. g.dev.name) or "no GPU") .. looked
    end
    return ""
end

--- The modules of a panel with this kind (and number, if given).
function panels.modulesOf(p, kind, number)
    local found = {}
    for _, m in ipairs(p.modules) do
        if (kind == nil or m.kind == kind) and (number == nil or m.number == number) then
            insert(found, m)
        end
    end
    return found
end

--- The events of a panel newer than `after`.
function panels.eventsAfter(p, after)
    local found = {}
    for _, ev in ipairs(p.events) do
        if ev.seq > after then
            insert(found, ev)
        end
    end
    return found
end

--- An event as words: "button 1 pressed", "knob 2 value 7".
function panels.describe(ev)
    local m = ev.module
    local text = (m.kind == "panel" and "panel" or (m.kind .. " " .. m.number)) .. " " .. ev.what
    if ev.value ~= nil and ev.what ~= "left" and ev.what ~= "right" then
        text = text .. " " .. tostring(ev.value)
    end
    return text
end

panels.call, panels.read = call, read

return panels
