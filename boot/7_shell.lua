local filesystemLib = require("filesystem")
local internetLib = require("internet")
local networkLib = require("network")
local timeLib = require("time")
local gpuLib = require("gpu")

local processLib = require("process")
local processes = {}

local mstart = computer.millis()
local mstop = 0
while true do
    print(mstop - mstart)
    mstart = computer.millis()
    timeLib.delay(0.005)
    filesystemLib:autodetect()
    internetLib:autodetect()
    networkLib:autodetect()
    gpuLib:autodetect()
    mstop = computer.millis()
end