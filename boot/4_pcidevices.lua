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

print("Initalizing Intcard...")
local internetLib = require("internet")
internetLib:autodetect()
if Intcard == nil then
    print("NO INTERNET CARD INSTALLED!!")
end

print("Initalizing Drive(s)...")
--local filesystemLib = require("filesystem")
--local jsonLib = require("json")
--local jsontable = filesystemLib:read("/root/Lua-OS/system/drives.json")
--if jsontable ~= "" then
--    local lua_table = jsonLib.decode(jsontable)
--    filesystemLib.drives.all = lua_table
--end
--filesystemLib:autodetect()


print("Initializing Netcard(s)...")
--local networkLib = require("network")
--local path = "/root/luaos/system/protocols/local/"
--local local_protocols = {}
--for i, protocol_file in pairs(filesystem.childs(path)) do
--local ptable = filesystem.doFile(path..protocol_file)
--local pname = string.gsub(protocol_file,".lua","")
--local_protocols[pname] = ptable
--end
--networkLib.local_protocols = local_protocols

--local networkLib = require("network")
--networkLib:autodetect()
--if Netcards[1] == nil then
--    print("NO NETWORK CARD INSTALLED!!")
--end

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