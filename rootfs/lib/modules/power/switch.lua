-- /lib/modules/power/switch.lua
-- Driver for the game's power switches and priority power switches,
-- connected by network cable. FicsIt-Networks gives both the CircuitSwitch
-- class (a priority switch is also CircuitSwitchPriority): on or off, the
-- name a player gave it, and its priority group. lib/circuits.lua follows
-- them, logs when one turns on or off, and turns them on and off for the
-- power command.
local circuits = require("circuits")

return {
    name = "power_switch",
    description = "Power switches",
    match = {
        {bus = "network", class = "CircuitSwitch", kind = "Power switch", label = "Power switch"}
    },
    prefix = "sw",
    probe = function(dev)
        circuits:addSwitch(dev)
    end,
    remove = function(dev)
        circuits:removeSwitch(dev)
    end,
    -- The circuits are read every second only while a program subscribed
    -- to a power device (power watch does; see circuits.subscribe).
    ondemand = true,
    tick = function()
        circuits:refresh()
    end
}
