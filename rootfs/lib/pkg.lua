-- lib/pkg.lua
-- Packages, like Arch's: programs that aren't part of the base system, which
-- each computer installs if it wants them (bin/pacman.lua). Drivers and the
-- commands that operate hardware always ship with the base system (as on
-- Ubuntu); packages are the tools built on top of them.
--
-- A package is a folder in /srv/pkg on a computer that shares updates (the
-- luaos-updated service): a PKGINFO file, and the package's files where they
-- go, e.g.
--   /srv/pkg/nc/PKGINFO
--   /srv/pkg/nc/bin/nc.lua          installed as /bin/nc.lua
-- PKGINFO is "key = value" lines, like Arch's .PKGINFO:
--   pkgname = nc
--   pkgver = 1.0-1                  version-release; a higher one is an upgrade
--   pkgdesc = TCP and UDP connections from the shell
--   depend = other                  one line for each package it needs
--
-- What is installed is kept in /var/lib/pacman/local/NAME/: desc (the
-- PKGINFO, plus how and when it was installed) and files (one path per
-- line). The base system (luaos-update) leaves those files alone.
local files = require("files")
local update = require("update")

local pkg = {
    REPO = "/srv/pkg", -- packages this computer shares
    DB = "/var/lib/pacman/local", -- what is installed
    CACHE = "/var/cache/pacman/pkg", -- downloads, until they are installed
    -- Where a package's files may go.
    PLACES = {"/bin", "/etc", "/lib", "/usr"}
}

local insert, concat = table.insert, table.concat

local function rootOf(root)
    return (root or "/"):gsub("/+$", "")
end

--- A package's info from PKGINFO (or desc) text: {name, version, desc,
--- depends = {...}} plus every other key, or nil and why.
function pkg.parseInfo(text)
    local info = {depends = {}}
    for line in (text or ""):gmatch("[^\n]+") do
        local key, value = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
        if key == "depend" then
            insert(info.depends, value)
        elseif key then
            info[key] = value
        end
    end
    if not info.pkgname or not info.pkgname:match("^[%w][%w._+-]*$") then
        return nil, "no valid pkgname"
    elseif not info.pkgver or not info.pkgver:match("^[%w._+-]+$") then
        return nil, "no valid pkgver"
    end
    info.name, info.version, info.desc = info.pkgname, info.pkgver, info.pkgdesc or ""
    return info
end

--- PKGINFO text for `info`, with `extra` keys (reason, installdate...).
function pkg.formatInfo(info, extra)
    local lines = {"pkgname = " .. info.name, "pkgver = " .. info.version}
    if info.desc ~= "" then
        insert(lines, "pkgdesc = " .. info.desc)
    end
    for _, dep in ipairs(info.depends) do
        insert(lines, "depend = " .. dep)
    end
    local keys = {}
    for key in pairs(extra or {}) do
        insert(keys, key)
    end
    table.sort(keys)
    for _, key in ipairs(keys) do
        insert(lines, key .. " = " .. tostring(extra[key]))
    end
    return concat(lines, "\n") .. "\n"
end

--- Compares versions like pacman's vercmp: <0 if a is older than b, 0 if
--- the same, >0 if newer. Numbers compare as numbers: 1.10 > 1.9.
function pkg.vercmp(a, b)
    local pa, pb = {}, {}
    for part in a:gmatch("%w+") do
        insert(pa, part)
    end
    for part in b:gmatch("%w+") do
        insert(pb, part)
    end
    for i = 1, math.max(#pa, #pb) do
        local x, y = pa[i], pb[i]
        if x == nil then
            return -1
        elseif y == nil then
            return 1
        end
        local nx, ny = tonumber(x), tonumber(y)
        if nx and ny then
            if nx ~= ny then
                return nx < ny and -1 or 1
            end
        elseif x ~= y then
            if nx then
                return 1 -- a number is newer than letters, as in pacman
            elseif ny then
                return -1
            end
            return x < y and -1 or 1
        end
    end
    return 0
end

--- "name-version".
function pkg.fullName(info)
    return info.name .. "-" .. info.version
end

--- "1.5 KiB".
function pkg.size(bytes)
    if bytes < 1024 then
        return bytes .. " B"
    end
    return ("%.2f KiB"):format(bytes / 1024)
end

---------------------------------------------------------------------------
-- What is installed

--- The installed packages: name -> info (with info.reason, "explicit" or
--- "dependency", and the other keys of desc).
function pkg.installed(root)
    local dir = rootOf(root) .. pkg.DB
    local list = {}
    for _, name in ipairs(files.list(dir)) do
        local info = pkg.parseInfo(files.read(dir .. "/" .. name .. "/desc"))
        if info then
            list[info.name] = info
        end
    end
    return list
end

--- The files a package installed: a sorted list of paths (empty if it
--- isn't installed).
function pkg.fileList(name, root)
    local list = {}
    for path in (files.read(rootOf(root) .. pkg.DB .. "/" .. name .. "/files") or ""):gmatch("[^\n]+") do
        insert(list, path)
    end
    return list
end

--- Every installed package's files: path -> package name.
function pkg.owners(root)
    local map = {}
    local dir = rootOf(root) .. pkg.DB
    if not filesystem.isDir(dir) then
        return map
    end
    for _, name in ipairs(files.list(dir)) do
        for _, path in ipairs(pkg.fileList(name, root)) do
            map[path] = name
        end
    end
    return map
end

--- Writes a file, making its folders. tick() paces the changes.
local function writeFile(path, data, tick)
    if not update.makeParents(path, tick) or (tick and tick() == false) then
        return false
    end
    local ok, f = pcall(filesystem.open, path, "wb")
    if not ok or not f then
        return false
    end
    local wrote = pcall(f.write, f, data)
    f:close()
    return wrote
end
pkg.writeFile = writeFile

--- Records a package as installed: its info (plus `extra`) and files.
function pkg.record(info, paths, extra, tick)
    local dir = pkg.DB .. "/" .. info.name
    table.sort(paths)
    return writeFile(dir .. "/desc", pkg.formatInfo(info, extra), tick) and
               writeFile(dir .. "/files", concat(paths, "\n") .. (#paths > 0 and "\n" or ""), tick)
end

--- Forgets an installed package (its files must be gone already).
function pkg.forget(name, tick)
    local _, stopped = files.removeTree(pkg.DB .. "/" .. name, tick)
    return not stopped
end

--- Gives files to the base system: when a new build ships a file a
--- package installed (the package moved into base), the package no longer
--- owns it. A package left with no files is forgotten. Returns the names
--- of the packages that were forgotten.
function pkg.disown(paths, tick, root)
    local taken = {}
    for _, path in ipairs(paths) do
        taken[path] = true
    end
    local gone = {}
    for name, info in pairs(pkg.installed(root)) do
        local kept, changed = {}, false
        for _, path in ipairs(pkg.fileList(name, root)) do
            if taken[path] then
                changed = true
            else
                insert(kept, path)
            end
        end
        if changed then
            if #kept == 0 then
                pkg.forget(name, tick)
                insert(gone, name)
            else
                writeFile(rootOf(root) .. pkg.DB .. "/" .. name .. "/files", concat(kept, "\n") .. "\n", tick)
            end
        end
    end
    table.sort(gone)
    return gone
end

--- A settings file as package `name` shipped it (to tell if you edited it).
function pkg.original(name, path)
    return files.read(pkg.DB .. "/" .. name .. "/original" .. path)
end

function pkg.saveOriginal(name, path, data, tick)
    return writeFile(pkg.DB .. "/" .. name .. "/original" .. path, data, tick)
end

---------------------------------------------------------------------------
-- What is shared (the luaos-updated side)

--- True if `path` is somewhere a package may put files.
function pkg.allowedPath(path)
    if path:find("/%.%.?/") or path:find("/%.%.?$") or path:find("%s") or path == "/etc/os-release" or
        update.isLocalSetting(path) then
        return false -- not .., spaces, the build's version or this computer's own settings
    end
    for _, place in ipairs(pkg.PLACES) do
        if path:sub(1, #place + 1) == place .. "/" then
            return true
        end
    end
    return false
end

--- A shared package's files: a sorted list of {path, size, source}, where
--- path is where it is installed and source where it is in /srv/pkg. Nil
--- and why for a package with a file it may not install.
function pkg.repoFiles(name, root)
    local base = rootOf(root) .. pkg.REPO .. "/" .. name
    local list = {}
    local bad
    local function walk(dir)
        for _, entry in ipairs(files.list(base .. dir)) do
            local path = dir .. "/" .. entry
            if filesystem.isDir(base .. path) then
                walk(path)
            elseif not entry:match("^%.") and path ~= "/PKGINFO" then
                if not pkg.allowedPath(path) then
                    bad = bad or path
                end
                insert(list, {path = path, size = update.size(base .. path) or 0, source = base .. path})
            end
        end
    end
    walk("")
    if bad then
        return nil, name .. ": a package can't install " .. bad
    end
    table.sort(list, function(a, b)
        return a.path < b.path
    end)
    return list
end

--- The packages this computer shares: a list of info (with info.size, the
--- installed size), sorted by name. Broken packages are left out.
function pkg.repo(root)
    local dir = rootOf(root) .. pkg.REPO
    local list = {}
    if not filesystem.isDir(dir) then
        return list
    end
    for _, name in ipairs(files.list(dir)) do
        local info = pkg.parseInfo(files.read(dir .. "/" .. name .. "/PKGINFO"))
        local list_files = info and info.name == name and pkg.repoFiles(name, root)
        if list_files then
            info.size = 0
            for _, entry in ipairs(list_files) do
                info.size = info.size + entry.size
            end
            insert(list, info)
        end
    end
    table.sort(list, function(a, b)
        return a.name < b.name
    end)
    return list
end

return pkg
