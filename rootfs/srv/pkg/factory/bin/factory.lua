-- /bin/factory.lua (the factory package)
-- factory [-a] [-b] [-d SECS]   what the factory produces and consumes, a
--                               minute, on the whole screen
-- factory ITEM                  which machines make and use an item
--
-- It adds up the recipes of the machines on the network, at the clock
-- speed and production boost each is set to: what a cycle makes and uses,
-- times the cycles a minute. Per item, made minus used is
--   - produced: made more than used, what leaves the factory;
--   - consumed: used more than made, what comes in (ore from miners that
--     aren't on the network, say);
--   - made and used inside (-a, or the a key): both, with what is left over
--     or short.
-- Paused machines and machines with no recipe count for nothing. A machine
-- that is stalled (waiting for input, output full, no power) still counts,
-- at the rate it is set up for, and is listed under NOT RUNNING.
--
-- The machines are watched while it runs (see lib/devices.lua), so the
-- screen keeps up: a second a look at each, and nothing after it quits.
--
-- Keys: q (or Ctrl+C, Esc) quit, a all items, Up/Down/PgUp/PgDn scroll,
-- r look at every machine again (a recipe changed, a machine was added).
-- -b (batch) prints it once instead, as does output to a file or a pipe.
local command = require("command")
local machines = require("machines")
local devices = require("devices")
local columns = require("columns")

local insert, concat, sort = table.insert, table.concat, table.sort
local floor, max, min = math.floor, math.max, math.min
local len, cut = columns.len, columns.cut

local factory = command("factory", "Show what the factory produces and consumes a minute.",
    "With an ITEM, which machines make and use it. Keys: q quit, a all items, Up/Down scroll, r look again.")
factory:flag("-a --all", "Also show the items made and used up inside the factory.")
factory:flag("-b --batch", "Print it once instead of using the whole screen.")
factory:option("-d --delay", "Seconds between screen updates."):argname("SECS"):default("2")
factory:argument("item", "An item, like steel ingot: who makes and uses it."):args("*")

-- Colours.
local WHITE, BLACK, GRAY = {1, 1, 1, 1}, {0, 0, 0, 1}, {0.55, 0.55, 0.55, 1}
local BAR_FG, BAR_BG = {0, 0, 0, 1}, {0.85, 0.85, 0.85, 1}
local GREEN, ORANGE, RED, CYAN = {0.3, 0.85, 0.3, 1}, {1, 0.6, 0.15, 1}, {0.95, 0.3, 0.3, 1}, {0.3, 0.8, 0.9, 1}
local TRACK = {0.13, 0.13, 0.13, 1} -- the empty part of a bar
-- Keys (OnKeyDown codes).
local K = {ESCAPE = 27, PAGEUP = 33, PAGEDOWN = 34, UP = 38, DOWN = 40, C = 67}
local MOD_CTRL = 4
-- The extractors' rates are read again this often (two reads each).
local EXTRACTOR_MS = 5000
-- A first look and a second one this much later (see watchAll).
local GAP_MS = 300

---------------------------------------------------------------------------
-- Numbers

-- "1,234": thousands set apart.
local function grouped(n)
    local text = tostring(floor(n + 0.5))
    local done
    repeat
        text, done = text:gsub("^(%d+)(%d%d%d)", "%1,%2")
    until done == 0
    return text
end

--- A rate as people read it: 1,200, 37.5, 2.25.
local function num(v)
    if v >= 100 then
        return grouped(v)
    end
    local text = (v >= 10 and "%.1f" or "%.2f"):format(v)
    return (text:gsub("0+$", ""):gsub("%.$", ""))
end

local function unit(fluid)
    return fluid and "m³/min" or "/min"
end

---------------------------------------------------------------------------
-- The machines

--- This computer's name: $HOSTNAME, or the network's (a service has no
--- shell variables).
local function hostName(shell)
    local name = shell.env and shell.env.HOSTNAME
    if name and name ~= "" then
        return name
    end
    local ok, net = pcall(require, "network")
    local found = ok and pcall(function()
        name = net:hostname()
    end)
    return found and type(name) == "string" and name or ""
end

local function nickOf(object)
    local ok, nick = pcall(function()
        return object.nick
    end)
    return ok and type(nick) == "string" and nick ~= "" and nick or nil
end

--- The machines, numbered as the machine command numbers them, with their
--- names (a nick is a read, so they are read once).
local function list()
    local found = {}
    for i, m in ipairs(machines.list) do
        insert(found, {m = m, number = i, name = nickOf(m.object) or m.name})
    end
    return found
end

--- Watches the machines while it runs, and looks at the ones nobody
--- watched yet twice, a moment apart (one look finds where progress is,
--- the next whether it moves). False if interrupted.
local function watchAll(entries, shell, held)
    for _, e in ipairs(entries) do
        insert(held, devices:subscribe(e.m.dev))
    end
    for pass = 1, 2 do
        local looked = false
        for _, e in ipairs(entries) do
            if not machines.ready(e.m) then
                machines:update(e.m)
                looked = true
            end
        end
        if not looked then
            break
        end
        if pass == 1 then
            local from = computer.millis()
            while computer.millis() - from < GAP_MS do
                if not shell.tick() then
                    return false
                end
            end
        end
    end
    return true
end

--- What a machine is doing, for people: "waiting for input (Iron Ore)".
local function stateText(m)
    local text = m.state or "?"
    return m.detail and (text .. " (" .. m.detail .. ")") or text
end

--- Adds up what the machines make and use a minute. `rates` holds the
--- extractors' rates (items or litres a minute), read by readRates.
local function survey(entries, rates)
    local s = {machines = #entries, working = 0, paused = 0, stopped = {}, items = {}}
    local function item(it)
        local e = s.items[it.name]
        if not e then
            e = {name = it.name, fluid = machines.isFluid(it), made = 0, used = 0, makers = {}, users = {}}
            s.items[it.name] = e
        end
        return e
    end
    for _, entry in ipairs(entries) do
        local m = entry.m
        local state = m.state
        if state == "working" then
            s.working = s.working + 1
        elseif state == "paused" then
            s.paused = s.paused + 1
        end
        if state ~= "working" and state ~= "starting" then
            insert(s.stopped, entry)
        end
        if state ~= "paused" and state ~= "no recipe" then
            if m.extractor then
                local rate = rates[m]
                if rate and m.ore then
                    local e = item(m.ore)
                    local v = e.fluid and rate / 1000 or rate
                    e.made = e.made + v
                    insert(e.makers, {entry = entry, rate = v})
                end
            elseif m.recipeInfo and type(m.cycle) == "number" and m.cycle > 0 then
                local per = 60 / m.cycle
                for _, p in ipairs(m.recipeInfo.products) do
                    local e, v = item(p), machines.amount(p, per * (m.boost or 1))
                    e.made = e.made + v
                    insert(e.makers, {entry = entry, rate = v})
                end
                for _, it in ipairs(m.recipeInfo.ingredients) do
                    local e, v = item(it), machines.amount(it, per)
                    e.used = e.used + v
                    insert(e.users, {entry = entry, rate = v})
                end
            end
        end
    end
    -- Per item, made minus used. Within half a percent is even: cycle times
    -- are rounded in the game.
    s.produced, s.consumed, s.inside = {}, {}, {}
    for _, e in pairs(s.items) do
        local net = e.made - e.used
        local slack = max(e.made, e.used) * 0.005 + 1e-6
        e.net = math.abs(net) <= slack and 0 or net
        if e.net > 0 then
            insert(s.produced, {e = e, rate = e.net})
        elseif e.net < 0 then
            insert(s.consumed, {e = e, rate = -e.net})
        end
        if e.made > 0 and e.used > 0 then
            insert(s.inside, {e = e, rate = e.made})
        end
    end
    local function byRate(a, b)
        if a.rate ~= b.rate then
            return a.rate > b.rate
        end
        return a.e.name < b.e.name
    end
    sort(s.produced, byRate)
    sort(s.consumed, byRate)
    sort(s.inside, byRate)
    return s
end

--- The extractors' rates: two reads each, so only every EXTRACTOR_MS.
local function readRates(entries, rates)
    for _, e in ipairs(entries) do
        if e.m.extractor then
            rates[e.m] = machines.rate(e.m)
        end
    end
end

--- "+40 left over", "20 short" or "balanced".
local function netText(e)
    if e.net == 0 then
        return "balanced"
    end
    return e.net > 0 and ("+" .. num(e.net) .. " left over") or (num(-e.net) .. " short")
end

---------------------------------------------------------------------------
-- Lines: each a list of spans {text, fg, bg}, cut to the width when drawn.

local function span(text, fg, bg)
    return {text, fg or WHITE, bg or BLACK}
end

local function pad(text, w)
    text = cut(text, w)
    return text .. (" "):rep(w - len(text))
end

local function padLeft(text, w)
    text = cut(text, w)
    return (" "):rep(w - len(text)) .. text
end

--- A section's title: " PRODUCED  what leaves the factory".
local function title(lines, name, color, note)
    insert(lines, {span(" " .. name, color), span(note and ("  " .. note) or "", GRAY)})
end

--- Where the columns of item rows go, the same for every section so they
--- line up: name, rate and unit widths, and the bar's.
local function layout(lists, width, bars)
    local nameW, rateW, unitW = 4, 1, 4
    for _, list in ipairs(lists) do
        for _, row in ipairs(list) do
            nameW = max(nameW, len(row.e.name))
            rateW = max(rateW, len(num(row.rate)))
            unitW = max(unitW, len(unit(row.e.fluid)))
        end
    end
    local fixed = 3 + 2 + rateW + 1 + unitW + 2
    nameW = min(nameW, max(8, width - fixed - 12))
    return {name = nameW, rate = rateW, unit = unitW, bar = bars and width - fixed - nameW - 1 or 0}
end

--- Rows of items with their rate and a bar, the section's biggest full.
local function itemRows(lines, list, color, at)
    local top = list[1] and list[1].rate or 1
    for _, row in ipairs(list) do
        local line = {span("   " .. pad(row.e.name, at.name) .. "  " .. padLeft(num(row.rate), at.rate) .. " " ..
                               pad(unit(row.e.fluid), at.unit) .. "  ")}
        if at.bar >= 6 then
            local fill = max(1, floor(row.rate / top * at.bar + 0.5))
            insert(line, span((" "):rep(fill), color, color))
            insert(line, span((" "):rep(at.bar - fill), TRACK, TRACK))
        end
        insert(lines, line)
    end
end

--- The items made and used inside: made, used, and what is left.
local function insideRows(lines, list, width)
    local nameW, madeW, usedW = 4, 1, 1
    for _, row in ipairs(list) do
        nameW = max(nameW, len(row.e.name))
        madeW = max(madeW, len(num(row.e.made)))
        usedW = max(usedW, len(num(row.e.used)))
    end
    nameW = min(nameW, max(8, width - 3 - madeW - usedW - 32))
    for _, row in ipairs(list) do
        local e = row.e
        insert(lines, {span("   " .. pad(e.name, nameW) .. "  " .. padLeft(num(e.made), madeW) .. " made  " ..
                                padLeft(num(e.used), usedW) .. " used  "),
                       span(netText(e), e.net == 0 and GRAY or (e.net > 0 and GREEN or ORANGE)),
                       span(e.fluid and " (m³)" or "", GRAY)})
    end
end

--- The machines that aren't running, and why.
local function stoppedRows(lines, list, width)
    local numW, nameW = 1, 4
    for _, entry in ipairs(list) do
        numW = max(numW, len(tostring(entry.number)) + 1)
        nameW = max(nameW, len(entry.name))
    end
    nameW = min(nameW, max(8, floor(width / 3)))
    for _, entry in ipairs(list) do
        local paused = entry.m.state == "paused"
        insert(lines, {span("   " .. padLeft("#" .. entry.number, numW) .. "  " .. pad(entry.name, nameW) .. "  "),
                       span(stateText(entry.m), paused and GRAY or RED)})
    end
end

--- The body: produced, consumed, then what isn't running; with all, the
--- items made and used inside too.
local function body(s, width, all, bars)
    local lines = {}
    if s.machines == 0 then
        insert(lines, {span(" No machines on this network.", GRAY)})
        return lines
    end
    title(lines, "PRODUCED", GREEN, "what leaves the factory, a minute")
    if #s.produced == 0 then
        insert(lines, {span("   nothing", GRAY)})
    end
    local at = layout({s.produced, s.consumed}, width, bars)
    itemRows(lines, s.produced, GREEN, at)
    insert(lines, {})
    title(lines, "CONSUMED", ORANGE, "what comes in, a minute")
    if #s.consumed == 0 then
        insert(lines, {span("   nothing", GRAY)})
    end
    itemRows(lines, s.consumed, ORANGE, at)
    if all and #s.inside > 0 then
        insert(lines, {})
        title(lines, "MADE AND USED INSIDE", CYAN, "a minute")
        insideRows(lines, s.inside, width)
    end
    if #s.stopped > 0 then
        insert(lines, {})
        title(lines, "NOT RUNNING", RED)
        stoppedRows(lines, s.stopped, width)
    end
    return lines
end

--- "35 machines  33 working  2 not running"
local function countsText(s)
    local parts = {s.machines == 1 and "1 machine" or (s.machines .. " machines"), s.working .. " working"}
    if #s.stopped > 0 then
        insert(parts, #s.stopped .. " not running")
    end
    return concat(parts, "  ")
end

--- The plain text of a line.
local function plain(line)
    local parts = {}
    for _, sp in ipairs(line) do
        insert(parts, sp[1])
    end
    return (concat(parts):gsub("%s+$", ""))
end

---------------------------------------------------------------------------
-- The whole screen

--- Draws a line of spans at row y, cut to the width and filled out. A row
--- that looks as it did (shown[y]) is left alone: FicsIt Lua is slow, and
--- most rows stay the same from one update to the next.
local function drawLine(screen, y, line, w, shown)
    local key = {w}
    for i, sp in ipairs(line) do
        key[i + 1] = sp[1] .. "\0" .. tostring(sp[2]) .. tostring(sp[3])
    end
    key = concat(key, "\1")
    if shown[y] == key then
        return
    end
    shown[y] = key
    local x = 0
    for _, sp in ipairs(line) do
        if x >= w then
            break
        end
        local text = sp[1]
        if len(text) > w - x then
            text = cut(text, w - x)
        end
        if text ~= "" then
            screen:setText(x, y, text, sp[2], sp[3])
            x = x + len(text)
        end
    end
    if x < w then
        screen:setText(x, y, (" "):rep(w - x), WHITE, BLACK)
    end
end

--- A bar across the screen, left and right text in it.
local function barLine(left, right, w)
    right = cut(right, max(0, w - len(left) - 2))
    local gap = max(1, w - len(left) - len(right))
    return {span(left .. (" "):rep(gap) .. right, BAR_FG, BAR_BG)}
end

local function fullscreen(opts, shell, entries, held, delay)
    local screen = shell.fullscreen()
    local host = hostName(shell)
    local all, scroll = opts.all, 0
    local w, h = screen:getSize()
    local shown = {} -- what each row shows now, for drawLine

    local function message(text)
        w, h = screen:getSize()
        drawLine(screen, 0, barLine(" FACTORY  " .. host, "", w), w, shown)
        for y = 1, h - 1 do
            drawLine(screen, y, y == 2 and {span(" " .. text, GRAY)} or {}, w, shown)
        end
        screen:flush()
    end

    message("Looking at " .. #entries .. (#entries == 1 and " machine..." or " machines..."))
    local status = command.OK
    if not watchAll(entries, shell, held) then
        shell.exitFullscreen()
        return command.INTERRUPTED
    end
    local rates, ratesAt = {}, -EXTRACTOR_MS
    local s

    local seen, room -- what the screen was drawn from (see draw), its rows

    --- What the screen is drawn from, as one string: when it is the same
    --- as at the last update, nothing would change, and the adding up and
    --- the lines (slow in FicsIt Lua) are skipped. drawKey holds the
    --- recipe, clock speed and boost.
    local function from()
        local parts = {w, h, tostring(all), scroll}
        for _, e in ipairs(entries) do
            local m = e.m
            insert(parts, tostring(m.state) .. "|" .. tostring(m.detail) .. "|" .. tostring(m.drawKey) .. "|" ..
                              tostring(rates[m]))
        end
        return concat(parts, "\1")
    end

    --- Draws the screen; unless forced, only when something changed.
    local function draw(force)
        w, h = screen:getSize()
        if computer.millis() - ratesAt >= EXTRACTOR_MS then
            readRates(entries, rates)
            ratesAt = computer.millis()
        end
        local now = from()
        if not force and now == seen then
            return room
        end
        seen = now
        s = survey(entries, rates)
        local lines = body(s, w, all, true)
        room = max(1, h - 3) -- the title bar, a blank row, the key bar
        scroll = max(0, min(scroll, #lines - room))
        drawLine(screen, 0, barLine(" FACTORY  " .. host, countsText(s) .. " ", w), w, shown)
        drawLine(screen, 1, {}, w, shown)
        for i = 1, room do
            drawLine(screen, i + 1, lines[i + scroll] or {}, w, shown)
        end
        local keys = " q quit  a " .. (all and "fewer items" or "all items") .. "  r look again"
        if #lines > room then
            keys = keys .. "  Up/Down scroll"
        end
        local where = ""
        if #lines > room then
            local more = #lines - room - scroll
            where = more > 0 and (more .. " more below ") or "end "
        end
        drawLine(screen, h - 1, barLine(keys, where, w), w, shown)
        screen:flush()
        return room
    end

    draw(true)
    local nextAt = computer.millis() + delay * 1000
    while true do
        local action
        if shell.eventsWaiting() > 0 then
            local e = shell.readEvent()
            if e[1] == "OnKeyDown" then
                local code, mods = e[3], tonumber(e[4]) or 0
                if (code == K.C and floor(mods / MOD_CTRL) % 2 == 1) or code == K.ESCAPE then
                    action = "quit"
                elseif code == K.UP or code == K.DOWN or code == K.PAGEUP or code == K.PAGEDOWN then
                    local step = (code == K.UP or code == K.DOWN) and 1 or max(1, room - 1)
                    scroll = scroll + ((code == K.UP or code == K.PAGEUP) and -step or step)
                    action = "draw"
                end
            elseif e[1] == "OnKeyChar" and type(e[2]) == "string" and
                floor((tonumber(e[3]) or 0) / MOD_CTRL) % 2 == 0 then
                local ch = e[2]
                if ch == "q" then
                    action = "quit"
                elseif ch == "a" then
                    all, scroll, action = not all, 0, "draw"
                elseif ch == "r" then
                    message("Looking at " .. #entries .. " machines again...")
                    for _, entry in ipairs(entries) do
                        machines:update(entry.m)
                    end
                    ratesAt, action = -EXTRACTOR_MS, "draw"
                end
            end
        elseif not shell.tick() then
            status = command.INTERRUPTED
            break
        end
        if action == "quit" then
            break
        end
        if action == "draw" or computer.millis() >= nextAt then
            draw(action == "draw")
            nextAt = computer.millis() + delay * 1000
        end
    end
    shell.exitFullscreen()
    return status
end

---------------------------------------------------------------------------
-- Printed

local function printed(opts, shell, entries)
    local rates = {}
    readRates(entries, rates)
    local s = survey(entries, rates)
    local width = shell.width or 80
    shell.print(cut("FACTORY  " .. hostName(shell) .. "  " .. countsText(s), width))
    shell.print("")
    for _, line in ipairs(body(s, width, opts.all, false)) do
        shell.print(cut(plain(line), width))
    end
    return command.OK
end

--- factory ITEM: who makes it and who uses it, at what rate.
local function lookup(opts, shell, entries)
    local rates = {}
    readRates(entries, rates)
    local s = survey(entries, rates)
    local word = concat(opts.item, " "):lower()
    local found
    for name, e in pairs(s.items) do
        if name:lower() == word then
            found = e
        end
    end
    if not found then
        local close = {}
        for name, e in pairs(s.items) do
            if name:lower():find(word, 1, true) then
                insert(close, e)
            end
        end
        if #close == 1 then
            found = close[1]
        else
            sort(close, function(a, b)
                return a.name < b.name
            end)
            local names = {}
            for _, e in ipairs(close) do
                insert(names, e.name)
            end
            shell.eprint("factory: " .. (#close == 0 and ("no machine makes or uses '" .. word .. "'") or
                                         ("which one? " .. concat(names, ", "))))
            return command.FAILURE
        end
    end
    local e, u, width = found, unit(found.fluid), shell.width or 80
    local parts = {}
    if e.made > 0 then
        insert(parts, num(e.made) .. " " .. u .. " made")
    end
    if e.used > 0 then
        insert(parts, num(e.used) .. " " .. u .. " used")
    end
    if e.made > 0 and e.used > 0 then
        insert(parts, netText(e))
    end
    shell.print(cut(e.name .. ": " .. concat(parts, ", "), width))
    for _, part in ipairs({{"MADE BY", e.makers}, {"USED BY", e.users}}) do
        if #part[2] > 0 then
            shell.print("")
            local rows = {{part[1], "RATE", "STATE"}}
            sort(part[2], function(a, b)
                return a.entry.number < b.entry.number
            end)
            for _, use in ipairs(part[2]) do
                insert(rows, {"  #" .. use.entry.number .. " " .. use.entry.name, num(use.rate) .. " " .. u,
                              stateText(use.entry.m)})
            end
            for _, line in ipairs(columns.format(rows, {width = width, gap = 2, shrink = {1, 3}, right = {[2] = true}})) do
                shell.print(line)
            end
        end
    end
    return command.OK
end

---------------------------------------------------------------------------

local function main(opts, shell, held)
    local delay = tonumber(opts.delay)
    if not delay or delay <= 0 then
        shell.eprint("factory: bad delay '" .. tostring(opts.delay) .. "'")
        return command.USAGE
    end
    local entries = list()
    if #entries == 0 then
        shell.eprint("factory: no machines found (run a network cable from this computer's network to a " ..
                         "Constructor, a Smelter or another machine)")
        return command.FAILURE
    end
    if #opts.item == 0 and not opts.batch and shell.isatty() then
        return fullscreen(opts, shell, entries, held, delay)
    end
    if not watchAll(entries, shell, held) then
        return command.INTERRUPTED
    end
    if #opts.item > 0 then
        return lookup(opts, shell, entries)
    end
    return printed(opts, shell, entries)
end

function factory.run(opts, shell)
    -- Subscriptions end with the process anyway; given back at once here.
    local held = {}
    local ok, status = pcall(main, opts, shell, held)
    for _, sub in ipairs(held) do
        devices:unsubscribe(sub)
    end
    if not ok then
        error(status, 0)
    end
    return status
end

return factory
