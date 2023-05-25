local processLib = require("process")
local networkLib = {
    netcards = {},
    max_app_ports = 10,
    max_app_connections = 10,
}

-- Local Functions --
local concat, listen, getPCIDevices =
    table.concat, event.listen,
    computer.getPCIDevices
---------------------
    -- Renames all network cards.
    local renameNetcards = function(self, Case)
        local count = 1
        for assigned_netcard, netcard_table in pairs(self.netcards) do
            pcall(function()
                assigned_netcard.nick = concat({"Netcard", count, ": ", Case.hash})
                netcard_table.count = count
            end)
            count = count + 1
        end
    end

    -- Checks if netcard is already assigned.
    local findNetcard = function(self, found_netcard)
        for assigned_netcard, _ in pairs(self.netcards) do
            if assigned_netcard == found_netcard then
                return true
            end
        end
        return false
    end

    -- Checks if netcard is still connected.
    local findNetcardConnected = function(Netcards, assigned_netcard)
        for _, found_netcard in pairs(Netcards) do
            if found_netcard == assigned_netcard then
                return true
            end
        end
        return false
    end
---------------------

--- Autodetects network cards.
---@param self table
function networkLib.autodetect(self)
    local Netcards = getPCIDevices(findClass("NetworkCard"))
    local Case = computer:getInstance()

    -- Checks and removes invalid or removed netcards.
    for assigned_netcard, netcard_table in pairs(self.netcards) do
        if not findNetcardConnected(Netcards, assigned_netcard) then
            self.netcards[assigned_netcard] = nil
            print(concat({"Network Card ", netcard_table.count, " was removed!"}))
        end
    end

    -- Assigns new netcards.
    for i, Netcard in pairs(Netcards) do
        if not findNetcard(self, Netcard) then
            if not pcall(function()
                Netcard:closeAll()
                listen(Netcard)
                self.netcards[Netcard] = {
                    nick = Netcard.nick,
                    count = i,
                    sockets = {}, --[port] = {process = process}
                }
                print(concat({"Network Card ", i, " found!"}))
                renameNetcards(self, Case)
            end) then
                self.netcards[Netcard] = nil
            end
        end
    end

end

--function networkLib.newconnect(self, )

--end

--function networkLib.connections(self)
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
--end

--function networkLib.openpacket(self,netcard,sender,port,packetstring)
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
--end

--function networkLib.closeAll(self)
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
--end

--function networkLib.newconnection(self,protocol,destination_ip,srcport,dstport,max_connections)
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
--end

--function networkLib.getopenport(self)
--    for i=0, 10000 do
--        for netcard, atable in pairs(self.netcards) do
--            if not atable.sockets[i] then
--                return netcard, i
--            end
--        end
--    end
--    return false, "All ports occupied."
--end

--function networkLib.open(self,port,max_connections)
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
--end

--function networkLib.close(self,port)
--    local cp, cthread, main = processLib:running()
--    for netcard, atable in pairs(self.netcards) do
--        if atable.sockets[port] then
--            if atable.sockets[port].pthread == cp.main.thread then
--                netcard:close(port)
--            end
--        end
--    end
--    return false, "Couldn't close port."
--end

return networkLib