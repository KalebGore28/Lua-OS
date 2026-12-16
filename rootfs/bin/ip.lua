-- bin/ip.lua
-- ip link [show [dev] NAME]   shows the network interfaces, like iproute2.
--
-- FicsIt-Networks has no IP addresses: a network card is reached by its
-- UUID, so that is shown as the link address. Objects can be shortened the
-- way iproute2 allows: "ip l" is "ip link".
local command = require("command")
local network = require("network")

local ip = command("ip", "Show and manipulate network interfaces.",
    "Objects: link. Commands for link: show [[dev] NAME].")
ip:argument("object", "What to work on: link."):args("?")
ip:argument("command", "What to do, and its arguments."):args("*")

--- True if `word` is a prefix of `full` (as iproute2 matches objects).
local function matches(word, full)
    return word ~= "" and full:sub(1, #word) == word
end

--- Reads a property, or returns nil if the card doesn't have it.
local function get(object, key)
    local ok, value = pcall(function()
        return object[key]
    end)
    if ok then
        return value
    end
    return nil
end

local function showLink(shell, index, card)
    local dev = card.dev
    shell.print(("%d: %s: <BROADCAST,UP,LOWER_UP> state UP"):format(index, dev.name))
    shell.print("    link/ficsit " .. tostring(get(card.object, "id") or "unknown"))
    local nick = get(card.object, "nick")
    if nick and nick ~= "" then
        shell.print("    alias " .. nick)
    end
end

local function link(words, shell)
    local action = words[1] or "show"
    if not matches(action, "show") and not matches(action, "list") then
        shell.print('Command "' .. action .. '" is unknown, try "ip link help".')
        return 255
    end
    local name = words[2]
    if name == "dev" then
        name = words[3]
    end
    local found = false
    for i, card in ipairs(network.netcards) do
        if not name or card.dev.name == name then
            showLink(shell, i, card)
            found = true
        end
    end
    if name and not found then
        shell.print('Device "' .. name .. '" does not exist.')
        return 1
    end
end

function ip.run(opts, shell)
    local object = opts.object
    if not object or object == "help" then
        shell.print(ip:get_usage())
        shell.print("where  OBJECT := { link }")
        return object and 0 or 255
    end
    if matches(object, "link") then
        return link(opts.command, shell)
    end
    shell.print('Object "' .. object .. '" is unknown, try "ip help".')
    return 255
end

return ip
