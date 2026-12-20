-- bin/bootctl.lua
-- bootctl [status|install|update|set-default DRIVE]   manages the
-- bootloader in the computer's EEPROM, like systemd-boot's bootctl.
--
-- The EEPROM is in the computer, not on the drive: luaos-update brings a
-- new /boot/eeprom.lua, and bootctl update puts it in the EEPROM. A
-- computer whose EEPROM predates the boot drive setting needs
-- bootctl install once.
local command = require("command")
local bootloader = require("bootloader")

local bootctl = command("bootctl", "Show or change the bootloader in the EEPROM.",
    "Commands:\n" .. "  status               show the bootloader and which drive it boots (the default)\n" ..
        "  install              write /boot/eeprom.lua into the EEPROM, booting the drive running now\n" ..
        "  update               write a newer /boot/eeprom.lua, keeping the boot drive setting\n" ..
        "  set-default DRIVE    boot DRIVE first: sda, the start of its UUID, @current (the drive\n" ..
        "                       running now), or @any (the first drive with Lua-OS)")
bootctl:argument("verb", "status, install, update or set-default."):args("?")
bootctl:argument("drive", "For set-default: the drive."):args("?")
bootctl:flag("--graceful", "update: say nothing and succeed when there is nothing to do or it can't.")

--- The drive running now: the root filesystem's.
local function currentDrive()
    for _, dev in ipairs(bootloader.drives()) do
        if dev.mountpoint == "/" then
            return dev
        end
    end
    return nil
end

local function status(shell)
    local code, err = bootloader.current()
    local shipped = bootloader.shipped()
    local C = shell.colors
    local function row(label, text, color)
        shell.printSpans({{("%14s: "):format(label), C.white}, {text, color or C.white}})
    end
    shell.print("System:")
    row("Firmware", "FicsIt-Networks EEPROM")
    local root = currentDrive()
    row("Booted from", root and bootloader.describe(root.object) or "?")
    shell.print("")
    shell.print("Boot loader:")
    if not code then
        row("Status", "the EEPROM can't be read: " .. tostring(err), C.red)
        return command.FAILURE
    end
    if not bootloader.isLuaOS(code) then
        row("Product", "not Lua-OS's (" .. #code .. " bytes of other code)", C.yellow)
        row("Status", "run bootctl install to replace it", C.yellow)
        return command.OK
    end
    row("Product", "Lua-OS bootloader")
    if bootloader.upToDate(code, shipped) then
        row("Status", "up to date", C.green)
    elseif bootloader.bootDrive(code) == nil then
        row("Status", "older, from before the boot drive setting: run bootctl install", C.yellow)
    else
        row("Status", "older than " .. bootloader.SOURCE .. ": run bootctl update", C.yellow)
    end
    local drive = bootloader.bootDrive(code)
    if drive then
        row("Boot drive", bootloader.describe(drive))
    else
        row("Boot drive", "the first drive with Lua-OS")
    end
    shell.print("")
    shell.print("Drives with Lua-OS:")
    local any = false
    for _, dev in ipairs(bootloader.drives()) do
        if bootloader.hasLuaOS(dev) then
            any = true
            local marks = {}
            if dev.mountpoint == "/" then
                marks[#marks + 1] = "running now"
            end
            if drive and tostring(dev.object):upper() == drive:upper() then
                marks[#marks + 1] = "boot drive"
            end
            row(dev.name, tostring(dev.object):sub(1, 8) .. (#marks > 0 and "  (" .. table.concat(marks, ", ") .. ")" or ""))
        end
    end
    if not any then
        row("", "none found")
    end
    return command.OK
end

--- Writes `code` and says what it boots now.
local function write(shell, code, what)
    local ok, err = bootloader.write(code, shell.tick)
    if not ok then
        shell.eprint("bootctl: could not write the EEPROM: " .. tostring(err))
        return command.FAILURE
    end
    local drive = bootloader.bootDrive(code)
    shell.print(what .. " It boots " ..
                    (drive and bootloader.describe(drive) .. " first." or "the first drive with Lua-OS."))
    return command.OK
end

local function install(shell)
    local shipped = bootloader.shipped()
    if not shipped then
        shell.eprint("bootctl: " .. bootloader.SOURCE .. " is missing")
        return command.FAILURE
    end
    local root = currentDrive()
    return write(shell, bootloader.withDrive(shipped, root and tostring(root.object)),
        "Installed the Lua-OS bootloader in the EEPROM.")
end

local function update(shell, graceful)
    local function quiet(message, status)
        if not graceful then
            shell.print(message)
        end
        return graceful and command.OK or status
    end
    local code, err = bootloader.current()
    local shipped = bootloader.shipped()
    if not code then
        return quiet("bootctl: the EEPROM can't be read: " .. tostring(err), command.FAILURE)
    elseif not shipped then
        return quiet("bootctl: " .. bootloader.SOURCE .. " is missing", command.FAILURE)
    elseif not bootloader.isLuaOS(code) then
        return quiet("bootctl: the EEPROM doesn't have the Lua-OS bootloader; use bootctl install", command.FAILURE)
    elseif bootloader.upToDate(code, shipped) then
        return quiet("The bootloader is up to date.", command.OK)
    end
    -- An EEPROM from before the setting boots the first drive with Lua-OS;
    -- the new one keeps doing that.
    return write(shell, bootloader.withDrive(shipped, bootloader.bootDrive(code) or nil),
        "Updated the bootloader in the EEPROM.")
end

local function setDefault(shell, arg)
    if not arg then
        shell.eprint("bootctl: set-default needs a drive: sda, the start of its UUID, @current or @any")
        return command.USAGE
    end
    local code, err = bootloader.current()
    if not code then
        shell.eprint("bootctl: the EEPROM can't be read: " .. tostring(err))
        return command.FAILURE
    end
    if not bootloader.isLuaOS(code) or bootloader.bootDrive(code) == nil then
        shell.eprint("bootctl: this EEPROM has no boot drive setting; run bootctl install first")
        return command.FAILURE
    end
    local uuid
    if arg == "@any" or arg == "" then
        uuid = nil
    else
        local dev = arg == "@current" and currentDrive() or bootloader.findDrive(arg, shell)
        if not dev then
            shell.eprint("bootctl: no drive '" .. arg .. "' (see lsblk)")
            return command.FAILURE
        end
        if not bootloader.hasLuaOS(dev) then
            shell.eprint("bootctl: " .. dev.name .. " doesn't have Lua-OS on it")
            return command.FAILURE
        end
        uuid = tostring(dev.object)
    end
    if bootloader.bootDrive(code) == (uuid or false) then
        shell.print("Nothing to change.")
        return command.OK
    end
    return write(shell, bootloader.withDrive(code, uuid), "Changed the boot drive.")
end

function bootctl.run(opts, shell)
    local verb = opts.verb or "status"
    if verb == "status" then
        return status(shell)
    elseif verb == "install" then
        return install(shell)
    elseif verb == "update" then
        return update(shell, opts.graceful)
    elseif verb == "set-default" then
        return setDefault(shell, opts.drive)
    end
    shell.eprint("bootctl: unknown command '" .. verb .. "'")
    shell.eprint("Try 'bootctl --help' for more information.")
    return command.USAGE
end

return bootctl
