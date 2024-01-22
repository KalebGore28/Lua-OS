-- Hardware Libs
local filesystemLib = require("filesystem")
local internetLib = require("internet")
local networkLib = require("network")
local gpuLib = require("gpu")
local eventLib = require("events")

-- Process Lib
local processLib = require("process")

-- Thread Functions
local shell_func = filesystem.doFile("/root/Lua-OS/run/shell.lua")
local _, shell = processLib.create("shell", shell_func, _ENV, 1) -- immediate root perms temporary

-- Processes
local processes = {
    shell = shell
}

local mstart = computer.millis()
local mstop = 0
while true do
    -- print(mstop - mstart)
    -- mstart = computer.millis()
    eventLib:handleEvent(0.25)
    filesystemLib:autodetect()
    internetLib:autodetect()
    networkLib:autodetect()
    gpuLib:autodetect()
    processLib:handle(processes)
    gpuLib:buffer_flush()
    -- mstop = computer.millis()
end
