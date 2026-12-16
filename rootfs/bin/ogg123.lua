-- bin/ogg123.lua
-- ogg123 [-k SECONDS] [-d DEVICE] FILE   plays an Ogg file on a Speaker Pole,
-- like ogg123 from vorbis-tools.
--
-- The speaker can only play files in the game's Computers/Sounds folder,
-- which is /usr/share/sounds here. A bare name like "alarm" means
-- /usr/share/sounds/alarm.ogg.
--
-- The speaker plays on its own, so ogg123 returns straight away (Linux's
-- waits until the file ends). Stop it with ogg123 --stop.
local command = require("command")
local sound = require("sound")

local ogg123 = command("ogg123", "Play an Ogg Vorbis file on a Speaker Pole.",
    "FILE must be in " .. sound.DIR .. " (the game's Computers/Sounds folder). A name without a folder, like " ..
    "'alarm', means " .. sound.DIR .. "/alarm.ogg.")
ogg123:argument("file", "The .ogg file to play."):args("?")
ogg123:option("-k --skip", "Skip the first SECONDS of the file."):argname("<seconds>"):convert(tonumber)
ogg123:option("-d --device", "The speaker to play on, like snd0 (the first one by default)."):argname("<device>")
ogg123:flag("-q --quiet", "Don't print anything.")
ogg123:flag("--stop", "Stop what the speaker is playing (Lua-OS only).")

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

function ogg123.run(opts, shell)
    local card = sound:getCard(opts.device)
    if not card then
        shell.print("ogg123: " .. (opts.device and "no speaker named " .. opts.device or "no speaker found"))
        return command.FAILURE
    end

    if opts.stop then
        sound:stop(card)
        return
    end
    if not opts.file then
        shell.print("ogg123: no file given")
        shell.print("Try 'ogg123 --help' for more information.")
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
        shell.print("ogg123: " .. opts.file .. ": " .. err)
        return command.FAILURE
    end

    sound:play(card, name, opts.skip or 0)
    if not opts.quiet then
        shell.print("Audio Device:   " .. card.dev.label .. " (" .. card.dev.name .. ")")
        shell.print("")
        shell.print("Playing: " .. path)
    end
end

return ogg123
