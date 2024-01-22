-- local filesystemLib = require("filesystem")
local networkLib = require("network")
local processLib = require("process")
local gpuLib = require("gpu")
local eventsLib = {
    subscriptions = {}
}

-- local functions--
local listen, ignore, ignoreAll, pull, clear, running = event.listen, event.ignore, event.ignoreAll, event.pull,
    event.clear, coroutine.running
-------------------

-- function eventsLib.clear(self)
--    local current_thread, main = running()
--    clear()
-- end
--
-- function eventsLib.subscribe(self,component)
--    local cp = processLib:running()
--    if component:getFactoryConnectors()[1] ~= nil then
--        for i, m in pairs(component:getFactoryConnectors()) do
--            self.subscriptions[m.hash] = {pid = cp.pid,tid = cp.currentThreadid}
--            listen(m)
--        end
--    end
-- end
--
-- function eventsLib.unsubscribe(self,component)
--    local cp = processLib:running()
--    if component:getFactoryConnectors()[1] ~= nil then
--        for i, m in pairs(component:getFactoryConnectors()) do
--            self.subscriptions[m.hash] = nil
--            ignore(m)
--        end
--    end
-- end
--
-- function eventsLib.unsubscribeAll(self)
--    self.subscriptions = {}
--    ignoreAll()
-- end

function eventsLib.handleEvent(self, pull_count)
    local estring, device, sender, port, msg = pull(pull_count)
    if estring == nil then
        return
    end
    local _, device_name = pcall(function()
        return device:getType().name
    end)
    if device == nil then
        return false, "No device."
    elseif device_name == "NetworkCard_C" then
        print("Network event")
    elseif device_name == "GPU_T1_C" then
        gpuLib:gpuEvent(estring, device, sender, port, msg)
    else
        local ptable = self.subscriptions[device.hash]
        if ptable then
            if processLib.processes[ptable.pid] == nil then
                self.subscriptions[device.hash] = nil
                ignore(device)
            else
                processLib:processEvent(ptable.pid, ptable.tid, estring, device, sender, port, msg)
                return true, "Event handled."
            end
        end
    end
end

return eventsLib
