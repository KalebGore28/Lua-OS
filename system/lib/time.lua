local timeLib = {}

--- Delays the execution of the code for the specified amount of time.
---@param delay number
function timeLib.delay(delay)
    local start = os.clock()
    repeat until os.clock() > start + delay
end

--- Creates a timer that counts up from 1 to 100 and then back to 1.
---@param delay number
---@return table
function timeLib.pingpong(delay)
    local pongtimer = {
        table = {
            1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20,
            21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40,
            41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60,
            61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78, 79, 80,
            81, 82, 83, 84, 85, 86, 87, 88, 89, 90, 91, 92, 93, 94, 95, 96, 97, 98, 99, 100,
        },
        delay = delay,
        start = 0,
        index = 1,
        reverse = false,
    }
    local meta = {
        __call = function()
            if os.clock() > pongtimer.start + pongtimer.delay then
                pongtimer.start = os.clock()
                if pongtimer.reverse then
                    if not pongtimer.table[pongtimer.index - 1] then
                        pongtimer.reverse = false
                        pongtimer.index = pongtimer.index + 1
                    else
                        pongtimer.index = pongtimer.index - 1
                    end
                else
                    if not pongtimer.table[pongtimer.index + 1] then
                        pongtimer.reverse = true
                        pongtimer.index = pongtimer.index - 1
                    else
                        pongtimer.index = pongtimer.index + 1
                    end
                end
            end
            return pongtimer.table[pongtimer.index]
        end,
    }
    setmetatable(pongtimer, meta)
    return pongtimer
end

return timeLib