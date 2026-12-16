-- bin/lsblk.lua
-- lsblk [-f] [-n]   lists drives and where they are mounted, like
-- util-linux lsblk.
--
-- FicsIt-Networks doesn't tell Lua how big a drive is, so there is no SIZE
-- column. -f shows which drives hold Lua-OS (its version and hostname) and
-- how much is used, adding up the size of every file.
local command = require("command")
local devices = require("devices")
local files = require("files")
local release = require("release")

local lsblk = command("lsblk", "List drives.",
    "Drives are named sda, sdb, ... in the order they were found. The boot drive is mounted at /, " ..
    "others at /mnt/<first 5 letters of the UUID>. Drive sizes are not available in FicsIt-Networks.")
lsblk:flag("-f --fs", "Show what is on each drive: Lua-OS version, hostname and space used.")
lsblk:flag("-n --noheadings", "Don't print a header line.")

--- Bytes used under `path`, not counting other drives mounted inside it.
local function used(path, skip, shell)
    local total = 0
    local function walk(dir)
        for _, name in ipairs(files.list(dir)) do
            local full = files.join(dir, name)
            if not skip[full] then
                if filesystem.isDir(full) then
                    walk(full)
                else
                    local ok, f = pcall(filesystem.open, full, "r")
                    if ok and f then
                        local ok2, size = pcall(f.seek, f, "end", 0)
                        total = total + (ok2 and tonumber(size) or 0)
                        pcall(f.close, f)
                    end
                end
            end
        end
        shell.tick()
    end
    walk(path)
    return total
end

local function human(bytes)
    if bytes < 1024 then
        return bytes .. "B"
    end
    for _, unit in ipairs({"K", "M", "G"}) do
        bytes = bytes / 1024
        if bytes < 1024 or unit == "G" then
            return (bytes < 10 and ("%.1f") or ("%.0f")):format(bytes) .. unit
        end
    end
end

--- The hostname written on a drive that holds Lua-OS.
local function hostnameOn(mount)
    if mount == "/" then
        local ok, network = pcall(require, "network")
        return ok and network:hostname() or ""
    end
    local text = files.read(files.join(mount, "etc/hostname"), 256) or ""
    return text:match("^%s*(%S+)") or ""
end

function lsblk.run(opts, shell)
    local drives = {}
    for _, dev in ipairs(devices.list) do
        if dev.bus == "drive" then
            drives[#drives + 1] = dev
        end
    end
    table.sort(drives, function(a, b)
        return a.name < b.name
    end)

    local rows = {}
    if opts.fs then
        -- Other drives and /dev are mounted inside /, so don't count them.
        local skip = {["/dev"] = true}
        for _, dev in ipairs(drives) do
            if dev.mountpoint and dev.mountpoint ~= "/" then
                skip[dev.mountpoint] = true
            end
        end
        if not opts.noheadings then
            rows[1] = {"NAME", "OS", "BUILD", "HOSTNAME", "USED", "UUID", "MOUNTPOINTS"}
        end
        for _, dev in ipairs(drives) do
            local mount = dev.mountpoint
            local info = mount and release.read(mount)
            local os_name, build, host = "", "", ""
            if info and filesystem.isFile(files.join(mount, "boot/run.lua")) then
                os_name = (info.NAME or "Lua-OS") .. (info.VERSION_ID and (" " .. info.VERSION_ID) or "")
                build = tostring(info.BUILD_ID or "")
                host = hostnameOn(mount)
            end
            rows[#rows + 1] = {dev.name, os_name, build, host, mount and human(used(mount, skip, shell)) or "",
                               tostring(dev.object):sub(1, 8), mount or ""}
        end
    else
        if not opts.noheadings then
            rows[1] = {"NAME", "UUID", "TYPE", "MOUNTPOINTS"}
        end
        for _, dev in ipairs(drives) do
            rows[#rows + 1] = {dev.name, tostring(dev.object):sub(1, 8), "disk", dev.mountpoint or ""}
        end
    end

    -- Columns as wide as their widest cell, like lsblk.
    local widths = {}
    for _, row in ipairs(rows) do
        for i, cell in ipairs(row) do
            widths[i] = math.max(widths[i] or 0, #cell)
        end
    end
    for _, row in ipairs(rows) do
        local cells = {}
        for i, cell in ipairs(row) do
            cells[i] = i < #row and cell .. string.rep(" ", widths[i] - #cell) or cell
        end
        shell.print((table.concat(cells, " "):gsub("%s+$", "")))
    end
end

return lsblk
