-- lib/columns.lua
-- Lines up a table for the screen, like column -t: each column is as wide
-- as its widest cell. When that is wider than the screen, the columns that
-- may shrink lose characters, the widest first, and the cells that no longer
-- fit end with "…".
--
--   local columns = require("columns")
--   for _, line in ipairs(columns.format({{"#", "NAME"}, {1, "Constructor"}},
--                                        {width = shell.width, shrink = {2}})) do
--       shell.print(line)
--   end
--
-- Options: width (default 80), gap between columns (default 1), shrink (the
-- column numbers that may shrink), min (the narrowest a column shrinks to,
-- default 8), right (a set of column numbers aligned right, like numbers).
local columns = {}

local concat, max = table.concat, math.max
local CHAR = "[^\x80-\xBF][\x80-\xBF]*" -- one UTF-8 character (a lead byte, then its continuation bytes)

--- How many characters wide a string is (UTF-8, as the screen shows it).
function columns.len(text)
    local _, n = text:gsub(CHAR, "")
    return n
end
local len = columns.len

--- The first `n` characters of `text`, ending with "…" when it was cut.
function columns.cut(text, n)
    if len(text) <= n then
        return text
    end
    if n <= 0 then
        return ""
    end
    local out, count = {}, 0
    for ch in text:gmatch(CHAR) do
        if count == n - 1 then
            break
        end
        count = count + 1
        out[count] = ch
    end
    return concat(out) .. "…"
end
local cut = columns.cut

--- The table's lines: `rows` is a list of rows, each a list of cells
--- (anything tostring can show; nil is empty).
function columns.format(rows, opts)
    opts = opts or {}
    local width, gap, min = opts.width or 80, opts.gap or 1, opts.min or 8
    local right = opts.right or {}
    local cells, widths = {}, {}
    for r, row in ipairs(rows) do
        local line = {}
        for i = 1, max(#row, #widths) do
            local cell = row[i] ~= nil and tostring(row[i]) or ""
            line[i] = cell
            widths[i] = max(widths[i] or 0, len(cell))
        end
        cells[r] = line
    end
    local n = #widths
    local total = gap * max(n - 1, 0)
    for i = 1, n do
        total = total + widths[i]
    end
    -- Too wide: take from the widest of the columns that may shrink.
    while total > width do
        local widest
        for _, i in ipairs(opts.shrink or {}) do
            if widths[i] and widths[i] > min and (not widest or widths[i] > widths[widest]) then
                widest = i
            end
        end
        if not widest then
            break
        end
        local second = min
        for _, i in ipairs(opts.shrink) do
            if i ~= widest and widths[i] and widths[i] > second and widths[i] < widths[widest] then
                second = widths[i]
            end
        end
        local take = math.min(total - width, widths[widest] - second)
        if take < 1 then
            take = 1
        end
        widths[widest], total = widths[widest] - take, total - take
    end
    local space = (" "):rep(gap)
    local lines = {}
    for r, line in ipairs(cells) do
        local parts = {}
        for i = 1, n do
            local cell = cut(line[i], widths[i])
            local pad = (" "):rep(widths[i] - len(cell))
            if right[i] then
                parts[i] = pad .. cell
            elseif i < n then
                parts[i] = cell .. pad
            else
                parts[i] = cell
            end
        end
        lines[r] = (concat(parts, space):gsub("%s+$", ""))
    end
    return lines
end

return columns
