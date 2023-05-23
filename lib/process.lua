--Requires threadLib to work
local threadLib = require("thread")

local processLib = {
    processes = {}
}

-- Local Functions --
local insert, remove, pack, resume, status, traceback =
    table.insert, table.remove, table.pack, coroutine.resume,
    coroutine.status, debug.traceback
---------------------

--- Creates a new process.
---@param name string
---@param cofunc function
---@param processEnv table
---@param maxThreads number
---@vararg any
---@return boolean, string|table
function processLib.create(name, cofunc, processEnv, maxThreads, ...)
    --Validate Checks
    if type(cofunc) ~= "function" then
        return false, "Process thread must have a function."
    end
    if type(name) ~= "string" or name == "" then
        name = "ProcessNoName"
    end
    --Process Table
    local _, mainThread = threadLib.create(name, cofunc, processEnv, ...)
    local process = {
        mainThread = mainThread,
        maxThreads = maxThreads or 0,
        childThreads = {},
    }
    local meta = {
        __name = "Process " .. name,
    }
    --Processes resume function overrides same function created by threadLib.
    process.mainThread.resume = nil
    
    --- Resumes the process.
    function process.resume(self)
        if not self.mainThread.isAlive then return self:status() end
        local events = {}
        if self.mainThread.isFirstStart then
            events = self.mainThread.params
            self.mainThread.isFirstStart = false
            --_ENV Setup(that requires self)
                processEnv.pullEvent = function()
                    local _event = self.mainThread.events[1] or {}
                    remove(self.mainThread.events, 1)
                    return _event
                end
                --Table of controls the process can use to create and control its own childthreads.
                processEnv.thread = {
                    new = function(func, env, name, ...)
                        if not self.childThreads[name] then
                            name = #self.childThreads + 1
                        end
                        local child_thread = threadLib.create(name, func, env, ...)
                        self.childThreads[name] = child_thread
                        return name
                    end,
                    suspend = function(threadname)
                        local thread = self.childThreads[threadname]
                        if thread then
                            thread:suspend()
                        end
                    end,
                    restart = function(threadname)
                        local thread = self.childThreads[threadname]
                        if thread then
                            thread:restart()
                        end
                    end,
                    kill = function(threadname)
                        local thread = self.childThreads[threadname]
                        if thread then
                            thread:kill()
                        end
                    end,
                    status = function(threadname)
                        local thread = self.childThreads[threadname]
                        if thread then
                            thread:status()
                        end
                    end,
                    pushEvent = function(threadname, ...)
                        local thread = self.childThreads[threadname]
                        if thread then
                            thread:pushEvent(...)
                        end
                    end,
                    handle = function()
                        for _, thread in pairs(self.childThreads) do
                            thread:resume()
                        end
                    end
                }
        else
            events = self.mainThread.events
        end

        local return_table = pack(resume(self.mainThread.cothread, events))
        if status(self.mainThread.cothread) == "dead" then
            insert(self.mainThread.logs, { "ERROR!!: ", return_table[2], "\n", traceback(self.mainThread.cothread) })
            print("ERROR!!: ", return_table[2], "\n", traceback(self.mainThread.cothread))
            if self.mainThread.isRestartable and self.mainThread.autoRestarts ~= 0 then
                self:restart()
            else
                self:kill()
                return false
            end
        end
        return true
    end

    --- Suspends the process.
    function process.suspend(self)
        self.mainThread:suspend()
    end

    --- Restarts the process.
    function process.restart(self)
        self.mainThread:restart()
    end

    --- Kills the process.
    function process.kill(self)
        self.mainThread:kill()
    end

    --- Returns the status of the process.
    function process.status(self)
        return self.mainThread:status()
    end

    -- Pushes an event to the process.
    ---@param ... any
    function process.pushEvent(self, ...)
        self.mainThread:pushEvent(...)
    end
    insert(process.mainThread.logs, { "Success:\tThread created." })
    setmetatable(process,meta)
    return true, process
end

--- Handles all processes.
---@param processes table
function processLib.handle(self, processes)
    --This allows the users choice of where they want to store their processes.
    --Allowing them to be stored in processLib is convenient but if this lib needs
    --to be reloaded, say with an runtime updated processLib, it will wipe all processes.
    local processes = processes or self.processes
    for _, process in pairs(processes) do
        process:resume()
    end
end

return processLib