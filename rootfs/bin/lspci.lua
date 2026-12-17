-- bin/lspci.lua
-- lspci [-k] [-v]   lists the cards in the computer case, like Linux's lspci.
--
-- Slots are numbered in the order the cards were found. Screens and other
-- things connected by network cable aren't PCI devices, so they aren't
-- listed here: lshw lists everything.
local command = require("command")
local devices = require("devices")

local lspci = command("lspci", "List the PCI devices (cards in the computer case).",
    "Things connected by network cable aren't PCI devices: lshw lists them, and everything else.")
lspci:flag("-k", "Show the kernel driver handling each device.")
lspci:flag("-v --verbose", "Show more about each device (implies -k).")

function lspci.run(opts, shell)
    local slot = 0
    for _, dev in ipairs(devices.list) do
        if dev.bus == "pci" then
            shell.print(("00:%02x.0 %s: %s"):format(slot, dev.kind, dev.label))
            if opts.verbose then
                shell.print("\tDevice name: " .. dev.name)
                shell.print("\tFicsIt type: " .. dev.type)
            end
            if (opts.k or opts.verbose) and dev.driver then
                shell.print("\tKernel driver in use: " .. dev.driver.name)
                shell.print("\tKernel modules: " .. dev.driver.name)
            end
            slot = slot + 1
        end
    end
end

return lspci
