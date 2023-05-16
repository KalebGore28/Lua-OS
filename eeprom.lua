--Lua Os Bootloader
computer.beep(5.0)
print("Starting Lua OS...")
event.ignoreAll()
event.clear()
--------------------------------------------
if filesystem.initFileSystem("/dev") == false then
    computer.panic("Can not initialize /dev")
end
for _, drive in pairs(filesystem.childs("/dev")) do
    if drive ~= "serial" then root_uuid = drive end
end
if root_uuid == nil then
    computer.panic("No boot disk specified!")
end
filesystem.mount("/dev"..root_uuid, "/root")
local colorLib = filesystem.doFile("/root/Lua-OS/boot/run.lua")
--------------------------------------------