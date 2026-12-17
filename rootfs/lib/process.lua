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
--
-- The process table: everything running has an entry, as in Linux's /proc:
-- init (PID 1), the shell, each command the shell runs (every command of a
-- pipeline has its own) and each service. ps lists it; kill sends signals
-- through it. An entry is
--   {pid, ppid, comm (the command's name), args (its whole command line),
--    tty ("tty1", or "?" for none), started (computer.millis()), cpu_ms,
--    state() -> "R" running, "S" waiting, "T" stopped (plus "+" in the
--               foreground, "s" for a session leader),
--    signal(name) -> true, or false and an error ("Operation not permitted")}
-- Signal names: HUP INT KILL TERM CONT STOP.

local threadLib = require("thread")

local processLib = {
    processes = {},
    current = nil, -- the process running right now (set by handle)
    table = {} -- the process table: [pid] = entry (see above)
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

--- Adds an entry to the process table. Fills in started and cpu_ms.
function processLib.register(entry)
    entry.started = entry.started or computer.millis()
    entry.cpu_ms = entry.cpu_ms or 0
    entry.tty = entry.tty or "?"
    entry.args = entry.args or entry.comm
    processLib.table[entry.pid] = entry
    return entry
end

--- Takes a process out of the table (it ended).
function processLib.unregister(pid)
    processLib.table[pid] = nil
end

--- The entry for a PID, or nil.
function processLib.get(pid)
    return processLib.table[tonumber(pid)]
end

--- Every entry, sorted by PID.
function processLib.list()
    local list = {}
    for _, entry in pairs(processLib.table) do
        list[#list + 1] = entry
    end
    table.sort(list, function(a, b)
        return a.pid < b.pid
    end)
    return list
end

--- Sends a signal to a process. True, or false and an error like kill's.
function processLib.signal(pid, name)
    local entry = processLib.get(pid)
    if not entry then
        return false, "No such process"
    end
    if not entry.signal then
        return false, "Operation not permitted"
    end
    return entry.signal(name)
end

-- CPU time: the time between enter() and leave() is charged to the entry
-- on top; a parent's time pauses while its children run. computer.millis()
-- counts whole milliseconds, so one short run often measures 0 or 1, but
-- over many runs the total comes out right.
local running, mark = {}, nil

local function charge()
    local now = computer.millis()
    local top = running[#running]
    if top and mark then
        top.cpu_ms = (top.cpu_ms or 0) + (now - mark)
    end
    mark = now
end

--- `entry` starts running (until leave()).
function processLib.enter(entry)
    charge()
    running[#running + 1] = entry or false
end

--- The entry that last called enter() stops running.
function processLib.leave()
    charge()
    running[#running] = nil
end

--- The entry running right now, or nil.
function processLib.running()
    return running[#running] or nil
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
    process.entry = processLib.register({
        pid = process.pid,
        ppid = 1,
        comm = name,
        state = function()
            return "S"
        end
    })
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
    processLib.unregister(self.pid)
end

function Process:status()
    return self.mainThread:status()
end

--- Resumes every process once.
---@param processes table|nil defaults to processLib.processes
function processLib.handle(self, processes)
    for _, process in pairs(processes or self.processes) do
        self.current = process
        processLib.enter(process.entry)
        process:resume()
        processLib.leave()
    end
    self.current = nil
end

return processLib
