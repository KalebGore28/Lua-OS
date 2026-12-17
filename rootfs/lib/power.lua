-- lib/power.lua
-- Powering off and rebooting, like systemd's shutdown (used by the
-- shutdown, reboot and poweroff commands).
--
-- power:schedule("poweroff" | "reboot", delay_ms) arranges it; the main loop
-- calls power:tick() every tick. When the time comes it goes in two ticks:
--   1. every network connection is reset, so other computers know at once,
--      and status lines are shown ("Reached target Power-Off");
--   2. the next tick, once the screen has shown them, the log is written and
--      FicsIt-Networks' computer.stop() or computer.reset() is called.
local log = require("log")

local power = {
    pending = nil -- {action, at (computer.millis), stage}
}

local millis = computer.millis

--- Arranges a power-off or reboot `delay_ms` from now (0 for now). A new
--- one replaces one already scheduled.
---@param action string "poweroff" or "reboot"
---@param delay_ms number
function power.schedule(self, action, delay_ms)
    self.pending = {action = action, at = millis() + (delay_ms or 0), stage = 0}
    log.info("power", action, " scheduled in ", math.floor((delay_ms or 0) / 1000), " s")
end

--- Cancels a scheduled power-off or reboot. True if there was one.
function power.cancel(self)
    local had = self.pending ~= nil and self.pending.stage == 0
    if had then
        self.pending = nil
        log.info("power", "Shutdown cancelled")
    end
    return had
end

--- The scheduled action and how many milliseconds are left, or nil.
function power.scheduled(self)
    local p = self.pending
    if not p then
        return nil
    end
    return p.action, math.max(0, p.at - millis())
end

--- Main loop: carries out a scheduled power-off or reboot when it is due.
function power.tick(self)
    local p = self.pending
    if not p or millis() < p.at then
        return
    end
    local reboot = p.action == "reboot"
    if p.stage == 0 then
        p.stage = 1
        -- Stop services first, as systemd does before the network goes.
        local has_services, services = pcall(require, "services")
        if has_services then
            services:stopAll()
        end
        -- Close every socket, as the kernel does when processes are killed.
        local ok, socket = pcall(require, "socket")
        if ok then
            local open = 0
            for _, entry in ipairs(socket:list()) do
                local sock = entry.socket
                pcall(sock.abort or sock.close, sock)
                open = open + 1
            end
            log.status("OK", "init", "Stopped target Network (", open, " sockets closed)")
        end
        log.status("OK", "init", "Reached target ", reboot and "System Reboot" or "System Power-Off")
        log.status("OK", "init", reboot and "Rebooting." or "Powering off.")
        return
    end
    -- Stage 1: the screen has shown the lines above.
    log.info("power", reboot and "Rebooting" or "Powering off")
    log.flush()
    if reboot then
        computer.reset()
    else
        computer.stop()
    end
end

return power
