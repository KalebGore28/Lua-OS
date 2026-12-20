-- Lua-OS network installer. Paste this into a new computer's EEPROM; the
-- computer needs an Internet Card, a GPU with a Screen Driver, and a drive.
-- It asks first. Then it downloads the newest Lua-OS release from GitHub
-- onto the drive (the first one, if there are several), puts Lua-OS's
-- bootloader (boot/eeprom.lua) into the EEPROM and restarts.
local REPO = "KalebGore28/Lua-OS"
local SYSTEM = {bin = true, boot = true, etc = true, lib = true, usr = true}

local function pci(name)
    return computer.getPCIDevices(classes[name])[1]
end
local gpu, screen, card = pci("FINComputerGPU"), pci("FINComputerScreen"), pci("FINInternetCard")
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

-- FicsIt-Networks can crash the game when a drive changes too fast: one
-- change (a file or a folder) every 50 ms.
local last = 0
local function pace()
    while computer.millis() - last < 50 do
        event.pull(0.01)
    end
    last = computer.millis()
end

local function install()
    if not card then
        error("this computer has no Internet Card", 0)
    end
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
    say("Drive " .. drive .. (#drives > 1 and (" (the first of " .. #drives .. ")") or ""))
    say("Download Lua-OS from github.com/" .. REPO .. " onto it?")
    say("This connects to the internet. Press y for yes, any other key for no.")
    local e, _, char
    repeat
        e, _, char = event.pull()
    until e == "OnKeyChar"
    if char ~= "y" and char ~= "Y" then
        say("Nothing was downloaded. Restart the computer to be asked again.")
        return
    end
    filesystem.mount("/dev/" .. drive, "/")

    local function get(url)
        return {url = url, future = card:request(url, "GET", ""), at = computer.millis()}
    end
    local function body(req) -- what arrived, or nil while it's on its way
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
        return data
    end

    say("Reading the newest release...")
    local req, text = get("https://github.com/" .. REPO .. "/releases/latest/download/manifest.txt"), nil
    repeat
        event.pull(0.05)
        text = body(req)
    until text
    local build, commit = text:match("\nBUILD (%d+)"), text:match("\nCOMMIT (%x+)")
    local files = {}
    for size, how, path in text:gmatch("\nFILE (%d+) %d+ (%a+) (%S+)") do
        if SYSTEM[path:match("^[^/]+")] then
            files[#files + 1] = {path = path, size = tonumber(size), how = how}
        end
    end
    -- Plain files come from the commit; others from the release as hex.
    local assets = "https://github.com/" .. REPO .. "/releases/download/build-" .. build .. "/"
    local function url(f)
        if f.how == "hex" then
            return assets .. f.path:gsub("/", ".") .. ".hex"
        elseif f.how == "release" then
            return assets .. f.path:match("[^/]+$")
        end
        return "https://raw.githubusercontent.com/" .. REPO .. "/" .. commit .. "/rootfs/" .. f.path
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

    -- Four downloads at once; each file is written as it arrives.
    say("")
    local active, nextOne, written, bootloader = {}, 1, 0, nil
    while written < #files do
        while #active < 4 and nextOne <= #files do
            local f = files[nextOne]
            local r = get(url(f))
            r.file, active[#active + 1], nextOne = f, r, nextOne + 1
        end
        for i = #active, 1, -1 do
            local f, data = active[i].file, body(active[i])
            if data then
                table.remove(active, i)
                if f.how == "hex" then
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
        event.pull(0.02)
    end

    bootloader = bootloader or error("the release has no boot/eeprom.lua", 0)
    if #drives > 1 then
        bootloader = bootloader:gsub("local BOOT_DRIVE = nil", 'local BOOT_DRIVE = "' .. drive .. '"')
    end
    computer.setEEPROM(bootloader)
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
