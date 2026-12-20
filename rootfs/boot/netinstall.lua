-- Lua-OS network installer. Paste this into a new computer's EEPROM; the
-- computer needs a GPU with a Screen Driver, a drive, and a Network Card
-- (to install from a Lua-OS computer running luaos-updated) or an Internet
-- Card (to install from GitHub). It asks where from. Then it copies Lua-OS
-- onto the drive (the first one, if there are several), puts Lua-OS's
-- bootloader (boot/eeprom.lua) into the EEPROM and restarts.
local REPO = "KalebGore28/Lua-OS"
local PORT = 873 -- luaos-updated answers installers here (see bin/luaos-update.lua)
local CHUNK = 8192 -- bytes in one network message
local SYSTEM = {bin = true, boot = true, etc = true, lib = true, usr = true}

local function pci(name)
    return classes[name] and computer.getPCIDevices(classes[name])[1]
end
local gpu, screen = pci("FINComputerGPU"), pci("FINComputerScreen")
local inet, net = pci("FINInternetCard"), pci("NetworkCard")
if not (gpu and screen) then
    computer.panic("The installer needs a GPU and a Screen Driver")
end
gpu:bindScreen(screen)
event.ignoreAll()
event.clear()
event.listen(gpu)

-- The screen: the last 24 lines of `lines`, white on black.
local lines, t2, buffer = {}, tostring(gpu):find("T2") ~= nil, nil
if not t2 then
    buffer = gpu:getBuffer()
    buffer:setSize(80, 25)
end
local function show()
    local top = math.max(1, #lines - 23)
    if t2 then
        gpu:drawRect({x = 0, y = 0}, {x = 4000, y = 4000}, {r = 0, g = 0, b = 0, a = 1}, "", 0)
        for i = top, #lines do
            gpu:drawText({x = 10, y = (i - top) * 26 + 5}, lines[i], 16, {r = 1, g = 1, b = 1, a = 1}, true)
        end
    else
        buffer:fill(0, 0, 80, 25, " ", {1, 1, 1, 1}, {0, 0, 0, 1})
        for i = top, #lines do
            buffer:setText(0, i - top, lines[i], {1, 1, 1, 1}, {0, 0, 0, 1})
        end
        gpu:setBuffer(buffer)
    end
    gpu:flush()
end
local function say(text)
    lines[#lines + 1] = text
    show()
end

-- Every wait goes through pull(), which hands replies from Lua-OS
-- computers to the request they answer (or to `offers`).
local offers, waiting = {}, {}
local function pull(timeout)
    -- FIN's pull refuses a nil timeout: no argument means wait for ever.
    local e = timeout and {event.pull(timeout)} or {event.pull()}
    -- "NetworkMessage", card, from, port, "luaos-install", kind, ...
    if e[1] == "NetworkMessage" and e[5] == "luaos-install" then
        if e[6] == "offer" then
            offers[#offers + 1] = {address = e[3], build = tonumber(e[7]) or 0, version = e[8], name = e[9]}
        elseif waiting[e[7]] then
            waiting[e[7]].reply = e
        end
    end
    return e
end

-- FicsIt-Networks can crash the game when a drive changes too fast: one
-- change (a file or a folder) every 50 ms.
local last = 0
local function pace()
    while computer.millis() - last < 50 do
        pull(0.01)
    end
    last = computer.millis()
end

--- GitHub: plain files come from the commit, the others from the release
--- as hex. start(file) begins a download; body(req) is nil until it ends,
--- then the data and its encoding.
local github = {}
function github.start(f)
    local url = "https://github.com/" .. REPO .. "/releases/latest/download/manifest.txt"
    if f.how == "hex" then
        url = github.assets .. f.path:gsub("/", ".") .. ".hex"
    elseif f.how == "release" then
        url = github.assets .. f.path:match("[^/]+$")
    elseif f.path ~= "" then
        url = "https://raw.githubusercontent.com/" .. REPO .. "/" .. github.commit .. "/rootfs/" .. f.path
    end
    return {url = url, future = inet:request(url, "GET", ""), at = computer.millis(), how = f.how}
end
function github.body(req)
    if not req.future:poll() then
        if computer.millis() - req.at > 30000 then
            error(req.url .. ": no answer in 30 s", 0)
        end
        return nil
    end
    local code, data = req.future:get()
    if code ~= 200 then
        error(req.url .. ": HTTP " .. tostring(code), 0)
    end
    return data, req.how
end

--- A Lua-OS computer on the network: each file comes CHUNK bytes at a time,
--- each piece asked for again if no answer comes in 3 s.
local lan, ids = {}, 0
local function ask(req)
    net:send(lan.address, PORT, "luaos-install", "get", req.id, req.path, #req.data, CHUNK)
    req.at = computer.millis()
end
function lan.start(f)
    ids = ids + 1
    local req = {id = tostring(ids), path = f.path, data = "", tries = 0}
    waiting[req.id] = req
    ask(req)
    return req
end
function lan.body(req)
    local r = req.reply
    req.reply = nil
    if r and r[6] == "error" then
        error(lan.name .. ": " .. tostring(r[8]), 0)
    elseif r and tonumber(r[8]) == #req.data then
        req.data, req.tries = req.data .. r[11], 0
        if #req.data >= tonumber(r[9]) then
            waiting[req.id] = nil
            return req.data, r[10]
        end
        ask(req)
    elseif computer.millis() - req.at > 3000 then
        req.tries = req.tries + 1
        if req.tries > 5 then
            error(lan.name .. " stopped answering (" .. req.path .. ")", 0)
        end
        ask(req)
    end
    return nil
end

local function install()
    filesystem.initFileSystem("/dev")
    local drives = {}
    for _, d in ipairs(filesystem.children("/dev")) do
        if d ~= "serial" then
            drives[#drives + 1] = d
        end
    end
    table.sort(drives)
    local drive = drives[1] or error("this computer has no drive", 0)

    say("Lua-OS network installer")
    say("")
    -- Who shares Lua-OS on this network? The newest build is offered.
    if net then
        net:open(PORT)
        event.listen(net)
        net:broadcast(PORT, "luaos-install", "hello")
        local deadline = computer.millis() + 1000
        while computer.millis() < deadline do
            pull(0.1)
        end
        table.sort(offers, function(a, b)
            return a.build > b.build
        end)
    end
    local keys = {}
    say("Install Lua-OS on drive " .. drive .. (#drives > 1 and (" (the first of " .. #drives .. ")") or "") .. "?")
    if offers[1] then
        local o = offers[1]
        lan.address, lan.name = o.address, o.name
        say(("  1  from %s on this network (Lua-OS %s, build %d)"):format(o.name, o.version, o.build))
        keys["1"] = lan
    elseif net then
        say("     (no computer on this network shares Lua-OS: luaos-updated isn't running on one)")
    end
    if inet then
        say("  2  from github.com/" .. REPO .. " (connects to the internet)")
        keys["2"] = github
    end
    if not (keys["1"] or keys["2"]) then
        error("nothing to install from: this computer needs a Network Card or an Internet Card", 0)
    end
    say("Press its number; any other key installs nothing.")
    local e
    repeat
        e = pull()
    until e[1] == "OnKeyChar"
    local source = keys[e[3]]
    if not source then
        say("Nothing was installed. Restart the computer to be asked again.")
        return
    end
    filesystem.mount("/dev/" .. drive, "/")

    say("Reading the manifest...")
    local req, text = source.start({path = ""}), nil
    repeat
        pull(0.05)
        text = source.body(req)
    until text
    local build = text:match("\nBUILD (%d+)")
    github.commit = text:match("\nCOMMIT (%x+)")
    github.assets = "https://github.com/" .. REPO .. "/releases/download/build-" .. tostring(build) .. "/"
    local files = {}
    for size, how, path in text:gmatch("\nFILE (%d+) %d+ (%a+) (%S+)") do
        if SYSTEM[path:match("^[^/]+")] then
            files[#files + 1] = {path = path, size = tonumber(size), how = how}
        end
    end
    local HEX = {}
    for i = 0, 255 do
        HEX[("%02x"):format(i)] = string.char(i)
    end

    local function makeDir(dir)
        if not filesystem.isDir(dir) then
            pace()
            filesystem.createDir(dir, true)
        end
    end
    for dir in text:gmatch("\nDIR (%S+)") do
        makeDir("/" .. dir)
    end

    -- Four files at once; each is written as it arrives.
    say("")
    local active, nextOne, written, bootloader = {}, 1, 0, nil
    while written < #files do
        while #active < 4 and nextOne <= #files do
            local r = source.start(files[nextOne])
            r.file, active[#active + 1], nextOne = files[nextOne], r, nextOne + 1
        end
        for i = #active, 1, -1 do
            local f = active[i].file
            local data, encoding = source.body(active[i])
            if data then
                table.remove(active, i)
                if encoding == "hex" then
                    data = data:gsub("%x%x", HEX)
                end
                if #data ~= f.size then
                    error(f.path .. " arrived damaged", 0)
                end
                makeDir("/" .. (f.path:match("^(.*)/") or ""))
                pace()
                local file = filesystem.open("/" .. f.path, "wb")
                file:write(data)
                file:close()
                if f.path == "boot/eeprom.lua" then
                    bootloader = data
                end
                written = written + 1
                lines[#lines] = ("Lua-OS build %s: %d of %d files"):format(build, written, #files)
                if written % 10 == 0 or written == #files then
                    show()
                end
            end
        end
        pull(0.02)
    end

    bootloader = bootloader or error("there is no boot/eeprom.lua to install", 0)
    if #drives > 1 then
        bootloader = bootloader:gsub("local BOOT_DRIVE = nil", 'local BOOT_DRIVE = "' .. drive .. '"')
    end
    -- FIN writes the EEPROM later, in the game's own time: restarting before
    -- it has would run this installer again.
    computer.setEEPROM(bootloader)
    local deadline = computer.millis() + 10000
    while computer.getEEPROM() ~= bootloader do
        if computer.millis() > deadline then
            error("the EEPROM didn't take the bootloader", 0)
        end
        pull(0.1)
    end
    say("Installed. Starting Lua-OS...")
    return true
end

local ok, err = pcall(install)
if ok and err then
    computer.reset()
elseif not ok then
    say("Error: " .. tostring(err))
    say("Restart the computer to try again.")
end
while true do
    event.pull(60)
end
