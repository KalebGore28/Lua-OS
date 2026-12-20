-- bin/sink.lua
-- sink [WHAT]   shows the AWESOME Sink's coupons and points, and waits for
-- coupons.
--
-- A tool for the game's buildings, so it reads like plain words (the same
-- pattern as machine and power), while behaving like any other command:
-- --help, an exit status, errors on stderr, output you can grep. The points
-- and coupons belong to the game, not to one sink: any sink on the network
-- reads them. wait is made for scripts:
--   while sink wait coupon; do indicator 1 green; sleep 5; indicator 1 off; done
local sinks = require("sinks")

local OK, FAIL, USAGE, INTERRUPTED = 0, 1, 2, 130
local POLL_S = 2

local HELP = [[usage: sink [WHAT]

Shows the AWESOME Sink's coupons and points (the game's, shared by every
sink), how fast points come, and when the next coupon will be ready.

  sink                         coupons, points, points a second, next coupon
  sink wait coupon             until a coupon is ready (wait coupon 20: until
                               there are 20 to spend)

Points a second are worked out from readings every 10 s over the last
minute, so they show a little after the computer starts.

Flags: --timeout SECONDS (wait gives up, exit 1)  -q --quiet  -h --help]]

--- 53070952 -> "53,070,952"
local function grouped(n)
    local text = tostring(math.floor(n + 0.5))
    local sign, digits = text:match("^(-?)(%d+)$")
    if not digits then
        return text
    end
    return sign .. digits:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
end

local function duration(s)
    if s < 90 then
        return ("%d s"):format(math.floor(s + 0.5))
    elseif s < 5400 then
        return ("%d min"):format(math.floor(s / 60 + 0.5))
    end
    return ("%.1f h"):format(s / 3600)
end

local function show(info, shell)
    local res = info.tracks[0]
    local rate = sinks:rate()
    local upcoming = ""
    if type(res.toNext) == "number" then
        upcoming = grouped(res.toNext) .. " points to go"
        if type(res.progress) == "number" then
            upcoming = upcoming .. (", %d%% there"):format(math.floor(res.progress * 100))
        end
        if rate and rate > 0 then
            upcoming = "in about " .. duration(res.toNext / rate) .. ": " .. upcoming
        end
    end
    shell.print("coupons:     " .. grouped(info.coupons) .. (upcoming ~= "" and (" (next " .. upcoming .. ")") or ""))
    shell.print("points:      " .. (type(res.points) == "number" and grouped(res.points) or "?") ..
                    (rate and (" (%s a second, over the last minute)"):format(grouped(rate)) or
                        " (points a second show after a few readings)"))
    local dna = info.tracks[1]
    if type(dna.points) == "number" then
        shell.print("DNA points:  " .. grouped(dna.points) ..
                        (type(dna.toNext) == "number" and (" (" .. grouped(dna.toNext) .. " to the next coupon)") or ""))
    end
    local names = {}
    for _, s in ipairs(sinks.list) do
        names[#names + 1] = s.dev.name
    end
    shell.print("sinks:       " .. #sinks.list .. " (" .. table.concat(names, ", ") .. ")")
end

local function parseArgs(args)
    local o, words = {}, {}
    local i = 1
    while i <= #args do
        local a = args[i]
        if a == "-h" or a == "--help" then
            o.help = true
        elseif a == "-q" or a == "--quiet" then
            o.quiet = true
        elseif a == "--timeout" or a == "-t" then
            local v = tonumber(args[i + 1])
            if not v or v < 0 then
                return nil, a .. " needs a number of seconds"
            end
            o.timeout = v
            i = i + 1
        elseif a:sub(1, 1) == "-" and #a > 1 then
            return nil, "unknown option " .. a
        else
            words[#words + 1] = a:lower()
        end
        i = i + 1
    end
    if words[1] == "wait" then
        if words[2] ~= "coupon" and words[2] ~= "coupons" then
            return nil, "wait for what? (wait coupon)"
        end
        o.wait = true
        if words[3] then
            o.want = tonumber(words[3])
            if not o.want or words[4] then
                return nil, "wait coupon takes a number of coupons, like wait coupon 20"
            end
        end
    elseif words[1] then
        return nil, "'" .. words[1] .. "' isn't a word I know (try sink --help)"
    end
    return o
end

return function(args, shell)
    local o, err = parseArgs(args)
    if not o then
        shell.eprint("sink: " .. err)
        return USAGE
    end
    if o.help then
        shell.print(HELP)
        return OK
    end
    local info = sinks:read()
    if not info then
        shell.eprint("sink: no AWESOME Sink found (run a network cable from this computer's network to one)")
        return FAIL
    end
    if not o.wait then
        show(info, shell)
        return OK
    end
    local want = o.want or info.coupons + 1
    local deadline = o.timeout and computer.millis() + o.timeout * 1000
    while info.coupons < want do
        if deadline and computer.millis() >= deadline then
            return FAIL
        end
        if not shell.sleep(POLL_S) then
            return INTERRUPTED
        end
        info = sinks:read() or info
    end
    if not o.quiet then
        shell.print(("%s to spend at the AWESOME Shop."):format(info.coupons == 1 and "1 coupon" or
                        (grouped(info.coupons) .. " coupons")))
    end
    return OK
end
