local filesystemLib = require("filesystem")
local networkLib = require("network")
local processLib = require("process")
local gpuLib = require("gpu")
local eventsLib = {
    subscriptions = {},
}

--local functions--
local listen, ignore, ignoreAll, pull, clear, running =
    event.listen, event.ignore, event.ignoreAll, event.pull, event.clear, coroutine.running
-------------------

function eventsLib.clear(self)
    local current_thread, main = running()
    clear()
end

function eventsLib.subscribe(self,component)
    local cp = processLib:running()
    if component:getFactoryConnectors()[1] ~= nil then
        for i, m in pairs(component:getFactoryConnectors()) do
            self.subscriptions[m.hash] = {pid = cp.pid,tid = cp.currentThreadid}
            listen(m)
        end
    end
end

function eventsLib.unsubscribe(self,component)
    local cp = processLib:running()
    if component:getFactoryConnectors()[1] ~= nil then
        for i, m in pairs(component:getFactoryConnectors()) do
            self.subscriptions[m.hash] = nil
            ignore(m)
        end
    end
end

function eventsLib.unsubscribeAll(self)
    self.subscriptions = {}
    ignoreAll()
end

function eventsLib.handleEvent(self,pull_count)
    local estring, device, sender, port, msg = pull(pull_count)
    if estring == nil then return end
    if device == nil then
        return
    elseif device:getType().name == "NetworkCard_C" then
        for netcard, atable in pairs(networkLib.netcards) do
            if netcard == device then
                device = netcard
            end
        end
        networkLib:openpacket(device,sender,port,msg)
    elseif device:getType().name == "GPU_T1_C" then
        --needs to have io library here to translate any specific commands along with any key or mouse presses.
        for gpu, atable in pairs(gpuLib.gpus) do
            if gpu == device then
                gpuLib:gpuEvent(estring, gpu, sender, port, msg)
                return
            end
        end
    else
        local ptable = self.subscriptions[device.hash]
        if ptable then
            if processLib.processes[ptable.pid] == nil then
                self.subscriptions[device.hash] = nil
                ignore(device)
            else
                processLib:processEvent(ptable.pid,ptable.tid,estring, device, sender, port, msg)
                return
            end
        end
    end
end

return eventsLib