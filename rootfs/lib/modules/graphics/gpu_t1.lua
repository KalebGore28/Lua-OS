-- /lib/modules/graphics/gpu_t1.lua
-- Driver for the GPU T1 card. Hands each GPU to the graphics subsystem
-- (lib/gpu.lua), which gives it a screen. The T1 draws a grid of text
-- characters and has text buffers built in.
local gpu = require("gpu")

local ops = {
    newBuffer = function(object)
        return object:getBuffer()
    end,
    present = function(object, buffer)
        object:setBuffer(buffer)
        object:flush()
    end
}

return {
    name = "gpu_t1",
    description = "FicsIt GPU T1",
    match = {
        {bus = "pci", class = "FINComputerGPU", type = "Build_GPU_T1_C", kind = "VGA compatible controller", label = "FicsIt GPU T1"}
    },
    prefix = "gpu",
    probe = function(dev)
        gpu:addGPU(dev, ops)
    end,
    remove = function(dev)
        gpu:removeGPU(dev)
    end
}
