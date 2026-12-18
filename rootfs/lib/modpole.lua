-- lib/modpole.lua
-- The Modular Indicator Pole: a pole you build modules onto, lights and
-- buzzers. Only the pole is connected by cable; its modules are found
-- through it, so modules added or taken off in the game show up the next
-- time anything asks (nothing is kept).
--
-- The pole's getModule(i) gives module i (0 is the one fixed to the pole),
-- or nil past the end. Each module is an object of its own: a light module
-- has setColor/getColor like an Indicator Pole, and a buzzer module has
-- beep(), stop() and properties (frequency, volume, attack and decay).
local objects = require("objects")
local log = require("log")

local insert = table.insert

local modpole = {
    MAX_MODULES = 64
}

-- What each module class is, by FicsIt-Networks class name. Buzzer first:
-- its type name may well contain "Indicator" too (from the pole's name).
local KINDS = {
    {kind = "buzzer", class = "ModularPoleModule_Buzzer", word = "buzzer"},
    {kind = "light", class = "ModularPoleModule_Indicator", word = "indicator"}
}

local seen = {} -- type names already logged

--- "light", "buzzer" or "module" (one Lua-OS doesn't know yet).
function modpole.kindOf(module)
    for _, k in ipairs(KINDS) do
        local ok, is = pcall(function()
            local class = classes[k.class]
            return class ~= nil and module:isA(class)
        end)
        if ok and is then
            return k.kind
        end
    end
    -- No isA (or no class by that name): go by the type's name, like
    -- "Object<Build_ModularPoleModule_Buzzer_C>".
    local typeName = objects.typeName(module)
    local lower = typeName:lower()
    for _, k in ipairs(KINDS) do
        if lower:find(k.word, 1, true) or lower:find(k.kind, 1, true) then
            return k.kind
        end
    end
    if not seen[typeName] then
        seen[typeName] = true
        log.debug("modpole", "Unknown module type ", typeName)
    end
    return "module"
end

--- True if `object` is a Modular Indicator Pole.
function modpole.isPole(object)
    local ok, is = pcall(function()
        return object:isA(classes.ModularIndicatorPole)
    end)
    if ok then
        return is == true
    end
    return (objects.typeName(object):lower():find("modular", 1, true)) ~= nil
end

--- The modules on a pole, in the pole's order:
--- {{object, kind, number (1 is the one fixed to the pole)}...}.
function modpole.modules(pole)
    local list = {}
    for i = 0, modpole.MAX_MODULES - 1 do
        local ok, module = pcall(function()
            return pole:getModule(i)
        end)
        if not ok or module == nil then
            break
        end
        insert(list, {object = module, kind = modpole.kindOf(module), number = i + 1})
    end
    return list
end

--- The modules of one kind on a pole, and how many modules it has in all.
function modpole.modulesOf(pole, kind)
    local all = modpole.modules(pole)
    local list = {}
    for _, m in ipairs(all) do
        if m.kind == kind then
            insert(list, m)
        end
    end
    return list, #all
end

return modpole
