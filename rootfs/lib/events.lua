-- lib/events.lua
-- Takes events from the game and hands each one to the process it is for.
--
--   - Events from a GPU (keys, mouse on its screen) go to the process that
--     owns that screen (see gpuLib.add_lessor).
--   - Events from a device whose driver has an event() function go to the
--     driver (see lib/devices.lua).
--   - Events from a device a process subscribed to go to that process:
--       local events = require("events")
--       events:subscribe(process, device)
--   - Each event name is logged the first time it arrives, with its sender
--     and arguments, so the names FicsIt-Networks uses show up in
--     /var/log/HOSTNAME.log.
--
-- A process reads its events with process:pullEvent(), which returns a table:
-- {name, ...} (the sender is left out), or nil when there are none.
--
-- Screen events from a GPU T1, as seen in-game:
--   OnMouseMove  x, y, buttons
--   OnMouseDown  x, y, buttons    (1 = left button)
--   OnMouseUp    x, y, buttons
--   OnKeyDown    char code, key code, modifiers    ("d" gives 68, 68, 0)
--   OnKeyChar    character, modifiers              ("d", 0)
--   OnKeyUp      char code, key code, modifiers
--
-- A GPU T2 sends the same key events. Its mouse events give a Vector2D
-- position (.x, .y, in pixels) instead of x, y:
--   OnMouseMove, OnMouseDown, OnMouseUp, OnMouseEnter, OnMouseLeave
--                position, modifiers
--   OnMouseWheel position, wheel delta, modifiers
--
-- Modifiers are bits: 1 left mouse, 2 right mouse, 4 Ctrl, 8 Shift, 16 Alt.

local objects = require("objects")
local gpuLib = require("gpu")
local devices = require("devices")
local log = require("log")

local eventsLib = {
    -- {device = <object>, process = <process>}, in the order they were made
    subscriptions = {}
}

-- Local Functions --
local perf = require("perf")
local listen, ignore, pull, insert, remove = event.listen, event.ignore, event.pull, table.insert, table.remove
---------------------

local seen = {} -- "name sender" of the events already logged

local function isAlive(process)
    return process.mainThread == nil or process.mainThread.isAlive
end

--- Sends a device's events to a process. Starts listening to the device.
---@param process table
---@param device table a component or PCI device
function eventsLib.subscribe(self, process, device)
    for _, sub in ipairs(self.subscriptions) do
        if sub.device == device and sub.process == process then
            return
        end
    end
    listen(device)
    insert(self.subscriptions, {device = device, process = process})
end

--- Stops sending a device's events to a process.
---@param process table
---@param device table
function eventsLib.unsubscribe(self, process, device)
    local still_used = false
    for i = #self.subscriptions, 1, -1 do
        local sub = self.subscriptions[i]
        if sub.device == device then
            if sub.process == process then
                remove(self.subscriptions, i)
            else
                still_used = true
            end
        end
    end
    if not still_used then
        ignore(device)
    end
end

--- Passes an event to every live process subscribed to its sender.
---@return boolean true if at least one process got it
local function deliver(self, name, sender, ...)
    local delivered = false
    for i = #self.subscriptions, 1, -1 do
        local sub = self.subscriptions[i]
        if objects.same(sub.device, sender) then
            if isAlive(sub.process) then
                sub.process:pushEvent(name, ...)
                delivered = true
            else
                remove(self.subscriptions, i)
            end
        end
    end
    return delivered
end

--- Waits up to `timeout` seconds for one event and hands it on.
---@param timeout number
---@return number|nil milliseconds spent handling it, nil if none came
function eventsLib.handleEvent(self, timeout)
    local packed = table.pack(pull(timeout))
    local name, sender = packed[1], packed[2]
    if name == nil then
        return nil
    end
    local started = computer.millis()
    local args = table.pack(select(3, table.unpack(packed, 1, packed.n)))

    local handled = gpuLib:gpuEvent(name, sender, table.unpack(args, 1, args.n))
    if not handled then
        -- The device's driver sees it first (like an interrupt handler),
        -- then any process that subscribed to the device.
        local by_driver = devices:handleEvent(name, sender, table.unpack(args, 1, args.n))
        if perf.on then
            perf.add("events: " .. name, computer.millis() - started)
        end
        local by_process = deliver(self, name, sender, table.unpack(args, 1, args.n))
        handled = by_driver or by_process
    end

    -- Log each kind of event once, with its arguments, so the real names and
    -- argument orders can be read from the log.
    -- Once per kind and sender (two GPUs each have their own).
    local key = name .. " " .. (objects.valid(sender) and tostring(sender) or "invalid")
    if not seen[key] then
        seen[key] = true
        local shown = {}
        for i = 1, args.n do
            shown[i] = log.str(args[i])
        end
        log.debug("events", handled and "" or "unhandled ", "'", name, "' from ", log.str(sender), " (",
            table.concat(shown, ", "), ")")
    end
    return computer.millis() - started
end

return eventsLib
