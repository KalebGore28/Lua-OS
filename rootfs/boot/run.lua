-- /boot/run.lua
-- The EEPROM mounts the OS drive at / and runs this file. It runs each boot
-- step below, in order, from /boot.
--
--   globals   require(), standard library replacements, findClass
--   hardware  finds drives, cards, GPUs and screens
--   init      starts the shell and runs the main loop (never returns)

local STEPS = {"globals", "hardware", "init"}
-- What the screen says when a step has finished.
local DONE = {
    globals = "Loaded system libraries",
    hardware = "Reached target Hardware"
}

local concat, tostring = table.concat, tostring
local log

for _, step in ipairs(STEPS) do
    local path = "/boot/" .. step .. ".lua"
    if log then
        log.info("boot", "Running '", path, "'")
    end

    local ok, err = xpcall(filesystem.doFile, debug.traceback, path)
    if not ok then
        if log then
            -- Never let the logger hide why the step failed.
            pcall(log.error, "boot", "'", path, "' failed:\n", err)
        end
        computer.panic(concat({"Boot step '", step, "' failed: ", tostring(err)}))
    end

    -- The logger needs require(), which the globals step sets up.
    if step == "globals" then
        log = require("log")
        log.start()
        -- Like Linux's first line, and systemd's "Welcome to Arch Linux!".
        local info = require("release").read("/") or {}
        log.info("kernel", "Lua-OS version ", info.VERSION_ID or "?", " (build ", tostring(info.BUILD_ID or "?"), ") (",
            _VERSION, ")")
        log.status("WELCOME", "systemd", "Welcome to ", info.PRETTY_NAME or info.NAME or "Lua-OS", "!")
    end
    if DONE[step] then
        log.status("OK", "boot", DONE[step])
    end
end
