-- bin/machine.lua
-- machine [WHICH] [WHAT]   lists the game's recipe machines (Constructor,
-- Assembler, Smelter, ...) and miners and extractors, sets their recipe,
-- clock speed, production boost and standby, and waits for or follows what
-- they make.
--
-- A tool for the game's buildings, so it reads like plain words (the same
-- pattern as scanner and panel), while behaving like any other command:
-- --help, an exit status, errors on stderr, output you can grep. wait and
-- watch are made for scripts:
--   while machine 1 wait made; do echo "another plate"; done
--   machine watch | while read line; do ...; done
local machines = require("machines")
local columns = require("columns")
local devices = require("devices")

local insert, concat = table.insert, table.concat
local OK, FAIL, USAGE, INTERRUPTED = 0, 1, 2, 130
local read, call = machines.read, machines.call

local HELP = [[usage: machine [WHICH] [WHAT]

Lists the machines on the network (Constructor, Assembler, Smelter, ...,
and miners and extractors), sets them, and waits for or follows what they
make.

  machine                      list them, numbered
  machine 1                    everything about number 1
  machine 1 recipes            what it can make (recipes iron: just those)
  machine 1 recipe Iron Plate  make that (a name, part of one, or a number
                               from recipes)
  machine 1 clock 50           clock speed in percent (power shards raise
                               the most it takes)
  machine 1 boost 200          production boost in percent, or 2x (Somersloops
                               in the machine raise the most it takes)
  machine 1 pause              standby; start (or resume) runs it again
  machine 2 count              a miner: count each item its belt takes
                               (count off: work it out from its speed again)
  machine watch                a line for each thing made and each change
  machine 1 wait made          until it finishes a cycle (made 5: five)
  machine 1 wait stopped       until it stops (no input, output full,
                               paused, no power); wait working: until it runs
  machine 1 wait output 50     until its output holds 50 items (or m³)

WHICH   a nickname (set it in the game), a number from the list, all, a
        kind like constructors or miners, or a device name like machine0.
        Left out:
        all of them (for a change: only if there is just one).

A machine is looked at only while something watches it: this command
while it runs, machine watch or wait, or a service that subscribes to it.
Nobody watching, it costs nothing, and what it made isn't counted.

In scripts:
  machine 1 recipe Screws && machine 1 wait made 10 && machine 1 pause
  machine watch | grep made

Flags: --timeout SECONDS (wait gives up, exit 1)  --force (change the
       recipe even if the machine holds items)  -q --quiet  -h --help]]

local ACTIONS = {recipes = "recipes", recipe = "recipe", clock = "clock", speed = "clock", boost = "boost",
                 amplify = "boost", pause = "pause",
                 standby = "pause", stop = "pause", start = "start", resume = "start", unpause = "start",
                 run = "start", watch = "watch", wait = "wait", count = "count"}

local function nickOf(object)
    local ok, nick = pcall(function()
        return object.nick
    end)
    return ok and type(nick) == "string" and nick ~= "" and nick or nil
end

--- The machines, numbered: {m, number, nick, name, device}.
local function list()
    local found = {}
    for i, m in ipairs(machines.list) do
        local nick = nickOf(m.object)
        insert(found, {m = m, number = i, nick = nick, name = nick or m.name, device = m.dev.name})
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
        local kind = entry.m.name:lower()
        local family = entry.m.extractor and entry.m.extractor.kind
        if entry.device == lower or (entry.nick and entry.nick:lower() == lower) or kind == lower or
            kind .. "s" == lower or (family and (family == lower or family .. "s" == lower)) then
            insert(found, entry)
        end
    end
    return #found > 0 and found or nil
end

local function percent(x)
    return ("%d%%"):format(math.floor((x or 0) * 100 + 0.5))
end

local function stateText(m)
    local text = m.state or "?"
    -- An extractor's progress means little: several cycles pass a second.
    if m.state == "working" and type(m.progress) == "number" and not m.extractor then
        text = text .. " " .. percent(m.progress)
    elseif m.detail then
        text = text .. " (" .. m.detail .. ")"
    end
    return text
end

-- "4 MW", "450 MW", "2.5 GW".
local function megawatts(value)
    if type(value) ~= "number" then
        return "?"
    end
    if value >= 1000 then
        return (("%.2f"):format(value / 1000):gsub("%.?0+$", "") .. " GW")
    end
    return (("%.0f MW"):format(value))
end

local function itemsText(items)
    local parts = {}
    for _, it in ipairs(items) do
        insert(parts, machines.amountText(it))
    end
    return #parts > 0 and concat(parts, ", ") or "empty"
end

-- "1,234": thousands set apart, for big counts.
local function grouped(n)
    local text = tostring(math.floor(n + 0.5))
    local done
    repeat
        text, done = text:gsub("^(%d+)(%d%d%d)", "%1,%2")
    until done == 0
    return text
end

--- What an extractor digs: "Limestone (impure node)", "Water", "?".
local function oreText(m)
    local name = m.ore and m.ore.name or "?"
    return m.purity and (name .. " (" .. m.purity .. ")") or name
end

--- "300 a minute" or "300 m³ a minute", nil if unknown.
local function rateText(m, value)
    if not value then
        return nil
    end
    if m.ore and machines.isFluid(m.ore) then
        return ("%g m³ a minute"):format(math.floor(value / 1000 * 10 + 0.5) / 10)
    end
    return ("%g a minute"):format(math.floor(value * 10 + 0.5) / 10)
end

local function madeText(m, times)
    local parts = {}
    for _, p in ipairs(m.recipeInfo and m.recipeInfo.products or {}) do
        insert(parts, machines.amountText(p, times))
    end
    return #parts > 0 and concat(parts, ", ") or (times .. " cycles")
end

--- Watches the machines while the command runs (they are looked at only
--- while someone does: see lib/devices.lua), and makes sure what is shown
--- is now: a machine nobody watched yet gets two looks, a moment apart
--- (one finds where its progress is, the next whether it moves). One
--- already watched (by machine watch, or a service) is current already.
--- The subscriptions go into held, given back when the command ends. False
--- if interrupted.
local GAP_MS = 300

local function watchAll(entries, shell, held)
    for _, e in ipairs(entries) do
        insert(held, devices:subscribe(e.m.dev))
    end
    for pass = 1, 2 do
        local looked = false
        for _, e in ipairs(entries) do
            if not machines.ready(e.m) then
                machines:update(e.m)
                looked = true
            end
        end
        if not looked then
            break
        end
        if pass == 1 then
            local from = computer.millis()
            while computer.millis() - from < GAP_MS do
                if not shell.tick() then
                    return false
                end
            end
        end
    end
    return true
end

local function show(entries, shell)
    local rows = {{"#", "NAME", "MAKING", "STATE", "CLOCK", "DEVICE"}}
    for _, e in ipairs(entries) do
        local m = e.m
        local making = m.extractor and (m.extractor.activator and "its well" or oreText(m)) or m.recipeName or "-"
        insert(rows, {e.number, e.name, making, stateText(m), percent(read(m.object, "potential")), e.device})
    end
    for _, line in ipairs(columns.format(rows, {width = shell.width or 80, shrink = {2, 3, 4}})) do
        shell.print(line)
    end
end

--- "Watched for": how long since someone began watching the machine.
local function ago(since)
    local secs = math.floor((computer.millis() - since) / 1000)
    local n, unit = secs, "second"
    if secs >= 3600 then
        n, unit = math.floor(secs / 3600), "hour"
    elseif secs >= 60 then
        n, unit = math.floor(secs / 60), "minute"
    end
    return n .. " " .. unit .. (n == 1 and "" or "s")
end

--- What a recipe machine made: counted only while it is watched, so only
--- when something besides this command watches it.
local function madeLine(m, e)
    if devices:subscribers(m.dev) <= 1 or not m.watchedSince then
        return "not counted (only while something watches it: machine " .. e.number .. " watch counts)"
    end
    local over = "in the " .. ago(m.watchedSince) .. " it has been watched"
    return m.made > 0 and (m.made .. " times " .. over .. " (" .. madeText(m, m.made) .. ")") or ("nothing " .. over)
end

local function details(e, shell)
    local m, o = e.m, e.m.object
    -- A full look first: a working machine's recipe and clock speed are
    -- otherwise read again only every few seconds (machines.FULL_MS).
    -- Extractors get a full look every second anyway.
    if not m.extractor and machines.watched(m) then
        m.checkNow = true
        machines:update(m)
    end
    shell.print(("%s (machine %d, %s%s)"):format(e.name, e.number, e.device, e.nick and (", " .. m.name) or ""))
    local r = m.recipeInfo
    local cycle = read(o, "cycleTime")
    if m.extractor and m.extractor.activator then
        shell.print("  pressurizes:   its resource well, so the well's extractors pump (its clock speed sets how fast)")
    elseif m.extractor then
        local fluid = m.ore and machines.isFluid(m.ore)
        shell.print("  " .. (fluid and "pumps:  " or "mines:  ") .. "       " .. (m.ore and m.ore.name or
            "not known yet (it shows once an item leaves it)") ..
            (m.purity and ((m.purity == "impure" and ", an " or ", a ") .. m.purity .. " node") or ""))
        local now, base = machines.rate(m)
        local text = rateText(m, now)
        if text and base and math.abs(base - now) > 0.01 then
            text = text .. " (" .. rateText(m, base) .. " at 100%)"
        end
        shell.print("  rate:          " .. (text or "?") .. (m.state == "working" and "" or " when working"))
    else
        shell.print("  recipe:        " .. (r and (r.name .. ": " .. machines.recipeText(r) ..
            (type(cycle) == "number" and cycle > 0 and (", every %g s"):format(cycle) or "")) or "none"))
    end
    shell.print("  state:         " .. stateText(m))
    if m.extractor and m.extractor.activator then
        -- It makes nothing itself.
    elseif m.extractor then
        local what = m.ore and m.ore.name or "items"
        local amount = m.ore and machines.isFluid(m.ore) and (("%g m³ "):format(math.floor(m.made / 100 + 0.5) / 10)) or
                           (grouped(m.made) .. " ")
        -- Since counting was last turned on or off, or since it was first
        -- watched (it is counted only while watched).
        local from = m.madeSince or m.watchedSince
        local since = from and ("in the last " .. ago(from)) or ""
        if m.counting then
            shell.print("  made:          " .. amount .. what .. " " .. since .. ", each one counted")
        elseif devices:subscribers(m.dev) <= 1 then
            shell.print("  made:          not counted (only while something watches it: machine " .. e.number ..
                            " watch counts" .. (#(call(o, "getFactoryConnectors") or {}) > 0 and
                    (", and machine " .. e.number .. " count counts each one all the time") or "") .. ")")
        else
            shell.print("  made:          about " .. amount .. what .. " " .. since .. ", from its speed" ..
                (#(call(o, "getFactoryConnectors") or {}) > 0 and
                    ("; machine " .. e.number .. " count counts each one") or ""))
        end
    else
        shell.print("  made:          " .. madeLine(m, e))
    end
    local lo, hi = read(o, "minPotential"), read(o, "maxPotential")
    shell.print("  clock speed:   " .. percent(read(o, "potential")) ..
        ((type(lo) == "number" and type(hi) == "number") and (" (" .. percent(lo) .. " to " .. percent(hi) ..
            (hi <= 1 and "; power shards raise it" or "") .. ")") or ""))
    -- Somersloops: more made from the same input, for more power.
    local boost, bmax = read(o, "productionBoost"), read(o, "maxProductionBoost")
    -- Miners take no Somersloops (canChangeProductionBoost is false).
    if type(boost) == "number" and not (m.extractor and read(o, "canChangeProductionBoost") == false) then
        shell.print("  boost:         " .. percent(boost) .. (type(bmax) == "number" and
            (bmax > 1 + 1e-6 and (" (up to " .. percent(bmax) .. " with its Somersloops)") or
                " (Somersloops raise it)") or ""))
    end
    local mw = read(o, "powerConsumProducing")
    local has = machines.power(m)
    local text = type(mw) == "number" and (megawatts(mw) .. " when working") or "?"
    -- Some (the Particle Accelerator) draw more and less over each cycle.
    local low, high = m.drawLow, m.drawHigh
    if low and high and high - low > math.max(1, high * 0.01) then
        text = megawatts(mw) .. " now; it swings with the cycle (" .. megawatts(low) .. " to " .. megawatts(high) ..
                   " seen at this clock speed)"
    end
    shell.print("  power:         " .. text .. (has == false and ", none now" or ""))
    local productivity = read(o, "productivity")
    local activator = m.extractor and m.extractor.activator
    -- A pressurizer's productivity stays 0 while it runs.
    if type(productivity) == "number" and not activator then
        shell.print("  productivity:  " .. percent(productivity) .. " (the game's average)")
    end
    if not m.extractor then
        shell.print("  input:         " .. itemsText((machines.slots(machines.input(m)))))
    end
    if not activator then
        shell.print("  output:        " .. itemsText((machines.slots(machines.output(m)))))
    end
    -- Pipes, on the machines that take or make fluids.
    local pipes = call(o, "getPipeConnectors")
    if type(pipes) == "table" and #pipes > 0 then
        local parts = {}
        for i, pc in ipairs(pipes) do
            if read(pc, "isConnected") then
                local content, flow = read(pc, "fluidBoxContent"), read(pc, "fluidBoxFlowThrough")
                insert(parts, ("%d: %s m³%s"):format(i, type(content) == "number" and ("%.1f"):format(content) or "?",
                    type(flow) == "number" and flow > 0 and (", %.2f m³/s"):format(flow) or ""))
            else
                insert(parts, i .. ": not connected")
            end
        end
        shell.print("  pipes:         " .. concat(parts, "; "))
    end
end

-- Text width on the screen ("m³" is one character, two bytes).
local function width(text)
    return utf8 and utf8.len(text) or #text
end

--- Splits "a + b + c" into lines no wider than `room`, each continuation
--- starting with "+ ", so a long recipe stays readable.
local function wrapPlus(text, room)
    local lines, line = {}, nil
    for part in (text .. " + "):gmatch("(.-) %+ ") do
        local add = line and (line .. " + " .. part) or part
        if line and width(add) > room then
            lines[#lines + 1] = line .. " +"
            line = part
        else
            line = add
        end
    end
    lines[#lines + 1] = line or text
    return lines
end

--- One recipe in two lines: number, name and time, then what it takes and
--- makes, indented. When that is too wide for the screen, what it makes
--- goes on a line of its own, and a long list wraps at its "+".
local function printRecipe(shell, n, r)
    shell.print(("%3d  %s, %g s"):format(n, r.name, r.duration or 0))
    local indent = "       "
    local room = math.max(20, (tonumber(shell.width) or 80) - #indent)
    local text = machines.recipeText(r)
    if width(text) <= room then
        shell.print(indent .. text)
        return
    end
    local takes, makes = text:match("^(.-) %-> (.*)$")
    for _, line in ipairs(wrapPlus(takes or text, room)) do
        shell.print(indent .. line)
    end
    if makes then
        for i, line in ipairs(wrapPlus(makes, room - 3)) do
            shell.print(indent .. (i == 1 and "-> " or "   ") .. line)
        end
    end
end

--- The recipes a machine can make, numbered as listed: {info...}.
local function recipesOf(m)
    local found = {}
    if m.extractor then
        return found
    end
    for _, r in ipairs(call(m.object, "getRecipes") or {}) do
        insert(found, machines.recipe(r))
    end
    return found
end

--- Reads the words and flags: {which, action, rest, quiet, force, timeout,
--- help}, or nil and what is wrong.
local function parseArgs(args, all)
    local o, words = {}, {}
    local i = 1
    while i <= #args do
        local a = args[i]
        if a == "-h" or a == "--help" then
            o.help = true
        elseif a == "-q" or a == "--quiet" then
            o.quiet = true
        elseif a == "-f" or a == "--force" then
            o.force = true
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
    if words[1] and not ACTIONS[words[1]:lower()] then
        o.which = pick(all, words[1])
        if not o.which then
            return nil, tonumber(words[1]) and ("there is no machine " .. words[1] .. " (" .. #all .. " found)") or
                       ("'" .. words[1] .. "' isn't a machine or a word I know (try machine --help)")
        end
        table.remove(words, 1)
    end
    if words[1] then
        o.action = ACTIONS[words[1]:lower()]
        if not o.action then
            return nil, "'" .. words[1] .. "' isn't something a machine can do (try machine --help)"
        end
        table.remove(words, 1)
    end
    o.rest = words
    return o
end

--- Finds a recipe by a name, part of one, or a number: info, or nil and why.
local function findRecipe(m, words)
    local text = concat(words, " ")
    if text == "" then
        return nil, "recipe needs a name (machine " .. "N recipes lists them)"
    end
    local all = recipesOf(m)
    local n = tonumber(text)
    if n then
        return all[n] or nil, not all[n] and ("there is no recipe " .. text .. " (" .. #all .. " in all)") or nil
    end
    local lower = text:lower()
    local partial = {}
    for _, r in ipairs(all) do
        if r.name:lower() == lower then
            return r
        end
        if r.name:lower():find(lower, 1, true) then
            insert(partial, r)
        end
    end
    if #partial == 1 then
        return partial[1]
    elseif #partial > 1 then
        local names = {}
        for i, r in ipairs(partial) do
            if i > 6 then
                insert(names, "...")
                break
            end
            insert(names, r.name)
        end
        return nil, "'" .. text .. "' could be " .. concat(names, ", ") .. ": say which"
    end
    return nil, "a " .. m.name:lower() .. " has no recipe like '" .. text .. "' (machine N recipes lists them)"
end

--- Changes one machine; true and what it is now, or false and why.
local function change(e, o)
    local m = e.m
    -- Its next look is a full one: clock, boost, recipe and state again.
    m.checkNow = true
    if m.extractor and (o.action == "recipe") then
        return false, "a " .. (m.extractor.kind or "miner") .. " has no recipe" ..
                   (m.extractor.activator and "" or ": it takes what is under it")
    end
    if o.action == "count" then
        local word = (o.rest[1] or "on"):lower()
        if word ~= "on" and word ~= "off" then
            return false, "count on or count off"
        end
        local ok, why = machines:countItems(m, word == "on")
        if not ok then
            return false, why
        end
        return true, word == "on" and "counting each item its belt takes, from now" or
                         "working out what it makes from its speed again"
    end
    if o.action == "pause" or o.action == "start" then
        local ok, why = pcall(function()
            m.object.standby = o.action == "pause"
        end)
        if not ok then
            return false, tostring(why)
        end
        m.standbyStale = true
        if machines.watched(m) then
            machines:update(m)
        end
        return true, o.action == "pause" and "paused (standby)" or "running again"
    elseif o.action == "clock" then
        local n = tonumber(((o.rest[1] or ""):gsub("%%$", "")))
        if not n then
            return false, "clock needs a percent, like clock 50"
        end
        local lo, hi = read(m.object, "minPotential"), read(m.object, "maxPotential")
        local p = n / 100
        if type(lo) == "number" and type(hi) == "number" and (p < lo - 1e-6 or p > hi + 1e-6) then
            return false, ("its clock speed goes from %s to %s%s"):format(percent(lo), percent(hi),
                hi <= 1 and " (power shards raise it)" or "")
        end
        -- One number, always (a call with too few crashes the game).
        local ok, why = pcall(function()
            m.object:setPotential(p)
        end)
        if not ok then
            return false, tostring(why)
        end
        return true, "clock speed " .. percent(read(m.object, "potential") or p)
    elseif o.action == "boost" then
        local text = (o.rest[1] or ""):lower()
        local n = tonumber((text:gsub("%%$", "")))
        if not n and text:find("x$") then
            n = tonumber(text:sub(1, -2))
            n = n and n * 100
        end
        if not n then
            return false, "boost needs a percent, like boost 200 (or 2x)"
        end
        local b = n / 100
        local lo, hi = read(m.object, "minDefaultProductionBoost"), read(m.object, "maxProductionBoost")
        lo = type(lo) == "number" and lo or 1
        if type(hi) == "number" and hi <= lo + 1e-6 and math.abs(b - hi) > 1e-6 then
            return false, ("its production boost stays at %s without Somersloops in it"):format(percent(hi))
        elseif type(hi) == "number" and (b < lo - 1e-6 or b > hi + 1e-6) then
            return false, ("its production boost goes from %s to %s with its Somersloops"):format(percent(lo),
                percent(hi))
        end
        -- One number, always (a call with too few crashes the game).
        local ok, why = pcall(function()
            m.object:setProductionBoost(b)
        end)
        if not ok then
            return false, tostring(why)
        end
        local now = read(m.object, "productionBoost")
        if type(now) == "number" and math.abs(now - b) > 1e-3 then
            return false, "the game kept a production boost of " .. percent(now)
        end
        return true, "production boost " .. percent(now or b)
    elseif o.action == "recipe" then
        local r, why = findRecipe(m, o.rest)
        if not r then
            return false, why
        end
        if r.name == m.recipeName then
            return true, "already making " .. r.name
        end
        if not o.force then
            local held = {}
            for _, it in ipairs((machines.slots(machines.input(m)))) do
                insert(held, it)
            end
            for _, it in ipairs((machines.slots(machines.output(m)))) do
                insert(held, it)
            end
            if #held > 0 then
                return false, "it holds " .. itemsText(held) .. ", which a new recipe may lose (empty it, or add " ..
                           "--force)"
            end
        end
        local ok, err = machines:setRecipe(m, r.class)
        if not ok then
            return false, err
        end
        return true, "making " .. r.name .. " (" .. machines.recipeText(r) .. ")"
    end
    return false, "nothing to do"
end

local function main(args, shell, held)
    local all = list()
    local o, err = parseArgs(args, all)
    if not o then
        shell.eprint("machine: " .. err)
        return USAGE
    end
    if o.help then
        shell.print(HELP)
        return OK
    end
    if #all == 0 then
        shell.eprint("machine: no machines found (run a network cable from this computer's network to a " ..
                         "Constructor, a miner or another machine)")
        return FAIL
    end
    local entries = o.which or all

    -- What is shown, watched for and waited for is looked at now.
    if not o.action or o.action == "watch" or o.action == "wait" then
        if not watchAll(entries, shell, held) then
            return INTERRUPTED
        end
    end

    if not o.action then
        if o.which and #entries == 1 then
            details(entries[1], shell)
        else
            show(entries, shell)
        end
        return OK
    end

    if o.action == "recipes" then
        local filter = concat(o.rest, " "):lower()
        if o.which and #entries == 1 and entries[1].m.extractor then
            shell.eprint("machine: a " .. (entries[1].m.extractor.kind or "miner") .. " has no recipes" ..
                             (entries[1].m.extractor.activator and "" or ": it takes what is under it"))
            return FAIL
        end
        local shown = {}
        for _, e in ipairs(entries) do
            local name = e.m.name
            if not shown[name] and not e.m.extractor then
                shown[name] = true
                if #entries > 1 then
                    shell.print(name .. ":")
                end
                for i, r in ipairs(recipesOf(e.m)) do
                    if filter == "" or r.name:lower():find(filter, 1, true) then
                        printRecipe(shell, i, r)
                    end
                end
            end
        end
        return OK
    end

    if o.action == "recipe" or o.action == "clock" or o.action == "boost" or o.action == "pause" or
        o.action == "start" or o.action == "count" then
        if not o.which and #all > 1 then
            shell.eprint(("machine: which machine? There are %d: give a number, a nickname, a kind or all " ..
                             "(see machine)"):format(#all))
            return USAGE
        end
        local status = OK
        for _, e in ipairs(entries) do
            local ok, what = change(e, o)
            if ok then
                if not o.quiet then
                    shell.print(e.name .. (#entries > 1 and (" (" .. e.device .. ")") or "") .. ": " .. what .. ".")
                end
            else
                shell.eprint("machine: " .. e.name .. ": " .. tostring(what))
                status = FAIL
            end
        end
        return status
    end

    local deadline = o.timeout and computer.millis() + o.timeout * 1000
    local function newEvents(after)
        local found = {}
        for _, e in ipairs(entries) do
            for _, ev in ipairs(machines.eventsAfter(e.m, after)) do
                insert(found, {ev = ev, entry = e})
            end
        end
        table.sort(found, function(a, b)
            return a.ev.seq < b.ev.seq
        end)
        return found
    end
    local function describe(n)
        local ev, e = n.ev, n.entry
        local who = e.name .. (#all > 1 and (" " .. e.number) or "")
        if ev.what == "made" then
            local parts = {}
            for _, p in ipairs(ev.products or {}) do
                insert(parts, machines.amountText(p, ev.times))
            end
            return who .. ": made " .. (#parts > 0 and concat(parts, ", ") or "something")
        elseif ev.what == "recipe" then
            return who .. ": recipe " .. tostring(ev.value)
        end
        return who .. ": " .. tostring(ev.value) .. (ev.detail and (" (" .. ev.detail .. ")") or "")
    end

    if o.action == "watch" then
        if o.rest[1] then
            shell.eprint("machine: watch takes no more words")
            return USAGE
        end
        if not o.quiet then
            shell.print("Watching " .. (#entries == 1 and entries[1].name or (#entries .. " machines")) ..
                            ". Ctrl+C stops.")
        end
        local seen = machines.seq()
        while true do
            if not shell.tick() then
                return INTERRUPTED
            end
            if deadline and computer.millis() >= deadline then
                return OK
            end
            if machines.seq() > seen then
                for _, n in ipairs(newEvents(seen)) do
                    if not n.ev.quiet then
                        shell.print(("[%8.1f] %s"):format(n.ev.at / 1000, describe(n)))
                    end
                end
                seen = machines.seq()
            end
        end
    end

    -- wait: made [N], working, stopped, paused, output N.
    local want = (o.rest[1] or "made"):lower()
    local WANTS = {made = "made", make = "made", cycle = "made", cycles = "made", working = "working",
                   work = "working", running = "working", started = "working", stopped = "stopped",
                   stop = "stopped", idle = "stopped", paused = "paused", output = "output"}
    want = WANTS[want]
    local count = tonumber(o.rest[2])
    if not want or (want == "output" and not count) or (o.rest[2] and not count) then
        shell.eprint("machine: wait for what? (wait made [N], wait working, wait stopped, wait paused, wait output N)")
        return USAGE
    end
    count = count or 1
    local seen = machines.seq()
    local made = 0
    local lastLook = 0
    while true do
        if want == "made" then
            for _, n in ipairs(newEvents(seen)) do
                if n.ev.what == "made" then
                    -- An extractor's event says how many items.
                    made = made + (n.ev.count or 1)
                    if made >= count then
                        if not o.quiet then
                            shell.print(describe(n))
                        end
                        return OK
                    end
                end
            end
            seen = machines.seq()
        elseif computer.millis() - lastLook >= 500 then
            lastLook = computer.millis()
            for _, e in ipairs(entries) do
                local m = e.m
                local done
                if want == "working" then
                    done = m.state == "working"
                elseif want == "stopped" then
                    done = m.state ~= "working" and m.state ~= "starting"
                elseif want == "paused" then
                    done = m.state == "paused"
                else
                    local total = 0
                    -- Items, or m³ of a fluid.
                    for _, it in ipairs((machines.slots(machines.output(m)))) do
                        total = total + machines.amount(it)
                    end
                    done = total >= count
                end
                if done then
                    if not o.quiet then
                        if want == "output" then
                            shell.print(e.name .. ": " .. itemsText((machines.slots(machines.output(m)))) ..
                                            " in its output")
                        else
                            shell.print(e.name .. ": " .. stateText(m))
                        end
                    end
                    return OK
                end
            end
        end
        if not shell.tick() then
            return INTERRUPTED
        end
        if deadline and computer.millis() >= deadline then
            return FAIL
        end
    end
end

return function(args, shell)
    -- Subscriptions end with the process anyway; given back at once here.
    local held = {}
    local status = main(args, shell, held)
    for _, sub in ipairs(held) do
        devices:unsubscribe(sub)
    end
    return status
end
