-- /lib/modules/graphics/gpu_t2.lua
-- Driver for the GPU T2 card.
--
-- The T2 has no text grid like the T1: it draws text, rectangles and lines
-- at pixel positions, and flush() shows everything drawn since the last
-- flush. So this driver keeps a text grid itself (like the Linux console
-- drawing text on a framebuffer) and draws it with a monospace font.
--
-- The grid has the same methods as a T1 buffer (getSize, setSize, fill,
-- setText), so the shell works on either GPU.
--
-- Drawing calls are fast, but Lua on a FicsIt-Networks computer is slow
-- (about 75,000 simple steps a second), so the grid works with strings and
-- colour runs rather than cell by cell, and a frame is drawn in a few calls.
--
-- Every reflected call gets all its arguments: FicsIt-Networks crashes the
-- whole game when one is left out.
local gpu = require("gpu")

local FONT_SIZE = 16 -- points; bigger means fewer, larger characters

local concat, floor = table.concat, math.floor

--- A T1-style colour {r, g, b, a} as a T2 Color struct.
local function color(c)
    return {r = c[1] or 1, g = c[2] or 1, b = c[3] or 1, a = c[4] or 1}
end

local BLACK, WHITE = {0, 0, 0, 1}, {1, 1, 1, 1}

local function sameColor(a, b)
    return a == b or (a[1] == b[1] and a[2] == b[2] and a[3] == b[3] and a[4] == b[4])
end

-- The text grid --------------------------------------------------------
--
-- Lua on a FicsIt-Networks computer is slow (about 75,000 simple steps a
-- second), so the grid never works cell by cell. Each row is one string of
-- characters plus lists of colour runs, {first column, last column, colour}:
-- writing text is a few string operations, and drawing walks a few runs.

local Grid = {}
Grid.__index = Grid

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

-- The driver --------------------------------------------------------------

local ops = {}

--- A grid as big as the screen allows at FONT_SIZE.
function ops.newBuffer(object)
    local screen = object:getScreenSize()
    -- Measure ten characters (and ten lines), so rounding errors spread out.
    local cell_w = object:measureText("MMMMMMMMMM", FONT_SIZE, true).x / 10
    local one_line = object:measureText("M", FONT_SIZE, true).y
    local ten_lines = object:measureText(("M\n"):rep(9) .. "M", FONT_SIZE, true).y
    -- If drawText understands new lines, the whole screen can be drawn in a
    -- few calls (see present). Otherwise it is drawn one row at a time.
    local multiline = ten_lines > one_line * 5
    local cell_h = multiline and ten_lines / 10 or object:getFontHeight(FONT_SIZE, true)
    if not (cell_w > 0 and cell_h > 0 and screen.x >= cell_w and screen.y >= cell_h) then
        error(("screen too small or not ready (%sx%s pixels)"):format(tostring(screen.x), tostring(screen.y)))
    end
    local grid = setmetatable({cell_w = cell_w, cell_h = cell_h, multiline = multiline}, Grid)
    grid:setSize(screen.x / cell_w, screen.y / cell_h)
    return grid
end

-- Colour keys are cached per colour table: programs reuse the same few.
local color_keys = setmetatable({}, {__mode = "k"})

local function colorKey(c)
    local key = color_keys[c]
    if not key then
        key = ("%g,%g,%g,%g"):format(c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1)
        color_keys[c] = key
    end
    return key
end

local function isBlack(c)
    return (c[4] or 1) == 0 or ((c[1] or 0) == 0 and (c[2] or 0) == 0 and (c[3] or 0) == 0)
end

--- Draws the grid in as few calls as possible:
---   1. one black rectangle for the whole screen,
---   2. a rectangle for each run with another background colour (rare),
---   3. one drawText per text colour, with the whole screen as lines of
---      text: characters in other colours are spaces, and the monospace
---      font keeps the columns lined up.
function ops.present(object, grid)
    local cw, ch = grid.cell_w, grid.cell_h
    object:drawRect({x = 0, y = 0}, {x = grid.w * cw, y = grid.h * ch}, color(BLACK), "", 0)

    -- layers: one per text colour, each {color, rows = {[y] = {parts, length}}}
    local layers, order = {}, {}
    for y = 0, grid.h - 1 do
        local row = grid.rows[y]
        for _, r in ipairs(row.bg) do
            if not isBlack(r[3]) then
                object:drawRect({x = (r[1] - 1) * cw, y = y * ch}, {x = (r[2] - r[1] + 1) * cw, y = ch}, color(r[3]),
                    "", 0)
            end
        end
        for _, r in ipairs(row.fg) do
            local piece = row.text:sub(r[1], r[2])
            if piece:find("%S") then
                local key = colorKey(r[3])
                local layer = layers[key]
                if not layer then
                    layer = {color = r[3], rows = {}}
                    layers[key] = layer
                    order[#order + 1] = layer
                end
                local line = layer.rows[y]
                if not line then
                    line = {parts = {}, length = 0}
                    layer.rows[y] = line
                end
                -- Pad with spaces up to this run, then add its characters.
                line.parts[#line.parts + 1] = (" "):rep(r[1] - 1 - line.length) .. piece
                line.length = r[2]
            end
        end
    end

    for _, layer in ipairs(order) do
        local fg = color(layer.color)
        local text_rows = {}
        for y = 0, grid.h - 1 do
            local line = layer.rows[y]
            text_rows[y + 1] = line and (concat(line.parts):gsub("%s+$", "")) or ""
        end
        if grid.multiline then
            object:drawText({x = 0, y = 0}, concat(text_rows, "\n"), FONT_SIZE, fg, true)
        else
            for y, text in ipairs(text_rows) do
                if text ~= "" then
                    object:drawText({x = 0, y = (y - 1) * ch}, text, FONT_SIZE, fg, true)
                end
            end
        end
    end
    object:flush()
end

return {
    name = "gpu_t2",
    description = "FicsIt GPU T2",
    match = {
        {bus = "pci", class = "FINComputerGPU", type = "Build_GPU_T2_C", kind = "VGA compatible controller",
         label = "FicsIt GPU T2"}
    },
    prefix = "gpu",
    probe = function(dev)
        gpu:addGPU(dev, ops)
    end,
    remove = function(dev)
        gpu:removeGPU(dev)
    end
}
