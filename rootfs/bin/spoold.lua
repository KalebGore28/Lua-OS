-- bin/spoold.lua
-- spoold: runs shell jobs dropped as files into /var/spool/sh, like atd runs
-- the jobs in its spool. It is for a program outside the game that can
-- write to this computer's drive (the drive is a folder on the PC running
-- the game): the development tools use it to run commands, and to reboot.
--
-- Off unless turned on: systemctl enable --now spoold. Anything written to
-- the spool runs as root, so turn it on only where that is wanted. The
-- spool is reached only through the drive, never over the network, and
-- luaos-update never copies it (or whether the service is on).
--
-- A job is /var/spool/sh/ID.sh, ID made of letters, digits, - and _. Write
-- it under another name first and rename it, so it is never read half
-- written. Jobs run one at a time, in name order, with sh, as if typed
-- (pipes, redirects, cd, exit codes); input is empty, so a question is
-- answered no. Then:
--   ID.out    what it printed, errors included
--   ID.done   "status=N" (its exit code) and "ms=N" (how long it took);
--             "status=lost" for a job that was running when the computer
--             stopped (a crash or a reboot): it isn't run again
-- An ID.cancel file stops a running job, like Ctrl+C. The files are left
-- for the program that wrote the job to read and remove.
--
-- /var/spool/sh/ready says spoold is running (build and host name); it is
-- written when spoold starts and removed when it stops.
local command = require("command")
local log = require("log")
local files = require("files")
local network = require("network")

local spoold = command("spoold", "Run the shell jobs dropped into /var/spool/sh.",
    "Runs as a service: systemctl enable --now spoold. Each ID.sh runs with sh; its output goes to ID.out " ..
        "and its exit code to ID.done.")
spoold:option("-d --dir", "The spool (default /var/spool/sh)."):argname("<dir>")

local millis = computer.millis
local concat = table.concat
local POLL_MS = 1000 -- how often the spool is looked at
local CANCEL_MS = 500 -- how often a running job looks for its .cancel
local WIDTH = 80 -- the screen width jobs format for

local function write(path, text)
    local ok = pcall(function()
        local f = filesystem.open(path, "wb")
        f:write(text)
        f:close()
    end)
    return ok
end

local function remove(path)
    if filesystem.exists(path) then
        pcall(filesystem.remove, path)
    end
end

local function buildId()
    local text = files.read("/etc/os-release") or ""
    return text:match("BUILD_ID=\"?([^\"\r\n]*)") or "?"
end

-- What a job gets as `shell`: the service's, with its output going to a
-- file and its own folder and variables.
local function jobApi(shell, out, cancelPath)
    local api = setmetatable({}, {__index = shell})
    api.env = {}
    for name, value in pairs(shell.env or {}) do
        api.env[name] = value
    end
    api.cwd, api.env.PWD, api.env.HOME = "/root", "/root", "/root"
    api.width = WIDTH
    local function line(text)
        pcall(out.write, out, text .. "\n")
    end
    local function join(...)
        local parts = {}
        for i = 1, select("#", ...) do
            parts[i] = log.str((select(i, ...)))
        end
        return concat(parts, " ")
    end
    function api.print(...)
        line(join(...))
    end
    api.eprint = api.print
    function api.printSpans(spans)
        local parts = {}
        for i, span in ipairs(spans) do
            parts[i] = span[1]
        end
        line(concat(parts))
    end
    function api.resolve(path)
        if path == nil or path == "" then
            return api.cwd
        end
        if path:sub(1, 1) ~= "/" then
            path = api.cwd .. "/" .. path
        end
        local parts = {}
        for part in path:gmatch("[^/]+") do
            if part == ".." then
                parts[#parts] = nil
            elseif part ~= "." then
                parts[#parts + 1] = part
            end
        end
        return "/" .. concat(parts, "/")
    end
    function api.setCwd(path)
        local full = api.resolve(path)
        if not filesystem.isDir(full) then
            return false, "No such directory"
        end
        api.cwd, api.env.PWD = full, full
        return true
    end
    local cancelled, checked = false, 0
    function api.stopped()
        if not cancelled and millis() - checked >= CANCEL_MS then
            checked = millis()
            cancelled = filesystem.exists(cancelPath)
        end
        return cancelled or shell.stopped()
    end
    function api.tick()
        coroutine.yield()
        return not api.stopped()
    end
    -- Slept through the service's own sleep, which isn't resumed until it
    -- is due, in pieces short enough to see a cancel.
    function api.sleep(seconds)
        local deadline = millis() + seconds * 1000
        while millis() < deadline do
            local left = (deadline - millis()) / 1000
            if not shell.sleep(math.min(left, CANCEL_MS / 1000)) or api.stopped() then
                return false
            end
        end
        return true
    end
    function api.readLine()
        return nil, true
    end
    return api
end

-- Runs one job. Its output goes to ID.out, then ID.done says how it went.
local function run(dir, id, shell)
    local base = dir .. "/" .. id
    local script = files.read(base .. ".sh")
    local ok, out = pcall(filesystem.open, base .. ".out", "wb")
    if not script or not ok or not out then
        write(base .. ".done", "status=lost\nms=0\n")
        return
    end
    log.info("spoold", "Running job ", id)
    local started = millis()
    local api = jobApi(shell, out, base .. ".cancel")
    local done, status = pcall(require("sh/exec").shCommand, {"-c", script}, api)
    if not done then
        pcall(out.write, out, "spoold: the job failed: " .. tostring(status) .. "\n")
        status = 1
    end
    pcall(out.close, out)
    local ms = millis() - started
    write(base .. ".done", ("status=%s\nms=%d\n"):format(tostring(status), ms))
    log.info("spoold", "Job ", id, " ended with status ", status, " after ", ms, " ms")
end

function spoold.run(opts, shell)
    local dir = (opts.dir or "/var/spool/sh"):gsub("/+$", "")
    local path = ""
    for part in dir:gmatch("[^/]+") do
        path = path .. "/" .. part
        if not filesystem.isDir(path) then
            files.mkdir(path)
        end
    end
    -- A job with output but no result was running when the computer stopped:
    -- it may be what stopped it, so it isn't run again.
    for _, name in ipairs(files.list(dir)) do
        local id = name:match("^([%w_%-]+)%.sh$")
        if id and filesystem.exists(dir .. "/" .. id .. ".out") and not filesystem.exists(dir .. "/" .. id .. ".done") then
            write(dir .. "/" .. id .. ".done", "status=lost\nms=0\n")
            log.warn("spoold", "Job ", id, " was running when the computer stopped; it isn't run again")
        end
    end
    write(dir .. "/ready", ("build=%s\nhost=%s\n"):format(buildId(), network:hostname()))
    log.info("spoold", "Watching ", dir)
    local ok, err = pcall(function()
        while true do
            for _, name in ipairs(files.list(dir)) do
                local id = name:match("^([%w_%-]+)%.sh$")
                if id and not filesystem.exists(dir .. "/" .. id .. ".done") then
                    run(dir, id, shell)
                    if shell.stopped() then
                        return
                    end
                end
            end
            if not shell.sleep(POLL_MS / 1000) then
                return
            end
        end
    end)
    remove(dir .. "/ready")
    if not ok then
        error(err, 0)
    end
    return command.OK
end

return spoold
