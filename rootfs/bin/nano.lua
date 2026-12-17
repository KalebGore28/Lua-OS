-- bin/nano.lua
-- nano [-l] [-E] [-T N] [FILE]   a small text editor, like GNU nano.
--
-- The screen looks like nano's: a title bar, the text, a status line and
-- two rows of shortcuts. It uses Ctrl keys because Esc closes the computer
-- screen in Satisfactory.
--
-- Lua is slow on FicsIt-Networks computers, so the text is a list of line
-- strings and the screen is redrawn only when no keys are waiting.
local command = require("command")

local insert, remove, concat = table.insert, table.remove, table.concat

local nano = command("nano", "Edit a text file, like GNU nano.",
    "Keys: ^O write out, ^S save, ^X exit, ^K cut line, ^U paste, ^W search, ^C cursor position, " ..
    "^/ go to line, ^A / ^E start / end of line, ^G help.")
nano:argument("file", "The file to edit (a new one if it doesn't exist)."):args("?")
nano:flag("-l --linenumbers", "Show line numbers in front of the text.")
nano:flag("-E --tabstospaces", "Turn typed tabs into spaces.")
nano:option("-T --tabsize", "Make a tab this many columns wide."):argname("<number>"):convert(tonumber)
    :default("8")

-- Key codes from OnKeyDown (Windows virtual-key codes).
local K = {
    BACKSPACE = 8, TAB = 9, ENTER = 13, PAGEUP = 33, PAGEDOWN = 34, END = 35, HOME = 36,
    LEFT = 37, UP = 38, RIGHT = 39, DOWN = 40, DELETE = 46, SLASH = 191
}
local MOD_CTRL = 4

local WHITE, BLACK, GRAY = {1, 1, 1, 1}, {0, 0, 0, 1}, {0.55, 0.55, 0.55, 1}
local BAR_FG, BAR_BG = {0, 0, 0, 1}, {0.85, 0.85, 0.85, 1}

local HELP_TEXT = [[
Lua-OS nano help

Type to insert text. The arrow keys, Home, End, Page Up and Page Down
move the cursor. Backspace and Delete remove text.

^O  Write Out   save, asking for the file name
^S  Save        save to the current file
^X  Exit        leave (asks to save changes first)
^K  Cut         cut the current line (again: add the next one)
^U  Paste       paste the cut lines above the cursor
^W  Where Is    search for text
^/  Go To Line  jump to a line number
^C  Location    show the cursor position
^A  Home        start of the line
^E  End         end of the line
^G  Help        this text

In a question at the bottom, Enter accepts and ^C cancels.

Press any key to go back.]]

local function ctrlHeld(modifiers)
    return math.floor((tonumber(modifiers) or 0) / MOD_CTRL) % 2 == 1
end

--- The letter of a Ctrl+key press ("O" for Ctrl+O, "/" for Ctrl+/), or nil.
local function ctrlKey(e)
    if e[1] ~= "OnKeyDown" or not ctrlHeld(e[4]) then
        return nil
    end
    local code = e[3]
    if code >= 65 and code <= 90 then
        return string.char(code)
    elseif code == K.SLASH then
        return "/"
    end
    return nil
end

--- The character typed, for an OnKeyChar event that isn't a Ctrl key.
local function typedChar(e)
    local ch = e[2]
    if e[1] == "OnKeyChar" and type(ch) == "string" and ch ~= "" and ch:byte(1) >= 32 and not ctrlHeld(e[3]) then
        return ch
    end
    return nil
end

--- Reads a whole file. Returns its lines, or nil and an error.
local function readLines(path)
    local ok, data = pcall(function()
        local file = filesystem.open(path, "r")
        local chunks = {}
        while true do
            local chunk = file:read(4096)
            if chunk == nil then
                break
            end
            chunks[#chunks + 1] = chunk
        end
        file:close()
        return concat(chunks)
    end)
    if not ok then
        return nil, tostring(data)
    end
    data = data:gsub("\r\n", "\n")
    if data:sub(-1) == "\n" then
        data = data:sub(1, -2)
    end
    local lines = {}
    for line in (data .. "\n"):gmatch("(.-)\n") do
        lines[#lines + 1] = line
    end
    return lines
end

function nano.run(opts, shell)
    local tabsize = math.max(1, math.floor(opts.tabsize or 8))
    local path = opts.file and shell.resolve(opts.file) or nil
    if path and filesystem.isDir(path) then
        shell.eprint("nano: " .. opts.file .. ": Is a directory")
        return command.FAILURE
    end

    local ed = {
        lines = {""},
        row = 1, col = 1, -- cursor: line, byte in the line (1 = before the first)
        top = 1, left = 0, -- the first line shown, and columns scrolled sideways
        modified = false,
        cut = {}, cutting = false, -- cut lines; the last key was ^K
        search = nil,
        message = nil, -- shown in the status line until the next key
        prompt = nil -- {label, text} while asking a question at the bottom
    }
    if path and filesystem.isFile(path) then
        local lines, err = readLines(path)
        if not lines then
            shell.eprint("nano: " .. opts.file .. ": " .. err)
            return command.FAILURE
        end
        ed.lines = #lines > 0 and lines or {""}
        ed.message = "Read " .. #lines .. " line" .. (#lines == 1 and "" or "s")
    elseif path then
        ed.message = "New File"
    end

    local screen = shell.fullscreen()
    local w, h = screen:getSize()
    local text_h = h - 4 -- title bar, status line and two help rows

    --- A line as shown: tabs turned into spaces up to the next tab stop.
    local function shown(s)
        if not s:find("\t", 1, true) then
            return s
        end
        local out, col = {}, 0
        for piece, tab in s:gmatch("([^\t]*)(\t?)") do
            out[#out + 1] = piece
            col = col + #piece
            if tab ~= "" then
                local n = tabsize - col % tabsize
                out[#out + 1] = (" "):rep(n)
                col = col + n
            end
        end
        return concat(out)
    end

    local function gutterWidth()
        return opts.linenumbers and #tostring(#ed.lines) + 1 or 0
    end

    --- Keeps the cursor on the screen by scrolling.
    local function follow()
        local text_w = w - gutterWidth()
        if ed.row < ed.top then
            ed.top = ed.row
        elseif ed.row >= ed.top + text_h then
            ed.top = ed.row - text_h + 1
        end
        local x = #shown(ed.lines[ed.row]:sub(1, ed.col - 1))
        if x < ed.left then
            ed.left = x
        elseif x >= ed.left + text_w then
            ed.left = x - text_w + 1
        end
    end

    -- Every row is written once at full width: the T2 driver has a fast
    -- path for that, and Lua is slow. Only parts in another colour (line
    -- numbers, shortcut keys) are written again on top.

    --- `s` cut or padded with spaces to the screen width.
    local function pad(s)
        return #s >= w and s:sub(1, w) or s .. (" "):rep(w - #s)
    end

    --- A bar in inverse colours across the whole row.
    local function bar(y, left, middle, right)
        local s = left
        if middle ~= "" then
            local at = math.max(#left + 1, math.floor((w - #middle) / 2))
            s = s .. (" "):rep(at - #s) .. middle
        end
        if right ~= "" and #s + #right < w then
            s = s .. (" "):rep(w - #right - #s) .. right
        end
        screen:setText(0, y, pad(s), BAR_FG, BAR_BG)
    end

    local function helpRow(y, items)
        local cell = math.floor(w / #items)
        local s = ""
        for i, item in ipairs(items) do
            local x = (i - 1) * cell
            s = s .. (" "):rep(x - #s) .. item[1] .. " " .. item[2]:sub(1, math.max(0, cell - #item[1] - 2))
        end
        screen:setText(0, y, pad(s), WHITE, BLACK)
        for i, item in ipairs(items) do
            screen:setText((i - 1) * cell, y, item[1], BAR_FG, BAR_BG)
        end
    end

    local function draw()
        follow()
        local blank = (" "):rep(w)
        local name = path and (opts.file or path) or "New Buffer"
        bar(0, "  Lua-OS nano", name, ed.modified and "Modified  " or "")

        local gw = gutterWidth()
        local text_w = w - gw
        for i = 0, text_h - 1 do
            local n = ed.top + i
            local line = ed.lines[n]
            if not line then
                screen:setText(0, 1 + i, blank, WHITE, BLACK)
            else
                local number = gw > 0 and (" "):rep(gw - 1 - #tostring(n)) .. n .. " " or ""
                screen:setText(0, 1 + i, pad(number .. shown(line):sub(ed.left + 1, ed.left + text_w)), WHITE, BLACK)
                if gw > 0 then
                    screen:setText(0, 1 + i, number, GRAY, BLACK)
                end
            end
        end

        -- The cursor: the character under it in inverse colours.
        local line = shown(ed.lines[ed.row])
        local x = #shown(ed.lines[ed.row]:sub(1, ed.col - 1))
        local under = line:sub(x + 1, x + 1)
        screen:setText(gw + x - ed.left, 1 + ed.row - ed.top, under == "" and " " or under, BLACK, WHITE)

        local status = h - 3
        if ed.prompt then
            local text = ed.prompt[1] .. ": " .. ed.prompt[2]
            screen:setText(0, status, pad(text:sub(-(w - 1))), BAR_FG, BAR_BG)
            screen:setText(math.min(#text, w - 1), status, " ", WHITE, BLACK)
            helpRow(h - 2, {{"^C", "Cancel"}, {"Enter", "Accept"}})
            screen:setText(0, h - 1, blank, WHITE, BLACK)
        elseif ed.yesno then
            screen:setText(0, status, pad(ed.yesno), BAR_FG, BAR_BG)
            helpRow(h - 2, {{"Y", "Yes"}, {"N", "No"}, {"^C", "Cancel"}})
            screen:setText(0, h - 1, blank, WHITE, BLACK)
        else
            screen:setText(0, status, blank, WHITE, BLACK)
            if ed.message then
                local text = "[ " .. ed.message .. " ]"
                screen:setText(math.max(0, math.floor((w - #text) / 2)), status, text:sub(1, w), BAR_FG, BAR_BG)
            end
            helpRow(h - 2, {{"^G", "Help"}, {"^O", "Write Out"}, {"^W", "Where Is"}, {"^K", "Cut"},
                {"^C", "Location"}})
            helpRow(h - 1, {{"^X", "Exit"}, {"^S", "Save"}, {"^U", "Paste"}, {"^/", "Go To Line"},
                {"^A/^E", "Home/End"}})
        end
        screen:flush()
    end

    -- Redraw only after a key or the mouse wheel, and only once no more
    -- events are waiting: the GPU T2 sends a stream of mouse moves, and a
    -- redraw takes tens of milliseconds of (slow) Lua.
    local dirty = true

    --- Waits for the next event, drawing first if something changed.
    local function nextEvent()
        if dirty and shell.eventsWaiting() == 0 then
            draw()
            dirty = false
        end
        local e = shell.readEvent()
        if e[1] == "OnKeyDown" or e[1] == "OnKeyChar" or e[1] == "OnMouseWheel" then
            dirty = true
        end
        return e
    end

    --- Asks a question in the status line. Returns the answer, or nil for ^C.
    local function ask(label, text)
        ed.prompt = {label, text or ""}
        while true do
            local e = nextEvent()
            local ch, key = typedChar(e), ctrlKey(e)
            if ch then
                ed.prompt[2] = ed.prompt[2] .. ch
            elseif key == "C" then
                ed.prompt = nil
                ed.message = "Cancelled"
                return nil
            elseif e[1] == "OnKeyDown" and e[3] == K.BACKSPACE then
                ed.prompt[2] = ed.prompt[2]:sub(1, -2)
            elseif e[1] == "OnKeyDown" and e[3] == K.ENTER then
                local answer = ed.prompt[2]
                ed.prompt = nil
                return answer
            end
        end
    end

    --- Asks Yes / No. Returns "y", "n", or nil for ^C.
    local function askYesNo(question)
        ed.yesno = question
        while true do
            local e = nextEvent()
            local ch, key = typedChar(e), ctrlKey(e)
            if key == "C" then
                ed.yesno = nil
                ed.message = "Cancelled"
                return nil
            elseif ch and (ch == "y" or ch == "Y" or ch == "n" or ch == "N") then
                ed.yesno = nil
                return ch:lower()
            end
        end
    end

    local function save(target)
        local data = concat(ed.lines, "\n") .. "\n"
        local ok, err = pcall(function()
            local file = filesystem.open(target, "wb") -- binary: keep "\n" as it is
            file:write(data)
            file:close()
        end)
        if not ok then
            ed.message = "Error writing " .. target .. ": " .. tostring(err)
            return false
        end
        path, ed.modified = target, false
        if not opts.file or shell.resolve(opts.file) ~= target then
            opts.file = target
        end
        ed.message = "Wrote " .. #ed.lines .. " line" .. (#ed.lines == 1 and "" or "s")
        return true
    end

    --- ^O: asks for a name (the current one by default), then saves.
    local function writeOut()
        local name = ask("File Name to Write", opts.file or "")
        if not name or name == "" then
            ed.message = "Cancelled"
            return false
        end
        local target = shell.resolve(name)
        if filesystem.isDir(target) then
            ed.message = name .. " is a directory"
            return false
        end
        opts.file = name
        return save(target)
    end

    -- Editing ------------------------------------------------------------

    local function changed()
        ed.modified = true
    end

    local function insertText(text)
        local line = ed.lines[ed.row]
        ed.lines[ed.row] = line:sub(1, ed.col - 1) .. text .. line:sub(ed.col)
        ed.col = ed.col + #text
        changed()
    end

    local function newLine()
        local line = ed.lines[ed.row]
        ed.lines[ed.row] = line:sub(1, ed.col - 1)
        insert(ed.lines, ed.row + 1, line:sub(ed.col))
        ed.row, ed.col = ed.row + 1, 1
        changed()
    end

    local function backspace()
        if ed.col > 1 then
            local line = ed.lines[ed.row]
            ed.lines[ed.row] = line:sub(1, ed.col - 2) .. line:sub(ed.col)
            ed.col = ed.col - 1
            changed()
        elseif ed.row > 1 then
            local line = remove(ed.lines, ed.row)
            ed.row = ed.row - 1
            ed.col = #ed.lines[ed.row] + 1
            ed.lines[ed.row] = ed.lines[ed.row] .. line
            changed()
        end
    end

    local function delete()
        local line = ed.lines[ed.row]
        if ed.col <= #line then
            ed.lines[ed.row] = line:sub(1, ed.col - 1) .. line:sub(ed.col + 1)
            changed()
        elseif ed.row < #ed.lines then
            ed.lines[ed.row] = line .. remove(ed.lines, ed.row + 1)
            changed()
        end
    end

    local function cutLine()
        if not ed.cutting then
            ed.cut = {}
        end
        insert(ed.cut, ed.lines[ed.row])
        if #ed.lines > 1 then
            remove(ed.lines, ed.row)
            ed.row = math.min(ed.row, #ed.lines)
        else
            ed.lines[1] = ""
        end
        ed.col = 1
        changed()
    end

    local function paste()
        if #ed.cut == 0 then
            ed.message = "Cutbuffer is empty"
            return
        end
        for i, line in ipairs(ed.cut) do
            insert(ed.lines, ed.row + i - 1, line)
        end
        ed.row, ed.col = ed.row + #ed.cut, 1
        changed()
    end

    --- Moves the cursor to a line, keeping the column where it can.
    local function goToRow(row)
        ed.row = math.max(1, math.min(#ed.lines, row))
        ed.col = math.min(ed.want or ed.col, #ed.lines[ed.row] + 1)
    end

    local function whereIs()
        local query = ask("Search" .. (ed.search and " [" .. ed.search .. "]" or ""), "")
        if query == nil then
            return
        end
        if query == "" then
            query = ed.search
        end
        if not query or query == "" then
            ed.message = "Cancelled"
            return
        end
        ed.search = query
        -- From just after the cursor to the end, then from the top.
        local n = #ed.lines
        for i = 0, n do
            local row = (ed.row - 1 + i) % n + 1
            local from = i == 0 and ed.col + 1 or 1
            local at = ed.lines[row]:find(query, from, true)
            if at and not (i == n and at > ed.col) then
                if i == n and at == ed.col then
                    ed.message = "This is the only occurrence"
                end
                ed.row, ed.col = row, at
                return
            end
        end
        ed.message = "\"" .. query .. "\" not found"
    end

    local function goToLine()
        local answer = ask("Enter line number", "")
        local number = tonumber(answer or "")
        if number then
            ed.want = nil
            ed.col = 1
            goToRow(math.floor(number))
        elseif answer then
            ed.message = "Invalid line number"
        end
    end

    local function showHelp()
        screen:fill(0, 0, w, h, " ", WHITE, BLACK)
        local y = 0
        for line in (HELP_TEXT .. "\n"):gmatch("(.-)\n") do
            if y < h then
                screen:setText(0, y, line:sub(1, w), WHITE, BLACK)
            end
            y = y + 1
        end
        screen:flush()
        repeat
            local e = shell.readEvent()
        until e[1] == "OnKeyDown"
        dirty = true
    end

    --- ^X: leaves, asking first if there are unsaved changes. True to exit.
    local function exit()
        if not ed.modified then
            return true
        end
        local answer = askYesNo("Save modified buffer?  (Answering \"No\" will DISCARD changes.)")
        if answer == "n" then
            return true
        elseif answer == "y" then
            if path then
                return save(path)
            end
            return writeOut()
        end
        return false
    end

    -- The main loop -----------------------------------------------------

    -- Each key press sends OnKeyDown, then OnKeyChar (for a printable
    -- character), then OnKeyUp. Typing comes from OnKeyChar; everything else
    -- from OnKeyDown; OnKeyUp and mouse events are ignored.
    while true do
        local e = nextEvent()
        local ch, key = typedChar(e), ctrlKey(e)
        if e[1] == "OnKeyDown" then
            ed.message = nil
            if key ~= "K" then
                ed.cutting = false
            end
            local code = e[3]
            if code ~= K.UP and code ~= K.DOWN and code ~= K.PAGEUP and code ~= K.PAGEDOWN then
                ed.want = nil -- the column to keep when moving up and down
            end
        end

        if ch then
            insertText(ch)
        elseif e[1] == "OnMouseWheel" then
            -- GPU T2 only: position, wheel delta, modifiers. 3 lines a notch.
            local delta = tonumber(e[3]) or 0
            if delta ~= 0 then
                ed.want = ed.want or ed.col
                goToRow(ed.row + (delta > 0 and -3 or 3))
            end
        elseif key == "X" then
            if exit() then
                break
            end
        elseif key == "O" then
            writeOut()
        elseif key == "S" then
            if path then
                save(path)
            else
                writeOut()
            end
        elseif key == "K" then
            cutLine()
            ed.cutting = true
        elseif key == "U" then
            paste()
        elseif key == "W" then
            whereIs()
        elseif key == "/" then
            goToLine()
        elseif key == "A" then
            ed.col = 1
        elseif key == "E" then
            ed.col = #ed.lines[ed.row] + 1
        elseif key == "G" then
            showHelp()
        elseif key == "C" then
            ed.message = ("line %d/%d (%d%%), col %d/%d"):format(ed.row, #ed.lines,
                math.floor(ed.row / #ed.lines * 100), ed.col, #ed.lines[ed.row] + 1)
        elseif e[1] == "OnKeyDown" and not key then
            local code = e[3]
            if code == K.ENTER then
                newLine()
            elseif code == K.TAB then
                insertText(opts.tabstospaces and (" "):rep(tabsize - #shown(ed.lines[ed.row]:sub(1, ed.col - 1))
                    % tabsize) or "\t")
            elseif code == K.BACKSPACE then
                backspace()
            elseif code == K.DELETE then
                delete()
            elseif code == K.LEFT then
                if ed.col > 1 then
                    ed.col = ed.col - 1
                elseif ed.row > 1 then
                    ed.row = ed.row - 1
                    ed.col = #ed.lines[ed.row] + 1
                end
            elseif code == K.RIGHT then
                if ed.col <= #ed.lines[ed.row] then
                    ed.col = ed.col + 1
                elseif ed.row < #ed.lines then
                    ed.row, ed.col = ed.row + 1, 1
                end
            elseif code == K.UP or code == K.DOWN or code == K.PAGEUP or code == K.PAGEDOWN then
                ed.want = ed.want or ed.col
                local step = (code == K.UP or code == K.DOWN) and 1 or text_h
                local dir = (code == K.UP or code == K.PAGEUP) and -1 or 1
                goToRow(ed.row + dir * step)
                if step > 1 then
                    ed.top = math.max(1, ed.top + dir * step)
                end
            elseif code == K.HOME then
                ed.col = 1
            elseif code == K.END then
                ed.col = #ed.lines[ed.row] + 1
            end
        end
    end

    shell.exitFullscreen()
end

return nano
