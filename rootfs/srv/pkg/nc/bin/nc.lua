-- bin/nc.lua
-- nc [-uvz] [-w TIMEOUT] HOST PORT    connect to a port on another computer
-- nc -l [-ukv] [-p] PORT              wait for one to connect
-- Netcat, like OpenBSD's nc (Arch's openbsd-netcat).
--
-- Lines you type are sent when you press Enter; what arrives is printed.
-- Ctrl+D on an empty line ends input: nothing more is sent, but what arrives
-- is still printed until the other side closes (-N closes at once instead).
-- Ctrl+C stops nc. With -d it doesn't read the keyboard, so it can run in
-- the background (nc -dl 1234 &) or as a service.
--
-- Without -u it makes a TCP connection (see lib/socket.lua): a port nothing
-- listens on is refused, lost messages are sent again, and either side
-- closing ends it. With -u it
-- uses FicsIt-Networks' own ports directly, so it can also talk to plain FIN
-- scripts that send on a port. Those ports have no source port, so both
-- sides use PORT, and two nc -u on one computer can't share a port.
local command = require("command")
local network = require("network")
local socket = require("socket")

local nc = command("nc", "Read and write data across the network.",
    "Connect: nc HOST PORT. Listen: nc -l PORT. Type lines to send them. Ctrl+D on an empty line stops sending; " ..
    "with -N it also closes the connection. Ctrl+C stops nc. HOST is a host name, a name from /etc/hosts or a card address.")
nc:argument("destination", "The computer to connect to (with -l: the port)."):args("?")
nc:argument("port", "The port to connect to."):args("?")
nc:flag("-l --listen", "Listen for an incoming connection instead of connecting.")
nc:flag("-k --keep-open", "With -l: after a connection ends, wait for another.")
nc:flag("-u --udp", "Use UDP (FicsIt-Networks' own ports) instead of TCP.")
nc:flag("-v --verbose", "Say what is happening.")
nc:flag("-z --zero", "Only check that something listens on PORT, send nothing.")
nc:flag("-N", "Close the connection when input ends (Ctrl+D).")
nc:flag("-d --no-stdin", "Don't read from the keyboard: only print what arrives. Use it to run nc in the background (&).")
nc:option("-p --source-port", "With -l: the port to listen on."):argname("<port>")
nc:option("-w --timeout", "Give up connecting after TIMEOUT seconds (default 10)."):argname("<timeout>"):convert(
    tonumber)

local DEFAULT_TIMEOUT = 10
local millis = computer.millis

local function parsePort(shell, text)
    local port = tonumber(text)
    if not socket.validPort(port) then
        shell.eprint("nc: port number invalid: " .. tostring(text))
        return nil
    end
    return port
end

--- How to show where a connection came from: its host name if known.
local function nameOf(address)
    return network:nameOf(address) or address
end

--- Prints text that may hold several lines, keeping an unfinished last line
--- in `partial` until the rest arrives. Returns the new partial line.
local function printText(shell, partial, text)
    text = partial .. text
    for line in text:gmatch("([^\n]*)\n") do
        shell.print(line)
    end
    return text:match("([^\n]*)$")
end

--- Passes typed lines to the connection and prints what arrives, until
--- either side closes it, then closes it. Returns an exit status, or nil.
local function chat(shell, opts, conn)
    local partial, status = "", nil
    local input_done = opts.no_stdin
    while true do
        local data = conn:receive()
        if data then
            partial = printText(shell, partial, data)
        end
        if conn.error or conn:eof() then
            break
        end
        local line, eof
        if not input_done then
            line, eof = shell.readLine()
        end
        while line do
            local ok, err = conn:send(line .. "\n")
            if not ok then
                shell.eprint("nc: write failed: " .. tostring(err))
                break
            end
            line, eof = shell.readLine()
        end
        if eof then
            -- End of input: like OpenBSD nc, keep printing what arrives
            -- until the other side closes, unless -N.
            if opts.N then
                break
            end
            input_done = true
        end
        if not shell.tick() then
            status = command.INTERRUPTED
            break
        end
    end
    if partial ~= "" then
        shell.print(partial)
    end
    if conn.error then
        shell.eprint("nc: " .. conn.error)
        status = status or command.FAILURE
    end
    -- Like Linux closing the socket: the kernel finishes the close (FIN).
    conn:close()
    return status
end

--- Joins the values of a UDP message for printing.
local function udpText(message)
    local parts = {}
    for i = 1, message.n do
        parts[i] = tostring(message[i])
    end
    return table.concat(parts, "\t")
end

--- UDP: sends typed lines to `peer` (once known) and prints what arrives.
--- When listening, the first computer to send becomes the peer.
local function udpChat(shell, opts, sock, peer, port)
    local input_done = opts.no_stdin
    if peer then
        sock:connect(peer)
    end
    while true do
        local message = sock:receive()
        while message do
            if not peer then
                peer = message.from
                sock:connect(peer)
                if opts.verbose then
                    shell.print("Connection received on " .. nameOf(peer) .. " " .. port)
                end
            end
            if message.from == peer or opts.listen then
                local text = udpText(message)
                shell.print((text:gsub("\n$", "")))
            end
            message = sock:receive()
        end
        local line, eof
        if not input_done then
            line, eof = shell.readLine()
        end
        while line do
            if peer then
                local ok, err = sock:sendto(peer, port, line)
                if not ok then
                    shell.eprint("nc: write failed: " .. tostring(err))
                end
            end
            line, eof = shell.readLine()
        end
        if eof then
            if opts.N then
                return
            end
            input_done = true
        end
        if not shell.tick() then
            return command.INTERRUPTED
        end
    end
end

local function listen(shell, opts, port)
    if opts.udp then
        local sock, err = socket.udp(port)
        if not sock then
            shell.eprint("nc: " .. err)
            return command.FAILURE
        end
        if opts.verbose then
            shell.print("Bound on 0.0.0.0 " .. port)
        end
        local ok, status = pcall(udpChat, shell, opts, sock, nil, port)
        sock:close()
        if not ok then
            error(status, 0)
        end
        return status
    end

    local server, err = socket.listen(port)
    if not server then
        shell.eprint("nc: " .. err)
        return command.FAILURE
    end
    local ok, status = pcall(function()
        repeat
            if opts.verbose then
                shell.print("Listening on 0.0.0.0 " .. port)
            end
            local conn = server:accept()
            while not conn do
                if not shell.tick() then
                    return command.INTERRUPTED
                end
                conn = server:accept()
            end
            if opts.verbose then
                shell.print("Connection received on " .. nameOf(conn.address) .. " " .. conn.remote_port)
            end
            local result = chat(shell, opts, conn)
            if result == command.INTERRUPTED or not opts.keep_open then
                return result
            end
        until false
    end)
    server:close()
    if not ok then
        error(status, 0)
    end
    return status
end

local function connect(shell, opts, host, port)
    local address, card = network:resolve(host, shell.tick)
    if not address then
        if card == "interrupted" then
            return command.INTERRUPTED
        end
        shell.eprint("nc: getaddrinfo for host \"" .. host .. "\" port " .. port .. ": " .. card)
        return command.FAILURE
    end
    local proto = opts.udp and "udp" or "tcp"

    if opts.udp then
        local sock, err = socket.udp(port, card)
        if not sock then
            shell.eprint("nc: " .. err)
            return command.FAILURE
        end
        if opts.verbose or opts.zero then
            shell.print("Connection to " .. host .. " " .. port .. " port [udp/*] succeeded!")
        end
        if opts.zero then
            sock:close()
            return
        end
        local ok, status = pcall(udpChat, shell, opts, sock, address, port)
        sock:close()
        if not ok then
            error(status, 0)
        end
        return status
    end

    local conn, err = socket.connect(address, port, card)
    if not conn then
        shell.print(("nc: connect to %s port %d (%s) failed: %s"):format(host, port, proto, err))
        return command.FAILURE
    end
    local deadline = millis() + (opts.timeout or DEFAULT_TIMEOUT) * 1000
    while conn:connecting() do
        if not shell.tick() then
            conn:close()
            return command.INTERRUPTED
        end
        if conn:connecting() and millis() >= deadline then
            conn:close()
            shell.print(("nc: connect to %s port %d (%s) failed: Connection timed out"):format(host, port, proto))
            return command.FAILURE
        end
    end
    if conn.error then
        shell.print(("nc: connect to %s port %d (%s) failed: %s"):format(host, port, proto, conn.error))
        return command.FAILURE
    end
    if opts.verbose or opts.zero then
        shell.print("Connection to " .. host .. " " .. port .. " port [tcp/*] succeeded!")
    end
    if opts.zero then
        conn:close()
        return
    end
    local ok, status = pcall(chat, shell, opts, conn)
    if not ok then
        conn:close()
        error(status, 0)
    end
    return status
end

function nc.run(opts, shell)
    if opts.timeout and opts.timeout <= 0 then
        shell.eprint("nc: timeout invalid: " .. tostring(opts.timeout))
        return command.FAILURE
    end
    if opts.listen then
        local text = opts.source_port or opts.port or opts.destination
        if not text then
            shell.eprint("nc: missing port number")
            return command.FAILURE
        end
        local port = parsePort(shell, text)
        if not port then
            return command.FAILURE
        end
        return listen(shell, opts, port)
    end
    if not opts.destination or not opts.port then
        shell.print(nc:get_usage())
        return command.FAILURE
    end
    local port = parsePort(shell, opts.port)
    if not port then
        return command.FAILURE
    end
    return connect(shell, opts, opts.destination, port)
end

return nc
