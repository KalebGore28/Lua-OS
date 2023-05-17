--local functions--
local insert, remove, concat, listen, match, len, childs, mount =
    table.insert, table.remove, table.concat, event.listen, string.match,
    string.len, filesystem.childs, filesystem.mount
-------------------
local Intcard = computer.getPCIDevices(findClass("FINInternetCard"))[1]
local Netcards = computer.getPCIDevices(findClass("NetworkCard"))
local GPUs = computer.getPCIDevices(findClass("FINComputerGPU"))
local Screens = computer.getPCIDevices(findClass("FINComputerScreen"))
local Case = computer:getInstance()

if tostring(match(tostring(Case.nick),"%d%d%d%d%d%d%d%d%d")) ~= tostring(Case.hash) then
    Case.nick = concat({"Lua_PC: ",Case.hash})
end
listen(Case)

-- Initializes internet card.
local internetLib = require("internet")
internetLib:autodetect()
if Intcard == nil then
    print("NO INTERNET CARD INSTALLED!!")
end

-- Initializes network cards.
local networkLib = require("network")
networkLib:autodetect()
if Netcards[1] == nil then
    print("NO NETWORK CARD INSTALLED!!")
end

-- Initializes filesystems.
local filesystemLib = require("filesystem")
filesystemLib:autodetect()

print("Initializing GPU(s)...")
for i, gpu in pairs(GPUs) do
    if Screens[i] ~= nil then
        print("GPU"..i.." found! Binding to "..tostring(Screens[i]))
        gpu:bindscreen(Screens[i])
        event.listen(gpu)
    else
        print("WARNING! No screen found to bind to GPU"..i.."!")
        table.remove(GPUs)
    end
end