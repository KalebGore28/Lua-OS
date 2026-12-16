local threadLib = {}
local log = require("log")

-- Local Functions --
local insert, remove, pack, resume, status, create, yield, traceback, setupvalue = table.insert, table.remove,
    table.pack, coroutine.resume, coroutine.status, coroutine.create, coroutine.yield, debug.traceback, debug.setupvalue
local getupvalue, upvaluejoin = debug.getupvalue, debug.upvaluejoin
---------------------

--- Gives one function its own _ENV.
-- All functions loaded from the same file share a single _ENV slot, so
-- setting it with debug.setupvalue would change the environment of the whole
-- file. upvaluejoin points just this function at a new slot instead.
local function setFunctionEnv(func, env)
    if not getupvalue then
        -- FicsIt-Networks has no debug.getupvalue, so the _ENV slot can't be
        -- looked up. Assume it is upvalue 1, as the original code did.
        if upvaluejoin then
            upvaluejoin(func, 1, function()
                return env
            end, 1)
            return true
        elseif setupvalue then
            setupvalue(func, 1, env)
            return true
        end
        log.warn("thread", "debug library has no way to set _ENV; thread shares the global environment")
        return false
    end
    local i = 1
    while true do
        local name = getupvalue(func, i)
        if name == nil then
            return false -- the function uses no globals
        end
        if name == "_ENV" then
            if upvaluejoin then
                upvaluejoin(func, i, function()
                    return env
                end, 1)
            else
                setupvalue(func, i, env) -- older behaviour if upvaluejoin is unavailable
            end
            return true
        end
        i = i + 1
    end
end

--- Creates a new thread.
---@param name string
---@param cofunc function
---@param threadEnv table
---@vararg any
---@return boolean, string|table
function threadLib.create(name, cofunc, threadEnv, ...)
    -- Validate Checks
    if type(cofunc) ~= "function" then
        return false, "Thread must have a function."
    end
    if type(name) ~= "string" or name == "" then
        name = "ThreadNoName"
    end
    -- Pre _ENV Setup(that dont require self)
    if not threadEnv then
        threadEnv = {
            coroutine = {},
            pairs = pairs
        }
    end
    threadEnv.coroutine = threadEnv.coroutine or {}
    threadEnv.coroutine.yield = function()
        local event = yield()
        return event
    end
    setFunctionEnv(cofunc, threadEnv)
    -- Thread Table
    local thread = {
        -- General props
        name = name,
        cofunc = cofunc,
        _env = threadEnv,
        cothread = create(cofunc),
        events = {},
        params = pack(...) or {},
        autoRestarts = 5,
        -- Boolean props
        isAlive = true,
        isSuspended = false,
        isRestartable = true,
        isFirstStart = true,
        -- Stats
        -- uptime = 0,
        -- execCycleTime = 0,
        logs = {},
        debug = {}
    }
    local meta = {
        __name = "Thread " .. name
    }
    --- Resumes the thread.
    function thread.resume(self)
        if not self.isAlive then
            return self:status()
        end

        local events = {}
        if self.isFirstStart then
            events = self.params
            self.isFirstStart = false
            -- _ENV Setup(that requires self)
            threadEnv.pullEvent = function()
                local _event = self.events[1] or {}
                remove(self.events, 1)
                return _event
            end
        else
            events = self.events
        end

        local return_table = pack(resume(self.cothread, events))
        if status(self.cothread) == "dead" then
            insert(self.logs, {"ERROR!!: ", return_table[2], "\n", traceback(self.cothread)})
            log.error("thread:" .. self.name, return_table[2], "\n", traceback(self.cothread))
            if self.isRestartable and self.autoRestarts ~= 0 then
                self:restart()
            else
                self:kill()
                return false
            end
        end
        return true
    end

    --- Suspends the thread.
    function thread.suspend(self)
        -- Currently no function to unsuspend thread and resume() currently ignores suspend flag
        self.isSuspended = true
        insert(self.logs, {"Success:\tThread has been suspended."})
    end

    --- Restarts the thread.
    function thread.restart(self)
        self.cothread = create(self.cofunc)
        self.isAlive = true
        self.isSuspended = false
        self.isFirstStart = true
        self.autoRestarts = 5
        self.logs = {}
        insert(self.logs, {"Success:\tThread has been restarted."})
    end

    --- Kills the thread.
    function thread.kill(self)
        self.isAlive = false
        insert(self.logs, {"Success:\tThread has been killed."})
    end

    --- Returns the status of the thread.
    function thread.status(self)
        return status(self.cothread)
    end

    --- Pushes an event to the thread.
    ---@param ... any
    function thread.pushEvent(self, ...)
        local new_event = {...}
        insert(self.events, new_event)
    end
    insert(thread.logs, {"Success:\tThread created."})
    setmetatable(thread, meta)
    return true, thread
end

return threadLib
