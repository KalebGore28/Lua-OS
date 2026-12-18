-- lib/saveload.lua
-- When the game loads a save, FicsIt-Networks carries on with each running
-- computer without its filesystem, and Lua-OS restarts it (lib/devices.lua).
-- Like a reboot, that ends every program started from the shell; enabled
-- services start again on their own. Before restarting, remember() writes
-- down the shell programs that were running, and the next boot's report()
-- names them once on the screen and in the log, with the way to keep a
-- program going: run it as a service.
local log = require("log")

local saveload = {
    DIR = "/var/lib/luaos"
}

-- One file per computer, since computers can share a drive.
local function file()
    local ok, name = pcall(function()
        return require("hostname").read()
    end)
    return saveload.DIR .. "/save-load-restart-" .. tostring(ok and name or "lua-os")
end

--- The command lines run from the shell right now, not services, nor the
--- login shell itself, each once.
function saveload.running()
    local found, seen = {}, {}
    local ok, processLib = pcall(require, "process")
    if not ok then
        return found
    end
    for _, entry in ipairs(processLib.list()) do
        local args = entry.args
        if entry.tty == "tty1" and type(args) == "string" and args ~= "" and args ~= "-sh" and not seen[args] then
            seen[args] = true
            found[#found + 1] = args
        end
    end
    return found
end

--- Writes down what is running before the restart. Never raises.
function saveload.remember()
    pcall(function()
        if not filesystem.exists(saveload.DIR) then
            filesystem.createDir(saveload.DIR, true)
        end
        local out = filesystem.open(file(), "wb")
        if out then
            out:write(table.concat(saveload.running(), "\n"), "\n")
            out:close()
        end
    end)
end

--- At boot: says once what the last restart stopped, then forgets it.
function saveload.report()
    local ok, text = pcall(function()
        local path = file()
        if not filesystem.exists(path) then
            return nil
        end
        local input = filesystem.open(path, "rb")
        if not input then
            return nil
        end
        local parts = {}
        while true do
            local chunk = input:read(4096)
            if chunk == nil then
                break
            end
            parts[#parts + 1] = chunk
        end
        input:close()
        filesystem.remove(path)
        return table.concat(parts)
    end)
    if not ok or text == nil then
        return
    end
    local stopped = {}
    for line in text:gmatch("[^\n]+") do
        stopped[#stopped + 1] = line
    end
    if #stopped == 0 then
        log.status("WARN", "init", "The game loaded a save, so Lua-OS restarted. Enabled services started again.")
        return
    end
    log.status("WARN", "init", "The game loaded a save, so Lua-OS restarted. Stopped: ",
        table.concat(stopped, ", "), ". To keep a program going, run it as a service: see systemctl --help.")
end

return saveload
