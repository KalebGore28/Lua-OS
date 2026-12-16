local timeLib = {}

--- Delays the execution of the code for the specified amount of time.
---@param delay number
function timeLib.delay(delay)
    local start = os.time()
    repeat
    until os.time() > start + delay
end

--- Creates a ping-pong timer that cycles through a table of numbers.
--- The timer will return the numbers in a ping-pong fashion based on the specified delay.
--- @param seconds number The delay in seconds between each number.
--- @return table The ping-pong timer object.
function timeLib.pingpong(seconds)
    local pongtimer = {
        table = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28,
                 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54,
                 55, 56, 57, 58, 59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78, 79, 80,
                 81, 82, 83, 84, 85, 86, 87, 88, 89, 90, 91, 92, 93, 94, 95, 96, 97, 98, 99, 100},
        delay = seconds,
        start = 0,
        index = 1,
        reverse = false
    }
    local meta = {
        __call = function()
            if os.time() > pongtimer.start + pongtimer.delay then
                pongtimer.start = os.time()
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
        end
    }
    setmetatable(pongtimer, meta)
    return pongtimer
end

--- Creates a countdown timer object.
---@param seconds number The duration of the timer in seconds.
---@return table The countdown timer object.
function timeLib.countdownTimer(seconds)
    local timer = {
        start = os.time(),
        delay = seconds,
        done = false
    }
    local meta = {
        __call = function()
            if os.time() > timer.start + timer.delay then
                timer.done = true
            end
            return timer.done
        end
    }
    setmetatable(timer, meta)
    return timer
end

--- Returns a timer object that measures the elapsed time since its creation.
---@return table The timer object
function timeLib.elapsedTime()
    local timer = {
        start = os.time()
    }
    local meta = {
        __call = function()
            return os.time() - timer.start
        end
    }
    setmetatable(timer, meta)
    return timer
end

--- Returns the system uptime in days, hours, minutes, and seconds.
---@return table The system uptime in days, hours, minutes, and seconds.
function timeLib.uptime()
    local uptime = {
        days = 0,
        hours = 0,
        minutes = 0,
        seconds = 0,
    }
    local meta = {
        __call = function()
            local current = os.time()
            uptime.seconds = current % 60
            uptime.minutes = math.floor(current / 60) % 60
            uptime.hours = math.floor((current / 60) / 60) % 24
            uptime.days = math.floor(((current / 60) / 60) / 24) % 24
            return uptime
        end,
        __tostring = function()
            return string.format("Uptime: %01d:%02d:%02d:%02d", uptime.days, uptime.hours, uptime.minutes, uptime.seconds)
        end
    }
    setmetatable(uptime, meta)
    return uptime
end

function timeLib.systemClock()
    local clock = {
        datetime = {
            month = 0,
            day = 0,
            year = 0,
            hour = 0,
            minute = 0,
            second = 0,
            datesecs = 0,
            weekday = 0,
            yearday = 0,
            timezone = "",
            offset = 0,
            monthname = "",
            dayname = "",
            date = "",
            time24 = "",
            time12 = ""
        }
    }
end

return timeLib
