-- lib/conveyor.lua
-- Codeable Splitters and Mergers: their rules, and the routing that runs
-- them. The codeable_splitter and codeable_merger drivers hand their
-- devices here; the splitter and merger commands change the rules.
--
-- A Codeable Splitter or Merger moves nothing by itself: each item waits
-- in it until a computer says where it goes. So the routing runs in the
-- drivers, all the time: when an item comes in (ItemRequest), when a belt
-- takes one out (ItemOutputted), once a second in case something was
-- missed, and whenever a rule changes. Each holds at most 2 items per
-- input or output.
--
-- With no rules, they act like the game's own: a splitter sends items to
-- its connected outputs in turn, a merger takes from its inputs in turn.
-- An item no rule names goes to any side but an overflow side.
--
-- Splitter rules, in the order given:
--   send ITEMS to SIDES      these items go out of these sides
--   else to SIDES            everything no send rule names
--   overflow to SIDES        used only when an item's own sides are full
-- Merger rules:
--   prefer SIDES             take from these first, in this order
--   only SIDES               take from these, never the others
--
-- Sides are left, middle and right. Which index is which side comes from
-- FicsIt-Networks' docs: a splitter's outputs are 0 left, 1 middle,
-- 2 right; a merger's inputs are 0 right, 1 middle, 2 left.
--
-- Rules are kept in /etc/conveyor.conf by each building's id, so they
-- come back after a reboot and stay with the building, not its device
-- name. It is this computer's own settings file (luaos-update leaves it).
local objects = require("objects")
local log = require("log")

local insert, remove, concat = table.insert, table.remove, table.concat

local conveyor = {
    CONF = "/etc/conveyor.conf",
    SIDES = {"left", "middle", "right"},
    INDEX = {
        splitter = {left = 0, middle = 1, right = 2},
        merger = {right = 0, middle = 1, left = 2}
    },
    MOVES = 4, -- items moved at most per look (each side holds 2)
    list = {} -- {dev, kind, key, sent = {side = n}, waiting, turn}
}

-- Every rule read from the file, by building id, kept for buildings that
-- aren't connected now too, so saving doesn't lose theirs.
local stored -- {key = {kind, rules}}

--- An item name for matching: "Iron Plate", "iron-plate" and "iron
--- plates" are the same.
function conveyor.itemKey(name)
    local key = tostring(name):lower():gsub("[^%w]", "")
    return key
end

local function sameItem(a, b)
    return a == b or a .. "s" == b or a == b .. "s"
end

--- A building's key in the rules file: its network id, else its name.
local function keyOf(dev)
    local ok, id = pcall(function()
        return dev.object.id
    end)
    if ok and type(id) == "string" and id ~= "" then
        return id
    end
    return dev.name
end

--- A rule as words: "send Iron Plate, Screw to left and right".
function conveyor.describe(rule)
    local sides = #rule.sides == 3 and "any side" or concat(rule.sides, " and ")
    if rule.kind == "send" then
        return "send " .. concat(rule.items, ", ") .. " to " .. sides
    elseif rule.kind == "else" then
        return "send everything else to " .. sides
    elseif rule.kind == "overflow" then
        return "overflow to " .. sides
    elseif rule.kind == "prefer" then
        return "prefer " .. concat(rule.sides, ", then ")
    elseif rule.kind == "only" then
        return "only take from " .. concat(rule.sides, " and ")
    end
    return rule.kind
end

-- The file: one rule a line, "ID KIND RULE", where RULE is
--   send ITEM, ITEM to SIDE SIDE | else to SIDES | overflow to SIDES |
--   prefer SIDES | only SIDES
local function parseLine(line)
    local key, kind, word, rest = line:match("^(%S+)%s+(%S+)%s+(%S+)%s*(.-)%s*$")
    if not key or line:match("^%s*#") then
        return nil
    end
    local rule = {kind = word, sides = {}}
    local items, sides = rest:match("^(.-)%s*%f[%w]to%s+(.*)$")
    if word == "send" then
        rule.items = {}
        for item in (items or ""):gmatch("[^,]+") do
            insert(rule.items, (item:gsub("^%s+", ""):gsub("%s+$", "")))
        end
    else
        sides = sides or rest
    end
    for side in (sides or ""):gmatch("%a+") do
        if conveyor.INDEX.splitter[side] then
            insert(rule.sides, side)
        end
    end
    if #rule.sides == 0 or (rule.items and #rule.items == 0) then
        return nil
    end
    return key, kind, rule
end

local function load()
    stored = {}
    local text
    local ok = pcall(function()
        if filesystem.isFile(conveyor.CONF) then
            local f = filesystem.open(conveyor.CONF, "rb")
            text = f:read(65536)
            f:close()
        end
    end)
    if not ok or not text then
        return
    end
    for line in text:gmatch("[^\n]+") do
        local key, kind, rule = parseLine(line:gsub("\r", ""))
        if key then
            stored[key] = stored[key] or {kind = kind, rules = {}}
            insert(stored[key].rules, rule)
        end
    end
end

--- Writes every building's rules to the file. True, or false and why.
function conveyor.save()
    local lines = {"# Rules for Codeable Splitters and Mergers, kept by the splitter and merger",
                   "# commands. One rule a line: the building's id, splitter or merger, the rule."}
    local keys = {}
    for key in pairs(stored or {}) do
        insert(keys, key)
    end
    table.sort(keys)
    for _, key in ipairs(keys) do
        local entry = stored[key]
        for _, rule in ipairs(entry.rules) do
            local text
            if rule.kind == "send" then
                text = "send " .. concat(rule.items, ", ") .. " to " .. concat(rule.sides, " ")
            elseif rule.kind == "else" or rule.kind == "overflow" then
                text = rule.kind .. " to " .. concat(rule.sides, " ")
            else
                text = rule.kind .. " " .. concat(rule.sides, " ")
            end
            insert(lines, key .. " " .. entry.kind .. " " .. text)
        end
    end
    local ok, err = pcall(function()
        local f = filesystem.open(conveyor.CONF, "wb")
        f:write(concat(lines, "\n") .. "\n")
        f:close()
    end)
    return ok, not ok and tostring(err) or nil
end

--- The rules of a device (a list it may change; save() keeps them).
function conveyor.rules(d)
    if not stored then
        load()
    end
    stored[d.key] = stored[d.key] or {kind = d.kind, rules = {}}
    return stored[d.key].rules
end

-- Calls into the building, always with every argument (a missing one
-- crashes the game). nil if the call failed.
local function call(object, method, ...)
    local args = table.pack(...)
    local ok, a = pcall(function()
        return object[method](object, table.unpack(args, 1, args.n))
    end)
    if ok then
        return a
    end
    return nil
end

--- An item's name (from an Item struct), or nil for no item.
function conveyor.itemName(item)
    if item == nil then
        return nil
    end
    local ok, name = pcall(function()
        local t = item.type
        return t and t.name or nil
    end)
    if ok and type(name) == "string" and name ~= "" then
        return name
    end
    return nil
end

--- True if a splitter output has a belt on it (true if it can't tell).
local function connected(object, index)
    local connector = call(object, "getConnectorByIndex", index)
    if connector == nil then
        return true
    end
    local ok, is = pcall(function()
        return connector.isConnected
    end)
    return not ok or is ~= false
end

--- Picks the next side from `sides` that `can(side)` allows, taking turns.
local function inTurn(d, sides, can)
    local n = #sides
    for step = 1, n do
        local side = sides[(d.turn + step - 1) % n + 1]
        if can(side) then
            d.turn = (d.turn + step) % n
            return side
        end
    end
    return nil
end

local function splitterSides(d, name)
    local rules = conveyor.rules(d)
    local key = conveyor.itemKey(name)
    local own, rest, overflow
    for _, rule in ipairs(rules) do
        if rule.kind == "send" and not own then
            for _, item in ipairs(rule.items) do
                if sameItem(conveyor.itemKey(item), key) then
                    own = rule.sides
                end
            end
        elseif rule.kind == "else" then
            rest = rule.sides
        elseif rule.kind == "overflow" then
            overflow = rule.sides
        end
    end
    if own or rest then
        return own or rest, overflow
    end
    -- No rule for it: any side, but an overflow side is kept for overflow.
    local sides = {}
    for _, side in ipairs(conveyor.SIDES) do
        local spare = false
        for _, o in ipairs(overflow or {}) do
            spare = spare or o == side
        end
        if not spare then
            insert(sides, side)
        end
    end
    return #sides > 0 and sides or conveyor.SIDES, overflow
end

--- Moves what it can out of a splitter.
local function pumpSplitter(d)
    local index = conveyor.INDEX.splitter
    for _ = 1, conveyor.MOVES do
        local name = conveyor.itemName(call(d.object, "getInput"))
        d.waiting = name
        if not name then
            return
        end
        local sides, overflow = splitterSides(d, name)
        local function can(side)
            return connected(d.object, index[side]) and call(d.object, "canOutput", index[side]) == true
        end
        local side = inTurn(d, sides, can) or (overflow and inTurn(d, overflow, can))
        if not side or call(d.object, "transferItem", index[side]) ~= true then
            return
        end
        d.sent[side] = d.sent[side] + 1
        d.waiting = nil
    end
end

--- Moves what it can into a merger's output.
local function pumpMerger(d)
    local index = conveyor.INDEX.merger
    local prefer, only = {}, conveyor.SIDES
    for _, rule in ipairs(conveyor.rules(d)) do
        if rule.kind == "prefer" then
            prefer = rule.sides
        elseif rule.kind == "only" then
            only = rule.sides
        end
    end
    local allowed = {}
    for _, side in ipairs(only) do
        allowed[side] = true
    end
    for _ = 1, conveyor.MOVES do
        local ok, free = pcall(function()
            return d.object.canOutput
        end)
        if ok and free == false then
            return
        end
        local function can(side)
            return allowed[side] and conveyor.itemName(call(d.object, "getInput", index[side])) ~= nil
        end
        local side
        for _, s in ipairs(prefer) do
            if not side and can(s) then
                side = s
            end
        end
        side = side or inTurn(d, conveyor.SIDES, can)
        if not side or call(d.object, "transferItem", index[side]) ~= true then
            return
        end
        d.sent[side] = d.sent[side] + 1
    end
end

--- Moves whatever a device can move now.
function conveyor.pump(d)
    if d.kind == "splitter" then
        pumpSplitter(d)
    else
        pumpMerger(d)
    end
end

--- Driver API: a splitter or merger was found.
function conveyor.add(self, dev, kind)
    local d = {dev = dev, object = dev.object, kind = kind, key = keyOf(dev), sent = {left = 0, middle = 0, right = 0},
               turn = 0}
    insert(self.list, d)
    pcall(event.listen, dev.object)
    local rules = conveyor.rules(d)
    log.status("OK", "conveyor", "Found ", dev.label, " ", dev.name, #rules > 0 and (" (" .. #rules .. " rules)") or "")
    -- Items may already be waiting (no signal comes for those).
    local ok, err = pcall(conveyor.pump, d)
    if not ok then
        log.warn("conveyor", "Could not move items for ", dev.name, ": ", tostring(err))
    end
end

--- Driver API: it is gone.
function conveyor.remove(self, dev)
    for i, d in ipairs(self.list) do
        if objects.same(d.object, dev.object) then
            pcall(event.ignore, dev.object)
            remove(self.list, i)
            log.status("WARN", "conveyor", dev.label, " ", dev.name, " was removed")
            return
        end
    end
end

--- The device entry for a driver's dev.
function conveyor.find(self, dev)
    for _, d in ipairs(self.list) do
        if objects.same(d.object, dev.object) then
            return d
        end
    end
    return nil
end

--- The splitters or the mergers, in the order they were found.
function conveyor.ofKind(self, kind)
    local found = {}
    for _, d in ipairs(self.list) do
        if d.kind == kind then
            insert(found, d)
        end
    end
    return found
end

--- Driver API: the building sent a signal (an item came in or went out).
function conveyor.event(self, dev, name)
    if name == "ItemRequest" or name == "ItemOutputted" then
        local d = self:find(dev)
        if d then
            conveyor.pump(d)
        end
    end
end

--- Driver API: once a second, in case a signal was missed.
function conveyor.tick(self, dev)
    local d = self:find(dev)
    if d then
        conveyor.pump(d)
    end
end

return conveyor
