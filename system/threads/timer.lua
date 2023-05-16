local func = function(args)
    if args == nil then error("Parameters not found. Syntax: hours,minutes,seconds") end
    print("Starting Timer For: "..args[1].." hours, "..args[2].." minutes and "..args[3].." seconds...")
    local secstart = math.floor(computer.millis()/1000)
    local seccount = 0
    local hours = args[1]
    local minutes = args[2]
    local seconds = args[3]
    while true do
        local secs = math.floor(computer.millis()/1000)
        seccount = secs - secstart
        secstart = secs
        if seccount >= 1 then
            for i = 1, seccount, 1 do
                seconds = seconds - 1
                if seconds < 0 then
                    if hours == 0 then
                        if minutes == 0 then
                            print("Timer Done.")
                            coroutine.yield(true)
                            error("Timer already done! Create a new instance.")
                        end
                    end
                    minutes = minutes - 1
                    seconds = 59
                end
                if minutes < 0 then
                    hours = hours - 1
                    minutes = 59
                end
            end
        end
        coroutine.yield(false,hours,minutes,seconds)
    end
end

return func
