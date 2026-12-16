-- lib/process.lua
-- A process is a main thread plus any child threads it starts.
--
--   local ok, p = processLib.create("name", function(process, ...)
--       local child = process:newThread("worker", function(thread) ... end)
--       while true do
--           local event = process:pullEvent()
--           process:resumeThreads() -- run the child threads once
--           coroutine.yield()
--       end
--   end, ...)
--
-- Like threads, processes share the computer's global environment (see
-- lib/thread.lua for why).

local threadLib = require("thread")

local processLib = {
    processes = {},
    current = nil -- the process running right now (set by handle)
}

-- PIDs: 1 is init (boot/init.lua, the main loop), so processes start at 2.
-- Each command the shell runs also gets one, as if it were forked.
local last_pid = 1

--- A new process ID.
---@return number
function processLib.newPid(self)
    last_pid = last_pid + 1
    return last_pid
end

local Process = {}
Process.__index = Process

--- Creates a new process. The function is called as func(process, ...).
---@param name string
---@param func function
---@vararg any
---@return boolean, string|table
function processLib.create(name, func, ...)
    if type(func) ~= "function" then
        return false, "Process must have a function."
    end
    if type(name) ~= "string" or name == "" then
        name = "ProcessNoName"
    end
    local process = setmetatable({
        name = name,
        pid = processLib:newPid(),
        job = nil, -- {name, pid} of the command it is running, if any
        childThreads = {}
    }, Process)
    local _, mainThread = threadLib.create(name, function(_, ...)
        return func(process, ...)
    end, ...)
    process.mainThread = mainThread
    return true, process
end

--- Runs the main thread until it yields.
---@return boolean false once the process is dead
function Process:resume()
    return self.mainThread:resume()
end

--- Starts a child thread. It runs only when the process calls resumeThreads().
---@param name string
---@param func function called as func(thread, ...)
---@vararg any
---@return table|nil thread, string|nil error
function Process:newThread(name, func, ...)
    local ok, thread = threadLib.create(name, func, ...)
    if not ok then
        return nil, thread
    end
    self.childThreads[thread.name] = thread
    return thread
end

--- Returns a child thread by name.
function Process:getThread(name)
    return self.childThreads[name]
end

--- Resumes every live child thread once.
function Process:resumeThreads()
    for name, thread in pairs(self.childThreads) do
        if not thread:resume() then
            self.childThreads[name] = nil
        end
    end
end

--- Returns the oldest event pushed to the process, or nil if there is none.
function Process:pullEvent()
    return self.mainThread:pullEvent()
end

--- Queues an event for the process.
function Process:pushEvent(...)
    self.mainThread:pushEvent(...)
end

function Process:suspend()
    self.mainThread:suspend()
end

function Process:restart()
    self.mainThread:restart()
end

function Process:kill()
    self.mainThread:kill()
end

function Process:status()
    return self.mainThread:status()
end

--- Resumes every process once.
---@param processes table|nil defaults to processLib.processes
function processLib.handle(self, processes)
    for _, process in pairs(processes or self.processes) do
        self.current = process
        process:resume()
    end
    self.current = nil
end

return processLib
