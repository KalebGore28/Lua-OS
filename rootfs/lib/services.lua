-- lib/services.lua
-- The service manager: background programs that start at boot, like systemd.
--
-- A service is a unit file, NAME.service, in /etc/systemd/system (your own;
-- these win) or /lib/systemd/system (shipped with Lua-OS):
--
--   [Unit]
--   Description=Listen for messages on port 4000
--
--   [Service]
--   ExecStart=ping -i 5 host     any Lua-OS command line, or a script
--                                (ExecStart=/root/pump.sh, or sh -c '...')
--   Restart=on-failure           no (default), on-failure or always
--   RestartSec=1                 seconds to wait before restarting
--   WorkingDirectory=/root       default /
--
--   [Install]
--   WantedBy=multi-user.target
--
-- "systemctl enable NAME" writes /etc/systemd/system/multi-user.target.wants/
-- NAME.service (systemd makes a symlink; FicsIt-Networks has none), and
-- enabled services start at boot.
--
-- The command runs as it would in the shell, with no terminal: what it
-- prints goes to the journal (journalctl -u NAME, and the log), readLine()
-- gets end of input, and stopping it works like Ctrl+C: tick() and sleep()
-- return false, and it has STOP_TIMEOUT_MS to finish before it is killed.
-- Sockets a service leaves open are closed when it ends.
local log = require("log")
local files = require("files")
local processLib = require("process")

local services = {
    UNIT_DIRS = {"/etc/systemd/system", "/lib/systemd/system"},
    WANTS_DIR = "/etc/systemd/system/multi-user.target.wants",
    JOURNAL_LINES = 200, -- kept in memory per service
    STOP_TIMEOUT_MS = 5000, -- like systemd's TimeoutStopSec, shortened
    START_LIMIT = 5, -- starts allowed within START_WINDOW_MS (StartLimitBurst)
    START_WINDOW_MS = 10000,
    units = {} -- loaded units by name ("x.service")
}

local insert, remove, concat = table.insert, table.remove, table.concat
local millis = computer.millis

--- "x" -> "x.service". Nil if it can't be a unit name.
function services.unitName(name)
    if type(name) ~= "string" then
        return nil
    end
    if not name:find("%.") then
        name = name .. ".service"
    end
    if not name:match("^[%w_@%-%.]+%.service$") then
        return nil
    end
    return name
end

--- Where a unit's file is, or nil.
function services.findFile(name)
    for _, dir in ipairs(services.UNIT_DIRS) do
        local path = dir .. "/" .. name
        if filesystem.isFile(path) then
            return path
        end
    end
    return nil
end

--- Every unit file name, sorted.
function services.unitFiles()
    local seen, list = {}, {}
    for _, dir in ipairs(services.UNIT_DIRS) do
        for _, name in ipairs(files.list(dir)) do
            if name:match("%.service$") and not seen[name] and filesystem.isFile(dir .. "/" .. name) then
                seen[name] = true
                insert(list, name)
            end
        end
    end
    table.sort(list)
    return list
end

--- Parses an INI-style unit file: {Section = {Key = value}}.
local function parse(text)
    local sections, current = {}, nil
    for line in (text .. "\n"):gmatch("(.-)\r?\n") do
        line = line:match("^%s*(.-)%s*$")
        local section = line:match("^%[(.+)%]$")
        if section then
            current = {}
            sections[section] = current
        elseif current and line ~= "" and not line:match("^[#;]") then
            local key, value = line:match("^([%w]+)%s*=%s*(.*)$")
            if key then
                current[key] = value
            end
        end
    end
    return sections
end

--- Splits a command line into words: quotes and backslashes like the shell.
local function splitWords(line)
    local words, word, quote, i, any = {}, {}, nil, 1, false
    while i <= #line do
        local c = line:sub(i, i)
        if quote then
            if c == quote then
                quote = nil
            elseif c == "\\" and quote == '"' and i < #line then
                i = i + 1
                insert(word, line:sub(i, i))
            else
                insert(word, c)
            end
        elseif c == '"' or c == "'" then
            quote, any = c, true
        elseif c == "\\" and i < #line then
            i = i + 1
            insert(word, line:sub(i, i))
            any = true
        elseif c:match("%s") then
            if any or #word > 0 then
                insert(words, concat(word))
            end
            word, any = {}, false
        else
            insert(word, c)
        end
        i = i + 1
    end
    if any or #word > 0 then
        insert(words, concat(word))
    end
    return words
end

--- Makes a path absolute and removes "." and "..".
local function normalize(path, cwd)
    if path:sub(1, 1) ~= "/" then
        path = (cwd or "/") .. "/" .. path
    end
    local parts = {}
    for part in path:gmatch("[^/]+") do
        if part == ".." then
            remove(parts)
        elseif part ~= "." then
            insert(parts, part)
        end
    end
    return "/" .. concat(parts, "/")
end

--- Loads (or re-reads) a unit's file. Its running state is kept.
---@return table|nil unit, string|nil error
function services.load(self, name)
    name = services.unitName(name)
    if not name then
        return nil, "Invalid unit name"
    end
    local path = services.findFile(name)
    if not path then
        return nil, "Unit " .. name .. " not found."
    end
    local text = files.read(path)
    if not text then
        return nil, "Unit " .. name .. " could not be read."
    end
    local config = parse(text)
    local unit = self.units[name] or {
        name = name,
        state = "inactive", -- active, inactive, failed, activating, deactivating
        sub = "dead", -- running, dead, failed, auto-restart, stop-sigterm
        journal = {},
        starts = {}
    }
    local section = config.Service or {}
    unit.path = path
    unit.description = (config.Unit or {}).Description or name
    unit.exec = section.ExecStart
    unit.restart = (section.Restart or "no"):lower()
    unit.restart_ms = (tonumber(section.RestartSec) or 0.1) * 1000
    unit.workdir = section.WorkingDirectory or "/"
    unit.wanted_by = (config.Install or {}).WantedBy
    self.units[name] = unit
    return unit
end

--- Adds a line to a service's journal (and the log).
function services.journal(self, unit, text)
    for line in (tostring(text) .. "\n"):gmatch("(.-)\n") do
        insert(unit.journal, {ms = millis(), pid = unit.pid, text = line})
        if #unit.journal > self.JOURNAL_LINES then
            remove(unit.journal, 1)
        end
        log.info(unit.name:gsub("%.service$", ""), line)
    end
end

--- What a service's command gets as `shell`: like the shell's, without a
--- terminal.
local function serviceApi(self, unit)
    local api = {
        colors = setmetatable({}, {
            __index = function()
                return 0
            end
        }),
        env = {HOME = "/root", PATH = "/bin", USER = "root", PWD = unit.workdir, SERVICE = unit.name},
        cwd = unit.workdir,
        width = 80
    }
    function api.print(...)
        local parts = {}
        for i = 1, select("#", ...) do
            parts[i] = log.str((select(i, ...)))
        end
        self:journal(unit, concat(parts, " "))
    end
    function api.printSpans(spans)
        local parts = {}
        for i, span in ipairs(spans) do
            parts[i] = span[1]
        end
        self:journal(unit, concat(parts))
    end
    function api.isatty()
        return false
    end
    api.eprint = api.print -- errors go to the journal too
    function api.resolve(path)
        return normalize(path, api.cwd)
    end
    function api.setCwd(path)
        local full = normalize(path, api.cwd)
        if not filesystem.isDir(full) then
            return false, "No such directory"
        end
        api.cwd, api.env.PWD = full, full
        return true
    end
    function api.tick()
        coroutine.yield()
        return not (unit.stopping or unit.signaled)
    end
    --- True once it should stop (without waiting, unlike tick()).
    function api.stopped()
        return (unit.stopping or unit.signaled ~= nil) == true
    end
    api.pid = unit.pid
    -- A sleeping service isn't resumed until it is due (services.tick), so
    -- one that sleeps most of the time costs next to nothing; stopping or
    -- signalling it wakes it at once.
    function api.sleep(seconds)
        local deadline = millis() + seconds * 1000
        unit.wakeAt = deadline
        while millis() < deadline do
            if not api.tick() then
                unit.wakeAt = nil
                return false
            end
        end
        unit.wakeAt = nil
        return true
    end
    function api.readLine()
        return nil, true -- stdin is /dev/null
    end
    function api.fullscreen()
        error("no terminal (it runs as a service)", 0)
    end
    api.readEvent = api.fullscreen
    function api.eventsWaiting()
        return 0
    end
    function api.exitFullscreen()
    end
    return api
end

--- Where a command's file is, or nil.
local function findCommand(word, cwd)
    if word:find("/") then
        local path = normalize(word, cwd)
        if filesystem.isFile(path) then
            return path
        elseif filesystem.isFile(path .. ".lua") then
            return path .. ".lua"
        end
        return nil
    end
    local path = "/bin/" .. word .. ".lua"
    if filesystem.isFile(path) then
        return path
    end
    path = "/bin/" .. word -- a script in /bin
    return filesystem.isFile(path) and path or nil
end

local finish -- forward

--- Starts the service's process now. Returns true, or false and why.
local function spawn(self, unit)
    if not unit.exec or unit.exec == "" then
        return false, "Service has no ExecStart= setting."
    end
    local words = splitWords(unit.exec)
    local path = words[1] and findCommand(words[1], unit.workdir)
    if not path then
        return false, "Failed to locate executable " .. tostring(words[1])
    end
    local args = {table.unpack(words, 2)}
    unit.pid = processLib:newPid()
    unit.command = words[1]:match("([^/]+)$"):gsub("%.lua$", "")
    unit.proc = {name = unit.name, pid = unit.pid, job = unit}
    unit.signaled, unit.paused = nil, false
    unit.entry = processLib.register({
        pid = unit.pid,
        ppid = 1,
        comm = unit.command,
        args = unit.exec,
        state = function()
            if unit.paused then
                return "Ts"
            end
            return (processLib.running() == unit.entry and "R" or "S") .. "s"
        end,
        signal = function(name)
            return self:signal(unit, name)
        end
    })
    unit.started_ms, unit.ended_ms = millis(), nil
    unit.stopping, unit.stop_deadline, unit.restart_at = false, nil, nil
    unit.exit_status, unit.result = nil, nil
    unit.state, unit.sub = "active", "running"
    local api = serviceApi(self, unit)
    unit.co = coroutine.create(function()
        if not path:match("%.lua$") then
            -- A script (ExecStart=/root/pump.sh): run it with sh.
            return require("sh/exec").shCommand({path, table.unpack(args)}, api)
        end
        local cmd = filesystem.doFile(path)
        if type(cmd) == "table" and cmd.execute then
            return cmd:execute(args, api)
        elseif type(cmd) == "function" then
            return cmd(args, api)
        end
        error(path .. " doesn't return a command")
    end)
    return true
end

--- Starts a service. Returns true, or false and why.
function services.start(self, name)
    local unit, err = self:load(name)
    if not unit then
        return false, err
    end
    if unit.co then
        return true -- already running
    end
    -- Too many starts in a row: give up, like systemd's start limit.
    local now = millis()
    while unit.starts[1] and now - unit.starts[1] > self.START_WINDOW_MS do
        remove(unit.starts, 1)
    end
    if #unit.starts >= self.START_LIMIT then
        unit.state, unit.sub, unit.result = "failed", "failed", "start-limit-hit"
        unit.restart_at = nil
        self:journal(unit, "Start request repeated too quickly.")
        self:journal(unit, "Failed with result 'start-limit-hit'.")
        return false, "Start request repeated too quickly."
    end
    insert(unit.starts, now)
    local ok, why = spawn(self, unit)
    if not ok then
        unit.state, unit.sub, unit.result = "failed", "failed", "resources"
        self:journal(unit, why)
        self:journal(unit, "Failed to start " .. unit.description .. ".")
        return false, why
    end
    self:journal(unit, "Started " .. unit.description .. ".")
    return true
end

--- Asks a service to stop (its tick() returns false). It is killed if it
--- hasn't ended after STOP_TIMEOUT_MS.
function services.stop(self, name)
    local unit = self.units[services.unitName(name) or ""]
    if not unit then
        local loaded, err = self:load(name)
        if not loaded then
            return false, err
        end
        return true
    end
    unit.restart_at = nil
    if unit.state == "failed" or unit.state == "activating" then
        unit.state, unit.sub = "inactive", "dead"
    end
    if unit.co and not unit.stopping then
        unit.paused = false -- systemd sends SIGCONT with SIGTERM too
        unit.stopping, unit.stop_deadline = true, millis() + self.STOP_TIMEOUT_MS
        unit.state, unit.sub = "deactivating", "stop-sigterm"
        self:journal(unit, "Stopping " .. unit.description .. "...")
    end
    return true
end

--- kill PID for a service's process. TERM, INT and HUP make its tick()
--- return false; KILL ends it at once; STOP and CONT pause and continue
--- it. Ended by a signal, it counts as failed, so Restart=on-failure
--- starts it again, as with systemd.
function services.signal(self, unit, name)
    if not unit.co then
        return false, "No such process"
    end
    if name == "STOP" then
        unit.paused = true
    elseif name == "CONT" then
        unit.paused = false
    elseif name == "KILL" then
        unit.signaled = "KILL"
        finish(self, unit, true, 137)
    else
        unit.signaled = name
        unit.paused = false
    end
    return true
end

--- True while a service is stopping.
function services.stopping(self, name)
    local unit = self.units[services.unitName(name) or ""]
    return unit ~= nil and unit.stopping == true and unit.co ~= nil
end

--- The process ended: record how, and restart it if Restart= says so.
finish = function(self, unit, ok, result)
    unit.co, unit.ended_ms = nil, millis()
    processLib.unregister(unit.pid)
    pcall(function()
        require("socket"):closeOwnedBy(unit)
    end)
    local status = 0
    if not ok then
        self:journal(unit, tostring(result))
        status = 1
    elseif not unit.stopping then
        status = tonumber(result) or 0
    end
    unit.exit_status = status
    local stopped = unit.stopping
    unit.stopping, unit.stop_deadline = false, nil
    if stopped then
        unit.state, unit.sub, unit.result = "inactive", "dead", "success"
        self:journal(unit, "Stopped " .. unit.description .. ".")
        return
    end
    local signaled = unit.signaled
    unit.signaled = nil
    local failed = status ~= 0 or signaled ~= nil
    if signaled then
        -- Ended by kill: systemd counts that as a failure.
        local number = ({HUP = 1, INT = 2, KILL = 9, TERM = 15})[signaled] or 15
        unit.exit_status = 128 + number
        unit.state, unit.sub, unit.result = "failed", "failed", "signal"
        self:journal(unit, ("Main process exited, code=killed, status=%d/%s"):format(number, signaled))
        self:journal(unit, "Failed with result 'signal'.")
    elseif failed then
        unit.state, unit.sub, unit.result = "failed", "failed", "exit-code"
        self:journal(unit, "Main process exited, status=" .. status .. "/FAILURE")
        self:journal(unit, "Failed with result 'exit-code'.")
    else
        unit.state, unit.sub, unit.result = "inactive", "dead", "success"
        self:journal(unit, "Deactivated successfully.")
    end
    if unit.restart == "always" or (unit.restart == "on-failure" and failed) then
        unit.state, unit.sub = "activating", "auto-restart"
        unit.restart_at = millis() + unit.restart_ms
    end
end

--- Main loop: runs every service once, carries out restarts and kills
--- services that don't stop in time.
function services.tick(self)
    local now = millis()
    for _, unit in pairs(self.units) do
        if unit.restart_at and now >= unit.restart_at then
            unit.restart_at = nil
            self:journal(unit, "Scheduled restart job, restart counter is at " .. #unit.starts .. ".")
            self:start(unit.name)
        end
        local asleep = unit.wakeAt and now < unit.wakeAt and not unit.stopping and not unit.signaled
        if unit.co and not unit.paused and not asleep then
            local before = processLib.current
            processLib.current = unit.proc
            processLib.enter(unit.entry)
            local ok, result = coroutine.resume(unit.co)
            processLib.leave()
            processLib.current = before
            if coroutine.status(unit.co) == "dead" then
                finish(self, unit, ok, result)
            elseif unit.stopping and millis() >= unit.stop_deadline then
                self:journal(unit, "State 'stop-sigterm' timed out. Killing.")
                finish(self, unit, true, 137)
            end
        end
    end
end

--- True if a service starts at boot.
function services.isEnabled(name)
    name = services.unitName(name)
    return name ~= nil and filesystem.isFile(services.WANTS_DIR .. "/" .. name)
end

--- Makes a service start at boot. Returns true, or false and why.
function services.enable(self, name)
    local unit, err = self:load(name)
    if not unit then
        return false, err
    end
    local path = ""
    for part in services.WANTS_DIR:gmatch("[^/]+") do
        path = path .. "/" .. part
        if not filesystem.isDir(path) and not files.mkdir(path) then
            return false, "Could not create " .. path
        end
    end
    local target = services.WANTS_DIR .. "/" .. unit.name
    local ok, f = pcall(filesystem.open, target, "wb")
    if not ok or not f then
        return false, "Could not write " .. target
    end
    f:write(unit.path .. "\n")
    f:close()
    return true, target, unit.path
end

--- Stops a service starting at boot. Returns true, or false and why.
function services.disable(self, name)
    name = services.unitName(name)
    if not name or not services.findFile(name) then
        return false, "Unit " .. tostring(name) .. " not found."
    end
    local target = services.WANTS_DIR .. "/" .. name
    if filesystem.isFile(target) then
        pcall(filesystem.remove, target, false)
        return true, target
    end
    return true
end

-- Presets (like systemd's): /lib/systemd/system-preset/*.preset list
-- services Lua-OS turns on by itself, "enable NAME.service" a line. Each is
-- enabled once per computer; PRESETS_DONE remembers which, so a service
-- disabled afterwards stays off.
services.PRESET_DIR = "/lib/systemd/system-preset"
services.PRESETS_DONE = "/var/lib/luaos/presets-applied"

--- A file's lines, without line endings. Any "\r" before "\n" is dropped:
--- builds before 64 wrote PRESETS_DONE in text mode, which FIN (on Windows)
--- turns into "\r\n", one more "\r" each time it was rewritten.
local function readLines(path)
    local lines = {}
    for line in ((files.read(path) or "") .. "\n"):gmatch("(.-)\r*\n") do
        insert(lines, line)
    end
    return lines
end

--- Enables the presets this computer hasn't had yet. Returns the names.
function services.applyPresets(self)
    local done, names = {}, {}
    for _, line in ipairs(readLines(services.PRESETS_DONE)) do
        if line ~= "" then
            done[line] = true
        end
    end
    local files_ = files.list(services.PRESET_DIR)
    table.sort(files_)
    for _, file in ipairs(files_) do
        if file:match("%.preset$") then
            for _, line in ipairs(readLines(services.PRESET_DIR .. "/" .. file)) do
                local name = line:match("^%s*enable%s+(%S+)")
                name = name and services.unitName(name)
                if name and not done[name] then
                    done[name] = true
                    insert(names, name)
                    if not services.isEnabled(name) then
                        local ok, err = self:enable(name)
                        if ok then
                            log.info("systemd", "Enabled ", name, " (a preset)")
                        else
                            log.warn("systemd", "Could not enable ", name, " (a preset): ", err)
                        end
                    end
                end
            end
        end
    end
    if #names > 0 then
        local all = {}
        for name in pairs(done) do
            insert(all, name)
        end
        table.sort(all)
        local dir = ""
        for part in services.PRESETS_DONE:match("^(.*)/[^/]+$"):gmatch("[^/]+") do
            dir = dir .. "/" .. part
            if not filesystem.isDir(dir) then
                files.mkdir(dir)
            end
        end
        -- Binary mode: text mode would write "\r\n" (see readLines).
        local ok, f = pcall(filesystem.open, services.PRESETS_DONE, "wb")
        if ok and f then
            f:write(concat(all, "\n") .. "\n")
            f:close()
        end
    end
    return names
end

--- Boot: starts every enabled service, showing systemd's status lines.
function services.startEnabled(self)
    pcall(self.applyPresets, self)
    for _, name in ipairs(files.list(services.WANTS_DIR)) do
        if name:match("%.service$") then
            local ok, err = self:start(name)
            local unit = self.units[name]
            local description = unit and unit.description or name
            if ok then
                log.status("OK", "systemd", "Started ", description, ".")
            else
                log.status("FAILED", "systemd", "Failed to start ", description, ": ", err)
            end
        end
    end
end

--- Shutdown: ends every service at once.
function services.stopAll(self)
    for _, unit in pairs(self.units) do
        unit.restart_at = nil
        if unit.co then
            unit.stopping = true
            finish(self, unit, true, 0)
            log.status("OK", "systemd", "Stopped ", unit.description, ".")
        end
    end
end

return services
