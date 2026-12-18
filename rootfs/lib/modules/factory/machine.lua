-- /lib/modules/factory/machine.lua
-- Driver for the game's recipe machines (Constructor, Assembler, Smelter,
-- Foundry, ...), connected by network cable: the cable puts an adapter on
-- the machine by itself. FicsIt-Networks gives them all the Manufacturer
-- API; lib/machines.lua follows their state, and the machine command uses
-- them.
local machines = require("machines")

return {
    name = "machine",
    description = "Recipe machines",
    match = {
        {bus = "network", class = "Manufacturer", kind = "Machine", label = "Recipe machine"}
    },
    prefix = "machine",
    probe = function(dev)
        machines:add(dev)
    end,
    remove = function(dev)
        machines:remove(dev)
    end,
    tick = function(dev)
        machines:tick(dev)
    end,
    event = function(dev, name, ...)
        machines:event(dev, name, ...)
    end
}
