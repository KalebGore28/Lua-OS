-- bin/hostname.lua
-- hostname [NAME]   shows or sets the host name, like the hostname command
-- from inetutils.
--
-- The name comes from /etc/hostname, else the computer case's nick (see
-- lib/hostname.lua). Setting it lasts until the computer restarts, as on
-- Linux, and tells the other computers on the network.
local command = require("command")
local network = require("network")

local hostname = command("hostname", "Show or set the system's host name.",
    "A new name lasts until the computer restarts. To keep one, write it to /etc/hostname, or set the " ..
    "computer case's nick in-game (used when /etc/hostname doesn't exist).")
hostname:argument("name", "The new host name: letters, digits and '-', up to 63 characters."):args("?")
hostname:flag("-s --short", "Show the name without a domain (Lua-OS names never have one).")

function hostname.run(opts, shell)
    if not opts.name then
        shell.print(network:hostname())
        return
    end
    local ok, err = network:setHostname(opts.name)
    if not ok then
        shell.eprint("hostname: " .. err)
        return command.FAILURE
    end
end

return hostname
