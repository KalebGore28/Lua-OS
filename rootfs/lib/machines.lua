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
--
-- self.list: {dev, object, name (Constructor, ...), state (see STATES),
--   made (cycles since boot), progress, events = {{seq, at, what, ...}}}.
local objects = require("objects")
local log = require("log")

local insert, remove = table.insert, table.remove

local machines = {
    EVENTS = 100,
    -- How long after standby goes off a still machine counts as starting,
    -- not idle or without power (ms).
    RESUME_GRACE = 5000,
    list = {}
}

-- What the game's own states mean (ProductionChanged), and Lua-OS's.
machines.SIGNAL_STATES = {[0] = "idle", [1] = "working", [2] = "working (boosted)", [3] = "paused", [4] = "error"}

-- Machine names, from the object's type.
local NAMES = {
    Build_ConstructorMk1_C = "Constructor", Build_AssemblerMk1_C = "Assembler",
    Build_ManufacturerMk1_C = "Manufacturer", Build_SmelterMk1_C = "Smelter", Build_FoundryMk1_C = "Foundry",
    Build_OilRefinery_C = "Refinery", Build_Packager_C = "Packager", Build_Blender_C = "Blender",
    Build_HadronCollider_C = "Particle Accelerator", Build_QuantumEncoder_C = "Quantum Encoder",
    Build_Converter_C = "Converter"
}

--- A machine's name for people: "Constructor", or its type tidied up.
function machines.typeLabel(object)
    local t = objects.typeName(object)
    return NAMES[t] or (t:gsub("^Build_", ""):gsub("_C$", ""):gsub("Mk1$", ""):gsub("_", " "))
end

local function read(object, name)
    local ok, value = pcall(function()
        return object[name]
    end)
    if ok then
        return value
    end
    return nil
end
machines.read = read

-- Calls object:name(...) with every argument given; the first result, or nil.
local function call(object, name, ...)
    local args = table.pack(...)
    local ok, value = pcall(function()
        return object[name](object, table.unpack(args, 1, args.n))
    end)
    if ok then
        return value
    end
    return nil
end
machines.call = call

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
    return {name = tostring(read(itype, "name") or "?"), count = count, max = read(itype, "max")}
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
            insert(parts, it.count .. " " .. it.name)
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
    insert(m.events, ev)
    while #m.events > machines.EVENTS do
        remove(m.events, 1)
    end
    return ev
end

--- The latest event number, so a command can wait for newer ones.
function machines.seq()
    return seq
end

--- Why a stopped machine isn't working: "waiting for input" (with what
--- it lacks), "output full", or "idle".
local function whyIdle(m, recipe)
    local input = call(m.object, "getInputInv")
    local have = {}
    for _, it in ipairs((machines.slots(input))) do
        have[it.name] = (have[it.name] or 0) + it.count
    end
    for _, need in ipairs(recipe.ingredients) do
        if (have[need.name] or 0) < need.count then
            return "waiting for input", need.name
        end
    end
    local output = call(m.object, "getOutputInv")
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
    return "idle", nil
end

--- Looks at a machine again: its state, and whether a cycle finished.
--- States: working, paused, no recipe, no power, waiting for input, output
--- full, idle.
function machines.update(self, m)
    local o = m.object
    local progress = read(o, "progress")
    local standby = read(o, "standby")
    local r = call(o, "getRecipe")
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
    -- A finished cycle: progress started again from near 0.
    if type(progress) == "number" and type(m.progress) == "number" and progress < m.progress - 0.2 then
        m.made = m.made + 1
        local products = m.recipeInfo and m.recipeInfo.products or {}
        record(m, "made", {products = products})
    end
    local moving = type(progress) == "number" and type(m.progress) == "number" and progress ~= m.progress
    m.progress = progress
    local now = computer.millis()
    if standby ~= true and m.standby == true then
        m.resumedAt = now
    end
    m.standby = standby
    local state, detail
    if standby == true then
        state = "paused"
    elseif r == nil then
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
    else
        local has = machines.power(m)
        if has == false then
            state = "no power"
        else
            state, detail = whyIdle(m, m.recipeInfo)
        end
    end
    if state ~= m.state or detail ~= m.detail then
        local first = not m.updated
        m.state, m.detail = state, detail
        if not first then
            record(m, "state", {value = state, detail = detail})
            log.info("machine", m.dev.name, ": ", state, detail and (" (" .. detail .. ")") or "")
        end
    end
    m.updated = true
end

--- Driver API: a machine was found.
function machines.add(self, dev)
    local m = {dev = dev, object = dev.object, name = machines.typeLabel(dev.object), made = 0, events = {}}
    insert(self.list, m)
    pcall(event.listen, dev.object)
    self:update(m)
    log.status("OK", "machine", "Found ", m.name, " ", dev.name, ": ",
        m.recipeName and ("making " .. m.recipeName) or m.state)
end

--- Driver API: it is gone.
function machines.remove(self, dev)
    for i, m in ipairs(self.list) do
        if objects.same(m.object, dev.object) then
            if objects.valid(dev.object) then
                pcall(event.ignore, dev.object)
            end
            remove(self.list, i)
            log.status("WARN", "machine", m.name, " ", dev.name, " was removed")
            return
        end
    end
end

function machines.find(self, dev)
    for _, m in ipairs(self.list) do
        if objects.same(m.object, dev.object) then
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
        record(m, "signal", {value = a, quiet = true})
        self:update(m)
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
    self:update(m)
    return true
end

--- The events of a machine newer than `after`.
function machines.eventsAfter(m, after)
    local found = {}
    for _, ev in ipairs(m.events) do
        if ev.seq > after then
            insert(found, ev)
        end
    end
    return found
end

return machines
