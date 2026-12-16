--- Lua Os Bootloader ----------------------
computer.beep(5.0)
print("Starting Lua OS...")
event.ignoreAll()
event.clear()
--- Validates filesystem -------------------
if filesystem.initFileSystem("/dev") == false then
    computer.panic("Can not initialize /dev")
end
--- Finds the root uuid on first boot ------
for _, drive in pairs(filesystem.children("/dev")) do
    if drive ~= "serial" then
        root_uuid = drive
    end
end
if root_uuid == nil then
    computer.panic("No boot disk specified!")
end
--- Mounts the root filesystem -------------
filesystem.mount("/dev/" .. root_uuid, "/root")
filesystem.doFile("/root/Lua-OS/boot/run.lua")
--------------------------------------------