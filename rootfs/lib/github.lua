-- lib/github.lua
-- Lua-OS releases on GitHub, fetched over the Internet Card
-- (lib/internet.lua): what luaos-update --from github and pacman's github
-- repository (pacman -S github/NAME) use. A release carries the packages
-- too: the repository's rootfs/srv/pkg, as a computer would share them.
--
-- The repository is the one in /etc/os-release's HOME_URL
-- (github.com/OWNER/REPO), so a fork's computers update from the fork.
-- Its release workflow publishes every build as release build-N with a
-- manifest.txt (see dev/release for its format): the newest one is at
-- releases/latest/download/manifest.txt. A file comes from the commit
-- (raw.githubusercontent.com), or from the release as hex digits when it
-- isn't plain ASCII, so it arrives intact whatever the game's HTTP does
-- with other bytes.
--
-- Nothing here goes to the internet without asking: callers ask first
-- (github.ask), every time, whatever -y says.
local internet = require("internet")
local update = require("update")

local github = {
    PARALLEL = 4, -- requests at once
    TIMEOUT_MS = 30000, -- for one request
    DEFAULT_REPO = "KalebGore28/Lua-OS"
}

local insert = table.insert

--- "OWNER/REPO" from os-release's HOME_URL, or the default.
function github.repo(info)
    local owner, name = tostring(info and info.HOME_URL or ""):match("github%.com/([%w._-]+)/([%w._-]+)")
    if not owner then
        return github.DEFAULT_REPO
    end
    return owner .. "/" .. name:gsub("%.git$", "")
end

--- Asks a yes/no question; the answer is no unless "y" is typed. True,
--- false, or nil if interrupted.
function github.ask(shell, question)
    shell.print(question .. " [y/N]")
    while true do
        local line, eof = shell.readLine()
        if line then
            local answer = line:match("^%s*(%S?)")
            return answer == "y" or answer == "Y"
        elseif eof then
            return false
        elseif not shell.tick() then
            return nil
        end
    end
end

--- Starts a GET; the request, or nil and why.
local function start(url)
    if not internet:getCard() then
        return nil, "this computer has no Internet Card"
    end
    return internet:request(url, "GET")
end

--- What a finished request gave: the body, or nil and why.
local function result(req, url)
    if req.error then
        return nil, url .. ": " .. tostring(req.error)
    end
    if tonumber(req.code) ~= 200 then
        return nil, url .. ": HTTP " .. tostring(req.code)
    end
    return tostring(req.body or "")
end

--- Fetches one URL, waiting with shell.tick(). The body, or nil and why
--- ("interrupted" for Ctrl+C).
function github.get(shell, url)
    local req, err = start(url)
    if not req then
        return nil, err
    end
    local from = computer.millis()
    while not req:poll() do
        if not shell.tick() then
            return nil, "interrupted"
        end
        if computer.millis() - from > github.TIMEOUT_MS then
            return nil, url .. ": no answer in " .. github.TIMEOUT_MS / 1000 .. " s"
        end
    end
    return result(req, url)
end

--- Reads a manifest.txt: {version, build, commit, tag, files = {{path =
--- "/bin/ls.lua", size, changed, how}...}, dirs = {...}}, or nil and why.
function github.parse(text)
    local rel = {files = {}, dirs = {}}
    local format = text:match("^LUAOS (%d+)")
    if not format then
        return nil, "not a Lua-OS manifest"
    end
    for line in text:gmatch("[^\n]+") do
        local key, rest = line:match("^(%u+) (.*)$")
        if key == "VERSION" then
            rel.version = rest
        elseif key == "BUILD" then
            rel.build = tonumber(rest)
        elseif key == "COMMIT" then
            rel.commit = rest
        elseif key == "DIR" then
            insert(rel.dirs, "/" .. rest)
        elseif key == "FILE" then
            -- Format 2: size, the build it changed in, how, path. Format 1:
            -- size and path (fetched from the commit, every one).
            local size, changed, how, path = rest:match("^(%d+) (%d+) (%a+) (%S+)$")
            if not size then
                size, path = rest:match("^(%d+) (%S+)$")
                how = path == "etc/os-release" and "release" or "raw"
            end
            if not size then
                return nil, "bad manifest line: " .. line
            end
            insert(rel.files, {path = "/" .. path, size = tonumber(size), changed = tonumber(changed), how = how})
        end
    end
    if not (rel.build and rel.commit) then
        return nil, "the manifest has no BUILD or COMMIT"
    end
    rel.tag = "build-" .. rel.build
    return rel
end

--- The newest release of `repo`, or nil and why.
function github.latest(shell, repo)
    local text, err = github.get(shell, "https://github.com/" .. repo .. "/releases/latest/download/manifest.txt")
    if not text then
        return nil, err
    end
    return github.parse(text)
end

--- Where a file of release `rel` is.
function github.url(repo, rel, entry)
    local path = entry.path:sub(2)
    local assets = "https://github.com/" .. repo .. "/releases/download/" .. rel.tag .. "/"
    if entry.how == "hex" then
        return assets .. path:gsub("/", ".") .. ".hex"
    elseif entry.how == "release" then
        return assets .. path:match("[^/]+$")
    end
    return "https://raw.githubusercontent.com/" .. repo .. "/" .. rel.commit .. "/rootfs/" .. path
end

--- Fetches `entries` of release `rel`, PARALLEL at a time, and calls
--- each(entry, data) as each one arrives (in any order); each returns
--- true, or nil and why to stop. True, or nil and why.
function github.fetchAll(shell, repo, rel, entries, each)
    local active, nextOne = {}, 1
    while nextOne <= #entries or #active > 0 do
        while #active < github.PARALLEL and nextOne <= #entries do
            local entry = entries[nextOne]
            local url = github.url(repo, rel, entry)
            local req, err = start(url)
            if not req then
                return nil, url .. ": " .. tostring(err)
            end
            insert(active, {entry = entry, url = url, req = req, from = computer.millis()})
            nextOne = nextOne + 1
        end
        for i = #active, 1, -1 do
            local a = active[i]
            if a.req:poll() then
                table.remove(active, i)
                local body, err = result(a.req, a.url)
                if not body then
                    return nil, err
                end
                local data = a.entry.how == "hex" and update.decode("hex", body) or body
                if not data then
                    return nil, a.url .. ": not hex digits"
                end
                if #data ~= a.entry.size then
                    return nil, ("%s: %d bytes arrived, the manifest says %d"):format(a.entry.path, #data,
                        a.entry.size)
                end
                local ok, why = each(a.entry, data)
                if not ok then
                    return nil, why
                end
            elseif computer.millis() - a.from > github.TIMEOUT_MS then
                return nil, a.url .. ": no answer in " .. github.TIMEOUT_MS / 1000 .. " s"
            end
        end
        if not shell.tick() then
            return nil, "interrupted"
        end
    end
    return true
end

--- The packages in release `rel` (its /srv/pkg): a list of {info (with
--- info.size), files = {{path = where it is installed, size, entry = the
--- manifest's entry}}}, sorted by name, or nil and why. Reads each
--- PKGINFO (one request each); broken packages are left out.
function github.packages(shell, repo, rel)
    local pkg = require("pkg")
    local byName, infos = {}, {}
    for _, entry in ipairs(rel.files) do
        local name, rest = entry.path:match("^/srv/pkg/([^/]+)(/.+)$")
        if name then
            local p = byName[name] or {name = name, files = {}}
            byName[name] = p
            if rest == "/PKGINFO" then
                p.pkginfo = entry
                insert(infos, entry)
            else
                insert(p.files, {path = rest, size = entry.size, entry = entry})
            end
        end
    end
    local texts = {}
    local ok, err = github.fetchAll(shell, repo, rel, infos, function(entry, data)
        texts[entry.path] = data
        return true
    end)
    if not ok then
        return nil, err
    end
    local list = {}
    for name, p in pairs(byName) do
        local info = p.pkginfo and pkg.parseInfo(texts[p.pkginfo.path])
        local fine = info and info.name == name
        if fine then
            info.size = 0
            for _, f in ipairs(p.files) do
                fine = fine and pkg.allowedPath(f.path)
                info.size = info.size + f.size
            end
        end
        if fine then
            table.sort(p.files, function(a, b)
                return a.path < b.path
            end)
            insert(list, {info = info, files = p.files})
        end
    end
    table.sort(list, function(a, b)
        return a.info.name < b.info.name
    end)
    return list
end

return github
