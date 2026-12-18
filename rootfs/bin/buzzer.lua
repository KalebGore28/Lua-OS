-- bin/buzzer.lua
-- buzzer [WHICH] [WHAT] [HOW]   lists or plays the buzzer modules on
-- Modular Indicator Poles and control panels.
--
-- A tool for the game's buildings, so it reads like plain words (the same
-- pattern as indicator and router), while behaving like any other command:
-- --help, an exit status, errors on stderr, output you can grep. The flags
-- of Linux's beep work too (-f, -l, -r, -d).
--   buzzer                         the buzzers, numbered, and their settings
--   buzzer 2                       everything about number 2
--   buzzer beep                    every buzzer beeps (WHICH left out: all)
--   buzzer 2 beep high             number 2, a high beep
--   buzzer "Main Gate" beep 3 times
--   buzzer beep 440 long           a pitch in Hz or a note (A4, C#5)
--   buzzer play C4 E4 G4 C5:2      a tune; - is a rest, :2 a longer note
--   buzzer play doorbell           a tune it knows (see --help)
--   buzzer 2 on 440                a tone until Ctrl+C or buzzer stop
--   buzzer stop                    silence
-- A tune or a long tone runs until it ends, Ctrl+C, or another buzzer
-- command takes the buzzer; end the line with & to keep the prompt.
--
-- A buzzer module plays each beep as one sound that fades and ends by
-- itself, so notes are held as explained at SUSTAIN below.
local buzzer = require("buzzer")

local insert, concat = table.insert, table.concat
local OK, FAIL, USAGE, INTERRUPTED = 0, 1, 2, 130

local HELP = [[usage: buzzer [WHICH] [WHAT] [HOW]

Lists or plays the buzzer modules on Modular Indicator Poles and control
panels.

  buzzer                       list them, numbered
  buzzer 2                     everything about number 2
  buzzer beep                  every buzzer beeps once
  buzzer 2 beep high           number 2 from the list, a high beep
  buzzer "Main Gate" beep 3 times
  buzzer beep 440 long         a pitch: Hz or a note like A4 or C#5
  buzzer play C4 E4 G4 C5:2    a tune (- is a rest, :2 twice as long)
  buzzer play doorbell fast    a tune it knows: %s
  buzzer 2 on 440              a tone until Ctrl+C or buzzer stop
  buzzer stop                  silence

WHICH   a nickname (the pole's or panel's, set in the game), a number from
        the list, all, or a device name like pole0 or panel0. Left out: all.
WHAT    beep, play NOTES or a tune, on, stop.
HOW     a pitch (Hz, a note, high, low); N times; short, long; fast, slow

Flags (like Linux's beep): -f HZ  -l MS (length)  -r N (repeats)
                           -d MS (pause between)
                           -q --quiet (print nothing)  -h --help
The buzzer's own settings (they stay): --volume N  --attack N
  --attack-curve N  --decay N  --decay-curve N]]

local PITCH = {low = 220, high = 1760}
local LENGTH = {short = 0.1, long = 1}      -- a beep, in seconds
local TEMPO = {fast = 0.15, slow = 0.5}     -- one beat of a tune, in seconds
local BEEP, BEAT = 0.25, 0.25
local GAP = 0.04                            -- silence between notes

local TUNES = {
    {"doorbell", "E5:2 C5:3"},
    {"success", "C5 E5 G5 C6:3"},
    {"error", "A3:2 - A3:2"},
    {"alarm", "A5 E5 A5 E5 A5 E5 A5 E5"},
    {"startup", "G4 C5 E5 G5:2"},
    {"shutdown", "G5 E5 C5 G4:2"}
}

local function tuneNames()
    local names = {}
    for _, t in ipairs(TUNES) do
        insert(names, t[1])
    end
    return concat(names, " ")
end

local function knownTune(word)
    for _, t in ipairs(TUNES) do
        if t[1] == word:lower() then
            return t[2]
        end
    end
    return nil
end

local SEMITONE = {c = -9, d = -7, e = -5, f = -4, g = -2, a = 0, b = 2}

--- Hz from a note like A4, C#5, Eb3, or nil.
local function noteHz(word)
    local letter, accidental, octave = word:lower():match("^([a-g])([#b]?)(%d)$")
    if not letter then
        return nil
    end
    local n = SEMITONE[letter] + (accidental == "#" and 1 or (accidental == "b" and -1 or 0))
    return 440 * 2 ^ ((n + (tonumber(octave) - 4) * 12) / 12)
end

--- Hz from a pitch word: 440, 440hz, A4, high, low; or nil.
local function pitchHz(word)
    local lower = word:lower()
    if PITCH[lower] then
        return PITCH[lower]
    end
    local hz = tonumber(lower:match("^([%d.]+)hz$") or lower)
    if hz and hz > 0 then
        return hz
    end
    return noteHz(word)
end

--- A tune's notes: {{hz | false (a rest), beats}...}, or nil and the bad word.
local function parseTune(words)
    local notes = {}
    for _, w in ipairs(words) do
        local name, beats = w:match("^(.-):([%d.]+)$")
        name, beats = name or w, tonumber(beats) or 1
        if name == "-" or name:lower() == "rest" then
            insert(notes, {false, beats})
        else
            local hz = noteHz(name) or tonumber(name)
            if not hz then
                return nil, w
            end
            insert(notes, {hz, beats})
        end
    end
    return notes
end

local function nickOf(object)
    local ok, nick = pcall(function()
        return object.nick
    end)
    return ok and type(nick) == "string" and nick ~= "" and nick or nil
end

--- Every buzzer, numbered: {object, number, name, nick, device, place}.
local function buzzers()
    local list = {}
    for i, b in ipairs(buzzer:list()) do
        local nick = nickOf(b.pole.object)
        insert(list, {
            object = b.object,
            number = i,
            nick = nick,
            name = nick or ("buzzer " .. i),
            device = b.pole.dev.name,
            place = b.place or (b.modules > 1 and ("module " .. b.number .. " of " .. b.modules) or nil)
        })
    end
    return list
end

--- The buzzers a WHICH word means, or nil.
local function pick(list, word)
    local lower = word:lower()
    if lower == "all" then
        return list
    end
    local n = tonumber(word)
    if n and list[n] and n == math.floor(n) then
        return {list[n]}
    end
    local found = {}
    for _, entry in ipairs(list) do
        if entry.device == lower or (entry.nick and entry.nick:lower() == lower) then
            insert(found, entry)
        end
    end
    return #found > 0 and found or nil
end

local ACTIONS = {beep = true, play = true, on = true, stop = true, off = "stop"}

-- Flags that change a buzzer's own settings (they stay changed).
local SETTINGS = {["--volume"] = "volume", ["--attack"] = "attackTime", ["--attack-curve"] = "attackCurve",
                  ["--decay"] = "decayTime", ["--decay-curve"] = "decayCurve"}

--- Reads the words and flags: {which, action, hz, length, times, pause,
--- beat, tune, settings = {{property, value}...}, quiet, help}, or nil
--- and what is wrong.
local function parseArgs(args, list)
    local o = {}
    local words = {}
    local i = 1
    local function number(flag)
        local v = tonumber(args[i + 1])
        if not v or v < 0 then
            return nil, flag .. " needs a number"
        end
        i = i + 1
        return v
    end
    while i <= #args do
        local a = args[i]
        local v, err
        if a == "-h" or a == "--help" then
            o.help = true
        elseif a == "-q" or a == "--quiet" then
            o.quiet = true
        elseif a == "-f" or a == "--frequency" then
            v, err = number(a)
            o.hz = v
        elseif a == "-l" or a == "--length" then
            v, err = number(a)
            o.length = v and v / 1000
        elseif a == "-r" or a == "--repeats" then
            v, err = number(a)
            o.times = v and math.max(1, math.floor(v))
        elseif a == "-d" or a == "--delay" then
            v, err = number(a)
            o.pause = v and v / 1000
        elseif SETTINGS[a] then
            v, err = number(a)
            o.settings = o.settings or {}
            insert(o.settings, {SETTINGS[a], v})
        elseif a:sub(1, 1) == "-" and #a > 1 and not tonumber(a) then
            return nil, "unknown option " .. a
        else
            insert(words, a)
        end
        if err then
            return nil, err
        end
        i = i + 1
    end

    -- The first word is WHICH if it names buzzers (else WHICH is all).
    if words[1] and not ACTIONS[words[1]:lower()] then
        local chosen = pick(list, words[1])
        if chosen then
            o.which = chosen
            table.remove(words, 1)
        elseif tonumber(words[1]) and #list > 0 and words[2] and ACTIONS[words[2]:lower()] then
            return nil, "there is no buzzer " .. words[1] .. " (" .. #list .. " found)"
        end
    end

    -- Then WHAT; flags alone (buzzer -f 440) mean beep.
    if words[1] and ACTIONS[words[1]:lower()] then
        local word = words[1]:lower()
        o.action = ACTIONS[word] == true and word or ACTIONS[word]
        table.remove(words, 1)
    elseif words[1] or o.hz or o.length or o.times then
        o.action = "beep"
    end

    if o.action == "play" then
        local notes = {}
        for _, w in ipairs(words) do
            local lower = w:lower()
            if TEMPO[lower] then
                o.beat = TEMPO[lower]
            elseif knownTune(w) then
                for note in knownTune(w):gmatch("%S+") do
                    insert(notes, note)
                end
            else
                insert(notes, w)
            end
        end
        if #notes == 0 then
            return nil, "play needs notes (like C4 E4 G4) or a tune: " .. tuneNames()
        end
        local tune, bad = parseTune(notes)
        if not tune then
            return nil, "'" .. bad .. "' isn't a note (like C4, F#5 or - for a rest) or a tune I know"
        end
        o.tune = tune
        return o
    end

    local k = 1
    while k <= #words do
        local w, lower = words[k], words[k]:lower()
        local count = lower:match("^(%d+)x$")
        if count then
            o.times = math.max(1, tonumber(count))
        elseif tonumber(w) and words[k + 1] and words[k + 1]:lower():match("^times?$") then
            o.times = math.max(1, math.floor(tonumber(w)))
            k = k + 1
        elseif lower == "once" then
            o.times = 1
        elseif lower == "twice" then
            o.times = 2
        elseif LENGTH[lower] then
            o.length = LENGTH[lower]
        elseif pitchHz(w) then
            o.hz = pitchHz(w)
        else
            return nil, "'" .. w .. "' isn't a buzzer, a pitch or a word I know (try buzzer --help)"
        end
        k = k + 1
    end
    return o
end

--- A number for people: 440, 523.25, 0.005.
local function fmt(value, unit)
    if type(value) ~= "number" then
        return "?"
    end
    local text = ("%.3f"):format(value):gsub("0+$", ""):gsub("%.$", "")
    return text .. (unit or "")
end

-- Holding a note: a buzzer module plays each beep() as one sound that rises
-- (attack) and fades (decay), then ends by itself. To hold a note for its
-- length, its decay is stretched to several times that length and the note
-- is cut with stop(); if it still goes quiet early (its decay may have a
-- limit), it is started again. The buzzer's own decay is put back after.
local SUSTAIN = 4 -- the decay, in note lengths
local HOLD = 600 -- the decay for a tone with no end (on), in seconds

local function whereOf(entry)
    return entry.device .. (entry.place and (", " .. entry.place) or "")
end

local function stateOf(object)
    local playing = buzzer.isPlaying(object)
    return playing == nil and "?" or (playing and "playing" or "quiet")
end

--- Prints the list.
local function show(entries, shell)
    shell.print(("%-3s %-20s %-11s %-7s %-8s %s"):format("#", "NAME", "PITCH", "VOLUME", "STATE", "WHERE"))
    for _, entry in ipairs(entries) do
        shell.print(("%-3d %-20s %-11s %-7s %-8s %s"):format(entry.number, entry.name,
            fmt(buzzer.get(entry.object, "frequency"), " Hz"), fmt(buzzer.get(entry.object, "volume")),
            stateOf(entry.object), whereOf(entry)))
    end
end

--- Prints everything about one buzzer.
local function details(entry, shell)
    local function get(name)
        return fmt(buzzer.get(entry.object, name))
    end
    shell.print(entry.nick and ("%s (buzzer %d)"):format(entry.name, entry.number) or entry.name)
    local rows = {
        {"where", whereOf(entry)},
        {"state", stateOf(entry.object)},
        {"pitch", get("frequency") .. " Hz"},
        {"volume", get("volume")},
        {"attack", get("attackTime") .. " (curve " .. get("attackCurve") .. ")"},
        {"decay", get("decayTime") .. " (curve " .. get("decayCurve") .. ")"}
    }
    for _, row in ipairs(rows) do
        shell.print(("  %-8s %s"):format(row[1] .. ":", row[2]))
    end
end

local function groupName(entries, list)
    if #entries == 1 then
        return entries[1].name
    elseif #entries == #list then
        return #entries == 2 and "both buzzers" or ("all " .. #entries .. " buzzers")
    end
    return #entries .. " buzzers"
end

return function(args, shell)
    local list = buzzers()
    local o, err = parseArgs(args, list)
    if not o then
        shell.eprint("buzzer: " .. err)
        return USAGE
    end
    if o.help then
        shell.print(HELP:format(tuneNames()))
        return OK
    end
    if #list == 0 then
        shell.eprint("buzzer: no buzzers found (connect a Modular Indicator Pole with a buzzer module, or a " ..
                         "control panel with a buzzer on it, to this computer's network)")
        return FAIL
    end
    local entries = o.which or list
    local status = OK

    -- --volume, --attack, ...: the buzzers' own settings, which stay.
    for _, setting in ipairs(o.settings or {}) do
        for _, entry in ipairs(entries) do
            local ok, why = buzzer:configure(entry.object, setting[1], setting[2])
            if not ok then
                shell.eprint("buzzer: " .. entry.name .. ": can't set " .. setting[1] .. ": " .. tostring(why))
                status = FAIL
            end
        end
    end

    if not o.action then
        if #entries == 1 and o.which then
            details(entries[1], shell)
        else
            show(entries, shell)
        end
        return status
    end

    -- Take the buzzers: whatever played on them before stops.
    local targets = {}
    for _, entry in ipairs(entries) do
        insert(targets, {entry = entry, token = buzzer:claim(entry.object)})
    end
    local name = groupName(entries, list)
    -- Runs fn(object, target) for the buzzers still this command's; how many.
    local function each(fn)
        local mine = 0
        for _, t in ipairs(targets) do
            if buzzer:owns(t.entry.object, t.token) then
                mine = mine + 1
                local ok, why = fn(t.entry.object, t)
                if not ok and why then
                    shell.eprint("buzzer: " .. t.entry.name .. ": " .. tostring(why))
                    status = FAIL
                end
            end
        end
        return mine
    end
    local function silence()
        each(function(object, t)
            t.sounding = false
            return buzzer.stop(object)
        end)
    end
    -- Starts a note on every buzzer, held for `seconds` (nil: no end).
    local function tone(hz, seconds)
        each(function(object, t)
            if hz then
                local ok, why = buzzer.set(object, "frequency", hz)
                if not ok then
                    return ok, why
                end
            end
            buzzer:hold(object, seconds and seconds * SUSTAIN or HOLD)
            t.sounding, t.heard = true, false
            return buzzer.beep(object)
        end)
    end
    -- A note that went quiet before its end is started again. A buzzer
    -- only counts as gone quiet once it was heard playing: right after
    -- beep() it may not say so yet.
    local function keepGoing()
        return each(function(object, t)
            if not t.sounding then
                return true
            end
            local playing = buzzer.isPlaying(object)
            if playing then
                t.heard = true
            elseif playing == false and t.heard then
                t.heard = false
                return buzzer.beep(object)
            end
            return true
        end)
    end
    -- Waits; false and an exit status on Ctrl+C or once every buzzer was
    -- taken by another command.
    local function wait(seconds)
        local deadline = computer.millis() + seconds * 1000
        while computer.millis() < deadline do
            if not shell.tick() then
                silence()
                return false, INTERRUPTED
            end
            if keepGoing() == 0 then
                return false, OK
            end
        end
        return true
    end

    local function run()
        if o.action == "stop" then
            silence()
            if not o.quiet and status == OK then
                shell.print(name .. (#entries > 1 and " are" or " is") .. " now quiet.")
            end
            return status
        end

        if o.action == "on" then
            tone(o.hz, nil)
            if status ~= OK then
                silence()
                return status
            end
            if not o.quiet then
                shell.print(("%s %s on. Ctrl+C or buzzer stop ends it."):format(name, #entries > 1 and "are" or "is"))
            end
            while true do
                local going, code = wait(3600)
                if not going then
                    return code
                end
            end
        end

        if o.action == "play" then
            local beat = o.length or o.beat or BEAT
            for _, note in ipairs(o.tune) do
                local going, code
                if note[1] then
                    tone(note[1], beat * note[2] - GAP)
                    going, code = wait(beat * note[2] - GAP)
                    if going then
                        silence()
                        going, code = wait(GAP)
                    end
                else
                    going, code = wait(beat * note[2])
                end
                if not going then
                    return code
                end
            end
            return status
        end

        -- beep
        local times, length = o.times or 1, o.length or BEEP
        for n = 1, times do
            tone(o.hz, length)
            if status ~= OK then
                silence()
                return status
            end
            local going, code = wait(length)
            silence()
            if not going then
                return code
            end
            if n < times then
                going, code = wait(o.pause or length)
                if not going then
                    return code
                end
            end
        end
        return status
    end

    local code = run()
    -- Put back each buzzer's own decay (a buzzer another command took is
    -- that command's to put back).
    each(function(object)
        buzzer:release(object)
        return true
    end)
    return code
end
