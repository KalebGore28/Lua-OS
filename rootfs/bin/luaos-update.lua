-- bin/luaos-update.lua
-- luaos-update [-c] [-y] [-f] [-v] [--from HOST]   updates Lua-OS from
-- another computer on the network, like pacman -Syu from a local mirror.
-- luaos-update --serve                              shares this computer's
-- Lua-OS with the network (the luaos-updated service runs it).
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
local release = require("release")
local socket = require("socket")
local update = require("update")

local DISCOVER_SECONDS = 2
local TIMEOUT_SECONDS = 15

local cmd = command("luaos-update", "Update Lua-OS from another computer on the network.",
    "Computers share their Lua-OS when the luaos-updated service runs on them " ..
    "(systemctl enable --now luaos-updated). The highest BUILD_ID in /etc/os-release wins.")
cmd:flag("-c --check", "Only list the computers that share updates, and their builds.")
cmd:flag("-y --yes", "Don't ask before applying the update.")
cmd:flag("-f --force", "Update even if the other computer's build isn't newer (repairs changed files).")
cmd:flag("-v --verbose", "Name every file as it is replaced.")
cmd:option("--from", "Update from this computer instead of the newest one found."):argname("<host>")
cmd:flag("--serve", "Share this computer's Lua-OS with the network (what luaos-updated runs).")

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
    elseif verb == "BYE" then
        client.closing = true
    else
        queue(client, "ERR Unknown request\n")
    end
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
        -- Discovery: answer who asks.
        local message = udp:receive()
        while message do
            if message[1] == "luaos-update" and message[2] == "discover" then
                info = release.read("/") or {}
                udp:sendto(message.from, update.REPLY_PORT, "luaos-update", "offer", update.PROTOCOL,
                    tostring(info.BUILD_ID or 0), info.VERSION_ID or "-", network:hostname())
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

--- Reads lines and exact byte counts from a connection, waiting with
--- shell.tick(). On failure: nil and why ("interrupted" for Ctrl+C).
local function reader(conn, shell)
    local buf = ""
    local r = {}
    local function fill()
        local deadline = millis() + TIMEOUT_SECONDS * 1000
        while true do
            local data = conn:receive()
            if data then
                buf = buf .. data
                return true
            end
            if conn.error then
                return false, conn.error
            elseif conn:eof() then
                return false, "the other computer closed the connection"
            elseif not shell.tick() then
                return false, "interrupted"
            elseif millis() > deadline then
                return false, "timed out"
            end
        end
    end
    function r.line()
        while true do
            local nl = buf:find("\n", 1, true)
            if nl then
                local line = buf:sub(1, nl - 1)
                buf = buf:sub(nl + 1)
                return line
            end
            local ok, err = fill()
            if not ok then
                return nil, err
            end
        end
    end
    function r.bytes(n)
        while #buf < n do
            local ok, err = fill()
            if not ok then
                return nil, err
            end
        end
        local data = buf:sub(1, n)
        buf = buf:sub(n + 1)
        return data
    end
    return r
end

--- Asks the network who shares updates. A list of offers:
--- {address, build, version, host}, highest build first.
local function discover(shell)
    local udp, err = socket.udp(update.REPLY_PORT)
    if not udp then
        return nil, "cannot use UDP port " .. update.REPLY_PORT .. ": " .. tostring(err)
    end
    local ok, send_err = udp:sendto(nil, update.PORT, "luaos-update", "discover")
    if not ok then
        udp:close()
        return nil, send_err
    end
    local offers, seen = {}, {}
    local deadline = millis() + DISCOVER_SECONDS * 1000
    while millis() < deadline do
        local message = udp:receive()
        while message do
            if message[1] == "luaos-update" and message[2] == "offer" and not seen[message.from] then
                seen[message.from] = true
                offers[#offers + 1] = {
                    address = message.from,
                    protocol = tonumber(message[3]),
                    build = tonumber(message[4]) or 0,
                    version = tostring(message[5]),
                    host = tostring(message[6])
                }
            end
            message = udp:receive()
        end
        if not shell.tick() then
            udp:close()
            return nil, "interrupted"
        end
    end
    udp:close()
    table.sort(offers, function(a, b)
        return a.build > b.build
    end)
    return offers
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

    -- 1. Find a computer to update from.
    local source
    if opts.from then
        local address, card = network:resolve(opts.from, shell.tick)
        if not address then
            return fail("cannot find " .. opts.from .. ": " .. tostring(card))
        end
        source = {address = address, host = opts.from, build = nil}
    else
        shell.print(":: Looking for updates on the network...")
        local offers, err = discover(shell)
        if not offers then
            return fail(err)
        end
        if #offers == 0 then
            shell.print("No computer on the network shares Lua-OS updates.")
            shell.print("Start sharing on one with: systemctl enable --now luaos-updated")
            return opts.check and command.OK or command.FAILURE
        end
        for _, offer in ipairs(offers) do
            shell.print(("   %-16s build %-4d %s"):format(offer.host, offer.build, offer.version))
        end
        source = offers[1]
        if opts.check then
            shell.print(("This computer: build %d (%s). %s"):format(my_build, mine.VERSION_ID or "-",
                source.build > my_build and ("Build " .. source.build .. " is available.") or "Up to date."))
            return command.OK
        end
        if source.protocol ~= update.PROTOCOL then
            return fail(source.host .. " uses a different update protocol (" .. tostring(source.protocol) .. ")")
        end
        if source.build <= my_build and not opts.force then
            shell.print((":: Lua-OS is up to date (build %d%s)."):format(my_build, source.build < my_build and
                (", newer than the network's " .. source.build) or ""))
            return command.OK
        end
    end

    -- 2. The list of files.
    local conn, cerr = socket.connect(source.address, update.PORT)
    if not conn then
        return fail("cannot connect to " .. source.host .. ": " .. tostring(cerr))
    end
    local deadline = millis() + TIMEOUT_SECONDS * 1000
    while conn:connecting() do
        if not shell.tick() then
            conn:close()
            return command.INTERRUPTED
        end
        if millis() > deadline then
            conn:close()
            return fail("connecting to " .. source.host .. " timed out")
        end
    end
    if conn.error then
        return fail("cannot connect to " .. source.host .. ": " .. conn.error)
    end
    local r = reader(conn, shell)
    local function abort(message)
        conn:close()
        return fail(message)
    end
    conn:send("MANIFEST\n")
    local header, err = r.line()
    local build, version, count = (header or ""):match("^MANIFEST (%S+) (%S+) (%d+)$")
    if not build then
        return abort(header and ("unexpected answer: " .. header) or err)
    end
    build = tonumber(build) or 0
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
    if build <= my_build and not opts.force then
        conn:send("BYE\n")
        conn:close()
        shell.print((":: Lua-OS is up to date (build %d; %s has build %d)."):format(my_build, source.host, build))
        return command.OK
    end
    shell.print((":: Updating from %s: build %d -> %d (%s -> %s)"):format(source.host, my_build, build,
        mine.VERSION_ID or "-", version))

    -- 3. Download everything; keep what differs in the cache.
    local _, stopped = files.removeTree(update.CACHE, tick)
    if stopped then
        return abort("interrupted")
    end
    shell.print(":: Downloading " .. #manifest .. " files...")
    local changes = {} -- {path, target, kind = "M"|"A"|"N"}
    local originals = {} -- settings files as the new build ships them
    for i, entry in ipairs(manifest) do
        conn:send("GET " .. entry.path .. "\n")
        local line, lerr = r.line()
        local encoding, length = (line or ""):match("^DATA (%a+) (%d+)$")
        if not encoding then
            return abort(line and (entry.path .. ": " .. line) or lerr)
        end
        local payload, perr = r.bytes(tonumber(length))
        if not payload then
            return abort(perr)
        end
        local data = update.decode(encoding, payload)
        if not data or #data ~= entry.size then
            return abort(entry.path .. " arrived damaged (" .. (data and #data or "?") .. " of " .. entry.size .. " bytes)")
        end
        local current = files.read(entry.path)
        local change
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
                return abort("interrupted")
            end
            local ok, f = pcall(filesystem.open, staged, "wb")
            if not ok or not f or not pcall(f.write, f, data) then
                return abort("cannot write " .. staged)
            end
            f:close()
            changes[#changes + 1] = change
        end
        if i % 20 == 0 then
            shell.print(("   %d/%d"):format(i, #manifest))
        end
    end
    conn:send("BYE\n")
    conn:close()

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
    local function saveOriginals()
        for path, data in pairs(originals) do
            update.saveOriginal("/", path, data, tick)
        end
    end
    if #changes == 0 and #removals == 0 then
        saveOriginals()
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
