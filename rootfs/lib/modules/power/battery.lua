-- /lib/modules/power/battery.lua
-- Driver for the game's power storage (batteries), connected by network
-- cable. FicsIt-Networks gives them the PowerStorage class: how much is
-- stored, the time until full or empty, and the status (charging,
-- draining, full, empty, idle). lib/circuits.lua follows them and logs
-- when a battery's status changes; the power command shows them.
local circuits = require("circuits")

return {
    name = "battery",
    description = "Power storage",
    match = {
        {bus = "network", class = "PowerStorage", kind = "Battery", label = "Power storage"}
    },
    prefix = "bat",
    probe = function(dev)
        circuits:addBattery(dev)
    end,
    remove = function(dev)
        circuits:removeBattery(dev)
    end,
    -- The circuits are read every second only while a program subscribed
    -- to a power device (power watch does; see circuits.subscribe).
    ondemand = true,
    tick = function()
        circuits:refresh()
    end
}
