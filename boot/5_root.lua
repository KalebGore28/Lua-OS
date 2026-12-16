-- Hardware Libs
local filesystemLib = require("filesystem")
local internetLib = require("internet")
local networkLib = require("network")
local gpuLib = require("gpu")
local eventLib = require("events")

-- Process Lib
local processLib = require("process")
local log = require("log")

-- Thread Functions
local shell_func = filesystem.doFile("/root/Lua-OS/run/shell.lua")
local _, shell = processLib.create("shell", shell_func, _ENV, 1) -- immediate root perms temporary

-- Processes
local processes = {
    shell = shell
}

log.info("root", "Entering main loop")

local function main_loop()
    while true do
        eventLib:handleEvent(1)
        filesystemLib:autodetect()
        internetLib:autodetect()
        networkLib:autodetect()
        gpuLib:autodetect()
        processLib:handle(processes)
        gpuLib:buffer_flush()
        log.flush()
    end
end

-- If the main loop itself crashes, write the traceback to the log before the computer stops.
local ok, err = xpcall(main_loop, debug.traceback)
if not ok then
    log.error("root", "Main loop crashed:\n", err)
    computer.panic(err)
end
