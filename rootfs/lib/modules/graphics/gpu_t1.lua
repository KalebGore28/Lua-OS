-- /lib/modules/graphics/gpu_t1.lua
-- Driver for the GPU T1 card. Hands each GPU to the graphics subsystem
-- (lib/gpu.lua), which gives it a screen.
local gpu = require("gpu")

return {
    name = "gpu_t1",
    description = "FicsIt GPU T1",
    match = {
        {bus = "pci", class = "FINComputerGPU", kind = "VGA compatible controller", label = "FicsIt GPU T1"}
    },
    prefix = "gpu",
    probe = function(dev)
        gpu:addGPU(dev)
    end,
    remove = function(dev)
        gpu:removeGPU(dev)
    end
}
