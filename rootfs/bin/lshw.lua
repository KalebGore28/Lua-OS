-- bin/lshw.lua
-- lshw [-short | -businfo] [-class CLASS]   lists the hardware, like Linux's
-- lshw: the cards in the computer case (what lspci shows), the drives, and
-- the things connected by network cable (screens, Speaker Poles, Indicator
-- Poles and the modules on Modular Indicator Poles), which no other command
-- lists.
--
-- Without options it prints a tree with each device's details; -short
-- prints one line each, -businfo the same with where each one is plugged
-- in. -class (or -C) keeps one class: display, network, disk, multimedia,
-- led, factory, input, memory, bus or system.
local devices = require("devices")
local network = require("network")

local insert, concat = table.insert, table.concat

local HELP = [[usage: lshw [-short | -businfo] [-class CLASS]

Lists the hardware: the cards in the computer case, the drives, and the
things connected by network cable.

  -short          one line for each device
  -businfo        one line each, with where it is plugged in
  -class CLASS    only this class (also -C): system memory bus display
                  network disk multimedia led factory input
  -h, --help      this help]]

-- The lshw class for each driver subsystem (the folder in /lib/modules).
local CLASSES = {graphics = "display", net = "network", inet = "network", block = "disk", sound = "multimedia",
                 leds = "led", factory = "factory", panels = "input"}

-- The buses, in the order they are shown.
local BUSES = {
    {bus = "pci", path = "/0/100", description = "PCI bus (cards in the computer case)"},
    {bus = "drive", path = "/0/1", description = "Drive bays"},
    {bus = "network", path = "/0/2", description = "FicsIt Network (things connected by cable)"}
}

local function nickOf(object)
    if type(object) == "string" then
        return nil
    end
    local ok, nick = pcall(function()
        return object.nick
    end)
    return ok and type(nick) == "string" and nick ~= "" and nick or nil
end

local function size(bytes)
    if bytes >= 1024 * 1024 then
        return ("%.1fMiB"):format(bytes / 1024 / 1024)
    end
    return ("%dKiB"):format(math.floor(bytes / 1024))
end

--- Everything to show, in order: {path, name, class, description, depth,
--- details = {{key, value}...}}.
local function inventory()
    local rows = {}
    local host = network:hostname() or "lua-os"
    local okCase, case = pcall(computer.getInstance)
    local caseType = okCase and case and devices.typeName(case) or "?"
    insert(rows, {path = "", class = "system", description = "Computer", title = host, depth = 0,
                  details = {{"description", "Computer"}, {"product", "FicsIt Computer Case"}, {"type", caseType}}})
    local ok, _, capacity = pcall(computer.getMemory)
    if ok and tonumber(capacity) then
        insert(rows, {path = "/0/0", class = "memory", description = size(tonumber(capacity)) .. " System memory",
                      title = "memory", depth = 1, details = {{"description", "System memory"},
                                                              {"size", size(tonumber(capacity))}}})
    end
    for _, b in ipairs(BUSES) do
        local found = {}
        for _, dev in ipairs(devices.list) do
            if dev.bus == b.bus then
                insert(found, dev)
            end
        end
        if #found > 0 then
            insert(rows, {path = b.path, class = "bus", description = b.description, title = b.bus, depth = 1,
                          details = {{"description", b.description}}})
            for i, dev in ipairs(found) do
                local class = dev.driver and CLASSES[dev.driver.subsystem] or "generic"
                -- Nicknames you give buildings (cards use theirs for Lua-OS's own notes).
                local nick = b.bus == "network" and nickOf(dev.object) or nil
                local businfo
                if b.bus == "pci" then
                    businfo = ("pci@0000:00:%02x.0"):format(i - 1) -- the slot lspci shows
                elseif b.bus == "drive" then
                    businfo = "drive@" .. tostring(dev.object)
                else
                    businfo = "network@" .. tostring(i - 1)
                end
                local details = {{"description", dev.kind}, {"product", dev.label}}
                if nick then
                    insert(details, {"nickname", nick})
                end
                insert(details, {"logical name", dev.name})
                insert(details, {"bus info", businfo})
                if dev.driver then
                    insert(details, {"configuration", "driver=" .. dev.driver.name})
                end
                insert(details, {"type", dev.type or "?"})
                insert(rows, {
                    path = b.path .. "/" .. (i - 1),
                    name = dev.name,
                    class = class,
                    description = dev.label .. (nick and (' "' .. nick .. '"') or ""),
                    businfo = businfo,
                    title = class,
                    depth = 2,
                    details = details
                })
                -- Parts a driver finds through the device (a Modular
                -- Indicator Pole's modules), one level below it.
                local okParts, parts = false, nil
                if dev.driver and dev.driver.parts then
                    okParts, parts = pcall(dev.driver.parts, dev)
                end
                for j, part in ipairs(okParts and type(parts) == "table" and parts or {}) do
                    insert(rows, {
                        path = b.path .. "/" .. (i - 1) .. "/" .. (j - 1),
                        class = part.class,
                        description = part.description .. " (" .. dev.name .. ", " .. part.position .. ")",
                        businfo = businfo .. "/" .. (j - 1),
                        title = part.class,
                        depth = 3,
                        details = {{"description", part.description}, {"position", part.position},
                                   {"part of", dev.name}, {"type", part.type}}
                    })
                end
            end
        end
    end
    return rows
end

return function(args, shell)
    local mode, only = "tree", nil
    local i = 1
    while i <= #args do
        local a = args[i]
        if a == "-h" or a == "--help" or a == "-help" then
            shell.print(HELP)
            return 0
        elseif a == "-short" or a == "--short" then
            mode = "short"
        elseif a == "-businfo" or a == "--businfo" then
            mode = "businfo"
        elseif a == "-class" or a == "--class" or a == "-C" then
            only = args[i + 1]
            if not only then
                shell.eprint("lshw: " .. a .. " needs a class")
                return 2
            end
            i = i + 1
        else
            shell.eprint("lshw: unknown option " .. a .. " (try lshw --help)")
            return 2
        end
        i = i + 1
    end

    local rows = {}
    for _, row in ipairs(inventory()) do
        if not only or row.class == only then
            insert(rows, row)
        end
    end
    if only and #rows == 0 then
        shell.eprint("lshw: no " .. only .. " devices")
        return 1
    end

    if mode == "short" or mode == "businfo" then
        local first = mode == "short" and "H/W path" or "Bus info"
        local width = #first
        for _, row in ipairs(rows) do
            local key = mode == "short" and row.path or (row.businfo or "")
            width = math.max(width, #key)
        end
        local line = "%-" .. width .. "s  %-8s %-11s %s"
        local header = line:format(first, "Device", "Class", "Description")
        shell.print(header)
        shell.print(("="):rep(#header + 12))
        for _, row in ipairs(rows) do
            local key = mode == "short" and row.path or (row.businfo or "")
            shell.print(line:format(key, row.name or "", row.class, row.description))
        end
        return 0
    end

    -- The tree: each node and its details, indented by depth.
    for _, row in ipairs(rows) do
        local indent = only and 0 or row.depth
        local pad = ("   "):rep(indent)
        shell.print(pad .. ((row.depth > 0 or only) and "*-" or "") .. row.title)
        local parts = {}
        for _, d in ipairs(row.details) do
            insert(parts, pad .. "     " .. d[1] .. ": " .. tostring(d[2]))
        end
        shell.print(concat(parts, "\n"))
    end
    return 0
end
