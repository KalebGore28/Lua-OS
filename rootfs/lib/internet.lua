-- lib/internet.lua
local log = require("log")
local internetLib = {
    intcards = {}
}

-- Local Functions --
local insert, remove = table.insert, table.remove
---------------------

-- The internet subsystem. The internet_card driver hands it cards, which are
-- named inet0, inet1, ...
--
-- self.intcards: {dev, object}

--- Driver API: an internet card was found.
---@param dev table the device from lib/devices.lua
function internetLib.addCard(self, dev)
    insert(self.intcards, {dev = dev, object = dev.object})
    log.status("OK", "inet", "Found Internet Card ", dev.name)
end

--- Driver API: an internet card is gone.
function internetLib.removeCard(self, dev)
    for i, card in ipairs(self.intcards) do
        if card.object == dev.object then
            remove(self.intcards, i)
            log.status("WARN", "inet", "Internet Card ", dev.name, " was removed")
            return
        end
    end
end

--- Requests a url.
---@param self table
---@param url string
---@param cmd string
---@param other string
---@return boolean, string
function internetLib.request(self, url, cmd, other)
    local card = self.intcards[1]
    if not card then
        return false, "No internet card"
    end
    local stat, data = pcall(function()
        local req = card.object:request(url, cmd, other)
        local _, data = req:await()
        return data
    end)
    return stat, data
end

return internetLib
