-- bin/shutdown.lua
-- shutdown [-r|-P] [TIME] [MESSAGE...]   powers off or reboots the computer,
-- like systemd's shutdown. shutdown -c cancels.
--
-- TIME is "now" or "+MINUTES" (default +1, as on Linux). Before it stops,
-- every network connection is closed so other computers know at once (see
-- lib/power.lua).
local command = require("command")
local power = require("power")
local network = require("network")

local shutdown = command("shutdown", "Power off or reboot the computer.",
    "TIME is 'now' or '+MINUTES' (the default is +1). MESSAGE is shown with the warning. " ..
    "reboot and poweroff do the same at once.")
shutdown:argument("time", "When: now or +MINUTES."):args("?")
shutdown:argument("message", "A message to show with the warning."):args("*")
shutdown:flag("-r --reboot", "Reboot instead of powering off.")
shutdown:flag("-P --poweroff", "Power off (the default). (-h means --help in Lua-OS.)")
shutdown:flag("-H --halt", "Halt: the same as power off here.")
shutdown:flag("-c --cancel", "Cancel a scheduled shutdown.")
shutdown:flag("--show", "Show the scheduled shutdown.")

local function describe(action)
    return action == "reboot" and "Reboot" or "Shutdown"
end

local function minutes(ms)
    local m = math.ceil(ms / 60000)
    return m .. (m == 1 and " minute" or " minutes")
end

function shutdown.run(opts, shell)
    if opts.cancel then
        if power:cancel() then
            shell.print("Broadcast message from root@" .. network:hostname() .. ":")
            shell.print("")
            shell.print("The system shutdown has been cancelled")
        end
        return
    end
    if opts.show then
        local action, left = power:scheduled()
        if not action then
            shell.print("No scheduled shutdown.")
            return command.FAILURE
        end
        shell.print(describe(action) .. " scheduled in " .. minutes(left) .. ", use 'shutdown -c' to cancel.")
        return
    end

    local action = opts.reboot and "reboot" or "poweroff"
    local time = opts.time or "+1"
    local delay
    if time == "now" then
        delay = 0
    else
        local m = time:match("^%+?(%d+)$")
        if not m then
            shell.eprint("shutdown: Failed to parse time specification: " .. time)
            return command.FAILURE
        end
        delay = tonumber(m) * 60000
    end
    power:schedule(action, delay)
    if delay > 0 then
        shell.print(describe(action) .. " scheduled in " .. minutes(delay) .. ", use 'shutdown -c' to cancel.")
        shell.print("")
        shell.print("Broadcast message from root@" .. network:hostname() .. ":")
        shell.print("")
        if #opts.message > 0 then
            shell.print(table.concat(opts.message, " "))
        end
        shell.print("The system will " .. (action == "reboot" and "reboot" or "power off") .. " in " ..
                        minutes(delay) .. "!")
    end
end

return shutdown
