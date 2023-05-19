local filesystemLib = require("filesystem")
local internetLib = require("internet")
local networkLib = require("network")
local timeLib = require("time")
local gpuLib = require("gpu")

local processLib = require("process")
local processes = {}

while true do
    timeLib.delay(0.05)
    filesystemLib:autodetect()
    internetLib:autodetect()
    networkLib:autodetect()
    gpuLib:autodetect()
end