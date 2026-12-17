-- lib/regex.lua
-- grep's regular expressions, turned into Lua patterns.
--
-- Lua has patterns instead of regular expressions. They are close: . * +
-- ? ^ $ and [ ] work alike. This translates POSIX basic regular
-- expressions (grep) and extended ones (grep -E) into Lua patterns:
--
--   supported:     . [abc] [^a-z] [[:digit:]] * + ? {n} {n,} {n,m} ^ $
--                  \. (any escaped character), \w \W \s \S \d \D,
--                  \< \> (start and end of a word), a|b, and groups
--                  like (error|warn)ing, which become one pattern per
--                  choice
--   not supported: *, + or {} after a group, as in (ab)* (a ? works:
--                  colou(r)? becomes two patterns), and back-references (\1)
--
-- In basic regular expressions + ? { | ( ) are plain characters and
-- \+ \? \{ \| \( \) are the special ones, as in GNU grep.
--
--   local matcher = regex.compile({"err(or)?"}, {extended = true})
--   local s, e = matcher:find(line)  -- where the first match is, or nil
local regex = {}

local MAGIC = "^$()%.[]*+-?"

-- [[:name:]] inside brackets.
local CLASSES = {
    alpha = "%a", digit = "%d", alnum = "%w", upper = "%u", lower = "%l", space = "%s",
    blank = " \t", punct = "%p", xdigit = "%x", cntrl = "%c", graph = "%g", print = "%g "
}

-- Backslash escapes outside brackets: {Lua pattern, can take * + ?}.
local ESCAPES = {
    w = {"[%w_]", true}, W = {"[^%w_]", true}, s = {"%s", true}, S = {"%S", true},
    d = {"%d", true}, D = {"%D", true},
    ["<"] = {"%f[%w_]", false}, [">"] = {"%f[^%w_]", false}
}

local MAX_CHOICES = 100 -- patterns one expression may become
local MAX_REPEAT = 255 -- the largest n in {n} and {n,m}

--- Where the bracket expression starting at `i` ends (its "]"), or nil.
local function bracketEnd(src, i)
    local j = i + 1
    if src:sub(j, j) == "^" then
        j = j + 1
    end
    if src:sub(j, j) == "]" then
        j = j + 1
    end
    while j <= #src do
        if src:sub(j, j + 1) == "[:" then
            local k = src:find(":]", j + 2, true)
            if not k then
                return nil
            end
            j = k + 2
        elseif src:sub(j, j) == "]" then
            return j
        else
            j = j + 1
        end
    end
    return nil
end

--- The next piece of `src` at `i`: kind ("open", "close", "alt",
--- "bracket" or "char"), its text, and where the next one starts.
local function token(src, i, ext)
    local c = src:sub(i, i)
    if c == "\\" then
        local d = src:sub(i + 1, i + 1)
        if not ext then
            if d == "(" then
                return "open", "\\(", i + 2
            elseif d == ")" then
                return "close", "\\)", i + 2
            elseif d == "|" then
                return "alt", "\\|", i + 2
            end
        end
        return "char", src:sub(i, i + 1), i + 2
    elseif c == "[" then
        local j = bracketEnd(src, i)
        if not j then
            error("Unmatched [, [^, [:, [., or [=", 0)
        end
        return "bracket", src:sub(i, j), j + 1
    elseif ext and c == "(" then
        return "open", c, i + 1
    elseif ext and c == ")" then
        return "close", c, i + 1
    elseif ext and c == "|" then
        return "alt", c, i + 1
    end
    return "char", c, i + 1
end

--- True if the piece at `i` is *, + ? or { (a quantifier).
local function quantifierAt(src, i, ext)
    local c = src:sub(i, i)
    if c == "*" then
        return true
    elseif ext then
        return c == "+" or c == "?" or c == "{"
    end
    local two = src:sub(i, i + 1)
    return two == "\\+" or two == "\\?" or two == "\\{"
end

--- Expands alternation and groups: "(error|warn)ing" becomes
--- {"erroring", "warning"}. The results have no groups or | left.
local function expand(src, ext)
    local pos = 1

    local function sequence(depth)
        local results, current = {}, {""}
        while pos <= #src do
            local kind, text, next_pos = token(src, pos, ext)
            pos = next_pos
            if kind == "open" then
                local inner = sequence(depth + 1)
                -- (or)? is the group or nothing: one more choice.
                local optional = ext and "?" or "\\?"
                if src:sub(pos, pos + #optional - 1) == optional then
                    pos = pos + #optional
                    inner[#inner + 1] = ""
                elseif quantifierAt(src, pos, ext) then
                    error("a *, + or {} after a group is not supported", 0)
                end
                local joined = {}
                for _, before in ipairs(current) do
                    for _, choice in ipairs(inner) do
                        joined[#joined + 1] = before .. choice
                    end
                end
                if #joined > MAX_CHOICES then
                    error("too many choices in one pattern", 0)
                end
                current = joined
            elseif kind == "close" then
                if depth == 0 then
                    error("Unmatched ) or \\)", 0)
                end
                for _, choice in ipairs(current) do
                    results[#results + 1] = choice
                end
                return results
            elseif kind == "alt" then
                for _, choice in ipairs(current) do
                    results[#results + 1] = choice
                end
                current = {""}
            else
                for k, before in ipairs(current) do
                    current[k] = before .. text
                end
            end
        end
        if depth > 0 then
            error("Unmatched ( or \\(", 0)
        end
        for _, choice in ipairs(current) do
            results[#results + 1] = choice
        end
        return results
    end

    return sequence(0)
end

--- A plain character as a Lua pattern.
local function literal(c, icase)
    if icase and c:match("%a") then
        return c:lower()
    elseif MAGIC:find(c, 1, true) then
        return "%" .. c
    end
    return c
end

--- A bracket expression ("[a-z]", "[^[:digit:]]") as a Lua set.
local function bracket(text, icase)
    local body = text:sub(2, -2)
    local out = {"["}
    local j = 1
    if body:sub(1, 1) == "^" then
        out[#out + 1] = "^"
        j = 2
    end
    local first = j
    while j <= #body do
        local c = body:sub(j, j)
        if body:sub(j, j + 1) == "[:" then
            local k = body:find(":]", j + 2, true)
            local name = body:sub(j + 2, k - 1)
            local class = CLASSES[name]
            if not class then
                error("invalid character class [:" .. name .. ":]", 0)
            end
            if icase and (name == "upper" or name == "lower") then
                class = "%a"
            end
            out[#out + 1] = class
            j = k + 2
        elseif body:sub(j + 1, j + 1) == "-" and j + 2 <= #body and body:sub(j + 2, j + 3) ~= "[:" then
            -- A range like a-z: Lua takes it as it is.
            local from, to = c, body:sub(j + 2, j + 2)
            if icase then
                from, to = from:lower(), to:lower()
            end
            if from:byte() > to:byte() then
                error("Invalid range end", 0)
            end
            out[#out + 1] = from .. "-" .. to
            j = j + 3
        else
            if c == "-" and j ~= first and j ~= #body then
                out[#out + 1] = "%-"
            elseif c:match("%w") then
                out[#out + 1] = icase and c:lower() or c
            else
                out[#out + 1] = "%" .. c
            end
            j = j + 1
        end
    end
    out[#out + 1] = "]"
    return table.concat(out)
end

--- Turns one expression without groups or | into a Lua pattern.
local function translate(src, ext, icase)
    local atoms = {} -- {text, single (can take a quantifier), quant}
    local start, finish = "", ""
    local i, n = 1, #src

    local function atom(text, single)
        atoms[#atoms + 1] = {text = text, single = single}
    end

    local function quantify(q)
        local a = atoms[#atoms]
        if not a then
            atom(literal(q), true) -- a leading * is a plain *
            return
        end
        if not a.single then
            error("'" .. q .. "' must follow a character, . or [ ]", 0)
        end
        if a.quant then
            if a.quant == q and q ~= "?" then
                return -- a** is a*
            end
            error("two repetitions in a row, like a*+, are not supported", 0)
        end
        a.quant = q
    end

    --- {n}, {n,}, {n,m} after an atom: written out with copies of it.
    local function interval(at)
        local lo, comma, hi, stop
        if ext then
            lo, comma, hi, stop = src:match("^{(%d*)(,?)(%d*)}()", at)
            if not lo then
                atom("{", true) -- not an interval: a plain {
                return at + 1
            end
        else
            lo, comma, hi, stop = src:match("^\\{(%d*)(,?)(%d*)\\}()", at)
            if not lo then
                error("Unmatched \\{", 0)
            end
        end
        lo = tonumber(lo) or 0
        hi = comma == "" and lo or tonumber(hi)
        if (hi and hi < lo) or lo > MAX_REPEAT or (hi and hi > MAX_REPEAT) then
            error("Invalid content of \\{\\}", 0)
        end
        local a = atoms[#atoms]
        if not a or not a.single or a.quant then
            error("{} must follow a character, . or [ ]", 0)
        end
        atoms[#atoms] = nil
        for _ = 1, lo do
            atom(a.text, false)
        end
        if hi == nil then
            atoms[#atoms + 1] = {text = a.text, quant = "*"}
        else
            for _ = lo + 1, hi do
                atoms[#atoms + 1] = {text = a.text, quant = "?"}
            end
        end
        return stop
    end

    while i <= n do
        local c = src:sub(i, i)
        if c == "\\" then
            local d = src:sub(i + 1, i + 1)
            if d == "" then
                error("Trailing backslash", 0)
            elseif not ext and (d == "+" or d == "?") then
                quantify(d)
                i = i + 2
            elseif not ext and d == "{" then
                i = interval(i)
            elseif ESCAPES[d] then
                atom(ESCAPES[d][1], ESCAPES[d][2])
                i = i + 2
            elseif d:match("%d") then
                error("back-references (\\" .. d .. ") are not supported", 0)
            else
                atom(literal(d, icase), true)
                i = i + 2
            end
        elseif c == "[" then
            local j = bracketEnd(src, i)
            atom(bracket(src:sub(i, j), icase), true)
            i = j + 1
        elseif c == "." then
            atom(".", true)
            i = i + 1
        elseif c == "*" or (ext and (c == "+" or c == "?")) then
            quantify(c)
            i = i + 1
        elseif ext and c == "{" then
            i = interval(i)
        elseif c == "^" and i == 1 then
            start = "^"
            i = i + 1
        elseif c == "$" and i == n then
            finish = "$"
            i = i + 1
        else
            atom(literal(c, icase), true)
            i = i + 1
        end
    end

    local parts = {start}
    for _, a in ipairs(atoms) do
        parts[#parts + 1] = a.text .. (a.quant or "")
    end
    parts[#parts + 1] = finish
    return table.concat(parts), start == "^"
end

--- Compiles patterns (any of them may match) into a matcher. Raises an
--- error message (like grep's) for a pattern it can't use.
---@param patterns string[]
---@param opts table|nil extended (-E), fixed (-F), icase (-i), word (-w), line (-x)
function regex.compile(patterns, opts)
    opts = opts or {}
    local icase = opts.icase
    local alts = {}
    for _, pattern in ipairs(patterns) do
        if opts.fixed then
            alts[#alts + 1] = {text = icase and pattern:lower() or pattern, plain = true}
        else
            for _, choice in ipairs(expand(pattern, opts.extended)) do
                local text, anchored = translate(choice, opts.extended, icase)
                if opts.line then
                    if not anchored then
                        text, anchored = "^" .. text, true
                    end
                    if not (text:sub(-1) == "$" and text:sub(-2, -2) ~= "%") then
                        text = text .. "$"
                    end
                end
                local ok, problem = pcall(string.find, "", text)
                if not ok then
                    error("this pattern can't be used: " .. tostring(problem):gsub("^.-:%d+: ", ""), 0)
                end
                alts[#alts + 1] = {text = text, anchored = anchored}
            end
        end
    end

    local matcher = {}

    local function accept(subject, s, e)
        if opts.line and (s ~= 1 or e ~= #subject) then
            return false
        end
        if opts.word then
            local before, after = subject:sub(s - 1, s - 1), subject:sub(e + 1, e + 1)
            if s > 1 and before:match("[%w_]") then
                return false
            end
            if after:match("[%w_]") then
                return false
            end
        end
        return true
    end

    --- Where the first match at or after `init` is: start, end (end < start
    --- for an empty match), or nil. The longest wins when two start together.
    function matcher:find(line, init)
        init = init or 1
        local subject = icase and line:lower() or line
        local best_s, best_e
        for _, alt in ipairs(alts) do
            local from = init
            while from <= #subject + 1 and not (alt.anchored and from > 1) do
                local s, e = subject:find(alt.text, from, alt.plain)
                if not s then
                    break
                end
                if accept(subject, s, e) then
                    if not best_s or s < best_s or (s == best_s and e > best_e) then
                        best_s, best_e = s, e
                    end
                    break
                end
                from = s + 1
            end
        end
        return best_s, best_e
    end

    --- True if the line has a match.
    function matcher:test(line)
        return self:find(line) ~= nil
    end

    return matcher
end

return regex
