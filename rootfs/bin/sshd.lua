-- bin/sshd.lua
-- sshd: lets other computers log in with ssh, like OpenSSH's sshd. It runs
-- as a service (sshd.service, on by default) and listens on TCP port 22.
--
-- Each connection is a session (see lib/ssh.lua for what is said):
--   - ssh HOST: a login shell on a pseudo-terminal (pts/0, pts/1, ...). The
--     shell (/bin/sh.lua) draws on a lib/pty.lua screen the size of the
--     other computer's, and the rows that change are sent there; the keys
--     typed there come back as events. Full-screen programs (nano, top)
--     work too. exit, Ctrl+D or a dropped connection ends it.
--   - ssh HOST COMMAND: runs one command line with sh -c, sends its output
--     and errors line by line, then its exit status.
-- There are no passwords: everyone on the network is trusted. To keep
-- other computers out, stop it (systemctl disable --now sshd) or block TCP
-- at a router.
local command = require("command")
local network = require("network")
local socket = require("socket")
local processLib = require("process")
local log = require("log")
local ssh = require("ssh")
local pty = require("pty")
local utmp = require("utmp")
local function hostname()
    return network:hostname()
end

local sshd = command("sshd", "Let other computers log in with ssh.",
    "Runs as a service: systemctl status sshd. Every computer on the network may log in; there are no passwords.")
sshd:option("-p --port", "The port to listen on (default 22)."):argname("<port>"):convert(tonumber)

local insert, remove, concat = table.insert, table.remove, table.concat
local millis = computer.millis
local HELLO_MS = 10000 -- a connection must say hello within this
local SEND_ROOM = 8192 -- send screen rows only while the send buffer has this much room

-- Makes a path absolute and removes "." and ".." (as the shell does).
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

local function send(s, ...)
    if not s.closed then
        s.conn:send(ssh.encode(...))
    end
end

--- What a command run by ssh HOST COMMAND gets as `shell`: like a
--- service's, but its output and input travel over the connection.
local function execApi(s)
    local api = {
        colors = setmetatable({}, {
            __index = function()
                return 0
            end
        }),
        env = {HOME = "/root", PATH = "/bin", USER = "root", PWD = "/root", SHELL = "/bin/sh",
               HOSTNAME = hostname(), SSH_CLIENT = s.from},
        cwd = "/root",
        width = s.width,
        pid = s.pid
    }
    local function join(...)
        local parts = {}
        for i = 1, select("#", ...) do
            parts[i] = log.str((select(i, ...)))
        end
        return concat(parts, " ")
    end
    function api.print(...)
        send(s, "out", join(...))
    end
    function api.printSpans(spans)
        local parts = {}
        for i, span in ipairs(spans) do
            parts[i] = span[1]
        end
        send(s, "out", concat(parts))
    end
    function api.eprint(...)
        send(s, "err", join(...))
    end
    function api.isatty()
        return false
    end
    function api.resolve(path)
        if path == nil or path == "" then
            return api.cwd
        end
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
    function api.stopped()
        return (s.interrupted or s.hungup) == true
    end
    function api.tick()
        coroutine.yield()
        return not api.stopped()
    end
    function api.sleep(seconds)
        local deadline = millis() + seconds * 1000
        while millis() < deadline do
            if not api.tick() then
                return false
            end
        end
        return true
    end
    function api.readLine()
        if #s.stdin > 0 then
            return remove(s.stdin, 1)
        end
        if s.stdin_eof or s.hungup then
            return nil, true
        end
        return nil, false
    end
    function api.fullscreen()
        error("no terminal (it was run with ssh HOST COMMAND: log in with ssh HOST to use it)", 0)
    end
    api.readEvent = api.fullscreen
    function api.eventsWaiting()
        return 0
    end
    function api.exitFullscreen()
    end
    return api
end

-- Starts what a session's hello asked for. True, or false and why not.
local function start(s, fields, sshdPid)
    local version, mode = tonumber(fields[2]), fields[3]
    if version ~= ssh.VERSION then
        return false, "protocol version " .. tostring(fields[2]) .. " (this sshd speaks " .. ssh.VERSION .. ")"
    end
    s.width = math.max(20, math.min(400, tonumber(fields[4]) or 80))
    if mode == "shell" then
        s.height = math.max(5, math.min(200, tonumber(fields[5]) or 25))
        s.from = fields[6] ~= "" and fields[6] or s.from
        s.tty = utmp.freePts()
        s.screen = pty.new(s.width, s.height)
        local func = filesystem.doFile("/bin/sh.lua")
        local term = {
            gpu = s.screen,
            tty = s.tty,
            ppid = sshdPid,
            from = s.from,
            hungUp = function()
                return s.hungup == true
            end
        }
        local ok, process = processLib.create("sh", func, {terminal = term})
        if not ok then
            return false, tostring(process)
        end
        process.mainThread.isRestartable = false -- a crashed shell ends the session
        s.process, s.pid = process, process.pid
        s.mode = "shell"
        send(s, "welcome", ssh.VERSION, hostname(), s.tty)
        log.info("sshd", "Accepted ", s.from, " on ", s.tty)
        return true
    elseif mode == "exec" then
        s.command = fields[5] or ""
        s.from = fields[6] ~= "" and fields[6] or s.from
        s.pid = processLib:newPid()
        s.stdin = {}
        s.proc = {name = "sh", pid = s.pid}
        s.proc.job = {name = "sh", pid = s.pid} -- what its sockets are owned by
        s.entry = processLib.register({
            pid = s.pid,
            ppid = sshdPid,
            comm = "sh",
            args = "sh -c " .. s.command,
            state = function()
                return processLib.running() == s.entry and "R" or "S"
            end,
            signal = function(name)
                if name == "INT" then
                    s.interrupted = true
                else
                    s.hungup = true
                end
                return true
            end
        })
        local api = execApi(s)
        s.co = coroutine.create(function()
            return require("sh/exec").shCommand({"-c", s.command}, api)
        end)
        s.mode = "exec"
        send(s, "welcome", ssh.VERSION, hostname(), "?")
        log.info("sshd", "Running '", s.command, "' for ", s.from)
        return true
    end
    return false, "unknown session type " .. tostring(mode)
end

-- Handles one message from ssh.
local function onMessage(s, fields, sshdPid)
    local kind = fields[1]
    if not s.mode then
        if kind ~= "hello" then
            return false, "expected hello"
        end
        return start(s, fields, sshdPid)
    end
    if kind == "bye" then
        s.hungup = true
    elseif kind == "ev" and s.process and ssh.EVENTS[fields[2]] then
        local values = {}
        for i = 3, #fields do
            values[i - 2] = ssh.unpackValue(fields[i])
        end
        s.process:pushEvent(fields[2], table.unpack(values, 1, #fields - 2))
    elseif kind == "in" and s.stdin then
        insert(s.stdin, fields[2] or "")
    elseif kind == "eof" then
        s.stdin_eof = true
    elseif kind == "int" then
        s.interrupted = true
    end
    return true
end

-- Ends a session: tells ssh why (if it can), closes the connection and
-- takes the session out of the process table.
local function finish(s, reason, status)
    if s.closed then
        return
    end
    if s.mode == "exec" then
        send(s, "exit", status or 0)
        processLib.unregister(s.pid)
        socket:closeOwnedBy(s.proc.job)
    end
    send(s, "bye", reason or "")
    s.closed = true
    s.conn:close()
    if s.process then
        processLib.unregister(s.pid)
        utmp.logout(s.tty)
    end
    -- For a shell, how much the screen cost: if a session feels slow, the
    -- log says whether it was the drawing (ms a update) or the network.
    local cost = ""
    if s.process and (s.updates or 0) > 0 then
        cost = (" (%d screen updates, %.1f KB sent, %.0f ms of work a update)"):format(s.updates,
            (s.bytes or 0) / 1024, (s.busyMs or 0) / s.updates)
    end
    log.info("sshd", "Closed ", s.from, s.tty and (" on " .. s.tty) or "", reason and (": " .. reason) or "", cost)
end

-- Sends the rows of the screen that changed, while there is room.
local function sendScreen(s)
    if not s.screen or s.conn:writable() < SEND_ROOM then
        return
    end
    local pairs_, rows = s.screen:take()
    if not pairs_ then
        return
    end
    local out = {}
    for _, p in ipairs(pairs_) do
        insert(out, ssh.encode("pair", p[1], p[2], p[3]))
    end
    for _, row in ipairs(rows) do
        local fields = {"row", row.y}
        for _, run in ipairs(row.runs) do
            insert(fields, run[1])
            insert(fields, run[2])
        end
        insert(out, ssh.encode(table.unpack(fields)))
    end
    local data = concat(out)
    s.conn:send(data)
    s.updates, s.bytes = (s.updates or 0) + 1, (s.bytes or 0) + #data
end

-- Runs a session once: what arrived, its shell or command, what to send.
local function step(s, sshdPid)
    local data = s.conn:receive()
    if data then
        s.reader.feed(data)
        local fields = s.reader.next()
        while fields and not s.closed do
            local ok, why = onMessage(s, fields, sshdPid)
            if not ok then
                finish(s, why)
                return
            end
            fields = s.reader.next()
        end
    end
    if s.conn.error or s.conn:eof() then
        s.hungup = true
        if not s.mode then
            finish(s, "connection closed before hello")
            return
        end
    end
    if not s.mode then
        if millis() - s.accepted > HELLO_MS then
            finish(s, "no hello")
        end
        return
    end
    if s.process then
        local started, updates = millis(), s.updates
        local before = processLib.current
        processLib.current = s.process
        processLib.enter(s.process.entry)
        local alive = s.process:resume()
        processLib.leave()
        processLib.current = before
        sendScreen(s)
        if s.updates ~= updates then
            s.busyMs = (s.busyMs or 0) + (millis() - started)
        end
        if not alive then
            finish(s, s.hungup and "connection closed" or "logged out")
        end
    elseif s.co then
        local before = processLib.current
        processLib.current = s.proc
        processLib.enter(s.entry)
        local ok, result = coroutine.resume(s.co)
        processLib.leave()
        processLib.current = before
        if coroutine.status(s.co) == "dead" then
            if not ok then
                send(s, "err", "sh: " .. tostring(result))
                result = 1
            end
            finish(s, nil, tonumber(result) or 0)
        elseif s.hungup and millis() - (s.hungupAt or millis()) > 5000 then
            finish(s, "connection closed", 129)
        end
        s.hungupAt = s.hungup and (s.hungupAt or millis()) or nil
    end
end

function sshd.run(opts, shell)
    local port = opts.port or ssh.PORT
    local server, err = socket.listen(port)
    if not server then
        shell.eprint("sshd: cannot listen on port " .. tostring(port) .. ": " .. tostring(err))
        return command.FAILURE
    end
    shell.print("Server listening on port " .. port .. ".")
    local sessions = {}
    local ok, failure = pcall(function()
        while true do
            local conn = server:accept()
            while conn do
                local from = network:nameOf(conn.address) or conn.address
                if #sessions >= ssh.MAX_SESSIONS then
                    conn:send(ssh.encode("bye", "too many sessions (" .. ssh.MAX_SESSIONS .. ")"))
                    conn:close()
                else
                    insert(sessions, {conn = conn, reader = ssh.reader(), from = from, accepted = millis()})
                end
                conn = server:accept()
            end
            for i = #sessions, 1, -1 do
                local s = sessions[i]
                step(s, shell.pid)
                if s.closed then
                    remove(sessions, i)
                end
            end
            if not shell.tick() then
                return
            end
        end
    end)
    -- Stopping: every session hangs up (its shell gets a last turn to
    -- clean up, as on SIGHUP).
    for _, s in ipairs(sessions) do
        s.hungup = true
        if s.process then
            for _ = 1, 3 do
                if not s.process:resume() then
                    break
                end
            end
        end
        finish(s, "sshd stopped", 129)
    end
    server:close()
    if not ok then
        error(failure, 0)
    end
    return command.OK
end

return sshd
