-- /lib/modules/factory/resource_sink.lua
-- Driver for the AWESOME Sink, connected by network cable. FicsIt-Networks
-- gives it the ResourceSink class; it is a Factory too, so it is matched by
-- type and shares the Factory list the machines use. lib/sinks.lua reads the
-- game's points and coupons every 10 s; the sink command shows them.
local sinks = require("sinks")

return {
    name = "resource_sink",
    description = "AWESOME Sinks",
    match = {
        {bus = "network", class = "Factory", kind = "Resource sink", label = "AWESOME Sink",
         types = {"^Build_ResourceSink_C$"}}
    },
    prefix = "sink",
    probe = function(dev)
        sinks:add(dev)
    end,
    remove = function(dev)
        sinks:remove(dev)
    end,
    tick = function()
        sinks:tick()
    end
}
