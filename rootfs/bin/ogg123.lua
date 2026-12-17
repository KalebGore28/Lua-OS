-- bin/ogg123.lua
-- ogg123 [-k SECONDS] [-d DEVICE] FILE   plays an Ogg file on a Speaker Pole,
-- like ogg123 from vorbis-tools.
--
-- The speaker can only play files in the game's Computers/Sounds folder,
-- which is /usr/share/sounds here. A bare name like "alarm" means
-- /usr/share/sounds/alarm.ogg.
--
-- Like Linux's ogg123 it waits until the file ends; Ctrl+C stops it. With
-- -b it returns straight away and the sound keeps playing (stop it with
-- ogg123 --stop). ogg123 -l lists the sounds there are.
local command = require("command")
local sound = require("sound")

local ogg123 = command("ogg123", "Play an Ogg Vorbis file on a Speaker Pole.",
    "FILE must be in " .. sound.DIR .. " (the game's Computers/Sounds folder). A name without a folder, like " ..
    "'alarm', means " .. sound.DIR .. "/alarm.ogg.")
ogg123:argument("file", "The .ogg file to play."):args("?")
ogg123:option("-k --skip", "Skip the first SECONDS of the file."):argname("<seconds>"):convert(tonumber)
ogg123:option("-d --device", "The speaker to play on, like snd0 (the first one by default)."):argname("<device>")
ogg123:flag("-q --quiet", "Don't print anything.")
ogg123:flag("-b --background", "Return straight away and let the sound play (Lua-OS only).")
ogg123:flag("--stop", "Stop what the speaker is playing (Lua-OS only).")
ogg123:flag("-l --list", "List the sounds in " .. sound.DIR .. " (Lua-OS only).")

-- How long to wait for the speaker to say it started. A file the game can't
-- find never starts.
local START_TIMEOUT = 3

--- The speaker's name for a file: its path under sound.DIR, without .ogg.
local function soundName(path)
    local prefix = sound.DIR .. "/"
    if path:sub(1, #prefix) ~= prefix then
        return nil, "the speaker can only play files in " .. sound.DIR
    end
    if not path:lower():match("%.ogg$") then
        return nil, "not an .ogg file (the speaker plays Ogg Vorbis only)"
    end
    if not filesystem.isFile(path) then
        return nil, "No such file or directory"
    end
    return path:sub(#prefix + 1):gsub("%.[oO][gG][gG]$", "")
end

--- The sounds under sound.DIR, as names to play ("alarm", "music/song").
local function listSounds()
    local names = {}
    local function walk(dir, prefix)
        local ok, children = pcall(filesystem.children, dir)
        for _, child in ipairs(ok and children or {}) do
            local path = dir .. "/" .. child
            if filesystem.isDir(path) then
                walk(path, prefix .. child .. "/")
            elseif child:lower():match("%.ogg$") then
                names[#names + 1] = prefix .. child:gsub("%.[oO][gG][gG]$", "")
            end
        end
    end
    walk(sound.DIR, "")
    table.sort(names)
    return names
end

function ogg123.run(opts, shell)
    if opts.list then
        for _, name in ipairs(listSounds()) do
            shell.print(name)
        end
        return
    end
    local card = sound:getCard(opts.device)
    if not card then
        shell.eprint("ogg123: " .. (opts.device and "no speaker named " .. opts.device or "no speaker found"))
        return command.FAILURE
    end

    if opts.stop then
        sound:stop(card)
        return
    end
    if not opts.file then
        shell.eprint("ogg123: no file given")
        shell.eprint("Try 'ogg123 -l' for the sounds there are, or 'ogg123 --help'.")
        return command.USAGE
    end

    -- A bare name that isn't a file here means one in sound.DIR.
    local path = shell.resolve(opts.file)
    if not opts.file:find("/") and not filesystem.isFile(path) then
        local name = opts.file:lower():match("%.ogg$") and opts.file or opts.file .. ".ogg"
        path = sound.DIR .. "/" .. name
    end
    local name, err = soundName(path)
    if not name then
        shell.eprint("ogg123: " .. opts.file .. ": " .. err)
        return command.FAILURE
    end

    sound:play(card, name, opts.skip or 0)
    if not opts.quiet then
        shell.print("Audio Device:   " .. card.dev.label .. " (" .. card.dev.name .. ")")
        shell.print("")
        shell.print("Playing: " .. path)
    end
    if opts.background then
        return
    end

    -- Wait until the speaker says the sound finished (lib/sound.lua).
    local since = computer.millis()
    while card.playing == name do
        if not shell.tick() then
            sound:stop(card)
            return command.INTERRUPTED
        end
        if not card.started and computer.millis() - since > START_TIMEOUT * 1000 then
            sound:stop(card)
            shell.eprint("ogg123: the speaker didn't start playing " .. name ..
                ". Is the file in the game's Computers/Sounds folder?")
            return command.FAILURE
        end
    end
    if not opts.quiet then
        shell.print("Done.")
    end
end

return ogg123
