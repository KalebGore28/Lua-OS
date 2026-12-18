-- lib/leds.lua
-- The lights subsystem, like /sys/class/leds on Linux. The indicator_pole
-- driver hands it lights, which are named led0, led1, ...; the modular_pole
-- driver hands it Modular Indicator Poles (pole0, pole1, ...), whose light
-- modules are found through the pole (lib/modpole.lua).
--
-- A light has a colour (r, g, b, each 0 to 1) and a glow (how brightly it
-- shines, 0 to 5; FicsIt-Networks calls it emissive). Indicator Poles can be
-- stacked: each pole in a stack is its own light, and stack() finds the
-- others through the poles themselves, so the poles above work even when
-- only the bottom one is connected by cable.
--
-- self.lights: {dev, object}, the poles connected by cable.
-- self.owners: {object, token}: who last set each pole. A blink keeps
--   going only while it is still the owner, so setting a colour from
--   anywhere else (another indicator command) stops it.
local objects = require("objects")
local log = require("log")

local leds = {
    MAX_GLOW = 5,
    lights = {},
    owners = {}
}

local insert, remove = table.insert, table.remove

--- Driver API: a light was found.
function leds.add(self, dev)
    insert(self.lights, {dev = dev, object = dev.object})
    log.status("OK", "leds", "Found ", dev.label, " ", dev.name)
end

--- Driver API: a light is gone.
function leds.remove(self, dev)
    for i, light in ipairs(self.lights) do
        if objects.same(light.object, dev.object) then
            remove(self.lights, i)
            log.status("WARN", "leds", dev.label, " ", dev.name, " was removed")
            return
        end
    end
end

--- The light named `name` (like "led0"), or nil.
function leds.get(self, name)
    for _, light in ipairs(self.lights) do
        if light.dev.name == name then
            return light
        end
    end
    return nil
end

--- The light whose pole is `object`, or nil (a pole above one, not cabled).
function leds.find(self, object)
    for _, light in ipairs(self.lights) do
        if objects.same(light.object, object) then
            return light
        end
    end
    return nil
end

local function clamp(v, top)
    v = tonumber(v) or 0
    return v < 0 and 0 or (v > top and top or v)
end

--- Sets a pole's colour. All four values, always: FicsIt-Networks crashes
--- the game when a reflected call is missing one. False and why if the
--- pole refused.
function leds.setColor(object, r, g, b, glow)
    local ok, err = pcall(function()
        object:setColor(clamp(r, 1), clamp(g, 1), clamp(b, 1), clamp(glow, leds.MAX_GLOW))
    end)
    return ok, not ok and tostring(err) or nil
end

--- A pole's colour: r, g, b, glow; or nil and why.
function leds.getColor(object)
    local ok, r, g, b, e = pcall(function()
        return object:getColor()
    end)
    if not ok then
        return nil, tostring(r)
    end
    if type(r) ~= "number" and r ~= nil then
        -- A Modular Indicator Pole's light module gives one Color struct
        -- (r, g, b, a: a is the glow) instead of four numbers.
        local c = r
        local okc, cr, cg, cb, ca = pcall(function()
            return c.r, c.g, c.b, c.a
        end)
        if not okc then
            return nil, tostring(cr)
        end
        r, g, b, e = cr, cg, cb, ca
    end
    return tonumber(r) or 0, tonumber(g) or 0, tonumber(b) or 0, tonumber(e) or 0
end

--- Takes a pole: whatever set it before (a blink) stops. Returns a token
--- for owns().
function leds.claim(self, object)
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

--- True while `token` (from claim) is still the pole's latest owner.
function leds.owns(self, object, token)
    for _, entry in ipairs(self.owners) do
        if objects.same(entry.object, object) then
            return entry.token == token
        end
    end
    return false
end

--- The poles stacked with `object`, bottom first, and where it is in them.
function leds.stack(object)
    local function step(o, method)
        local ok, next = pcall(function()
            return o[method](o)
        end)
        return ok and next or nil
    end
    local bottom = object
    for _ = 1, 64 do
        local below = step(bottom, "getBottomPole")
        if not below or below == bottom then
            break
        end
        bottom = below
    end
    local list, at = {bottom}, 1
    for _ = 1, 64 do
        local above = step(list[#list], "getTopPole")
        if not above or above == list[#list] then
            break
        end
        insert(list, above)
    end
    for i, o in ipairs(list) do
        if objects.same(o, object) then
            at = i
        end
    end
    return list, at
end

return leds
