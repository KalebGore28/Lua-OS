-- lib/colors.lua
-- Colour and brightness words for the commands that set lights (indicator,
-- scanner): red, #FF8000, 1,0.5,0 or 255,128,0; dim, normal, bright, max.
-- Colours are r, g, b from 0 to 1; brightness is the glow, 0 to 5
-- (FicsIt-Networks calls it emissive).
local insert, concat = table.insert, table.concat

local colors = {
    MAX_GLOW = 5,
    LIST = {
        {"red", 1, 0, 0}, {"orange", 1, 0.35, 0}, {"yellow", 1, 0.85, 0}, {"green", 0, 1, 0}, {"cyan", 0, 1, 1},
        {"blue", 0, 0.2, 1}, {"purple", 0.55, 0, 1}, {"magenta", 1, 0, 1}, {"pink", 1, 0.4, 0.7},
        {"white", 1, 1, 1}
    },
    BRIGHTNESS = {dim = 0.3, normal = 1, bright = 3, max = 5}
}

--- The colour names, for help texts: "red orange ...".
function colors.names()
    local names = {}
    for _, c in ipairs(colors.LIST) do
        insert(names, c[1])
    end
    return concat(names, " ")
end

--- r, g, b (0 to 1) from a word, or nil.
function colors.parse(word)
    local lower = word:lower()
    for _, c in ipairs(colors.LIST) do
        if c[1] == lower then
            return c[2], c[3], c[4]
        end
    end
    if lower == "grey" or lower == "gray" then
        return 0.5, 0.5, 0.5
    end
    local hex = lower:match("^#(%x%x%x%x%x%x)$")
    if hex then
        return tonumber(hex:sub(1, 2), 16) / 255, tonumber(hex:sub(3, 4), 16) / 255, tonumber(hex:sub(5, 6), 16) / 255
    end
    local a, b, c = lower:match("^([%d.]+),([%d.]+),([%d.]+)$")
    a, b, c = tonumber(a), tonumber(b), tonumber(c)
    if a and b and c then
        if a > 1 or b > 1 or c > 1 then
            return math.min(a, 255) / 255, math.min(b, 255) / 255, math.min(c, 255) / 255
        end
        return a, b, c
    end
    return nil
end

--- How a colour reads: its name if it has one, else #RRGGBB; off if unlit.
function colors.describe(r, g, b, glow)
    if glow <= 0 or (r <= 0 and g <= 0 and b <= 0) then
        return "off"
    end
    for _, c in ipairs(colors.LIST) do
        if math.abs(c[2] - r) < 0.02 and math.abs(c[3] - g) < 0.02 and math.abs(c[4] - b) < 0.02 then
            return c[1]
        end
    end
    local function byte(v)
        return math.floor(v * 255 + 0.5)
    end
    return ("#%02X%02X%02X"):format(byte(r), byte(g), byte(b))
end

--- How a glow reads: dim, normal, bright, max, or - when off.
function colors.describeBrightness(glow)
    if glow <= 0 then
        return "-"
    elseif glow < 0.65 then
        return "dim"
    elseif glow < 2 then
        return "normal"
    elseif glow < 4 then
        return "bright"
    end
    return "max"
end

return colors
