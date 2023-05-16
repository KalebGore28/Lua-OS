local function teamviewer(param_table)
    local networkLib = require("network")
    networkLib:open(5938,1)
    local current_connection = nil
    local host = false
    local gpu = computer.getPCIDevices(findClass("FINComputerGPU"))[1]
    local screen = computer.getPCIDevices(findClass("FINComputerScreen"))[1]
    gpu:bindScreen(screen)
    local clockLib = require("clock")
    while true do
        local _, events = coroutine.yield()
        for i, atable in pairs(events) do
            print("Console: ",table.unpack(atable))
            if atable[1] == "new_connection" then
                if not current_connection then
                    current_connection = atable[3]
                    atable[3]:push("Hello!")
                end
            elseif atable[1] == "connection_msg" then
                --gpu:setText(0,0,tostring(atable[3]))
                --gpu:flush()
            end
        end
        gpu:setText(0,0,clockLib.uptime.string)
        gpu:setText(0,1,clockLib.datetime.time12)
        gpu:setText(0,2,clockLib.datetime.date)
        gpu:flush()
    end
end

return teamviewer