-- lib/bootloader.lua
-- The computer's EEPROM: Lua-OS's bootloader (/boot/eeprom.lua) lives
-- there, as systemd-boot lives on a PC's EFI partition. bootctl and
-- luaos-install use this to read it, compare it with /boot/eeprom.lua and
-- write it, keeping (or changing) which drive it boots: its BOOT_DRIVE line.
local devices = require("devices")
local files = require("files")

local bootloader = {
    SOURCE = "/boot/eeprom.lua", -- the bootloader this build ships
    MARK = "Lua-OS bootloader", -- every Lua-OS EEPROM's first line has it
    WRITE_MS = 10000 -- how long the game may take to write the EEPROM
}

local LINE = "local BOOT_DRIVE = "

--- The code in the EEPROM, or nil and an error.
function bootloader.current()
    local ok, code = pcall(computer.getEEPROM)
    if not ok or type(code) ~= "string" then
        return nil, tostring(code)
    end
    return code
end

--- The bootloader this build ships, or nil.
function bootloader.shipped()
    local code = files.read(bootloader.SOURCE)
    return code and (code:gsub("\r\n", "\n"))
end

--- True if `code` is a Lua-OS bootloader (any version).
function bootloader.isLuaOS(code)
    return code ~= nil and code:find(bootloader.MARK, 1, true) ~= nil
end

--- Which drive `code` boots: its UUID, false for "the first drive with
--- Lua-OS", or nil for a bootloader too old to have the setting.
function bootloader.bootDrive(code)
    local value = code and code:match("\n%s*" .. LINE .. "([^\n]*)")
    if not value then
        return nil
    end
    return value:match('^"([^"]+)"') or false
end

--- `code` set to boot `uuid` first (false or nil: the first drive with
--- Lua-OS).
function bootloader.withDrive(code, uuid)
    local value = uuid and ('"' .. uuid .. '"') or "nil"
    return (code:gsub("(\n%s*)" .. LINE .. "[^\n]*", "%1" .. LINE .. value, 1))
end

--- True if the EEPROM's code is the shipped one, apart from its boot drive.
function bootloader.upToDate(code, shipped)
    if not code or not shipped then
        return false
    end
    local function plain(text)
        return bootloader.withDrive((text:gsub("\r\n", "\n")), nil)
    end
    return bootloader.bootDrive(code) ~= nil and plain(code) == plain(shipped)
end

--- Writes `code` into the EEPROM and checks it, waiting with tick() (like
--- shell.tick) until FicsIt-Networks has written it: setEEPROM only queues
--- the write for the game, so for a moment the old code is still there
--- (and a reboot then would start it). True, or false and an error.
function bootloader.write(code, tick)
    local ok, err = pcall(computer.setEEPROM, code)
    if not ok then
        return false, tostring(err)
    end
    local deadline = computer.millis() + bootloader.WRITE_MS
    while bootloader.current() ~= code do
        if computer.millis() > deadline then
            return false, "the EEPROM didn't keep the new code"
        end
        if tick and tick() == false then
            return false, "interrupted before the EEPROM was written"
        end
    end
    return true
end

--- The drives in this computer, sorted by name (sda, sdb...).
function bootloader.drives()
    local list = {}
    for _, dev in ipairs(devices.list) do
        if dev.bus == "drive" then
            list[#list + 1] = dev
        end
    end
    table.sort(list, function(a, b)
        return a.name < b.name
    end)
    return list
end

--- The drive with this UUID, or nil.
function bootloader.driveByUuid(uuid)
    for _, dev in ipairs(bootloader.drives()) do
        if tostring(dev.object):upper() == tostring(uuid):upper() then
            return dev
        end
    end
    return nil
end

--- The drive a command-line word means: sda, /dev/sda, the start of its
--- UUID (4 letters or more) or its mount point. Nil if none.
function bootloader.findDrive(arg, shell)
    local up = arg:upper()
    local path = shell.resolve(arg)
    for _, dev in ipairs(bootloader.drives()) do
        local uuid = tostring(dev.object):upper()
        if dev.name == arg or "/dev/" .. dev.name == arg or (#up >= 4 and uuid:sub(1, #up) == up) or
            (dev.mountpoint and dev.mountpoint == path) then
            return dev
        end
    end
    return nil
end

--- True if a drive has Lua-OS on it.
function bootloader.hasLuaOS(dev)
    return dev.mountpoint ~= nil and filesystem.isFile(files.join(dev.mountpoint, "boot/run.lua"))
end

--- "sda (8F3A21C4)" for a drive, or the UUID's start if it isn't here.
function bootloader.describe(uuid)
    local dev = bootloader.driveByUuid(uuid)
    local short = tostring(uuid):sub(1, 8)
    if dev then
        return dev.name .. " (" .. short .. ")"
    end
    return short .. " (not in this computer)"
end

return bootloader
