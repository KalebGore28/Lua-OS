-- lib/socket.lua
-- Sockets over the network card, for programs like nc.
--
-- TCP-like streams (socket.listen, socket.connect)
--   Carried on Lua-OS's own port (network.PORT), the way TCP rides on IP: the
--   port numbers are inside each message, so the other computer's OS sees a
--   connection to a closed port and refuses it. Each message is
--     "tcp", SOURCE PORT, DESTINATION PORT, FLAG, DATA
--   with FLAG one of syn, syn-ack, data, fin, rst. FicsIt-Networks delivers
--   messages in order and doesn't lose them on a working network, so there
--   are no sequence numbers or resends yet; a full TCP could replace this
--   later.
--
-- UDP (socket.udp)
--   FicsIt-Networks' own ports: a message to port N goes straight to the
--   cards that opened N, with no connection. They have no source port, so
--   replies go back to the same port. Plain FIN scripts that send and
--   broadcast on a port can talk to these.
--
-- Usage:
--   local socket = require("socket")
--   local server = assert(socket.listen(1234))
--   local conn = server:accept()          -- nil until someone connects
--   local client = assert(socket.connect(address, 1234, card))
--   -- client.state: connecting, open, closed, refused or reset
--   client:send("hello\n")
--   local data = client:receive()          -- nil if nothing arrived
--   client:close()
--
-- Nothing here waits: call it between shell.tick()s.
local network = require("network")
local log = require("log")

local socket = {
    listeners = {}, -- [port] = listener
    connections = {}, -- ["address:remote port:local port"] = connection
    udp_ports = {}, -- [port] = udp socket
    FIRST_EPHEMERAL = 32768,
    LAST_EPHEMERAL = 60999
}

local insert, remove = table.insert, table.remove
local next_ephemeral = socket.FIRST_EPHEMERAL

--- The program opening a socket: the shell command running, or the
--- process. {name, pid}, or nil outside any process.
local function currentOwner()
    local ok, processLib = pcall(require, "process")
    local p = ok and processLib.current
    if not p then
        return nil
    end
    return p.job or {name = p.name, pid = p.pid}
end

--- True if `port` is a whole number from 1 to 65535.
function socket.validPort(port)
    return type(port) == "number" and port % 1 == 0 and port >= 1 and port <= 65535
end

local function key(address, remote_port, local_port)
    return address .. ":" .. remote_port .. ":" .. local_port
end

--- True if `address` is this computer.
local function isLocal(address)
    return address == "localhost" or network:isLocal(address)
end

--- Sends one TCP message. To this computer, it is handed over directly,
--- like Linux's loopback interface, and comes from "localhost".
local function transmit(card, address, source, dest, flag, data)
    if isLocal(address) then
        socket:receiveTcp(card, "localhost", source, dest, flag, data)
        return true
    end
    card = card or network.netcards[1]
    if not card then
        return false, "Network is unreachable"
    end
    local ok, err = pcall(card.object.send, card.object, address, network.PORT, "tcp", source, dest, flag, data)
    if not ok then
        return false, tostring(err)
    end
    return true
end

---------------------------------------------------------------------------
-- Connections

local Connection = {}
Connection.__index = Connection

local function newConnection(card, address, remote_port, local_port, state, owner)
    local conn = setmetatable({
        owner = owner,
        card = card,
        address = address,
        remote_port = remote_port,
        local_port = local_port,
        state = state,
        inbox = {}
    }, Connection)
    socket.connections[key(address, remote_port, local_port)] = conn
    return conn
end

local function forget(conn)
    socket.connections[key(conn.address, conn.remote_port, conn.local_port)] = nil
end

--- Sends text. Returns false and an error if the connection isn't open.
function Connection.send(self, data)
    if self.state ~= "open" then
        return false, self.state == "reset" and "Connection reset by peer" or "Broken pipe"
    end
    return transmit(self.card, self.address, self.local_port, self.remote_port, "data", tostring(data))
end

--- The oldest text that arrived, or nil.
function Connection.receive(self)
    return remove(self.inbox, 1)
end

--- Closes the connection and tells the other side.
function Connection.close(self)
    if self.state == "open" or self.state == "connecting" then
        transmit(self.card, self.address, self.local_port, self.remote_port, "fin")
    end
    if self.state ~= "refused" and self.state ~= "reset" then
        self.state = "closed"
    end
    forget(self)
end

--- Starts connecting to `port` on `address`. The connection's state turns
--- to open, or refused if nothing listens there.
---@param card table|nil the card to use (the first one by default)
function socket.connect(address, port, card)
    if not socket.validPort(port) then
        return nil, "Invalid port"
    end
    if isLocal(address) then
        address, card = "localhost", nil
    elseif not card then
        card = network.netcards[1]
        if not card then
            return nil, "Network is unreachable"
        end
    end
    -- An ephemeral port, like Linux's 32768-60999.
    local local_port
    for _ = socket.FIRST_EPHEMERAL, socket.LAST_EPHEMERAL do
        local candidate = next_ephemeral
        next_ephemeral = next_ephemeral >= socket.LAST_EPHEMERAL and socket.FIRST_EPHEMERAL or next_ephemeral + 1
        if not socket.connections[key(address, port, candidate)] and not socket.listeners[candidate] then
            local_port = candidate
            break
        end
    end
    if not local_port then
        return nil, "Cannot assign requested address"
    end
    local conn = newConnection(card, address, port, local_port, "connecting", currentOwner())
    local ok, err = transmit(card, address, local_port, port, "syn")
    if not ok then
        forget(conn)
        return nil, err
    end
    return conn
end

---------------------------------------------------------------------------
-- Listeners

local Listener = {}
Listener.__index = Listener

--- The oldest connection that came in and hasn't been taken, or nil.
function Listener.accept(self)
    return remove(self.pending, 1)
end

--- Stops listening. Connections already accepted stay open.
function Listener.close(self)
    if socket.listeners[self.port] == self then
        socket.listeners[self.port] = nil
    end
    for _, conn in ipairs(self.pending) do
        conn:close()
    end
    self.pending = {}
end

--- Listens for connections on `port`.
function socket.listen(port)
    if not socket.validPort(port) then
        return nil, "Invalid port"
    end
    if socket.listeners[port] then
        return nil, "Address already in use"
    end
    local listener = setmetatable({port = port, pending = {}, owner = currentOwner()}, Listener)
    socket.listeners[port] = listener
    return listener
end

--- Network API: a TCP message arrived (see the top of this file).
function socket.receiveTcp(self, card, from, source, dest, flag, data)
    if type(source) ~= "number" or type(dest) ~= "number" then
        return
    end
    local conn = self.connections[key(from, source, dest)]
    if flag == "syn" then
        if conn then
            transmit(card, from, dest, source, "syn-ack") -- asked twice
            return
        end
        local listener = self.listeners[dest]
        if not listener then
            transmit(card, from, dest, source, "rst") -- Connection refused
            return
        end
        -- The connection belongs to whoever listens, as with accept().
        insert(listener.pending, newConnection(card, from, source, dest, "open", listener.owner))
        transmit(card, from, dest, source, "syn-ack")
    elseif not conn then
        if flag ~= "rst" and flag ~= "fin" then
            transmit(card, from, dest, source, "rst")
        end
    elseif flag == "syn-ack" then
        if conn.state == "connecting" then
            conn.state = "open"
        end
    elseif flag == "data" then
        insert(conn.inbox, tostring(data))
    elseif flag == "fin" then
        conn.state = "closed"
        forget(conn)
    elseif flag == "rst" then
        conn.state = conn.state == "connecting" and "refused" or "reset"
        forget(conn)
    end
end

---------------------------------------------------------------------------
-- UDP

local Udp = {}
Udp.__index = Udp

--- Sends values (strings, numbers, booleans) to `port` on `address`, or to
--- every computer if address is nil.
function Udp.sendto(self, address, port, ...)
    if address and isLocal(address) then
        local sock = socket.udp_ports[port]
        if sock then
            socket:receiveUdp(sock.card, "localhost", port, ...)
        end
        return true
    end
    local cards = self.card and {self.card} or network.netcards
    if #cards == 0 then
        return false, "Network is unreachable"
    end
    for _, card in ipairs(cards) do
        local ok, err
        if address then
            ok, err = pcall(card.object.send, card.object, address, port, ...)
        else
            ok, err = pcall(card.object.broadcast, card.object, port, ...)
        end
        if not ok then
            return false, tostring(err)
        end
        if address then
            break
        end
    end
    return true
end

--- Remembers who this socket talks to, like connect() on a UDP socket:
--- `ss` then shows it as established.
function Udp.connect(self, address)
    self.peer = address
end

--- The oldest message: {from = address, port = port, n = count, ...values},
--- or nil.
function Udp.receive(self)
    return remove(self.inbox, 1)
end

--- Closes the port.
function Udp.close(self)
    if socket.udp_ports[self.port] == self then
        socket.udp_ports[self.port] = nil
        for _, card in ipairs(network.netcards) do
            pcall(card.object.close, card.object, self.port)
        end
    end
end

--- Opens FicsIt-Networks port `port` on every card (or just `card`).
function socket.udp(port, card)
    if not socket.validPort(port) or port == network.PORT then
        return nil, port == network.PORT and "Address already in use" or "Invalid port"
    end
    if socket.udp_ports[port] then
        return nil, "Address already in use"
    end
    for _, c in ipairs(card and {card} or network.netcards) do
        local ok, err = pcall(c.object.open, c.object, port)
        if not ok then
            log.warn("socket", "Could not open port ", port, " on ", c.dev.name, ": ", err)
            return nil, tostring(err)
        end
    end
    local sock = setmetatable({port = port, card = card, inbox = {}, owner = currentOwner()}, Udp)
    socket.udp_ports[port] = sock
    return sock
end

--- Network API: a message arrived on a port other than network.PORT.
function socket.receiveUdp(self, card, from, port, ...)
    local sock = self.udp_ports[port]
    if not sock or (sock.card and sock.card ~= card) then
        return
    end
    local message = table.pack(...)
    message.from, message.port = from, port
    insert(sock.inbox, message)
end

---------------------------------------------------------------------------
-- For ss and the shell

--- Every socket, as {netid, state, socket, local_port, peer, peer_port,
--- owner}. peer is nil for "any" (a listener, an unconnected UDP socket).
function socket.list(self)
    local list = {}
    local states = {connecting = "SYN-SENT", open = "ESTAB"}
    for port, listener in pairs(self.listeners) do
        insert(list, {netid = "tcp", state = "LISTEN", socket = listener, local_port = port,
                      owner = listener.owner})
    end
    for _, conn in pairs(self.connections) do
        insert(list, {netid = "tcp", state = states[conn.state] or conn.state:upper(), socket = conn,
                      local_port = conn.local_port, peer = conn.address, peer_port = conn.remote_port,
                      owner = conn.owner, card = conn.card})
    end
    for port, sock in pairs(self.udp_ports) do
        insert(list, {netid = "udp", state = sock.peer and "ESTAB" or "UNCONN", socket = sock, local_port = port,
                      peer = sock.peer, peer_port = sock.peer and port, owner = sock.owner, card = sock.card})
    end
    table.sort(list, function(a, b)
        if a.netid ~= b.netid then
            return a.netid < b.netid
        end
        return a.local_port < b.local_port
    end)
    return list
end

--- Closes every socket `owner` opened (a finished command's).
function socket.closeOwnedBy(self, owner)
    if not owner then
        return
    end
    local closing = {}
    for _, entry in ipairs(self:list()) do
        if entry.owner == owner then
            insert(closing, entry.socket)
        end
    end
    for _, sock in ipairs(closing) do
        sock:close()
    end
end

return socket
