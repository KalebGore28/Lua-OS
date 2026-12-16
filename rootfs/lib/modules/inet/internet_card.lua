-- /lib/modules/inet/internet_card.lua
-- Driver for the Internet Card. Hands each card to the internet subsystem
-- (lib/internet.lua).
local internet = require("internet")

return {
    name = "internet_card",
    description = "FicsIt Internet Card",
    match = {
        {bus = "pci", class = "FINInternetCard", kind = "Network controller", label = "FicsIt Internet Card"}
    },
    prefix = "inet",
    probe = function(dev)
        internet:addCard(dev)
    end,
    remove = function(dev)
        internet:removeCard(dev)
    end
}
