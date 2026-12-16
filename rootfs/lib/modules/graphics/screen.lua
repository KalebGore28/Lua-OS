-- /lib/modules/graphics/screen.lua
-- Driver for screens: the Screen Driver card in the computer case, and
-- screens connected by network cable (like the Large Screen). Hands each one
-- to the graphics subsystem (lib/gpu.lua), which gives it to a free GPU.
--
-- A networked screen only sends mouse events. Typing needs the Screen Driver
-- card.
local gpu = require("gpu")

return {
    name = "screen",
    description = "FicsIt screens (Screen Driver card, networked screens)",
    match = {
        {bus = "pci", class = "FINComputerScreen", kind = "Display controller", label = "FicsIt Screen Driver"},
        {bus = "network", class = "Screen", kind = "Display", label = "FicsIt networked screen"}
    },
    prefix = "screen",
    probe = function(dev)
        gpu:addScreen(dev)
    end,
    remove = function(dev)
        gpu:removeScreen(dev)
    end
}
