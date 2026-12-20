-- lib/objects.lua
-- Comparing FicsIt-Networks objects safely. When a building is taken down
-- (a module off a control panel, a dismantled vehicle), the handles Lua-OS
-- kept for it turn invalid, and comparing an invalid handle with == raises
-- an error ("Object<Object> expected, got ... (invalid)"). Seen in-game:
-- one removed screen module made the panel driver fail every second.
-- Even tostring raises that error on an invalid handle (seen in a
-- traceback in-game), so code that names an object uses objects.typeName,
-- and Lua-OS checks objects.valid before handing a handle to the game.
local objects = {}

--- True if the object still exists in the game.
function objects.valid(object)
    if object == nil then
        return false
    end
    -- tostring of an invalid handle raises "... (invalid)"; a live one
    -- gives "Object<Build_ModuleScreen_C>...".
    local ok, text = pcall(tostring, object)
    return ok and type(text) == "string" and not text:find("(invalid)", 1, true)
end

--- A text that names one object, for tables keyed by object: tostring
--- gives "Object<Build_Miner_C>: 5963C37 [AEF0...]", the same for every
--- handle to one object and different for different objects (checked
--- in-game with 22 network components and a belt connector, 2026-12-19).
--- A string (a drive's name) is its own key; an invalid handle has none.
function objects.key(object)
    local t = type(object)
    if t == "string" then
        return object
    elseif t ~= "userdata" and t ~= "table" then
        return nil
    end
    local ok, text = pcall(tostring, object)
    if ok and type(text) == "string" and not text:find("(invalid)", 1, true) then
        return text
    end
    return nil
end
local key = objects.key

--- True if a and b are the same object. An invalid handle is the same only
--- as itself (the very same handle), so a list can still find and drop it.
function objects.same(a, b)
    if rawequal(a, b) then
        return true
    end
    if type(a) ~= type(b) or (type(a) ~= "userdata" and type(a) ~= "table") then
        return false
    end
    local ka = key(a)
    return ka ~= nil and ka == key(b)
end

--- The short name of an object's type, from tostring ("Object<ModuleSwitch>"
--- gives "ModuleSwitch"), or "invalid" for one that no longer exists.
function objects.typeName(object)
    local ok, text = pcall(tostring, object)
    if not ok or type(text) ~= "string" or text:find("(invalid)", 1, true) then
        return "invalid"
    end
    return text:match("<(.-)>") or text
end

--- The game's own type of an object, from its internal name
--- ("BP_Truck_C_2147425886" gives "BP_Truck_C"), or nil. For objects
--- FicsIt-Networks hands out as their class (train cars come back as
--- Object<RailroadVehicle>, trucks as Object<WheeledVehicle>), where
--- typeName only gives the class.
function objects.internalType(object)
    local ok, name = pcall(function()
        return object.internalName
    end)
    if not ok or type(name) ~= "string" then
        return nil
    end
    return (name:gsub("_%d+$", ""))
end

-- Reading and calling into the game without a closure each time (a
-- pcall(function() ... end) builds one, and table.pack/unpack two tables:
-- several times the cost of the read itself on a FicsIt-Networks computer).
local function index(object, name)
    return object[name]
end
local function invoke(object, method, ...)
    return object[method](object, ...)
end
local function results(ok, ...)
    if ok then
        return ...
    end
    return nil
end

--- object[name], or nil when it can't be read (false stays false).
function objects.read(object, name)
    local ok, value = pcall(index, object, name)
    if ok then
        return value
    end
    return nil
end

--- object:method(...) with every argument given (a call missing one can
--- crash the game), and all its results; nil when the call failed.
function objects.call(object, method, ...)
    return results(pcall(invoke, object, method, ...))
end

--- The index of the entry in `list` whose `field` (default "object") is
--- `object`, or nil.
function objects.indexOf(list, object, field)
    field = field or "object"
    for i, entry in ipairs(list) do
        if objects.same(entry[field], object) then
            return i
        end
    end
    return nil
end

return objects
