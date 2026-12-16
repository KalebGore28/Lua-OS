-- /lib/modules/net/network_card.lua
-- Driver for the Network Card. Hands each card to the network subsystem
-- (lib/network.lua).
local network = require("network")

return {
    name = "network_card",
    description = "FicsIt Network Card",
    match = {
        {bus = "pci", class = "NetworkCard"}
    },
    prefix = "eth",
    probe = function(dev)
        network:addCard(dev)
    end,
    remove = function(dev)
        network:removeCard(dev)
    end
}
