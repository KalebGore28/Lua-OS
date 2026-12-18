-- lib/textgrid.lua
-- A text grid: the characters and colours of a screen, kept the way slow
-- Lua can afford. Lua on a FicsIt-Networks computer is slow (about 75,000
-- simple steps a second), so the grid never works cell by cell. Each row is
-- one string of characters plus lists of colour runs, {first column, last
-- column, colour}: writing text is a few string operations, and reading a
-- row walks a few runs.
--
-- It has the same methods as a GPU T1 buffer (getSize, setSize, fill,
-- setText). The GPU T2 driver (lib/modules/graphics/gpu_t2.lua) draws one
-- on its screen; an ssh session's pseudo-terminal (lib/pty.lua) sends one's
-- rows over the network.
--
--   local textgrid = require("textgrid")
--   local grid = textgrid.new(80, 25)   -- or setmetatable(fields, textgrid.Grid)
--   grid:setText(0, 0, "hello", {1, 1, 1, 1}, {0, 0, 0, 1})
--   grid.rows[0] -> {text = "hello   ...", fg = {{1, 5, color}, ...}, bg = {...}}
local textgrid = {}

local floor = math.floor

local BLACK, WHITE = {0, 0, 0, 1}, {1, 1, 1, 1}
textgrid.BLACK, textgrid.WHITE = BLACK, WHITE

--- True if two colours {r, g, b, a} are the same.
local function sameColor(a, b)
    return a == b or (a[1] == b[1] and a[2] == b[2] and a[3] == b[3] and a[4] == b[4])
end

local Grid = {}
Grid.__index = Grid
textgrid.Grid = Grid

--- Paints columns from..to (1-based) in colour c. Runs stay sorted and
--- cover the whole row.
local function paint(runs, from, to, c)
    local out, placed = {}, false
    for _, r in ipairs(runs) do
        if r[2] < from then
            out[#out + 1] = r
        elseif r[1] > to then
            if not placed then
                out[#out + 1] = {from, to, c}
                placed = true
            end
            out[#out + 1] = r
        else
            if r[1] < from then
                out[#out + 1] = {r[1], from - 1, r[3]}
            end
            if not placed then
                out[#out + 1] = {from, to, c}
                placed = true
            end
            if r[2] > to then
                out[#out + 1] = {to + 1, r[2], r[3]}
            end
        end
    end
    if not placed then
        out[#out + 1] = {from, to, c}
    end
    -- Join neighbouring runs of the same colour, so rows keep few runs.
    local merged = {out[1]}
    for i = 2, #out do
        local last, r = merged[#merged], out[i]
        if sameColor(last[3], r[3]) then
            merged[#merged] = {last[1], r[2], last[3]}
        else
            merged[#merged + 1] = r
        end
    end
    return merged
end

--- True if columns from..to are already all colour c (nothing to paint).
local function covered(runs, from, to, c)
    for _, r in ipairs(runs) do
        if r[1] <= from then
            if r[2] >= to then
                return sameColor(r[3], c)
            end
        else
            return false
        end
    end
    return false
end

function Grid:getSize()
    return self.w, self.h
end

function Grid:setSize(w, h)
    self.w, self.h = floor(w), floor(h)
    self.rows = {}
    for y = 0, self.h - 1 do
        self.rows[y] = {text = (" "):rep(self.w), fg = {{1, self.w, WHITE}}, bg = {{1, self.w, BLACK}}}
    end
end

function Grid:setText(x, y, text, fore, back)
    local row = self.rows[y]
    if not row or text == "" then
        return
    end
    if x < 0 then
        text, x = text:sub(1 - x), 0
    end
    if x + #text > self.w then
        text = text:sub(1, self.w - x)
    end
    if text == "" then
        return
    end
    local from, to = x + 1, x + #text
    if from == 1 and to == self.w then
        -- The whole row: no need to keep the old runs.
        row.text, row.fg, row.bg = text, {{1, to, fore or WHITE}}, {{1, to, back or BLACK}}
        return
    end
    row.text = row.text:sub(1, x) .. text .. row.text:sub(to + 1)
    -- Most writes keep the colours already there (black on black, white
    -- text on a cleared row): skip those, painting is the costly part.
    fore, back = fore or WHITE, back or BLACK
    if not covered(row.fg, from, to, fore) then
        row.fg = paint(row.fg, from, to, fore)
    end
    if not covered(row.bg, from, to, back) then
        row.bg = paint(row.bg, from, to, back)
    end
end

function Grid:fill(x, y, w, h, char, fore, back)
    char = (char == nil or char == "") and " " or char:sub(1, 1)
    local line = char:rep(w)
    for row_y = math.max(0, y), math.min(self.h, y + h) - 1 do
        self:setText(x, row_y, line, fore, back)
    end
end

textgrid.sameColor = sameColor

--- A blank grid of `w` x `h` characters, white on black.
function textgrid.new(w, h)
    local grid = setmetatable({}, Grid)
    grid:setSize(w, h)
    return grid
end

return textgrid
