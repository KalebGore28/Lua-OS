-- lib/drones.lua
-- Drone Ports. The drone_port driver hands them here; the drone command
-- reads them.
--
-- FicsIt-Networks 1.3.0 knows nothing about drones: a port is a plain
-- Factory, it sends no signals, the drone itself can't be reached, and its
-- power reads 0. What a port does show is its inventories, in this order:
-- what it sends (filled by its belts), what it received (emptied by its
-- belt), the drone's fuel, and power shards. The belts only ever add to
-- the outbox and only ever take from the inbox, so the driver reads the two
-- item counts once a second: when the outbox drops, a drone picked up a
-- load ("sent"), and when the inbox rises, one dropped a load ("received").
-- The amount is what changed in that second, so it is short by what the
-- belts moved meanwhile (about 20 items a second a belt). An item taken out
-- by hand counts as a pickup too.
--
-- self.ports: {dev, object, out, inbox, fuel (inventories), outCount,
--   inCount, outItem, at, sent, received, lastSent, lastReceived, events = {{seq,
--   at, what = "sent"|"received", count, item}...}} (the last EVENTS).
local objects = require("objects")
local inventory = require("inventory")
local log = require("log")

local insert, remove = table.insert, table.remove
local read, call = objects.read, objects.call

local drones = {
    EVENTS = 50,
    ports = {}
}

local seq = 0

--- The latest event number, so a command can wait for newer ones.
function drones.seq()
    return seq
end

local function firstItem(inv)
    local items = inventory.contents(inv, true)
    return items[1] and items[1].name or nil, items[1] and items[1].form
end

local function record(p, what, count, inv, known)
    seq = seq + 1
    local item, form = firstItem(inv)
    if not item and known then
        item, form = known.item, known.form
    end
    insert(p.events, {seq = seq, at = computer.millis(), what = what, count = count, item = item, form = form})
    while #p.events > drones.EVENTS do
        remove(p.events, 1)
    end
end

function drones.find(self, dev)
    for _, p in ipairs(self.ports) do
        if p.dev == dev then
            return p
        end
    end
    return nil
end

local function counts(p)
    return tonumber(p.out and read(p.out, "itemCount")) or 0, tonumber(p.inbox and read(p.inbox, "itemCount")) or 0
end

--- Driver API: a port was found.
function drones.add(self, dev)
    local invs = call(dev.object, "getInventories") or {}
    local p = {dev = dev, object = dev.object, out = invs[1], inbox = invs[2], fuel = invs[3], sent = 0,
               received = 0, events = {}}
    p.outCount, p.inCount = counts(p)
    p.at = computer.millis()
    insert(self.ports, p)
    log.status("OK", "drone", "Found ", dev.label, " ", dev.name)
end

--- Driver API: it is gone.
function drones.remove(self, dev)
    for i, p in ipairs(self.ports) do
        if p.dev == dev then
            remove(self.ports, i)
            log.status("WARN", "drone", dev.label, " ", dev.name, " was removed")
            return
        end
    end
end

--- Driver API: about once a second (two reads into the game).
function drones.tick(self, dev)
    local p = self:find(dev)
    if not p then
        return
    end
    local now = computer.millis()
    local outCount, inCount = counts(p)
    if outCount < p.outCount then
        p.sent = p.sent + 1
        p.lastSent = now
        -- A drone that takes everything leaves nothing to name it by.
        record(p, "sent", p.outCount - outCount, p.out, p.outItem)
    end
    if outCount > 0 and (p.outCount == 0 or not p.outItem) then
        local item, form = firstItem(p.out)
        p.outItem = item and {item = item, form = form} or nil
    end
    if inCount > p.inCount then
        p.received = p.received + 1
        p.lastReceived = now
        record(p, "received", inCount - p.inCount, p.inbox)
    end
    p.outCount, p.inCount, p.at = outCount, inCount, now
end

--- What a port holds now: {out = {items}, inbox = {items}, fuel = {items}}.
function drones.contents(p, full)
    return {out = inventory.contents(p.out, not full), inbox = inventory.contents(p.inbox, not full),
            fuel = inventory.contents(p.fuel, not full)}
end

drones.itemsText = inventory.itemsText

return drones
