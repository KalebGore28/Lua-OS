-- lib/machines.lua
-- The game's recipe machines: Constructor, Assembler, Manufacturer,
-- Smelter, Foundry, Refinery and the rest. FicsIt-Networks gives them all
-- one API (Manufacturer, from Factory), so one driver (machine) handles
-- them and the machine command reads them here.
--
-- Seen in-game with a Constructor (2026-12-17, /root/probe-machine.lua):
--   - progress goes 0 to 1 over a cycle (cycleTime seconds, the recipe's
--     duration at 100%), then starts again from 0: a drop means a cycle
--     finished. Output can't be counted, as a belt takes it away at once.
--   - productivity is the game's average (0 to 1), not the current state.
--   - powerConsumProducing is in MW (4 for a Constructor); PowerInfo's
--     consumption stays 0, so it isn't used.
--   - potential 1 = 100%, from minPotential (0.01) to maxPotential (1, more
--     with power shards); setPotential(p) takes one number.
--   - standby can be written; setRecipe(recipe class) returns true.
--   - ProductionChanged(state): 1 when a recipe was set or it started
--     again, 3 when put on standby (both seen). The game's other states:
--     0 none, 2 producing with a boost, 4 error. Each one is logged.
--   - With power shards, maxPotential rises (2.5 with three); setPotential
--     above it is capped at it without an error.
-- And with an Assembler (2026-12-18): the same API, with 2 input and 2
-- output slots, 63 recipes and 15 MW. After standby goes off it takes the
-- game about 2 seconds to run again (ProductionChanged(1) comes then), and
-- for that moment it can look idle or without power: see RESUME_GRACE.
-- And with a Smelter (2026-12-18): 1 input and 2 output slots, 6 recipes,
-- 4 MW, a 2 s cycle. ProductionChanged(3) also comes when it runs out of
-- input, so 3 means "not producing", not only standby; 2 came when the
-- clock speed was raised with power shards in. When ore trickled in, a
-- look between two ores read idle for a second: see STEADY. A machine
-- that runs short of input stops (ProductionChanged(3)) and the game looks
-- at it again only 5 seconds later (seen on a slow belt with
-- /root/probe-stall.lua: it sat with 1 or 2 Iron Ore, enough to run, until
-- then), so a stopped machine that has its input is still waiting for it.
--
-- And with a Packager (2026-12-18): fluids sit in the inventories like
-- items, in litres (1000 = 1 m³; a slot holds 50000), with form 2 (liquid)
-- or 3 (gas) on the item type; recipes count them the same way ("Water x
-- 2000" is 2 m³). 24 recipes, 2 input and 3 output slots, 10 MW, 2 pipe
-- connections (PipeConnection: isConnected, fluidBoxContent in m³,
-- fluidBoxFlowThrough in m³/s; there is no getFluidType()).
--
-- And with a Particle Accelerator (2026-12-18): cycleTime follows the clock
-- speed (48 s for a 120 s recipe at 250%), and powerConsumProducing is what
-- it draws right now: it swings over each cycle (500 to 1500 MW for Nuclear
-- Pasta at 100%, about 5050 MW at most at 250%). So the lowest and highest
-- draw seen while working are kept (m.drawLow, m.drawHigh), and start again
-- when the recipe or clock speed changes.
--
-- And with a Converter (2026-12-18): Build_Converter_C, 2 input and 3 output
-- slots, 25 recipes (Excited Photonic Matter has no ingredients), one pipe.
-- It had a Somersloop in: productionBoost 2.0 (currentProductionBoost,
-- maxProductionBoost 2.0, canChangeProductionBoost true; the docs add
-- setProductionBoost(boost) and minDefaultProductionBoost), drawing 1567 MW.
-- Other machines read productionBoost 1.0. The draw range starts again when
-- the boost changes too.
--
-- Miners and extractors (2026-12-19, /root/probe-miner.lua, a Miner Mk.3 on
-- limestone at 250% and a Water Extractor): FicsIt-Networks has no class of
-- their own, they are Factory (progress, cycleTime, potential, standby; no
-- recipe, no input). getInventories() gives the output slot and the power
-- shard slots (potentialInventory). Nothing says which ore or how pure the
-- node is, but:
--   - each cycle makes one item, so the rate is 60 / cycleTime a minute,
--     and cycleTime follows currentPotential: 60 / (cycleTime x
--     currentPotential) is the rate at 100%, which against the miner's rate
--     on a normal node gives the purity (that Mk.3 did 120: impure).
--   - the belt connector sends ItemTransfer(item) for each item: exactly
--     100 in 20 s at 5 a second. The first one names the ore; counting them
--     all is exact but costs a little work per item, so it is opt-in
--     (countItems). Otherwise what it made is estimated from its speed
--     while it works, and progress can't be used (at 0.2 s a cycle, five
--     cycles pass between two looks).
--   - a Water Extractor has no belt connector: it fills its output slot in
--     litres and a pipe takes it away; 2000 litres a cycle (120 m³ a minute
--     at 100%, a 1 s cycle).
--   - an Oil Extractor (2026-12-19, /root/probe-extractor.lua on lua-os-72cb)
--     is the same: one pipe, Crude Oil in its output slot, a 0.4 s cycle at
--     250% (2 s at 50%, 16 MW instead of 134). Taken as 2000 litres a cycle
--     on a normal node (120 m³ a minute at 100%), so purity works as for
--     miners. PipeConnection's getFluidDescriptor() gave an object with no
--     name, and fluidBoxFlowThrough stayed 0 at the extractor's pipe.
--     A pure node had a 0.2 s cycle at 250%: purity shortens the cycle, as
--     for miners, and the draw stays the same.
--   - a Resource Well Pressurizer (Build_FrackingSmasher_C, same day) has
--     no output, pipe or belt, only its power shard slots; progress,
--     productivity and cycleTime stay 0 while it runs. Standby and clock
--     speed work (504 MW at 250%, 60 MW at 50%). So it counts as working
--     whenever it isn't paused and has power (extractor.activator).
--
-- Watching (2026-12-19): a machine is looked at every second only while
-- a program subscribed to it (lib/devices.lua; the driver is on demand).
-- When the first subscriber comes, what was known is dropped (watchStarted)
-- and its state comes again from fresh looks; made counts from then. A
-- signal (ProductionChanged) is noted either way, but looked into only
-- while watched.
--
-- self.list: {dev, object, name (Constructor, ...), state (see STATES),
--   made (cycles since watched, or items for an extractor), progress, events =
--   {{seq, at, what, ...}}}. An extractor also has extractor (its EXTRACTORS
--   entry), ore ({name, form, max}, once known), counting (made is counted
--   from signals), madeSince (when counting was turned on or off: made
--   starts again then) and purity.
local objects = require("objects")
local log = require("log")

local insert, remove = table.insert, table.remove

local machines = {
    EVENTS = 100,
    version = 0, -- counts up each time a machine is added or removed
    -- How long after standby goes off a still machine counts as starting,
    -- not idle or without power (ms).
    RESUME_GRACE = 5000,
    -- How often a still machine's standby is read again (ms). It is the one
    -- Factory property FicsIt-Networks reads on the game's own thread, so
    -- each read waits for the next frame (~16 ms, measured in-game: most
    -- of a machine's update). A machine whose progress moves isn't paused,
    -- and a ProductionChanged signal or a pause from this computer has it
    -- read again at once; a pause from the game's menu on a still machine
    -- shows within this long.
    STANDBY_MS = 5000,
    -- How long a stall (idle, waiting for input, output full, no power)
    -- must last before it is reported, so a machine fed a little slower
    -- than it works, or a look between two items, doesn't flicker (ms).
    STEADY = 3000,
    -- A still machine that has its input again, but hasn't started yet, is
    -- still called waiting for input if it was within this long (ms).
    WAS_WAITING = 10000,
    list = {}
}

-- What the game's own states mean (ProductionChanged), and Lua-OS's.
machines.SIGNAL_STATES = {[0] = "none", [1] = "producing", [2] = "producing (power shards)", [3] = "not producing",
                          [4] = "error"}

-- Machine names, from the object's type.
local NAMES = {
    Build_ConstructorMk1_C = "Constructor", Build_AssemblerMk1_C = "Assembler",
    Build_ManufacturerMk1_C = "Manufacturer", Build_SmelterMk1_C = "Smelter", Build_FoundryMk1_C = "Foundry",
    Build_OilRefinery_C = "Refinery", Build_Packager_C = "Packager", Build_Blender_C = "Blender",
    Build_HadronCollider_C = "Particle Accelerator", Build_QuantumEncoder_C = "Quantum Encoder",
    Build_Converter_C = "Converter"
}

-- Miners and extractors, by type: normal is the items (or litres) a minute
-- it makes at 100% on a normal node; perCycle is items (one, for miners)
-- or litres a cycle. kind is the word for it in the machine command.
local EXTRACTORS = {
    Build_MinerMk1_C = {name = "Miner Mk.1", kind = "miner", normal = 60, perCycle = 1},
    Build_MinerMk2_C = {name = "Miner Mk.2", kind = "miner", normal = 120, perCycle = 1},
    Build_MinerMk3_C = {name = "Miner Mk.3", kind = "miner", normal = 240, perCycle = 1},
    Build_WaterPump_C = {name = "Water Extractor", kind = "extractor", perCycle = 2000,
                         ore = {name = "Water", form = 2, max = 50000}},
    Build_OilPump_C = {name = "Oil Extractor", kind = "extractor", perCycle = 2000, normal = 120000,
                       ore = {name = "Crude Oil", form = 2, max = 50000}},
    Build_FrackingExtractor_C = {name = "Well Extractor", kind = "extractor"},
    -- It makes nothing itself: it drives the resource well's extractors.
    Build_FrackingSmasher_C = {name = "Well Pressurizer", kind = "pressurizer", activator = true}
}
machines.EXTRACTORS = EXTRACTORS
-- How close the rate must come to impure (x0.5), normal or pure (x2).
local PURITY_SLACK = 0.15

--- A machine's name for people: "Constructor", or its type tidied up.
function machines.typeLabel(object)
    local t = objects.typeName(object)
    local x = EXTRACTORS[t]
    return NAMES[t] or (x and x.name) or (t:gsub("^Build_", ""):gsub("_C$", ""):gsub("Mk1$", ""):gsub("_", " "))
end

local read, call = objects.read, objects.call
machines.read, machines.call = read, call

--- An item amount or stack as {name, count, max}: ItemAmount has amount
--- and type, ItemStack has count and item.type. nil for an empty slot.
function machines.item(s)
    if s == nil then
        return nil
    end
    local count = read(s, "count") or read(s, "amount")
    local itype = read(s, "type")
    if itype == nil then
        local item = read(s, "item")
        itype = item ~= nil and read(item, "type") or nil
    end
    if itype == nil or not count or count <= 0 then
        return nil
    end
    return {name = tostring(read(itype, "name") or "?"), count = count, max = read(itype, "max"),
            form = read(itype, "form")}
end

--- Is it a fluid (a liquid or a gas)? Those are counted in litres.
function machines.isFluid(it)
    return it.form == 2 or it.form == 3
end

--- How much, as people count it: m³ for a fluid, a number for an item.
function machines.amount(it, times)
    local n = it.count * (times or 1)
    return machines.isFluid(it) and n / 1000 or n
end

--- "2 Iron Plate", or "2 m³ Water".
function machines.amountText(it, times)
    if machines.isFluid(it) then
        return ("%g m³ %s"):format(machines.amount(it, times), it.name)
    end
    return ("%d %s"):format(machines.amount(it, times), it.name)
end

--- A recipe as {name, duration, ingredients = {items}, products = {items}},
--- or nil for none.
function machines.recipe(r)
    if r == nil then
        return nil
    end
    local info = {name = tostring(read(r, "name") or "?"), duration = read(r, "duration"), ingredients = {},
                  products = {}, class = r}
    for _, s in ipairs(call(r, "getIngredients") or {}) do
        insert(info.ingredients, machines.item(s))
    end
    for _, s in ipairs(call(r, "getProducts") or {}) do
        insert(info.products, machines.item(s))
    end
    return info
end

--- "3 Iron Ingot -> 2 Iron Plate"
function machines.recipeText(info)
    local function list(items)
        local parts = {}
        for _, it in ipairs(items) do
            insert(parts, machines.amountText(it))
        end
        return #parts > 0 and table.concat(parts, " + ") or "nothing"
    end
    return list(info.ingredients) .. " -> " .. list(info.products)
end

--- The slots of an inventory: {items} (empty slots left out), and its size.
function machines.slots(inv)
    local found = {}
    if inv == nil then
        return found, 0
    end
    local size = tonumber(read(inv, "size")) or 0
    for i = 0, size - 1 do
        -- One index per call: getStack takes any number of them.
        local it = machines.item(call(inv, "getStack", i))
        if it then
            insert(found, it)
        end
    end
    return found, size
end

--- A machine's output inventory (an extractor's: the one of getInventories
--- that doesn't hold power shards), or nil.
function machines.output(m)
    if not m.extractor then
        return call(m.object, "getOutputInv")
    end
    local shards = read(m.object, "potentialInventory")
    for _, inv in ipairs(call(m.object, "getInventories") or {}) do
        if not (shards ~= nil and objects.same(inv, shards)) then
            return inv
        end
    end
    return nil
end

--- A machine's input inventory; nil for an extractor (it has none).
function machines.input(m)
    if m.extractor then
        return nil
    end
    return call(m.object, "getInputInv")
end

--- An extractor's rate: items (or litres) a minute now, and at 100%. Nil
--- when it can't be told (no cycle time, or a pump of unknown size).
function machines.rate(m)
    local cycle, current = read(m.object, "cycleTime"), read(m.object, "currentPotential")
    local per = m.extractor and m.extractor.perCycle
    if not per or type(cycle) ~= "number" or cycle <= 0 then
        return nil
    end
    local now = per * 60 / cycle
    local base = type(current) == "number" and current > 0 and now / current or nil
    return now, base
end

--- "impure", "normal" or "pure", from how fast a miner digs at 100%; nil
--- for a pump or a rate that matches none.
local function purityOf(m)
    local normal = m.extractor and m.extractor.normal
    local _, base = machines.rate(m)
    if not normal or not base then
        return nil
    end
    for _, p in ipairs({{"impure", 0.5}, {"normal", 1}, {"pure", 2}}) do
        if math.abs(base / (normal * p[2]) - 1) <= PURITY_SLACK then
            return p[1]
        end
    end
    return nil
end

--- The machine's power: has it any (true/false/nil), and its circuit.
function machines.power(m)
    local connectors = call(m.object, "getPowerConnectors")
    local pc = type(connectors) == "table" and connectors[1] or nil
    local info = pc ~= nil and call(pc, "getPower") or nil
    local has = nil
    if info ~= nil then
        has = read(info, "hasPower")
    end
    return has, info
end

local seq = 0

local function record(m, what, extra)
    seq = seq + 1
    local ev = {seq = seq, at = computer.millis(), what = what, machine = m}
    for k, v in pairs(extra or {}) do
        ev[k] = v
    end
    local events = m.events
    events[#events + 1] = ev
    -- Trimmed in one go once it holds twice EVENTS: removing the oldest
    -- at each event shifts the whole list, and a fast machine (a Smelter
    -- at 250%) records one at nearly every look.
    if #events > 2 * machines.EVENTS then
        local kept, from = {}, #events - machines.EVENTS
        for i = from + 1, #events do
            kept[i - from] = events[i]
        end
        m.events = kept
    end
    return ev
end

--- The latest event number, so a command can wait for newer ones.
function machines.seq()
    return seq
end

--- Why a stopped machine isn't working: "output full" (with what), "no
--- power" (fuse blown), or "idle". Shared by recipe machines and
--- extractors.
local function powerReason(m)
    if machines.power(m) == false then
        -- Say so when the fuse of its circuit is blown.
        local connectors = call(m.object, "getPowerConnectors")
        local pc = type(connectors) == "table" and connectors[1] or nil
        local circuit = pc ~= nil and call(pc, "getCircuit") or nil
        if circuit ~= nil and read(circuit, "isFuesed") == true then
            return "no power", "fuse blown"
        end
        return "no power", nil
    end
    return nil
end

--- Why a still extractor isn't working: its output slot is full (the belt
--- or pipe is backed up), no power, or idle.
local function extractorIdle(m)
    local it = machines.slots(machines.output(m))[1]
    if it and it.max and it.count + (m.extractor.perCycle or 1) > it.max then
        return "output full", it.name
    end
    local state, detail = powerReason(m)
    if state then
        return state, detail
    end
    return "idle", nil
end

--- Why a stopped machine isn't working: "waiting for input" (with what
--- it lacks), "output full", "no power", or "idle". Input and output come
--- first: with the game's no-power cheat on, a machine with no power cable
--- works anyway and hasPower stays false (seen on a Packager), so power is
--- only the reason when nothing else is.
local function whyIdle(m, recipe)
    local input = machines.input(m)
    local have = {}
    for _, it in ipairs((machines.slots(input))) do
        have[it.name] = (have[it.name] or 0) + it.count
    end
    -- The ingredient it has the fewest cycles of: the one it ran short of.
    local shortest, fewest
    for _, need in ipairs(recipe.ingredients) do
        local cycles = (have[need.name] or 0) / math.max(need.count, 1)
        if cycles < 1 then
            return "waiting for input", need.name
        end
        if not fewest or cycles < fewest then
            shortest, fewest = need.name, cycles
        end
    end
    local output = machines.output(m)
    local held = {}
    for _, it in ipairs((machines.slots(output))) do
        held[it.name] = it
    end
    for _, p in ipairs(recipe.products) do
        local h = held[p.name]
        if h and h.max and h.count + p.count > h.max then
            return "output full", p.name
        end
    end
    local pstate, pdetail = powerReason(m)
    if pstate then
        return pstate, pdetail
    end
    -- The game said it stopped (3) though it has its input now: it ran short
    -- and the game hasn't looked at it again yet (it does every 5 s).
    if m.signal == 3 and shortest then
        return "waiting for input", shortest
    end
    return "idle", nil
end

--- Looks at a machine again: its state, and whether a cycle finished.
--- States: working, paused, no recipe, no power, waiting for input, output
--- full, idle.
--- Whether a machine is paused, read from the game only when it may have
--- changed (see STANDBY_MS).
function machines.standby(m, moving, now)
    if moving then
        m.standbyAt = now
        return false
    end
    if m.standbyStale or not m.standbyAt or now - m.standbyAt >= machines.STANDBY_MS or m.standby == nil then
        m.standbyStale, m.standbyAt = nil, now
        return read(m.object, "standby")
    end
    return m.standby
end

-- How often a working machine gets a full look (see machines.update).
machines.FULL_MS = 5000
-- A working machine's draw is read at each look until this many readings
-- at its recipe and clock speed agree; one whose draw swings with the cycle
-- (a Quantum Encoder) keeps being read.
machines.DRAW_SAMPLES = 10

--- One reading of what a working machine draws, into its lowest and highest.
local function sampleDraw(m)
    local draw = read(m.object, "powerConsumProducing")
    if type(draw) == "number" and draw == draw then
        m.drawLow = math.min(m.drawLow or draw, draw)
        m.drawHigh = math.max(m.drawHigh or draw, draw)
        m.drawSamples = (m.drawSamples or 0) + 1
    end
end

--- How many cycles finished between two looks at a working machine. A
--- cycle shorter than the time between looks (a Smelter at 250%: 0.8 s,
--- looked at once a second) wraps around between them, so a drop in
--- progress alone misses most of them: the time that passed says how far
--- progress went, the start and end say where. Without a cycle time, or
--- when it wasn't working at the last look, a drop counts as one cycle.
local function cyclesDone(m, last, progress, now)
    local wrapped = progress < last - 0.2 and 1 or 0
    local cycle, at = m.cycle, m.progressAt
    -- Just watched (fresh): it isn't known to have been working since the
    -- first look, but moving now it most likely was.
    local working = m.state == "working" or (m.fresh and m.state == "starting")
    if not working or type(cycle) ~= "number" or cycle <= 0 or not at or now <= at then
        return wrapped
    end
    local n = math.floor((now - at) / 1000 / cycle + last - progress + 0.5)
    return math.max(n, wrapped)
end

--- Counts n finished cycles: made, and one "made" event for them all
--- (products are one cycle's, times says how many; nothing is copied, as
--- a fast machine counts at most looks).
local function countMade(m, n)
    if n <= 0 then
        return
    end
    m.made = m.made + n
    local ev = record(m, "made")
    ev.products, ev.count, ev.times = m.recipeInfo and m.recipeInfo.products or {}, n, n
end

--- Looks at a machine again. A machine that is working, and whose
--- progress moved since the last look, only has its progress read (a
--- finished cycle is counted): FicsIt Lua is slow (in the steel factory
--- save 100 additions took 2.8 ms) and a full look takes six trips into the
--- game and much Lua, about 4 ms. The full look comes every FULL_MS, when
--- progress stands still (stopped, or paused), and after a signal or a
--- change this computer made (m.checkNow).
function machines.update(self, m)
    local progress = read(m.object, "progress")
    local last = m.progress
    if m.state == "working" and not m.checkNow and not m.extractor and m.fullAt and type(progress) == "number" and
        type(last) == "number" and progress ~= last then
        local now = computer.millis()
        if now - m.fullAt < machines.FULL_MS then
            countMade(m, cyclesDone(m, last, progress, now))
            m.progress, m.progressAt = progress, now
            -- What a full look at a working machine would do too.
            m.stillSince, m.stillReason, m.pending, m.resumedAt, m.standbyAt = nil, nil, nil, nil, now
            -- Its draw, while it may still swing (see drawSamples).
            if (m.drawSamples or 0) < machines.DRAW_SAMPLES or m.drawLow ~= m.drawHigh then
                sampleDraw(m)
            end
            return
        end
    end
    m.checkNow = nil
    m.fullAt = computer.millis() - (m.fullAt == nil and m.phase or 0)
    self:fullUpdate(m, progress)
end

function machines.fullUpdate(self, m, progress)
    local o = m.object
    local now = computer.millis()
    local moving = type(progress) == "number" and type(m.progress) == "number" and progress ~= m.progress
    local standby = machines.standby(m, moving, now)
    -- An extractor has no recipe (and asking for one warns in the game).
    local r = not m.extractor and call(o, "getRecipe") or nil
    local recipeName = r ~= nil and tostring(read(r, "name") or "?") or nil
    if recipeName ~= m.recipeName then
        m.recipeName = recipeName
        m.recipeInfo = machines.recipe(r)
        if m.updated then
            local text = m.recipeInfo and (recipeName .. " (" .. machines.recipeText(m.recipeInfo) .. ")") or "none"
            record(m, "recipe", {value = recipeName or "none"})
            log.info("machine", m.dev.name, ": recipe ", text)
        end
    end
    if m.extractor then
        self:extractorMade(m, now, standby)
    end
    -- Finished cycles: progress started again from near 0, maybe more
    -- than once.
    if not m.extractor and type(progress) == "number" and type(m.progress) == "number" then
        countMade(m, cyclesDone(m, m.progress, progress, now))
    end
    m.progress, m.progressAt = progress, now
    -- The draw while working, lowest and highest, for this recipe and speed.
    local potential = read(o, "potential")
    local boost = read(o, "productionBoost")
    local drawKey = tostring(recipeName) .. "@" .. tostring(potential) .. "x" .. tostring(boost)
    if drawKey ~= m.drawKey then
        m.drawKey, m.drawLow, m.drawHigh, m.drawSamples = drawKey, nil, nil, 0
        -- Somersloops multiply what a cycle makes, not what it uses.
        m.boost = type(boost) == "number" and boost > 0 and boost or 1
        -- Seconds a cycle takes at this recipe and clock speed, for
        -- cyclesDone.
        m.cycle = not m.extractor and read(o, "cycleTime") or nil
    end
    if moving and standby ~= true then
        sampleDraw(m)
    end
    if standby ~= true and m.standby == true then
        m.resumedAt = now
    end
    m.standby = standby
    local state, detail
    if standby == true then
        state = "paused"
    elseif m.extractor and m.extractor.activator then
        -- Nothing moves to look at: it works if it has power.
        state, detail = powerReason(m)
        state = state or "working"
    elseif r == nil and not m.extractor then
        state = "no recipe"
    elseif moving then
        state = "working"
        m.resumedAt = nil
    elseif not m.updated or (m.resumedAt and now - m.resumedAt < machines.RESUME_GRACE) then
        -- The first look can't see progress move yet: the next look, a
        -- second later, says what it is doing (hasPower does say when a
        -- machine has no power: seen in-game). Just after standby goes off
        -- the game takes a moment to run it again.
        state = "starting"
    elseif m.extractor then
        state, detail = extractorIdle(m)
    else
        state, detail = whyIdle(m, m.recipeInfo)
    end
    -- Working, paused, no recipe and starting are reported at once, and so
    -- is whatever follows paused, no recipe or starting. Otherwise a stall
    -- is reported once the machine has been still for STEADY, and a change
    -- of reason once the new reason has held that long.
    local quick = not m.updated or state == "working" or state == "paused" or state == "no recipe" or
                      state == "starting" or m.state == "paused" or m.state == "no recipe" or m.state == "starting"
    if quick then
        m.stillSince, m.stillReason = nil, nil
    else
        m.stillSince = m.stillSince or now
        if state ~= "idle" then
            m.stillReason = {state = state, detail = detail, at = now}
        elseif m.stillReason and now - m.stillReason.at < machines.WAS_WAITING then
            state, detail = m.stillReason.state, m.stillReason.detail
        end
    end
    if state == m.state and detail == m.detail then
        m.pending = nil
    elseif not quick then
        local key = state .. "|" .. tostring(detail)
        if m.pending ~= key then
            m.pending, m.pendingAt = key, now
        end
        local since = m.state == "working" and m.stillSince or m.pendingAt
        if now - since < machines.STEADY then
            m.updated = true
            m.looks = (m.looks or 0) + 1
            return
        end
    end
    if state ~= m.state or detail ~= m.detail then
        -- The first state, and the first after a watch began (see
        -- machines.watchStarted), is no change.
        local first = not m.updated or (m.fresh and m.state == "starting")
        m.pending = nil
        m.state, m.detail = state, detail
        if not first then
            record(m, "state", {value = state, detail = detail})
            log.info("machine", m.dev.name, ": ", state, detail and (" (" .. detail .. ")") or "")
        end
    end
    if m.fresh and m.state ~= "starting" then
        m.fresh = nil
    end
    m.updated = true
    m.looks = (m.looks or 0) + 1
end

--- Driver API: someone subscribed to a machine that nobody watched (see
--- lib/devices.lua). What was known of it is old: it starts again as if
--- just found, so its state comes from fresh looks and made counts from
--- now. What it is set to (recipe, draw) is kept.
function machines.watchStarted(self, dev)
    local m = self:find(dev)
    if not m then
        return
    end
    local now = computer.millis()
    m.watchedSince, m.looks, m.fresh = now, 0, true
    m.progress, m.progressAt, m.fullAt, m.updated = nil, nil, nil, nil
    m.stillSince, m.stillReason, m.pending, m.resumedAt = nil, nil, nil, nil
    m.checkNow, m.standbyStale = true, true
    m.made = 0
    if m.extractor and not m.counting then
        m.madeAt, m.madeShown, m.madeSince = now, 0, nil
    end
end

--- Driver API: nobody watches the machine any more.
function machines.watchEnded(self, dev)
    local m = self:find(dev)
    if m then
        m.watchedSince = nil
    end
end

--- Whether a machine is being watched (someone subscribed to it).
function machines.watched(m)
    return m.dev.subscribers ~= nil
end

--- Whether a watched machine's state is known: two looks since the watch
--- began (one to see where its progress is, one to see it move).
function machines.ready(m)
    return m.dev.subscribers ~= nil and (m.looks or 0) >= 2
end

--- Driver API: a machine was found.
function machines.add(self, dev)
    local m = {dev = dev, object = dev.object, name = machines.typeLabel(dev.object), made = 0, events = {}}
    -- Machines found together (at boot) get their full looks in different
    -- seconds (see machines.update).
    m.phase = (#self.list % 5) * machines.FULL_MS / 5
    if dev.kind == "Extractor" then
        local t = objects.typeName(dev.object)
        m.extractor = EXTRACTORS[t] or {name = m.name, kind = "extractor"}
        m.ore = m.extractor.ore
        m.madeAt, m.madeShown = computer.millis(), 0
    end
    insert(self.list, m)
    self.version = self.version + 1 -- the list changed (lib/circuits.lua groups machines by it)
    pcall(event.listen, dev.object)
    -- No look yet: nobody watches it (a look's standby read waits for the
    -- game, 24 ms on steel-factory, and boot found 35 machines in 1.7 s).
    -- Watching starts with fresh looks (watchStarted). The recipe is cheap
    -- and says what it is for.
    if not m.extractor then
        local r = call(m.object, "getRecipe")
        m.recipeName = r ~= nil and tostring(read(r, "name") or "?") or nil
        m.recipeInfo = machines.recipe(r)
    end
    if m.extractor and not m.extractor.activator then
        m.purity = purityOf(m)
        self:learnOre(m)
    end
    local doing = m.recipeName and ("making " .. m.recipeName) or (not m.extractor and "no recipe") or
                      (m.ore and ("on " .. m.ore.name))
    log.status("OK", "machine", "Found ", m.name, " ", dev.name, doing and (": " .. doing) or "")
end

--- An extractor's belt connectors (outputs), or {}.
local function beltConnectors(m)
    local found = {}
    for _, c in ipairs(call(m.object, "getFactoryConnectors") or {}) do
        if read(c, "direction") == 1 then
            insert(found, c)
        end
    end
    return found
end

--- Listens to an extractor's belt connectors (their ItemTransfer signals
--- come to childEvent), or stops.
local function listenBelt(m, on)
    if on and not m.listening then
        local devices = require("devices")
        for _, c in ipairs(beltConnectors(m)) do
            devices:addChild(m.dev, c)
            m.listening = true
        end
    elseif not on and m.listening then
        require("devices"):removeChild(m.dev)
        m.listening = nil
    end
end

--- Finds out what an extractor digs: from its output slot, or else from
--- the first item that passes its belt connector (then it stops listening,
--- unless it counts them).
function machines.learnOre(self, m)
    if m.ore then
        return
    end
    local it = machines.slots(machines.output(m))[1]
    if it then
        m.ore = {name = it.name, form = it.form, max = it.max}
        return
    end
    listenBelt(m, true)
end

--- Counts every item an extractor's belt takes (on), or goes back to
--- estimating them from its speed (off). True, or false and why.
function machines.countItems(self, m, on)
    if not m.extractor then
        return false, "a recipe machine's cycles are counted already"
    end
    if m.extractor.activator then
        return false, "it makes nothing itself: the resource well's extractors do"
    end
    if on then
        if #beltConnectors(m) == 0 then
            return false, "it has no belt to count items on (what it makes is worked out from its speed)"
        end
        if not m.counting then
            -- Counted from now: the estimate so far is dropped. Counting
            -- watches it until count off (a subscription nobody owns).
            m.countSub = require("devices"):subscribe(m.dev, false)
            m.counting, m.madeSince, m.madeAt = true, computer.millis(), computer.millis()
            m.made, m.madeShown, m.counted = 0, 0, 0
        end
        listenBelt(m, true)
        log.info("machine", m.dev.name, ": counting each item")
    else
        if m.counting then
            -- Estimated from now: the exact count so far is dropped.
            m.madeSince, m.madeAt, m.made, m.madeShown = computer.millis(), computer.millis(), 0, 0
        end
        m.counting = nil
        if m.countSub then
            require("devices"):unsubscribe(m.countSub)
            m.countSub = nil
        end
        if m.ore then
            listenBelt(m, false)
        end
        log.info("machine", m.dev.name, ": estimating what it makes from its speed")
    end
    return true
end

--- An extractor's output since the last look: counted items when it
--- counts them, else its speed times the time it worked. Records a "made"
--- event for each whole item more.
function machines.extractorMade(self, m, now, standby)
    local dt = now - (m.madeAt or now)
    m.madeAt = now
    if m.extractor.activator then
        return
    end
    if m.counting then
        m.made = m.made + (m.counted or 0)
        m.counted = 0
    elseif m.state == "working" and standby ~= true then
        local cycle = read(m.object, "cycleTime")
        if type(cycle) == "number" and cycle > 0 then
            m.made = m.made + dt / 1000 / cycle * (m.extractor.perCycle or 1)
        end
    end
    local whole = math.floor(m.made + 1e-9)
    if whole > (m.madeShown or 0) then
        local n = whole - (m.madeShown or 0)
        m.madeShown = whole
        local ore = m.ore or {name = "items", form = 1}
        record(m, "made", {products = {{name = ore.name, count = n, form = ore.form, max = ore.max}}, count = n})
    end
    local purity = purityOf(m)
    if purity then
        m.purity = purity
    end
    if not m.ore and not m.listening then
        self:learnOre(m)
    end
end

--- Driver API: a signal from a part of a machine (an extractor's belt
--- connector: ItemTransfer, one per item).
function machines.childEvent(self, dev, child, name, item)
    local m = self:find(dev)
    if not m or name ~= "ItemTransfer" then
        return
    end
    if not m.ore and item ~= nil then
        local itype = read(item, "type")
        if itype ~= nil then
            m.ore = {name = tostring(read(itype, "name") or "?"), form = read(itype, "form"), max = read(itype, "max")}
            log.info("machine", dev.name, ": mines ", m.ore.name)
        end
    end
    if m.counting then
        m.counted = (m.counted or 0) + 1
    elseif m.ore then
        listenBelt(m, false)
    end
end

--- Driver API: it is gone.
function machines.remove(self, dev)
    for i, m in ipairs(self.list) do
        if objects.same(m.object, dev.object) then
            if objects.valid(dev.object) then
                pcall(event.ignore, dev.object)
            end
            if m.listening then
                require("devices"):removeChild(dev)
            end
            remove(self.list, i)
            self.version = self.version + 1
            log.status("WARN", "machine", m.name, " ", dev.name, " was removed")
            return
        end
    end
end

function machines.find(self, dev)
    if dev.machine then
        return dev.machine
    end
    for _, m in ipairs(self.list) do
        if objects.same(m.object, dev.object) then
            dev.machine = m
            return m
        end
    end
    return nil
end

--- Driver API: every second.
function machines.tick(self, dev)
    local m = self:find(dev)
    if m then
        self:update(m)
    end
end

--- Driver API: a signal from the machine.
function machines.event(self, dev, name, ...)
    local m = self:find(dev)
    if not m then
        return
    end
    local a = ...
    log.debug("machine", dev.name, ": ", name, "(", log.str(a), ")")
    if name == "ProductionChanged" then
        m.signal = a
        m.standbyStale, m.checkNow = true, true
        record(m, "signal", {value = a, quiet = true})
        -- Looked at now only if watched: the next look sees it otherwise.
        if m.dev.subscribers then
            self:update(m)
        end
    end
end

--- Sets the recipe by its class; true, or false and why.
function machines.setRecipe(self, m, class)
    local ok, result = pcall(function()
        return m.object:setRecipe(class)
    end)
    if not ok then
        return false, tostring(result)
    end
    if result == false then
        return false, "the machine refused it"
    end
    m.checkNow = true
    if m.dev.subscribers then
        self:update(m)
    end
    return true
end

--- The events of a machine newer than `after`.
function machines.eventsAfter(m, after)
    local events, first = m.events, #m.events + 1
    while first > 1 and events[first - 1].seq > after do
        first = first - 1
    end
    local found = {}
    for i = first, #events do
        found[#found + 1] = events[i]
    end
    return found
end

return machines
