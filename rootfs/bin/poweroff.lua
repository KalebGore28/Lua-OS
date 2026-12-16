-- bin/poweroff.lua
-- poweroff   stops the computer now, like systemd's poweroff. Start it again
-- with the computer case's power button. Network connections are closed
-- first (see lib/power.lua).
local command = require("command")
local power = require("power")

local poweroff = command("poweroff", "Power off the computer.", "The same as 'shutdown now'.")
poweroff:flag("-f --force", "Accepted for Linux habits; Lua-OS always stops cleanly.")

function poweroff.run()
    power:schedule("poweroff", 0)
end

return poweroff
