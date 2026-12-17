--- Lua-OS bootloader --------------------------
-- Paste this into the computer's EEPROM. It mounts the drive that has
-- Lua-OS on it at /, then runs the OS's boot script.
local BOOT = "/boot/run.lua"

-- The UUID of the drive to boot from, for a computer with more than one
-- Lua-OS drive (luaos-install sets it). nil, or a drive that isn't there,
-- boots the first drive with Lua-OS on it.
local BOOT_DRIVE = nil

computer.beep(5.0)
print("Starting Lua-OS...")
event.ignoreAll()
event.clear()

if filesystem.initFileSystem("/dev") == false then
    computer.panic("Cannot initialize /dev")
end

--- Mounts a drive at / if it has Lua-OS on it.
local function tryBoot(drive)
    if drive ~= "serial" and filesystem.mount("/dev/" .. drive, "/") then
        if filesystem.isFile(BOOT) then
            root_uuid = drive
            return true
        end
        filesystem.unmount("/")
    end
    return false
end

--- Finds the drive with Lua-OS ----------------
local drives = filesystem.children("/dev")
if BOOT_DRIVE then
    for _, drive in pairs(drives) do
        if drive == BOOT_DRIVE and tryBoot(drive) then
            break
        end
    end
    if root_uuid == nil then
        print("Boot drive " .. BOOT_DRIVE .. " is missing or has no Lua-OS, trying the others")
    end
end
if root_uuid == nil then
    for _, drive in pairs(drives) do
        if tryBoot(drive) then
            break
        end
    end
end
if root_uuid == nil then
    computer.panic("No drive with Lua-OS on it")
end

filesystem.doFile(BOOT)
