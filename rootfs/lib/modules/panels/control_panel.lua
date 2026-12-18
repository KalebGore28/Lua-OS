-- /lib/modules/panels/control_panel.lua
-- Driver for the Large Control Panel and the Large Vertical Control Panel,
-- connected by network cable. Finds the modules on each (buttons, levers,
-- knobs, displays, screens) and passes on their signals (lib/panels.lua);
-- the panel command uses them.
local panels = require("panels")

local NAMES = {button = "Button", stop = "Stop button", lever = "Lever", switch = "Switch", knob = "Knob",
               encoder = "Encoder", display = "Display", gauge = "Gauge", clock = "Clock", light = "Light",
               buzzer = "Buzzer", screen = "Screen", plug = "Blank plug", module = "Module"}

return {
    name = "control_panel",
    description = "FicsIt Control Panels",
    match = {
        {bus = "network", class = "LargeControlPanel", kind = "Control panel", label = "FicsIt Large Control Panel"},
        {bus = "network", class = "LargeVerticalControlPanel", kind = "Control panel",
         label = "FicsIt Large Vertical Control Panel"}
    },
    prefix = "panel",
    probe = function(dev)
        panels:add(dev, dev.class == "LargeVerticalControlPanel")
    end,
    remove = function(dev)
        panels:remove(dev)
    end,
    tick = function(dev)
        panels:tick(dev)
    end,
    childEvent = function(dev, module, name, ...)
        panels:moduleEvent(dev, module, name, ...)
    end,
    event = function(dev, name, ...)
        panels:panelEvent(dev, name, ...)
    end,
    -- For lshw: the modules, as parts of the panel.
    parts = function(dev)
        local p = panels:find(dev)
        local parts = {}
        for _, m in ipairs(p and p.modules or {}) do
            table.insert(parts, {
                class = "input",
                description = m.label,
                position = (NAMES[m.kind] or m.kind):lower() .. " " .. m.number .. (m.pos and (", at " .. m.pos) or ""),
                type = m.type or "?"
            })
        end
        return parts
    end
}
