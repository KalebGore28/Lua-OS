-- /lib/modules/leds/indicator_pole.lua
-- Driver for the Indicator Pole, connected by network cable. Hands each one
-- to the lights subsystem (lib/leds.lua); the indicator command sets them.
local leds = require("leds")

return {
    name = "indicator_pole",
    description = "FicsIt Indicator Pole",
    match = {
        {bus = "network", class = "IndicatorPole", kind = "LED controller", label = "FicsIt Indicator Pole"}
    },
    prefix = "led",
    probe = function(dev)
        leds:add(dev)
    end,
    remove = function(dev)
        leds:remove(dev)
    end
}
