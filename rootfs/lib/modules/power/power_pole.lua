-- /lib/modules/power/power_pole.lua
-- Driver for the game's power poles, connected by network cable (the cable
-- puts an adapter on the pole by itself). A pole has no FicsIt-Networks
-- class of its own, so it is matched by its type, as a Buildable. Through
-- its power connector lib/circuits.lua finds its circuit, follows it and
-- logs its fuse; the power command uses it.
local circuits = require("circuits")

return {
    name = "power_pole",
    description = "Power poles",
    match = {
        {bus = "network", class = "Buildable", types = {"^Build_PowerPole", "^Build_PowerTower"}, kind = "Power pole",
         label = "Power pole"}
    },
    prefix = "pole",
    probe = function(dev)
        circuits:addPole(dev)
    end,
    remove = function(dev)
        circuits:removePole(dev)
    end,
    -- The circuits are read every second only while a program subscribed
    -- to a power device (power watch does; see circuits.subscribe).
    ondemand = true,
    tick = function()
        circuits:refresh()
    end
}
