-- lib/inventory.lua
-- What a game inventory holds, read with as few trips into the game as
-- will do: each property read and each slot is one (about 0.03 ms when the
-- game is quiet, several times that when it is busy), and a freight car or
-- a drone port has dozens of slots. Used by trains, trucks and drones.
local objects = require("objects")

local insert, concat = table.insert, table.concat
local read, call = objects.read, objects.call

local inventory = {}

--- What an inventory holds, summed by item: {{name, count, form}...}.
--- quick: read only the first item and count the rest with itemCount (a
--- car, truck or drone usually carries one thing).
function inventory.contents(inv, quick)
    local items, byName = {}, {}
    if inv == nil then
        return items
    end
    local count = tonumber(read(inv, "itemCount")) or 0
    if count <= 0 then
        return items
    end
    for i = 0, (tonumber(read(inv, "size")) or 0) - 1 do
        local st = call(inv, "getStack", i)
        local item = st and read(st, "item")
        local itype = item and read(item, "type")
        local n = st and read(st, "count")
        if itype ~= nil and type(n) == "number" and n > 0 then
            local name = tostring(read(itype, "name") or "?")
            if quick then
                insert(items, {name = name, count = count, form = read(itype, "form")})
                break
            end
            if byName[name] then
                byName[name].count = byName[name].count + n
            else
                byName[name] = {name = name, count = n, form = read(itype, "form")}
                insert(items, byName[name])
            end
        end
    end
    return items
end

--- "1194 Diamonds", "3200 m³ Nitrogen Gas" (fluids are counted in litres).
function inventory.amountText(it)
    if it.form == 2 or it.form == 3 then
        return ("%g m³ %s"):format(math.floor(it.count / 100 + 0.5) / 10, it.name)
    end
    return ("%d %s"):format(it.count, it.name)
end

--- "6400 Plastic, 2400 m³ Water", or "empty".
function inventory.itemsText(items)
    local parts = {}
    for _, it in ipairs(items) do
        insert(parts, inventory.amountText(it))
    end
    return #parts > 0 and concat(parts, ", ") or "empty"
end

return inventory
