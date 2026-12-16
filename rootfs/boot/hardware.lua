-- /boot/hardware.lua
-- Finds the drives, cards, GPUs and screens that are plugged in now. The main
-- loop keeps checking for hardware added or removed later.

-- Listen for the computer case's own events.
event.listen(computer.getInstance())

-- Initializes filesystems.
local filesystemLib = require("filesystem")
filesystemLib:autodetect()

-- Initializes internet card.
local internetLib = require("internet")
internetLib:autodetect()

-- Initializes network cards.
local networkLib = require("network")
networkLib:autodetect()

-- Initializes GPUs.
local gpuLib = require("gpu")
gpuLib:autodetect()
