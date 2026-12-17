-- lib/log.lua
-- Writes log lines to /var/log/HOSTNAME.log (and to the console). Each
-- computer gets its own file, since computers can share one drive.
-- The previous boot's log is kept as /var/log/HOSTNAME.log.1.
--
-- Usage:
--   local log = require("log")
--   log.info("shell", "started with ", n, " args")
--   log.error("net", err)
--
-- Lines are buffered and written by log.flush(), which the main loop calls
-- once per tick. log.error() flushes straight away, so a crash still lands
-- in the file.
--
-- Status lines, like systemd's at boot:
--   log.status("OK", "net", "Found Network Card 1")
--   log.status("FAILED", "fs", "Could not mount ", drive)
--   log.status("WARN", "gpu", "Screen disconnected")
-- go to the log like any other line, and are also queued for the screen:
-- the shell shows them as "[  OK  ] Found Network Card 1".
--
-- The last max_ring lines (everything but print() output) are also kept in
-- memory, like the Linux kernel's ring buffer. dmesg reads them with
-- log.ring() and clears them with log.clearRing().

local log = {
    dir = "/var/log",
    file = nil, -- HOSTNAME.log, set by log.start()
    previous = nil, -- HOSTNAME.log.1
    levels = { DEBUG = 1, PRINT = 2, INFO = 2, WARN = 3, ERROR = 4 },
    level = 1, -- lowest level that gets written (1 = everything)
    echo = true, -- also print to the computer's console...
    echo_level = 1, -- ...from this level up (1 = everything, 3 = WARN and ERROR)
    capture_print = true, -- send every print() to the log as well
    max_buffer = 200, -- flush early if this many lines pile up
    buffer = {},
    started = false,
    statuses = {}, -- status lines waiting for the screen: {state = "OK", text = "..."}
    max_statuses = 100,
    max_ring = 500 -- lines kept in memory for dmesg
}

-- The ring buffer: {ms = , level = , source = , text = }, oldest first.
local ring = {}

-- The log level each status is written at.
local STATUS_LEVELS = { OK = "INFO", FAILED = "ERROR", WARN = "WARN" }

-- Local Functions --
local concat, insert, select, pcall, raw_tostring = table.concat, table.insert, select, pcall, tostring
local console_print = print -- the real print, kept before capture replaces it
---------------------

--- Like tostring, but never fails. FicsIt-Networks throws when an object
--- whose device was removed is turned into text, and a log line must not
--- take the computer down with it.
---@param value any
---@return string
local function tostring(value)
    local ok, text = pcall(raw_tostring, value)
    if ok then
        return text
    end
    return "<removed object>"
end
log.str = tostring

local function path(name)
    return log.dir .. "/" .. name
end

-- Copies latest.log to previous.log. Uses only open/read/write so it
-- behaves the same on every FIN filesystem. Every file Lua-OS writes is
-- opened in binary mode ("b"): in text mode FicsIt-Networks (on Windows)
-- writes each "\n" as "\r\n".
local function rotate()
    local src = path(log.file)
    if not filesystem.exists(src) then
        return
    end
    local input = filesystem.open(src, "rb")
    local output = filesystem.open(path(log.previous), "wb")
    if input and output then
        while true do
            local chunk = input:read(4096)
            if chunk == nil then
                break
            end
            output:write(chunk)
        end
    end
    if input then input:close() end
    if output then output:close() end
    local clear = filesystem.open(src, "wb")
    if clear then clear:close() end
end

--- Starts a fresh log for this boot. Safe to call more than once.
function log.start()
    if log.started then
        return
    end
    log.started = true
    local ok, name = pcall(function()
        return require("hostname").read()
    end)
    name = ok and name or "lua-os"
    log.file = log.file or name .. ".log"
    log.previous = log.previous or log.file .. ".1"
    if not filesystem.exists(log.dir) then
        filesystem.createDir(log.dir)
    end
    rotate()
    if log.capture_print then
        -- print() keeps working as before, but its output is also saved.
        _G.print = function(...)
            local parts = {}
            for i = 1, select("#", ...) do
                parts[i] = tostring((select(i, ...)))
            end
            console_print(...)
            log.write("PRINT", "console", concat(parts, "\t"))
        end
    end
    -- Anything logged before start() goes after the boot header.
    local pending = log.buffer
    log.buffer = {}
    log.info("log", "---- boot ----")
    for _, line in ipairs(pending) do
        insert(log.buffer, line)
    end
end

--- Writes buffered lines to the log file.
function log.flush()
    if #log.buffer == 0 then
        return
    end
    if not log.started then
        log.start()
    end
    local file = filesystem.open(path(log.file), "ab")
    if file then
        file:write(concat(log.buffer, "\n"), "\n")
        file:close()
    end
    log.buffer = {}
end

--- Writes a line at the given level. Extra arguments are joined with tostring.
---@param level string DEBUG, INFO, WARN or ERROR
---@param source string who is logging, e.g. "shell" or "process:shell"
---@vararg any
function log.write(level, source, ...)
    if (log.levels[level] or 0) < log.level then
        return
    end
    local parts = {}
    for i = 1, select("#", ...) do
        parts[i] = tostring((select(i, ...)))
    end
    local ms = computer and computer.millis and computer.millis() or 0
    local line = ("[%9.3f] %-5s %s: %s"):format(ms / 1000, level, tostring(source), concat(parts))
    insert(log.buffer, line)
    if level ~= "PRINT" then
        insert(ring, {ms = ms, level = level, source = tostring(source), text = concat(parts)})
        if #ring > log.max_ring then
            table.remove(ring, 1)
        end
    end
    if log.echo and level ~= "PRINT" and (log.levels[level] or 0) >= log.echo_level then
        console_print(line)
    end
    if level == "ERROR" or #log.buffer >= log.max_buffer then
        log.flush()
    end
end

function log.debug(source, ...) log.write("DEBUG", source, ...) end
function log.info(source, ...) log.write("INFO", source, ...) end
function log.warn(source, ...) log.write("WARN", source, ...) end
function log.error(source, ...) log.write("ERROR", source, ...) end

--- Writes a status line ("OK", "FAILED" or "WARN") and queues it for the screen.
function log.status(state, source, ...)
    log.write(STATUS_LEVELS[state] or "INFO", source, ...)
    local parts = {}
    for i = 1, select("#", ...) do
        parts[i] = tostring((select(i, ...)))
    end
    insert(log.statuses, { state = state, text = concat(parts) })
    if #log.statuses > log.max_statuses then
        table.remove(log.statuses, 1)
    end
end

--- The lines in the ring buffer, oldest first: {ms, level, source, text} (named fields).
function log.ring()
    local copy = {}
    for i, entry in ipairs(ring) do
        copy[i] = entry
    end
    return copy
end

--- Empties the ring buffer. The log file keeps everything.
function log.clearRing()
    ring = {}
end

--- Removes and returns the queued status lines, oldest first.
function log.takeStatuses()
    local taken = log.statuses
    log.statuses = {}
    return taken
end

return log
