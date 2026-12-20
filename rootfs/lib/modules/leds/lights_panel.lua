-- /lib/modules/leds/lights_panel.lua
-- Driver for the Lights Control Panel, connected by network cable.
-- FicsIt-Networks gives it the LightsControlPanel class (isLightEnabled,
-- isTimeOfDayAware, intensity 0 to 1 and colorSlot, all writable; no
-- signals); it is matched as a Buildable by type, sharing the list the
-- power poles use. Nothing is read until the lights command asks, so it
-- costs nothing between.
return {
    name = "lights_panel",
    description = "Lights Control Panels",
    match = {
        {bus = "network", class = "Buildable", kind = "Lights controller", label = "Lights Control Panel",
         types = {"^Build_LightsControlPanel_C$"}}
    },
    prefix = "lights",
    probe = function(dev)
        require("log").status("OK", "lights", "Found ", dev.label, " ", dev.name)
    end,
    remove = function(dev)
        require("log").status("WARN", "lights", dev.label, " ", dev.name, " was removed")
    end
}
