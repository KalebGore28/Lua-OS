-- bin/ss.lua
-- ss [-tulanpH]   lists sockets, like iproute2's ss.
--
-- By default it lists connected sockets; -l lists the listening ones (and
-- UDP ports nobody is talking to yet), -a both. Addresses are shown as host
-- names, the closest thing to IP addresses here; -n shows card addresses
-- instead. Sockets come from lib/socket.lua. Each command the shell runs has
-- its own PID, shown by -p.
local command = require("command")
local network = require("network")
local socket = require("socket")

local ss = command("ss", "Show sockets.",
    "Without -l or -a, only connected sockets are shown. Lua-OS shows host names by default; -n shows network " ..
    "card addresses.")
ss:flag("-t --tcp", "Show TCP sockets.")
ss:flag("-u --udp", "Show UDP sockets.")
ss:flag("-l --listening", "Show only listening sockets.")
ss:flag("-a --all", "Show listening and connected sockets.")
ss:flag("-n --numeric", "Show card addresses instead of host names.")
ss:flag("-p --processes", "Show the program using each socket.")
ss:flag("-H --no-header", "Don't print the header line.")

--- How to show this computer's end of a socket.
local function localName(entry, numeric)
    if not entry.peer then
        return "*"
    end
    if entry.peer == "localhost" then
        return "localhost"
    end
    if numeric then
        local card = entry.card or network.netcards[1]
        return card and card.address or "localhost"
    end
    return network:hostname()
end

--- How to show the other end.
local function peerName(entry, numeric)
    if not entry.peer then
        return "*"
    end
    if numeric or entry.peer == "localhost" then
        return entry.peer
    end
    return network:nameOf(entry.peer) or entry.peer
end

--- Bytes waiting to be read (for a listener: connections waiting to be
--- accepted, as on Linux).
local function recvQ(entry)
    local sock = entry.socket
    if entry.state == "LISTEN" then
        return #sock.pending
    end
    local bytes = 0
    for _, item in ipairs(sock.inbox or {}) do
        if type(item) == "table" then
            for i = 1, item.n do
                bytes = bytes + #tostring(item[i])
            end
        else
            bytes = bytes + #item
        end
    end
    return bytes
end

local function wanted(opts, entry)
    local any_proto = not opts.tcp and not opts.udp
    if not (any_proto or (opts.tcp and entry.netid == "tcp") or (opts.udp and entry.netid == "udp")) then
        return false
    end
    local listening = entry.state == "LISTEN" or entry.state == "UNCONN"
    if opts.all then
        return true
    end
    if opts.listening then
        return listening
    end
    return not listening
end

function ss.run(opts, shell)
    local rows = {}
    if not opts.no_header then
        rows[1] = {"Netid", "State", "Recv-Q", "Send-Q", "Local Address:Port", "Peer Address:Port",
                   opts.processes and "Process" or nil}
    end
    for _, entry in ipairs(socket:list()) do
        if wanted(opts, entry) then
            local process = ""
            if opts.processes and entry.owner then
                process = ('users:(("%s",pid=%d))'):format(entry.owner.name, entry.owner.pid)
            end
            rows[#rows + 1] = {entry.netid, entry.state, tostring(recvQ(entry)), "0",
                               localName(entry, opts.numeric) .. ":" .. entry.local_port,
                               peerName(entry, opts.numeric) .. ":" .. (entry.peer_port or "*"),
                               opts.processes and process or nil}
        end
    end

    local widths = {}
    for _, row in ipairs(rows) do
        for i, cell in ipairs(row) do
            widths[i] = math.max(widths[i] or 0, #cell)
        end
    end
    for _, row in ipairs(rows) do
        local cells = {}
        for i, cell in ipairs(row) do
            cells[i] = i < #row and cell .. (" "):rep(widths[i] - #cell) or cell
        end
        shell.print((table.concat(cells, " "):gsub("%s+$", "")))
    end
end

return ss
