-- /lib/modules/factory/codeable_splitter.lua
-- Driver for the Codeable Splitter, connected by network cable. It routes
-- every item that comes in, by the rules the splitter command sets (see
-- lib/conveyor.lua): a Codeable Splitter moves nothing by itself.
local conveyor = require("conveyor")

return {
    name = "codeable_splitter",
    description = "FicsIt Codeable Splitter",
    match = {
        {bus = "network", class = "CodeableSplitter", kind = "Conveyor splitter", label = "FicsIt Codeable Splitter"}
    },
    prefix = "split",
    probe = function(dev)
        conveyor:add(dev, "splitter")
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
