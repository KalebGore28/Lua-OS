-- /lib/modules/net/network_card.lua
-- Driver for the Network Card. Hands each card to the network subsystem
-- (lib/network.lua).
local network = require("network")

return {
    name = "network_card",
    description = "FicsIt Network Card",
    match = {
        {bus = "pci", class = "NetworkCard", kind = "Ethernet controller", label = "FicsIt Network Card"}
    },
    prefix = "eth",
    probe = function(dev)
        network:addCard(dev)
    end,
    remove = function(dev)
        network:removeCard(dev)
    end,
    -- NetworkMessage(sender address, port, ...): a message for an open port.
    -- Lua-OS's own port (name lookups, ping) is handled in lib/network.lua.
    event = function(dev, name, ...)
        if name == "NetworkMessage" then
            network:receive(dev, ...)
        end
    end
}
