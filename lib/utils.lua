local utils = {}

--- Maps a function to an iterable.
---@param func function
---@param iterable table
---@return table
function utils.map(func, iterable)
    local result = {}
    for i, v in ipairs(iterable) do
        result[i] = func(v)
    end
    return result
end

--- Filters an iterable using a function.
---@param func function
---@param iterable table
---@return table
function utils.filter(func, iterable)
    local result = {}
    for i, v in ipairs(iterable) do
        if func(v) then
            result[#result + 1] = v
        end
    end
    return result
end

--- Reduces an iterable using a function.
---@param func function
---@param iterable table
---@param initial any
---@return any
function utils.reduce(func, iterable, initial)
    local result = initial
    for i, v in ipairs(iterable) do
        result = func(result, v)
    end
    return result
end

return utils
