-- /lib/modules/block/drive.lua
-- Driver for drives (hard drives and floppies FicsIt-Networks lists in /dev).
-- The drive Lua-OS booted from is the root filesystem at /. Every other
-- drive is mounted at /mnt/<first 5 letters of its UUID>.
local log = require("log")

local MNT = "/mnt"

return {
    name = "drive",
    description = "FicsIt drives",
    match = {
        {bus = "drive", kind = "Disk", label = "FicsIt drive"}
    },
    prefix = "sd",
    letters = true,
    probe = function(dev)
        local uuid = dev.object
        if uuid == root_uuid then
            dev.mountpoint = "/"
            log.status("OK", "fs", "Mounted root filesystem from /dev/", uuid)
            return
        end
        if not filesystem.isDir(MNT) then
            filesystem.createDir(MNT)
        end
        local target = MNT .. "/" .. uuid:sub(1, 5)
        local ok, mounted = pcall(filesystem.mount, "/dev/" .. uuid, target)
        if not ok or mounted == false then
            return false, "could not mount /dev/" .. uuid .. " at " .. target
        end
        dev.mountpoint = target
        log.status("OK", "fs", "Mounted /dev/", uuid, " at ", target)
    end,
    remove = function(dev)
        if dev.mountpoint == "/" then
            log.error("fs", "The root drive was removed")
            return
        end
        if dev.mountpoint then
            pcall(filesystem.unmount, dev.mountpoint)
        end
        log.status("WARN", "fs", "Drive ", dev.name, " (", dev.object, ") was removed")
    end
}
