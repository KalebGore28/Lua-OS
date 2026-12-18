-- bin/panel.lua
-- panel [PANEL] [MODULE [N]] [WHAT]   lists control panels and their
-- modules, sets them, and waits for or follows what happens on them.
--
-- A tool for the game's buildings, so it reads like plain words (the same
-- pattern as indicator and scanner), while behaving like any other command:
-- --help, an exit status, errors on stderr, output you can grep. The
-- modules are slow to use one at a time from the prompt; wait and watch
-- make them useful in scripts:
--   while panel wait button 1; do panel display 1 show "Pressed"; done
--   panel watch | while read kind n what; do ...; done
--
-- Modules are named by kind and number on their panel: button 1, stop 1,
-- lever 1, switch 1, knob 1, display 1, light 1, screen 1 (panel 1 lists
-- them). PANEL can be left out when there is one panel.
local colors = require("colors")
local gpu = require("gpu")
local panels = require("panels")

local insert, concat = table.insert, table.concat
local OK, FAIL, USAGE, INTERRUPTED = 0, 1, 2, 130
local read = panels.read

local HELP = [==[usage: panel [PANEL] [MODULE [N]] [WHAT]

Lists the control panels on the network and their modules, sets the
modules, and waits for or follows what happens on them.

  panel                        the panels (and the modules, if just one)
  panel 1                      panel 1's modules: kind, place, state
  panel button 1 red           a button's light (a colour, a brightness, off)
  panel button 1 press         press it from here
  panel lever 1 on             on, off or flip
  panel switch 1 position 2    a 3-position switch: 0, 1 or 2
  panel knob 1 set 5           a potentiometer's value (range 0 10 too)
  panel knob 1 turn left       an endless one: turn left or right
  panel display 1 show Ready   text on a display (\n starts a new line)
  panel display 1 size 3       its text size (mono on|off, clear)
  panel screen 1 show Hello    text on a screen module (needs a spare GPU)
  panel watch                  a line for each press, flip, turn or click,
                               and when someone looks at a screen or away
  panel watch --raw            each signal as the module sent it
  panel wait button 1          until it is pressed (prints what happened)
  panel wait lever 1 on        until the lever is on
  panel wait screen 1          until someone clicks the screen (prints where
                               and which button; looked at and away too)
  panel wait                   until anything happens

PANEL   a nickname (set it in the game), a number from the list, all, or
        a device name like panel0. Left out when there is only one.
MODULE  button stop lever switch knob display light screen, and a number;
        without a number: every module of that kind (wait: any of them).

In scripts:
  while panel wait button 1; do panel display 1 show "Pressed"; done
  panel watch | while read kind n what; do echo "$kind $n: $what"; done

Flags: --timeout SECONDS (wait gives up, exit 1)  --raw (watch: signals as
       they came)  -q --quiet  -h --help]==]

local KIND_WORDS = {
    button = "button", buttons = "button", stop = "stop", lever = "lever", levers = "lever", switch = "switch",
    switches = "switch", knob = "knob", knobs = "knob", potentiometer = "knob", pot = "knob", dial = "knob",
    display = "display", displays = "display", text = "display", light = "light", lights = "light",
    indicator = "light", screen = "screen", screens = "screen", module = "module", modules = "module"
}

local function nickOf(object)
    local ok, nick = pcall(function()
        return object.nick
    end)
    return ok and type(nick) == "string" and nick ~= "" and nick or nil
end

--- The panels, numbered: {p, number, nick, name, device}.
local function list()
    local found = {}
    for i, p in ipairs(panels.list) do
        local nick = nickOf(p.object)
        insert(found, {p = p, number = i, nick = nick, name = nick or ("panel " .. i), device = p.dev.name})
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

local function moduleName(m)
    if m.kind == "panel" then
        return "panel"
    end
    return (m.kind == "stop" and "stop button" or m.kind) .. " " .. m.number
end

local function showPanel(entry, shell)
    local p = entry.p
    local size = p.size and p.size[1] > 0 and (", " .. p.size[1] .. "x" .. p.size[2]) or ""
    shell.print(("%s (%s%s, %s%s)"):format(entry.name, entry.nick and ("panel " .. entry.number .. ", ") or "",
        entry.device, p.dev.label, size))
    if #p.modules == 0 then
        shell.print("  no modules (build some on it)")
        return
    end
    shell.print(("  %-14s %-28s %-6s %s"):format("MODULE", "WHAT", "AT", "STATE"))
    for _, m in ipairs(p.modules) do
        shell.print(("  %-14s %-28s %-6s %s"):format(moduleName(m), m.label, m.pos or "-", panels.state(m)))
    end
end

local function showList(entries, shell)
    shell.print(("%-3s %-20s %-8s %s"):format("#", "NAME", "MODULES", "DEVICE"))
    for _, e in ipairs(entries) do
        shell.print(("%-3d %-20s %-8d %s"):format(e.number, e.name, #e.p.modules, e.device))
    end
end

--- Reads the words and flags: {which (panels), kind, number, action,
--- rest = {words}, quiet, timeout, help}, or nil and what is wrong.
local function parseArgs(args, all)
    local o, words = {}, {}
    local i = 1
    while i <= #args do
        local a = args[i]
        if a == "-h" or a == "--help" then
            o.help = true
        elseif a == "-q" or a == "--quiet" then
            o.quiet = true
        elseif a == "--raw" or a == "-r" then
            o.raw = true
        elseif a == "--timeout" or a == "-t" then
            local v = tonumber(args[i + 1])
            if not v or v < 0 then
                return nil, a .. " needs a number of seconds"
            end
            o.timeout = v
            i = i + 1
        elseif a:sub(1, 1) == "-" and #a > 1 and not tonumber(a) then
            return nil, "unknown option " .. a
        else
            insert(words, a)
        end
        i = i + 1
    end
    local function lower(n)
        return words[n] and words[n]:lower()
    end
    -- PANEL
    if words[1] and not KIND_WORDS[lower(1)] and lower(1) ~= "watch" and lower(1) ~= "wait" then
        o.which = pick(all, words[1])
        if not o.which then
            return nil, tonumber(words[1]) and ("there is no panel " .. words[1] .. " (" .. #all .. " found)") or
                       ("'" .. words[1] .. "' isn't a panel, a module or a word I know (try panel --help)")
        end
        table.remove(words, 1)
    end
    if lower(1) == "watch" or lower(1) == "wait" then
        o.action = lower(1)
        table.remove(words, 1)
    end
    -- MODULE [N]
    if words[1] and KIND_WORDS[lower(1)] then
        o.kind = KIND_WORDS[lower(1)]
        table.remove(words, 1)
        if o.kind == "stop" and lower(1) == "button" then
            table.remove(words, 1)
        end
        local n = tonumber(words[1])
        if n and n == math.floor(n) and n > 0 then
            o.number = n
            table.remove(words, 1)
        end
    end
    if o.action == "watch" and (o.kind or words[1]) then
        return nil, "watch follows whole panels: panel watch, or panel 2 watch"
    end
    if not o.action and words[1] then
        if not o.kind then
            return nil, "'" .. words[1] .. "' isn't a module (button, stop, lever, switch, knob, display, " ..
                       "light, screen) or a word I know"
        end
        o.action = "set"
    end
    o.rest = words
    return o
end

local function setColor(m, words)
    local r, g, b, glow, off
    if not panels.has(m, "setColor") then
        -- Still check the words, to say the right thing.
        for _, w in ipairs(words) do
            local lw = w:lower()
            if lw ~= "off" and not colors.BRIGHTNESS[lw] and not colors.parse(w) then
                return nil
            end
        end
        return false, "it has no light"
    end
    for _, w in ipairs(words) do
        local lw = w:lower()
        if lw == "off" then
            off = true
        elseif colors.BRIGHTNESS[lw] then
            glow = colors.BRIGHTNESS[lw]
        else
            local cr, cg, cb = colors.parse(w)
            if not cr then
                return nil
            end
            r, g, b = cr, cg, cb
        end
    end
    if off then
        r, g, b, glow = 0, 0, 0, 0
    end
    if not r then
        r, g, b = 1, 1, 1
    end
    -- All four values, always: a call missing one crashes the game.
    local ok = pcall(function()
        m.object:setColor(r, g, b, math.min(glow or colors.BRIGHTNESS.normal, colors.MAX_GLOW))
    end)
    if not ok then
        return false, "it has no light"
    end
    return true, off and "off" or (colors.describe(r, g, b, 1) .. (glow and (" (" .. colors.describeBrightness(glow) ..
               ")") or ""))
end

local function write(object, name, value)
    local ok, err = pcall(function()
        object[name] = value
    end)
    return ok, not ok and tostring(err) or nil
end

--- The text a user typed, with \n as new lines.
local function textOf(words)
    return (concat(words, " "):gsub("\\n", "\n"))
end

--- Changes one module; true and what it is now, or false and why.
local function set(m, words)
    local first = words[1] and words[1]:lower()
    local o = m.object
    if first == "press" or first == "push" then
        if m.kind ~= "button" and m.kind ~= "stop" then
            return false, "only buttons can be pressed"
        end
        -- A Button and a Stop button have trigger(); a Push button has
        -- Trigger() (which FicsIt-Networks says does nothing yet).
        local function has(name)
            -- A known class says; an unknown one is asked.
            return panels.has(m, name) and (m.class ~= nil or read(o, name) ~= nil)
        end
        local method = has("trigger") and "trigger" or (has("Trigger") and "Trigger")
        if not method then
            return false, "this button can't be pressed from a computer"
        end
        local ok, why = pcall(function()
            o[method](o)
        end)
        return ok, ok and "pressed" or tostring(why)
    elseif first == "enable" or first == "disable" then
        if not panels.has(m, "enabled") then
            return false, "a " .. m.label:lower() .. " can't be " .. first .. "d"
        end
        local ok, why = write(o, "enabled", first == "enable")
        return ok, ok and (first .. "d") or ("it can't be " .. first .. "d (" .. tostring(why) .. ")")
    end

    if m.kind == "lever" and (first == "on" or first == "off" or first == "flip" or first == "toggle") then
        if not panels.has(m, "state") then
            return false, "it can only be switched by hand"
        end
        local value = first == "on"
        if first == "flip" or first == "toggle" then
            value = read(o, "state") ~= true
        end
        local ok, why = write(o, "state", value)
        if not ok then
            return false, "it can only be switched by hand (" .. tostring(why) .. ")"
        end
        return true, value and "on" or "off"
    elseif m.kind == "switch" and (first == "position" or tonumber(first)) then
        local n = tonumber(first == "position" and words[2] or first)
        if not n or n < 0 or n > 2 then
            return false, "a position is 0, 1 or 2"
        end
        local ok, why = write(o, "state", math.floor(n))
        return ok, ok and ("position " .. math.floor(n)) or why
    elseif m.kind == "knob" and (first == "set" or first == "range" or first == "turn" or tonumber(first)) then
        if first == "turn" then
            local dir = words[2] and words[2]:lower()
            if dir ~= "left" and dir ~= "right" then
                return false, "turn left or turn right"
            end
            local times = tonumber(words[3]) or 1
            if m.endless then
                for _ = 1, math.max(1, math.floor(times)) do
                    -- One argument, always: anticlockwise for left.
                    local ok, err = pcall(function()
                        o:rotate(dir == "left")
                    end)
                    if not ok then
                        return false, tostring(err)
                    end
                end
                return true, "turned " .. dir
            end
            local v = panels.has(m, "value") and read(o, "value")
            if type(v) ~= "number" then
                return false, "it can't be turned from a computer"
            end
            local ok, why = write(o, "value", v + (dir == "left" and -1 or 1) * math.floor(times))
            return ok, ok and ("set to " .. tostring(read(o, "value"))) or why
        elseif not panels.has(m, "value") then
            return false, "an endless knob has no value: turn it left or right"
        elseif first == "range" then
            local lo, hi = tonumber(words[2]), tonumber(words[3])
            if not lo or not hi or lo > hi then
                return false, "range needs two numbers, low then high: range 0 10"
            end
            local ok1, why = write(o, "min", math.floor(lo))
            local ok2 = ok1 and write(o, "max", math.floor(hi))
            return ok1 and ok2, (ok1 and ok2) and ("range " .. math.floor(lo) .. " to " .. math.floor(hi)) or why
        end
        local n = tonumber(first == "set" and words[2] or first)
        if not n then
            return false, "set needs a number"
        end
        local ok, why = write(o, "value", math.floor(n))
        return ok, ok and ("set to " .. tostring(read(o, "value") or math.floor(n))) or why
    elseif (m.kind == "display" or m.kind == "screen") and (first == "show" or first == "clear") then
        local text = first == "clear" and "" or textOf({table.unpack(words, 2)})
        if m.kind == "screen" then
            local lines = {}
            for line in (text .. "\n"):gmatch("(.-)\n") do
                insert(lines, line)
            end
            local ok, why = gpu:showText(o, lines)
            return ok, ok and (first == "clear" and "cleared" or "showing it") or why
        end
        if panels.has(m, "text") and (m.class ~= nil or type(read(o, "text")) == "string") then
            local ok, why = write(o, "text", text)
            if not ok then
                return false, why
            end
        elseif panels.has(m, "setText") then
            local ok, err = pcall(function()
                o:setText(text)
            end)
            if not ok then
                return false, tostring(err)
            end
            m.shown = text
        else
            return false, "it can't show text"
        end
        return true, first == "clear" and "cleared" or "showing it"
    elseif m.kind == "display" and (first == "size" or first == "mono" or first == "monospace") then
        if not panels.has(m, first == "size" and "size" or "monospace") then
            return false, "a " .. m.label:lower() .. " has one text size and style"
        end
        if first == "size" then
            local n = tonumber(words[2])
            if not n or n <= 0 then
                return false, "size needs a number"
            end
            local ok, why = write(o, "size", math.floor(n))
            return ok, ok and ("text size " .. math.floor(n)) or ("this display has one size (" .. tostring(why) .. ")")
        end
        local on = not (words[2] and (words[2]:lower() == "off" or words[2]:lower() == "no"))
        local ok, why = write(o, "monospace", on)
        return ok, ok and ("monospace " .. (on and "on" or "off")) or why
    end

    -- A colour (button, stop, light, micro display, switch, knob).
    local ok, what = setColor(m, words)
    if ok == nil then
        return false, "'" .. concat(words, " ") .. "' isn't something a " .. m.kind .. " can do (try panel --help)"
    end
    if not ok then
        return false, what
    end
    return true, "lit " .. what
end

return function(args, shell)
    local all = list()
    local o, err = parseArgs(args, all)
    if not o then
        shell.eprint("panel: " .. err)
        return USAGE
    end
    if o.help then
        shell.print(HELP)
        return OK
    end
    if #all == 0 then
        shell.eprint("panel: no control panels found (connect a Large Control Panel or a Large Vertical Control " ..
                         "Panel to this computer's network)")
        return FAIL
    end
    local chosen = o.which or all
    local several = #chosen > 1
    local function prefix(entry)
        return several and (entry.name .. ": ") or ""
    end

    -- The modules meant (for set and wait).
    local function modules()
        local found = {}
        for _, entry in ipairs(chosen) do
            for _, m in ipairs(panels.modulesOf(entry.p, o.kind, o.number)) do
                insert(found, {m = m, entry = entry})
            end
        end
        return found
    end
    if o.kind then
        if #modules() == 0 then
            shell.eprint("panel: " .. (several and "the panels have" or (chosen[1].name .. " has")) .. " no " ..
                             (o.kind == "stop" and "stop button" or o.kind) .. (o.number and (" " .. o.number) or "") ..
                             " (see panel" .. (several and "" or (" " .. chosen[1].number)) .. ")")
            return FAIL
        end
    end

    if not o.action then
        if o.kind then
            for _, f in ipairs(modules()) do
                shell.print(("%s%-14s %-28s %s"):format(prefix(f.entry), moduleName(f.m), f.m.label, panels.state(f.m)))
            end
        elseif #chosen == 1 then
            showPanel(chosen[1], shell)
        else
            showList(chosen, shell)
        end
        return OK
    end

    if o.action == "set" then
        if several and not o.which then
            shell.eprint(("panel: which panel? There are %d: give a number, a nickname or all (see panel)"):format(
                #all))
            return USAGE
        end
        local status = OK
        for _, f in ipairs(modules()) do
            local ok, what = set(f.m, o.rest)
            if ok then
                if not o.quiet then
                    shell.print(prefix(f.entry) .. moduleName(f.m) .. ": " .. what .. ".")
                end
            else
                shell.eprint("panel: " .. prefix(f.entry) .. moduleName(f.m) .. ": " .. tostring(what))
                status = FAIL
            end
        end
        return status
    end

    local deadline = o.timeout and computer.millis() + o.timeout * 1000
    local function newEvents(after)
        local found = {}
        for _, entry in ipairs(chosen) do
            for _, ev in ipairs(panels.eventsAfter(entry.p, after)) do
                insert(found, {ev = ev, entry = entry})
            end
        end
        table.sort(found, function(a, b)
            return a.ev.seq < b.ev.seq
        end)
        return found
    end

    if o.action == "watch" then
        local seen = panels.seq()
        while true do
            if not shell.tick() then
                return INTERRUPTED
            end
            if deadline and computer.millis() >= deadline then
                return OK
            end
            if panels.seq() > seen then
                for _, n in ipairs(newEvents(seen)) do
                    if n.ev.quiet and not o.raw then
                        -- a release or a move: only in raw
                    elseif o.raw then
                        shell.print(prefix(n.entry) .. moduleName(n.ev.module) .. ": " .. (n.ev.raw or n.ev.what))
                    else
                        shell.print(prefix(n.entry) .. panels.describe(n.ev))
                    end
                end
                seen = panels.seq()
            end
        end
    end

    -- wait. A lever or switch with a state to wait for: until it is so.
    local want = o.rest[1] and o.rest[1]:lower()
    local stateWait = (o.kind == "lever" and (want == "on" or want == "off")) or
                          (o.kind == "switch" and (want == "position" or tonumber(want)))
    local wordOK = {released = true, pressed = true, away = true, looked = true, look = true, clicked = true,
                    click = true}
    if o.rest[1] and not stateWait and not wordOK[want] then
        shell.eprint("panel: wait for what? (panel wait button 1, panel wait lever 1 on, panel wait switch 1 position 2)")
        return USAGE
    end
    local function stateReached()
        for _, f in ipairs(modules()) do
            local s = read(f.m.object, "state")
            if o.kind == "lever" and s == (want == "on") then
                return f
            elseif o.kind == "switch" and s == tonumber(want == "position" and o.rest[2] or want) then
                return f
            end
        end
        return nil
    end
    local function matches(ev)
        if ev.quiet then
            return false
        end
        if o.kind and (ev.module.kind ~= o.kind or (o.number and ev.module.number ~= o.number)) then
            return false
        end
        if ev.module.kind == "button" or ev.module.kind == "stop" then
            return ev.what == (want == "released" and "released" or "pressed")
        elseif ev.module.kind == "screen" then
            -- A click, unless looked (at) or away is asked for.
            if want == "away" then
                return ev.what == "looked away"
            elseif want == "looked" or want == "look" then
                return ev.what == "looked at"
            end
            return ev.what == "clicked"
        end
        return true
    end
    local seen = panels.seq()
    while true do
        if stateWait then
            local f = stateReached()
            if f then
                if not o.quiet then
                    shell.print(prefix(f.entry) .. moduleName(f.m):gsub("stop button", "stop") .. " " ..
                                    panels.state(f.m))
                end
                return OK
            end
        elseif panels.seq() > seen then
            for _, n in ipairs(newEvents(seen)) do
                if matches(n.ev) then
                    if not o.quiet then
                        shell.print(prefix(n.entry) .. panels.describe(n.ev))
                    end
                    return OK
                end
            end
            seen = panels.seq()
        end
        if not shell.tick() then
            return INTERRUPTED
        end
        if deadline and computer.millis() >= deadline then
            return FAIL
        end
    end
end
