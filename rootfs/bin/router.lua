-- bin/router.lua
-- router [WHICH] [block|allow ...]   shows or sets what a Network Router
-- lets cross between the two networks it joins.
--
-- A tool for the game's buildings, so it reads like plain words (the same
-- pattern as indicator), while behaving like any other command.
--   router                               every router and what may cross
--   router Core                          one, in detail (also a number, router0)
--   router Core block port 873           stop that port crossing
--   router Core allow port 873           let it cross again
--   router Core block updates            words for Lua-OS's ports: names, ping,
--                                        tcp, updates
--   router Core allow only ports 1 6     nothing else may cross
--   router Core block computer lua-os-73aa   by host name (or card address)
--   router Core allow everything         back to the default: all may cross
--
-- A router has two filters, one for message ports and one for computers
-- (network card addresses). Each is a block list (all may cross except
-- what is listed: the default) or an allow list (only what is listed may
-- cross). block and allow work in either: they add to or take from the
-- list as needed. allow only ... turns a filter into an allow list.
local devices = require("devices")
local network = require("network")

local insert, concat = table.insert, table.concat
local OK, FAIL, USAGE = 0, 1, 2

local HELP = [[usage: router [WHICH] [block|allow ...]

Shows or sets what a Network Router lets cross between its two networks.

  router                                 every router and what may cross
  router Core                            one router, in detail
  router Core block port 873             stop port 873 crossing
  router Core allow port 873             let it cross again
  router Core allow only ports 1 6       nothing else may cross
  router Core block computer lua-os-73aa stop that computer's messages
  router Core allow everything           back to the default

WHICH   the router's nickname (set it in the game), a number from the list,
        or a device name like router0. Left out: the only router.
Ports   numbers, or Lua-OS's own: names (1, name lookups), ping (1),
        tcp (6: nc, curl, downloads), updates (873 and 874: finding
        update and package mirrors)
Computers   host names, or network card addresses

  -q, --quiet   print nothing but warnings     -h, --help   this help]]

-- What Lua-OS uses each port for (see lib/network.lua and lib/update.lua).
local PORT_NAMES = {[1] = "names and ping", [6] = "TCP", [873] = "update discovery", [874] = "update replies"}
local PORT_WORDS = {names = {1}, ping = {1}, tcp = {6}, updates = {873, 874}}
-- What stops working when a Lua-OS port can't cross.
local PORT_HARM = {
    [1] = "computers on the other side can't find each other by name or ping",
    [6] = "nc, curl, and luaos-update and pacman downloads stop across it",
    [873] = "luaos-update and pacman won't find mirrors on the other side",
    [874] = "luaos-update and pacman won't hear mirrors on the other side"
}

local FILTERS = {
    port = {list = "PortList", mode = "isWhitelist", noun = "port", plural = "ports"},
    addr = {list = "AddrList", mode = "isAddrWhitelist", noun = "computer", plural = "computers"}
}

---------------------------------------------------------------------------
-- The router's filters. Every call is guarded: the docs for these are thin,
-- and a call the game doesn't like must not stop the command.

local function guarded(f)
    local ok, a = pcall(f)
    if ok then
        return a
    end
    return nil, tostring(a)
end

--- A filter: {allow = bool, items = {...}}, or nil and why.
local function readFilter(object, kind)
    local f = FILTERS[kind]
    local allow, err = guarded(function()
        return object[f.mode]
    end)
    if err then
        return nil, err
    end
    local list, lerr = guarded(function()
        return object["get" .. f.list](object)
    end)
    if lerr then
        return nil, lerr
    end
    local items = {}
    for _, v in ipairs(type(list) == "table" and list or {}) do
        insert(items, kind == "port" and math.floor(tonumber(v) or 0) or tostring(v))
    end
    table.sort(items, function(a, b)
        return tostring(a) < tostring(b)
    end)
    if kind == "port" then
        table.sort(items)
    end
    return {allow = allow == true, items = items}
end

local function contains(items, value)
    for _, v in ipairs(items) do
        if v == value then
            return true
        end
    end
    return false
end

--- True if `value` may cross under filter `filter`.
local function crosses(filter, value)
    return contains(filter.items, value) == filter.allow
end

local function setMode(object, kind, allow)
    local f = FILTERS[kind]
    local _, err = guarded(function()
        object[f.mode] = allow
    end)
    return not err, err
end

local function addItem(object, kind, value)
    local f = FILTERS[kind]
    local _, err = guarded(function()
        object["add" .. f.list](object, value)
    end)
    return not err, err
end

local function removeItem(object, kind, value)
    local f = FILTERS[kind]
    local _, err = guarded(function()
        object["remove" .. f.list](object, value)
    end)
    return not err, err
end

---------------------------------------------------------------------------
-- Showing

local function portText(port)
    return PORT_NAMES[port] and (port .. " (" .. PORT_NAMES[port] .. ")") or tostring(port)
end

local function computerText(address)
    return network:nameOf(address) or address
end

--- "all", "all except ...", "only ...", "none".
local function describe(filter, kind)
    local names = {}
    for _, v in ipairs(filter.items) do
        insert(names, kind == "port" and portText(v) or computerText(v))
    end
    if filter.allow then
        return #names == 0 and "none" or ("only " .. concat(names, ", "))
    end
    return #names == 0 and "all" or ("all except " .. concat(names, ", "))
end

local function nickOf(object)
    local ok, nick = pcall(function()
        return object.nick
    end)
    return ok and type(nick) == "string" and nick ~= "" and nick or nil
end

--- The routers, numbered: {dev, object, nick, name, number}.
local function routers()
    local list = {}
    for _, dev in ipairs(devices.list) do
        if dev.driver and dev.driver.name == "network_router" then
            local nick = nickOf(dev.object)
            insert(list, {dev = dev, object = dev.object, nick = nick, name = nick or dev.name})
        end
    end
    for i, r in ipairs(list) do
        r.number = i
    end
    return list
end

local function pick(list, word)
    local n = tonumber(word)
    if n and list[n] then
        return list[n]
    end
    local lower = word:lower()
    for _, r in ipairs(list) do
        if r.dev.name == lower or (r.nick and r.nick:lower() == lower) then
            return r
        end
    end
    return nil
end

local function showList(list, shell)
    shell.print(("%-3s %-16s %-30s %s"):format("#", "NAME", "PORTS", "COMPUTERS"))
    for _, r in ipairs(list) do
        local ports, perr = readFilter(r.object, "port")
        local addrs, aerr = readFilter(r.object, "addr")
        shell.print(("%-3d %-16s %-30s %s"):format(r.number, r.name, ports and describe(ports, "port") or
            ("? (" .. perr .. ")"), addrs and describe(addrs, "addr") or ("? (" .. aerr .. ")")))
    end
end

local function showOne(r, shell)
    shell.print(r.name .. (r.nick and (" (" .. r.dev.name .. ")") or ""))
    local ports, perr = readFilter(r.object, "port")
    local addrs, aerr = readFilter(r.object, "addr")
    shell.print("  Ports that may cross:      " .. (ports and describe(ports, "port") or ("? " .. perr)))
    shell.print("  Computers that may cross:  " .. (addrs and describe(addrs, "addr") or ("? " .. aerr)))
    if ports then
        local function yes(ok)
            return ok and " yes" or " NO"
        end
        local parts = {"names and ping" .. yes(crosses(ports, 1)), "TCP" .. yes(crosses(ports, 6)),
                       "updates" .. yes(crosses(ports, 873) and crosses(ports, 874))}
        shell.print("  Lua-OS traffic:            " .. concat(parts, ", "))
    end
end

---------------------------------------------------------------------------
-- Changing

--- Reads "block|allow [only] [all|everything] [port(s)|computer(s)] VALUES"
--- into {verb, only, all, kinds = {port = bool, addr = bool}, ports = {},
--- computers = {}}, or nil and what is wrong.
local function parseChange(words)
    local c = {ports = {}, computers = {}, kinds = {}}
    local i = 1
    c.verb = words[i] and words[i]:lower()
    if c.verb ~= "block" and c.verb ~= "allow" then
        return nil, "'" .. tostring(words[i]) .. "': say block or allow (try router --help)"
    end
    i = i + 1
    if words[i] and words[i]:lower() == "only" then
        c.only, i = true, i + 1
    end
    local w = words[i] and words[i]:lower()
    if w == "everything" then
        c.all, c.kinds.port, c.kinds.addr, i = true, true, true, i + 1
    elseif w == "all" then
        c.all, i = true, i + 1
    end
    local kind -- from a word like "ports"
    w = words[i] and words[i]:lower()
    if w == "port" or w == "ports" then
        kind, i = "port", i + 1
    elseif w == "computer" or w == "computers" or w == "address" or w == "addresses" then
        kind, i = "addr", i + 1
    end
    if c.all then
        if kind then
            c.kinds[kind] = true
        elseif not c.kinds.port then
            c.kinds.port, c.kinds.addr = true, true
        end
        if words[i] then
            return nil, "nothing should follow 'all': '" .. words[i] .. "'"
        end
        return c
    end
    for j = i, #words do
        local value = words[j]
        local n = tonumber(value)
        local expanded = PORT_WORDS[value:lower()]
        if kind ~= "addr" and n then
            if n % 1 ~= 0 or n < 1 or n > 65535 then
                return nil, value .. " isn't a port (1 to 65535)"
            end
            insert(c.ports, n)
        elseif kind ~= "addr" and expanded then
            for _, p in ipairs(expanded) do
                insert(c.ports, p)
            end
        elseif kind == "port" then
            return nil, "'" .. value .. "' isn't a port"
        else
            insert(c.computers, value)
        end
    end
    if #c.ports == 0 and #c.computers == 0 then
        return nil, "block or allow what? (try router --help)"
    end
    if c.only and c.verb ~= "allow" then
        return nil, "say 'allow only ...' (only what is listed may cross)"
    end
    c.kinds.port, c.kinds.addr = #c.ports > 0, #c.computers > 0
    return c
end

--- Applies a change to one router. False and why if a call failed.
local function apply(r, c, shell)
    local object = r.object
    -- Computers by address.
    local addresses = {}
    for _, name in ipairs(c.computers) do
        local address, err = network:resolve(name, shell.tick)
        if not address then
            return false, "can't find computer " .. name .. ": " .. tostring(err)
        end
        insert(addresses, address)
    end
    local values = {port = c.ports, addr = addresses}
    for _, kind in ipairs({"port", "addr"}) do
        if c.kinds[kind] then
            local filter, err = readFilter(object, kind)
            if not filter then
                return false, err
            end
            local ok, why = true, nil
            if c.all or c.only then
                -- A fresh filter: allow all (an empty block list), block all
                -- (an empty allow list), or allow only these.
                local allow = c.only or c.verb == "block"
                for _, v in ipairs(filter.items) do
                    ok, why = removeItem(object, kind, v)
                    if not ok then
                        return false, why
                    end
                end
                if filter.allow ~= allow then
                    ok, why = setMode(object, kind, allow)
                    if not ok then
                        return false, why
                    end
                end
                for _, v in ipairs(c.only and values[kind] or {}) do
                    ok, why = addItem(object, kind, v)
                    if not ok then
                        return false, why
                    end
                end
            else
                -- block in a block list or allow in an allow list: add.
                local add = (c.verb == "block") ~= filter.allow
                for _, v in ipairs(values[kind]) do
                    local listed = contains(filter.items, v)
                    if add and not listed then
                        ok, why = addItem(object, kind, v)
                    elseif not add and listed then
                        ok, why = removeItem(object, kind, v)
                    end
                    if not ok then
                        return false, why
                    end
                end
            end
        end
    end
    return true
end

return function(args, shell)
    local words, quiet = {}, false
    for _, a in ipairs(args) do
        if a == "-h" or a == "--help" then
            shell.print(HELP)
            return OK
        elseif a == "-q" or a == "--quiet" then
            quiet = true
        elseif a:sub(1, 1) == "-" and not tonumber(a) then
            shell.eprint("router: unknown option " .. a .. " (try router --help)")
            return USAGE
        else
            insert(words, a)
        end
    end
    local list = routers()
    if #list == 0 then
        shell.eprint("router: no Network Routers found (connect one to this computer's network)")
        return FAIL
    end

    -- WHICH: the first word, if it names a router.
    local chosen = words[1] and pick(list, words[1])
    if chosen then
        table.remove(words, 1)
    elseif words[1] and tonumber(words[1]) then
        shell.eprint("router: there is no router " .. words[1] .. " (" .. #list .. " found)")
        return USAGE
    end
    if #words == 0 then
        if chosen then
            showOne(chosen, shell)
        elseif #list == 1 then
            showOne(list[1], shell)
        else
            showList(list, shell)
        end
        return OK
    end
    if not chosen then
        local w = words[1]:lower()
        if w ~= "block" and w ~= "allow" then
            shell.eprint("router: no router called '" .. words[1] .. "' (try router to list them)")
            return USAGE
        elseif #list > 1 then
            shell.eprint("router: which router? Name one first, like: router 1 " .. concat(words, " "))
            return USAGE
        end
        chosen = list[1]
    end

    local change, err = parseChange(words)
    if not change then
        shell.eprint("router: " .. err)
        return USAGE
    end
    local before = readFilter(chosen.object, "port")
    local ok, why = apply(chosen, change, shell)
    if not ok then
        shell.eprint("router: " .. chosen.name .. ": " .. tostring(why))
        return FAIL
    end
    -- What it is now, read back from the router.
    local after = readFilter(chosen.object, "port")
    if not quiet then
        showOne(chosen, shell)
    end
    if before and after then
        for _, port in ipairs({1, 6, 873, 874}) do
            if crosses(before, port) and not crosses(after, port) then
                shell.eprint(("warning: port %s can't cross %s now: %s."):format(portText(port), chosen.name,
                    PORT_HARM[port]))
            end
        end
    end
    local addrs = readFilter(chosen.object, "addr")
    for _, card in ipairs(network.netcards) do
        if addrs and card.address and not crosses(addrs, card.address) then
            shell.eprint("warning: this computer's messages can't cross " .. chosen.name .. " now.")
            break
        end
    end
    return OK
end
