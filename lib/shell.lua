-- DEPRECATED: This library is deprecated and will be removed in a future version.
local shellLib = {
    _private = {},
    _authorized = {},
    _public = {
        output = {
            lines = {{"/ >"}},
            writepos = 1,
            readpos = 1,
            movepos = 0,
            line_length = 30,
            char_length = 120
        }
    }
}

local function textWrap(self, text, length, done)
    local count = 1
    local writepos = self.output.writepos
    while true do
        local rem_text = string.sub(text, count, count + length - 1)
        if string.len(rem_text) <= 0 then
            break
        end
        if done then
            self.output.lines[self.output.writepos] = rem_text
            self.output.writepos = self.output.writepos + 1
        else
            self.output.lines[writepos] = rem_text
            writepos = writepos + 1
            self.output.lines[writepos] = ""
        end
        count = count + length
    end
end

function shellLib._public.write(self, string_text, fore, back)
    string_text = string_text or ""
    textWrap(self, "/ > " .. string_text, self.output.char_length)
end

function shellLib._public.writeLine(self, string_text, fore, back)
    string_text = string_text or ""
    textWrap(self, "/ > " .. string_text, self.output.char_length, true)
end

function shellLib._public.print(self, string_text, fore, back)
    string_text = string_text or ""
    textWrap(self, string_text, self.output.char_length)
end

function shellLib._public.printLine(self, string_text, fore, back)
    string_text = string_text or ""
    textWrap(self, string_text, self.output.char_length, true)
end

function shellLib._public.moveread(self, count)
    self.output.movepos = count
end

function shellLib._public.setread(self, count)
end

function shellLib._public.display(self, count_lines)
    local lines = self.output.lines
    local line_table = {}
    count_lines = count_lines or self.output.line_length
    if #lines - (count_lines - 1) <= 0 then
        self.output.readpos = 1
    else
        if self.output.movepos ~= 0 then
            if self.output.lines[self.output.readpos + self.output.movepos] then
                self.output.readpos = self.output.readpos + self.output.movepos
                self.output.movepos = 0
            end
        else
            self.output.readpos = #lines - (count_lines - 1)
        end
    end
    local count = 1
    for i = self.output.readpos, self.output.readpos + count_lines, 1 do
        if lines[i] then
            line_table[count] = lines[i]
        else
            break
        end
        count = count + 1
    end
    return line_table
end

function shellLib._public.error(self, err, traceback)
    self:printLine("Runtime Error: " .. err)
end

return shellLib
