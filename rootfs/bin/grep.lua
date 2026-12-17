-- bin/grep.lua
-- grep [OPTION]... PATTERNS [FILE]...   prints lines that match, like GNU grep.
--
-- Reads the FILEs, or standard input (a pipe: "dmesg | grep sound"). The
-- patterns are regular expressions (see lib/regex.lua for what works);
-- -F takes them as plain text. Matches are coloured on the screen, as
-- with Arch's grep --color=auto.
--
-- Exit status: 0 if a line was selected, 1 if none, 2 on an error.
-- -h is --help, as in every Lua-OS command: --no-filename is long only.
local command = require("command")
local input = require("input")
local regex = require("regex")
local files = require("files")

local grep = command("grep", "Print lines that match patterns.",
    "PATTERNS can be several patterns on separate lines, or given with -e. With no FILE, read standard input " ..
        "(with -r, the current folder).")
grep:argument("args", "PATTERNS, then FILEs."):args("*")
grep:option("-e --regexp", "Use PATTERNS for matching (may be repeated)."):count("*"):argname("PATTERNS")
grep:flag("-E --extended-regexp", "PATTERNS are extended regular expressions.")
grep:flag("-F --fixed-strings", "PATTERNS are plain text.")
grep:flag("-G --basic-regexp", "PATTERNS are basic regular expressions (the default).")
grep:flag("-i --ignore-case", "Ignore case.")
grep:flag("-v --invert-match", "Select lines that don't match.")
grep:flag("-w --word-regexp", "Match only whole words.")
grep:flag("-x --line-regexp", "Match only whole lines.")
grep:flag("-c --count", "Print only the number of selected lines per file.")
grep:flag("-l --files-with-matches", "Print only the names of files with selected lines.")
grep:flag("-L --files-without-match", "Print only the names of files without selected lines.")
grep:flag("-o --only-matching", "Print only the matching parts, each on its own line.")
grep:flag("-q --quiet --silent", "Print nothing; exit 0 at the first match.")
grep:flag("-s --no-messages", "Don't print errors about missing or unreadable files.")
grep:flag("-n --line-number", "Print the line number before each line.")
grep:flag("-H --with-filename", "Print the file name before each line.")
grep:flag("--no-filename", "Never print file names.")
grep:flag("-r -R --recursive", "Search folders and everything in them.")
grep:option("-m --max-count", "Stop after NUM selected lines (per file)."):argname("NUM"):convert(tonumber)
grep:option("--color --colour", "Colour matches: always, never or auto (on the screen)."):args("?"):argname("WHEN")

--- Every file under `path`, sorted, for -r.
local function walk(path, shown, into, tick)
    for _, name in ipairs(files.list(path)) do
        local child, label = files.join(path, name), shown == "" and name or files.join(shown, name)
        if filesystem.isDir(child) then
            walk(child, label, into, tick)
        else
            into[#into + 1] = label
        end
    end
    return into
end

function grep.run(opts, shell)
    local args = opts.args
    local patterns = {}
    if #opts.regexp > 0 then
        for _, list in ipairs(opts.regexp) do
            for p in (list .. "\n"):gmatch("(.-)\n") do
                patterns[#patterns + 1] = p
            end
        end
    else
        local first = table.remove(args, 1)
        if not first then
            shell.eprint("Usage: grep [OPTION]... PATTERNS [FILE]...")
            shell.eprint("Try 'grep --help' for more information.")
            return 2
        end
        for p in (first .. "\n"):gmatch("(.-)\n") do
            patterns[#patterns + 1] = p
        end
    end

    local ok, matcher = pcall(regex.compile, patterns, {
        extended = opts.extended_regexp,
        fixed = opts.fixed_strings,
        icase = opts.ignore_case,
        word = opts.word_regexp,
        line = opts.line_regexp
    })
    if not ok then
        shell.eprint("grep: " .. tostring(matcher))
        return 2
    end

    local color_when = opts.color and (opts.color[1] or "auto") or "auto"
    if color_when ~= "always" and color_when ~= "never" and color_when ~= "auto" then
        shell.eprint("grep: invalid argument '" .. color_when .. "' for '--color'")
        shell.eprint("Valid arguments are: 'always', 'never', 'auto'")
        return 2
    end
    local color = color_when == "always" or (color_when == "auto" and shell.isatty())
    local C = shell.colors
    local FG = C.white

    -- The files to search.
    local names = {}
    local status = 1
    local errors, listed = false, false
    local function problem(message)
        errors = true
        if not opts.no_messages then
            shell.eprint("grep: " .. message)
        end
    end
    if opts.recursive then
        for _, name in ipairs(#args > 0 and args or {"."}) do
            local path = shell.resolve(name)
            if name ~= "-" and filesystem.isDir(path) then
                walk(path, #args == 0 and "" or name:gsub("/+$", ""), names)
            else
                names[#names + 1] = name
            end
        end
    else
        names = input.names(args)
    end
    local show_names = (#names > 1 or opts.recursive) and not opts.no_filename
    if opts.with_filename then
        show_names = true
    end

    local function prefix(spans, name, number, sep)
        if show_names then
            spans[#spans + 1] = {name, color and C.magenta or FG}
            spans[#spans + 1] = {sep, color and C.cyan or FG}
        end
        if number then
            spans[#spans + 1] = {tostring(number), color and C.green or FG}
            spans[#spans + 1] = {sep, color and C.cyan or FG}
        end
        return spans
    end

    --- The matching parts of a line: {start, end} pairs, empty ones skipped.
    local function matches(line)
        local found, init = {}, 1
        while init <= #line do
            local s, e = matcher:find(line, init)
            if not s then
                break
            end
            if e >= s then
                found[#found + 1] = {s, e}
                init = e + 1
            else
                init = s + 1
            end
        end
        return found
    end

    for _, name in ipairs(names) do
        local reader, err = input.open(shell, name)
        if not reader then
            problem(err)
        else
            local label = reader.name
            local binary = reader.data and reader.data:find("\0", 1, true)
            local count, number = 0, 0
            while true do
                if opts.max_count and count >= opts.max_count then
                    break
                end
                local line = reader.next()
                if not line then
                    break
                end
                number = number + 1
                local selected = matcher:find(line) ~= nil
                if opts.invert_match then
                    selected = not selected
                end
                if selected then
                    count = count + 1
                    status = 0
                    if opts.quiet then
                        return 0
                    end
                    if opts.files_with_matches or opts.files_without_match then
                        break
                    end
                    if binary then
                        if not opts.count then
                            shell.eprint("grep: " .. label .. ": binary file matches")
                            break
                        end
                    elseif not opts.count then
                        local n = opts.line_number and number or nil
                        if opts.only_matching then
                            if not opts.invert_match then
                                for _, m in ipairs(matches(line)) do
                                    local spans = prefix({}, label, n, ":")
                                    spans[#spans + 1] = {line:sub(m[1], m[2]), color and C.red or FG}
                                    shell.printSpans(spans)
                                end
                            end
                        else
                            local spans = prefix({}, label, n, ":")
                            if color and not opts.invert_match then
                                local at = 1
                                for _, m in ipairs(matches(line)) do
                                    spans[#spans + 1] = {line:sub(at, m[1] - 1), FG}
                                    spans[#spans + 1] = {line:sub(m[1], m[2]), C.red}
                                    at = m[2] + 1
                                end
                                spans[#spans + 1] = {line:sub(at), FG}
                            else
                                spans[#spans + 1] = {line, FG}
                            end
                            shell.printSpans(spans)
                        end
                    end
                end
            end
            if reader.interrupted then
                return command.INTERRUPTED
            end
            if opts.files_with_matches and count > 0 then
                shell.printSpans({{label, color and C.magenta or FG}})
            elseif opts.files_without_match and count == 0 then
                listed = true
                shell.printSpans({{label, color and C.magenta or FG}})
            elseif opts.count then
                local spans = show_names and prefix({}, label, nil, ":") or {}
                spans[#spans + 1] = {tostring(count), FG}
                shell.printSpans(spans)
            end
        end
    end
    if opts.files_without_match then
        -- GNU grep 3.5+: success means a file was listed.
        status = listed and 0 or 1
    end
    if errors then
        return 2
    end
    return status
end

return grep
