local utilLib = require('/lib/utils')

--- Reads a file line by line and adds each line to a table.
---@param filename string The name of the file to read.
---@return table A table with each line of the file as an element.
local function readWords(filename)
    local words = {}
    for line in io.lines(filename) do
        table.insert(words, line)
    end
    return words
end

-- Use the function
local words = readWords('words_alpha.txt')

--- Returns the top 5 most likely words based on the minimum edit distance using the Wagner-Fischer algorithm utilLib.wagnerFischer

local mappedWords = utilLib.map(utilLib.wagnerFischer, words, 'herro')



for i, v, m in pairs(mappedWords) do
    print(i, v, m)
end

