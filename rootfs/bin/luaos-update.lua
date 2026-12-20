-- bin/luaos-update.lua
-- luaos-update [-c] [-y] [-f] [-v] [--from HOST]   updates Lua-OS from
-- another computer on the network, like pacman -Syu from a local mirror.
-- luaos-update --from github                       downloads the newest
-- release from GitHub with the Internet Card (lib/github.lua). It asks
-- before it connects, every time (-y doesn't answer that), and fetches only
-- the files that changed since this computer's build (-f: every file).
-- luaos-update --serve                              shares this computer's
-- Lua-OS, and the packages in /srv/pkg, with the network (the
-- luaos-updated service runs it; pacman installs the packages).
--
-- The newest build wins: BUILD_ID in /etc/os-release. Nothing is replaced
-- until every file has arrived and you agree. Settings in /etc are kept: a
-- changed one is saved next to yours as NAME.pacnew. A file is removed only
-- if an earlier install or update put it there and the new build dropped
-- it. Libraries already loaded stay in memory until you reboot.
-- See lib/update.lua for the protocol.
local command = require("command")
local files = require("files")
local network = require("network")
local pkg = require("pkg")
local release = require("release")
local socket = require("socket")
local update = require("update")
local github = require("github")

local TIMEOUT_SECONDS = update.TIMEOUT_SECONDS

local cmd = command("luaos-update", "Update Lua-OS from another computer on the network, or from GitHub.",
    "Computers share their Lua-OS when the luaos-updated service runs on them " ..
    "(systemctl enable --now luaos-updated). The highest BUILD_ID in /etc/os-release wins. " ..
    "--from github downloads the newest release from GitHub with the Internet Card; it always asks first, " ..
    "and once this computer has it, it can share it with the network.")
cmd:flag("-c --check", "Only list the computers that share updates, and their builds.")
cmd:flag("-y --yes", "Don't ask before applying the update (GitHub still asks before connecting).")
cmd:flag("-f --force", "Update even if the build isn't newer, and fetch every file (repairs changed files).")
cmd:flag("-v --verbose", "Name every file as it is replaced.")
cmd:option("--from", "Update from this computer instead of the newest one found, or from github."):argname("<host>")
cmd:flag("--serve", "Share this computer's Lua-OS, and its packages in /srv/pkg, with the network (what luaos-updated runs).")

local millis = computer.millis

local function osName(info)
    return (info.NAME or "Lua-OS") .. (info.VERSION_ID and (" " .. info.VERSION_ID) or "")
end

---------------------------------------------------------------------------
-- Server

--- Queues text for a client; pump() sends it as the connection has room.
local function queue(client, text)
    client.out[#client.out + 1] = text
end

local function pump(client)
    while client.out[1] do
        local room = client.conn:writable()
        if room <= 0 then
            return
        end
        local text = client.out[1]
        local piece = text:sub(client.pos, client.pos + room - 1)
        if not client.conn:send(piece) then
            return
        end
        client.pos = client.pos + #piece
        if client.pos > #text then
            table.remove(client.out, 1)
            client.pos = 1
        end
    end
end

local function handle(client, line, shell)
    local verb, rest = line:match("^(%u+)%s*(.-)%s*$")
    if verb == "MANIFEST" then
        local info = release.read("/") or {}
        local manifest = update.manifest("/")
        client.allowed = {}
        local lines = {("MANIFEST %s %s %d"):format(tostring(info.BUILD_ID or 0), info.VERSION_ID or "-", #manifest)}
        for _, entry in ipairs(manifest) do
            client.allowed[entry.path] = true
            lines[#lines + 1] = entry.size .. " " .. entry.path
        end
        lines[#lines + 1] = "END"
        queue(client, table.concat(lines, "\n") .. "\n")
    elseif verb == "GET" then
        local data = client.allowed and client.allowed[rest] and files.read(rest)
        if not data then
            queue(client, "ERR Not a system file: " .. rest .. "\n")
            return
        end
        local encoding, payload = update.encode(data)
        queue(client, ("DATA %s %d\n"):format(encoding, #payload))
        queue(client, payload)
        client.sent = client.sent + 1
    elseif verb == "PACKAGES" then
        -- The packages in /srv/pkg (see lib/pkg.lua).
        local list = pkg.repo("/")
        local lines = {"PACKAGES " .. #list}
        for _, info in ipairs(list) do
            local depends = #info.depends > 0 and table.concat(info.depends, ",") or "-"
            lines[#lines + 1] = ("PKG %s %s %d %s %s"):format(info.name, info.version, info.size, depends, info.desc)
        end
        lines[#lines + 1] = "END"
        queue(client, table.concat(lines, "\n") .. "\n")
    elseif verb == "PKGFILES" then
        local list, err = rest:match("^[%w][%w._+-]*$") and filesystem.isFile(pkg.REPO .. "/" .. rest .. "/PKGINFO") and
                              pkg.repoFiles(rest, "/")
        if not list then
            queue(client, "ERR " .. (err or ("No package " .. rest)) .. "\n")
            return
        end
        client.packages = client.packages or {}
        client.packages[rest] = {}
        local lines = {"PKGFILES " .. #list}
        for _, entry in ipairs(list) do
            client.packages[rest][entry.path] = entry.source
            lines[#lines + 1] = entry.size .. " " .. entry.path
        end
        lines[#lines + 1] = "END"
        queue(client, table.concat(lines, "\n") .. "\n")
    elseif verb == "PKGGET" then
        local name, path = rest:match("^(%S+) (/%S+)$")
        local source = name and client.packages and client.packages[name] and client.packages[name][path]
        local data = source and files.read(source)
        if not data then
            queue(client, "ERR Not a file of that package: " .. rest .. "\n")
            return
        end
        local encoding, payload = update.encode(data)
        queue(client, ("DATA %s %d\n"):format(encoding, #payload))
        queue(client, payload)
        client.sent = client.sent + 1
    elseif verb == "BYE" then
        client.closing = true
    else
        queue(client, "ERR Unknown request\n")
    end
end

-- New computers installing with boot/netinstall.lua (an EEPROM, with no
-- TCP of its own) ask over UDP on PORT, one request and one reply each:
--   "luaos-install", "hello"                    broadcast: who shares Lua-OS?
--     -> "luaos-install", "offer", BUILD, VERSION, HOSTNAME
--   "luaos-install", "get", ID, PATH, OFFSET, MOST
--     -> "luaos-install", "data", ID, OFFSET, TOTAL, ENCODING, PIECE
--        or "luaos-install", "error", ID, MESSAGE
-- PATH "" is the manifest, in the format of a GitHub release's
-- manifest.txt (see dev/release); other paths are files in it, sent as
-- update.encode() gives them, MOST bytes at a time from OFFSET.
local INSTALL_EMPTY = {"mnt", "root", "tmp", "var", "var/log", "var/lib", "var/lib/luaos"}
local installer = {manifest = nil, at = 0, allowed = {}, payloads = {}, count = 0}

local function answerInstaller(udp, message)
    local from, kind = message.from, message[2]
    if kind == "hello" then
        local info = release.read("/") or {}
        udp:sendto(from, update.PORT, "luaos-install", "offer", tostring(info.BUILD_ID or 0), info.VERSION_ID or "-",
            network:hostname())
        return
    elseif kind ~= "get" then
        return
    end
    local id, path = tostring(message[3]), tostring(message[4] or "")
    local offset, most = math.floor(tonumber(message[5]) or 0), math.floor(tonumber(message[6]) or 4096)
    most = math.max(256, math.min(most, 16384))
    -- The manifest is made again after 30 s, so a newer build is offered.
    if not installer.manifest or millis() - installer.at > 30000 then
        local info = release.read("/") or {}
        local lines = {"LUAOS 2", "VERSION " .. (info.VERSION_ID or "-"), "BUILD " .. tostring(info.BUILD_ID or 0),
                       "COMMIT -"}
        installer.allowed, installer.payloads, installer.count = {}, {}, 0
        for _, entry in ipairs(update.manifest("/")) do
            installer.allowed[entry.path:sub(2)] = true
            lines[#lines + 1] = ("FILE %d 0 raw %s"):format(entry.size, entry.path:sub(2))
        end
        for _, dir in ipairs(INSTALL_EMPTY) do
            lines[#lines + 1] = "DIR " .. dir
        end
        installer.manifest, installer.at = table.concat(lines, "\n") .. "\n", millis()
    end
    local p = installer.payloads[path]
    if not p then
        if path == "" then
            p = {"raw", installer.manifest}
        elseif installer.allowed[path] then
            local data = files.read("/" .. path)
            p = data and {update.encode(data)}
        end
        if not p then
            udp:sendto(from, update.PORT, "luaos-install", "error", id, "not a system file: " .. path)
            return
        end
        -- Kept while the installer fetches it (a few files at once).
        if installer.count >= 8 then
            installer.payloads, installer.count = {}, 0
        end
        installer.payloads[path], installer.count = p, installer.count + 1
    end
    udp:sendto(from, update.PORT, "luaos-install", "data", id, offset, #p[2], p[1], p[2]:sub(offset + 1, offset + most))
end

local function serve(shell)
    local udp, err = socket.udp(update.PORT)
    if not udp then
        shell.eprint("luaos-update: cannot use UDP port " .. update.PORT .. ": " .. tostring(err))
        return command.FAILURE
    end
    local listener, err2 = socket.listen(update.PORT)
    if not listener then
        udp:close()
        shell.eprint("luaos-update: cannot listen on TCP port " .. update.PORT .. ": " .. tostring(err2))
        return command.FAILURE
    end
    local info = release.read("/") or {}
    shell.print("Sharing " .. osName(info) .. " (build " .. tostring(info.BUILD_ID or 0) .. ") on port " .. update.PORT)
    local clients = {}
    local function finish(client, why)
        client.conn:close()
        shell.print("Sent " .. client.sent .. " files to " .. client.name .. (why and (" (" .. why .. ")") or ""))
    end

    while true do
        -- Computers from before build 63 look for updates with a UDP
        -- "discover"; newer ones scan the network, which finds the TCP
        -- listener below.
        local message = udp:receive()
        while message do
            if message[1] == "luaos-update" and message[2] == "discover" then
                info = release.read("/") or {}
                udp:sendto(message.from, update.REPLY_PORT, "luaos-update", "offer", update.PROTOCOL,
                    tostring(info.BUILD_ID or 0), info.VERSION_ID or "-", network:hostname())
            elseif message[1] == "luaos-install" then
                answerInstaller(udp, message)
            end
            message = udp:receive()
        end
        -- Transfers.
        local conn = listener:accept()
        while conn do
            local name = network:nameOf(conn.address) or tostring(conn.address)
            clients[#clients + 1] = {conn = conn, inbuf = "", out = {}, pos = 1, sent = 0, name = name}
            shell.print("Connection from " .. name)
            conn = listener:accept()
        end
        for i = #clients, 1, -1 do
            local client = clients[i]
            local data = client.conn:receive()
            if data then
                client.inbuf = client.inbuf .. data
            end
            while true do
                local nl = client.inbuf:find("\n", 1, true)
                if not nl then
                    break
                end
                local line = client.inbuf:sub(1, nl - 1)
                client.inbuf = client.inbuf:sub(nl + 1)
                handle(client, line, shell)
            end
            pump(client)
            if client.conn.error then
                finish(client, client.conn.error)
                table.remove(clients, i)
            elseif (client.closing or client.conn:eof()) and not client.out[1] then
                finish(client)
                table.remove(clients, i)
            end
        end
        if not shell.tick() then
            for _, client in ipairs(clients) do
                client.conn:close()
            end
            listener:close()
            udp:close()
            return command.INTERRUPTED
        end
    end
end

---------------------------------------------------------------------------
-- Client

--- The newest computer on the network that shares Lua-OS (or --from
--- HOST): a source for run() (see there), or nil and the exit status.
local function lanSource(opts, shell, my_build, fail)
    local mine = release.read("/") or {}
    local source
    if opts.from then
        local address, card = network:resolve(opts.from, shell.tick)
        if not address then
            return nil, fail("cannot find " .. opts.from .. ": " .. tostring(card))
        end
        source = {address = address, host = opts.from, build = nil}
    else
        shell.print(":: Looking for updates on the network...")
        local offers, err = update.discover(shell)
        if not offers then
            return nil, fail(err)
        end
        if #offers == 0 then
            shell.print("No computer on the network shares Lua-OS updates.")
            shell.print("Start sharing on one with: systemctl enable --now luaos-updated")
            shell.print("Or download the newest release from GitHub (needs an Internet Card): luaos-update --from github")
            return nil, opts.check and command.OK or command.FAILURE
        end
        for _, offer in ipairs(offers) do
            shell.print(("   %-16s build %-4d %s"):format(offer.host, offer.build, offer.version))
        end
        source = offers[1]
        if opts.check then
            shell.print(("This computer: build %d (%s). %s"):format(my_build, mine.VERSION_ID or "-",
                source.build > my_build and ("Build " .. source.build .. " is available.") or "Up to date."))
            return nil, command.OK
        end
        if source.build <= my_build and not opts.force then
            shell.print((":: Lua-OS is up to date (build %d%s)."):format(my_build, source.build < my_build and
                (", newer than the network's " .. source.build) or ""))
            return nil, command.OK
        end
    end

    -- The list of files.
    local conn, cerr = update.connect(source.address, shell)
    if not conn then
        return nil,
            fail(cerr == "interrupted" and cerr or ("cannot connect to " .. source.host .. ": " .. tostring(cerr)))
    end
    local r = update.reader(conn, shell)
    local function abort(message)
        conn:close()
        return nil, fail(message)
    end
    conn:send("MANIFEST\n")
    local header, err = r.line()
    local build, version, count = (header or ""):match("^MANIFEST (%S+) (%S+) (%d+)$")
    if not build then
        return abort(header and ("unexpected answer: " .. header) or err)
    end
    local manifest = {}
    for _ = 1, tonumber(count) do
        local line, lerr = r.line()
        local size, path = (line or ""):match("^(%d+) (/%S+)$")
        if not path then
            return abort(line and ("bad file list line: " .. line) or lerr)
        end
        manifest[#manifest + 1] = {path = path, size = tonumber(size)}
    end
    if r.line() ~= "END" then
        return abort("the file list didn't end properly")
    end
    local closed = false
    return {
        name = source.host, build = tonumber(build) or 0, version = version, manifest = manifest, wanted = manifest,
        -- One file at a time, in order.
        fetch = function(each)
            for _, entry in ipairs(manifest) do
                conn:send("GET " .. entry.path .. "\n")
                local data, derr = update.receive(r, entry.size, entry.path)
                if not data then
                    return nil, derr
                end
                local ok, why = each(entry, data)
                if not ok then
                    return nil, why
                end
            end
            return true
        end,
        close = function()
            if not closed then
                closed = true
                pcall(conn.send, conn, "BYE\n")
                conn:close()
            end
        end
    }
end

local function run(opts, shell)
    local mine = release.read("/") or {}
    local my_build = tonumber(mine.BUILD_ID) or 0
    local tick = files.ticker(shell)
    local function fail(message)
        if message == "interrupted" then
            return command.INTERRUPTED
        end
        shell.eprint("luaos-update: " .. message)
        return command.FAILURE
    end

    -- 1. Where from: GitHub (asked first, every time), or a computer on
    -- the network. Each gives the new build's file list (manifest), which
    -- of them to fetch, and fetch(each), which calls each(entry, data) as
    -- files arrive.
    local source
    if opts.from == "github" then
        local repo = github.repo(mine)
        local yes = github.ask(shell, (":: Look for a newer Lua-OS on github.com/%s? This connects to the internet."):format(
            repo))
        if yes == nil then
            return fail("interrupted")
        elseif not yes then
            shell.print("Nothing was downloaded.")
            return command.OK
        end
        shell.print(":: Reading the newest release...")
        local rel, err = github.latest(shell, repo)
        if not rel then
            return fail(err)
        end
        if opts.check then
            shell.print(("   github.com/%s  build %-4d %s"):format(repo, rel.build, rel.version or "-"))
            shell.print(("This computer: build %d (%s). %s"):format(my_build, mine.VERSION_ID or "-",
                rel.build > my_build and ("Build " .. rel.build .. " is available.") or "Up to date."))
            return command.OK
        end
        local manifest, wanted = {}, {}
        for _, entry in ipairs(rel.files) do
            if update.isSystem(entry.path) and not update.isLocal(entry.path) then
                manifest[#manifest + 1] = entry
                -- Only what changed since this computer's build (or what
                -- differs in size: edited or missing); every file with -f.
                if opts.force or not entry.changed or entry.changed > my_build or
                    update.size(entry.path) ~= entry.size then
                    wanted[#wanted + 1] = entry
                end
            end
        end
        source = {
            name = "github.com/" .. repo, build = rel.build, version = rel.version or "-", manifest = manifest,
            wanted = wanted,
            fetch = function(each)
                return github.fetchAll(shell, repo, rel, wanted, each)
            end,
            close = function() end
        }
    else
        local found, status = lanSource(opts, shell, my_build, fail)
        if not found then
            return status
        end
        source = found
    end
    local build, version, manifest = source.build, source.version, source.manifest
    if build <= my_build and not opts.force then
        source.close()
        shell.print((":: Lua-OS is up to date (build %d; %s has build %d)."):format(my_build, source.name, build))
        return command.OK
    end
    shell.print((":: Updating from %s: build %d -> %d (%s -> %s)"):format(source.name, my_build, build,
        mine.VERSION_ID or "-", version))

    -- 3. Download; keep what differs in the cache.
    local _, stopped = files.removeTree(update.CACHE, tick)
    if stopped then
        source.close()
        return fail("interrupted")
    end
    local wanted = source.wanted
    shell.print(":: Downloading " .. #wanted .. " files...")
    local changes = {} -- {path, target, kind = "M"|"A"|"N"}
    local owners = pkg.owners("/") -- files that packages installed
    local takeovers = {} -- of those, the ones the new build ships
    local originals = {} -- settings files as the new build ships them
    local done = 0
    local function consider(entry, data)
        local current = files.read(entry.path)
        local change
        if update.isLocalSetting(entry.path) then
            current = data -- this computer's own settings: never replaced
        elseif owners[entry.path] then
            -- A package's file here, now part of the base system (the
            -- package moved into base): the base takes it over.
            takeovers[#takeovers + 1] = entry.path
        end
        if update.isConfig(entry.path) then
            -- Settings: pacman's rules (see update.configChange).
            originals[entry.path] = data
            local what = update.configChange(current, files.read(update.ORIGINALS .. entry.path), data)
            if what == "replace" or what == "add" then
                change = {path = entry.path, target = entry.path, kind = what == "add" and "A" or "M"}
            elseif what == "pacnew" and files.read(entry.path .. ".pacnew") ~= data then
                change = {path = entry.path, target = entry.path .. ".pacnew", kind = "N"}
            end
        elseif current ~= data then
            change = {path = entry.path, target = entry.path, kind = current and "M" or "A"}
        end
        if change then
            local staged = update.CACHE .. entry.path
            if not update.makeParents(staged, tick) or tick() == false then
                return nil, "interrupted"
            end
            local ok, f = pcall(filesystem.open, staged, "wb")
            if not ok or not f or not pcall(f.write, f, data) then
                return nil, "cannot write " .. staged
            end
            f:close()
            changes[#changes + 1] = change
        end
        done = done + 1
        if done % 20 == 0 then
            shell.print(("   %d/%d"):format(done, #wanted))
        end
        return true
    end
    local fetched, ferr = source.fetch(consider)
    source.close()
    if not fetched then
        return fail(ferr)
    end
    table.sort(changes, function(a, b)
        return a.target < b.target
    end)

    -- Files an earlier install or update put here that the new build dropped.
    local removals = {}
    local installed = update.readDb("/")
    if installed then
        local keep = {}
        for _, entry in ipairs(manifest) do
            keep[entry.path] = true
        end
        for path in pairs(installed) do
            if not keep[path] and not update.isLocal(path) and not update.isConfig(path) and filesystem.isFile(path) then
                removals[#removals + 1] = path
            end
        end
        table.sort(removals)
    end

    -- 4. Show and confirm.
    --- Packages whose files the new build now ships: pacman lets them go.
    local function handOver()
        if #takeovers == 0 then
            return
        end
        for _, name in ipairs(pkg.disown(takeovers, tick)) do
            shell.print(":: " .. name .. " is part of the base system now (pacman no longer lists it)")
        end
    end
    local function saveOriginals()
        for path, data in pairs(originals) do
            update.saveOriginal("/", path, data, tick)
        end
    end
    if #changes == 0 and #removals == 0 then
        saveOriginals()
        handOver()
        update.writeDb("/", manifest)
        files.removeTree(update.CACHE, tick)
        shell.print(":: Every file is already the same. Nothing to do.")
        return command.OK
    end
    local counts = {M = 0, A = 0, N = 0}
    for _, change in ipairs(changes) do
        counts[change.kind] = counts[change.kind] + 1
        shell.print(("   %s %s"):format(change.kind, change.target))
    end
    for _, path in ipairs(removals) do
        shell.print("   D " .. path)
    end
    shell.print((":: %d changed, %d new, %d removed%s"):format(counts.M, counts.A, #removals,
        counts.N > 0 and (", " .. counts.N .. (counts.N == 1 and " setting" or " settings") .. " saved as .pacnew") or ""))
    if not opts.yes then
        shell.print(":: Proceed with the update? [Y/n]")
        local answer
        while true do
            local line, eof = shell.readLine()
            if line then
                answer = line:match("^%s*(%S?)")
                break
            elseif eof or not shell.tick() then
                answer = "n"
                break
            end
        end
        if answer ~= "" and answer ~= "y" and answer ~= "Y" then
            files.removeTree(update.CACHE, tick)
            shell.print("Nothing was changed.")
            return command.OK
        end
    end

    -- 5. Apply: move each file from the cache into place.
    for _, change in ipairs(changes) do
        local staged = update.CACHE .. change.path
        if not update.makeParents(change.target, tick) then
            return fail("stopped: the update is half done; run luaos-update again")
        end
        if filesystem.exists(change.target) then
            if tick() == false then
                return fail("stopped: the update is half done; run luaos-update again")
            end
            pcall(filesystem.remove, change.target, false)
        end
        if tick() == false then
            return fail("stopped: the update is half done; run luaos-update again")
        end
        local ok, moved = pcall(filesystem.move, staged, change.target)
        if not (ok and moved ~= false and filesystem.isFile(change.target)) then
            if not files.copyFile(staged, change.target) then
                return fail("could not replace " .. change.target .. "; run luaos-update again")
            end
        end
        if opts.verbose then
            shell.print(({M = "replaced ", A = "added ", N = "saved "})[change.kind] .. change.target)
        end
    end
    for _, path in ipairs(removals) do
        if tick() == false then
            return fail("stopped: the update is half done; run luaos-update again")
        end
        pcall(filesystem.remove, path, false)
        if opts.verbose then
            shell.print("removed " .. path)
        end
    end
    saveOriginals()
    handOver()
    update.writeDb("/", manifest)
    files.removeTree(update.CACHE, tick)
    shell.print((":: Updated to build %d (%s). Run reboot to finish."):format(build, version))
    if counts.N > 0 then
        shell.print("   Compare the .pacnew files with yours and merge what you want.")
    end
end

function cmd.run(opts, shell)
    if opts.serve then
        return serve(shell)
    end
    return run(opts, shell)
end

return cmd
