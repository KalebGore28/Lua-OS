-- bin/lsmod.lua
-- lsmod   shows the drivers loaded from /lib/modules, like Linux's lsmod.
--
-- "Size" is the size of the driver's file in bytes. "Used by" is how many
-- devices the driver runs, followed by their names (Linux lists the modules
-- that depend on it there; Lua-OS drivers don't depend on each other).
local command = require("command")
local devices = require("devices")

local lsmod = command("lsmod", "Show the status of the drivers in /lib/modules.")

--- The size of a file in bytes, or 0 if it can't be read.
local function fileSize(path)
    local ok, size = pcall(function()
        local file = filesystem.open(path, "r")
        local total = 0
        while true do
            local chunk = file:read(4096)
            if chunk == nil then
                break
            end
            total = total + #chunk
        end
        file:close()
        return total
    end)
    return ok and size or 0
end

function lsmod.run(opts, shell)
    shell.print(("%-19s %7s  %s"):format("Module", "Size", "Used by"))
    for _, driver in ipairs(devices.drivers) do
        local used = {}
        for _, dev in ipairs(devices.list) do
            if dev.driver == driver then
                used[#used + 1] = dev.name
            end
        end
        local users = #used > 0 and " " .. table.concat(used, ",") or ""
        shell.print(("%-19s %7d  %d%s"):format(driver.name, fileSize(driver.path), #used, users))
    end
end

return lsmod
