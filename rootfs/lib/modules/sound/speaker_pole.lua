-- /lib/modules/sound/speaker_pole.lua
-- Driver for the Speaker Pole, connected by network cable. Hands each one to
-- the sound subsystem (lib/sound.lua).
local log = require("log")
local sound = require("sound")

return {
    name = "speaker_pole",
    description = "FicsIt Speaker Pole",
    match = {
        {bus = "network", class = "SpeakerPole", kind = "Audio device", label = "FicsIt Speaker Pole"}
    },
    prefix = "snd",
    probe = function(dev)
        sound:addCard(dev)
    end,
    remove = function(dev)
        sound:removeCard(dev)
    end,
    -- SpeakerSound(type, sound): the play state changed. Seen in-game:
    -- 0 when a sound starts and 2 when it finishes. (1 is probably a sound
    -- stopped early; not seen yet, so every type is still logged.)
    event = function(dev, name, ...)
        if name == "SpeakerSound" then
            local kind, file = ...
            log.debug("sound", dev.name, " SpeakerSound type ", tostring(kind), " '", tostring(file), "'")
            local card = sound:getCard(dev.name)
            if card then
                if kind == 0 then
                    card.playing, card.started = file, true
                elseif card.playing == file then
                    card.playing, card.started = nil, false
                end
            end
        end
    end
}
