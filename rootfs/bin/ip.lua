-- bin/ip.lua
-- ip link [show [dev] NAME]       shows the network interfaces, like iproute2.
-- ip neigh [show] [dev NAME]      shows the computers this one has found.
-- ip neigh flush {all | dev NAME} forgets them.
--
-- FicsIt-Networks has no IP addresses: a network card is reached by its
-- UUID, so that is shown as the link address, and neighbours are listed by
-- host name (see lib/network.lua). Objects can be shortened the way
-- iproute2 allows: "ip l" is "ip link", "ip n" is "ip neigh".
local command = require("command")
local network = require("network")

local ip = command("ip", "Show and manipulate network interfaces.",
    "Objects: link, neigh. Commands for link: show [[dev] NAME]. Commands for neigh: show [dev NAME], " ..
    "flush {all | dev NAME}.")
ip:argument("object", "What to work on: link or neigh."):args("?")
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

local function neigh(words, shell)
    local action = words[1] or "show"
    local dev
    for i, word in ipairs(words) do
        if word == "dev" then
            dev = words[i + 1]
            if not dev then
                shell.print('Command line is not complete. Try option "help"')
                return 255
            end
        end
    end
    if dev then
        local exists = false
        for _, card in ipairs(network.netcards) do
            exists = exists or card.dev.name == dev
        end
        if not exists then
            shell.print('Cannot find device "' .. dev .. '"')
            return 1
        end
    end

    if matches(action, "flush") then
        if not dev and words[2] ~= "all" then
            shell.print("Flush requires arguments.")
            return 255
        end
        local kept = {}
        for _, n in ipairs(network.neighbours) do
            if dev and n.card.dev.name ~= dev then
                kept[#kept + 1] = n
            end
        end
        network.neighbours = kept
        return
    end
    if not matches(action, "show") and not matches(action, "list") and action ~= "dev" then
        shell.print('Command "' .. action .. '" is unknown, try "ip neigh help".')
        return 255
    end
    local now = computer.millis()
    for _, n in ipairs(network.neighbours) do
        if not dev or n.card.dev.name == dev then
            local state = now - n.updated < network.REACHABLE_MS and "REACHABLE" or "STALE"
            shell.print(("%s dev %s lladdr %s %s"):format(n.name, n.card.dev.name, n.address, state))
        end
    end
end

function ip.run(opts, shell)
    local object = opts.object
    if not object or object == "help" then
        shell.print(ip:get_usage())
        shell.print("where  OBJECT := { link | neigh }")
        return object and 0 or 255
    end
    if matches(object, "link") then
        return link(opts.command, shell)
    end
    if matches(object, "neighbour") or matches(object, "neighbor") then
        return neigh(opts.command, shell)
    end
    shell.print('Object "' .. object .. '" is unknown, try "ip help".')
    return 255
end

return ip
