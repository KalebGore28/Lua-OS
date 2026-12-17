-- lib/sh/io.lua
-- Where a command's output goes and its input comes from, for the shell
-- (bin/sh.lua) and scripts (lib/sh/exec.lua).
--
-- A sink takes output: print(...), printSpans(spans), close(). A source
-- gives input: readLine() -> line | nil (nothing yet) | nil, true (end).
-- A pipe is both: what one command prints waits until the next reads it.
local files = require("files")

local io_ = {}

local concat = table.concat

--- A pipe. `broken` is set when the reader has ended: what is printed after
--- that is dropped.
function io_.pipe()
    local pipe = {closed = false, broken = false}
    local queue, first, last = {}, 1, 0
    local function add(text)
        if pipe.broken then
            return
        end
        for line in (text .. "\n"):gmatch("(.-)\n") do
            last = last + 1
            queue[last] = line
        end
    end
    function pipe.print(...)
        local parts = {}
        for i = 1, select("#", ...) do
            parts[i] = tostring((select(i, ...)))
        end
        add(concat(parts, " "))
    end
    function pipe.printSpans(spans)
        local parts = {}
        for i, span in ipairs(spans) do
            parts[i] = tostring(span[1])
        end
        add(concat(parts))
    end
    function pipe.close()
        pipe.closed = true
    end
    function pipe.readLine()
        if first <= last then
            local line = queue[first]
            queue[first], first = nil, first + 1
            return line
        end
        return nil, pipe.closed
    end
    --- Everything waiting, as one text (for $(...)).
    function pipe.drain()
        local lines = {}
        for k = first, last do
            lines[#lines + 1] = queue[k]
        end
        first, last, queue = 1, 0, {}
        return lines
    end
    return pipe
end

--- A sink writing lines to an open file. Colours are dropped.
function io_.fileSink(f)
    local sink = {}
    function sink.print(...)
        local parts = {}
        for i = 1, select("#", ...) do
            parts[i] = tostring((select(i, ...)))
        end
        f:write(concat(parts, " ") .. "\n")
    end
    function sink.printSpans(spans)
        local parts = {}
        for i, span in ipairs(spans) do
            parts[i] = tostring(span[1])
        end
        f:write(concat(parts) .. "\n")
    end
    function sink.close()
        pcall(f.close, f)
    end
    return sink
end

--- A sink that sends to a shell API's print/printSpans (or eprint, `err`).
function io_.apiSink(api, err)
    local sink = {}
    function sink.print(...)
        if err then
            (api.eprint or api.print)(...)
        else
            api.print(...)
        end
    end
    function sink.printSpans(spans)
        if err then
            local parts = {}
            for i, span in ipairs(spans) do
                parts[i] = tostring(span[1])
            end;
            (api.eprint or api.print)(concat(parts))
        else
            api.printSpans(spans)
        end
    end
    function sink.close()
    end
    return sink
end

--- Opens a file for > (or >> with append). /dev/null throws output away
--- (FicsIt-Networks' /dev holds the drives; /dev/null is the shell's).
--- Returns a sink, or nil and an error like bash's.
function io_.openOutput(path, shown, append)
    if path == "/dev/null" then
        return {print = function() end, printSpans = function() end, close = function() end}
    end
    if filesystem.isDir(path) then
        return nil, shown .. ": Is a directory"
    end
    -- "a" may not create a file, so a new file is opened with "w". Binary
    -- mode ("b"): text mode would write each "\n" as "\r\n".
    local mode = append and filesystem.isFile(path) and "ab" or "wb"
    local ok, f = pcall(filesystem.open, path, mode)
    if not ok or not f then
        return nil, shown .. ": No such file or directory"
    end
    return io_.fileSink(f)
end

--- Opens a file for <: a closed pipe holding its lines. Returns it, or nil
--- and an error like bash's.
function io_.openInput(path, shown)
    local pipe = io_.pipe()
    if path == "/dev/null" then
        pipe.close()
        return pipe
    end
    if filesystem.isDir(path) then
        return nil, shown .. ": Is a directory"
    end
    local data = files.read(path)
    if not data then
        return nil, shown .. ": No such file or directory"
    end
    data = data:gsub("\r\n", "\n")
    if data ~= "" then
        pipe.print((data:gsub("\n$", "")))
    end
    pipe.close()
    return pipe
end

return io_
