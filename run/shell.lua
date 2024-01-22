local shell = function(params)
    local colorLib = require("color")
    local gpuLib = require("gpu")
    local _, gpu = gpuLib:add_lessor()
    local command_require = function(command)
        local command_path = "/root/Lua-OS/bin/" .. command .. ".lua"
        local command_func = filesystem.doFile(command_path)
        return command_func
    end
    local cmd = command_require("ls")
    cmd({"/root/Lua-OS/media/C864A"})
    while true do
        for name, color in pairs(colorLib.pallet) do
            color[1] = color[1] / 255
            color[2] = color[2] / 255
            color[3] = color[3] / 255
            color[4] = 1
            gpu:clear()
            gpu:fill(0, 0, 120, 30, " ", color, color)
            gpu:flush()
            coroutine.yield()
        end
        coroutine.yield()
    end
end

return shell
