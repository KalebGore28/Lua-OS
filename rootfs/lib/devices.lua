-- lib/devices.lua
-- The device manager: finds hardware and hands each device to its driver,
-- like the Linux driver core and udev.
--
-- Drivers live in /lib/modules/<subsystem>/<driver>.lua and return a table:
--
--   return {
--       name = "gpu_t1",                  -- shown by lsmod
--       description = "FicsIt GPU T1",
--       match = {                          -- the devices it drives
--           {bus = "pci", class = "FINComputerGPU",
--            kind = "VGA compatible controller",  -- shown by lspci
--            label = "FicsIt GPU T1"},
--       },
--       -- A match can also give `type` (like "Build_GPU_T1_C") to take only
--       -- objects of that type, as Linux matches PCI IDs: GPU T1 and T2
--       -- cards are both FINComputerGPU. Or `types`, a list of Lua patterns
--       -- (like "^Build_PowerPole"), for game buildings with no class of
--       -- their own in FicsIt-Networks: they are matched as Buildable.
--       prefix = "gpu",                    -- devices are named gpu0, gpu1, ...
--       letters = false,                   -- true: sda, sdb, ... instead
--       probe = function(dev) end,         -- a device was found; return false, err to refuse it
--       remove = function(dev) end,        -- the device is gone
--       event = function(dev, name, ...) end,  -- optional: an event the device sent
--       tick = function(dev) end,         -- optional: called about once a second
--       ondemand = true,                   -- optional: tick only while subscribed
--       subscribed = function(dev) end,    -- optional: its first subscriber came
--       unsubscribed = function(dev) end,  -- optional: its last one went
--       childEvent = function(dev, child, name, ...) end,
--                                          -- optional: an event from a part of the
--                                          -- device (see devices.addChild)
--   }
--
-- A device (`dev`) is a table:
--   name     "gpu0"
--   object   the FicsIt-Networks object (or a drive's UUID)
--   bus      "pci", "network" or "drive"
--   class    the FicsIt-Networks class it matched
--   kind     what sort of device it is, like "Ethernet controller"
--   label    its product name, like "FicsIt Network Card"
--   type     the object's type from tostring, like "Build_GPU_T1_C"
--   driver   the driver table, or nil if no driver took it
--
-- Buses:
--   pci      cards in the computer case        computer.getPCIDevices(class)
--   network  things connected by cable         component.findComponent(class)
--   drive    drives FicsIt-Networks put in /dev  filesystem.children("/dev")
--
-- Subscriptions: an on-demand driver (ondemand = true) keeps watching a
-- device, reading it every second, only while some program has subscribed
-- to it (devices:subscribe); nobody watching, nothing is read, and a
-- command that wants the device now subscribes, looks, and lets go. All
-- subscribers share the one tick a second, however many there are. A
-- subscription belongs to the process that made it and ends with it (a
-- command that exits or is killed, a service that stops), or when it is
-- given back (devices:unsubscribe); one made with owner false is kept
-- until given back.
--
-- FicsIt-Networks objects can't be table keys (two handles to the same
-- object are == but not the same key), so devices are kept in a list and
-- compared with ==.

local objects = require("objects")
local log = require("log")
-- Loaded now: after a save load the files can't be read until remounted.
local saveload = require("saveload")

local devices = {
    MODULE_DIR = "/lib/modules",
    SCAN_MS = 1000,     -- how often to look for added or removed hardware
    PCI_MS = 5000,      -- how often to list the cards in the case
    drivers = {},       -- loaded drivers, in load order
    list = {},          -- devices present now, in the order they were found
    children = {},      -- {object, key, dev}: parts of devices that send their own events
    byKey = {},         -- objects.key(object) -> device
    childByKey = {},    -- objects.key(object) -> child
    byId = {},          -- a network component's id -> device
    subs = {},          -- subscriptions: {dev, pid (nil: kept until given back)}
}

-- Local Functions --
local insert, remove, sort, concat = table.insert, table.remove, table.sort, table.concat
---------------------

local last_scan = nil
local last_pci = nil
-- For each driver match, the components it turned down (id or key -> true).
local rejected = setmetatable({}, {__mode = "k"})

-- Listing /dev worked at least once since this computer booted; when it
-- last failed (ms), so a computer that never had it doesn't try every second.
local drives_seen, drives_failed_at = false, nil
local DRIVE_RETRY_MS = 30000

--- The drives in /dev are gone. When FicsIt-Networks loads a save (from the
--- game's menu) it carries on with the computers where they were, but
--- without their filesystem: /dev and / are no longer mounted, so nothing
--- can be read or written, and every failed listing costs the game a slow
--- stack trace. Seen in-game 2026-12-18. A computer that had its drives
--- restarts (a fresh boot mounts them); one that never had them waits.
local function drivesGone(err)
    drives_failed_at = computer.millis()
    if drives_seen then
        -- Mount them again if FicsIt-Networks lets us, so this lands in the
        -- log, then start over.
        pcall(filesystem.initFileSystem, "/dev")
        if root_uuid then
            pcall(filesystem.mount, "/dev/" .. root_uuid, "/")
        end
        -- The next boot says which shell programs this stops.
        saveload.remember()
        log.warn("devices", "The drives in /dev are gone (", err, "): the game loaded a save and carried on ",
            "with this computer without its filesystem. Restarting.")
        pcall(log.flush)
        computer.reset()
        return
    end
    log.warn("devices", "Could not list the drives in /dev: ", err, " (trying again in ", DRIVE_RETRY_MS / 1000, " s)")
end

--- Every network component's id (findComponent with an empty nick
--- matches all), or nil if they can't be listed.
local function listEverything()
    if not component then
        return nil
    end
    local ok, found = pcall(component.findComponent, "")
    return ok and type(found) == "table" and found or nil
end

--- A set of ids: {count = n, [id] = true}.
local function idSet(ids)
    local set = {count = #ids}
    for _, id in ipairs(ids) do
        set[id] = true
    end
    return set
end

--- Whether ids are the ones in set (none came, none went).
local function sameIds(set, ids)
    if not set or set.count ~= #ids then
        return false
    end
    for _, id in ipairs(ids) do
        if not set[id] then
            return false
        end
    end
    return true
end

--- Finds the objects of one class on one bus. Errors are logged, not raised.
--- nil when the bus could not be listed: what was found before is kept.
local function listBus(bus, class)
    if bus == "drive" and drives_failed_at and computer.millis() - drives_failed_at < DRIVE_RETRY_MS then
        return nil
    end
    local ok, found = pcall(function()
        if bus == "drive" then
            local drives = {}
            for _, name in ipairs(filesystem.children("/dev")) do
                if name ~= "serial" then
                    insert(drives, name)
                end
            end
            return drives
        end
        local classObject = findClass(class)
        if not classObject then
            return {}
        end
        if bus == "pci" then
            return computer.getPCIDevices(classObject)
        elseif bus == "network" then
            if not component then
                return {}
            end
            -- The ids only: scan asks for the objects it hasn't seen.
            return component.findComponent(classObject)
        end
        error("unknown bus '" .. tostring(bus) .. "'")
    end)
    if ok then
        if bus == "drive" then
            drives_seen, drives_failed_at = true, nil
        end
        return found
    end
    if bus == "drive" then
        drivesGone(tostring(found))
        return nil
    end
    log.warn("devices", "Could not list ", bus, " ", tostring(class), ": ", found)
    return nil
end

--- The first free name for a driver: gpu0, gpu1, ... or sda, sdb, ...
local function newName(driver)
    local prefix = driver.prefix or driver.name
    local n = 0
    while true do
        local name = driver.letters and prefix .. string.char(97 + n) or prefix .. n
        local taken = false
        for _, dev in ipairs(devices.list) do
            if dev.name == name then
                taken = true
                break
            end
        end
        if not taken then
            return name
        end
        n = n + 1
    end
end

--- A short name for an object's type, from tostring: "Object<Build_Screen_C>: ..."
function devices.typeName(object)
    if type(object) == "string" then
        return "drive"
    end
    return objects.typeName(object)
end

--- Does the object's type fit one of the patterns?
function devices.typeMatches(object, patterns)
    local name = devices.typeName(object)
    for _, pattern in ipairs(patterns) do
        if name:find(pattern) then
            return true
        end
    end
    return false
end

--- Loads every driver in /lib/modules/<subsystem>/.
function devices.loadModules(self)
    if not filesystem.isDir(self.MODULE_DIR) then
        log.status("FAILED", "devices", "No module folder at ", self.MODULE_DIR)
        return
    end
    local subsystems = filesystem.children(self.MODULE_DIR)
    sort(subsystems)
    local failed = 0
    for _, subsystem in ipairs(subsystems) do
        local dir = concat({self.MODULE_DIR, "/", subsystem})
        if filesystem.isDir(dir) then
            local files = filesystem.children(dir)
            sort(files)
            for _, file in ipairs(files) do
                local path = concat({dir, "/", file})
                if file:match("%.lua$") and filesystem.isFile(path) then
                    local ok, driver = pcall(filesystem.doFile, path)
                    if ok and type(driver) == "table" and driver.match then
                        driver.name = driver.name or file:gsub("%.lua$", "")
                        driver.subsystem = subsystem
                        driver.path = path
                        insert(self.drivers, driver)
                        log.info("devices", "Loaded module ", driver.name, " (", path, ")")
                    else
                        failed = failed + 1
                        log.status("FAILED", "devices", "Failed to load module ", path, ": ",
                            ok and "it did not return a driver" or tostring(driver))
                    end
                end
            end
        end
    end
    if failed == 0 then
        log.status("OK", "devices", "Started Load Kernel Modules")
    end
end

--- Hands a new device to its driver.
local function attach(self, found)
    local driver = found.driver
    local dev = {
        name = newName(driver),
        object = found.object,
        key = found.key,
        id = found.id,
        bus = found.match.bus,
        class = found.match.class,
        kind = found.match.kind or "Device",
        label = found.match.label or driver.description or driver.name,
        type = devices.typeName(found.object)
    }
    insert(self.list, dev)
    if dev.key then
        self.byKey[dev.key] = dev
    end
    if dev.id then
        self.byId[dev.id] = dev
    end
    local ok, accepted, err = pcall(driver.probe, dev)
    if ok and accepted ~= false then
        dev.driver = driver
        log.info("devices", "Bound ", dev.name, " (", dev.type, ") to ", driver.name)
    else
        log.status("FAILED", "devices", "Driver ", driver.name, " could not start ", dev.name, ": ",
            tostring(ok and err or accepted))
    end
end

--- One subscriber fewer for dev; the driver hears when it was the last.
local function release(dev)
    dev.subscribers = (dev.subscribers or 1) - 1
    if dev.subscribers <= 0 then
        dev.subscribers = nil
        if dev.driver and dev.driver.unsubscribed then
            local ok, err = pcall(dev.driver.unsubscribed, dev)
            if not ok then
                log.warn("devices", "Driver ", dev.driver.name, " failed letting go of ", dev.name, ": ", err)
            end
        end
    end
end

--- Subscribes to dev: an on-demand driver watches it while any
--- subscription is held. owner is the PID it belongs to (left out: the
--- process running now; false: nobody, kept until unsubscribe). Returns
--- the subscription, for devices:unsubscribe.
function devices.subscribe(self, dev, owner)
    if owner == nil then
        local entry = require("process").running()
        owner = entry and entry.pid or false
    end
    local sub = {dev = dev, pid = owner or nil}
    insert(self.subs, sub)
    dev.subscribers = (dev.subscribers or 0) + 1
    if dev.subscribers == 1 and dev.driver and dev.driver.subscribed then
        local ok, err = pcall(dev.driver.subscribed, dev)
        if not ok then
            log.warn("devices", "Driver ", dev.driver.name, " failed starting to watch ", dev.name, ": ", err)
        end
    end
    return sub
end

--- Gives a subscription back. True if it was held.
function devices.unsubscribe(self, sub)
    for i, s in ipairs(self.subs) do
        if s == sub then
            remove(self.subs, i)
            release(s.dev)
            return true
        end
    end
    return false
end

--- How many subscriptions dev has (0: nobody is watching it).
function devices.subscribers(self, dev)
    return dev.subscribers or 0
end

--- Ends the subscriptions of processes that are gone, and of dev if given
--- (it was removed).
local function sweep(self, gone)
    local subs = self.subs
    if #subs == 0 then
        return
    end
    local processes = require("process").table
    for i = #subs, 1, -1 do
        local s = subs[i]
        if s.dev == gone or (s.pid and not processes[s.pid]) then
            remove(subs, i)
            if s.dev ~= gone then
                release(s.dev)
            end
        end
    end
end

--- Tells a device's driver it is gone.
local function detach(self, i)
    local dev = remove(self.list, i)
    sweep(self, dev)
    dev.subscribers = nil
    if dev.key and self.byKey[dev.key] == dev then
        self.byKey[dev.key] = nil
    end
    if dev.id and self.byId[dev.id] == dev then
        self.byId[dev.id] = nil
    end
    devices:removeChild(dev)
    if dev.driver and dev.driver.remove then
        local ok, err = pcall(dev.driver.remove, dev)
        if not ok then
            log.warn("devices", "Driver ", dev.driver.name, " failed removing ", dev.name, ": ", err)
        end
    end
    log.info("devices", "Removed ", dev.name)
end

--- Looks for hardware that was added or removed. Does nothing if the last
--- look was less than SCAN_MS ago, unless `force` is true.
---@param force boolean
function devices.scan(self, force)
    local now = computer.millis()
    if not force and last_scan and now - last_scan < self.SCAN_MS then
        return
    end
    last_scan = now

    local perf = require("perf")
    local listed = perf.on and computer.millis()
    -- Everything present now, each with the first driver that matches it.
    -- Each bus and class is listed once (several drivers match Factory), and
    -- a network component is only fetched when it is new: one this computer
    -- has is kept, and one a match turned down is remembered (a component's
    -- type never changes).
    local lists = {}
    local here = {} -- id or key -> true, for each device still present
    local present = {} -- new ones: {object, key, id, driver, match}
    local unlisted = {} -- buses that could not be listed: their devices stay
    -- Listing each class and going over what it finds, for each driver's
    -- match, cost 14 to 23 ms a second on steel-factory (44 devices, 28
    -- matches; the lists themselves 4.4 ms, FicsIt Lua being slow). So
    -- first every network component is listed at once (0.2 ms): the same
    -- ids as at the last full look means nothing came or went, and the
    -- network is left as it is (unlisted). Cards in the case are listed
    -- every PCI_MS.
    local everything = listEverything()
    local same = everything ~= nil and sameIds(self.networkIds, everything)
    local skip = {network = same, pci = last_pci ~= nil and now - last_pci < self.PCI_MS}
    if not skip.pci then
        last_pci = now
    end
    local proxyFailed = false
    for _, driver in ipairs(self.drivers) do
        for _, match in ipairs(driver.match) do
            local listKey = match.bus .. "\0" .. tostring(match.class)
            local found = lists[listKey]
            if found == nil then
                found = not skip[match.bus] and listBus(match.bus, match.class) or false
                lists[listKey] = found
            end
            if found == false then
                unlisted[match.bus] = true
            else
                local refused = rejected[match]
                if not refused then
                    refused = {}
                    rejected[match] = refused
                end
                for _, item in ipairs(found) do
                    local id = match.bus == "network" and item or nil
                    local object, k
                    if id then
                        if not here[id] and not refused[id] then
                            if self.byId[id] then
                                here[id] = true
                            else
                                local ok, proxy = pcall(component.proxy, id)
                                object = ok and proxy or nil
                                k = object and objects.key(object)
                                proxyFailed = proxyFailed or not k
                            end
                        end
                    else
                        object, k = item, objects.key(item)
                        if k and (here[k] or refused[k]) then
                            object = nil
                        elseif k and self.byKey[k] then
                            here[k], object = true, nil
                        end
                    end
                    if object and k then
                        if (not match.type or devices.typeName(object) == match.type) and
                            (not match.types or devices.typeMatches(object, match.types)) then
                            here[id or k] = true
                            insert(present, {object = object, key = k, id = id, driver = driver, match = match})
                        else
                            refused[id or k] = true
                        end
                    end
                end
            end
        end
    end

    -- What a full look at the network saw, for the next scan to compare
    -- with (not kept if a component couldn't be fetched: looked at again).
    if not skip.network then
        self.networkIds = (everything and not unlisted.network and not proxyFailed) and idSet(everything) or nil
    end
    if listed then
        perf.add("devices: finding hardware", computer.millis() - listed)
    end
    for i = #self.list, 1, -1 do
        local dev = self.list[i]
        if not unlisted[dev.bus] and not here[dev.id or dev.key or ""] then
            detach(self, i)
        end
    end
    -- The computer's own devices first (drive, GPU, screen, cards), then
    -- the network's: at boot the screen is up before the factory is found,
    -- so it can show the boot as it goes (see boot/hardware.lua).
    for pass = 1, 2 do
        for _, found in ipairs(present) do
            if (found.id == nil) == (pass == 1) then
                attach(self, found)
            end
        end
    end

    self:tickDrivers()
end

--- Calls the drivers' ticks (devices:scan does, about once a second):
--- drivers that do some work regularly, like routing items; an on-demand
--- one only for the devices someone subscribed to. Subscriptions of
--- processes that are gone end first.
function devices.tickDrivers(self)
    local perf = require("perf")
    sweep(self)
    for _, dev in ipairs(self.list) do
        if dev.driver and dev.driver.tick and (not dev.driver.ondemand or dev.subscribers) then
            local started = perf.on and computer.millis()
            local ok, err = xpcall(dev.driver.tick, function(e)
                return debug.traceback(tostring(e), 2)
            end, dev)
            if started then
                perf.add("devices: " .. dev.driver.name .. " ticks", computer.millis() - started)
            end
            if not ok then
                -- Logged with where it happened the first time; the same
                -- error again is only counted, so the log isn't flooded.
                local first = tostring(err):match("^[^\n]*")
                if dev.tick_error ~= first then
                    dev.tick_error, dev.tick_errors = first, 1
                    log.warn("devices", "Driver ", dev.driver.name, " failed its tick for ", dev.name, ": ", err)
                else
                    dev.tick_errors = dev.tick_errors + 1
                    if dev.tick_errors % 60 == 0 then
                        log.warn("devices", "Driver ", dev.driver.name, " still failing its tick for ", dev.name,
                            " (", dev.tick_errors, " times): ", first)
                    end
                end
            elseif dev.tick_error then
                log.info("devices", "Driver ", dev.driver.name, " works again for ", dev.name, " (failed ",
                    dev.tick_errors, " times)")
                dev.tick_error, dev.tick_errors = nil, nil
            end
        end
    end
end

--- Tells the device manager that `object` is a part of `dev` that sends
--- its own events (like a module on a control panel, which is not
--- connected by cable itself): they go to dev's driver as childEvent.
function devices.addChild(self, dev, object)
    local k = objects.key(object)
    local child = k and self.childByKey[k]
    if child then
        child.dev = dev
        return
    end
    child = {object = object, key = k, dev = dev}
    insert(self.children, child)
    if k then
        self.childByKey[k] = child
    end
    pcall(event.listen, object)
end

--- Forgets a part (or, with no object, every part of `dev`).
function devices.removeChild(self, dev, object)
    for i = #self.children, 1, -1 do
        local child = self.children[i]
        if child.dev == dev and (object == nil or objects.same(child.object, object)) then
            -- A part taken off sends nothing more; only a live one is ignored.
            if objects.valid(child.object) then
                pcall(event.ignore, child.object)
            end
            if child.key and self.childByKey[child.key] == child then
                self.childByKey[child.key] = nil
            end
            remove(self.children, i)
        end
    end
end

--- Hands an event to the driver of the device that sent it.
---@return boolean true if a driver took it
function devices.handleEvent(self, name, sender, ...)
    local k = objects.key(sender)
    local dev = k and self.byKey[k]
    if not dev then
        -- A part of a device (devices.addChild)?
        local child = k and self.childByKey[k]
        if child and child.dev.driver and child.dev.driver.childEvent then
            local ok, err = pcall(child.dev.driver.childEvent, child.dev, sender, name, ...)
            if not ok then
                log.warn("devices", "Driver ", child.dev.driver.name, " failed handling ", name, " from a part of ",
                    child.dev.name, ": ", err)
            end
            return true
        end
        return false
    end
    if not (dev.driver and dev.driver.event) then
        return false
    end
    local ok, err = pcall(dev.driver.event, dev, name, ...)
    if not ok then
        log.warn("devices", "Driver ", dev.driver.name, " failed handling ", name, " from ", dev.name, ": ", err)
    end
    return true
end

--- The device named `name` (like "gpu0"), or nil.
function devices.get(self, name)
    for _, dev in ipairs(self.list) do
        if dev.name == name then
            return dev
        end
    end
    return nil
end

return devices
