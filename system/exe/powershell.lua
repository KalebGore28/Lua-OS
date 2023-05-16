local function powershell(param_table)
    local autocomplete = require("autocomplete")
    local parser = require("parser")
    local shellLib = require("shell")
    local gpuLib = require("gpu")
    local ioLib = require("io")
    local parserLib = require("argparser")

    local gpu = gpuLib:add_lessor()
    gpu:clear()
    gpu:setText(0,0,"/ > ")
    gpu:setText(4,0," ",{1,1,1,1},{1,1,1,.5})
    gpu:flush()


    while true do
        local _, events = coroutine.yield()
        for i, atable in pairs(events) do
            local event = atable[1]
            local char = atable[2]
            local code = atable[3]
            local btn = atable[4]
            local output_lines = parserLib:gpuParse(event,gpu,char,code,btn)
            --gpu:clear()
            --local buffer = gpu:getBuffer()
            --for idx, line in pairs(output_lines) do
                --for idx2, elements in pairs(line) do
                    --buffer:setText(elements.x,elements.y,elements.text,elements.fore,elements.back)
                --end
            --end
            --gpu:setBuffer(buffer)
            --gpu:flush()
        end
    end
end

return powershell