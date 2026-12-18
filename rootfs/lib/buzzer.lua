-- lib/buzzer.lua
-- The buzzer subsystem, like the PC speaker on Linux. The modular_pole
-- driver hands it Modular Indicator Poles; their buzzer modules are found
-- through the pole each time (lib/modpole.lua), so modules built or taken
-- off in the game are seen at once.
--
-- A buzzer module plays one tone at a time: beep() starts it, stop() ends
-- it. Its properties (frequency in Hz, volume, attack and decay) shape the
-- tone; they are read and set with pcall, as a buzzer may refuse some.
--
-- self.poles: {dev, object}, the poles connected by cable.
-- self.owners: {object, token}: who last used each buzzer. A tune keeps
--   playing only while it is still the owner, so another buzzer command
--   (or buzzer stop) ends it.
-- self.held: {object, decay}: buzzers whose decay is stretched to hold a
--   note, and their own decay to put back. Kept here, not by the command,
--   so a command that takes a held buzzer still puts back the right one.
local objects = require("objects")
local log = require("log")
local modpole = require("modpole")

local insert, remove = table.insert, table.remove

local buzzer = {
    poles = {},
    owners = {},
    held = {},
    -- The properties a buzzer has, in the order they are shown.
    PROPERTIES = {"frequency", "volume", "attackTime", "attackCurve", "decayTime", "decayCurve"}
}

--- Driver API: a pole was found.
function buzzer.add(self, dev)
    insert(self.poles, {dev = dev, object = dev.object})
end

--- Driver API: a pole is gone.
function buzzer.remove(self, dev)
    for i, pole in ipairs(self.poles) do
        if objects.same(pole.object, dev.object) then
            remove(self.poles, i)
            return
        end
    end
end

--- Every buzzer module on every pole, then every buzzer on a control
--- panel: {object, pole = {dev, object} (the pole or panel), number (its
--- module number there), modules (how many there are), place (a panel's:
--- "buzzer 2", as the panel command numbers it)}. Both kinds have the same beep(), stop() and
--- properties, in FicsIt-Networks' docs.
function buzzer.list(self)
    local list = {}
    for _, pole in ipairs(self.poles) do
        local found, total = modpole.modulesOf(pole.object, "buzzer")
        for _, m in ipairs(found) do
            insert(list, {object = m.object, pole = pole, number = m.number, modules = total})
        end
    end
    -- Loaded here, not at the top: lib/panels.lua loads much more.
    local ok, panels = pcall(require, "panels")
    if ok then
        for _, p in ipairs(panels.list) do
            local found = panels.modulesOf(p, "buzzer")
            for _, m in ipairs(found) do
                insert(list, {object = m.object, pole = {dev = p.dev, object = p.object}, number = m.number,
                              modules = #found, place = "buzzer " .. m.number})
            end
        end
    end
    return list
end

--- A property of a buzzer (see PROPERTIES), or nil.
function buzzer.get(object, name)
    local ok, value = pcall(function()
        return object[name]
    end)
    if ok then
        return value
    end
    return nil
end

--- Sets a property. False and why if the buzzer refused.
function buzzer.set(object, name, value)
    local ok, err = pcall(function()
        object[name] = value
    end)
    if not ok then
        log.debug("buzzer", "Setting ", name, " failed: ", tostring(err))
    end
    return ok, not ok and tostring(err) or nil
end

--- Starts the tone. False and why if it refused.
function buzzer.beep(object)
    local ok, err = pcall(function()
        object:beep()
    end)
    return ok, not ok and tostring(err) or nil
end

--- Ends the tone.
function buzzer.stop(object)
    local ok, err = pcall(function()
        object:stop()
    end)
    return ok, not ok and tostring(err) or nil
end

--- Stretches a buzzer's decay to at least `seconds`, so a note lasts;
--- release() puts its own decay back. False if it has no decay to set.
function buzzer.hold(self, object, seconds)
    local entry
    for _, e in ipairs(self.held) do
        if objects.same(e.object, object) then
            entry = e
        end
    end
    if not entry then
        local decay = buzzer.get(object, "decayTime")
        if type(decay) ~= "number" then
            return false
        end
        entry = {object = object, decay = decay}
        insert(self.held, entry)
    end
    return buzzer.set(object, "decayTime", math.max(entry.decay, seconds))
end

--- Puts back the decay hold() stretched.
function buzzer.release(self, object)
    for i, e in ipairs(self.held) do
        if objects.same(e.object, object) then
            remove(self.held, i)
            buzzer.set(object, "decayTime", e.decay)
            return
        end
    end
end

--- Changes one of a buzzer's own settings, which stays (a held note's
--- decay too: it is what release() puts back).
function buzzer.configure(self, object, name, value)
    if name == "decayTime" then
        for _, e in ipairs(self.held) do
            if objects.same(e.object, object) then
                e.decay = value
            end
        end
    end
    return buzzer.set(object, name, value)
end

--- True while the buzzer says it is playing (nil if it can't say).
function buzzer.isPlaying(object)
    local value = buzzer.get(object, "isPlaying")
    if type(value) == "boolean" then
        return value
    end
    return nil
end

--- Takes a buzzer: a tune playing on it stops. Returns a token for owns().
function buzzer.claim(self, object)
    local token = {}
    for _, entry in ipairs(self.owners) do
        if objects.same(entry.object, object) then
            entry.token = token
            return token
        end
    end
    insert(self.owners, {object = object, token = token})
    return token
end

--- True while `token` (from claim) is still the buzzer's latest owner.
function buzzer.owns(self, object, token)
    for _, entry in ipairs(self.owners) do
        if objects.same(entry.object, object) then
            return entry.token == token
        end
    end
    return false
end

return buzzer
