-- /lib/modules/transport/drone_port.lua
-- Driver for the Drone Port, connected by network cable. FicsIt-Networks
-- 1.3.0 has no drone classes: a port is a Factory, matched by type, and
-- shares the Factory list the machines use. It sends no signals:
-- lib/drones.lua reads its two item counts once a second and tells drone
-- pickups and drop-offs from the jumps; the drone command shows the ports.
local drones = require("drones")

return {
    name = "drone_port",
    description = "Drone ports",
    match = {
        {bus = "network", class = "Factory", kind = "Drone port", label = "Drone Port",
         types = {"^Build_DroneStation_C$"}}
    },
    prefix = "drone",
    probe = function(dev)
        drones:add(dev)
    end,
    remove = function(dev)
        drones:remove(dev)
    end,
    tick = function(dev)
        drones:tick(dev)
    end
}
