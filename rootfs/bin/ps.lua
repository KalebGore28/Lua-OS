-- bin/ps.lua
-- ps [-efA] [-p PIDS] [-C NAMES] [aux]   lists processes, like procps ps.
--
-- Everything in the process table (see lib/process.lua): init, the shell,
-- each command it runs (each command of a pipeline) and the services. With
-- no option, the processes on this terminal (tty1, or pts/N over ssh).
-- Both styles work:
--   ps -ef    every process, with parent PID and whole command line
--   ps aux    every process, BSD style, with %CPU and state
-- STAT: R running, S waiting, T stopped; + in the foreground, s session leader.
-- STIME and START are the time since boot when it started (mm:ss), as
-- Lua-OS has no clock. There are no memory columns: FicsIt-Networks
-- measures memory only for the whole computer.
local command = require("command")
local processLib = require("process")

local ps = command("ps", "Report the running processes.",
    "With no option: the processes on this terminal. BSD-style letters work without a dash: a (all with a " ..
        "terminal), x (also those without), u (user format), as in ps aux.")
ps:argument("bsd", "BSD-style options, like aux."):args("*")
ps:flag("-e -A", "Select every process.")
ps:flag("-f", "Full format: UID, PPID, C (CPU %), STIME and the whole command line.")
ps:option("-p --pid", "Select these PIDs (comma-separated)."):argname("PIDS"):count("*")
ps:option("-C", "Select processes by command name (comma-separated)."):argname("NAMES"):count("*")
ps:flag("--no-headers", "Don't print the header line.")

--- Comma-separated values of repeated options, as a set.
local function set(lists, convert)
    local result, any = {}, false
    for _, list in ipairs(lists or {}) do
        for item in list:gmatch("[^,%s]+") do
            result[convert and convert(item) or item] = true
            any = true
        end
    end
    return any and result or nil
end

--- Milliseconds as hh:mm:ss (SysV TIME) or m:ss (BSD TIME).
local function cputime(ms, bsd)
    local s = math.floor(ms / 1000)
    if bsd then
        return ("%d:%02d"):format(math.floor(s / 60), s % 60)
    end
    return ("%02d:%02d:%02d"):format(math.floor(s / 3600), math.floor(s / 60) % 60, s % 60)
end

--- Time since boot as mm:ss, or 1h05 past an hour.
local function since(ms)
    local s = math.floor((ms or 0) / 1000)
    if s >= 3600 then
        return ("%dh%02d"):format(math.floor(s / 3600), math.floor(s / 60) % 60)
    end
    return ("%02d:%02d"):format(math.floor(s / 60), s % 60)
end

--- CPU use over the process's life, in percent.
local function cpu(entry, now)
    local life = now - (entry.started or 0)
    if life <= 0 then
        return 0
    end
    return math.min(100, entry.cpu_ms * 100 / life)
end

function ps.run(opts, shell)
    -- BSD letters: a = all with a terminal, x = also without, u = user format.
    local bsd = {}
    for _, word in ipairs(opts.bsd) do
        if not word:match("^[auxw]+$") then
            shell.eprint("ps: unsupported option (BSD syntax): " .. word)
            return command.FAILURE
        end
        for letter in word:gmatch(".") do
            bsd[letter] = true
        end
    end
    local bsd_style = #opts.bsd > 0
    local pids = set(opts.pid, tonumber)
    local names = set(opts.C)
    local now = computer.millis()
    local tty = shell.tty or "tty1" -- this terminal: tty1, or pts/N in an ssh session

    local rows = {}
    for _, entry in ipairs(processLib.list()) do
        local selected
        if pids or names then
            selected = (pids and pids[entry.pid]) or (names and names[entry.comm])
        elseif opts.e then
            selected = true
        elseif bsd_style then
            selected = (bsd.a or entry.tty == tty) and (bsd.x or entry.tty ~= "?")
            if bsd.a and bsd.x then
                selected = true
            end
        else
            selected = entry.tty == tty
        end
        if selected then
            rows[#rows + 1] = entry
        end
    end

    local function state(entry)
        local ok, s = pcall(entry.state)
        return ok and s or "?"
    end

    local header, format
    if bsd_style and bsd.u then
        header = ("%-8s %7s %4s %-8s %-4s %5s %6s %s"):format("USER", "PID", "%CPU", "TTY", "STAT", "START", "TIME",
            "COMMAND")
        format = function(e)
            return ("%-8s %7d %4.1f %-8s %-4s %5s %6s %s"):format("root", e.pid, cpu(e, now), e.tty, state(e),
                since(e.started), cputime(e.cpu_ms, true), e.args)
        end
    elseif bsd_style then
        header = ("%7s %-8s %-4s %6s %s"):format("PID", "TTY", "STAT", "TIME", "COMMAND")
        format = function(e)
            return ("%7d %-8s %-4s %6s %s"):format(e.pid, e.tty, state(e), cputime(e.cpu_ms, true), e.args)
        end
    elseif opts.f then
        header = ("%-8s %7s %7s %2s %5s %-8s %8s %s"):format("UID", "PID", "PPID", "C", "STIME", "TTY", "TIME", "CMD")
        format = function(e)
            return ("%-8s %7d %7d %2d %5s %-8s %8s %s"):format("root", e.pid, e.ppid or 0,
                math.floor(cpu(e, now)), since(e.started), e.tty, cputime(e.cpu_ms), e.args)
        end
    else
        header = ("%7s %-8s %8s %s"):format("PID", "TTY", "TIME", "CMD")
        format = function(e)
            return ("%7d %-8s %8s %s"):format(e.pid, e.tty, cputime(e.cpu_ms), e.comm)
        end
    end

    if not opts.no_headers then
        shell.print(header)
    end
    for _, entry in ipairs(rows) do
        shell.print(format(entry))
    end
    -- Like procps: status 1 when -p or -C matched nothing.
    if (pids or names) and #rows == 0 then
        return command.FAILURE
    end
    return command.OK
end

return ps
