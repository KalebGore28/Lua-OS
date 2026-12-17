-- lib/sh/expand.lua
-- Word expansion, as sh does it just before a command runs:
--
--   ~ and ~/path                 $HOME
--   $NAME ${NAME}                variables; $1..$9 ${10} $# $@ $* $? $$ $! $0
--   ${NAME:-word} ${NAME:=word}  a default (and := sets it)
--   ${NAME:+word} ${NAME:?msg}   word if set; an error if not
--   ${#NAME}                     the length
--   ${NAME#pat} ${NAME##pat}     cut the shortest / longest match from the start
--   ${NAME%pat} ${NAME%%pat}     ... from the end (${f%.lua} drops .lua)
--   $(command) `command`         what the command prints, last newlines cut
--   $((expression))              integer arithmetic (see arith below)
--   'text' "text" \c             quoting: no expansion / expansion but no
--                                splitting / one character as it is
-- then, for words outside quotes: splitting on spaces, and file names for
-- * ? [abc] (sorted; a pattern that matches nothing stays as it is).
--
-- `ctx` (lib/sh/exec.lua) gives variables and runs $(...).
local parse = require("sh/parse")
local files = require("files")

local expand = {}

local concat = table.concat

--- Raised for an expansion error (like ${X:?not set}): the command fails.
local function fail(message)
    error({sh_error = message}, 0)
end
expand.fail = fail

local MAGIC = "^$()%.[]*+-?"

local function luaEscape(text)
    return (text:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0"))
end

--- A glob pattern (from pieces {text, quoted}) as an anchored Lua pattern.
--- Unquoted * ? [...] are special; everything else is literal.
local function globToLua(pieces)
    local out = {}
    for _, piece in ipairs(pieces) do
        local text = piece.text
        if piece.quoted then
            out[#out + 1] = luaEscape(text)
        else
            local i = 1
            while i <= #text do
                local c = text:sub(i, i)
                if c == "*" then
                    out[#out + 1] = ".*"
                elseif c == "?" then
                    out[#out + 1] = "."
                elseif c == "[" and text:find("]", i + 2, true) then
                    local close = text:find("]", i + 2, true)
                    local body = text:sub(i + 1, close - 1)
                    local set = {"["}
                    if body:sub(1, 1) == "!" or body:sub(1, 1) == "^" then
                        set[#set + 1] = "^"
                        body = body:sub(2)
                    end
                    local j = 1
                    while j <= #body do
                        local d = body:sub(j, j)
                        if body:sub(j + 1, j + 1) == "-" and j + 2 <= #body then
                            set[#set + 1] = d .. "-" .. body:sub(j + 2, j + 2)
                            j = j + 3
                        else
                            set[#set + 1] = d:match("%w") and d or "%" .. d
                            j = j + 1
                        end
                    end
                    set[#set + 1] = "]"
                    out[#out + 1] = concat(set)
                    i = close
                elseif c == "\\" and i < #text then
                    out[#out + 1] = luaEscape(text:sub(i + 1, i + 1))
                    i = i + 1
                else
                    out[#out + 1] = luaEscape(c)
                end
                i = i + 1
            end
        end
    end
    return "^" .. concat(out) .. "$"
end
expand.globToLua = globToLua

--- True if an unquoted piece has a glob character.
local function hasGlob(pieces)
    for _, piece in ipairs(pieces) do
        if not piece.quoted and piece.text:find("[%*%?%[]") then
            return true
        end
    end
    return false
end

---------------------------------------------------------------------------
-- Arithmetic: $(( )). Integers; + - * / % ** << >> & | ^ ~ ! < <= > >= == !=
-- && || ?: ( ) and = += -= *= /= %= on variables. Names are variables
-- (empty or unset is 0).

local function arith(text, ctx)
    local tokens, pos = {}, 1
    local i = 1
    while i <= #text do
        local c = text:sub(i, i)
        if c:match("%s") then
            i = i + 1
        elseif c:match("%d") then
            local num = text:match("^0[xX]%x+", i) or text:match("^%d+", i)
            tokens[#tokens + 1] = {t = "num", v = math.floor(tonumber(num))}
            i = i + #num
        elseif c:match("[%a_]") then
            local name = text:match("^[%a_][%w_]*", i)
            tokens[#tokens + 1] = {t = "name", v = name}
            i = i + #name
        else
            local op = text:match("^%*%*=?", i) or text:match("^<<=?", i) or text:match("^>>=?", i) or
                           text:match("^[<>=!]=", i) or text:match("^&&", i) or text:match("^||", i) or
                           text:match("^[%+%-%*/%%&|%^]=", i) or text:match("^%+%+", i) or text:match("^%-%-", i) or
                           text:match("^[%+%-%*/%%<>!~&|%^%?:%(%)=]", i)
            if not op then
                fail("syntax error in expression (error token is \"" .. text:sub(i) .. "\")")
            end
            tokens[#tokens + 1] = {t = "op", v = op}
            i = i + #op
        end
    end
    tokens[#tokens + 1] = {t = "eof"}

    local function peek()
        return tokens[pos]
    end
    local function take()
        pos = pos + 1
        return tokens[pos - 1]
    end
    local function isOp(v)
        return peek().t == "op" and peek().v == v
    end
    local function var(name)
        local value = ctx:get(name)
        if value == nil or value == "" then
            return 0
        end
        local n = tonumber(value)
        if not n then
            return arith(value, ctx) -- a variable may hold an expression
        end
        return math.floor(n)
    end
    local function int(x)
        if x >= 0 then
            return math.floor(x)
        end
        return -math.floor(-x)
    end
    local function truth(x)
        return x ~= 0 and 1 or 0
    end

    local binary -- forward
    local function unary()
        local token = peek()
        if token.t == "op" then
            if token.v == "-" then
                take()
                return -unary()
            elseif token.v == "+" then
                take()
                return unary()
            elseif token.v == "!" then
                take()
                return unary() == 0 and 1 or 0
            elseif token.v == "~" then
                take()
                return -unary() - 1
            elseif token.v == "(" then
                take()
                local value = binary(0)
                if not isOp(")") then
                    fail("syntax error in expression: missing `)'")
                end
                take()
                return value
            elseif token.v == "++" or token.v == "--" then
                take()
                local name = take()
                if name.t ~= "name" then
                    fail("syntax error in expression: " .. token.v .. " needs a variable")
                end
                local value = var(name.v) + (token.v == "++" and 1 or -1)
                ctx:set(name.v, tostring(value))
                return value
            end
        elseif token.t == "num" then
            take()
            return token.v
        elseif token.t == "name" then
            take()
            local after = peek()
            if after.t == "op" and (after.v == "++" or after.v == "--") then
                take()
                local value = var(token.v)
                ctx:set(token.v, tostring(value + (after.v == "++" and 1 or -1)))
                return value
            end
            if after.t == "op" and after.v:match("^[%+%-%*/%%&|%^]?=$") and after.v ~= "==" or
                (after.t == "op" and (after.v == "<<=" or after.v == ">>=" or after.v == "**=")) then
                take()
                local value = binary(0)
                if after.v ~= "=" then
                    local op = after.v:sub(1, -2)
                    local current = var(token.v)
                    if (op == "/" or op == "%") and value == 0 then
                        fail("division by 0")
                    end
                    value = ({
                        ["+"] = current + value, ["-"] = current - value, ["*"] = current * value,
                        ["/"] = op == "/" and int(current / value) or 0, ["%"] = op == "%" and math.fmod(current, value) or 0,
                        ["&"] = 0, ["|"] = 0, ["^"] = 0, ["**"] = math.floor(current ^ value),
                        ["<<"] = current * 2 ^ value, [">>"] = math.floor(current / 2 ^ value)
                    })[op]
                end
                ctx:set(token.v, tostring(math.floor(value)))
                return math.floor(value)
            end
            return var(token.v)
        end
        if token.t == "eof" then
            fail("syntax error: operand expected")
        end
        fail("syntax error: operand expected (error token is \"" .. tostring(token.v) .. "\")")
    end

    -- Precedence, lowest first.
    local LEVELS = {
        {"||"}, {"&&"}, {"|"}, {"^"}, {"&"}, {"==", "!="}, {"<", "<=", ">", ">="}, {"<<", ">>"}, {"+", "-"},
        {"*", "/", "%"}, {"**"}
    }
    local LEVEL = {}
    for level, ops in ipairs(LEVELS) do
        for _, op in ipairs(ops) do
            LEVEL[op] = level
        end
    end

    local function apply(op, a, b)
        if op == "+" then
            return a + b
        elseif op == "-" then
            return a - b
        elseif op == "*" then
            return a * b
        elseif op == "/" or op == "%" then
            if b == 0 then
                fail("division by 0 (error token is \"" .. tostring(b) .. "\")")
            end
            if op == "/" then
                return int(a / b)
            end
            return math.floor(math.fmod(a, b))
        elseif op == "**" then
            return math.floor(a ^ b)
        elseif op == "<<" then
            return math.floor(a * 2 ^ b)
        elseif op == ">>" then
            return math.floor(a / 2 ^ b)
        elseif op == "<" then
            return truth(a < b and 1 or 0)
        elseif op == "<=" then
            return a <= b and 1 or 0
        elseif op == ">" then
            return a > b and 1 or 0
        elseif op == ">=" then
            return a >= b and 1 or 0
        elseif op == "==" then
            return a == b and 1 or 0
        elseif op == "!=" then
            return a ~= b and 1 or 0
        elseif op == "&&" then
            return (a ~= 0 and b ~= 0) and 1 or 0
        elseif op == "||" then
            return (a ~= 0 or b ~= 0) and 1 or 0
        end
        -- & | ^ on integers without the bit library (Lua 5.4 has the
        -- operators, LuaJIT doesn't): bit by bit.
        local result, bit = 0, 1
        a, b = math.floor(a), math.floor(b)
        if a < 0 or b < 0 then
            fail("bitwise operators need numbers 0 or more")
        end
        while a > 0 or b > 0 do
            local x, y = a % 2, b % 2
            local r
            if op == "&" then
                r = (x == 1 and y == 1) and 1 or 0
            elseif op == "|" then
                r = (x == 1 or y == 1) and 1 or 0
            else
                r = x ~= y and 1 or 0
            end
            result = result + r * bit
            bit, a, b = bit * 2, math.floor(a / 2), math.floor(b / 2)
        end
        return result
    end

    binary = function(min)
        local left = unary()
        while true do
            local token = peek()
            local level = token.t == "op" and LEVEL[token.v]
            if not level or level < min then
                break
            end
            take()
            -- ** groups to the right; the rest to the left.
            local right = binary(token.v == "**" and level or level + 1)
            left = apply(token.v, left, right)
        end
        -- a ? b : c, the lowest of all
        if min == 0 and isOp("?") then
            take()
            local yes = binary(0)
            if not isOp(":") then
                fail("syntax error in expression: `:' expected")
            end
            take()
            local no = binary(0)
            left = left ~= 0 and yes or no
        end
        return left
    end

    if peek().t == "eof" then
        return 0
    end
    local value = binary(0)
    if peek().t ~= "eof" then
        fail("syntax error in expression (error token is \"" .. tostring(peek().v) .. "\")")
    end
    return value
end
expand.arith = arith

---------------------------------------------------------------------------
-- Walking a word.

--- The value of a special or positional parameter, or a variable.
local function param(ctx, name)
    if name == "?" then
        return tostring(ctx.status or 0)
    elseif name == "#" then
        return tostring(#ctx.positional)
    elseif name == "$" then
        return tostring(ctx.pid or 0)
    elseif name == "!" then
        return ctx.lastBg and tostring(ctx.lastBg) or ""
    elseif name == "-" then
        return (ctx.options.e and "e" or "") .. (ctx.options.x and "x" or "")
    elseif name == "@" or name == "*" then
        return concat(ctx.positional, " ")
    elseif name:match("^%d+$") then
        local n = tonumber(name)
        if n == 0 then
            return ctx.positional[0] or "sh"
        end
        return ctx.positional[n]
    end
    return ctx:get(name)
end

--- Removes the shortest or longest match of a glob from the start or end.
local function trim(value, pieces, fromEnd, longest)
    local pattern = globToLua(pieces)
    if fromEnd then
        local from, to, step = #value + 1, 1, -1
        if longest then
            from, to, step = 1, #value + 1, 1
        end
        for k = from, to, step do
            if value:sub(k):match(pattern) then
                return value:sub(1, k - 1)
            end
        end
    else
        local from, to, step = 0, #value, 1
        if longest then
            from, to, step = #value, 0, -1
        end
        for k = from, to, step do
            if value:sub(1, k):match(pattern) then
                return value:sub(k + 1)
            end
        end
    end
    return value
end

local walk -- forward

--- ${...}: its text between the braces.
local function braced(ctx, body, quoted)
    if body:sub(1, 1) == "#" and #body > 1 then
        local value = param(ctx, body:sub(2))
        return tostring(#(value or ""))
    end
    local name, rest = body:match("^([%a_][%w_]*)(.*)$")
    if not name then
        name, rest = body:match("^(%d+)(.*)$")
    end
    if not name then
        name, rest = body:match("^([%?#%$!%-@%*])(.*)$")
    end
    if not name then
        fail("${" .. body .. "}: bad substitution")
    end
    local value = param(ctx, name)
    if rest == "" then
        return value or ""
    end
    local op, word = rest:match("^(:?[%-=%+%?])(.*)$")
    if op then
        local unset = value == nil or (op:sub(1, 1) == ":" and value == "")
        local kind = op:sub(-1)
        local function wordValue()
            local pieces = {}
            walk(word, ctx, pieces, quoted)
            local parts = {}
            for _, piece in ipairs(pieces) do
                parts[#parts + 1] = piece.text or ""
            end
            return concat(parts)
        end
        if kind == "-" then
            return unset and wordValue() or value
        elseif kind == "=" then
            if unset then
                if not name:match("^[%a_]") then
                    fail("$" .. name .. ": cannot assign in this way")
                end
                value = wordValue()
                ctx:set(name, value)
            end
            return value
        elseif kind == "+" then
            return unset and "" or wordValue()
        else -- ?
            if unset then
                local message = word ~= "" and wordValue() or "parameter null or not set"
                fail(name .. ": " .. message)
            end
            return value
        end
    end
    local cut, pat = rest:match("^(##?)(.*)$")
    if not cut then
        cut, pat = rest:match("^(%%%%?)(.*)$")
    end
    if cut then
        local pieces = {}
        walk(pat, ctx, pieces, false)
        return trim(value or "", pieces, cut:sub(1, 1) == "%", #cut == 2)
    end
    fail("${" .. body .. "}: bad substitution")
end

--- Walks a word's text and adds pieces to `out`:
---   {text, quoted, split}  split: an unquoted expansion (split on spaces)
---   {brk = true}           a field break ("$@" in quotes)
---   {at_empty = true}      "$@" with no arguments (makes no field)
walk = function(raw, ctx, out, inDouble)
    local i, n = 1, #raw
    local function add(text, quoted, split)
        out[#out + 1] = {text = text, quoted = quoted, split = split}
    end
    local function addExpansion(text)
        add(text, inDouble, not inDouble)
    end
    while i <= n do
        local c = raw:sub(i, i)
        if c == "'" and not inDouble then
            local close = parse.skipSingle(raw, i + 1) or n + 1
            add(raw:sub(i + 1, close - 1), true)
            i = close + 1
        elseif c == '"' and not inDouble then
            local close = parse.skipDouble(raw, i + 1) or n + 1
            local before = #out
            walk(raw:sub(i + 1, close - 1), ctx, out, true)
            if #out == before then
                add("", true) -- "" is an empty word, not nothing
            end
            i = close + 1
        elseif c == "\\" then
            local d = raw:sub(i + 1, i + 1)
            if d == "\n" then
                -- a continued line: nothing
            elseif inDouble and not d:match('[%$`"\\]') then
                add("\\" .. d, true)
            else
                add(d, true)
            end
            i = i + 2
        elseif c == "`" then
            local close = parse.skipBackquote(raw, i + 1) or n + 1
            local code = raw:sub(i + 1, close - 1):gsub("\\([%$`\\])", "%1")
            addExpansion(ctx:capture(code))
            i = close + 1
        elseif c == "$" then
            local d = raw:sub(i + 1, i + 1)
            if raw:sub(i + 1, i + 2) == "((" then
                local close = parse.skipParen(raw, i + 2)
                if close and raw:sub(close - 1, close) == "))" and close - 1 > i + 2 then
                    -- $(( expr )): expand $ inside, then compute.
                    local inner = {}
                    walk(raw:sub(i + 3, close - 2), ctx, inner, true)
                    local parts = {}
                    for _, piece in ipairs(inner) do
                        parts[#parts + 1] = piece.text or ""
                    end
                    addExpansion(tostring(arith(concat(parts), ctx)))
                    i = close + 1
                else
                    close = parse.skipParen(raw, i + 2) or n
                    addExpansion(ctx:capture(raw:sub(i + 2, close - 1)))
                    i = close + 1
                end
            elseif d == "(" then
                local close = parse.skipParen(raw, i + 2) or n + 1
                addExpansion(ctx:capture(raw:sub(i + 2, close - 1)))
                i = close + 1
            elseif d == "{" then
                local close = parse.skipBrace(raw, i + 2) or n + 1
                addExpansion(braced(ctx, raw:sub(i + 2, close - 1), inDouble))
                i = close + 1
            elseif d == "@" and inDouble then
                local args = ctx.positional
                if #args == 0 then
                    out[#out + 1] = {at_empty = true, quoted = true, text = ""}
                end
                for k = 1, #args do
                    add(args[k], true)
                    if k < #args then
                        out[#out + 1] = {brk = true}
                    end
                end
                i = i + 2
            elseif d:match("[%?#%$!%-@%*%d]") and d ~= "" then
                addExpansion(param(ctx, d) or "")
                i = i + 2
            elseif d:match("[%a_]") then
                local name = raw:match("^[%a_][%w_]*", i + 1)
                addExpansion(ctx:get(name) or "")
                i = i + 1 + #name
            else
                add("$", inDouble)
                i = i + 1
            end
        elseif c == "~" and i == 1 and not inDouble then
            local rest = raw:match("^~([^/]*)", i)
            if rest == "" then
                add(ctx:get("HOME") or "~", true)
                i = i + 1
            else
                add("~", false)
                i = i + 1
            end
        else
            -- Plain text up to the next special character.
            local text = raw:match(inDouble and "^[^\\%$`]+" or "^[^'\"\\%$`]+", i) or c
            add(text, inDouble)
            i = i + #text
        end
    end
end

--- File names matching a field with unquoted * ? or [ ], sorted.
local function glob(pieces, ctx)
    -- One entry per character, to split the pattern at "/".
    local chars = {}
    for _, piece in ipairs(pieces) do
        for k = 1, #piece.text do
            chars[#chars + 1] = {text = piece.text:sub(k, k), quoted = piece.quoted}
        end
    end
    local parts, current = {}, {}
    for _, ch in ipairs(chars) do
        if ch.text == "/" then
            parts[#parts + 1] = current
            current = {}
        else
            current[#current + 1] = ch
        end
    end
    parts[#parts + 1] = current

    local absolute = #parts[1] == 0 and #parts > 1
    local results = {absolute and "" or false} -- false: relative, nothing yet
    for index, part in ipairs(parts) do
        if not (absolute and index == 1) then
            local text = {}
            for _, ch in ipairs(part) do
                text[#text + 1] = ch.text
            end
            text = concat(text)
            local next_results = {}
            if hasGlob(part) then
                local pattern = globToLua(part)
                local dot = part[1] and part[1].text == "."
                for _, base in ipairs(results) do
                    local dir = base == false and ctx:resolve(".") or ctx:resolve(base == "" and "/" or base)
                    for _, name in ipairs(files.list(dir)) do
                        if (dot or name:sub(1, 1) ~= ".") and name:match(pattern) then
                            next_results[#next_results + 1] = base == false and name or base .. "/" .. name
                        end
                    end
                end
            else
                for _, base in ipairs(results) do
                    next_results[#next_results + 1] = base == false and text or base .. "/" .. text
                end
            end
            results = next_results
        end
    end
    local found = {}
    for _, path in ipairs(results) do
        if path ~= false and filesystem.exists(ctx:resolve(path == "" and "/" or path)) then
            found[#found + 1] = path
        end
    end
    table.sort(found)
    return found
end

--- Expands a word into fields (words): splitting and file names included.
function expand.fields(raw, ctx)
    local pieces = {}
    walk(raw, ctx, pieces, false)
    local fields = {}
    local current, started = {}, false
    local function finish()
        if started then
            local only_at_empty = #current > 0
            for _, piece in ipairs(current) do
                if not piece.at_empty then
                    only_at_empty = false
                end
            end
            if not only_at_empty then
                fields[#fields + 1] = current
            end
        end
        current, started = {}, false
    end
    for _, piece in ipairs(pieces) do
        if piece.brk then
            finish()
            started = true
        elseif piece.split then
            -- Unquoted expansion: spaces separate fields.
            local text = piece.text
            local k = 1
            while k <= #text do
                local space = text:find("%s", k)
                if not space then
                    current[#current + 1] = {text = text:sub(k), quoted = false, expanded = true}
                    started = true
                    break
                end
                if space > k then
                    current[#current + 1] = {text = text:sub(k, space - 1), quoted = false, expanded = true}
                    started = true
                end
                finish()
                k = text:find("%S", space) or #text + 1
            end
        else
            current[#current + 1] = piece
            started = true
        end
    end
    finish()

    local words = {}
    for _, field in ipairs(fields) do
        local matches = hasGlob(field) and glob(field, ctx) or {}
        if #matches > 0 then
            for _, name in ipairs(matches) do
                words[#words + 1] = name
            end
        else
            local parts = {}
            for _, piece in ipairs(field) do
                parts[#parts + 1] = piece.text
            end
            words[#words + 1] = concat(parts)
        end
    end
    return words
end

--- Expands a word into one string: no splitting, no file names (for
--- NAME=value, case words, redirection targets).
function expand.string(raw, ctx)
    local pieces = {}
    walk(raw, ctx, pieces, false)
    local parts = {}
    for _, piece in ipairs(pieces) do
        if piece.brk then
            parts[#parts + 1] = " "
        else
            parts[#parts + 1] = piece.text or ""
        end
    end
    return concat(parts)
end

--- Expands a case pattern into an anchored Lua pattern.
function expand.pattern(raw, ctx)
    local pieces = {}
    walk(raw, ctx, pieces, false)
    local clean = {}
    for _, piece in ipairs(pieces) do
        if not piece.brk then
            clean[#clean + 1] = {text = piece.text or "", quoted = piece.quoted and not piece.split}
        end
    end
    return globToLua(clean)
end

return expand
