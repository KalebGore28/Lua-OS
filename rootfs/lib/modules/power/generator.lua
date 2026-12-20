-- /lib/modules/power/generator.lua
-- Driver for the game's generators (Biomass Burner, Coal Generator, Fuel
-- Generator, Nuclear Power Plant, Geothermal Generator), connected by
-- network cable. FicsIt-Networks 1.3.0 has no class of their own: they are
-- Factory, so they are matched by type. What one makes is on its power
-- connection (dynProduction, maxDynProduction); lib/circuits.lua follows
-- them, logs when one stops or starts, and the power command shows and sets
-- them. The Alien Power Augmenter is one too: it gives baseProduction (500
-- MW) and boosts its whole circuit (PowerCircuit.productionBoost).
local circuits = require("circuits")

return {
    name = "generator",
    description = "Generators",
    match = {
        {bus = "network", class = "Factory", kind = "Generator", label = "Generator", types = {"^Build_Generator", "^Build_AlienPowerBuilding_C$"}}
    },
    prefix = "gen",
    probe = function(dev)
        circuits:addGenerator(dev)
    end,
    remove = function(dev)
        circuits:removeGenerator(dev)
    end,
    -- The circuits are read every second only while a program subscribed
    -- to a power device (power watch does; see circuits.subscribe).
    ondemand = true,
    tick = function()
        circuits:refresh()
    end
}
