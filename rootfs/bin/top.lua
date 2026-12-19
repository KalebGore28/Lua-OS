-- bin/top.lua
-- top [-d SECS] [-n COUNT] [-b]   shows the processes, refreshed every
-- few seconds, busiest first, like procps top.
--
-- %CPU is the share of the time since the last refresh that a process ran;
-- "id" (idle) is the time the computer spent waiting for its next tick.
-- Memory is the whole computer's, as FicsIt-Networks has no per-process
-- figure.
--
-- Keys: q (or Ctrl+C) quit, k kill a process, d change the delay,
-- P sort by %CPU, T by TIME+, N by PID, c show whole command lines,
-- space refresh now.
--
-- -b (batch) prints the screens instead, for a pipe or a file:
-- "top -b -n 1 | head -12".
local command = require("command")
local processLib = require("process")

local top = command("top", "Show the processes, busiest first, refreshed every few seconds.",
    "Keys: q quit, k kill, d delay, P/T/N sort by %CPU/TIME+/PID, c command lines, space refresh.")
top:option("-d --delay", "Seconds between refreshes."):argname("SECS"):default("3")
top:option("-n --iterations", "Stop after COUNT screens."):argname("COUNT"):convert(tonumber)
top:flag("-b --batch", "Print the screens instead of using the full screen.")
top:flag("-c", "Show whole command lines instead of names.")

local SIGNALS = {[1] = "HUP", [2] = "INT", [9] = "KILL", [15] = "TERM", [18] = "CONT", [19] = "STOP"}
local KEY_ENTER, KEY_BACKSPACE, KEY_ESCAPE = 13, 8, 27

local WHITE, BLACK = {1, 1, 1, 1}, {0, 0, 0, 1}
local HEAD_FG, HEAD_BG = {0, 0, 0, 1}, {0.85, 0.85, 0.85, 1}

--- Milliseconds as m:ss.hh, like top's TIME+.
local function timePlus(ms)
    local hundredths = math.floor(ms / 10)
    local s = math.floor(hundredths / 100)
    return ("%d:%02d.%02d"):format(math.floor(s / 60), s % 60, hundredths % 100)
end

--- Uptime as top shows it: "5 min", "1:05" (hours:minutes), "2 days, 1:05".
local function uptime(ms)
    local m = math.floor(ms / 60000)
    if m < 60 then
        return m .. " min"
    end
    local text = ("%d:%02d"):format(math.floor(m / 60) % 24, m % 60)
    local days = math.floor(m / 1440)
    if days > 0 then
        text = days .. (days == 1 and " day, " or " days, ") .. text
    end
    return text
end

--- The computer's memory: used and capacity in bytes, each nil if unknown.
--- FicsIt-Networks 1.3.0's getMemory reports 0 used (it doesn't keep that
--- up to date) and has no collectgarbage, so 0 means "not known".
local function memory()
    local ok, used, capacity = pcall(computer.getMemory)
    used, capacity = ok and tonumber(used) or nil, ok and tonumber(capacity) or nil
    if (not used or used == 0) and collectgarbage then
        used = math.floor(collectgarbage("count") * 1024)
    end
    return used ~= 0 and used or nil, capacity
end

local function state(entry)
    local ok, s = pcall(entry.state)
    return ok and tostring(s) or "?"
end

function top.run(opts, shell)
    local delay = tonumber(opts.delay)
    if not delay or delay <= 0 then
        shell.eprint("top: bad delay interval '" .. tostring(opts.delay) .. "'")
        return command.FAILURE
    end
    local full_commands = opts.c
    local sort = "cpu" -- cpu, time, pid
    local last_cpu, last_wall = {}, nil -- CPU time per PID at the last screen

    --- One screen's worth of numbers.
    local function sample()
        local now = computer.millis()
        local wall = last_wall and now - last_wall or now
        local rows, busy = {}, 0
        local counts = {total = 0, running = 0, sleeping = 0, stopped = 0}
        local cpu_now = {}
        for _, entry in ipairs(processLib.list()) do
            local used = entry.cpu_ms - (last_cpu[entry.pid] or 0)
            if not last_wall then
                used = entry.cpu_ms
            elseif last_cpu[entry.pid] == nil and (entry.started or 0) > last_wall then
                used = entry.cpu_ms -- started since the last screen
            end
            cpu_now[entry.pid] = entry.cpu_ms
            busy = busy + used
            local s = state(entry)
            counts.total = counts.total + 1
            if s:sub(1, 1) == "R" then
                counts.running = counts.running + 1
            elseif s:sub(1, 1) == "T" then
                counts.stopped = counts.stopped + 1
            else
                counts.sleeping = counts.sleeping + 1
            end
            local span = last_wall and wall or math.max(1, now - (entry.started or 0))
            rows[#rows + 1] = {
                entry = entry,
                state = s:sub(1, 1),
                cpu = span > 0 and math.min(100, used * 100 / span) or 0
            }
        end
        last_cpu, last_wall = cpu_now, now
        table.sort(rows, function(a, b)
            if sort == "pid" then
                return a.entry.pid < b.entry.pid
            elseif sort == "time" and a.entry.cpu_ms ~= b.entry.cpu_ms then
                return a.entry.cpu_ms > b.entry.cpu_ms
            elseif sort == "cpu" and a.cpu ~= b.cpu then
                return a.cpu > b.cpu
            end
            return a.entry.pid < b.entry.pid
        end)
        local used_pct = wall > 0 and math.min(100, busy * 100 / wall) or 0
        return {now = now, rows = rows, counts = counts, used = used_pct}
    end

    --- The screen's lines: {text, header} (header lines are drawn inverted).
    local function frame(data, width)
        local lines = {}
        local c = data.counts
        lines[#lines + 1] = {"top - up " .. uptime(data.now) .. ",  " .. c.total .. " tasks"}
        lines[#lines + 1] = {("Tasks: %3d total, %3d running, %3d sleeping, %3d stopped, %3d zombie"):format(c.total,
            c.running, c.sleeping, c.stopped, 0)}
        lines[#lines + 1] = {("%%Cpu(s): %5.1f us, %5.1f id"):format(data.used, 100 - data.used)}
        local used, capacity = memory()
        if capacity and capacity > 0 and used then
            lines[#lines + 1] = {("KiB Mem : %8.1f total, %8.1f free, %8.1f used"):format(capacity / 1024,
                (capacity - used) / 1024, used / 1024)}
        elseif capacity and capacity > 0 then
            lines[#lines + 1] = {("KiB Mem : %8.1f total (the game doesn't say how much is used)"):format(capacity / 1024)}
        elseif used then
            lines[#lines + 1] = {("KiB Mem : %8.1f used (Lua)"):format(used / 1024)}
        end
        lines[#lines + 1] = {""} -- the prompt and message line
        local head = ("%7s %-8s %1s %5s %9s %s"):format("PID", "USER", "S", "%CPU", "TIME+", "COMMAND")
        lines[#lines + 1] = {head .. (" "):rep(math.max(0, (width or #head) - #head)), true}
        for _, row in ipairs(data.rows) do
            local e = row.entry
            lines[#lines + 1] = {("%7d %-8s %1s %5.1f %9s %s"):format(e.pid, "root", row.state, row.cpu,
                timePlus(e.cpu_ms), full_commands and e.args or e.comm)}
        end
        return lines
    end

    -- Batch mode: print the screens.
    if opts.batch or not shell.isatty() then
        local count = 0
        while true do
            for _, line in ipairs(frame(sample())) do
                shell.print(line[1])
            end
            count = count + 1
            if opts.iterations and count >= opts.iterations then
                return command.OK
            end
            shell.print("")
            if not shell.sleep(delay) then
                return command.INTERRUPTED
            end
        end
    end

    -- Full screen.
    local screen = shell.fullscreen()
    local message, prompt = nil, nil -- prompt: {label, text, done(text)}
    local data = sample()
    local count = 1

    local function draw()
        local w, h = screen:getSize()
        local lines = frame(data, w)
        if prompt then
            lines[5] = {prompt[1] .. prompt[2]}
        elseif message then
            lines[5] = {message}
        end
        for y = 0, h - 1 do
            local line = lines[y + 1]
            local text = line and line[1] or ""
            text = text:sub(1, w) .. (" "):rep(math.max(0, w - #text))
            if line and line[2] then
                screen:setText(0, y, text, HEAD_FG, HEAD_BG)
            else
                screen:setText(0, y, text, WHITE, BLACK)
            end
        end
        if prompt then
            local x = #prompt[1] + #prompt[2]
            if x < w then
                screen:setText(x, 4, " ", BLACK, WHITE) -- the cursor
            end
        end
        screen:flush()
    end

    local function ask(label, done)
        prompt = {label, "", done}
        message = nil
    end

    --- k: which process, then which signal (like top's two questions).
    local function askKill()
        local first = data.rows[1] and data.rows[1].entry.pid
        ask("PID to signal/kill [default pid = " .. tostring(first) .. "] ", function(text)
            local pid = text == "" and first or tonumber(text)
            if not pid or not processLib.get(pid) then
                message = "Unacceptable process id"
                return
            end
            ask("Send pid " .. pid .. " signal [15/sigterm] ", function(answer)
                local name = answer == "" and "TERM" or answer:upper():gsub("^SIG", "")
                if tonumber(name) then
                    name = SIGNALS[tonumber(name)]
                end
                local known = false
                for _, n in pairs(SIGNALS) do
                    known = known or n == name
                end
                if not known then
                    message = "Unacceptable signal value"
                    return
                end
                local ok, err = processLib.signal(pid, name)
                if not ok then
                    message = "Failed signal pid '" .. pid .. "' with '" .. name .. "': " .. tostring(err)
                end
            end)
        end)
    end

    --- Handles one event; returns "quit", "refresh" or nil.
    local function onEvent(e)
        if e[1] == "OnKeyDown" then
            local code, modifiers = e[3], tonumber(e[4]) or 0
            if code == 67 and math.floor(modifiers / 4) % 2 == 1 then -- Ctrl+C
                if prompt then
                    prompt = nil
                    return "redraw"
                end
                return "quit"
            end
            if prompt then
                if code == KEY_ENTER then
                    local done, text = prompt[3], prompt[2]
                    prompt = nil
                    done(text)
                    return "refresh"
                elseif code == KEY_BACKSPACE then
                    prompt[2] = prompt[2]:sub(1, -2)
                    return "redraw"
                elseif code == KEY_ESCAPE then
                    prompt = nil
                    return "redraw"
                end
            end
            return nil
        end
        if e[1] ~= "OnKeyChar" or type(e[2]) ~= "string" or math.floor((tonumber(e[3]) or 0) / 4) % 2 == 1 then
            return nil
        end
        local ch = e[2]
        if prompt then
            if ch:byte(1) >= 32 then
                prompt[2] = prompt[2] .. ch
            end
            return "redraw"
        end
        message = nil
        if ch == "q" then
            return "quit"
        elseif ch == "k" then
            askKill()
        elseif ch == "d" or ch == "s" then
            ask("Change delay from " .. delay .. " to ", function(text)
                local value = tonumber(text)
                if text ~= "" and (not value or value <= 0) then
                    message = "Unacceptable floating point"
                elseif value then
                    delay = value
                end
            end)
        elseif ch == "P" then
            sort = "cpu"
        elseif ch == "T" then
            sort = "time"
        elseif ch == "N" then
            sort = "pid"
        elseif ch == "c" then
            full_commands = not full_commands
        elseif ch == " " then
            return "refresh"
        else
            return nil
        end
        return prompt and "redraw" or "refresh"
    end

    local status = command.OK
    draw()
    local next_at = computer.millis() + delay * 1000
    while true do
        local action
        if shell.eventsWaiting() > 0 then
            action = onEvent(shell.readEvent())
        elseif not shell.tick() then
            status = command.INTERRUPTED
            break
        end
        if action == "quit" then
            break
        end
        local due = not prompt and computer.millis() >= next_at
        if action == "refresh" or due then
            data = sample()
            count = count + 1
            next_at = computer.millis() + delay * 1000
            if opts.iterations and count > opts.iterations then
                break
            end
        end
        if action or due then
            draw()
        end
    end
    shell.exitFullscreen()
    return status
end

return top
