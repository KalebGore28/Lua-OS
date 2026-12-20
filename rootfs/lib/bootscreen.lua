-- lib/bootscreen.lua
-- The boot messages on the screen while the computer boots, like Linux's
-- console before the login prompt. Without it the screen showed nothing
-- new until the shell started and drew them all at once, and a boot that
-- takes a while looked frozen.
--
-- boot/hardware.lua calls bootscreen.start(): from then on each status
-- line (log.status) draws the last ones on the first screen a GPU drives,
-- as the shell will show them ("[  OK  ] Found ..."), at most every
-- DRAW_MS: FicsIt Lua is slow, and boot is mostly Lua, so every draw
-- makes it longer (each status is formatted once, and only the rows that
-- fit are drawn). Devices in the computer
-- are found first (lib/devices.lua), so the screen is up before the
-- network's devices are. boot/init.lua calls bootscreen.stop() before the
-- shell takes the screen.
local log = require("log")
local columns = require("columns")

local bootscreen = {DRAW_MS = 1000}

local insert = table.insert
local floor, max = math.floor, math.max

-- As the shell shows them (bin/sh.lua).
local FG, BG = {1, 1, 1, 1}, {0, 0, 0, 1}
local BLUE = {0.09, 0.58, 0.82, 1}
local TAGS = {
    OK = {"  OK  ", {0.3, 0.85, 0.3, 1}},
    FAILED = {"FAILED", {0.95, 0.3, 0.3, 1}},
    WARN = {" WARN ", {0.95, 0.85, 0.3, 1}}
}

local lastDraw, buffer, bufferFor
local drawn, spent = 0, 0 -- draws and their milliseconds, for the log
-- Each status's lines, formatted once (statuses are kept as tables).
local formatted = setmetatable({}, {__mode = "k"})

--- A status as screen rows: {text, the whole row, and its coloured parts
--- {x, text, colour}}, cut into the width like the shell wraps them.
local function linesOf(status, w, out)
    local function row(text, colored)
        text = text:sub(1, w)
        insert(out, {text = text .. (" "):rep(max(0, w - columns.len(text))), colored = colored})
    end
    local name = status.state == "WELCOME" and status.text:match("^Welcome to (.-)!$")
    if name then
        row("Welcome to " .. name .. "!", {{11, name, BLUE}})
        row("")
        return
    end
    local tag = TAGS[status.state] or {status.state, FG}
    local text = "[" .. tag[1] .. "] " .. status.text
    row(text, tag[2] ~= FG and {{1, tag[1], tag[2]}} or nil)
    -- Wrapped like the shell does: the rest on the next lines.
    local at = w + 1
    while at <= #text do
        row(text:sub(at, at + w - 1))
        at = at + w
    end
end

--- Draws the status lines so far on the first free screen.
function bootscreen.draw()
    local started = computer.millis()
    local gpuLib = require("gpu")
    local gpu
    for _, g in ipairs(gpuLib.gpus) do
        if g.screen and #g.lessors == 0 then
            gpu = g
            break
        end
    end
    if not gpu then
        return false
    end
    local ok = pcall(function()
        if bufferFor ~= gpu.object then
            buffer, bufferFor = gpu.ops.newBuffer(gpu.object), gpu.object
        end
        local w, h = buffer:getSize()
        if not w or w <= 0 or not h or h <= 0 then
            buffer:setSize(80, 25)
            w, h = buffer:getSize()
        end
        w, h = floor(w), floor(h)
        -- The last h lines, newest status last.
        local lines, statuses = {}, log.statuses
        for i = #statuses, 1, -1 do
            local status = statuses[i]
            local mine = formatted[status]
            if not mine or mine.w ~= w then
                mine = {w = w}
                linesOf(status, w, mine)
                formatted[status] = mine
            end
            for j = #mine, 1, -1 do
                insert(lines, 1, mine[j])
            end
            if #lines >= h then
                break
            end
        end
        -- Whole rows (on a GPU T2 that is the quick way to write a row),
        -- then the coloured parts over them.
        local from, blank = max(1, #lines - h + 1), (" "):rep(w)
        for y = 0, h - 1 do
            local line = lines[from + y]
            buffer:setText(0, y, line and line.text or blank, FG, BG)
            for _, part in ipairs(line and line.colored or {}) do
                buffer:setText(part[1], y, part[2], part[3], BG)
            end
        end
        gpu.ops.present(gpu.object, buffer)
    end)
    lastDraw = computer.millis()
    drawn, spent = drawn + 1, spent + lastDraw - started
    return ok
end

--- From now on each status line may draw the screen.
function bootscreen.start()
    lastDraw, drawn, spent = nil, 0, 0
    log.onStatus = function()
        if not lastDraw or computer.millis() - lastDraw >= bootscreen.DRAW_MS then
            bootscreen.draw()
        end
    end
end

--- The shell takes the screen now (and draws the same lines).
function bootscreen.stop()
    log.onStatus = nil
    log.debug("bootscreen", "Drew the boot ", drawn, " times in ", spent, " ms")
    buffer, bufferFor = nil, nil
end

return bootscreen
