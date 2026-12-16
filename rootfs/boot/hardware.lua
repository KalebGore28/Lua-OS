-- /boot/hardware.lua
-- Loads the drivers in /lib/modules and finds the drives, cards, GPUs and
-- screens that are plugged in now. The main loop keeps checking for hardware
-- added or removed later (see lib/devices.lua).

-- Listen for the computer case's own events.
event.listen(computer.getInstance())

local devices = require("devices")
devices:loadModules()
devices:scan(true)
