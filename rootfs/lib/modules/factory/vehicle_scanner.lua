-- /lib/modules/factory/vehicle_scanner.lua
-- Driver for the Vehicle Scanner, connected by network cable. Keeps track
-- of the vehicles going through it (lib/scanners.lua); the scanner command
-- shows them, waits for them and sets the scanner's light.
local scanners = require("scanners")

return {
    name = "vehicle_scanner",
    description = "FicsIt Vehicle Scanner",
    match = {
        {bus = "network", class = "VehicleScanner", kind = "Vehicle scanner", label = "FicsIt Vehicle Scanner"}
    },
    prefix = "scan",
    probe = function(dev)
        scanners:add(dev)
    end,
    remove = function(dev)
        scanners:remove(dev)
    end,
    event = function(dev, name, vehicle)
        scanners:event(dev, name, vehicle)
    end
}
