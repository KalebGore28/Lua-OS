local baseLib = {}
-- Local Functions --
local concat, insert, floor, find, gsub, char =
    table.concat, table.insert, math.floor,
    string.find, string.gsub, string.char
---------------------

--- Converts a number to a base
---@param value number
---@param base number
---@return string
function baseLib.toBase(value, base)
    local digits = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"
    local decimal = false
    local negative = false

    if value % 1 ~= 0 then
        decimal = true
    end
    if value < 0 then
        value = -value
        negative = true
    end

    --Highest resolution it can solve (^6) that i am aware.
    local num = floor(tonumber(value) * base ^ 6)
    local intT = {}
    value = floor(value)
    repeat
        local d = (value % base) + 1
        value = floor(value / base)
        insert(intT, 1, digits:sub(d, d))
    until value == 0
    local strint = concat(intT, "")

    local decT = {}
    repeat
        local d = (num % base) + 1
        num = floor(num / base)
        insert(decT, 1, digits:sub(d, d))
    until num == 0
    local strdec = concat(decT, "")
    strdec = strdec:match("^" .. strint .. "(.+)")

    --Removes trailing zeros
    if strdec then
        strdec = strdec:gsub("0+$", "")
    end

    --Checks whether number was negative
    if negative then
        strint = "-" .. strint
    end
    if decimal then
        return concat({strint, ".", strdec or "0"})
    else
        return strint
    end
end

--- Converts a base to a number
---@param value string
---@param base number
---@return number
function baseLib.fromBase(value, base)
    local t = {}
    local decimal = value:gmatch("%.(%w+)")()
    local negative = false
    if find(value, "-") then
        value = value:gsub("-", "")
        negative = true
    end
    local double = 0.00
    if decimal then
        value = value:gsub("%.(%w+)", "")
        local t = {}
        for i = 1, #decimal do
            local char = decimal:sub(i, i)
            insert(t, tonumber(char, base))
        end
        for i, num in pairs(t) do
            double = double + (num * base ^ (i * -1))
        end
    end
    for i = 1, #value do
        local char = value:sub(i, i)
        insert(t, tonumber(char, base))
    end
    local num = 0
    local exponent = #t - 1
    for _, num2 in pairs(t) do
        num = num + (num2 * base ^ exponent)
        exponent = exponent - 1
    end
    if negative then
        return -(num + double)
    else
        return (num + double)
    end
end

--- Converts a string from one base to another
---@param value string
---@param base_from number
---@param base_to number
function baseLib.basetoBase(value, base_from, base_to)
    return baseLib.toBase(baseLib.fromBase(value, base_from), base_to)
end

--- Converts a string to base64
---@param value string
---@return string
function baseLib.toBase64(value)
    local b = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    return ((value:gsub(
        ".",
        function(x)
            local r, b = "", x:byte()
            for i = 8, 1, -1 do
                r = r .. (b % 2 ^ i - b % 2 ^ (i - 1) > 0 and "1" or "0")
            end
            return r
        end
    ) .. "0000"):gsub(
        "%d%d%d?%d?%d?%d?",
        function(x)
            if (#x < 6) then
                return ""
            end
            local c = 0
            for i = 1, 6 do
                c = c + (x:sub(i, i) == "1" and 2 ^ (6 - i) or 0)
            end
            return b:sub(c + 1, c + 1)
        end
    ) .. ({"", "==", "="})[#value % 3 + 1])
end

--- Converts a base64 string to a string
---@param value string
---@return string
function baseLib.fromBase64(value)
    local b = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    value = gsub(value, "[^" .. b .. "=]", "")
    return (value:gsub(
        ".",
        function(x)
            if (x == "=") then
                return ""
            end
            local r, f = "", (b:find(x) - 1)
            for i = 6, 1, -1 do
                r = r .. (f % 2 ^ i - f % 2 ^ (i - 1) > 0 and "1" or "0")
            end
            return r
        end
    ):gsub(
        "%d%d%d?%d?%d?%d?%d?%d?",
        function(x)
            if (#x ~= 8) then
                return ""
            end
            local c = 0
            for i = 1, 8 do
                c = c + (x:sub(i, i) == "1" and 2 ^ (8 - i) or 0)
            end
            return char(c)
        end
    ))
end

return baseLib