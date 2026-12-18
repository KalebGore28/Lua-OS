-- bin/ssh.lua
-- ssh [-p PORT] [-n] HOST [COMMAND...]   log in to another computer, or run
-- one command there. Like OpenSSH's ssh, without keys or passwords: the
-- other computer runs sshd (on by default), and everyone on the network is
-- trusted. It reaches any computer the network (and its routers) lets TCP
-- reach, by host name, a name from /etc/hosts or a card address.
--
--   ssh HOST            your screen shows HOST's: its shell, colours, and
--                       full-screen programs like nano and top. Everything
--                       you type goes there, Ctrl+C too. exit or Ctrl+D logs
--                       out. ~. after Enter disconnects at once (as in
--                       OpenSSH: for a session that stopped answering).
--   ssh HOST COMMAND    runs COMMAND there (with sh -c) and prints what it
--                       prints, here, line by line: it can be piped and
--                       grepped. The exit status is COMMAND's, or 255 if
--                       ssh couldn't connect. Lines you type (or pipe in)
--                       are its input; -n gives it none.
-- See lib/ssh.lua for what is sent.
local network = require("network")
local socket = require("socket")
local ssh = require("ssh")
local pty = require("pty")

local insert, concat = table.insert, table.concat
local millis = computer.millis
local FAILED = 255 -- like OpenSSH, when ssh itself fails
local CONNECT_MS = 10000
local KEY_ENTER = 13

local HELP = [[usage: ssh [-p PORT] [-n] HOST [COMMAND...]

Logs in to another Lua-OS computer, or runs one command there.

  ssh desert-1                 your screen shows desert-1's shell; type
                               exit (or Ctrl+D) to log out
  ssh desert-1 power 1         run a command there and print its output
  ssh desert-1 machine watch | grep stopped

HOST is a host name, a name from /etc/hosts or a card address. The other
computer runs sshd (on by default: systemctl status sshd). There are no
passwords: every computer on the network may log in.

In a session, ~. typed after Enter disconnects at once (~~ sends one ~).

Flags: -p PORT (default 22)  -n (no input for COMMAND)  -h --help]]

local function parseArgs(args)
    local o, i = {port = ssh.PORT}, 1
    while args[i] and args[i]:sub(1, 1) == "-" and not o.host do
        local a = args[i]
        if a == "-h" or a == "--help" then
            o.help = true
        elseif a == "-n" then
            o.no_stdin = true
        elseif a == "-p" then
            o.port = tonumber(args[i + 1])
            if not socket.validPort(o.port) then
                return nil, "Bad port '" .. tostring(args[i + 1]) .. "'"
            end
            i = i + 1
        else
            return nil, "unknown option -- " .. a:gsub("^%-+", "")
        end
        i = i + 1
    end
    o.host = args[i]
    local words = {}
    for k = i + 1, #args do
        insert(words, args[k])
    end
    o.command = #words > 0 and concat(words, " ") or nil
    return o
end

-- Connects; the connection, or nil after saying why.
local function connect(shell, host, port)
    local address, card = network:resolve(host, shell.tick)
    if not address then
        if card ~= "interrupted" then
            shell.eprint("ssh: Could not resolve hostname " .. host .. ": " .. tostring(card))
        end
        return nil
    end
    local conn, err = socket.connect(address, port, card)
    if not conn then
        shell.eprint(("ssh: connect to host %s port %d: %s"):format(host, port, err))
        return nil
    end
    local deadline = millis() + CONNECT_MS
    while conn:connecting() do
        if not shell.tick() then
            conn:close()
            return nil
        end
        if conn:connecting() and millis() >= deadline then
            conn:close()
            shell.eprint(("ssh: connect to host %s port %d: Connection timed out"):format(host, port))
            return nil
        end
    end
    if conn.error then
        shell.eprint(("ssh: connect to host %s port %d: %s"):format(host, port, conn.error))
        return nil
    end
    return conn
end

-- ssh HOST: shows the other computer's screen and sends it the keys.
local function login(shell, o, conn)
    local screen = shell.fullscreen()
    local width, height = screen:getSize()
    local black = {0, 0, 0, 1}
    screen:fill(0, 0, width, height, " ", black, black)
    screen:flush()
    conn:send(ssh.encode("hello", ssh.VERSION, "shell", width, height, network:hostname()))
    local reader, palette = ssh.reader(), {}
    local reason, line_start, tilde = nil, true, false
    local function forward(e)
        local fields = {"ev", e[1]}
        for i = 2, (e.n or #e) do
            insert(fields, ssh.packValue(e[i]))
        end
        conn:send(ssh.encode(table.unpack(fields)))
    end
    local status = 0
    while true do
        local data = conn:receive()
        if data then
            reader.feed(data)
            local changed = false
            local m = reader.next()
            while m do
                if m[1] == "pair" then
                    palette[tonumber(m[2])] = {pty.color(m[3]), pty.color(m[4])}
                elseif m[1] == "row" then
                    local runs = {}
                    for i = 3, #m - 1, 2 do
                        insert(runs, {tonumber(m[i]), m[i + 1]})
                    end
                    pty.draw(screen, palette, tonumber(m[2]) or 0, runs)
                    changed = true
                elseif m[1] == "bye" then
                    reason = m[2]
                end
                m = reader.next()
            end
            if changed then
                screen:flush()
            end
        end
        if reason or conn.error or conn:eof() then
            break
        end
        local quit = false
        while shell.eventsWaiting() > 0 and not quit do
            local e = shell.readEvent()
            if e and e[1] == "OnKeyChar" then
                -- ~. after Enter disconnects; the ~ waits to see what follows.
                local ch = e[2]
                if tilde then
                    tilde = false
                    if ch == "." then
                        quit, reason = true, "disconnected"
                    elseif ch == "~" then
                        forward(e)
                    else
                        forward({"OnKeyChar", "~", e[3], n = 3})
                        forward(e)
                    end
                elseif line_start and ch == "~" then
                    tilde = true
                else
                    forward(e)
                end
                if not tilde then
                    line_start = false
                end
            elseif e and ssh.EVENTS[e[1]] then
                forward(e)
                if e[1] == "OnKeyDown" and e[3] == KEY_ENTER then
                    line_start = true
                end
            end
        end
        if quit then
            conn:send(ssh.encode("bye"))
            break
        end
        if not shell.tick() then
            conn:send(ssh.encode("bye"))
            status = 130
            break
        end
    end
    shell.exitFullscreen()
    conn:close()
    if conn.error and not reason then
        shell.eprint("ssh: " .. tostring(conn.error))
        return FAILED
    end
    if reason and reason ~= "" and reason ~= "logged out" then
        shell.print(("Connection to %s closed (%s)."):format(o.host, reason))
    else
        shell.print(("Connection to %s closed."):format(o.host))
    end
    return status
end

-- ssh HOST COMMAND: prints its output here; returns its exit status.
local function exec(shell, o, conn)
    conn:send(ssh.encode("hello", ssh.VERSION, "exec", shell.width or 80, o.command, network:hostname()))
    local reader = ssh.reader()
    local status, interrupted_at
    local input_done = o.no_stdin
    if input_done then
        conn:send(ssh.encode("eof"))
    end
    while true do
        local data = conn:receive()
        if data then
            reader.feed(data)
            local m = reader.next()
            while m do
                if m[1] == "out" then
                    shell.print(m[2] or "")
                elseif m[1] == "err" then
                    shell.eprint(m[2] or "")
                elseif m[1] == "exit" then
                    status = tonumber(m[2]) or 0
                elseif m[1] == "bye" and m[2] and m[2] ~= "" and not status then
                    shell.eprint("ssh: " .. m[2])
                end
                m = reader.next()
            end
        end
        if conn.error or conn:eof() then
            break
        end
        if not input_done then
            local line, eof = shell.readLine()
            while line do
                conn:send(ssh.encode("in", line))
                line, eof = shell.readLine()
            end
            if eof then
                conn:send(ssh.encode("eof"))
                input_done = true
            end
        end
        if not shell.tick() and not interrupted_at then
            -- Ctrl+C: the command is told to stop, as with a terminal; if it
            -- doesn't end within 3 s, ssh leaves.
            conn:send(ssh.encode("int"))
            interrupted_at = millis()
        end
        if interrupted_at and millis() - interrupted_at > 3000 then
            conn:send(ssh.encode("bye"))
            status = status or 130
            break
        end
    end
    conn:close()
    if status == nil then
        if conn.error then
            shell.eprint("ssh: " .. tostring(conn.error))
        end
        return FAILED
    end
    return status
end

return function(args, shell)
    local o, err = parseArgs(args)
    if not o then
        shell.eprint("ssh: " .. err)
        shell.eprint("usage: ssh [-p PORT] [-n] HOST [COMMAND...]")
        return FAILED
    end
    if o.help then
        shell.print(HELP)
        return 0
    end
    if not o.host then
        shell.eprint("usage: ssh [-p PORT] [-n] HOST [COMMAND...]")
        return FAILED
    end
    if not o.command and not shell.isatty() then
        shell.eprint("ssh: no screen to log in on (its output goes to a file or pipe): give a COMMAND to run")
        return FAILED
    end
    local conn = connect(shell, o.host, o.port)
    if not conn then
        return FAILED
    end
    local ok, result = pcall(o.command and exec or login, shell, o, conn)
    if not ok then
        pcall(shell.exitFullscreen)
        conn:close()
        error(result, 0)
    end
    return result
end
