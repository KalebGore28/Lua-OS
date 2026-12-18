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

--- True if a and b are the same object. An invalid handle is the same only
--- as itself (the very same handle), so a list can still find and drop it.
function objects.same(a, b)
    if rawequal(a, b) then
        return true
    end
    -- == only asks the game when both are objects of the same kind.
    if type(a) ~= type(b) or (type(a) ~= "userdata" and type(a) ~= "table") then
        return false
    end
    if not objects.valid(a) or not objects.valid(b) then
        return false
    end
    local ok, equal = pcall(function()
        return a == b
    end)
    return ok and equal == true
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
