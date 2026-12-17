-- lib/sh/parse.lua
-- The shell language, read into a tree: the POSIX sh grammar, mostly.
--
--   local tree, err, incomplete = parse.parse(source)
--
-- `incomplete` is true when the text stops in the middle of something (an
-- open quote, "if" without "fi", a line ending in | or &&): the
-- interactive shell then asks for another line, as bash does with "> ".
--
-- Nodes:
--   list      {type, items = {{node = andor, background = bool}}}
--   andor     {type, first = pipeline, rest = {{op = "&&"|"||", pipeline}}}
--   pipeline  {type, bang = bool, commands = {command...}}
--   simple    {type, assigns = {{name, value = word}}, words = {word}, redirs}
--   if        {type, clauses = {{cond = list, body = list}}, otherwise = list, redirs}
--   loop      {type, until_ = bool, cond = list, body = list, redirs}
--   for       {type, name, words = {word} or nil (for "$@"), body = list, redirs}
--   case      {type, word, items = {{patterns = {word}, body = list}}, redirs}
--   group     {type, body = list, redirs}         { list; }
--   subshell  {type, body = list, redirs}         ( list )
--   function  {type, name, body = command}         name() { list; }
-- A word is its text as typed, quotes and all: lib/sh/expand.lua expands
-- it when the command runs. A redirection is {fd, op, target = word}, op
-- one of < > >> >& <&.
local parse = {}

local KEYWORDS = {
    ["if"] = true, ["then"] = true, ["elif"] = true, ["else"] = true, ["fi"] = true, ["do"] = true,
    ["done"] = true, ["case"] = true, ["esac"] = true, ["while"] = true, ["until"] = true, ["for"] = true,
    ["in"] = true, ["{"] = true, ["}"] = true, ["!"] = true
}
-- Words that end a list (what comes after the list in if, while, case...).
local ENDS = {["then"] = true, ["elif"] = true, ["else"] = true, ["fi"] = true, ["do"] = true, ["done"] = true,
              ["esac"] = true, ["}"] = true}
local OPERATORS = {"&&", "||", ";;", ">>", "<&", ">&", ";", "&", "|", "(", ")", "<", ">"}

parse.KEYWORDS = KEYWORDS

--- Raised (as a table) for a syntax error; incomplete means "more text
--- would fix it".
local function fail(message, incomplete)
    error({sh_syntax = message, incomplete = incomplete}, 0)
end

-- Scanning helpers: each takes the text and the position just after an
-- opening character, and returns the position of the closing one, or nil
-- if the text ends first. lib/sh/expand.lua uses them too.

--- After ': the closing '.
function parse.skipSingle(src, i)
    return src:find("'", i, true)
end

--- After `: the closing `.
function parse.skipBackquote(src, i)
    while i <= #src do
        local c = src:sub(i, i)
        if c == "\\" then
            i = i + 2
        elseif c == "`" then
            return i
        else
            i = i + 1
        end
    end
    return nil
end

local skipParen, skipBrace

--- After ": the closing ".
function parse.skipDouble(src, i)
    while i <= #src do
        local c = src:sub(i, i)
        if c == "\\" then
            i = i + 2
        elseif c == '"' then
            return i
        elseif c == "`" then
            i = parse.skipBackquote(src, i + 1)
            if not i then
                return nil
            end
            i = i + 1
        elseif c == "$" and src:sub(i + 1, i + 1) == "(" then
            i = skipParen(src, i + 2)
            if not i then
                return nil
            end
            i = i + 1
        elseif c == "$" and src:sub(i + 1, i + 1) == "{" then
            i = skipBrace(src, i + 2)
            if not i then
                return nil
            end
            i = i + 1
        else
            i = i + 1
        end
    end
    return nil
end

--- After "(": the matching ")", skipping quotes and nested parentheses.
skipParen = function(src, i)
    local depth = 1
    while i <= #src do
        local c = src:sub(i, i)
        if c == "\\" then
            i = i + 2
        elseif c == "'" then
            i = parse.skipSingle(src, i + 1)
            if not i then
                return nil
            end
            i = i + 1
        elseif c == '"' then
            i = parse.skipDouble(src, i + 1)
            if not i then
                return nil
            end
            i = i + 1
        elseif c == "`" then
            i = parse.skipBackquote(src, i + 1)
            if not i then
                return nil
            end
            i = i + 1
        elseif c == "(" then
            depth = depth + 1
            i = i + 1
        elseif c == ")" then
            depth = depth - 1
            if depth == 0 then
                return i
            end
            i = i + 1
        else
            i = i + 1
        end
    end
    return nil
end
parse.skipParen = skipParen

--- After "${": the matching "}".
skipBrace = function(src, i)
    while i <= #src do
        local c = src:sub(i, i)
        if c == "\\" then
            i = i + 2
        elseif c == "'" then
            i = parse.skipSingle(src, i + 1)
            if not i then
                return nil
            end
            i = i + 1
        elseif c == '"' then
            i = parse.skipDouble(src, i + 1)
            if not i then
                return nil
            end
            i = i + 1
        elseif c == "$" and src:sub(i + 1, i + 1) == "{" then
            i = skipBrace(src, i + 2)
            if not i then
                return nil
            end
            i = i + 1
        elseif c == "}" then
            return i
        else
            i = i + 1
        end
    end
    return nil
end
parse.skipBrace = skipBrace

--- Splits source text into tokens: {t = "word", text}, {t = "op", text},
--- {t = "io", n} (the 2 of 2>), {t = "nl"}, then {t = "eof"}.
function parse.tokenize(src)
    local tokens = {}
    local i, n = 1, #src
    local function add(token)
        tokens[#tokens + 1] = token
    end
    while i <= n do
        local c = src:sub(i, i)
        if c == " " or c == "\t" or c == "\r" then
            i = i + 1
        elseif c == "\\" and src:sub(i + 1, i + 1) == "\n" then
            i = i + 2 -- a line continued
        elseif c == "#" then
            local stop = src:find("\n", i, true)
            i = stop or n + 1
        elseif c == "\n" then
            add({t = "nl"})
            i = i + 1
        else
            local op
            for _, candidate in ipairs(OPERATORS) do
                if src:sub(i, i + #candidate - 1) == candidate then
                    op = candidate
                    break
                end
            end
            if src:sub(i, i + 1) == "<<" then
                fail("here-documents (<<) are not supported yet")
            end
            if op then
                add({t = "op", text = op})
                i = i + #op
            else
                -- A word: up to a space or operator outside quotes.
                local start = i
                while i <= n do
                    local d = src:sub(i, i)
                    if d:match("[ \t\r\n;&|<>()]") then
                        break
                    elseif d == "\\" then
                        if i == n then
                            fail("unexpected end of file", true)
                        end
                        i = i + 2
                    elseif d == "'" then
                        i = parse.skipSingle(src, i + 1)
                        if not i then
                            fail("unexpected end of file while looking for matching `''", true)
                        end
                        i = i + 1
                    elseif d == '"' then
                        i = parse.skipDouble(src, i + 1)
                        if not i then
                            fail("unexpected end of file while looking for matching `\"'", true)
                        end
                        i = i + 1
                    elseif d == "`" then
                        i = parse.skipBackquote(src, i + 1)
                        if not i then
                            fail("unexpected end of file while looking for matching ``'", true)
                        end
                        i = i + 1
                    elseif d == "$" and src:sub(i + 1, i + 1) == "(" then
                        i = skipParen(src, i + 2)
                        if not i then
                            fail("unexpected end of file while looking for matching `)'", true)
                        end
                        i = i + 1
                    elseif d == "$" and src:sub(i + 1, i + 1) == "{" then
                        i = skipBrace(src, i + 2)
                        if not i then
                            fail("unexpected end of file while looking for matching `}'", true)
                        end
                        i = i + 1
                    else
                        i = i + 1
                    end
                end
                local text = src:sub(start, i - 1)
                local next_char = src:sub(i, i)
                if text:match("^%d$") and (next_char == ">" or next_char == "<") then
                    add({t = "io", n = tonumber(text)}) -- the 2 in 2>
                else
                    add({t = "word", text = text})
                end
            end
        end
    end
    add({t = "eof"})
    return tokens
end

--- The parser over a token list.
local function parser(tokens)
    local pos = 1
    local P = {}

    local function peek(k)
        return tokens[pos + (k or 0)]
    end
    local function take()
        local token = tokens[pos]
        pos = pos + 1
        return token
    end
    local function isOp(token, text)
        return token.t == "op" and (text == nil or token.text == text)
    end
    local function isWord(token, text)
        return token.t == "word" and token.text == text
    end
    local function describe(token)
        if token.t == "eof" then
            return "end of file"
        elseif token.t == "nl" then
            return "newline"
        elseif token.t == "io" then
            return tostring(token.n)
        end
        return token.text
    end
    local function unexpected(token)
        if token.t == "eof" then
            fail("syntax error: unexpected end of file", true)
        end
        fail("syntax error near unexpected token `" .. describe(token) .. "'")
    end
    local function linebreak()
        while peek().t == "nl" do
            take()
        end
    end
    local function expect(word)
        local token = peek()
        if isWord(token, word) then
            return take()
        end
        unexpected(token)
    end

    --- True if the next token ends a list.
    local function atListEnd()
        local token = peek()
        return token.t == "eof" or isOp(token, ")") or isOp(token, ";;") or
                   (token.t == "word" and ENDS[token.text] == true)
    end

    function P.list()
        local items = {}
        linebreak()
        while not atListEnd() do
            local node = P.andor()
            local item = {node = node, background = false}
            items[#items + 1] = item
            local token = peek()
            if isOp(token, ";") or isOp(token, "&") then
                take()
                item.background = token.text == "&"
                linebreak()
            elseif token.t == "nl" then
                linebreak()
            else
                break
            end
        end
        return {type = "list", items = items}
    end

    function P.andor()
        local node = {type = "andor", first = P.pipeline(), rest = {}}
        while isOp(peek(), "&&") or isOp(peek(), "||") do
            local op = take().text
            linebreak()
            node.rest[#node.rest + 1] = {op = op, pipeline = P.pipeline()}
        end
        return node
    end

    function P.pipeline()
        local node = {type = "pipeline", bang = false, commands = {}}
        if isWord(peek(), "!") then
            take()
            node.bang = true
        end
        node.commands[1] = P.command()
        while isOp(peek(), "|") do
            take()
            linebreak()
            node.commands[#node.commands + 1] = P.command()
        end
        return node
    end

    local function redirect()
        local fd
        if peek().t == "io" then
            fd = take().n
        end
        local op = take()
        local target = peek()
        if target.t ~= "word" then
            unexpected(target)
        end
        take()
        local r = {fd = fd, op = op.text, target = target.text}
        if not fd then
            r.fd = (op.text == "<" or op.text == "<&") and 0 or 1
        end
        if op.text == ">&" or op.text == "<&" then
            local dup = tonumber(target.text)
            if not dup then
                fail("syntax error: " .. target.text .. ": only >&1 and >&2 are supported")
            end
            r.dup = dup
        end
        return r
    end

    local function isRedirect(token)
        return token.t == "io" or
                   (token.t == "op" and (token.text == "<" or token.text == ">" or token.text == ">>" or token.text ==
                       ">&" or token.text == "<&"))
    end

    local function redirects(node)
        node.redirs = node.redirs or {}
        while isRedirect(peek()) do
            node.redirs[#node.redirs + 1] = redirect()
        end
        return node
    end

    function P.command()
        local token = peek()
        if token.t == "eof" then
            fail("syntax error: unexpected end of file", true)
        end
        if token.t == "word" then
            local w = token.text
            if w == "if" then
                return redirects(P.ifClause())
            elseif w == "while" or w == "until" then
                return redirects(P.loop())
            elseif w == "for" then
                return redirects(P.forClause())
            elseif w == "case" then
                return redirects(P.caseClause())
            elseif w == "{" then
                take()
                local body = P.list()
                expect("}")
                return redirects({type = "group", body = body})
            elseif ENDS[w] or w == "in" then
                unexpected(token)
            end
            -- name() { ...; }
            if isOp(peek(1), "(") and isOp(peek(2), ")") then
                if not w:match("^[%a_][%w_%-%.]*$") then
                    fail("`" .. w .. "': not a valid function name")
                end
                take()
                take()
                take()
                linebreak()
                local body = P.command()
                return {type = "function", name = w, body = body}
            end
        elseif isOp(token, "(") then
            take()
            local body = P.list()
            if not isOp(peek(), ")") then
                unexpected(peek())
            end
            take()
            return redirects({type = "subshell", body = body})
        end
        return P.simple()
    end

    function P.simple()
        local node = {type = "simple", assigns = {}, words = {}, redirs = {}}
        while true do
            local token = peek()
            if isRedirect(token) then
                node.redirs[#node.redirs + 1] = redirect()
            elseif token.t == "word" then
                local name, value = token.text:match("^([%a_][%w_]*)=(.*)$")
                if name and #node.words == 0 then
                    node.assigns[#node.assigns + 1] = {name = name, value = value}
                else
                    node.words[#node.words + 1] = token.text
                end
                take()
            else
                break
            end
        end
        if #node.words == 0 and #node.assigns == 0 and #node.redirs == 0 then
            unexpected(peek())
        end
        return node
    end

    function P.ifClause()
        take() -- if
        local node = {type = "if", clauses = {}}
        local cond = P.list()
        expect("then")
        node.clauses[1] = {cond = cond, body = P.list()}
        while isWord(peek(), "elif") do
            take()
            local c = P.list()
            expect("then")
            node.clauses[#node.clauses + 1] = {cond = c, body = P.list()}
        end
        if isWord(peek(), "else") then
            take()
            node.otherwise = P.list()
        end
        expect("fi")
        return node
    end

    function P.loop()
        local node = {type = "loop", until_ = take().text == "until"}
        node.cond = P.list()
        expect("do")
        node.body = P.list()
        expect("done")
        return node
    end

    function P.forClause()
        take() -- for
        local name = peek()
        if name.t ~= "word" then
            unexpected(name)
        end
        if not name.text:match("^[%a_][%w_]*$") then
            fail("`" .. name.text .. "': not a valid identifier")
        end
        take()
        local node = {type = "for", name = name.text}
        linebreak()
        if isWord(peek(), "in") then
            take()
            node.words = {}
            while peek().t == "word" do
                node.words[#node.words + 1] = take().text
            end
            if isOp(peek(), ";") or peek().t == "nl" then
                take()
            elseif peek().t ~= "eof" then
                unexpected(peek())
            end
        elseif isOp(peek(), ";") then
            take()
        end
        linebreak()
        expect("do")
        node.body = P.list()
        expect("done")
        return node
    end

    function P.caseClause()
        take() -- case
        local word = peek()
        if word.t ~= "word" then
            unexpected(word)
        end
        take()
        local node = {type = "case", word = word.text, items = {}}
        linebreak()
        expect("in")
        linebreak()
        while not isWord(peek(), "esac") do
            if peek().t == "eof" then
                fail("syntax error: unexpected end of file", true)
            end
            if isOp(peek(), "(") then
                take()
            end
            local item = {patterns = {}}
            while true do
                local pattern = peek()
                if pattern.t ~= "word" then
                    unexpected(pattern)
                end
                item.patterns[#item.patterns + 1] = take().text
                if isOp(peek(), "|") then
                    take()
                else
                    break
                end
            end
            if not isOp(peek(), ")") then
                unexpected(peek())
            end
            take()
            item.body = P.list()
            node.items[#node.items + 1] = item
            if isOp(peek(), ";;") then
                take()
                linebreak()
            elseif not isWord(peek(), "esac") then
                unexpected(peek())
            end
        end
        take() -- esac
        return node
    end

    function P.program()
        local tree = P.list()
        local token = peek()
        if token.t ~= "eof" then
            unexpected(token)
        end
        return tree
    end

    return P
end

--- Parses source text. Returns the tree, or nil, an error message (like
--- bash's) and whether more text could complete it.
function parse.parse(src)
    local ok, result = pcall(function()
        return parser(parse.tokenize(src)).program()
    end)
    if ok then
        return result
    end
    if type(result) == "table" and result.sh_syntax then
        return nil, result.sh_syntax, result.incomplete == true
    end
    error(result, 0)
end

return parse
