--- Lua-OS bootloader --------------------------
-- Paste this into the computer's EEPROM. It mounts the drive that has
-- Lua-OS on it at /root, then runs the OS's boot script.
local BOOT = "/root/Lua-OS/boot/run.lua"

computer.beep(5.0)
print("Starting Lua-OS...")
event.ignoreAll()
event.clear()

if filesystem.initFileSystem("/dev") == false then
    computer.panic("Cannot initialize /dev")
end

--- Finds the drive with Lua-OS ----------------
for _, drive in pairs(filesystem.children("/dev")) do
    if drive ~= "serial" and filesystem.mount("/dev/" .. drive, "/root") then
        if filesystem.isFile(BOOT) then
            root_uuid = drive
            break
        end
        filesystem.unmount("/root")
    end
end
if root_uuid == nil then
    computer.panic("No drive with Lua-OS on it")
end

filesystem.doFile(BOOT)
