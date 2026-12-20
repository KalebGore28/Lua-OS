-- lib/log.lua
-- Writes log lines to /var/log/HOSTNAME.log (and to the console). Each
-- computer gets its own file, since computers can share one drive.
-- Older logs are kept as HOSTNAME.log.1 (the newest) to .log.3: a new one
-- starts at each boot and whenever the file reaches its size limit.
--
-- Limits, like systemd-journald's, are read at boot from
-- /etc/systemd/journald.conf (every line is optional):
--   [Journal]
--   SystemMaxFileSize=256K    a file this big starts a new one
--   SystemMaxFiles=4          files kept, the current one included
--   MaxLevelStore=debug       lowest level written to the file
--   MaxLevelConsole=debug     lowest level also shown on the game console
--   RateLimitIntervalSec=30   a source that logs more than
--   RateLimitBurst=1000       this many lines in that time is muted
--   RingLines=500             lines dmesg keeps (Lua-OS's own)
-- Levels: debug, info, warning, err (or their numbers 7, 6, 4, 3).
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
-- Writing never raises: when the game loads a save it carries on with the
-- computer without its filesystem, and files won't write ("filestream not
-- open") until it restarts (lib/devices.lua notices and restarts it). Lines
-- that can't be written are kept (up to max_unwritten bytes, the oldest
-- dropped first) and tried again every retry_ms, and the console says so
-- once.
--
-- Status lines, like systemd's at boot:
--   log.status("OK", "net", "Found Network Card 1")
--   log.status("FAILED", "fs", "Could not mount ", drive)
--   log.status("WARN", "gpu", "Screen disconnected")
-- go to the log like any other line, and are also queued for the screen:
-- the shell shows them as "[  OK  ] Found Network Card 1".
--
-- The last max_ring lines (everything but print() output, at every level)
-- are also kept in memory, like the Linux kernel's ring buffer. dmesg reads
-- them with log.ring() and clears them with log.clearRing().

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
    max_ring = 500, -- lines kept in memory for dmesg
    conf = "/etc/systemd/journald.conf",
    max_file_size = 256 * 1024, -- bytes: a bigger file starts a new one
    max_files = 4, -- HOSTNAME.log and .log.1 to .log.3
    rate_interval = 30000, -- ms
    rate_burst = 1000, -- lines one source may log in rate_interval
    size = 0, -- bytes in the current file
    max_unwritten = 64 * 1024, -- bytes kept while the file can't be written
    unwritten = nil, -- text waiting for the file, when a write failed
    write_error = nil, -- why it failed, until a write works again
    write_failed_at = nil, -- ms of the first failed write
    write_tried_at = nil, -- ms of the last failed write
    retry_ms = 5000 -- how often to try again while writes fail
}

-- The ring buffer: {ms = , level = , source = , text = }. A circle of
-- max_ring slots; ring_first is the oldest. No shifting when it is full.
local ring, ring_first, ring_count = {}, 1, 0

-- Rate limits, per source: {start = ms, count = , muted = lines dropped}.
local rates = {}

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

-- Copies a file with open/read/write, which works on every FIN filesystem.
-- Every file Lua-OS writes is opened in binary mode ("b"): in text mode
-- FicsIt-Networks (on Windows) writes each "\n" as "\r\n".
local function copy(from, to)
    local input = filesystem.open(from, "rb")
    local output = filesystem.open(to, "wb")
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
end

-- Moves a file, or copies it where moving doesn't work.
local function move(from, to)
    if filesystem.exists(to) then
        pcall(filesystem.remove, to, false)
    end
    local ok, moved = pcall(filesystem.move, from, to)
    if not (ok and moved) or filesystem.exists(from) then
        copy(from, to)
    end
end

-- Starts a new file: HOSTNAME.log becomes .log.1, .log.1 becomes .log.2,
-- and the oldest past max_files is deleted. One move per file, so it is a
-- few file changes, not a burst (the CrossOver file watcher crash).
local function rotate()
    local src = path(log.file)
    local keep = math.max(1, log.max_files)
    local function old(n)
        return path(log.file .. "." .. n)
    end
    -- The oldest goes, and any past the limit (if it was lowered).
    for n = keep - 1, keep + 8 do
        if n >= 1 and filesystem.exists(old(n)) then
            pcall(filesystem.remove, old(n), false)
        end
    end
    for n = keep - 2, 1, -1 do
        if filesystem.exists(old(n)) then
            move(old(n), old(n + 1))
        end
    end
    if keep > 1 and filesystem.exists(src) then
        move(src, old(1))
    end
    local clear = filesystem.open(src, "wb")
    if clear then clear:close() end
    log.size = 0
end

-- syslog level names (and numbers) as log.lua levels.
local LEVEL_WORDS = {debug = 1, ["7"] = 1, info = 2, ["6"] = 2, notice = 2, ["5"] = 2, warning = 3, warn = 3,
                     ["4"] = 3, err = 4, error = 4, ["3"] = 4, crit = 4, ["2"] = 4, alert = 4, ["1"] = 4,
                     emerg = 4, ["0"] = 4}
log.LEVEL_WORDS = LEVEL_WORDS

-- "256K" -> 262144. Bytes, or K, M (powers of 1024).
local function bytes(text)
    local n, unit = tostring(text):upper():match("^%s*(%d+)%s*([KMG]?)")
    if not n then
        return nil
    end
    return tonumber(n) * ({[""] = 1, K = 1024, M = 1024 ^ 2, G = 1024 ^ 3})[unit]
end

--- Reads the limits from /etc/systemd/journald.conf; a missing file or line
--- keeps the default. Returns the settings it did not understand.
function log.configure()
    local bad = {}
    if not filesystem.exists(log.conf) then
        return bad
    end
    local file = filesystem.open(log.conf, "rb")
    if not file then
        return bad
    end
    local parts = {}
    while true do
        local chunk = file:read(4096)
        if chunk == nil then
            break
        end
        parts[#parts + 1] = chunk
    end
    file:close()
    for line in (concat(parts) .. "\n"):gmatch("([^\n]*)\n") do
        line = line:gsub("\r$", "")
        local key, value = line:match("^%s*([%w]+)%s*=%s*(.-)%s*$")
        if key and not line:match("^%s*[#;]") then
            local ok = true
            local n = tonumber(value)
            if key == "SystemMaxFileSize" then
                local b = bytes(value)
                ok = b ~= nil and b >= 1024
                log.max_file_size = ok and b or log.max_file_size
            elseif key == "SystemMaxFiles" then
                ok = n ~= nil and n >= 1
                log.max_files = ok and math.floor(n) or log.max_files
            elseif key == "MaxLevelStore" then
                ok = LEVEL_WORDS[value:lower()] ~= nil
                log.level = LEVEL_WORDS[value:lower()] or log.level
            elseif key == "MaxLevelConsole" then
                ok = LEVEL_WORDS[value:lower()] ~= nil
                log.echo_level = LEVEL_WORDS[value:lower()] or log.echo_level
            elseif key == "RateLimitIntervalSec" then
                ok = n ~= nil and n >= 0
                log.rate_interval = ok and n * 1000 or log.rate_interval
            elseif key == "RateLimitBurst" then
                ok = n ~= nil and n >= 0
                log.rate_burst = ok and math.floor(n) or log.rate_burst
            elseif key == "RingLines" then
                ok = n ~= nil and n >= 10
                if ok then
                    log.setRingSize(math.floor(n))
                end
            else
                ok = nil -- journald has many more settings; others are ignored
            end
            if ok == false then
                bad[#bad + 1] = line
            end
        end
    end
    return bad
end

-- Appends text to a log file; true, or false and why. Never raises.
local function append(name, text)
    local file
    local ok, err = pcall(function()
        file = filesystem.open(path(name), "ab")
        if not file then
            error("could not open it", 0)
        end
        file:write(text)
    end)
    if file then
        pcall(file.close, file)
    end
    if ok then
        return true
    end
    return false, raw_tostring(err)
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
    pcall(function()
        if not filesystem.exists(log.dir) then
            filesystem.createDir(log.dir)
        end
    end)
    local okConf, bad = pcall(log.configure)
    bad = okConf and bad or {"(could not read it: " .. raw_tostring(bad) .. ")"}
    local okRotate, rotateErr = pcall(rotate)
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
    if not okRotate then
        log.warn("log", "Could not start a new log file: ", raw_tostring(rotateErr))
    end
    for _, line in ipairs(bad) do
        log.warn("log", "Ignored a setting in ", log.conf, ": ", line)
    end
    for _, line in ipairs(pending) do
        insert(log.buffer, line)
    end
end

--- Starts a new log file now (journalctl --rotate).
function log.rotate()
    log.flush()
    rotate()
    log.info("log", "---- new file; earlier lines are in ", log.previous, " ----")
    log.flush()
end

--- The log files kept, newest first: {name, path, size}.
function log.files()
    local list = {}
    if not log.file then
        return list
    end
    for n = 0, math.max(1, log.max_files) - 1 do
        local name = n == 0 and log.file or (log.file .. "." .. n)
        local full = path(name)
        if filesystem.exists(full) then
            local size = 0
            local ok, file = pcall(filesystem.open, full, "rb")
            if ok and file then
                local okSeek, at = pcall(function()
                    return file:seek("end", 0)
                end)
                if okSeek and type(at) == "number" then
                    size = at
                else
                    while true do
                        local chunk = file:read(4096)
                        if chunk == nil then
                            break
                        end
                        size = size + #chunk
                    end
                end
                file:close()
            end
            list[#list + 1] = {name = name, path = full, size = size}
        end
    end
    return list
end

--- Writes buffered lines to the log file.
function log.flush()
    -- Sources muted by the rate limit whose time is up say how much was lost.
    local now = computer and computer.millis and computer.millis() or 0
    local over = {}
    for source, rate in pairs(rates) do
        if now - rate.start >= log.rate_interval then
            over[#over + 1] = {source, rate.muted}
        end
    end
    for _, o in ipairs(over) do
        rates[o[1]] = nil
        if o[2] > 0 then
            log.write("WARN", "log", "Suppressed ", o[2], " messages from ", o[1])
        end
    end
    if #log.buffer == 0 then
        return
    end
    if not log.started then
        log.start()
    end
    -- While writes fail, try again only now and then (each failure can cost
    -- the game a slow stack trace); errors still try at once.
    if log.write_error and now - (log.write_tried_at or 0) < log.retry_ms and
        not log.buffer[#log.buffer]:find("^%[[ %d.]+%] ERROR") then
        if #log.buffer >= log.max_buffer * 4 then
            -- Keep memory bounded: fold the oldest into the unwritten text.
            local text = concat(log.buffer, "\n") .. "\n"
            log.buffer = {}
            log.unwritten = ((log.unwritten or "") .. text):sub(-log.max_unwritten)
        end
        return
    end
    local text = concat(log.buffer, "\n") .. "\n"
    log.buffer = {}
    if log.unwritten then
        text = log.unwritten .. text
    end
    local ok, err = append(log.file, text)
    if not ok then
        -- Keep it for the next flush, the newest lines first.
        if #text > log.max_unwritten then
            local cut = text:find("\n", #text - log.max_unwritten, true)
            text = cut and text:sub(cut + 1) or text:sub(-log.max_unwritten)
        end
        log.unwritten = text
        log.write_tried_at = now
        if not log.write_error then
            log.write_error, log.write_failed_at = err, now
            console_print("log: could not write " .. path(log.file) .. ": " .. err ..
                              " (lines are kept and written once it works)")
        end
        return
    end
    if log.write_error then
        local note = ("[%9.3f] %-5s %s: %s\n"):format(now / 1000, "WARN", "log",
            "Could not write this file for " .. ("%.1f"):format((now - log.write_failed_at) / 1000) ..
                " s (" .. log.write_error .. "); the lines above were kept until it could")
        append(log.file, note)
        text = text .. note
        log.write_error, log.write_failed_at, log.write_tried_at = nil, nil, nil
    end
    log.unwritten = nil
    log.size = log.size + #text
    if log.size >= log.max_file_size then
        pcall(rotate)
        local ms = computer and computer.millis and computer.millis() or 0
        local note = ("[%9.3f] %-5s %s: %s\n"):format(ms / 1000, "INFO", "log",
            "---- file full (" .. math.floor(log.max_file_size / 1024) .. "K); earlier lines are in " ..
            log.previous .. " ----")
        append(log.file, note)
        log.size = #note
    end
end

--- Writes a line at the given level. Extra arguments are joined with tostring.
---@param level string DEBUG, INFO, WARN or ERROR
---@param source string who is logging, e.g. "shell" or "process:shell"
---@vararg any
function log.write(level, source, ...)
    local rank = log.levels[level] or 0
    local ms = computer and computer.millis and computer.millis() or 0
    source = tostring(source)
    -- Rate limit (not errors): too many lines from one source are dropped
    -- until its time is up, then a "Suppressed N messages" line says so.
    if level ~= "ERROR" and log.rate_burst > 0 and log.rate_interval > 0 then
        local rate = rates[source]
        if not rate or ms - rate.start >= log.rate_interval then
            if rate and rate.muted > 0 then
                rates[source] = nil
                log.write("WARN", "log", "Suppressed ", rate.muted, " messages from ", source)
            end
            rate = {start = ms, count = 0, muted = 0}
            rates[source] = rate
        end
        rate.count = rate.count + 1
        if rate.count > log.rate_burst then
            rate.muted = rate.muted + 1
            return
        end
    end
    local store = rank >= log.level
    local echo = log.echo and level ~= "PRINT" and rank >= log.echo_level
    if not store and not echo and level == "PRINT" then
        return
    end
    local parts = {}
    for i = 1, select("#", ...) do
        parts[i] = tostring((select(i, ...)))
    end
    local text = concat(parts)
    local line = ("[%9.3f] %-5s %s: %s"):format(ms / 1000, level, source, text)
    if store then
        insert(log.buffer, line)
    end
    if level ~= "PRINT" then
        -- Into the circle: overwrite the oldest slot once it is full.
        local entry = {ms = ms, level = level, source = source, text = text}
        if ring_count < log.max_ring then
            ring_count = ring_count + 1
            ring[(ring_first + ring_count - 2) % log.max_ring + 1] = entry
        else
            ring[ring_first] = entry
            ring_first = ring_first % log.max_ring + 1
        end
    end
    if echo then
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
    -- While booting, the screen shows them as they come (lib/bootscreen.lua).
    if log.onStatus then
        pcall(log.onStatus)
    end
end

--- The lines in the ring buffer, oldest first: {ms, level, source, text} (named fields).
function log.ring()
    local list = {}
    for i = 1, ring_count do
        list[i] = ring[(ring_first + i - 2) % log.max_ring + 1]
    end
    return list
end

--- Empties the ring buffer. The log file keeps everything.
function log.clearRing()
    ring, ring_first, ring_count = {}, 1, 0
end

--- Changes how many lines the ring buffer keeps (the newest stay).
function log.setRingSize(n)
    local list = log.ring()
    local first = math.max(1, #list - n + 1)
    log.max_ring = n
    log.clearRing()
    for i = first, #list do
        ring_count = ring_count + 1
        ring[ring_count] = list[i]
    end
end

--- Removes and returns the queued status lines, oldest first.
function log.takeStatuses()
    local taken = log.statuses
    log.statuses = {}
    return taken
end

return log
