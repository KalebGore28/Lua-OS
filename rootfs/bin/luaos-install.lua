-- bin/luaos-install.lua
-- luaos-install [DRIVE] [-n HOSTNAME]   installs Lua-OS on another drive,
-- like Arch's archinstall.
--
-- It does what you could do by hand with lsblk, rm, cp, mkdir and echo:
--   1. pick a drive that isn't the one running now, and show what is on it;
--   2. ask for the new computer's hostname;
--   3. after you confirm, erase the drive;
--   4. copy /bin /boot /etc /lib /usr (not this computer's own /etc/hostname
--      and /etc/systemd),
--      make empty /mnt /root /tmp /var/log, and write the new hostname;
--   5. check the copy, then offer to make this computer always boot from its
--      own drive (two drives with Lua-OS are in it now), by rewriting the
--      EEPROM's BOOT_DRIVE line, like efibootmgr sets a PC's boot order.
-- FicsIt drives have no partitions, so there is nothing to partition or
-- format. The EEPROM is in the computer, not on the drive: a new computer
-- needs /boot/eeprom.lua pasted into its EEPROM once.
local command = require("command")
local devices = require("devices")
local files = require("files")
local release = require("release")
local hostnames = require("hostname")
local update = require("update")

local SYSTEM = {"/bin", "/boot", "/etc", "/lib", "/usr"}
local EMPTY = {"mnt", "root", "tmp", "var", "var/log", "var/lib", "var/lib/luaos"}

local install = command("luaos-install", "Install Lua-OS on another drive.",
    "DRIVE is a name from lsblk (sdb), the start of its UUID, or where it is mounted (/mnt/03F7F). " ..
    "Without DRIVE, the drives are listed to choose from. Everything on the drive is erased, after you " ..
    "confirm. Then power off, move the drive to the new computer and paste /boot/eeprom.lua into its EEPROM.")
install:argument("drive", "The drive to install on."):args("?")
install:option("-n --hostname", "Hostname for the new computer ('-' for none: the computer case's nick is used)."):argname(
    "<name>")

--- Drives in this computer, sorted by name.
local function allDrives()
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

--- The drive a name from the command line means, or nil.
local function findDrive(arg, shell)
    local up = arg:upper()
    local path = shell.resolve(arg)
    for _, dev in ipairs(allDrives()) do
        local uuid = tostring(dev.object):upper()
        if dev.name == arg or "/dev/" .. dev.name == arg or (#up >= 4 and uuid:sub(1, #up) == up) or
            (dev.mountpoint and dev.mountpoint == path) then
            return dev
        end
    end
    return nil
end

--- Number of files under `path` (a folder or a file).
local function countFiles(path)
    if update.isLocal(path) then
        return 0 -- this computer's own (see lib/update.lua): not copied
    end
    if not filesystem.isDir(path) then
        return filesystem.isFile(path) and 1 or 0
    end
    local n = 0
    for _, name in ipairs(files.list(path)) do
        n = n + countFiles(files.join(path, name))
    end
    return n
end

--- "Lua-OS 0.1 (build 1)" from os-release fields.
local function osName(info)
    local name = (info.NAME or "Lua-OS") .. (info.VERSION_ID and (" " .. info.VERSION_ID) or "")
    if info.BUILD_ID then
        name = name .. " (build " .. tostring(info.BUILD_ID) .. ")"
    end
    return name
end

--- What is on a drive, in a few words.
local function describe(dev)
    local mount = dev.mountpoint
    if not mount then
        return "not mounted"
    end
    local entries = files.list(mount)
    if #entries == 0 then
        return "empty"
    end
    local info = release.read(mount)
    if info and filesystem.isFile(files.join(mount, "boot/run.lua")) then
        local host = files.read(files.join(mount, "etc/hostname"), 256)
        host = host and host:match("^%s*(%S+)")
        return osName(info) .. (host and (", hostname " .. host) or "")
    end
    local n = countFiles(mount)
    return n .. (n == 1 and " file" or " files")
end

--- True if `mount` is the same storage as / (a drive linked to the same
--- folder on the host): a file made in /tmp shows up there too.
local function sameStorage(mount)
    local name = ".luaos-install-" .. tostring(computer.millis()) .. "-" .. tostring(math.random(100000, 999999))
    local here = "/tmp/" .. name
    local ok, f = pcall(filesystem.open, here, "wb")
    if not ok or not f then
        return false
    end
    pcall(f.write, f, "x")
    pcall(f.close, f)
    local same = filesystem.exists(files.join(mount, "tmp/" .. name))
    pcall(filesystem.remove, here, false)
    return same
end

function install.run(opts, shell)
    local cancelled = false

    --- A typed line, or nil on Ctrl+C or Ctrl+D.
    local function prompt(question)
        shell.print(question)
        while true do
            local line, eof = shell.readLine()
            if line then
                return line
            elseif eof or not shell.tick() then
                cancelled = true
                return nil
            end
        end
    end

    --- Yes or no; Enter gives `default`.
    local function yesNo(question, default)
        local answer = prompt(question .. (default and " [Y/n]" or " [y/N]"))
        if not answer then
            return false
        end
        answer = answer:match("^%s*(%S)")
        if not answer then
            return default
        end
        return answer == "y" or answer == "Y"
    end

    local function stop(message)
        shell.print("luaos-install: " .. (cancelled and "cancelled" or message))
        return cancelled and command.INTERRUPTED or command.FAILURE
    end

    local system = release.read("/") or {}
    local root
    for _, dev in ipairs(allDrives()) do
        if dev.mountpoint == "/" then
            root = dev
        end
    end

    -- 1. The drive.
    local dev
    if opts.drive then
        dev = findDrive(opts.drive, shell)
        if not dev then
            return stop("no drive '" .. opts.drive .. "' (see lsblk)")
        end
    else
        local others = {}
        for _, d in ipairs(allDrives()) do
            if d.mountpoint ~= "/" then
                others[#others + 1] = d
            end
        end
        if #others == 0 then
            return stop("no other drive: put one in this computer's drive holder")
        end
        shell.print("Drives:")
        for _, d in ipairs(others) do
            shell.print(("  %-4s %s  %-11s %s"):format(d.name, tostring(d.object):sub(1, 8), d.mountpoint or "",
                describe(d)))
        end
        local default = #others == 1 and others[1].name or nil
        while not dev do
            local answer = prompt("Install on which drive?" .. (default and (" [" .. default .. "]") or ""))
            if not answer then
                return stop()
            end
            answer = answer:match("^%s*(%S*)")
            if answer == "" then
                answer = default or ""
            end
            dev = answer ~= "" and findDrive(answer, shell)
            if not dev then
                shell.print("No drive '" .. answer .. "'.")
            end
        end
    end
    if dev.mountpoint == "/" then
        return stop(dev.name .. " is the drive Lua-OS is running from")
    elseif not dev.mountpoint then
        return stop(dev.name .. " is not mounted (see lsblk)")
    elseif sameStorage(dev.mountpoint) then
        return stop(dev.name .. " is the same storage as the running drive (linked to the same folder), " ..
                        "so erasing it would erase this system")
    end
    local target = dev.mountpoint

    -- 2. The hostname.
    local name = opts.hostname
    while true do
        if not name then
            name = prompt("Hostname for the new computer (Enter: use its computer case's nick):")
            if not name then
                return stop()
            end
            name = name:match("^%s*(.-)%s*$")
        end
        if name == "" or name == "-" then
            name = nil
            break
        elseif hostnames.valid(name) then
            break
        end
        shell.print("'" .. name .. "' can't be a hostname: use letters, digits and '-' (up to 63).")
        if opts.hostname then
            return command.FAILURE
        end
        name = nil
    end

    -- 3. Confirm, then erase.
    local what = describe(dev)
    shell.print("")
    shell.print("Install " .. osName(system) .. " on " .. dev.name .. " (" .. tostring(dev.object):sub(1, 8) ..
                    ", mounted at " .. target .. ")")
    shell.print("Hostname: " .. (name or "(the computer case's nick)"))
    if what ~= "empty" then
        shell.print("Everything on " .. dev.name .. " will be erased: " .. what .. ".")
    end
    if not yesNo("Erase " .. dev.name .. " and install?", false) then
        return stop(cancelled and nil or "nothing was changed")
    end
    local tick = files.ticker(shell)
    for _, entry in ipairs(files.list(target)) do
        local _, stopped = files.removeTree(files.join(target, entry), tick)
        if stopped then
            return stop("stopped while erasing: " .. dev.name .. " is incomplete")
        end
    end
    if #files.list(target) > 0 then
        return stop("could not erase everything on " .. dev.name)
    end
    shell.print("Erased " .. dev.name .. ".")

    -- 4. Copy.
    local errors, copied, expected = 0, 0, 0
    local hooks = {
        tick = tick,
        error = function(message)
            errors = errors + 1
            shell.print("luaos-install: " .. message)
        end,
        before = function(src_name)
            return not update.isLocal(src_name)
        end,
        after = function(_, _, is_dir)
            if not is_dir then
                copied = copied + 1
            end
        end
    }
    for _, dir in ipairs(SYSTEM) do
        if filesystem.isDir(dir) then
            local before = copied
            expected = expected + countFiles(dir)
            if not files.copyTree(dir, target .. dir, hooks, dir, target .. dir) then
                return stop("stopped while copying: " .. dev.name .. " is incomplete")
            end
            shell.print(("Copied %-5s %d files"):format(dir, copied - before))
        end
    end
    for _, dir in ipairs(EMPTY) do
        local path = files.join(target, dir)
        if not filesystem.isDir(path) then
            if tick() == false then
                return stop("stopped while copying: " .. dev.name .. " is incomplete")
            end
            if not files.mkdir(path) then
                hooks.error("cannot create directory '" .. path .. "'")
            end
        end
    end
    if name and tick() == false then
        return stop("stopped while copying: " .. dev.name .. " is incomplete")
    end
    if name then
        local ok, f = pcall(filesystem.open, files.join(target, "etc/hostname"), "wb")
        if ok and f and pcall(f.write, f, name .. "\n") then
            pcall(f.close, f)
        else
            hooks.error("cannot write " .. files.join(target, "etc/hostname"))
        end
    end

    -- 5. Check.
    local installed = release.read(target)
    if errors > 0 or copied ~= expected or not installed or not filesystem.isFile(files.join(target, "boot/run.lua")) then
        shell.print("luaos-install: the copy is incomplete (" .. copied .. " of " .. expected .. " files, " .. errors ..
                        " errors). Run luaos-install again.")
        return command.FAILURE
    end
    -- The list of installed files, so luaos-update knows what it may remove,
    -- and the settings files as shipped, so it knows which you edit later.
    local manifest = update.manifest(target)
    update.writeDb(target, manifest)
    for _, entry in ipairs(manifest) do
        if update.isConfig(entry.path) then
            local data = files.read(target .. entry.path)
            if data and not update.saveOriginal(target, entry.path, data, tick) then
                hooks.error("cannot save the original of " .. entry.path)
            end
        end
    end
    shell.print("Installed " .. osName(installed) .. " on " .. dev.name .. ": " .. copied .. " files.")

    -- 6. Boot order: this computer has two drives with Lua-OS now.
    local ok_get, current = pcall(computer.getEEPROM)
    local code = files.read("/boot/eeprom.lua")
    local uuid = root and tostring(root.object)
    if uuid and code and code:find("local BOOT_DRIVE = ", 1, true) and
        not (ok_get and type(current) == "string" and current:find('BOOT_DRIVE = "' .. uuid .. '"', 1, true)) then
        shell.print("")
        shell.print("This computer now has two drives with Lua-OS, and could start from either.")
        if yesNo("Always boot it from " .. root.name .. " (the drive running now)? This rewrites its EEPROM.", true) then
            local pinned = code:gsub("local BOOT_DRIVE = [^\n]*", 'local BOOT_DRIVE = "' .. uuid .. '"', 1)
            local ok_set, err = pcall(computer.setEEPROM, pinned)
            local ok_check, now = pcall(computer.getEEPROM)
            if ok_set and ok_check and now == pinned then
                shell.print("The EEPROM now boots " .. root.name .. " (" .. uuid:sub(1, 8) .. ") first.")
            else
                shell.print("luaos-install: could not write the EEPROM" .. (ok_set and "" or (": " .. tostring(err))))
            end
        end
    end

    shell.print("")
    shell.print("Next: run poweroff, move " .. dev.name .. " to the new computer's drive holder,")
    shell.print("and paste /boot/eeprom.lua into its EEPROM if it has none.")
end

return install
