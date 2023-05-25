-- DEPRECATED: This library is no longer supported and will be removed in a future version.
local clockLib = {
    _private = {},
    _authorized = {},
    _public = {
        --Total days in each month.
        yeardays = {31,28,31,30,31,30,31,31,30,31,30,31,},
        leapdays = {31,29,31,30,31,30,31,31,30,31,30,31,},
        daynames = {'Sunday','Monday','Tuesday','Wednesday','Thursday','Friday','Saturday'},
        monthnames = {'January','February','March','April','May','June','July','August','September','October','November','December'},
        uptime = {},
        datetime = {
            year = 1970,
            datesecs = 0,
        },
        timers = {},
        timer_limit = 4,
    },
}

--local Functions/Variables
    local leapdays, yeardays, daynames, monthnames, insert, floor, millis, format, last_updated =
        clockLib._public.leapdays, clockLib._public.yeardays, clockLib._public.daynames, clockLib._public.monthnames,
        table.insert, math.floor, computer.millis, string.format, computer.millis()
    local function monthday(datetime,dayofyear)
        --Calulates what month and day it is based on if it is a leap year or not.
        local month = 1
        for i=1, 12 do
            --If year is divisable by 400 or 4, it is a leap year.
            if (datetime.year%400) == 0 or (datetime.year%4) == 0 then
                --If dayofyear is greater than days in selected month of leapdays[i]
                --Then subtracts days in selected month from dayofyear and repeats for loop until condition is false.
                if dayofyear > leapdays[i] then
                    dayofyear = dayofyear - leapdays[i]
                else
                    --The month where the condition was false is selected and ends loop.
                    month = i
                    break
                end
            else
                if dayofyear > yeardays[i] then
                    dayofyear = dayofyear - yeardays[i]
                else
                    month = i
                    break
                end
            end
        end
        --Returns selected month, and remaining number of dayofyears which corresponds to the current day of the month.
        return month, dayofyear
    end
--OS Calling Functions
    function clockLib._authorized.timeupdate(self,timezone)
        local json = require('json')
        local intcard = computer.getPCIDevices(findClass("FINInternetCard"))[1]
        if intcard then
            local req = intcard:request("http://worldtimeapi.org/api/timezone/"..tostring(timezone), "GET", "")
            local _, data = req:await()
            local luatable = json.decode(data)
            local tables = {}
            for w in luatable.datetime:gmatch("%d+") do insert(tables,w) end
            self.datetime = {
                --luatable.day_of_year needs to be subtracted by one as apireturn starts at 1 and datesecs must start at 0.
                datesecs = (((luatable.day_of_year-1)*86400)+(tables[4]*3600)+(tables[5]*60)+tables[6]),
                year = tables[1],
                weekday = luatable.day_of_week+1, --Sunday starts at 0 in apireturn. So adds one to start at 1.
                yearday = luatable.day_of_year, --Returns default which starts at 1 for display purposes only.
                timezone = luatable.timezone,
                utc_offset = luatable.utc_offset,
            }
            print("Time Updated.")
        else
            print("Time could not be updated!")
        end
    end
--Runtime Calling Functions
    function clockLib._private.update(self)
        --Meant to run once every program cycle for smooth time measurement.
        self:_uptime()
        self:_currentTime()
        self:_timers()
    end
    function clockLib._private._uptime(self)
        --Calulates uptime in corresponding measurements.
        local ttsecs = floor((millis())/1000)
        local secs = ttsecs%60
        local mins = floor(ttsecs/60)%60
        local hrs = floor((ttsecs/60)/60)%24
        local days = floor(((ttsecs/60)/60)/24)

        --Stores calculated variables.
        self.uptime = {
            day = days,
            hour = hrs,
            minute = mins,
            second = secs,
            string = format("Uptime: %01d:%02d:%02d:%02d",days,hrs,mins,secs)
        }
    end
    function clockLib._private._currentTime(self)
        local ms = millis() --Captures current uptime milliseconds.
        local secspassed = floor((ms-last_updated)/1000) --Calulates how many seconds have passed since it was last called.
        if secspassed >= 1 then --If atleast one second has passed.

            --Updates last_updated by taking current ms uptime and subtracting remaining ms that are not divisable by 1000.
            --This is done so that the remaining ms can be accounted for next cycle and not cause time drifting out of sync.
            last_updated = ms-((ms-last_updated)%1000)

            local datetime = self.datetime --Stores ext var to avoid unnecessary calling when using require.

            local secsinyear = 31536000 --Defaults total seconds in a non leap years.
            if (datetime.year%400) == 0 or (datetime.year%4) == 0 then --If year is divisable by 400 or 4, it is a leap year.
                secsinyear = 31622400 --Replaces with seconds in a leap year.
            end

            --Calculates date numbers by their remainders, using %.
            local year = datetime.year + floor((datetime.datesecs+secspassed)/secsinyear)
            local datesecs = (datetime.datesecs+secspassed)%secsinyear
            local second = datesecs%60
            local minute = floor(datesecs/60)%60
            local hour = floor((datesecs/60)/60)%24
            local month, day = monthday(datetime,floor(((datesecs/60)/60)/24)+1)

            --Converts 24 hour time to 12 hour time
            local time12 = ""
            if hour > 12 then time12 = format("%01d:%02d:%02d PM",hour-12,minute,second)
            elseif hour == 12 then time12 = format("%01d:%02d:%02d PM",hour,minute,second)
            elseif hour == 0 then time12 = format("%01d:%02d:%02d AM",12,minute,second)
            elseif hour < 12 then time12 = format("%01d:%02d:%02d AM",hour,minute,second)
            end
            
            --Stores variables
            self.datetime = {
                --Number variables
                month = month,
                day = day,
                year = year,
                hour = hour,
                minute = minute,
                second = second,
                datesecs = datesecs,
                weekday = datetime.weekday,
                yearday = datetime.yearday,
                --String variables
                timezone = datetime.timezone,
                offset = datetime.utc_offset,
                monthname = monthnames[month],
                dayname = daynames[datetime.weekday],
                date = format("%01d/%01d/%01d",month,day,year),
                time24 = format("%02d:%02d:%02d",hour,minute,second),
                time12 = time12,
            }
        end
    end
    function clockLib._private._timers(self)
        local ms = millis()
        for i, timer_table in pairs(self.timers) do
            if (ms-timer_table.ms_start) >= timer_table.ms_stop then
                timer_table.cthread:pushEvent("timer_done",timer_table.timer_count)
            end
        end
    end
--Application Functions
    function clockLib._public.newtimer(self,minutes)
        local processLib = require('process')
        local cp, thread, main = processLib:running()
        minutes = minutes or 0
        if not (cp.main.currentThread.timer_count < self.timer_limit) then
            return false, "Max timers created." 
        end
        cp.main.currentThread.timer_count = cp.main.currentThread.timer_count + 1
        local timer_table = {
            cthread = cp.main.currentThread,
            ms_start = millis(),
            ms_stop = (minutes*60)*60, --converts to ms to simplify
            timer_count = cp.main.currentThread.timer_count,
        }
        insert(self.timers,timer_table)
        return cp.main.currentThread.timer_count, "Timer created."
    end

return clockLib