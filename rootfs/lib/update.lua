-- lib/update.lua
-- Shared by luaos-update (client and --serve) and luaos-install: which files
-- make up the system, the list of installed files, and how file contents
-- travel over the network.
--
-- How updates work (see bin/luaos-update.lua):
--   1. The client broadcasts "discover" on UDP port PORT. Every computer
--      running the luaos-updated service answers on REPLY_PORT with its
--      BUILD_ID (from /etc/os-release), version and hostname.
--   2. The client picks the highest build and connects over TCP to PORT:
--        MANIFEST            -> MANIFEST <build> <version> <count>
--                               <size> <path>   (count lines)
--                               END
--        GET <path>          -> DATA <raw|hex> <length>
--                               <length bytes>
--                               or ERR <message>
--        BYE                 (the client closes)
--   3. It downloads every file, keeps the ones that differ from its own in
--      CACHE, and only when all have arrived (and you agree) moves them into
--      place. Comparing whole files costs Lua nothing; hashing them would.
--
-- FicsIt-Networks turns Lua strings into text on the way into a network
-- message, which garbles bytes that aren't valid UTF-8. Files with anything
-- but printable ASCII travel as hex ("hex"), the rest as they are ("raw").
local files = require("files")

local update = {
    PORT = 873, -- TCP transfers and UDP discovery (rsync's port)
    REPLY_PORT = 874, -- UDP: offers come back here
    PROTOCOL = 1,
    SYSTEM = {"/bin", "/boot", "/etc", "/lib", "/usr"},
    CACHE = "/var/cache/luaos-update",
    DB = "/var/lib/luaos/files", -- the system files that were installed, one path per line
    -- The settings files as they were shipped, to tell whether you edited
    -- yours (pacman keeps the same in its package database).
    ORIGINALS = "/var/lib/luaos/original"
}

-- This computer's own settings: never sent, copied, replaced or removed.
local LOCAL = {["/etc/hostname"] = true}
local LOCAL_DIRS = {"/etc/systemd"} -- and everything in them

--- True for a path that belongs to this computer only.
function update.isLocal(path)
    if LOCAL[path] then
        return true
    end
    for _, dir in ipairs(LOCAL_DIRS) do
        if path == dir or path:sub(1, #dir + 1) == dir .. "/" then
            return true
        end
    end
    return false
end

--- True for a settings file: /etc, except /etc/os-release (which says
--- which build this is). See update.configChange.
function update.isConfig(path)
    return path:sub(1, 5) == "/etc/" and path ~= "/etc/os-release"
end

--- What to do with a settings file, like pacman:
---   "keep"     yours is the same as the new one, or the new build didn't
---              change it (you may have edited yours: it stays)
---   "replace"  you never edited yours: the new one replaces it
---   "add"      you have none
---   "pacnew"   you edited yours and the new build changed it too: the new
---              one is saved next to yours as PATH.pacnew
---@param current string|nil yours
---@param original string|nil as it was shipped (nil if unknown)
---@param new string the new build's
function update.configChange(current, original, new)
    if current == new then
        return "keep"
    elseif current == nil then
        return "add"
    elseif original ~= nil and current == original then
        return "replace"
    elseif original ~= nil and new == original then
        return "keep"
    end
    return "pacnew"
end

--- Saves `data` as the shipped original of settings file `path` under `root`.
function update.saveOriginal(root, path, data, tick)
    local target = (root or "/"):gsub("/+$", "") .. update.ORIGINALS .. path
    if files.read(target) == data then
        return true
    end
    if not update.makeParents(target, tick) or (tick and tick() == false) then
        return false
    end
    local ok, f = pcall(filesystem.open, target, "wb")
    if not ok or not f then
        return false
    end
    local wrote = pcall(f.write, f, data)
    f:close()
    return wrote
end

--- The size of a file in bytes, or nil.
function update.size(path)
    local ok, f = pcall(filesystem.open, path, "rb")
    if not ok or not f then
        return nil
    end
    local ok2, size = pcall(f.seek, f, "end", 0)
    pcall(f.close, f)
    return ok2 and tonumber(size) or nil
end

--- The system files under `root` ("/" or a drive's mount point):
--- a sorted list of {path = "/bin/ls.lua", size = 1234}.
function update.manifest(root)
    root = (root or "/"):gsub("/+$", "")
    local list = {}
    local function walk(dir)
        for _, name in ipairs(files.list(root .. dir)) do
            local path = dir .. "/" .. name
            if filesystem.isDir(root .. path) then
                walk(path)
            elseif not update.isLocal(path) and not name:match("^%.") then
                list[#list + 1] = {path = path, size = update.size(root .. path) or 0}
            end
        end
    end
    for _, dir in ipairs(update.SYSTEM) do
        walk(dir)
    end
    table.sort(list, function(a, b)
        return a.path < b.path
    end)
    return list
end

--- The installed-file list under `root`, as a set of paths, or nil if
--- there is none (a system that was never installed or updated).
function update.readDb(root)
    local text = files.read((root or "/"):gsub("/+$", "") .. update.DB)
    if not text then
        return nil
    end
    local set = {}
    for path in text:gmatch("[^\n]+") do
        set[path] = true
    end
    return set
end

--- Writes the installed-file list under `root` from a manifest.
function update.writeDb(root, manifest)
    root = (root or "/"):gsub("/+$", "")
    local dir = ""
    for part in (root .. update.DB):match("^(.*)/[^/]+$"):gmatch("[^/]+") do
        dir = dir .. "/" .. part
        if not filesystem.isDir(dir) then
            files.mkdir(dir)
        end
    end
    local lines = {}
    for i, entry in ipairs(manifest) do
        lines[i] = entry.path
    end
    local ok, f = pcall(filesystem.open, root .. update.DB, "wb")
    if not ok or not f then
        return false
    end
    f:write(table.concat(lines, "\n") .. "\n")
    f:close()
    return true
end

-- Hex: gsub with a table runs natively, so this is quick even in game.
local TO_HEX, FROM_HEX = {}, {}
for i = 0, 255 do
    local c, h = string.char(i), ("%02x"):format(i)
    TO_HEX[c], FROM_HEX[h] = h, c
end

--- How to send a file's contents: "raw" for printable text, else "hex".
---@return string encoding, string payload
function update.encode(data)
    if data:find("[^\t\n\r\32-\126]") then
        return "hex", (data:gsub(".", TO_HEX))
    end
    return "raw", data
end

--- The file contents back from encode(), or nil if garbled.
function update.decode(encoding, payload)
    if encoding == "raw" then
        return payload
    elseif encoding == "hex" and #payload % 2 == 0 and not payload:find("[^%x]") then
        return (payload:gsub("%x%x", FROM_HEX))
    end
    return nil
end

--- Creates the folders above `path` that are missing.
function update.makeParents(path, tick)
    local dir = ""
    local parent = path:match("^(.*)/[^/]+$") or ""
    for part in parent:gmatch("[^/]+") do
        dir = dir .. "/" .. part
        if not filesystem.isDir(dir) then
            if tick and tick() == false then
                return false
            end
            if not files.mkdir(dir) then
                return false
            end
        end
    end
    return true
end

return update
