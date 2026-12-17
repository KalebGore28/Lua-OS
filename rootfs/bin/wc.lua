-- bin/wc.lua
-- wc [-lwcmL] [FILE]...   counts lines, words and bytes, like coreutils wc.
--
-- "ls | wc -l" counts the files in a folder.
local command = require("command")
local input = require("input")

local wc = command("wc", "Print line, word and byte counts for each FILE.",
    "With no FILE, or when FILE is -, read standard input. A word is a run of characters that aren't spaces. " ..
        "With several FILEs, a total line follows.")
wc:argument("file", "Files to count."):args("*")
wc:flag("-l --lines", "Print the line count (the number of newlines).")
wc:flag("-w --words", "Print the word count.")
wc:flag("-c --bytes", "Print the byte count.")
wc:flag("-m --chars", "Print the character count (UTF-8 characters).")
wc:flag("-L --max-line-length", "Print the length of the longest line.")

--- Characters in UTF-8 text: every byte that doesn't continue a character.
local function chars(text)
    local _, continuing = text:gsub("[\128-\191]", "")
    return #text - continuing
end

local function words(text)
    local _, n = text:gsub("%S+", "")
    return n
end

function wc.run(opts, shell)
    local show = {
        lines = opts.lines, words = opts.words, chars = opts.chars, bytes = opts.bytes,
        longest = opts.max_line_length
    }
    if not (show.lines or show.words or show.chars or show.bytes or show.longest) then
        show.lines, show.words, show.bytes = true, true, true
    end
    local order = {"lines", "words", "chars", "bytes", "longest"}

    local names = input.names(opts.file)
    local rows, total = {}, {lines = 0, words = 0, chars = 0, bytes = 0, longest = 0}
    local status, stdin_used = command.OK, false
    for _, name in ipairs(names) do
        local reader, err = input.open(shell, name)
        if not reader then
            shell.eprint("wc: " .. err)
            status = command.FAILURE
        else
            local counts = {lines = 0, words = 0, chars = 0, bytes = 0, longest = 0}
            if reader.data then
                local data = reader.data
                counts.bytes, counts.chars, counts.words = #data, chars(data), words(data)
                local _, newlines = data:gsub("\n", "")
                counts.lines = newlines
                for line in (data .. "\n"):gmatch("(.-)\r?\n") do
                    counts.longest = math.max(counts.longest, chars(line))
                end
            else
                stdin_used = true
                while true do
                    local line = reader.next()
                    if not line then
                        break
                    end
                    counts.lines = counts.lines + 1
                    counts.bytes = counts.bytes + #line + 1
                    counts.chars = counts.chars + chars(line) + 1
                    counts.words = counts.words + words(line)
                    counts.longest = math.max(counts.longest, chars(line))
                end
                if reader.interrupted then
                    return command.INTERRUPTED
                end
            end
            for key, value in pairs(counts) do
                total[key] = key == "longest" and math.max(total[key], value) or total[key] + value
            end
            -- No FILE at all: no name is printed, as in coreutils.
            rows[#rows + 1] = {counts = counts, name = #opts.file > 0 and name or nil}
        end
    end
    if #names > 1 then
        rows[#rows + 1] = {counts = total, name = "total"}
    end

    -- Columns as wide as the biggest number (7 when reading standard input,
    -- as coreutils can't know the size ahead); one number alone is not padded.
    local shown = 0
    for _, key in ipairs(order) do
        if show[key] then
            shown = shown + 1
        end
    end
    local width = 1
    if shown > 1 or #rows > 1 then
        for _, row in ipairs(rows) do
            for _, key in ipairs(order) do
                if show[key] then
                    width = math.max(width, #tostring(row.counts[key]))
                end
            end
        end
        if stdin_used then
            width = math.max(width, 7)
        end
    end
    for _, row in ipairs(rows) do
        local parts = {}
        for _, key in ipairs(order) do
            if show[key] then
                parts[#parts + 1] = ("%" .. width .. "d"):format(row.counts[key])
            end
        end
        shell.print(table.concat(parts, " ") .. (row.name and " " .. row.name or ""))
    end
    return status
end

return wc
