-- lib/sound.lua
-- The sound subsystem, like ALSA on Linux. The speaker_pole driver hands it
-- speakers, which are named snd0, snd1, ...
--
-- A Speaker Pole plays .ogg files from the game's SaveGames/Computers/Sounds
-- folder only, by name: "alarm" plays Sounds/alarm.ogg, "music/song" plays
-- Sounds/music/song.ogg. On this setup that folder is linked to
-- /usr/share/sounds, so sound.DIR is where Lua-OS sees those files.
--
-- self.cards: {dev, object, playing = <sound name>|nil, started = bool}
--   playing is set by play() and cleared when the speaker says the sound
--   finished; started turns true when the speaker says it began.

local objects = require("objects")
local log = require("log")

local insert, remove = table.insert, table.remove

local sound = {
    DIR = "/usr/share/sounds",
    cards = {}
}

--- Driver API: a speaker was found.
---@param dev table the device from lib/devices.lua
function sound.addCard(self, dev)
    event.listen(dev.object)
    insert(self.cards, {dev = dev, object = dev.object})
    log.status("OK", "sound", "Found ", dev.label, " ", dev.name)
end

--- Driver API: a speaker is gone.
function sound.removeCard(self, dev)
    for i, card in ipairs(self.cards) do
        if objects.same(card.object, dev.object) then
            pcall(event.ignore, dev.object)
            remove(self.cards, i)
            log.status("WARN", "sound", dev.label, " ", dev.name, " was removed")
            return
        end
    end
end

--- The speaker named `name` (like "snd0"), or the first one if name is nil.
function sound.getCard(self, name)
    for _, card in ipairs(self.cards) do
        if name == nil or card.dev.name == name then
            return card
        end
    end
    return nil
end

--- Plays a sound by name (see above), starting `start` seconds in.
function sound.play(self, card, name, start)
    -- Both arguments, always: FicsIt-Networks crashes the game when a
    -- reflected call is missing one.
    card.object:playSound(name, start or 0)
    card.playing, card.started = name, false
end

function sound.stop(self, card)
    card.object:stopSound()
    card.playing, card.started = nil, false
end

return sound
