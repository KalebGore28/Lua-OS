-- lib/conveyorcmd.lua
-- The splitter and merger commands (bin/splitter.lua, bin/merger.lua):
--   splitter|merger [WHICH] [RULE]
-- Tools for the game's buildings, so they read like plain words (the same
-- pattern as indicator and router), while behaving like any other command:
-- --help, an exit status, errors on stderr, output you can grep.
--
-- The rules and the routing are in lib/conveyor.lua; these only list the
-- buildings and change their rules, which take effect at once and are
-- saved in /etc/conveyor.conf.
local conveyor = require("conveyor")

local insert, concat = table.insert, table.concat
local OK, FAIL, USAGE = 0, 1, 2

local HELP = {
    splitter = [[usage: splitter [WHICH] [RULE]

Lists the Codeable Splitters on the network and sets where their items go.
With no rules a splitter acts like a normal one. Rules are kept after a
reboot, in /etc/conveyor.conf.

  splitter                               list them, numbered
  splitter 2                             its rules, and what it has sent
  splitter 2 send iron plate left        Iron Plates go out on the left
  splitter 2 send screw, rotor to right  more than one item
  splitter 2 send everything else middle items no rule names
  splitter 2 overflow right              used only when the item's own
                                         side is full
  splitter 2 forget 1                    remove rule 1 (or an item's
                                         name, or all)

WHICH   a nickname (set it in the game), a number from the list, all, or
        a device name like split0. Can be left out when there is only one.
SIDES   left, middle, right, or any; more than one with and or commas.
        Sides are as you look along the belt, the way the items go.

Flags: -q --quiet (print nothing)  -h --help]],
    merger = [[usage: merger [WHICH] [RULE]

Lists the Codeable Mergers on the network and sets which inputs they take
from. With no rules a merger acts like a normal one. Rules are kept after
a reboot, in /etc/conveyor.conf.

  merger                        list them, numbered
  merger 2                      its rules, and what it has taken
  merger 2 prefer left          take from the left first
  merger 2 prefer left, right   left first, then right, then the rest
  merger 2 only left and right  never take from the middle
  merger 2 take turns           no preference again
  merger 2 forget 1             remove rule 1 (or all)

WHICH   a nickname (set it in the game), a number from the list, all, or
        a device name like merge0. Can be left out when there is only one.
SIDES   left, middle, right, or any; more than one with and or commas.
        Sides are as you look along the belt, the way the items go.

Flags: -q --quiet (print nothing)  -h --help]]
}

local SIDE_WORDS = {left = {"left"}, middle = {"middle"}, centre = {"middle"}, center = {"middle"}, right = {"right"},
                    any = conveyor.SIDES, anywhere = conveyor.SIDES, all = conveyor.SIDES}
local FILLER = {["and"] = true, ["or"] = true, ["then"] = true, to = true, the = true, side = true, sides = true,
                from = true, [","] = true, output = true, outputs = true, input = true, inputs = true}
local EVERYTHING = {"everything else", "everything", "anything else", "anything", "the rest", "rest", "all else",
                    "all other items", "other items", "everything other"}

local function nickOf(object)
    local ok, nick = pcall(function()
        return object.nick
    end)
    return ok and type(nick) == "string" and nick ~= "" and nick or nil
end

--- The buildings of this kind, numbered: {d, number, nick, name, device}.
local function buildings(kind)
    local list = {}
    for i, d in ipairs(conveyor:ofKind(kind)) do
        local nick = nickOf(d.object)
        insert(list, {d = d, number = i, nick = nick, name = nick or (kind .. " " .. i), device = d.dev.name})
    end
    return list
end

--- The buildings a WHICH word means, or nil.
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

--- Splits text into words, keeping commas as words of their own.
local function wordsOf(text)
    local words = {}
    for w in text:gsub(",", " , "):gmatch("%S+") do
        insert(words, w)
    end
    return words
end

--- Sides from words: a list (no repeats, in order), or nil and the bad word.
local function parseSides(words)
    local sides, seen = {}, {}
    for _, w in ipairs(words) do
        local lower = w:lower()
        if SIDE_WORDS[lower] then
            for _, side in ipairs(SIDE_WORDS[lower]) do
                if not seen[side] then
                    seen[side] = true
                    insert(sides, side)
                end
            end
        elseif not FILLER[lower] then
            return nil, w
        end
    end
    if #sides == 0 then
        return nil, nil
    end
    return sides
end

--- Item names from words: "iron plate, screw and rotor" -> 3 names.
local function parseItems(words)
    local items, current = {}, {}
    local function finish()
        if #current > 0 then
            insert(items, concat(current, " "))
            current = {}
        end
    end
    for _, w in ipairs(words) do
        if w == "," or w:lower() == "and" then
            finish()
        else
            insert(current, w)
        end
    end
    finish()
    return items
end

--- "send ITEMS [to] SIDES": the rule, or nil and what is wrong.
local function parseSend(words)
    if #words == 0 then
        return nil, "send needs items and sides, like: send iron plate left"
    end
    -- ITEMS to SIDES, or ITEMS SIDES (the side words at the end).
    local split
    for i = #words, 1, -1 do
        if words[i]:lower() == "to" then
            split = i
            break
        end
    end
    local itemWords, sideWords = {}, {}
    if split then
        itemWords = {table.unpack(words, 1, split - 1)}
        sideWords = {table.unpack(words, split + 1)}
    else
        local i = #words
        while i >= 1 and (SIDE_WORDS[words[i]:lower()] or FILLER[words[i]:lower()]) do
            i = i - 1
        end
        itemWords = {table.unpack(words, 1, i)}
        sideWords = {table.unpack(words, i + 1)}
    end
    local sides, bad = parseSides(sideWords)
    if not sides then
        return nil, bad and ("'" .. bad .. "' isn't a side (left, middle, right or any)") or
                   "send needs a side at the end, like: send iron plate left"
    end
    local text = concat(itemWords, " "):lower()
    for _, word in ipairs(EVERYTHING) do
        if text == word then
            return {kind = "else", sides = sides}
        end
    end
    local items = parseItems(itemWords)
    if #items == 0 then
        return nil, "send needs an item, like: send iron plate left"
    end
    return {kind = "send", items = items, sides = sides}
end

--- Puts `rule` into `rules`: a send rule takes its items from older send
--- rules; the others replace the rule of their kind.
local function apply(rules, rule)
    if rule.kind == "send" then
        for i = #rules, 1, -1 do
            local old = rules[i]
            if old.kind == "send" then
                for j = #old.items, 1, -1 do
                    for _, item in ipairs(rule.items) do
                        if old.items[j] and conveyor.itemKey(old.items[j]) == conveyor.itemKey(item) then
                            table.remove(old.items, j)
                        end
                    end
                end
                if #old.items == 0 then
                    table.remove(rules, i)
                end
            end
        end
        insert(rules, rule)
        return
    end
    for i, old in ipairs(rules) do
        if old.kind == rule.kind then
            rules[i] = rule
            return
        end
    end
    insert(rules, rule)
end

--- "forget N | all | ITEM": changes rules; true, or nil and what is wrong.
local function forget(rules, words)
    local text = concat(words, " ")
    local n = tonumber(text)
    local lower = text:lower()
    if n then
        if not rules[n] then
            return nil, "there is no rule " .. text .. " (" .. #rules .. " rules)"
        end
        table.remove(rules, n)
        return true
    elseif lower == "all" or lower == "everything" or lower == "" then
        for i = #rules, 1, -1 do
            rules[i] = nil
        end
        return true
    end
    local key, found = conveyor.itemKey(text), false
    for i = #rules, 1, -1 do
        local rule = rules[i]
        if rule.kind == "send" then
            for j = #rule.items, 1, -1 do
                if conveyor.itemKey(rule.items[j]) == key then
                    table.remove(rule.items, j)
                    found = true
                end
            end
            if #rule.items == 0 then
                table.remove(rules, i)
            end
        end
    end
    if not found then
        return nil, "no rule names '" .. text .. "' (forget takes a rule's number, an item, or all)"
    end
    return true
end

--- What a merger is waiting on at each input: "left Iron Ore, right -".
local function mergerInputs(d)
    local parts = {}
    for _, side in ipairs(conveyor.SIDES) do
        local ok, item = pcall(function()
            return d.object:getInput(conveyor.INDEX.merger[side])
        end)
        insert(parts, side .. " " .. (ok and conveyor.itemName(item) or "-"))
    end
    return concat(parts, ", ")
end

local function sentText(d)
    local parts = {}
    for _, side in ipairs(conveyor.SIDES) do
        insert(parts, side .. " " .. d.sent[side])
    end
    return concat(parts, ", ")
end

--- Prints the list.
local function show(kind, entries, shell)
    shell.print(("%-3s %-20s %-6s %-20s %s"):format("#", "NAME", "RULES", kind == "splitter" and "WAITING" or "MOVED",
        "DEVICE"))
    for _, entry in ipairs(entries) do
        local d = entry.d
        local status
        if kind == "splitter" then
            status = d.waiting or "-"
        else
            status = tostring(d.sent.left + d.sent.middle + d.sent.right)
        end
        shell.print(("%-3d %-20s %-6d %-20s %s"):format(entry.number, entry.name, #conveyor.rules(d), status,
            entry.device))
    end
end

--- Prints one building's rules and what it is doing.
local function details(kind, entry, shell)
    local d = entry.d
    shell.print(("%s (%s %d, %s)"):format(entry.name, kind, entry.number, entry.device))
    local rules = conveyor.rules(d)
    if #rules == 0 then
        shell.print("  rules:    none (it acts like a normal " .. kind .. ")")
    else
        shell.print("  rules:")
        for i, rule in ipairs(rules) do
            shell.print(("    %d  %s"):format(i, conveyor.describe(rule)))
        end
    end
    if kind == "splitter" then
        shell.print("  waiting:  " .. (d.waiting or "nothing"))
        shell.print("  sent:     " .. sentText(d) .. " (since boot)")
    else
        shell.print("  inputs:   " .. mergerInputs(d))
        shell.print("  taken:    " .. sentText(d) .. " (since boot)")
    end
end

local function groupName(kind, entries, list)
    if #entries == 1 then
        return entries[1].name
    elseif #entries == #list then
        return "all " .. #entries .. " " .. kind .. "s"
    end
    return #entries .. " " .. kind .. "s"
end

return function(kind)
    local ACTIONS = kind == "splitter" and {send = true, overflow = true, forget = true, reset = true} or
                        {prefer = true, only = true, take = true, forget = true, reset = true}

    return function(args, shell)
        local quiet, words = false, {}
        for _, a in ipairs(args) do
            if a == "-h" or a == "--help" then
                shell.print(HELP[kind])
                return OK
            elseif a == "-q" or a == "--quiet" then
                quiet = true
            elseif a:sub(1, 1) == "-" and #a > 1 then
                shell.eprint(kind .. ": unknown option " .. a .. " (try " .. kind .. " --help)")
                return USAGE
            else
                insert(words, a)
            end
        end

        local list = buildings(kind)
        if #list == 0 then
            shell.eprint(("%s: no Codeable %ss found (connect one to this computer's network)"):format(kind,
                kind:sub(1, 1):upper() .. kind:sub(2)))
            return FAIL
        end

        -- WHICH, if the first word names buildings.
        local which
        if words[1] and not ACTIONS[words[1]:lower()] then
            which = pick(list, words[1])
            if not which then
                local what = tonumber(words[1]) and ("there is no " .. kind .. " " .. words[1] .. " (" .. #list ..
                                 " found)") or ("'" .. words[1] .. "' isn't a " .. kind .. " or a word I know (try " ..
                                 kind .. " --help)")
                shell.eprint(kind .. ": " .. what)
                return USAGE
            end
            table.remove(words, 1)
        end

        if #words == 0 then
            if which and #which == 1 then
                details(kind, which[1], shell)
            else
                show(kind, which or list, shell)
            end
            return OK
        end

        if not which then
            if #list > 1 then
                shell.eprint(("%s: which %s? There are %d: give a number, a nickname or all (see %s)"):format(kind,
                    kind, #list, kind))
                return USAGE
            end
            which = list
        end

        -- The rule.
        local action = words[1]:lower()
        local rest = wordsOf(concat(words, " ", 2))
        local rule, change, err
        if action == "send" then
            rule, err = parseSend(rest)
        elseif action == "overflow" or action == "prefer" or action == "only" then
            local sides, bad = parseSides(rest)
            if not sides then
                err = bad and ("'" .. bad .. "' isn't a side (left, middle, right or any)") or
                          (action .. " needs a side, like: " .. action .. " right")
            else
                rule = {kind = action, sides = sides}
            end
        elseif action == "take" then
            if concat(rest, " "):lower() ~= "turns" then
                err = "did you mean: take turns?"
            else
                change = function(rules)
                    for i = #rules, 1, -1 do
                        if rules[i].kind == "prefer" then
                            table.remove(rules, i)
                        end
                    end
                    return true
                end
            end
        elseif action == "forget" or action == "reset" then
            local forgetWords = action == "reset" and {"all"} or rest
            change = function(rules)
                return forget(rules, forgetWords)
            end
        else
            err = "'" .. words[1] .. "' isn't a rule I know (try " .. kind .. " --help)"
        end
        if err then
            shell.eprint(kind .. ": " .. err)
            return USAGE
        end

        for _, entry in ipairs(which) do
            local rules = conveyor.rules(entry.d)
            if rule then
                -- Each building its own copy, so changing one changes only it.
                apply(rules, {kind = rule.kind, sides = {table.unpack(rule.sides)},
                              items = rule.items and {table.unpack(rule.items)} or nil})
            else
                local ok, why = change(rules)
                if not ok then
                    shell.eprint(kind .. ": " .. entry.name .. ": " .. why)
                    return FAIL
                end
            end
        end
        local saved, why = conveyor.save()
        if not saved then
            shell.eprint(kind .. ": could not save the rules to " .. conveyor.CONF .. ": " .. tostring(why))
        end
        for _, entry in ipairs(which) do
            conveyor.pump(entry.d)
        end

        if not quiet then
            local name = groupName(kind, which, list)
            if rule then
                shell.print(name .. ": " .. conveyor.describe(rule) .. ".")
            elseif action == "take" then
                shell.print(name .. ": taking turns.")
            else
                local count = #conveyor.rules(which[1].d)
                shell.print(name .. ": " .. (count == 0 and ("no rules (it acts like a normal " .. kind .. ").") or
                                (count .. (count == 1 and " rule" or " rules") .. " left.")))
            end
        end
        return saved and OK or FAIL
    end
end
