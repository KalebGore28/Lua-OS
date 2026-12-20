-- /lib/modules/factory/machine.lua
-- Driver for the game's recipe machines (Constructor, Assembler, Smelter,
-- Foundry, ...) and miners and extractors, connected by network cable: the
-- cable puts an adapter on the machine by itself. FicsIt-Networks gives
-- recipe machines the Manufacturer API; miners and extractors are only
-- Factory, so they are matched by type. lib/machines.lua follows their
-- state while someone watches them, and the machine command uses them.
local machines = require("machines")

return {
    name = "machine",
    description = "Recipe machines",
    match = {
        {bus = "network", class = "Manufacturer", kind = "Machine", label = "Recipe machine"},
        {bus = "network", class = "Factory", kind = "Extractor", label = "Miner or extractor",
         types = {"^Build_Miner", "^Build_WaterPump_C$", "^Build_OilPump_C$", "^Build_FrackingExtractor_C$",
                   "^Build_FrackingSmasher_C$"}}
    },
    prefix = "machine",
    probe = function(dev)
        machines:add(dev)
    end,
    remove = function(dev)
        machines:remove(dev)
    end,
    -- Looked at every second only while a program subscribed to it (the
    -- machine command does while it runs; see lib/devices.lua).
    ondemand = true,
    tick = function(dev)
        machines:tick(dev)
    end,
    subscribed = function(dev)
        machines:watchStarted(dev)
    end,
    unsubscribed = function(dev)
        machines:watchEnded(dev)
    end,
    event = function(dev, name, ...)
        machines:event(dev, name, ...)
    end,
    -- An extractor's belt connector: ItemTransfer for each item.
    childEvent = function(dev, child, name, ...)
        machines:childEvent(dev, child, name, ...)
    end
}
