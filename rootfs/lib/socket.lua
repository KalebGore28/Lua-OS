-- lib/socket.lua
-- Sockets over the network card, for programs like nc.
--
-- TCP (socket.listen, socket.connect)
--   Written from RFC 9293 (TCP) and RFC 6298 (the retransmission timer). It
--   travels on FicsIt-Networks port 6, TCP's IP protocol number (ping and
--   name lookups use port 1, ICMP's). A FIN message holds at most 7 values,
--   which is exactly one segment:
--     SOURCE PORT, DESTINATION PORT, SEQ, ACK, FLAGS, WINDOW, DATA
--   FLAGS adds up FIN 1, SYN 2, RST 4, PSH 8, ACK 16, as in a real header.
--
--   What it does: the three-way handshake, the eleven connection states,
--   byte sequence numbers and acknowledgements, the receive window (flow
--   control, with a persist timer when it is zero), resending on timeout
--   with exponential backoff (Karn's algorithm, RTO from measured round
--   trips), half-close, TIME-WAIT, resets, and RFC 5961's challenge ACKs
--   against stray RST and SYN segments.
--   What it leaves out: congestion control (RFC 5681; a FIN network has no
--   congestion to avoid), TCP options (the segment size is fixed), urgent
--   data, keepalives, and a queue for segments that arrive out of order:
--   those are dropped and the sender resends from the gap (go-back-N).
--
--   Usage:
--     local socket = require("socket")
--     local server = assert(socket.listen(1234))
--     local conn = server:accept()      -- nil until a connection is ready
--     local client = assert(socket.connect(address, 1234, card))
--     -- client:connecting() until the handshake ends; then client.state is
--     -- "ESTABLISHED", or client.error says why not
--     client:send("hello\n")
--     local data = client:receive()      -- everything that arrived, or nil
--     client:eof()                       -- true once the other side closed
--     client:close()                     -- the kernel finishes the close
--
-- UDP (socket.udp)
--   FicsIt-Networks' own ports: a message to port N goes straight to the
--   cards that opened N, with no connection. They have no source port, so
--   replies go back to the same port. Plain FIN scripts that send and
--   broadcast on a port can talk to these. Ports 1 and 6 are Lua-OS's own.
--
-- Nothing here waits: call it between shell.tick()s. The main loop calls
-- socket:tick() for the timers.
local network = require("network")
local log = require("log")

local socket = {
    listeners = {}, -- [port] = listener
    connections = {}, -- ["address:remote port:local port"] = connection (a TCB)
    udp_ports = {}, -- [port] = udp socket
    FIRST_EPHEMERAL = 32768,
    LAST_EPHEMERAL = 60999,
    MSS = 1024, -- the most data in one segment
    BUFFER = 65535, -- receive buffer, so the largest window offered; also the send buffer
    BACKLOG = 128, -- connections a listener holds before they are accepted
    RTO_INITIAL = 1000, -- milliseconds (RFC 6298)
    RTO_MIN = 200, -- Linux's minimum; RFC 6298 suggests 1 s, which is slow for a game
    RTO_MAX = 30000,
    SYN_RETRIES = 5, -- resends of a SYN before "Connection timed out"
    RETRIES = 8, -- resends of data before "Connection timed out"
    MSL = 5000, -- maximum segment lifetime; TIME-WAIT lasts 2 * MSL
    FIN_TIMEOUT = 60000 -- how long a closed program's connection waits in FIN-WAIT-2 (Linux's tcp_fin_timeout)
}

local insert, remove, concat = table.insert, table.remove, table.concat
local floor, min, max, abs = math.floor, math.min, math.max, math.abs
local millis = computer.millis
local next_ephemeral = socket.FIRST_EPHEMERAL
local loopback = {} -- segments to this computer, delivered by tick()

-- Flags
local F_FIN, F_SYN, F_RST, F_PSH, F_ACK = 1, 2, 4, 8, 16

local function has(flags, bit)
    return floor(flags / bit) % 2 == 1
end

-- Sequence numbers count bytes modulo 2^32 and are compared as in RFC 9293
-- (a < b if b is less than 2^31 ahead).
local MOD, HALF = 4294967296, 2147483648

local function seqAdd(a, n)
    return (a + n) % MOD
end

--- How far b is ahead of a.
local function seqDiff(b, a)
    return (b - a) % MOD
end

local function seqLt(a, b)
    local d = (b - a) % MOD
    return d ~= 0 and d < HALF
end

local function seqLe(a, b)
    return a == b or seqLt(a, b)
end

--- True if start <= x < start + size.
local function inWindow(x, start, size)
    return seqLe(start, x) and seqLt(x, seqAdd(start, size))
end

--- An initial sequence number. RFC 9293 asks for a clock that ticks every
--- 4 microseconds (250 per millisecond) plus something unpredictable.
local function newIss()
    local noise = 0
    pcall(function()
        noise = math.random(0, 65535)
    end)
    return (floor(millis()) * 250 + noise) % MOD
end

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

--- Sends one segment. To this computer it goes through `loopback`, like
--- Linux's lo interface, and comes from "localhost".
local function transmit(card, address, source, dest, seq, ack, flags, window, data)
    if isLocal(address) then
        insert(loopback, {card, source, dest, seq, ack, flags, window, data})
        return true
    end
    card = card or network.netcards[1]
    if not card then
        return false, "Network is unreachable"
    end
    local obj, ok, err = card.object, nil, nil
    if data and data ~= "" then
        ok, err = pcall(obj.send, obj, address, network.TCP_PORT, source, dest, seq, ack, flags, window, data)
    else
        ok, err = pcall(obj.send, obj, address, network.TCP_PORT, source, dest, seq, ack, flags, window)
    end
    if not ok then
        return false, tostring(err)
    end
    return true
end

---------------------------------------------------------------------------
-- Connections (transmission control blocks)

local Connection = {}
Connection.__index = Connection

local function newTcb(card, address, remote_port, local_port, owner)
    local iss = newIss()
    local tcb = setmetatable({
        owner = owner,
        card = card,
        address = address,
        remote_port = remote_port,
        local_port = local_port,
        state = "CLOSED",
        -- send side
        iss = iss,
        snd_una = iss, -- oldest unacknowledged
        snd_nxt = iss, -- next to send
        snd_max = iss, -- highest sent so far (snd_nxt goes back on a resend)
        snd_wnd = 0,
        snd_wl1 = 0,
        snd_wl2 = 0,
        sendbuf = "", -- unacknowledged and unsent data, starting at buf_seq
        buf_seq = seqAdd(iss, 1),
        fin_wanted = false, -- close() was called; send FIN after the data
        fin_seq = nil, -- the FIN's sequence number, once sent
        fin_sent = false,
        -- receive side
        irs = 0,
        rcv_nxt = 0,
        recvbuf = {},
        recv_bytes = 0,
        advertised = socket.BUFFER, -- the window last told to the other side
        peer_fin = false,
        -- timers (RFC 6298)
        rto = socket.RTO_INITIAL,
        srtt = nil,
        rttvar = nil,
        rtt_seq = nil, -- the segment being timed: its ack number...
        rtt_time = nil, -- ...and when it was sent
        timer = nil, -- when the retransmission, persist or TIME-WAIT timer fires
        persist = false,
        probe = false,
        retries = 0,
        error = nil
    }, Connection)
    socket.connections[key(address, remote_port, local_port)] = tcb
    return tcb
end

local function rcvWindow(tcb)
    return max(0, socket.BUFFER - tcb.recv_bytes)
end

local function emit(tcb, seq, ack, flags, data)
    local window = rcvWindow(tcb)
    tcb.advertised = window
    return transmit(tcb.card, tcb.address, tcb.local_port, tcb.remote_port, seq, ack, flags, window, data)
end

local function sendAck(tcb)
    emit(tcb, tcb.snd_nxt, tcb.rcv_nxt, F_ACK)
end

local function sendRst(card, address, source, dest, seq, ack, flags)
    transmit(card, address, source, dest, seq, ack, flags, 0)
end

--- Forgets a connection (it is CLOSED).
local function drop(tcb)
    tcb.state, tcb.timer = "CLOSED", nil
    local k = key(tcb.address, tcb.remote_port, tcb.local_port)
    if socket.connections[k] == tcb then
        socket.connections[k] = nil
    end
    local listener = tcb.listener
    if listener then
        for i = #listener.queue, 1, -1 do
            if listener.queue[i] == tcb then
                remove(listener.queue, i)
            end
        end
    end
end

local function fail(tcb, err)
    tcb.error = tcb.error or err
    drop(tcb)
end

--- Sends a reset and forgets the connection (an abort).
local function abort(tcb)
    if tcb.state ~= "SYN-SENT" and tcb.state ~= "TIME-WAIT" and tcb.state ~= "CLOSED" then
        sendRst(tcb.card, tcb.address, tcb.local_port, tcb.remote_port, tcb.snd_nxt, 0, F_RST)
    end
    drop(tcb)
end

local function enterTimeWait(tcb)
    tcb.state = "TIME-WAIT"
    tcb.timer, tcb.persist = millis() + 2 * socket.MSL, false
end

--- Sends SYN (active open) or SYN,ACK (passive), and times it.
local function sendSyn(tcb, with_ack)
    emit(tcb, tcb.iss, with_ack and tcb.rcv_nxt or 0, F_SYN + (with_ack and F_ACK or 0))
    tcb.snd_nxt = seqAdd(tcb.iss, 1)
    if seqLt(tcb.snd_max, tcb.snd_nxt) then
        tcb.snd_max = tcb.snd_nxt
    end
    local now = millis()
    if tcb.retries == 0 then
        tcb.rtt_seq, tcb.rtt_time = tcb.snd_nxt, now
    end
    tcb.timer = now + tcb.rto
end

-- States in which data (and then the FIN) may go out.
local SENDING = {
    ["ESTABLISHED"] = true,
    ["CLOSE-WAIT"] = true,
    ["FIN-WAIT-1"] = true,
    ["CLOSING"] = true,
    ["LAST-ACK"] = true
}

--- Sends what the window allows, then the FIN if close() was called. With
--- `ack`, sends a bare ACK if nothing else went out.
local function output(tcb, ack)
    local sent = false
    local now = millis()
    if SENDING[tcb.state] and not tcb.fin_sent then
        while true do
            local offset = seqDiff(tcb.snd_nxt, tcb.buf_seq)
            local unsent = #tcb.sendbuf - offset
            if unsent <= 0 then
                break
            end
            local usable = tcb.snd_wnd - seqDiff(tcb.snd_nxt, tcb.snd_una)
            local probing = tcb.probe and usable <= 0
            if tcb.probe then
                usable, tcb.probe = max(usable, 1), false -- a window probe: one byte
            end
            if usable <= 0 then
                break
            end
            local len = min(socket.MSS, usable, unsent)
            local last = offset + len == #tcb.sendbuf
            emit(tcb, tcb.snd_nxt, tcb.rcv_nxt, F_ACK + (last and F_PSH or 0), tcb.sendbuf:sub(offset + 1, offset + len))
            tcb.snd_nxt = seqAdd(tcb.snd_nxt, len)
            if not tcb.rtt_seq and tcb.retries == 0 and not probing then
                -- Time this segment (not a probe: its answer waits on the reader).
                tcb.rtt_seq, tcb.rtt_time = tcb.snd_nxt, now
            end
            sent = true
        end
        if tcb.fin_wanted and seqDiff(tcb.snd_nxt, tcb.buf_seq) == #tcb.sendbuf then
            tcb.fin_seq = tcb.snd_nxt
            emit(tcb, tcb.snd_nxt, tcb.rcv_nxt, F_FIN + F_ACK)
            tcb.snd_nxt = seqAdd(tcb.snd_nxt, 1)
            tcb.fin_sent = true
            sent = true
        end
    end
    if seqLt(tcb.snd_max, tcb.snd_nxt) then
        tcb.snd_max = tcb.snd_nxt
    end
    if sent then
        if not tcb.timer or tcb.persist then
            tcb.timer, tcb.persist = now + tcb.rto, false
        end
    elseif ack then
        sendAck(tcb)
    end
    -- Data waiting, a zero window and nothing in flight: the persist timer
    -- sends a probe now and then, in case the window update got lost.
    if not tcb.timer and SENDING[tcb.state] and tcb.snd_wnd == 0 and tcb.snd_una == tcb.snd_nxt and
        seqDiff(tcb.snd_nxt, tcb.buf_seq) < #tcb.sendbuf then
        tcb.timer, tcb.persist = now + tcb.rto, true
    end
end

--- RTO from SRTT and RTTVAR (RFC 6298 2.3). G, the clock granularity, is
--- one tick of the main loop: 50 ms.
local function computeRto(tcb)
    tcb.rto = min(socket.RTO_MAX, max(socket.RTO_MIN, tcb.srtt + max(50, 4 * tcb.rttvar)))
end

--- Updates SRTT, RTTVAR and RTO from one round trip (RFC 6298 2.2-2.4).
local function sampleRtt(tcb, rtt)
    if not tcb.srtt then
        tcb.srtt, tcb.rttvar = rtt, rtt / 2
    else
        tcb.rttvar = 0.75 * tcb.rttvar + 0.25 * abs(tcb.srtt - rtt)
        tcb.srtt = 0.875 * tcb.srtt + 0.125 * rtt
    end
    computeRto(tcb)
end

--- An acknowledgement of new data (SND.UNA < ack <= SND.MAX) arrived.
local function onAck(tcb, ack, now)
    if seqLt(tcb.buf_seq, ack) then
        local n = min(#tcb.sendbuf, seqDiff(ack, tcb.buf_seq))
        tcb.sendbuf = tcb.sendbuf:sub(n + 1)
        tcb.buf_seq = seqAdd(tcb.buf_seq, n)
    end
    tcb.snd_una = ack
    if seqLt(tcb.snd_nxt, ack) then
        tcb.snd_nxt = ack -- a resend was overtaken by the original's ACK
    end
    if tcb.rtt_seq and seqLe(tcb.rtt_seq, ack) then
        sampleRtt(tcb, now - tcb.rtt_time)
        tcb.rtt_seq = nil
    elseif tcb.retries > 0 and tcb.srtt then
        computeRto(tcb) -- new data got through: undo the backoff, as Linux does
    end
    tcb.retries, tcb.persist = 0, false
    if tcb.snd_una == tcb.snd_max then
        tcb.timer = nil -- everything acknowledged
    else
        tcb.timer = now + tcb.rto
    end
end

--- True once the FIN we sent is acknowledged.
local function finAcked(tcb)
    return tcb.fin_sent and tcb.fin_seq ~= nil and seqLt(tcb.fin_seq, tcb.snd_una)
end

--- A timer fired: resend (with backoff), probe a zero window, or end
--- TIME-WAIT.
local function onTimer(tcb, now)
    tcb.timer = nil
    if tcb.state == "TIME-WAIT" or tcb.state == "FIN-WAIT-2" then
        drop(tcb)
        return
    end
    if tcb.persist then
        tcb.persist, tcb.probe = false, true
        tcb.rto = min(tcb.rto * 2, socket.RTO_MAX)
        output(tcb)
        if not tcb.timer then
            tcb.timer = now + tcb.rto
        end
        return
    end
    tcb.retries = tcb.retries + 1
    local synchronizing = tcb.state == "SYN-SENT" or tcb.state == "SYN-RECEIVED"
    if tcb.retries > (synchronizing and socket.SYN_RETRIES or socket.RETRIES) then
        log.info("socket", "Connection to ", tcb.address, ":", tcb.remote_port, " timed out")
        fail(tcb, "Connection timed out")
        return
    end
    tcb.rto = min(tcb.rto * 2, socket.RTO_MAX) -- back off (RFC 6298 5.5)
    tcb.rtt_seq = nil -- Karn: don't time resent segments
    if tcb.state == "SYN-SENT" then
        sendSyn(tcb, false)
    elseif tcb.state == "SYN-RECEIVED" then
        sendSyn(tcb, true)
    else
        -- Go back to the oldest unacknowledged byte and send again.
        tcb.snd_nxt = tcb.snd_una
        if tcb.fin_sent and not finAcked(tcb) then
            tcb.fin_sent = false
        end
        output(tcb)
        if not tcb.timer then
            tcb.timer = now + tcb.rto
        end
    end
end

---------------------------------------------------------------------------
-- The user side of a connection

--- True while the handshake is going on.
function Connection.connecting(self)
    return self.state == "SYN-SENT" or self.state == "SYN-RECEIVED"
end

--- True if data can still be sent.
function Connection.canSend(self)
    return not self.fin_wanted and
               (self.state == "ESTABLISHED" or self.state == "CLOSE-WAIT" or self:connecting())
end

--- Queues text to send. Returns false and an error if the connection can't
--- send any more.
function Connection.send(self, data)
    if not self:canSend() then
        return false, self.error or "Broken pipe"
    end
    data = tostring(data)
    if #self.sendbuf + #data > socket.BUFFER then
        return false, "No buffer space available"
    end
    self.sendbuf = self.sendbuf .. data
    output(self)
    return true
end

--- How many more bytes send() can queue now (0 when the buffer is full).
function Connection.writable(self)
    if not self:canSend() then
        return 0
    end
    return math.max(0, socket.BUFFER - #self.sendbuf)
end

--- Everything that has arrived and not been read, or nil.
function Connection.receive(self)
    if self.recv_bytes == 0 then
        return nil
    end
    local data = concat(self.recvbuf)
    self.recvbuf, self.recv_bytes = {}, 0
    -- Tell the other side the window opened, if it had (nearly) closed.
    if self.state ~= "CLOSED" and self.advertised < socket.MSS then
        sendAck(self)
    end
    return data
end

--- True once the other side has closed and everything it sent was read.
function Connection.eof(self)
    return (self.peer_fin or self.state == "CLOSED") and self.recv_bytes == 0
end

--- Closes the connection. Data already queued is still sent; the kernel
--- finishes the close (FIN-WAIT, TIME-WAIT) after the program is gone.
function Connection.close(self)
    self.owner = nil
    if self.listener then
        self.listener = nil
    end
    if self.recv_bytes > 0 and self.state ~= "CLOSED" then
        -- Unread data: Linux resets the connection rather than lose it quietly.
        abort(self)
        return
    end
    local state = self.state
    if state == "SYN-SENT" then
        drop(self)
    elseif state == "SYN-RECEIVED" or state == "ESTABLISHED" then
        self.fin_wanted, self.state = true, "FIN-WAIT-1"
        output(self)
    elseif state == "CLOSE-WAIT" then
        self.fin_wanted, self.state = true, "LAST-ACK"
        output(self)
    end
    self.orphan = true
end

--- Resets the connection at once.
function Connection.abort(self)
    self.owner = nil
    abort(self)
end

--- Starts connecting to `port` on `address`. connecting() is true until the
--- handshake ends: then the state is ESTABLISHED, or `error` says why not.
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
    local tcb = newTcb(card, address, port, local_port, currentOwner())
    tcb.state = "SYN-SENT"
    sendSyn(tcb, false)
    return tcb
end

---------------------------------------------------------------------------
-- Listeners

local Listener = {}
Listener.__index = Listener

--- The oldest connection that finished its handshake, or nil.
function Listener.accept(self)
    local tcb = remove(self.queue, 1)
    if tcb then
        tcb.listener = nil
        tcb.owner = currentOwner() or self.owner
    end
    return tcb
end

--- Stops listening. Connections not accepted yet are reset; accepted ones
--- stay open.
function Listener.close(self)
    if socket.listeners[self.port] == self then
        socket.listeners[self.port] = nil
    end
    local pending = {}
    for _, tcb in pairs(socket.connections) do
        if tcb.listener == self then
            insert(pending, tcb)
        end
    end
    for _, tcb in ipairs(pending) do
        abort(tcb)
    end
    self.queue = {}
end

--- Listens for connections on `port`.
function socket.listen(port)
    if not socket.validPort(port) then
        return nil, "Invalid port"
    end
    if socket.listeners[port] then
        return nil, "Address already in use"
    end
    local listener = setmetatable({port = port, queue = {}, owner = currentOwner()}, Listener)
    socket.listeners[port] = listener
    return listener
end

--- Connections being set up or waiting for accept() on `listener`.
local function backlog(listener)
    local n = 0
    for _, tcb in pairs(socket.connections) do
        if tcb.listener == listener then
            n = n + 1
        end
    end
    return n
end

---------------------------------------------------------------------------
-- Segment arrives (RFC 9293 3.10.7)

--- Network API: a segment arrived on the TCP port.
function socket.receiveSegment(self, card, from, src, dst, seq, ack, flags, window, data)
    if type(src) ~= "number" or type(dst) ~= "number" or type(seq) ~= "number" or type(ack) ~= "number" or
        type(flags) ~= "number" then
        return
    end
    seq, ack, flags = floor(seq) % MOD, floor(ack) % MOD, floor(flags)
    window = max(0, floor(tonumber(window) or 0))
    data = data ~= nil and tostring(data) or ""
    local syn, fin, rst, has_ack = has(flags, F_SYN), has(flags, F_FIN), has(flags, F_RST), has(flags, F_ACK)
    local now = millis()

    local tcb = self.connections[key(from, src, dst)]
    if not tcb then
        local listener = self.listeners[dst]
        if not listener then
            -- CLOSED: answer anything but a reset with a reset.
            if rst then
                return
            end
            if has_ack then
                sendRst(card, from, dst, src, ack, 0, F_RST)
            else
                local len = #data + (syn and 1 or 0) + (fin and 1 or 0)
                sendRst(card, from, dst, src, 0, seqAdd(seq, len), F_RST + F_ACK)
            end
            return
        end
        -- LISTEN
        if rst then
            return
        end
        if has_ack then
            sendRst(card, from, dst, src, ack, 0, F_RST)
            return
        end
        if not syn or backlog(listener) >= self.BACKLOG then
            return -- a full backlog drops the SYN; the other side will resend it
        end
        tcb = newTcb(card, from, src, dst, listener.owner)
        tcb.listener = listener
        tcb.irs, tcb.rcv_nxt = seq, seqAdd(seq, 1)
        tcb.snd_wnd, tcb.snd_wl1 = window, seq
        tcb.state = "SYN-RECEIVED"
        sendSyn(tcb, true)
        return
    end

    if tcb.state == "SYN-SENT" then
        if has_ack and (seqLe(ack, tcb.iss) or seqLt(tcb.snd_max, ack)) then
            if not rst then
                sendRst(card, from, dst, src, ack, 0, F_RST)
            end
            return
        end
        if rst then
            if has_ack then
                fail(tcb, "Connection refused")
            end
            return
        end
        if not syn then
            return
        end
        tcb.irs, tcb.rcv_nxt = seq, seqAdd(seq, 1)
        if has_ack then
            onAck(tcb, ack, now)
        end
        if seqLt(tcb.iss, tcb.snd_una) then
            tcb.state = "ESTABLISHED"
            tcb.snd_wnd, tcb.snd_wl1, tcb.snd_wl2 = window, seq, ack
            output(tcb, true)
        else
            tcb.state = "SYN-RECEIVED" -- both sides opened at once
            sendSyn(tcb, true)
        end
        return
    end

    -- 1. Is the sequence number acceptable?
    local rwnd = rcvWindow(tcb)
    local seglen = #data + (syn and 1 or 0) + (fin and 1 or 0)
    local acceptable
    if seglen == 0 then
        acceptable = rwnd == 0 and seq == tcb.rcv_nxt or rwnd > 0 and inWindow(seq, tcb.rcv_nxt, rwnd)
    else
        acceptable = rwnd > 0 and
                         (inWindow(seq, tcb.rcv_nxt, rwnd) or inWindow(seqAdd(seq, seglen - 1), tcb.rcv_nxt, rwnd))
    end
    if not acceptable then
        if not rst then
            sendAck(tcb)
        end
        return
    end

    -- 2. RST: only an exact match resets (RFC 5961 3.2); others get a
    -- challenge ACK.
    if rst then
        if seq ~= tcb.rcv_nxt then
            sendAck(tcb)
        elseif tcb.state == "SYN-RECEIVED" and tcb.listener then
            drop(tcb) -- back to listening
        elseif tcb.state == "CLOSING" or tcb.state == "LAST-ACK" or tcb.state == "TIME-WAIT" then
            drop(tcb)
        else
            fail(tcb, tcb.state == "SYN-RECEIVED" and "Connection refused" or "Connection reset by peer")
        end
        return
    end

    -- 4. A SYN here is a challenge ACK (RFC 5961 4.2).
    if syn then
        sendAck(tcb)
        return
    end

    -- 5. ACK
    if not has_ack then
        return
    end
    if tcb.state == "SYN-RECEIVED" then
        if seqLt(tcb.snd_una, ack) and seqLe(ack, tcb.snd_max) then
            tcb.state = "ESTABLISHED"
            tcb.snd_wnd, tcb.snd_wl1, tcb.snd_wl2 = window, seq, ack
            onAck(tcb, ack, now)
            if tcb.listener then
                insert(tcb.listener.queue, tcb)
            end
        else
            sendRst(card, from, dst, src, ack, 0, F_RST)
            return
        end
    end
    if seqLt(tcb.snd_max, ack) then
        sendAck(tcb) -- acknowledges something never sent
        return
    end
    if seqLt(tcb.snd_una, ack) then
        onAck(tcb, ack, now)
    end
    if seqLe(tcb.snd_una, ack) and (seqLt(tcb.snd_wl1, seq) or (tcb.snd_wl1 == seq and seqLe(tcb.snd_wl2, ack))) then
        tcb.snd_wnd, tcb.snd_wl1, tcb.snd_wl2 = window, seq, ack
        if window > 0 and tcb.persist then
            tcb.persist, tcb.timer = false, nil
        end
        if window == 0 and tcb.snd_una ~= tcb.snd_max and seqDiff(tcb.snd_max, tcb.snd_una) <= 1 then
            -- The answer to a window probe: the other side is there, it just
            -- isn't reading. Keep probing; that isn't a failed resend.
            tcb.snd_nxt, tcb.retries, tcb.rtt_seq = tcb.snd_una, 0, nil
            tcb.timer, tcb.persist = now + tcb.rto, true
        end
    end
    if tcb.state == "FIN-WAIT-1" and finAcked(tcb) then
        tcb.state = "FIN-WAIT-2"
        if tcb.orphan then
            tcb.timer = now + socket.FIN_TIMEOUT -- don't wait forever for the other side
        end
    elseif tcb.state == "CLOSING" and finAcked(tcb) then
        enterTimeWait(tcb)
        return
    elseif tcb.state == "LAST-ACK" and finAcked(tcb) then
        drop(tcb)
        return
    elseif tcb.state == "TIME-WAIT" then
        if fin then
            sendAck(tcb) -- the FIN was resent: our ACK got lost
            enterTimeWait(tcb)
        end
        return
    end

    -- 7. Data, in order only.
    local need_ack = false
    local fin_at = seqAdd(seq, #data)
    if #data > 0 then
        need_ack = true
        if tcb.state == "ESTABLISHED" or tcb.state == "FIN-WAIT-1" or tcb.state == "FIN-WAIT-2" then
            if seqLt(seq, tcb.rcv_nxt) then
                data = data:sub(seqDiff(tcb.rcv_nxt, seq) + 1) -- already have the start
                seq = tcb.rcv_nxt
            end
            if seq == tcb.rcv_nxt and #data > 0 then
                if tcb.orphan then
                    abort(tcb) -- data for a program that closed: like Linux, reset
                    return
                end
                local take = min(#data, rcvWindow(tcb))
                if take > 0 then
                    insert(tcb.recvbuf, data:sub(1, take))
                    tcb.recv_bytes = tcb.recv_bytes + take
                    tcb.rcv_nxt = seqAdd(tcb.rcv_nxt, take)
                end
            end
        end
    end

    -- 8. FIN, once everything before it has arrived.
    if fin then
        need_ack = true
        if fin_at == tcb.rcv_nxt and not tcb.peer_fin then
            tcb.rcv_nxt = seqAdd(tcb.rcv_nxt, 1)
            tcb.peer_fin = true
            if tcb.state == "ESTABLISHED" or tcb.state == "SYN-RECEIVED" then
                tcb.state = "CLOSE-WAIT"
            elseif tcb.state == "FIN-WAIT-1" then
                if finAcked(tcb) then
                    enterTimeWait(tcb)
                else
                    tcb.state = "CLOSING"
                end
            elseif tcb.state == "FIN-WAIT-2" then
                enterTimeWait(tcb)
            end
        end
    end
    output(tcb, need_ack)
end

--- Runs the timers and delivers segments sent to this computer. The main
--- loop calls it once per tick.
function socket.tick(self)
    local delivered = 0
    while #loopback > 0 and delivered < 1000 do
        local s = remove(loopback, 1)
        self:receiveSegment(s[1], "localhost", s[2], s[3], s[4], s[5], s[6], s[7], s[8])
        delivered = delivered + 1
    end
    local now = millis()
    local due = {}
    for _, tcb in pairs(self.connections) do
        if tcb.timer and now >= tcb.timer then
            insert(due, tcb)
        end
    end
    for _, tcb in ipairs(due) do
        if tcb.timer and tcb.state ~= "CLOSED" then
            onTimer(tcb, now)
        end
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
    if not socket.validPort(port) then
        return nil, "Invalid port"
    end
    if port == network.PORT or port == network.TCP_PORT then
        return nil, "Address already in use" -- Lua-OS's own (ICMP and TCP)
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

--- Network API: a message arrived on a port that isn't Lua-OS's own.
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
---------------------------------------------------------------------------
-- For ss and the shell

-- What ss calls the states.
local SS_STATES = {["ESTABLISHED"] = "ESTAB", ["SYN-RECEIVED"] = "SYN-RECV"}

--- Every socket, as {netid, state, socket, local_port, peer, peer_port,
--- owner, card, recv_q, send_q}. peer is nil for "any" (a listener, an
--- unconnected UDP socket).
function socket.list(self)
    local list = {}
    for port, listener in pairs(self.listeners) do
        insert(list, {netid = "tcp", state = "LISTEN", socket = listener, local_port = port,
                      owner = listener.owner, recv_q = #listener.queue, send_q = self.BACKLOG})
    end
    for _, tcb in pairs(self.connections) do
        insert(list, {netid = "tcp", state = SS_STATES[tcb.state] or tcb.state, socket = tcb,
                      local_port = tcb.local_port, peer = tcb.address, peer_port = tcb.remote_port,
                      owner = tcb.owner, card = tcb.card, recv_q = tcb.recv_bytes, send_q = #tcb.sendbuf})
    end
    for port, sock in pairs(self.udp_ports) do
        local bytes = 0
        for _, message in ipairs(sock.inbox) do
            for i = 1, message.n do
                bytes = bytes + #tostring(message[i])
            end
        end
        insert(list, {netid = "udp", state = sock.peer and "ESTAB" or "UNCONN", socket = sock, local_port = port,
                      peer = sock.peer, peer_port = sock.peer and port, owner = sock.owner, card = sock.card,
                      recv_q = bytes, send_q = 0})
    end
    table.sort(list, function(a, b)
        if a.netid ~= b.netid then
            return a.netid < b.netid
        end
        if a.local_port ~= b.local_port then
            return a.local_port < b.local_port
        end
        return tostring(a.peer_port or "") < tostring(b.peer_port or "")
    end)
    return list
end

--- Closes every socket `owner` opened (a finished command's), as Linux
--- closes a finished program's files.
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
