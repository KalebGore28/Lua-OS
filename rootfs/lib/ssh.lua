-- lib/ssh.lua
-- What bin/ssh and bin/sshd say to each other over a TCP connection (port
-- 22, as on Linux; see lib/socket.lua). There are no keys or passwords: in
-- the game everyone on the network is trusted, and nothing could be kept
-- from them anyway.
--
-- Each message is one line of fields split by tabs; a tab, newline or
-- backslash in a field is written \t, \n or \\.
--   ssh to sshd:
--     hello VERSION shell WIDTH HEIGHT FROM      a shell on a WIDTH x HEIGHT screen
--     hello VERSION exec WIDTH COMMAND FROM      run one command line
--     ev NAME VALUE...                           a key (OnKeyDown, OnKeyChar,
--                                                OnKeyUp) or OnMouseWheel
--     in LINE / eof / int                        exec: input, its end, Ctrl+C
--     bye                                        ssh is leaving
--   sshd to ssh:
--     welcome VERSION HOSTNAME TTY
--     pair N FG BG                               colour pair N is "r,g,b,a" on "r,g,b,a"
--     row Y N TEXT N TEXT ...                    screen row Y, as runs of one pair
--     out TEXT / err TEXT                        exec: a line of output or errors
--     exit STATUS                                exec: it ended
--     bye REASON                                 the session ended (exit, or why not)
-- An event's VALUEs say their type: n42 a number, sabc a string, b1 / b0
-- true / false, x anything else (a Vector2D position, sent as nil).
local ssh = {PORT = 22, VERSION = 1, MAX_SESSIONS = 8}

local insert, concat = table.insert, table.concat

local ESC = {["\\"] = "\\\\", ["\t"] = "\\t", ["\n"] = "\\n"}
local UNESC = {["\\"] = "\\", t = "\t", n = "\n"}

--- One message, ready to send.
function ssh.encode(...)
    local parts = {}
    for i = 1, select("#", ...) do
        parts[i] = (tostring((select(i, ...))):gsub("[\\\t\n]", ESC))
    end
    return concat(parts, "\t") .. "\n"
end

--- Takes what arrives and gives back whole messages, as lists of fields.
function ssh.reader()
    local buffer = ""
    local reader = {}
    function reader.feed(data)
        if data then
            buffer = buffer .. data
        end
    end
    --- The next whole message, or nil.
    function reader.next()
        local line, rest = buffer:match("^([^\n]*)\n(.*)$")
        if not line then
            return nil
        end
        buffer = rest
        local fields = {}
        for field in (line .. "\t"):gmatch("([^\t]*)\t") do
            insert(fields, (field:gsub("\\(.)", UNESC)))
        end
        return fields
    end
    return reader
end

--- A value of an event, as text that says its type.
function ssh.packValue(v)
    local t = type(v)
    if t == "number" then
        return "n" .. tostring(v)
    elseif t == "string" then
        return "s" .. v
    elseif t == "boolean" then
        return v and "b1" or "b0"
    end
    return "x"
end

--- The value back from ssh.packValue.
function ssh.unpackValue(text)
    local kind, rest = text:sub(1, 1), text:sub(2)
    if kind == "n" then
        return tonumber(rest)
    elseif kind == "s" then
        return rest
    elseif kind == "b" then
        return rest == "1"
    end
    return nil
end

-- Screen events ssh passes on. Mouse moves and clicks are left out: their
-- positions are pixels on a screen the other computer doesn't have.
ssh.EVENTS = {OnKeyDown = true, OnKeyChar = true, OnKeyUp = true, OnMouseWheel = true}

return ssh
