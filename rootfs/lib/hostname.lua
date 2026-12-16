-- lib/hostname.lua
-- The computer's host name, read once at boot like Linux does:
--
--   1. /etc/hostname, if there is one;
--   2. else the nick of the computer case, set in-game. Computers that share
--      one drive (like two drives linked to the same folder) get their own
--      names this way;
--   3. else "lua-os-" and the start of the computer's ID, so two unnamed
--      computers still differ.
--
-- Other characters than letters, digits and "-" become "-".
local hostname = {}

--- True if `name` can be a host name: letters, digits and "-", 1 to 63
--- characters, not starting or ending with "-".
function hostname.valid(name)
    return type(name) == "string" and #name <= 63 and name:match("^[%w][%w%-]*$") ~= nil and
               name:sub(-1) ~= "-"
end

--- A host name made from any text, or nil if nothing is left.
function hostname.clean(text)
    local name = text:gsub("[^%w%-]+", "-"):sub(1, 63):gsub("^%-+", ""):gsub("%-+$", "")
    if hostname.valid(name) then
        return name
    end
    return nil
end

local function readFirstWord(path)
    if not filesystem.isFile(path) then
        return nil
    end
    local ok, text = pcall(function()
        local f = filesystem.open(path, "r")
        local data = f:read(256)
        f:close()
        return data
    end)
    return ok and type(text) == "string" and text:match("^%s*(%S+)") or nil
end

local function caseValue(key)
    local ok, value = pcall(function()
        return computer.getInstance()[key]
    end)
    if ok and type(value) == "string" and value:match("%S") then
        return value
    end
    return nil
end

--- Works out the host name from /etc/hostname, the case's nick or its ID.
---@return string
function hostname.read()
    local file = readFirstWord("/etc/hostname")
    local name = file and hostname.clean(file)
    if name then
        return name
    end
    local nick = caseValue("nick")
    name = nick and hostname.clean(nick)
    if name then
        return name
    end
    local id = caseValue("id")
    return "lua-os" .. (id and "-" .. id:sub(1, 4):lower() or "")
end

return hostname
