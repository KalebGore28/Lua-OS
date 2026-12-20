-- /lib/modules/transport/train_station.lua
-- Driver for the Train Station, connected by network cable. FicsIt-Networks
-- 1.3.0 gives it the RailroadStation class, but it is a Factory too, so it
-- is matched by type and shares the Factory list the machines use (one
-- list a scan instead of two). lib/trains.lua follows the trains docking
-- at it; the train command shows the stations and the trains on their
-- tracks.
local trains = require("trains")

return {
    name = "train_station",
    description = "Train stations",
    match = {
        {bus = "network", class = "Factory", kind = "Train station", label = "Train Station",
         types = {"^Build_TrainStation_C$"}}
    },
    prefix = "rail",
    probe = function(dev)
        trains:add(dev)
    end,
    remove = function(dev)
        trains:remove(dev)
    end,
    event = function(dev, name, ...)
        trains:event(dev, name, ...)
    end
}
