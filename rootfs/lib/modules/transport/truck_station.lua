-- /lib/modules/transport/truck_station.lua
-- Driver for the Truck Station and the Fluid Truck Station, connected by
-- network cable. FicsIt-Networks 1.3.0 gives them the DockingStation class,
-- but they are Factory too, so they are matched by type and share the
-- Factory list the machines use. They send no signals: lib/trucks.lua
-- looks at what each has docked once a second, and the truck command shows
-- the stations and the vehicles seen at them.
local trucks = require("trucks")

return {
    name = "truck_station",
    description = "Truck stations",
    match = {
        {bus = "network", class = "Factory", kind = "Truck station", label = "Truck Station",
         types = {"^Build_TruckStation_C$"}},
        {bus = "network", class = "Factory", kind = "Truck station", label = "Fluid Truck Station",
         types = {"^Build_FluidTruckStation_C$"}}
    },
    prefix = "truck",
    probe = function(dev)
        trucks:add(dev)
    end,
    remove = function(dev)
        trucks:remove(dev)
    end,
    tick = function(dev)
        trucks:tick(dev)
    end
}
