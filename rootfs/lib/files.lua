-- lib/files.lua
-- Copying and moving files and folders, shared by cp, mv and the installer.
--
-- FicsIt-Networks can move a file but not copy one, so copies are read and
-- written here in chunks. Every FIN call gets all its arguments, as a
-- missing one crashes the game.
local files = {
    CHUNK = 65536
}

--- The last part of a path: "a/b/" -> "b".
function files.basename(path)
    return (path:gsub("/+$", ""):match("([^/]*)$"))
end

--- Joins a folder and a name: ("/", "a") -> "/a", ("x/", "a") -> "x/a".
function files.join(dir, name)
    return (dir:gsub("/+$", "")) .. "/" .. name
end

--- True if `path` is `dir` or somewhere inside it (both absolute).
function files.inside(path, dir)
    return path == dir or dir == "/" or path:sub(1, #dir + 1) == dir .. "/"
end

--- The names in a folder, sorted (an empty list if it can't be read).
function files.list(path)
    local ok, children = pcall(filesystem.children, path)
    if not ok or type(children) ~= "table" then
        return {}
    end
    table.sort(children)
    return children
end

--- Reads a whole file, or up to `max` bytes of it. Nil if it isn't a file
--- or can't be read. (FicsIt-Networks opens a missing file without an
--- error; the read is what fails, with "filestream not open".)
---@param path string
---@param max number|nil
---@return string|nil
function files.read(path, max)
    if not filesystem.isFile(path) then
        return nil
    end
    local ok, text = pcall(function()
        local f = filesystem.open(path, "r")
        local parts, size = {}, 0
        while not max or size < max do
            local chunk = f:read(max and math.min(4096, max - size) or 4096)
            if not chunk or chunk == "" then
                break
            end
            parts[#parts + 1] = chunk
            size = size + #chunk
        end
        f:close()
        return table.concat(parts)
    end)
    return ok and text or nil
end

--- Creates one folder. True on success.
function files.mkdir(path)
    local ok, result = pcall(filesystem.createDir, path, false)
    return ok and result ~= false
end

--- Removes a file, or a folder and everything in it. True on success.
function files.removeTree(path)
    if filesystem.isDir(path) then
        for _, child in ipairs(files.list(path)) do
            files.removeTree(files.join(path, child))
        end
    end
    local ok, result = pcall(filesystem.remove, path, false)
    return ok and result ~= false
end

--- Copies one file's bytes to `to`, replacing it if it exists.
---@return boolean ok
---@return string? why "read" or "write" when it failed
function files.copyFile(from, to)
    local ok, src = pcall(filesystem.open, from, "r")
    if not ok or not src then
        return false, "read"
    end
    local ok2, dst = pcall(filesystem.open, to, "w")
    if not ok2 or not dst then
        pcall(src.close, src)
        return false, "write"
    end
    local result, why = true, nil
    while true do
        local read_ok, chunk = pcall(src.read, src, files.CHUNK)
        if not read_ok then
            result, why = false, "read"
            break
        end
        if not chunk or chunk == "" then
            break
        end
        if not pcall(dst.write, dst, chunk) then
            result, why = false, "write"
            break
        end
    end
    pcall(src.close, src)
    pcall(dst.close, dst)
    return result, why
end

--- Copies a file or a whole folder, like cp -r.
---
--- `from_name`/`to_name` are the paths as the user wrote them, for
--- messages. `hooks` (all optional):
---   before(from_name, to_name, is_dir)  false skips this item
---   after(from_name, to_name, is_dir)   after a file is copied or a folder made
---   error(message)                      e.g. "cannot create directory 'x': ..."
---   tick()                              called between items; false stops
---@return boolean finished false if tick() stopped it
function files.copyTree(from, to, hooks, from_name, to_name)
    hooks = hooks or {}
    from_name, to_name = from_name or from, to_name or to
    local function fail(message)
        if hooks.error then
            hooks.error(message)
        end
    end

    local function copy(src, dst, src_name, dst_name)
        if hooks.tick and hooks.tick() == false then
            return false
        end
        if filesystem.isDir(src) then
            if filesystem.isFile(dst) then
                fail("cannot overwrite non-directory '" .. dst_name .. "' with directory '" .. src_name .. "'")
                return true
            end
            if hooks.before and hooks.before(src_name, dst_name, true) == false then
                return true
            end
            if not filesystem.isDir(dst) then
                if not files.mkdir(dst) then
                    fail("cannot create directory '" .. dst_name .. "': Permission denied")
                    return true
                end
                if hooks.after then
                    hooks.after(src_name, dst_name, true)
                end
            end
            for _, child in ipairs(files.list(src)) do
                if not copy(files.join(src, child), files.join(dst, child), files.join(src_name, child),
                    files.join(dst_name, child)) then
                    return false
                end
            end
            return true
        end
        if filesystem.isDir(dst) then
            fail("cannot overwrite directory '" .. dst_name .. "' with non-directory")
            return true
        end
        if hooks.before and hooks.before(src_name, dst_name, false) == false then
            return true
        end
        local ok, why = files.copyFile(src, dst)
        if ok then
            if hooks.after then
                hooks.after(src_name, dst_name, false)
            end
        elseif why == "read" then
            fail("cannot open '" .. src_name .. "' for reading: Permission denied")
        else
            fail("cannot create regular file '" .. dst_name .. "': Permission denied")
        end
        return true
    end

    return copy(from, to, from_name, to_name)
end

--- Asks a yes/no question, like rm -i. True only for an answer starting
--- with y. False on Ctrl+D or Ctrl+C.
function files.ask(shell, question)
    shell.print(question)
    while true do
        local line, eof = shell.readLine()
        if line then
            return line:match("^%s*[yY]") ~= nil
        elseif eof or not shell.tick() then
            return false
        end
    end
end

--- A tick() for copyTree: lets the screen update and Ctrl+C work during a
--- long copy, without waiting a game tick after every small file.
function files.ticker(shell)
    local last = computer.millis()
    return function()
        if computer.millis() - last < 50 then
            return true
        end
        last = computer.millis()
        return shell.tick()
    end
end

return files
