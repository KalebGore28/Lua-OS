local utilLib = {}

--- Applies a function to each element in an iterable and returns a new table with the results.
---@param func function The function to apply to each element.
---@param iterable table The iterable to apply the function to.
---@return table The table containing the results of applying the function to each element.
function utilLib.map(func, iterable, ...)
    local result = {}
    for i, v in ipairs(iterable) do
        result[i] = func(v, ...)
    end
    return result
end

--- Filters the elements of an iterable based on a given function.
--- @param func function The function used to filter the elements.
--- @param iterable table The iterable to be filtered.
--- @return table The filtered elements.
function utilLib.filter(func, iterable)
    local result = {}
    for i, v in ipairs(iterable) do
        if func(v) then
            result[#result + 1] = v
        end
    end
    return result
end

--- Reduces an iterable using a given function and an initial value.
--- @param func function The function to apply for each element in the iterable.
--- @param iterable table The iterable to be reduced.
--- @param initial any The initial value for the reduction.
--- @return any The final result of the reduction.
function utilLib.reduce(func, iterable, initial)
    local result = initial
    for i, v in ipairs(iterable) do
        result = func(result, v)
    end
    return result
end

--- Calculates the minimum edit distance between two strings using the Wagner-Fischer algorithm.
--- The minimum edit distance is the minimum number of operations (insertions, deletions, or substitutions)
--- required to transform one string into another.
---@param a (string): The first string.
---@param b (string): The second string.
---@return (number): The minimum edit distance between the two strings.
function utilLib.wagnerFischer(a, b)
    local matrix = {}
    local len_a = #a
    local len_b = #b
    for i = 0, len_a do
        matrix[i] = {}
        matrix[i][0] = i
    end
    for j = 0, len_b do
        matrix[0][j] = j
    end
    for i = 1, len_a do
        for j = 1, len_b do
            local cost = 0
            if a:sub(i, i) ~= b:sub(j, j) then
                cost = 1
            end
            matrix[i][j] = math.min(matrix[i - 1][j] + 1, matrix[i][j - 1] + 1, matrix[i - 1][j - 1] + cost)
        end
    end
    return matrix[len_a][len_b]
end



return utilLib
