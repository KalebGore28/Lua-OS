-- bin/perf.lua
-- perf stat [-t SECONDS]   where the computer's time goes, like Linux's
-- perf stat: for SECONDS (default 10) the main loop, the device manager and
-- the event handler count the milliseconds each part of their work takes
-- (lib/perf.lua), and the processes' CPU time is read before and after.
local command = require("command")
local perfLib = require("perf")
local processLib = require("process")
local columns = require("columns")

local perf = command("perf", "Show where the computer's time goes.",
    "perf stat counts, for a while, how long each part of the main loop takes (the hardware, events, " ..
        "the processes, the services, sockets, drawing the screen, the log) and each process's CPU " ..
        "time. Times are in milliseconds; % is of the time it counted.")
perf:argument("action", "stat"):args("?")
perf:option("-t --time", "How many seconds to count (default 10)."):argname("<seconds>"):convert(tonumber)

-- The main loop's own steps, in the order it runs them.
local STEPS = {"events", "devices", "processes", "services", "sockets", "screen", "log"}

local function cpuTimes()
    local times = {}
    for _, p in ipairs(processLib.list()) do
        times[p.pid] = {cpu = p.cpu_ms or 0, comm = p.comm}
    end
    return times
end

local function pct(ms, total)
    return ("%.1f%%"):format(total > 0 and ms / total * 100 or 0)
end

function perf.run(opts, shell)
    local action = opts.action or "stat"
    if action ~= "stat" then
        shell.eprint("perf: unknown action '" .. action .. "' (try perf stat)")
        return command.USAGE
    end
    local seconds = opts.time or 10
    if seconds <= 0 then
        shell.eprint("perf: -t needs a number of seconds above 0")
        return command.USAGE
    end
    if perfLib.on then
        shell.eprint("perf: already counting (another perf stat is running)")
        return command.FAILURE
    end
    local before = cpuTimes()
    perfLib.start()
    local finished = shell.sleep(seconds)
    local report = perfLib.stop()
    local after = cpuTimes()
    local total = report.ms
    shell.print(("Counted for %.1f s%s."):format(total / 1000, finished and "" or " (stopped early)"))
    shell.print("")
    -- The main loop's steps, each with its parts below it, biggest first.
    local rows = {{"MAIN LOOP", "MS", "%", "CALLS", "MS/CALL"}}
    local busy = 0
    for _, step in ipairs(STEPS) do
        local s = report.sections[step]
        if s then
            busy = busy + s.ms
            rows[#rows + 1] = {step, s.ms, pct(s.ms, total), s.calls, ("%.2f"):format(s.ms / s.calls)}
            local parts = {}
            for name, part in pairs(report.sections) do
                if name:sub(1, #step + 2) == step .. ": " then
                    parts[#parts + 1] = {name = name:sub(#step + 3), s = part}
                end
            end
            table.sort(parts, function(a, b)
                return a.s.ms > b.s.ms or (a.s.ms == b.s.ms and a.name < b.name)
            end)
            for _, part in ipairs(parts) do
                rows[#rows + 1] = {"  " .. part.name, part.s.ms, pct(part.s.ms, total), part.s.calls,
                                   ("%.2f"):format(part.s.ms / part.s.calls)}
            end
        end
    end
    rows[#rows + 1] = {"all of it", busy, pct(busy, total), "", ""}
    rows[#rows + 1] = {"idle (waiting)", math.max(0, total - busy), pct(math.max(0, total - busy), total), "", ""}
    for _, line in ipairs(columns.format(rows, {width = shell.width or 80, shrink = {1}, right = {[2] = true,
        [3] = true, [4] = true, [5] = true}})) do
        shell.print(line)
    end
    -- Each process's CPU time over the same while (init's is the main loop's
    -- own work, and includes the steps above but processes and services).
    shell.print("")
    local procs = {}
    for pid, a in pairs(after) do
        local used = a.cpu - (before[pid] and before[pid].cpu or 0)
        if used > 0 then
            procs[#procs + 1] = {pid = pid, comm = a.comm, ms = used}
        end
    end
    table.sort(procs, function(a, b)
        return a.ms > b.ms
    end)
    rows = {{"PID", "PROCESS", "CPU MS", "%"}}
    for _, p in ipairs(procs) do
        rows[#rows + 1] = {p.pid, p.comm, p.ms, pct(p.ms, total)}
    end
    for _, line in ipairs(columns.format(rows, {width = shell.width or 80, shrink = {2}, right = {[1] = true,
        [3] = true, [4] = true}})) do
        shell.print(line)
    end
    return command.OK
end

return perf
