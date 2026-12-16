-- bin/shell.lua
-- The shell process. For now it is a colour and input test: it fills the
-- screen with each palette colour in turn, one per second, and shows the
-- last input event the screen sent it.
local shell = function(process)
    local colorLib = require("color")
    local gpuLib = require("gpu")
    local _, gpu = gpuLib:add_lessor(process)

    local COLOR_MS = 1000 -- how long each colour stays on screen
    local WHITE, CLEAR = {1, 1, 1, 1}, {0, 0, 0, 0}
    local last_event = "Move the mouse or type on the screen"
    local event_count = 0
    local drawn = false -- whether the current colour has been drawn yet

    local function draw(c)
        gpu:clear()
        gpu:fill(0, 0, 120, 30, " ", c, c)
        gpu:setText(2, 1, "Events: " .. event_count, WHITE, c)
        gpu:setText(2, 2, last_event, WHITE, c)
        gpu:flush()
    end

    while true do
        for name, color in pairs(colorLib.pallet) do
            -- A new table, so the palette keeps its 0-255 values for the next pass.
            local c = {color[1] / 255, color[2] / 255, color[3] / 255, 1}
            local next_color = computer.millis() + COLOR_MS
            repeat
                local changed = false
                local e = process:pullEvent()
                while e do
                    event_count = event_count + 1
                    local parts = {}
                    for i = 1, e.n do
                        parts[i] = tostring(e[i])
                    end
                    last_event = table.concat(parts, " ")
                    changed = true
                    e = process:pullEvent()
                end
                if changed or not drawn then
                    draw(c)
                    drawn = true
                end
                coroutine.yield()
            until computer.millis() >= next_color
            drawn = false
        end
    end
end

return shell
