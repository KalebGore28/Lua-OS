-- /lib/modules/factory/codeable_merger.lua
-- Driver for the Codeable Merger, connected by network cable. It moves
-- items from its inputs to its output by the rules the merger command sets
-- (see lib/conveyor.lua): a Codeable Merger moves nothing by itself.
local conveyor = require("conveyor")

return {
    name = "codeable_merger",
    description = "FicsIt Codeable Merger",
    match = {
        {bus = "network", class = "CodeableMerger", kind = "Conveyor merger", label = "FicsIt Codeable Merger"}
    },
    prefix = "merge",
    probe = function(dev)
        conveyor:add(dev, "merger")
    end,
    remove = function(dev)
        conveyor:remove(dev)
    end,
    event = function(dev, name)
        conveyor:event(dev, name)
    end,
    tick = function(dev)
        conveyor:tick(dev)
    end
}
