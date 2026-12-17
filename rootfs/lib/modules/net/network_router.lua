-- /lib/modules/net/network_router.lua
-- Driver for the Network Router, the building that joins two FicsIt
-- networks and filters what crosses between them (by message port and by
-- network card address). The router command configures it; lshw lists it.
local log = require("log")

return {
    name = "network_router",
    description = "FicsIt Network Router",
    match = {
        {bus = "network", class = "NetworkRouter", kind = "Network router", label = "FicsIt Network Router"}
    },
    prefix = "router",
    probe = function(dev)
        log.status("OK", "net", "Found ", dev.label, " ", dev.name)
    end,
    remove = function(dev)
        log.status("WARN", "net", dev.label, " ", dev.name, " was removed")
    end
}
