-- bin/reboot.lua
-- reboot   restarts the computer now, like systemd's reboot. Network
-- connections are closed first (see lib/power.lua).
local command = require("command")
local power = require("power")

local reboot = command("reboot", "Reboot the computer.", "The same as 'shutdown -r now'.")
reboot:flag("-f --force", "Accepted for Linux habits; Lua-OS always stops cleanly.")

function reboot.run()
    power:schedule("reboot", 0)
end

return reboot
