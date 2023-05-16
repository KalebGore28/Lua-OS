local function console(param_table)
    local networkLib = require("network")
    local ioLib = require("io")
    networkLib:open(31,1)
    --local connection, msg = networkLib:newconnection("TCP","77EA0D44440C4310DB00C1AF7A7A89C6",31,80)
    --local gpuLib = require("gpu")
    --local gpu = gpuLib:add_lessor()
    --gpu:setText(0,0,"/>")
    --gpu:flush()
    --print(connection:start())
    --connection:push({PSH = true},"hello")
    local upmillis = 0
    local connections = {}
    local strings = ""
    while true do
        local _, events = coroutine.yield()
        for i, atable in pairs(events) do
            --print("Console: ",table.unpack(atable))
            if atable[1] == "OnKeyDown" then
                print(atable[2],atable[3],atable[4])
                local char = atable[2] or ""
                strings = ioLib:stringEdit(strings,atable[2],atable[3],atable[4])
                local count = 0
                gpu:clear()
                for line in strings:gmatch("([^\n]+)") do
                    gpu:setText(0,count,"/> "..line)
                    count = count + 1
                end
                gpu:flush()
            end
            if atable[1] == "new_connection" then
                connections[atable[2]] = atable[3]
                atable[3]:push("Hello!")
                atable[3]:push("How are you doing?")
                atable[3]:push("I hope your doing well!")
                upmillis = computer.millis()
            elseif atable[1] == "connection_msg" then
                --print(computer.millis()-upmillis)
            end
        end
    end
end

return console