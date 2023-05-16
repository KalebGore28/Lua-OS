local ioLib = {
    char_table = {},
    caps = false,
}

function ioLib.charadd(self,char,code,btn,value)
    if self.char_table[char] then
        if self.char_table[char][code] then
            self.char_table[char][code][btn] = value
        else
            self.char_table[char][code] = {}
            self.char_table[char][code][btn] = value
        end
    else
        self.char_table[char] = {}
        self.char_table[char][code] = {}
        self.char_table[char][code][btn] = value
    end
end

--Shift Digits
    local uppercase = {
        'A', 'B', 'C', 'D', 'E',
        'F', 'G', 'H', 'I', 'J',
        'K', 'L', 'M', 'N', 'O',
        'P', 'Q', 'R', 'S', 'T',
        'U', 'V', 'W', 'X', 'Y', 'Z'
    }
    ioLib:charadd(39,222,8,"\"")
    ioLib:charadd(44,188,8,"<")
    ioLib:charadd(45,189,8,"_")
    ioLib:charadd(46,190,8,">")
    ioLib:charadd(47,191,8,"?")
    ioLib:charadd(56,56,8,"*")
    ioLib:charadd(59,186,8,":")
    ioLib:charadd(61,187,8,"+")
    ioLib:charadd(91,219,8,"{")
    ioLib:charadd(92,220,8,"|")
    ioLib:charadd(93,221,8,"}")
    ioLib:charadd(96,192,8,"~")
    local shift_digits = {'<', '_', '>', '?', ')', '!', '@', '#', '$', '%', '^', '&','*','('}
    for i = 65, #uppercase+64 do
        ioLib:charadd(i,i,8,uppercase[i-64])
    end
    for i = 44, #shift_digits+43 do
        ioLib:charadd(i,i,8,shift_digits[i-43])
    end
--Digits
    local lowercase = {
        'a', 'b', 'c', 'd', 'e',
        'f', 'g', 'h', 'i', 'j',
        'k', 'l', 'm', 'n', 'o',
        'p', 'q', 'r', 's', 't',
        'u', 'v', 'w', 'x', 'y',
        'z'
    }
    local digits = {',', '-', '.', '/', '0', '1', '2', '3', '4', '5', '6', '7', '8', '9'}
    ioLib:charadd(39,222,0,"'")
    ioLib:charadd(44,188,0,",")
    ioLib:charadd(45,189,0,"-")
    ioLib:charadd(46,190,0,".")
    ioLib:charadd(47,191,0,"/")
    ioLib:charadd(59,186,0,";")
    ioLib:charadd(61,187,0,"=")
    ioLib:charadd(91,219,0,"[")
    ioLib:charadd(92,220,0,"\\")
    ioLib:charadd(93,221,0,"]")
    ioLib:charadd(96,192,0,"`")
    for i = 65, #lowercase+64 do
        ioLib:charadd(i,i,0,lowercase[i-64])
    end
    for i = 44, #digits+43 do
        ioLib:charadd(i,i,0,digits[i-43])
    end
--Special Digits
    ioLib:charadd(0,20,0,"CAPS")
    ioLib:charadd(0,33,0,"PGUP")
    ioLib:charadd(0,34,0,"PGDN")
    ioLib:charadd(0,35,0,"END")
    ioLib:charadd(0,36,0,"HOME")
    ioLib:charadd(0,37,0,"LEFT")
    ioLib:charadd(0,38,0,"UP")
    ioLib:charadd(0,39,0,"RIGHT")
    ioLib:charadd(0,40,0,"DOWN")
    ioLib:charadd(0,45,0,"INS")
    ioLib:charadd(0,46,0,"DEL")
    ioLib:charadd(8,8,0,"BACK")
    ioLib:charadd(9,9,0,"TAB")
    ioLib:charadd(13,13,0,"ENTER")
    ioLib:charadd(27,27,0,"ESC")
    ioLib:charadd(32,32,0," ")
    ioLib:charadd(0,162,4,"LCTRL")
    ioLib:charadd(0,163,4,"RCTRL")
    ioLib:charadd(0,164,16,"LALT")
    ioLib:charadd(0,165,16,"RALT")
--

function ioLib.keyFind(self,char,code,btn)
    if self.char_table[char] and self.char_table[char][code] and self.char_table[char][code][btn] then
        return self.char_table[char][code][btn]
    end
end

return ioLib