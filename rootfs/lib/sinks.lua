-- lib/sinks.lua
-- AWESOME Sinks. The resource_sink driver hands them here; the sink
-- command reads them.
--
-- FicsIt-Networks gives a sink the ResourceSink class: numCoupons, and per
-- track (0: resources, 1: exploration, DNA) getNumPoints,
-- getNumPointsToNextCoupon and getCouponProgress (a fraction). No signals.
-- The points and coupons are the game's, shared by every sink, so one sink
-- is enough to read them. The driver reads them every SAMPLE_MS (two trips
-- into the game) and keeps the last RATE_MS of readings, so the points a
-- second (and when the next coupon comes) can be told; it logs each new
-- coupon.
--
-- self.list: {dev, object}; self.samples: {{at, points, coupons}...}
local objects = require("objects")
local log = require("log")

local insert, remove = table.insert, table.remove
local read, call = objects.read, objects.call

local sinks = {
    SAMPLE_MS = 10000,
    RATE_MS = 60000,
    TRACKS = {[0] = "resources", [1] = "exploration (DNA)"},
    list = {},
    samples = {}
}

--- Driver API: a sink was found.
function sinks.add(self, dev)
    insert(self.list, {dev = dev, object = dev.object})
    log.status("OK", "sink", "Found ", dev.label, " ", dev.name)
    self.sampledAt = nil
    self:tick()
end

--- Driver API: it is gone.
function sinks.remove(self, dev)
    for i, s in ipairs(self.list) do
        if s.dev == dev then
            remove(self.list, i)
            log.status("WARN", "sink", dev.label, " ", dev.name, " was removed")
            return
        end
    end
end

--- The game's points and coupons, read through the first sink that
--- answers: {coupons, tracks = {[0] = {points, toNext, progress}, [1] = ...}}
--- (a track's numbers nil when they can't be read), or nil with no sink.
function sinks.read(self)
    for _, s in ipairs(self.list) do
        local coupons = read(s.object, "numCoupons")
        if type(coupons) == "number" then
            local info = {coupons = coupons, tracks = {}}
            for track = 0, 1 do
                -- Every argument given: a call with too few can crash the game.
                info.tracks[track] = {points = call(s.object, "getNumPoints", track),
                                      toNext = call(s.object, "getNumPointsToNextCoupon", track),
                                      progress = call(s.object, "getCouponProgress", track)}
            end
            return info
        end
    end
    return nil
end

--- Driver API: about once a second (each sink; one reading per SAMPLE_MS
--- for them all).
function sinks.tick(self)
    local now = computer.millis()
    if self.sampledAt and now - self.sampledAt < self.SAMPLE_MS then
        return
    end
    self.sampledAt = now
    local s = self.list[1]
    if not s then
        return
    end
    local points, coupons = call(s.object, "getNumPoints", 0), read(s.object, "numCoupons")
    if type(points) ~= "number" or type(coupons) ~= "number" then
        return
    end
    local last = self.samples[#self.samples]
    if last and coupons > last.coupons then
        log.info("sink", coupons - last.coupons == 1 and "A coupon is ready" or (coupons - last.coupons ..
            " coupons are ready"), " (", coupons, " to spend at the AWESOME Shop)")
    end
    insert(self.samples, {at = now, points = points, coupons = coupons})
    while #self.samples > 1 and now - self.samples[1].at > self.RATE_MS do
        remove(self.samples, 1)
    end
end

--- Resource points a second over the last RATE_MS, or nil (too few readings yet).
function sinks.rate(self)
    local first, last = self.samples[1], self.samples[#self.samples]
    if not first or last.at - first.at < self.SAMPLE_MS then
        return nil
    end
    return math.max(0, last.points - first.points) / ((last.at - first.at) / 1000)
end

return sinks
