-- /boot/init.lua
-- Like init on Linux: starts the shell, then runs the main loop for good.

-- Hardware Libs
local devices = require("devices")
local gpuLib = require("gpu")
local eventLib = require("events")
local socketLib = require("socket")
local powerLib = require("power")
local services = require("services")

-- Process Lib
local processLib = require("process")
local log = require("log")
local perf = require("perf")

-- PID 1 in the process table. Like Linux's init it ignores signals it has
-- no use for, so kill 1 does nothing. Its CPU time is the main loop's own
-- work (hardware, sockets, the screen), not the wait between ticks.
local init = processLib.register({
    pid = 1,
    ppid = 0,
    comm = "init",
    args = "/boot/init.lua",
    started = 0,
    state = function()
        return "Ss"
    end,
    signal = function()
        return true
    end
})
processLib.enter(init)

-- Enabled services first, like systemd starts them before the login prompt.
services:startEnabled()
-- After a restart for a save load: what it stopped (lib/saveload.lua).
require("saveload").report()

-- The shell draws the screen from here on (and the boot messages too).
require("bootscreen").stop()
local shell_func = filesystem.doFile("/bin/sh.lua")
local _, shell = processLib.create("shell", shell_func)
log.status("OK", "init", "Started Shell on tty1")

-- Processes
local processes = {
    shell = shell
}

log.info("root", "Entering main loop")

-- Processes are resumed once per tick. Between ticks the loop only handles
-- events, so a burst of input (like moving the mouse over a screen) can't
-- make programs run faster.
local TICK_MS = 50

local function main_loop()
    local next_tick = computer.millis()
    while true do
        -- Waiting for the next tick is idle time, not init's (see top).
        processLib.leave()
        repeat
            local wait = (next_tick - computer.millis()) / 1000
            local spent = eventLib:handleEvent(wait > 0 and wait or 0)
            if spent and perf.on then
                perf.add("events", spent)
            end
        until computer.millis() >= next_tick
        processLib.enter(init)
        next_tick = next_tick + TICK_MS
        if computer.millis() > next_tick then
            -- Running behind: start counting again rather than rushing to catch up.
            next_tick = computer.millis() + TICK_MS
        end

        -- Each step's time goes to perf when it is on (perf stat).
        perf.time("devices", devices.scan, devices)
        perf.time("processes", processLib.handle, processLib, processes)
        perf.time("services", services.tick, services) -- background services (see lib/services.lua)
        perf.time("sockets", socketLib.tick, socketLib) -- TCP timers, and segments to this computer
        perf.time("screen", gpuLib.buffer_flush, gpuLib)
        perf.time("log", log.flush)
        powerLib:tick() -- a shutdown or reboot that is due
    end
end

-- If the main loop itself crashes, write the traceback to the log before the computer stops.
local ok, err = xpcall(main_loop, debug.traceback)
if not ok then
    log.error("root", "Main loop crashed:\n", err)
    computer.panic(err)
end
