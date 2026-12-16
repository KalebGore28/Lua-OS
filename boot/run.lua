-- boot/run.lua
-- The EEPROM mounts the OS drive at /root and runs this file. It runs each
-- boot step below, in order, from this folder.
--
--   globals   require(), standard library replacements, findClass
--   hardware  finds drives, cards, GPUs and screens
--   root      starts the shell and runs the main loop (never returns)

_G.OS_ROOT = "/root/Lua-OS"

local STEPS = {"globals", "hardware", "root"}

local concat, tostring = table.concat, tostring
local log

for _, step in ipairs(STEPS) do
    local path = OS_ROOT .. "/boot/" .. step .. ".lua"
    if log then
        log.info("boot", "Running '", path, "'")
    else
        print("Running '" .. path .. "'")
    end

    local ok, err = xpcall(filesystem.doFile, debug.traceback, path)
    if not ok then
        if log then
            log.error("boot", "'", path, "' failed:\n", err)
        end
        computer.panic(concat({"Boot step '", step, "' failed: ", tostring(err)}))
    end

    -- The logger needs require(), which the globals step sets up.
    if step == "globals" then
        log = require("log")
        log.start()
    end
end
