-- lib/perf.lua
-- Where the computer's time goes, like Linux's perf stat. Off until perf
-- start(): then the main loop (boot/init.lua), the device manager and the
-- event handler add up the milliseconds each part of their work takes,
-- and perf.stop() returns the totals. Off, it costs one test a step.
--
--   perf.add("gpu", ms)        -- by the code being measured, if perf.on
--   perf.start(); ...; local report = perf.stop()
--   report.ms                  -- how long it ran
--   report.sections["gpu"]     -- {ms = 120, calls = 600}
--
-- computer.millis() counts whole milliseconds, so a step shorter than that
-- shows up as 0 or 1 at random; over a few seconds the totals are right.
local perf = {on = false}

local millis = computer.millis
local sections, since = {}, 0

--- Adds `ms` to a section's total (call only while perf.on).
function perf.add(name, ms)
    local s = sections[name]
    if not s then
        s = {ms = 0, calls = 0}
        sections[name] = s
    end
    s.ms, s.calls = s.ms + ms, s.calls + 1
end

--- Runs f(...) and adds the time it took to section `name` when perf is on.
function perf.time(name, f, ...)
    if not perf.on then
        return f(...)
    end
    local started = millis()
    local a, b, c = f(...)
    perf.add(name, millis() - started)
    return a, b, c
end

--- Starts counting, from zero.
function perf.start()
    sections, since = {}, millis()
    perf.on = true
end

--- Stops counting. {ms = how long it counted, sections = {name = {ms, calls}}}.
function perf.stop()
    perf.on = false
    return {ms = millis() - since, sections = sections}
end

return perf
