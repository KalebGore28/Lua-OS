local stringLib = {}

-- Copy all functions from string to stringLib
for k, v in pairs(string) do
    stringLib[k] = v
end


-- Local Functions --
local floor, concat =
    math.floor, table.concat
---------------------

--- Splits the string by the separator/s
---@param str string
---@param sep string|table
---@return string[]
function stringLib.split(str, sep)
    if type(sep) == "string" then
        sep = {sep}
    end
    local result = {}
    local regex = ("([^%s]+)"):format(concat(sep, "|"))
    for each in str:gmatch(regex) do
        result[#result + 1] = each
    end
    return result
end

--- Checks if the string begins with the start
---@param str string
---@param start string
---@return boolean
function stringLib.startsWith(str, start)
    return str:sub(1, #start) == start
end

--- Checks if the string ends with the ending
---@param str string
---@param ending string
---@return boolean
function stringLib.endsWith(str, ending)
    return ending == "" or str:sub(-(#ending)) == ending
end

--- Inserts a string into another string at the index
---@param str string
---@param index number
---@param value string
---@return string
function stringLib.insert(str, index, value)
    return str:sub(1, index - 1) .. value .. str:sub(index)
end

--- Removes a string from another string at the index
---@param str string
---@param index number
---@param length number optional
---@return string
function stringLib.remove(str, index, length)
    return str:sub(1, index - 1) .. str:sub(index + (length or #str))
end

--- Trims the string's start and end
---@param str string
---@return string
function stringLib.trim(str)
    return str:match("^%s*(.-)%s*$")
end

--- Trims the start of the string
---@param str string
---@return string
function stringLib.trimStart(str)
    return str:match("^%s*(.-)$")
end

--- Trims the end of the string
---@param str string
---@return string
function stringLib.trimEnd(str)
    return str:match("^(.-)%s*$")
end

--- Pads the string to the left
---@param str string
---@param len number
---@param char string
---@return string
function stringLib.padLeft(str, len, char)
    return char:rep(len - #str) .. str
end

--- Pads the string to the right
---@param str string
---@param len number
---@param char string
---@return string
function stringLib.padRight(str, len, char)
    return str .. char:rep(len - #str)
end

--- Pads the string to the left and right
---@param str string
---@param len number
---@param char string
---@return string
function stringLib.padCenter(str, len, char)
    local left = floor((len - #str) / 2)
    local right = len - #str - left
    return char:rep(left) .. str .. char:rep(right)
end

--- Returns a boolean if the string contains the substring
---@param str string
---@param sub string
---@return boolean
function stringLib.contains(str, sub)
    return str:find(sub, 1, true) ~= nil
end

--- Returns the number of times the substring appears in the string
---@param str string
---@param sub string
---@return number
function stringLib.countChar(str, sub)
    local count = 0
    for _ in str:gmatch(sub) do
        count = count + 1
    end
    return count
end

--- Returns the string with the first letter of each word capitalized after the first word
---@param str string
---@return string
function stringLib.toCamelCase(str)
    local str =
        str:gsub(
        "(%a)([%w_']*)",
        function(first, rest)
            return first:upper() .. rest:lower()
        end
    )
    return str:sub(1, 1):lower() .. str:sub(2)
end

--- Returns the string with the first letter of each word capitalized
---@param str string
---@return string
function stringLib.toPascalCase(str)
    local str =
        str:gsub(
        "(%a)([%w_']*)",
        function(first, rest)
            return first:upper() .. rest:lower()
        end
    )
    return str
end

--- Returns the words that match the string
---@param str string
---@param words string[]
---@return string[]
function stringLib.wordPredict(str, words)
    local result = {}
    for _, word in ipairs(words) do
        if stringLib.startsWith(word, str) then
            result[#result + 1] = word
        end
    end
    return result
end

--- Returns the word if it is the only word that matches the string
---@param str string
---@param words string[]
---@return string
function stringLib.wordComplete(str, words)
    local result = {}
    for _, word in ipairs(words) do
        if stringLib.startsWith(word, str) then
            result[#result + 1] = word
        end
    end
    if #result == 1 then
        return result[1]
    end
    return ""
end

--- Returns the index of the character in the string
---@param str string
---@param char string
---@param startIndex number optional
---@param endIndex number optional
---@return number
function stringLib.indexOf(str, char, startIndex, endIndex)
    local startIndex = startIndex or 1
    local endIndex = endIndex or #str
    for i = startIndex, endIndex do
        if str:sub(i, i) == char then
            return i
        end
    end
    return -1
end

--- Returns the index of the character in the string from the end
---@param str string
---@param char string
---@param startIndex number optional
---@param endIndex number optional
---@return number
function stringLib.lastIndexOf(str, char, startIndex, endIndex)
    local startIndex = startIndex or 1
    local endIndex = endIndex or #str
    for i = endIndex, startIndex, -1 do
        if str:sub(i, i) == char then
            return i
        end
    end
    return -1
end

--- Checks if the string is a alphanumeric or if char index specified is a alphanumeric
---@param str string
---@param index number optional
---@return boolean
function stringLib.isAlphaNumeric(str, index)
    if index then
        local char = str:sub(index, index)
        return char:match("[a-zA-Z0-9]") ~= nil
    end
    return str:match("^[a-zA-Z0-9]+$") ~= nil
end

--- Checks if the string is a number or if char index specified is a number
---@param str string
---@param index number optional
---@return boolean
function stringLib.isDigit(str, index)
    if index then
        local char = str:sub(index, index)
        return char:match("%d") ~= nil
    end
    return str:match("^%d+$") ~= nil
end

--- Checks if the string is a alphabetical or if char index specified is a alphabetical
---@param str string
---@param index number optional
---@return boolean
function stringLib.isAlpha(str, index)
    if index then
        local char = str:sub(index, index)
        return char:match("[a-zA-Z]") ~= nil
    end
    return str:match("^[a-zA-Z]+$") ~= nil
end

--- Checks if the string is a boolean
---@param str string
---@return boolean
function stringLib.isBool(str)
    return str == "true" or str == "false"
end

--- Checks if the string is a uppercase character
---@param str string
---@return boolean
function stringLib.isUpper(str)
    return str:match("^[A-Z]+$") ~= nil
end

--- Checks if the string is a lowercase character
---@param str string
---@return boolean
function stringLib.isLower(str)
    return str:match("^[a-z]+$") ~= nil
end

return stringLib