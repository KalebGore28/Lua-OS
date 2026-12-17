-- /lib/modules/leds/modular_pole.lua
-- Driver for the Modular Indicator Pole, connected by network cable at its
-- base mount. Its light modules go to the lights subsystem (lib/leds.lua,
-- set with the indicator command) and its buzzer modules to the buzzer
-- subsystem (lib/buzzer.lua, the buzzer command). The modules themselves
-- are found through the pole whenever they are needed (lib/modpole.lua).
local buzzer = require("buzzer")
local leds = require("leds")
local log = require("log")
local modpole = require("modpole")

local NAMES = {light = "Light module", buzzer = "Buzzer module", module = "Module"}

return {
    name = "modular_pole",
    description = "FicsIt Modular Indicator Pole",
    match = {
        {bus = "network", class = "ModularIndicatorPole", kind = "Indicator pole",
         label = "FicsIt Modular Indicator Pole"}
    },
    prefix = "pole",
    probe = function(dev)
        leds:add(dev)
        buzzer:add(dev)
        local counts = {light = 0, buzzer = 0, module = 0}
        for _, m in ipairs(modpole.modules(dev.object)) do
            counts[m.kind] = counts[m.kind] + 1
        end
        log.info("modpole", dev.name, " has ", counts.light, " light and ", counts.buzzer, " buzzer modules",
            counts.module > 0 and (" (and " .. counts.module .. " others)") or "")
    end,
    remove = function(dev)
        leds:remove(dev)
        buzzer:remove(dev)
    end,
    -- For lshw: the modules on the pole, as parts of it.
    parts = function(dev)
        local parts = {}
        for _, m in ipairs(modpole.modules(dev.object)) do
            table.insert(parts, {
                class = m.kind == "buzzer" and "multimedia" or (m.kind == "light" and "led" or "generic"),
                description = NAMES[m.kind],
                position = "module " .. m.number,
                type = tostring(m.object):match("<(.-)>") or "?"
            })
        end
        return parts
    end
}
