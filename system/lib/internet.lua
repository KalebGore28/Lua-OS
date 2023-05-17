local filesystemLib = require("filesystem")
local processLib = require("process")
local internetLib = {
    intcard = nil,
}

--local functions--
local running, getPCIDevices =
    coroutine.running(), computer.getPCIDevices
-------------------

--- Autodetects internet card.
---@param self table
function internetLib.autodetect(self)
    local Intcards = getPCIDevices(findClass("FINInternetCard"))

    -- Checks if internet card is already assigned.
    local findIntcard = function(found_intcard)
        for _, found_intcard in pairs(Intcards) do
            if self.intcard == found_intcard then
                return true
            end
            return false
        end
    end

    -- Checks and removes invalid or removed internet card.
    local internetStatus = function()
        if self.intcard ~= nil then
            if not pcall(function()local yo = self.intcard.hash end) then
                print("Internet Card Was Removed!")
                self.intcard = nil
            end
        end
    end

    -- Assigns new internet card.
    if not findIntcard(Intcards) then
        for _, intcard in pairs(Intcards) do
            self.intcard = intcard
            print("Internet Card Found!")
            break
        end
    end
    internetStatus()
end

function internetLib.request(self,url,cmd,other)
    if not pcall(function()
        local req = self.intcard:request(url,cmd,other)
        local _, data = req:await()
        return data
    end) then
        local cp = processLib:running()
        local tid = running()
        processLib:processEvent(cp.pid,tid,"InternetEvent","removed")
        return false
    end
end

function internetLib.download(self,url,destination)
    local data = self:request(url,"GET","")
    if data == false then return false end
    local file = filesystemLib:open(destination,"w")
    if type(data) == "table" then
        for _, items in pairs(data) do
            file:write(tostring(items),"\n")
        end
    else
        file:write(data)
    end
    file:close()
end

return internetLib