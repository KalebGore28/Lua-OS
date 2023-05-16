local function runtime(param_table)
    local internetLib = require("internet")
    local networkLib = require("network")
    local gpuLib = require("gpu")
    while true do
        local _, events = coroutine.yield()
        for i, atable in pairs(events) do
            print("Rumtime: ",table.unpack(atable))
        end
        local buffer = gpuLib:getBuffer()
        buffer:fill(0,0,120,30,"")
        buffer:setText(0,0,"Execution time:",{1,1,1,1})
        buffer:setText(16,0,luaos._stats.execution_time,{1,1,1,1})
        buffer:setText(0,1,"FPS:",{1,1,1,1})
        buffer:setText(5,1,luaos._stats.fps,{1,1,1,1})
        gpuLib:setBuffer(buffer)
        gpuLib:flush()
    end
end

return runtime