-- lib/pty.lua
-- A pseudo-terminal's screen: what an ssh session's shell draws on instead
-- of a GPU. It has the calls a GPU lessor has (setText, fill, getSize,
-- setSize, clear, flush: see lib/gpu.lua), so the shell and full-screen
-- programs (nano, top) draw on it as on a real screen. Underneath is the
-- same text grid the GPU T2 driver uses (lib/textgrid.lua): each row is a
-- string and colour runs. Lua on a FicsIt-Networks computer is slow (about
-- 75,000 simple steps a second), so nothing here goes cell by cell. take()
-- gives the rows that changed since the last take(), as runs of one colour
-- pair, for sshd to send; pty.draw() puts such rows on a real screen (ssh
-- does, on the other computer).
--
-- Each pair of colours (text and background) gets a number the first time
-- it is used: take() gives the new ones too, so they are sent once.
local textgrid = require("textgrid")

local pty = {}

local insert, concat, min, floor = table.insert, table.concat, math.min, math.floor
local WHITE, BLACK = textgrid.WHITE, textgrid.BLACK

-- "1,1,1,1" for {1, 1, 1, 1}; cached for each colour table.
local keys = setmetatable({}, {__mode = "k"})
local function colorKey(c)
    local key = keys[c]
    if not key then
        key = ("%.3g,%.3g,%.3g,%.3g"):format(c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1)
        keys[c] = key
    end
    return key
end
pty.colorKey = colorKey

--- {r, g, b, a} from "r,g,b,a".
function pty.color(key)
    local c = {}
    for part in tostring(key):gmatch("[^,]+") do
        insert(c, tonumber(part) or 0)
    end
    return c
end

local Screen = {}
Screen.__index = Screen

--- A blank screen of `width` x `height` characters.
function pty.new(width, height)
    local self = setmetatable({pairIds = {}, pairCount = 0, newPairs = {}, byTable = setmetatable({}, {__mode = "k"})},
        Screen)
    self:setSize(width, height)
    return self
end

-- The number for a pair of colours, given new if it is the first use.
-- Looked up by the colour tables first: programs reuse the same few.
function Screen:pairOf(fore, back)
    local known = self.byTable[fore]
    local n = known and known[back]
    if n then
        return n
    end
    n = self:pairFor(fore, back)
    if not known then
        known = setmetatable({}, {__mode = "k"})
        self.byTable[fore] = known
    end
    known[back] = n
    return n
end

function Screen:pairFor(fore, back)
    local fk, bk = colorKey(fore), colorKey(back)
    local key = fk .. "|" .. bk
    local n = self.pairIds[key]
    if not n then
        self.pairCount = self.pairCount + 1
        n = self.pairCount
        self.pairIds[key] = n
        insert(self.newPairs, {n, fk, bk})
    end
    return n
end

function Screen:setSize(width, height)
    self.width = math.max(1, floor(tonumber(width) or 80))
    self.height = math.max(1, floor(tonumber(height) or 25))
    self.grid = textgrid.new(self.width, self.height)
    self.dirty, self.sent = {}, {}
    for y = 0, self.height - 1 do
        self.dirty[y] = true
    end
end

function Screen:getSize()
    return self.width, self.height
end

function Screen:setText(x, y, text, fore, back)
    y = floor(tonumber(y) or 0)
    self.grid:setText(floor(tonumber(x) or 0), y, tostring(text or ""), fore, back)
    self.dirty[y] = true
end

function Screen:fill(x, y, w, h, char, fore, back)
    x, y, w, h = floor(tonumber(x) or 0), floor(tonumber(y) or 0), floor(tonumber(w) or 0), floor(tonumber(h) or 0)
    self.grid:fill(x, y, w, h, char and tostring(char) or " ", fore, back)
    for row_y = math.max(0, y), min(self.height, y + h) - 1 do
        self.dirty[row_y] = true
    end
end

function Screen:clear()
    self:fill(0, 0, self.width, self.height, " ", BLACK, BLACK)
end

--- The program finished drawing (the GPU would show it now).
function Screen:flush()
    self.flushed = true
end

function Screen:getBuffer()
    return nil
end

function Screen:setBuffer()
    return false
end

-- A row as runs of one colour pair: walks its text and background runs
-- together.
function Screen:rowRuns(row)
    local fg, bg, width = row.fg, row.bg, self.width
    if #fg == 1 and #bg == 1 then
        -- One colour (most rows): the whole text, no copying.
        return {{self:pairOf(fg[1][3] or WHITE, bg[1][3] or BLACK), row.text}}
    end
    local runs = {}
    local i, j, col = 1, 1, 1
    while col <= width and fg[i] and bg[j] do
        local f, b = fg[i], bg[j]
        local to = min(f[2], b[2], width)
        local n = self:pairOf(f[3] or WHITE, b[3] or BLACK)
        local last = runs[#runs]
        if last and last[1] == n then
            last[2] = last[2] .. row.text:sub(col, to)
        else
            runs[#runs + 1] = {n, row.text:sub(col, to)}
        end
        col = to + 1
        if f[2] < col then
            i = i + 1
        end
        if b[2] < col then
            j = j + 1
        end
    end
    return runs
end

-- True if two rows of runs look the same.
local function sameRuns(a, b)
    if not a or #a ~= #b then
        return false
    end
    for k = 1, #a do
        if a[k][1] ~= b[k][1] or a[k][2] ~= b[k][2] then
            return false
        end
    end
    return true
end

--- What changed since the last take(): new colour pairs {{n, fg, bg}...}
--- and rows {{y, runs = {{pair, text}...}}...}, each row whole (a row
--- drawn again the same is left out: the shell redraws every row on each
--- key). Nil when nothing changed or the program hasn't flushed yet.
function Screen:take()
    if not self.flushed then
        return nil
    end
    self.flushed = false
    local rows = {}
    for y = 0, self.height - 1 do
        if self.dirty[y] then
            self.dirty[y] = nil
            local runs = self:rowRuns(self.grid.rows[y])
            if not sameRuns(self.sent[y], runs) then
                self.sent[y] = runs
                insert(rows, {y = y, runs = runs})
            end
        end
    end
    local new = self.newPairs
    self.newPairs = {}
    if #rows == 0 and #new == 0 then
        return nil
    end
    return new, rows
end

--- Marks every row as changed, so the next take() gives the whole screen.
function Screen:redraw()
    for y = 0, self.height - 1 do
        self.dirty[y] = true
    end
    self.sent = {}
    self.flushed = true
end

--- Draws rows from take() on a real screen; `palette` holds the colour
--- pairs seen so far ([n] = {fg, bg}). Columns count bytes, as the grid's do.
function pty.draw(screen, palette, y, runs)
    local x = 0
    for _, run in ipairs(runs) do
        local p = palette[run[1]] or {WHITE, BLACK}
        screen:setText(x, y, run[2], p[1], p[2])
        x = x + #run[2]
    end
end

return pty
