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
    local COLOR_MS = 1000 -- how long each colour stays on screen
    while true do
        for name, color in pairs(colorLib.pallet) do
            -- A new table, so the palette keeps its 0-255 values for the next pass.
            local c = {color[1] / 255, color[2] / 255, color[3] / 255, 1}
            gpu:clear()
            gpu:fill(0, 0, 120, 30, " ", c, c)
            gpu:flush()
            local next_color = computer.millis() + COLOR_MS
            repeat
                coroutine.yield()
            until computer.millis() >= next_color
        end
    end
end

return shell
