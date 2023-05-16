local filesystemLib = require("filesystem")
local processLib = require("process")
local internetLib = {
    intcard = nil,
}

--local functions--
local running, getPCIDevices =
    coroutine.running(), computer.getPCIDevices
-------------------

function internetLib.autodetect(self)
    local Intcards = getPCIDevices(findClass("FINInternetCard"))
    local Case = computer:getInstance()
    local intcard_found = nil
    for i, intcard in pairs(Intcards) do
        if intcard == self.intcard then
            intcard_found = true
            break
        else
            intcard_found = false
        end
    end
    if intcard_found == false then
        for i, intcard in pairs(Intcards) do
            self.intcard = intcard
            print("Internet Card Found!")
        end
    end
    if self.intcard ~= "nil" then
        local stat, err = pcall(function()local yo = self.intcard.hash end)
        if stat == false then
            print("Internet Card Has Been Removed!")
            self.intcard = "nil"
        end
    end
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