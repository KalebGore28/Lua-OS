-- lib/thread.lua
-- Threads are coroutines that the OS resumes once per tick.
--
--   local ok, t = threadLib.create("name", function(thread, a, b)
--       while true do
--           local event = thread:pullEvent() -- nil when there is none
--           coroutine.yield()                -- give up the rest of this tick
--       end
--   end, a, b)
--
-- There is no sandboxing: FicsIt-Networks has no debug.getupvalue or
-- debug.upvaluejoin, so a thread can't be given its own globals. Every thread
-- shares the computer's global environment.

local log = require("log")

local threadLib = {}

-- Local Functions --
local insert, remove, pack, unpack = table.insert, table.remove, table.pack, table.unpack
local create, resume, status, traceback = coroutine.create, coroutine.resume, coroutine.status, debug.traceback
---------------------

-- How many times a crashing thread is started again before it is killed.
local AUTO_RESTARTS = 5

local Thread = {}
Thread.__index = Thread

-- (Re)creates the coroutine so the next resume starts the function from the top.
local function start(self)
    self.cothread = create(self.func)
    self.isFirstStart = true
end

--- Creates a new thread. The function is called as func(thread, ...).
---@param name string
---@param func function
---@vararg any
---@return boolean, string|table
function threadLib.create(name, func, ...)
    if type(func) ~= "function" then
        return false, "Thread must have a function."
    end
    if type(name) ~= "string" or name == "" then
        name = "ThreadNoName"
    end
    local thread = setmetatable({
        name = name,
        func = func,
        params = pack(...),
        events = {},
        autoRestarts = AUTO_RESTARTS,
        isAlive = true,
        isSuspended = false,
        isRestartable = true,
        logs = {}
    }, Thread)
    start(thread)
    insert(thread.logs, {"Success:\tThread created."})
    return true, thread
end

--- Runs the thread until it yields.
---@return boolean false once the thread is dead
function Thread:resume()
    if not self.isAlive then
        return false
    end

    local ok, err
    if self.isFirstStart then
        self.isFirstStart = false
        ok, err = resume(self.cothread, self, unpack(self.params, 1, self.params.n))
    else
        ok, err = resume(self.cothread)
    end

    if status(self.cothread) ~= "dead" then
        return true
    end
    if ok then
        -- The function returned: the thread is finished.
        self:kill()
        return false
    end

    local trace = traceback(self.cothread, tostring(err))
    insert(self.logs, {"ERROR!!: ", trace})
    log.error("thread:" .. self.name, trace)
    if self.isRestartable and self.autoRestarts > 0 then
        self.autoRestarts = self.autoRestarts - 1
        start(self)
        return true
    end
    self:kill()
    return false
end

--- Returns the oldest event pushed to the thread, or nil if there is none.
---@return table|nil
function Thread:pullEvent()
    return remove(self.events, 1)
end

--- Queues an event for the thread.
---@vararg any
function Thread:pushEvent(...)
    insert(self.events, pack(...))
end

--- Marks the thread as suspended. Nothing resumes it differently yet.
function Thread:suspend()
    self.isSuspended = true
    insert(self.logs, {"Success:\tThread has been suspended."})
end

--- Starts the thread again from the top.
function Thread:restart()
    start(self)
    self.isAlive = true
    self.isSuspended = false
    self.autoRestarts = AUTO_RESTARTS
    self.logs = {}
    insert(self.logs, {"Success:\tThread has been restarted."})
end

--- Stops the thread for good.
function Thread:kill()
    self.isAlive = false
    insert(self.logs, {"Success:\tThread has been killed."})
end

--- Returns the coroutine's status: "suspended", "running" or "dead".
function Thread:status()
    return status(self.cothread)
end

return threadLib
