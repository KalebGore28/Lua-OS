-- lib/network.lua
local objects = require("objects")
local log = require("log")
local hostnameLib = require("hostname")
local networkLib = {
    netcards = {},
    neighbours = {},
    max_app_ports = 10,
    max_app_connections = 10
}

-- Local Functions --
local concat, insert, remove, listen, ignore = table.concat, table.insert, table.remove, event.listen, event.ignore
local millis = computer.millis
---------------------

-- The network subsystem. The network_card driver hands it cards, which are
-- named eth0, eth1, ...
--
-- A network card can only reach cards on the same in-game network, so this
-- is the computer's LAN. FicsIt-Networks has no IP: a card is reached by its
-- address (its UUID), which plays the part of a MAC address. Computers find
-- each other by host name instead, the way mDNS or ARP do on Linux:
--
--   - Every Lua-OS computer listens on PORT. The first value of each message
--     there says what it is:
--       "who-has", NAME, SENDER_NAME   broadcast: which card is NAME?
--       "is-at", NAME                  the answer, sent back to the asker; also
--                                      broadcast at boot to announce a computer
--       "echo-request", ID, SEQ        ping; answered with an echo-reply
--       "echo-reply", ID, SEQ
--       "who-is-there", ID, SENDER_NAME
--                                      broadcast: every computer answers
--                                      (scan(); sent at boot too)
--       "here", ID, NAME, VERSION, BUILD, PORTS
--                                      the answer: its Lua-OS version and
--                                      build, and the TCP ports it listens
--                                      on ("22 873"), named in /etc/services
--   - Port TCP_PORT (6) carries TCP, handled by lib/socket.lua; any other
--     port is a program's UDP socket.
--   - What is learned is kept in self.neighbours (see `ip neigh`).
--   - /etc/hosts can name addresses by hand: "ADDRESS NAME [ALIASES...]".
--
-- self.netcards: {dev, object, nick, sockets = {[port] = {process = process}}}
-- self.neighbours: {name, address, card, updated}, newest first; computers
-- that answered a scan also have version, build and ports (a list).
--
-- Programs that talk to other computers find them here, not with their own
-- broadcasts: resolve() for one name, scan() for every computer (and what it
-- serves), names() for completion. A server needs nothing more than to
-- listen on its port: scans report it.

-- The ports Lua-OS's own traffic uses, numbered like IP protocols: 1 (ICMP)
-- for name lookups and ping, 6 for TCP (lib/socket.lua).
networkLib.PORT = 1
networkLib.TCP_PORT = 6
-- A neighbour not heard from for this long is shown as STALE.
networkLib.REACHABLE_MS = 30000
-- How long a scan waits for answers.
networkLib.SCAN_MS = 1000

-- Replies to pings, by "ID:SEQ": the computer.millis() they arrived at.
local replies = {}
-- The last ping ID handed out.
local last_id = 0
-- Scans waiting for answers, by ID: {[address] = neighbour entry}.
local scans = {}

--- True if `name` can be a host name (see lib/hostname.lua).
networkLib.validName = hostnameLib.valid

--- Reads a whole (small) file, or returns nil.
local function readFile(path)
    if not filesystem.isFile(path) then
        return nil
    end
    local ok, text = pcall(function()
        local f = filesystem.open(path, "r")
        local data = f:read(65536)
        f:close()
        return data
    end)
    return ok and text or nil
end

--- The host name (see lib/hostname.lua). `hostname NAME` changes it until
--- the next boot.
---@return string
function networkLib.hostname(self)
    if not self.name then
        self.name = hostnameLib.read()
    end
    return self.name
end

--- Changes the host name until the next boot, and tells the network.
---@param name string
---@return boolean, string|nil
function networkLib.setHostname(self, name)
    if not self.validName(name) then
        return false, "the specified hostname is invalid"
    end
    self.name = name
    self:announce()
    log.info("net", "Host name set to ", name)
    return true
end

--- Sends one message on PORT from every card. Errors (like a card that was
--- just removed) are logged, not raised.
local function broadcastAll(self, ...)
    for _, card in ipairs(self.netcards) do
        local ok, err = pcall(card.object.broadcast, card.object, self.PORT, ...)
        if not ok then
            log.warn("net", "Could not broadcast on ", card.dev.name, ": ", err)
        end
    end
end

--- Tells every computer on the network this computer's name.
function networkLib.announce(self)
    broadcastAll(self, "is-at", self:hostname())
end

--- Driver API: a network card was found.
---@param dev table the device from lib/devices.lua
function networkLib.addCard(self, dev)
    local card = dev.object
    card:closeAll()
    card:open(self.PORT)
    card:open(self.TCP_PORT)
    listen(card)
    local has_id, id = pcall(function()
        return card.id
    end)
    local entry = {
        dev = dev,
        object = card,
        nick = card.nick,
        address = has_id and id or nil,
        sockets = {}
    }
    insert(self.netcards, entry)
    -- Name the card in-game after the computer, so it can be told apart.
    pcall(function()
        card.nick = concat({dev.name, ": ", computer.getInstance().hash})
    end)
    log.status("OK", "net", "Found Network Card ", dev.name)
    -- Tell the network this computer is here and learn who else is: every
    -- computer learns this one's name from the question, and answers.
    -- (is-at is for computers from before build 63, which don't know
    -- who-is-there.)
    pcall(card.broadcast, card, self.PORT, "is-at", self:hostname())
    pcall(card.broadcast, card, self.PORT, "who-is-there", self:newId(), self:hostname())
end

--- Driver API: a network card is gone.
function networkLib.removeCard(self, dev)
    for i, card in ipairs(self.netcards) do
        if objects.same(card.object, dev.object) then
            pcall(ignore, dev.object)
            remove(self.netcards, i)
            for j = #self.neighbours, 1, -1 do
                if self.neighbours[j].card == card then
                    remove(self.neighbours, j)
                end
            end
            log.status("WARN", "net", "Network Card ", dev.name, " was removed")
            return
        end
    end
end

--- The card a device belongs to, or nil.
local function cardOf(self, dev)
    for _, card in ipairs(self.netcards) do
        if card.dev == dev then
            return card
        end
    end
    return nil
end

--- The neighbour entry for `name` (case doesn't matter), or nil.
function networkLib.neighbour(self, name)
    name = name:lower()
    for _, n in ipairs(self.neighbours) do
        if n.name:lower() == name then
            return n
        end
    end
    return nil
end

--- Remembers that `name` is at `address`, reached through `card`. `info`
--- ({version, build, ports}, from a scan answer) is kept until the next one.
local function learn(self, name, address, card, info)
    if not self.validName(name) then
        return
    end
    if name:lower() == self:hostname():lower() then
        log.warn("net", "Another computer (", address, ") also uses the name ", name)
        return
    end
    local n = self:neighbour(name)
    if n and n.address ~= address then
        log.warn("net", name, " moved from ", n.address, " to ", address)
        n = nil
    end
    -- One entry per name and one per card: a renamed computer loses its old
    -- name.
    for i = #self.neighbours, 1, -1 do
        local other = self.neighbours[i]
        if other == n or other.address == address then
            remove(self.neighbours, i)
        end
    end
    local entry = {name = name, address = address, card = card, updated = millis()}
    info = info or n
    if info then
        entry.version, entry.build, entry.ports = info.version, info.build, info.ports
    end
    insert(self.neighbours, 1, entry)
    return entry
end

--- The TCP ports this computer listens on, as "22 873".
local function listeningPorts()
    local ok, socket = pcall(require, "socket")
    local ports = {}
    if ok then
        for port in pairs(socket.listeners) do
            insert(ports, port)
        end
    end
    table.sort(ports)
    return concat(ports, " ")
end

--- "22 873" as {22, 873}.
local function parsePorts(text)
    local ports = {}
    for word in tostring(text or ""):gmatch("%d+") do
        insert(ports, tonumber(word))
    end
    return ports
end

--- Answers a who-is-there from `from`.
local function answerScan(self, card, from, id)
    local ok, release = pcall(require, "release")
    local info = ok and release.read("/") or {}
    pcall(card.object.send, card.object, from, self.PORT, "here", id, self:hostname(),
        tostring(info.VERSION_ID or "-"), tonumber(info.BUILD_ID) or 0, listeningPorts())
end

--- Forgets every neighbour (`ip neigh flush`).
function networkLib.flush(self)
    self.neighbours = {}
end

--- Driver API: a NetworkMessage arrived on `dev`.
---@param dev table
---@param from string the sending card's address
---@param port number
function networkLib.receive(self, dev, from, port, ...)
    local card = cardOf(self, dev)
    if not card then
        return
    end
    -- FicsIt-Networks hands a broadcast back to the card that sent it. That
    -- is this computer talking to itself, not another computer: ignore it.
    -- (Traffic to localhost never goes through a card; see echo() and
    -- lib/socket.lua.)
    if self:isLocal(from) then
        return
    end
    if port == self.TCP_PORT then
        require("socket"):receiveSegment(card, from, ...)
        return
    elseif port ~= self.PORT then
        -- Any other port is a program's (UDP, see lib/socket.lua).
        require("socket"):receiveUdp(card, from, port, ...)
        return
    end
    local kind, a, b = ...
    -- Anything heard from a known neighbour shows it is still there.
    for _, n in ipairs(self.neighbours) do
        if n.address == from then
            n.updated = millis()
        end
    end
    if kind == "who-has" then
        if type(b) == "string" then
            learn(self, b, from, card)
        end
        if type(a) == "string" and a:lower() == self:hostname():lower() then
            pcall(card.object.send, card.object, from, self.PORT, "is-at", self:hostname())
        end
    elseif kind == "is-at" then
        if type(a) == "string" then
            learn(self, a, from, card)
        end
    elseif kind == "who-is-there" then
        if type(b) == "string" then
            learn(self, b, from, card)
        end
        answerScan(self, card, from, a)
    elseif kind == "here" then
        local version, build, ports = select(4, ...)
        if type(b) == "string" then
            local entry = learn(self, b, from, card, {
                version = tostring(version or "-"),
                build = tonumber(build) or 0,
                ports = parsePorts(ports)
            })
            local scan = scans[a]
            if entry and scan then
                scan[from] = entry
            end
        end
    elseif kind == "echo-request" then
        pcall(card.object.send, card.object, from, self.PORT, "echo-reply", a, b)
    elseif kind == "echo-reply" then
        replies[tostring(a) .. ":" .. tostring(b)] = millis()
    end
end

--- Asks every computer which card has `name`. The answer arrives later; look
--- for it with self:neighbour(name).
function networkLib.query(self, name)
    broadcastAll(self, "who-has", name, self:hostname())
end

--- Asks every computer on the network who is there, waiting `ms` (SCAN_MS
--- by default) with `tick` (false to stop: Ctrl+C). Only `card` is used if
--- given. Returns the computers that answered, sorted by name:
--- {name, address, card, version, build, ports = {22, ...}}, or nil and
--- "interrupted". Every answer is also learned (see `ip neigh`).
function networkLib.scan(self, tick, ms, card)
    local id = self:newId()
    local found = {}
    scans[id] = found
    local cards = card and {card} or self.netcards
    for _, c in ipairs(cards) do
        local ok, err = pcall(c.object.broadcast, c.object, self.PORT, "who-is-there", id, self:hostname())
        if not ok then
            log.warn("net", "Could not broadcast on ", c.dev.name, ": ", err)
        end
    end
    local started = millis()
    local stopped = false
    while millis() - started < (ms or self.SCAN_MS) do
        if not tick() then
            stopped = true
            break
        end
    end
    scans[id] = nil
    if stopped then
        return nil, "interrupted"
    end
    local list = {}
    for _, entry in pairs(found) do
        insert(list, entry)
    end
    table.sort(list, function(x, y)
        return x.name:lower() < y.name:lower()
    end)
    return list
end

--- True if the scanned computer `entry` listens on TCP `port`.
function networkLib.serves(entry, port)
    for _, p in ipairs(entry.ports or {}) do
        if p == port then
            return true
        end
    end
    return false
end

--- Every host name this computer knows, sorted: localhost, its own, the
--- ones /etc/hosts gives and the computers it has found (for completion).
function networkLib.names(self)
    local seen, list = {}, {}
    local function add(name)
        if name and not seen[name:lower()] then
            seen[name:lower()] = true
            insert(list, name)
        end
    end
    add("localhost")
    add(self:hostname())
    for line in (readFile("/etc/hosts") or ""):gmatch("[^\n]+") do
        local first = true
        for word in line:gsub("#.*", ""):gmatch("%S+") do
            if not first then
                add(word)
            end
            first = false
        end
    end
    for _, n in ipairs(self.neighbours) do
        add(n.name)
    end
    table.sort(list)
    return list
end

--- The name /etc/services gives TCP `port` (like "ssh" for 22), or nil.
function networkLib.serviceName(port)
    for line in (readFile("/etc/services") or ""):gmatch("[^\n]+") do
        local name, number, proto = line:gsub("#.*", ""):match("^%s*(%S+)%s+(%d+)/(%a+)")
        if name and tonumber(number) == port and proto == "tcp" then
            return name
        end
    end
    return nil
end

-- How long to wait for an answer to a name lookup, in seconds.
networkLib.RESOLVE_TIMEOUT = 2

--- Finds where `name` is: this computer, a card address, a name from
--- /etc/hosts, or a computer on the network (asked with a broadcast, waiting
--- with `tick` until one answers). `tick` waits a little and returns false
--- to give up (Ctrl+C).
---@param name string
---@param tick function
---@return string|nil address, table|string|nil card to use (nil for any) or the error
function networkLib.resolve(self, name, tick)
    local lower = name:lower()
    if lower == "localhost" or lower == self:hostname():lower() then
        local own = self.netcards[1]
        return own and own.address or "localhost", nil
    end
    if self.isAddress(name) then
        return name:upper(), nil
    end
    local listed = self:hostsFile(name)
    if listed then
        return listed:upper(), nil
    end
    local known = self:neighbour(name)
    if known and millis() - known.updated < self.REACHABLE_MS then
        return known.address, known.card
    end
    if #self.netcards == 0 then
        return nil, "Temporary failure in name resolution"
    end

    -- Ask the network, and wait for an answer newer than the question.
    local asked = millis()
    self:query(name)
    while millis() - asked < self.RESOLVE_TIMEOUT * 1000 do
        if not tick() then
            return nil, "interrupted"
        end
        local found = self:neighbour(name)
        if found and found.updated >= asked then
            return found.address, found.card
        end
    end
    -- Nobody answered: an old entry is still worth a try, as on Linux.
    if known then
        return known.address, known.card
    end
    return nil, "Name or service not known"
end

--- The name of the computer at `address`, if it is known.
function networkLib.nameOf(self, address)
    if address == "localhost" or self:isLocal(address) then
        return self:hostname()
    end
    for _, n in ipairs(self.neighbours) do
        if n.address == address then
            return n.name
        end
    end
    return nil
end

--- The card named `name` (like "eth0"), or nil.
function networkLib.card(self, name)
    for _, card in ipairs(self.netcards) do
        if card.dev.name == name then
            return card
        end
    end
    return nil
end

--- True if `text` looks like a card address (a 32-digit hex UUID).
function networkLib.isAddress(text)
    return #text == 32 and text:match("^%x+$") ~= nil
end

--- The address /etc/hosts gives `name`, or nil.
function networkLib.hostsFile(self, name)
    name = name:lower()
    for line in (readFile("/etc/hosts") or ""):gmatch("[^\n]+") do
        local words = {}
        for word in line:gsub("#.*", ""):gmatch("%S+") do
            insert(words, word)
        end
        for i = 2, #words do
            if words[i]:lower() == name then
                return words[1]
            end
        end
    end
    return nil
end

--- True if `address` is one of this computer's cards.
function networkLib.isLocal(self, address)
    for _, card in ipairs(self.netcards) do
        if card.address == address then
            return true
        end
    end
    return false
end

--- A new ID for a ping run, so its replies can be told from another run's.
function networkLib.newId(self)
    last_id = last_id % 65535 + 1
    return last_id
end

--- Sends an echo request. Pings to this computer's own cards are answered
--- here, like Linux's loopback.
---@param card table|nil the card to send from (the first one by default)
function networkLib.echo(self, address, id, seq, card)
    if address == "localhost" or self:isLocal(address) then
        replies[id .. ":" .. seq] = millis()
        return true
    end
    card = card or self.netcards[1]
    if not card then
        return false, "Network is unreachable"
    end
    local ok, err = pcall(card.object.send, card.object, address, self.PORT, "echo-request", id, seq)
    if not ok then
        return false, tostring(err)
    end
    return true
end

--- When the reply to echo ID/SEQ arrived (computer.millis()), or nil. Each
--- reply is handed out once.
function networkLib.takeReply(self, id, seq)
    local key = id .. ":" .. seq
    local at = replies[key]
    replies[key] = nil
    return at
end

--- Forgets replies of a finished ping run that were never taken.
function networkLib.dropReplies(self, id)
    local prefix = id .. ":"
    for key in pairs(replies) do
        if key:sub(1, #prefix) == prefix then
            replies[key] = nil
        end
    end
end

-- function networkLib.newconnect(self, )

-- end

-- function networkLib.connections(self)
--    --Manages network connections.
--    for netcard, atable in pairs(self.netcards) do
--        for portnum, socket in pairs(atable.sockets) do
--            for client_ip, ctable in pairs(socket.connections) do
--                local stat = ctable:update()
--                if not stat then
--                    self.netcards[netcard].sockets[portnum].connections[client_ip] = nil
--                    self.netcards[netcard].sockets[portnum].max_cons = self.netcards[netcard].sockets[portnum].max_cons - 1
--                    socket.process:pushEvent("closed_connection",client_ip)
--                end
--            end
--        end
--    end
-- end

-- function networkLib.openpacket(self,netcard,sender,port,packetstring)
--    --Gets port owner.
--        local portowner = self.netcards[netcard].sockets[port]
--    --Attempts to converts packet to lua table.
--        local packet_table = luaencoder:decode(packetstring)
--        if not packet_table or type(packet_table) ~= 'table' then
--            print("Malformed packet!")
--            return false, 'Malformed packet!'
--        end
--    --Attempts to find and load protocol.
--        local protocol = self.local_protocols[packet_table.protocol]
--        if not protocol then 
--            return false, "Invalid or unsupported protocol."
--        end
--    --If portowner is found.
--        if portowner then
--            --If connection exists.
--            if portowner.connections[sender] then
--                local stat, msg = portowner.connections[sender]:receive(packet_table)
--                if not stat then
--                    portowner.process:pushEvent("closed_connection",sender)
--                    portowner.connections[sender] = nil
--                    portowner.max_cons = portowner.max_cons - 1
--                    return
--                end
--            else
--                local con_count = 0
--                for i,m in pairs(portowner.connections) do con_count = con_count + 1 end
--                --If port has not reached connection limit.
--                if portowner.max_cons > con_count then
--                    local connection = protocol:newconnection(portowner.process,portowner.thread,netcard,sender,port,nil)
--                    local stat, msg = connection:receive(packet_table)
--                    if stat then
--                        self.netcards[netcard].sockets[port] = {connections = {},process = portowner.process,thread = portowner.thread}
--                        self.netcards[netcard].sockets[port].connections[sender] = connection
--                        portowner.process:pushEvent("new_connection",sender,connection)
--                        return
--                    end
--                else
--                    --If portowner has reached max connection limit.
--                    protocol:close(netcard,sender,port,packet_table)
--                    return
--                end
--            end
--        else
--            --If portowner was not found. This is only the case if a netcard port is opened outside of a process.
--            protocol:close(netcard,sender,port,packet_table)
--            return
--        end
-- end

-- function networkLib.closeAll(self)
--    --Closes all ports and connections
--    for netcard, atable in pairs(self.netcards) do
--        for portnum, socket in pairs(atable.sockets) do
--            for client_ip, ctable in pairs(socket.connections) do
--                local stat = ctable:reset()
--                socket.process:pushEvent("closed_connection",client_ip)
--            end
--        end
--        netcard:closeAll()
--    end
-- end

-- function networkLib.newconnection(self,protocol,destination_ip,srcport,dstport,max_connections)
--    local cp, cthread, main = processLib:running()
--    local protocol = self.local_protocols[protocol]
--
--    --Data validation test
--    if not cp then return false, "Error finding process." end
--    if main then return false, "Connections must be established in a process!" end
--    if not protocol then return false, "Invalid Protocol!" end
--    if not (type(srcport) == "number") or not (type(dstport) == "number") then return false, "Invalid port!" end
--    if not (type(destination_ip) == "string") then return false, "Invalid destination ip!" end
--
--    local port, netcard = self:open(srcport,max_connections)
--    if not port then return false, "Couldn't create connection on requested port." end
--
--    local atable = self.netcards[netcard]
--
--    if atable.sockets[port] then
--        if atable.sockets[port].process.main.thread == cp.main.thread then
--            if atable.sockets[port].connections[destination_ip] then
--                return atable.sockets[port].connections[destination_ip], "Connection already exists."
--            else
--                local connection = protocol:newconnection(cp,cthread,netcard,destination_ip,port,dstport)
--                atable.sockets[port].connections[destination_ip] = connection
--                return connection, "Opened new connection on existing port: "..port
--            end
--        end
--    end
--    return false, "Unknown error!"
-- end

-- function networkLib.getopenport(self)
--    for i=0, 10000 do
--        for netcard, atable in pairs(self.netcards) do
--            if not atable.sockets[i] then
--                return netcard, i
--            end
--        end
--    end
--    return false, "All ports occupied."
-- end

-- function networkLib.open(self,port,max_connections)
--    local cp, cthread, main = processLib:running()
--    if cp.port_count == self.max_ports then 
--        return false, "Max ports reached."
--    end
--    max_connections = max_connections or self.max_connections
--    local aNetcard = false
--    for netcard, atable in pairs(self.netcards) do
--        aNetcard = true
--        if atable.sockets[port] then
--            if atable.sockets[port].pthread == cp.main.thread then
--                return port, netcard, "Port already opened."
--            end
--        else
--            atable.sockets[port] = {connections = {},process = cp,thread = cthread,max_cons = max_connections}
--            netcard:open(port)
--            cp.port_count = cp.port_count + 1
--            return port, netcard
--        end
--    end
--    if aNetcard then
--        return false, "Couldn't open requested port."
--    else
--        return false, "No network card found."
--    end
-- end

-- function networkLib.close(self,port)
--    local cp, cthread, main = processLib:running()
--    for netcard, atable in pairs(self.netcards) do
--        if atable.sockets[port] then
--            if atable.sockets[port].pthread == cp.main.thread then
--                netcard:close(port)
--            end
--        end
--    end
--    return false, "Couldn't close port."
-- end

return networkLib
