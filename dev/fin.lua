-- dev/fin.lua
-- A small stand-in for the FicsIt-Networks (FIN) runtime, so Lua-OS can boot
-- and be tested on a normal desktop Lua 5.4 instead of inside Satisfactory.
--
-- It installs the globals FIN provides (computer, event, filesystem,
-- findClass) and maps the virtual FIN filesystem onto folders on disk:
--
--   /dev/<ROOT_UUID>  ->  <repo>/dev/.sim/drive     (mounted at /root by the EEPROM)
--   /root/Lua-OS      ->  <repo>                    (so the sim runs your working copy)
--
-- Only the parts of the API that Lua-OS uses are emulated. If the OS starts
-- calling something new, add it here; an unknown call fails loudly on purpose.
--
-- Needs a POSIX shell for directory listing (Linux, macOS, WSL or the devcontainer).

local fin = {}

-- Keep the host's libraries: boot/globals.lua replaces _G.os with a tiny table.
local host = { os = os, io = io, print = print }
fin.host = host

local SEP = package.config:sub(1, 1)

-- The OS's thread lib swaps coroutine.yield for a wrapper, so keep the real one.
local host_yield = coroutine.yield
local HALT = setmetatable({}, { __tostring = function() return "sim halt" end })

local function shell_quote(s)
    return "'" .. s:gsub("'", "'\\''") .. "'"
end

-- Directory containing this file, then its parent (the repo root).
local this_dir = (debug.getinfo(1, "S").source:sub(2):match("^(.*)[/\\]") or ".")
fin.repo_dir = this_dir .. SEP .. ".."
fin.sim_dir = this_dir .. SEP .. ".sim"

fin.ROOT_UUID = "SIMROOT0000000000000000000000000"

---------------------------------------------------------------------------
-- Host filesystem helpers
---------------------------------------------------------------------------
local function host_exists(p)
    local f = host.io.open(p, "r")
    if f then f:close() return true end
    return host.os.execute("test -e " .. shell_quote(p)) == true
end

local function host_isdir(p)
    return host.os.execute("test -d " .. shell_quote(p)) == true
end

local function host_mkdir(p)
    return host.os.execute("mkdir -p " .. shell_quote(p)) == true
end

local function host_list(p)
    local out = {}
    local pipe = host.io.popen("ls -A " .. shell_quote(p) .. " 2>/dev/null")
    if pipe then
        for name in pipe:lines() do out[#out + 1] = name end
        pipe:close()
    end
    return out
end

---------------------------------------------------------------------------
-- Virtual path -> host path
---------------------------------------------------------------------------
-- Longest-prefix mount table: virtual mountpoint -> host directory.
local mounts = {}
-- Virtual devices under /dev: uuid -> host directory.
local devices = {}

local function normalize(p)
    local parts = {}
    for part in tostring(p):gmatch("[^/\\]+") do
        if part == ".." then
            parts[#parts] = nil
        elseif part ~= "." then
            parts[#parts + 1] = part
        end
    end
    return "/" .. table.concat(parts, "/")
end

local function resolve(vpath)
    vpath = normalize(vpath)
    local best, best_len = nil, -1
    for mp, hdir in pairs(mounts) do
        if (vpath == mp or vpath:sub(1, #mp + 1) == mp .. "/" or mp == "/") and #mp > best_len then
            best, best_len = mp, #mp
        end
    end
    if not best then return nil end
    local rest = vpath:sub(#best + 1)
    return mounts[best] .. rest
end
fin.resolve = resolve

--- Maps a virtual path straight onto a host directory (sim-only helper).
function fin.map(vpath, host_dir)
    mounts[normalize(vpath)] = host_dir
end

--- Adds a fake drive that shows up in /dev.
function fin.addDrive(uuid, host_dir)
    host_mkdir(host_dir)
    devices[uuid] = host_dir
end

---------------------------------------------------------------------------
-- Fake components
---------------------------------------------------------------------------
local hash_counter = 0
local function new_component(type_name, props)
    hash_counter = hash_counter + 1
    local c = props or {}
    c.hash = c.hash or ("SIM" .. hash_counter)
    c.nick = c.nick or ""
    c.internalName = c.internalName or (type_name .. "_" .. hash_counter)
    local t = { name = type_name }
    function c.getType() return t end
    return c
end
fin.new_component = new_component

-- A text buffer like FIN's GPU buffer, minus colours being rendered anywhere.
local function new_buffer(w, h)
    local buf = { w = w or 120, h = h or 30, chars = {} }
    function buf:getSize() return self.w, self.h end
    function buf:setSize(nw, nh) self.w, self.h = nw, nh end
    -- In-game, calling these with missing arguments crashes the whole game
    -- (an engine assert), so the sim fails loudly instead.
    function buf:setText(x, y, text, ...)
        if select("#", ...) < 2 then error("setText needs 5 arguments (x, y, text, fore, back)", 2) end
        local row = self.chars[y] or {}
        for i = 1, #text do row[x + i - 1] = text:sub(i, i) end
        self.chars[y] = row
    end
    function buf:fill(x, y, fw, fh, ch, ...)
        if select("#", ...) < 2 then error("fill needs 7 arguments (x, y, w, h, char, fore, back)", 2) end
        ch =(ch == nil or ch == "") and " " or ch:sub(1, 1)
        for yy = y, y + fh - 1 do
            local row = self.chars[yy] or {}
            for xx = x, x + fw - 1 do row[xx] = ch end
            self.chars[yy] = row
        end
    end
    --- Sim-only: the buffer as plain text lines.
    function buf:lines()
        local out = {}
        for y = 0, self.h - 1 do
            local row, line = self.chars[y] or {}, {}
            for x = 0, self.w - 1 do line[#line + 1] = row[x] or " " end
            out[#out + 1] = (table.concat(line):gsub("%s+$", ""))
        end
        return out
    end
    return buf
end

local function new_gpu()
    local gpu = new_component("GPU_T1_C")
    gpu.buffer = new_buffer(120, 30)
    gpu.flushes = 0
    function gpu:bindScreen(screen) self.screen = screen end
    function gpu:getBuffer() return self.buffer end
    function gpu:setBuffer(b) self.buffer = b end
    function gpu:flush()
        self.flushes = self.flushes + 1
        self.last_frame = self.buffer:lines()
    end
    return gpu
end

---------------------------------------------------------------------------
-- Installing the globals
---------------------------------------------------------------------------
--- Installs FIN globals into _G.
---@param opts table|nil { gpu = bool, max_ticks = number, eeprom = string }
function fin.install(opts)
    opts = opts or {}
    -- Virtual clock in ms. It only moves when event.pull waits, so runs are
    -- repeatable and a timed loop doesn't spin through the tick limit.
    fin.now = 0

    -- Hardware visible over PCI, keyed by class name.
    local pci = { FINComputerGPU = {}, FINComputerScreen = {}, NetworkCard = {}, FINInternetCard = {} }
    if opts.gpu ~= false then
        fin.gpu = new_gpu()
        pci.FINComputerGPU[1] = fin.gpu
        pci.FINComputerScreen[1] = new_component("Screen_C")
    end
    fin.pci = pci

    -- Event queue that tests can push into.
    local queue = {}
    fin.events = queue
    fin.ticks = 0
    fin.max_ticks = opts.max_ticks

    local case = new_component("ComputerCase_C", { nick = "Lua_PC (sim)" })

    -- Like newer FIN: no findClass, classes are looked up in `classes`.
    _G.classes = setmetatable({}, { __index = function(_, name) return name end })

    _G.computer = {
        millis = function() return fin.now end,
        beep = function() end,
        panic = function(msg) error("[computer.panic] " .. tostring(msg), 0) end,
        getEEPROM = function() return fin.eeprom end,
        setEEPROM = function(code) fin.eeprom = code end,
        getInstance = function() return case end,
        getPCIDevices = function(class)
            local list = {}
            for i, c in ipairs(pci[class] or {}) do list[i] = c end
            return list
        end,
    }

    _G.event = {
        listen = function() end,
        ignore = function() end,
        ignoreAll = function() end,
        clear = function() for i = #queue, 1, -1 do queue[i] = nil end end,
        pull = function(timeout)
            fin.ticks = fin.ticks + 1
            if fin.max_ticks and fin.ticks > fin.max_ticks then
                -- Park the whole boot coroutine; fin.boot() then just returns.
                host_yield(HALT)
            end
            local e = table.remove(queue, 1)
            if e then return table.unpack(e) end
            -- Nothing queued: wait out the whole timeout.
            fin.now = fin.now + math.floor((timeout or 0) * 1000)
            return nil
        end,
    }

    local fs = {}
    _G.filesystem = fs

    function fs.initFileSystem(path)
        if normalize(path) ~= "/dev" then return false end
        return true
    end

    function fs.mount(device, mountpoint)
        -- Only "/dev/<uuid>" is accepted, so a missing slash shows up here first.
        local uuid = tostring(device):match("^/dev/([^/]+)/?$")
        local hdir = uuid and devices[uuid]
        if not hdir then error("mount: no such device '" .. tostring(device) .. "'", 2) end
        mounts[normalize(mountpoint)] = hdir
        return true
    end

    function fs.unmount(mountpoint)
        local mp = normalize(mountpoint)
        if not mounts[mp] then return false end
        mounts[mp] = nil
        return true
    end

    function fs.path(...)
        return normalize(table.concat({ ... }, "/"))
    end

    function fs.children(vpath)
        if normalize(vpath) == "/dev" then
            local list = {}
            for uuid in pairs(devices) do list[#list + 1] = uuid end
            table.sort(list)
            return list
        end
        local h = resolve(vpath)
        return h and host_list(h) or {}
    end

    function fs.exists(vpath)
        if normalize(vpath) == "/dev" then return true end
        local h = resolve(vpath)
        return h ~= nil and host_exists(h)
    end

    function fs.isDir(vpath)
        if normalize(vpath) == "/dev" then return true end
        local h = resolve(vpath)
        return h ~= nil and host_isdir(h)
    end

    function fs.isFile(vpath)
        local h = resolve(vpath)
        return h ~= nil and host_exists(h) and not host_isdir(h)
    end

    function fs.createDir(vpath)
        local h = resolve(vpath)
        return h ~= nil and host_mkdir(h)
    end

    function fs.remove(vpath)
        local h = resolve(vpath)
        if not h then return false end
        return host.os.remove(h) ~= nil
    end

    function fs.rename(vpath, new_name)
        local h = resolve(vpath)
        if not h then return false end
        local dir = h:match("^(.*)/[^/]*$") or "."
        return host.os.rename(h, dir .. "/" .. new_name) ~= nil
    end

    function fs.loadFile(vpath)
        local h = resolve(vpath)
        if not h then error("loadFile: no mount for '" .. tostring(vpath) .. "'", 2) end
        -- Chunk name keeps the virtual path, so tracebacks match the game.
        local f = assert(host.io.open(h, "rb"))
        local src = f:read("a")
        f:close()
        return assert(load(src, "@" .. normalize(vpath), "t", _G))
    end

    function fs.doFile(vpath)
        return fs.loadFile(vpath)()
    end

    -- FIN modes: r, w, a, +r, +w, +a.
    local mode_map = { r = "rb", w = "wb", a = "ab", ["+r"] = "r+b", ["+w"] = "w+b", ["+a"] = "a+b" }
    function fs.open(vpath, mode)
        local h = resolve(vpath)
        local hm = mode_map[mode or "r"]
        if not h or not hm then return nil end
        local f = host.io.open(h, hm)
        if not f then return nil end
        local file = {}
        function file:write(...) f:write(...) end
        function file:read(n)
            local s = f:read(n)
            if s == "" then return nil end
            return s
        end
        function file:seek(whence, off) return f:seek(whence, off) end
        function file:close() f:close() end
        return file
    end

    -- Fresh drive for this run; Lua-OS itself comes from the working copy.
    fin.addDrive(fin.ROOT_UUID, fin.sim_dir .. "/drive")
    fin.map("/root/Lua-OS", fin.repo_dir)

    if opts.eeprom then
        fin.eeprom = opts.eeprom
    else
        local f = assert(host.io.open(fin.repo_dir .. "/etc/eeprom.lua", "rb"))
        fin.eeprom = f:read("a")
        f:close()
    end
end

--- Pushes an event that the next event.pull() will return.
function fin.push(...)
    table.insert(fin.events, table.pack(...))
end

--- Runs the EEPROM, which boots the OS, until max_ticks event pulls have happened.
--- The boot runs in its own coroutine, so the OS's endless main loop can be
--- paused from event.pull without the OS knowing it is in a simulator.
---@return boolean ok, string|nil err
function fin.boot()
    local chunk = assert(load(fin.eeprom, "=EEPROM", "t", _G))
    local co = coroutine.create(function()
        return xpcall(chunk, function(e) return debug.traceback(tostring(e), 2) end)
    end)
    local ok, a, b = coroutine.resume(co)
    if not ok then return false, a end
    if a == HALT then return true end -- reached max_ticks
    if coroutine.status(co) == "dead" then
        if a == false then return false, b end
        return true -- the EEPROM returned on its own
    end
    return false, "boot yielded unexpectedly: " .. tostring(a)
end

return fin
