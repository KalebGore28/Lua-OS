local log = require("log")
local internetLib = {
    intcards = {}
}

-- Local Functions --
local getPCIDevices, concat = computer.getPCIDevices, table.concat
---------------------
-- Renames all internet cards.
local renameIntcards = function(self)
    local count = 1
    for _, intcard_table in pairs(self.intcards) do
        intcard_table.count = count
    end
end

-- Checks if internet card is already assigned.
local findIntcard = function(self, found_intcard)
    for assigned_intcard, _ in pairs(self.intcards) do
        if assigned_intcard == found_intcard then
            return true
        end
    end
    return false
end

-- Checks if internet card is still connected.
local findIntcardConnected = function(Intcards, assigned_intcard)
    for _, found_intcard in pairs(Intcards) do
        if found_intcard == assigned_intcard then
            return true
        end
    end
    return false
end
---------------------

--- Autodetects internet card.
---@param self table
function internetLib.autodetect(self)
    local intcardClass = findClass("FINInternetCard")
    local Intcards = intcardClass and getPCIDevices(intcardClass) or {}

    -- Checks and removes invalid or removed internet cards.
    for assigned_intcard, intcard_table in pairs(self.intcards) do
        if not findIntcardConnected(Intcards, assigned_intcard) then
            self.intcards[assigned_intcard] = nil
            log.warn("inet", concat({"Internet Card ", intcard_table.count, " was removed!"}))
        end
    end

    -- Assigns new internet cards.
    for i, Intcard in pairs(Intcards) do
        if not findIntcard(self, Intcard) then
            self.intcards[Intcard] = {
                count = i
            }
            log.info("inet", concat({"Internet Card ", i, " found!"}))
            renameIntcards(self)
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
    local stat, data = pcall(function()
        local req = self.intcard:request(url, cmd, other)
        local _, data = req:await()
        return data
    end)
    return stat, data
end

return internetLib
