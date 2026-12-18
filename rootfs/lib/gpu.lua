-- lib/gpu.lua
-- The graphics subsystem (see below). Programs get a screen with gpu:add_lessor.

local objects = require("objects")
local log = require("log")
local gpuLib = {
    gpus = {},
    screens = {}
}

-- Local Functions --
local insert, remove, listen, ignore = table.insert, table.remove, event.listen, event.ignore
-- Colours used when a program gives none. Shared tables, so drivers can
-- cache per colour (see gpu_t2).
local DEFAULT_FG, DEFAULT_BG = {1, 1, 1, 1}, {0, 0, 0, 0}
---------------------

-- The graphics subsystem. Drivers in /lib/modules/graphics hand it GPUs and
-- screens; it pairs each GPU with a free screen and gives processes a buffer
-- to draw in (a "lessor"). Screens come from two places:
--   - a Screen Driver card in the computer case (a PCI device), and
--   - an external screen (e.g. a Large Screen) connected by network cable.
--
-- Each GPU driver passes `ops`, which hide how that GPU draws:
--   ops.newBuffer(object)          a text buffer: getSize, setSize, fill, setText
--   ops.present(object, buffer)    shows the buffer on the screen
-- The GPU T1 has text buffers built in. The GPU T2 draws pixels, so its
-- driver keeps a text grid and draws it (lib/modules/graphics/gpu_t2.lua).
--
-- self.gpus:    {dev, object, ops, screen = <screen entry>|nil, lessors = {}, currlessor}
-- self.screens: {dev, object, gpu = <gpu entry>|nil}

--- The entry in `list` whose object is `object`, and its index.
local function find(list, object)
    for i, entry in ipairs(list) do
        if objects.same(entry.object, object) then
            return entry, i
        end
    end
    return nil
end

--- Binds a screen to a GPU and reports how it went.
local function bind(gpu, screen)
    gpu.screen, screen.gpu = screen, gpu
    local ok, err = pcall(function()
        gpu.object:bindScreen(screen.object)
    end)
    if ok then
        log.status("OK", "gpu", "Attached ", screen.dev.name, " (", screen.dev.type, ") to ", gpu.dev.name)
    else
        log.status("FAILED", "gpu", "Could not attach ", screen.dev.name, " (", screen.dev.type, ") to ",
            gpu.dev.name, ": ", err)
    end
end

--- Gives each GPU without a screen the first free screen. A screen that no
--- longer exists in the game (a screen module taken off a panel) is dropped
--- first, so its GPU is free for another one.
local function pair(self)
    for i = #self.screens, 1, -1 do
        local screen = self.screens[i]
        if not objects.valid(screen.object) then
            if screen.gpu then
                log.status("WARN", "gpu", screen.dev.name, " is gone; ", screen.gpu.dev.name, " is free")
                screen.gpu.screen = nil
            end
            remove(self.screens, i)
        end
    end
    for _, gpu in ipairs(self.gpus) do
        if not gpu.screen then
            for _, screen in ipairs(self.screens) do
                if not screen.gpu then
                    bind(gpu, screen)
                    break
                end
            end
        end
    end
end

--- The first GPU with a screen that can make a buffer: the GPU, the buffer.
local function getGPU(self)
    for _, gpu in ipairs(self.gpus) do
        if gpu.screen then
            local ok, buffer = pcall(gpu.ops.newBuffer, gpu.object)
            if ok and buffer then
                return gpu, buffer
            end
            if not gpu.buffer_error then
                -- Logged once per GPU, so a failing GPU doesn't flood the log.
                gpu.buffer_error = true
                log.warn("gpu", "No buffer from ", gpu.dev.name, ": ", buffer)
            end
        end
    end
end
---------------------

--- Driver API: a GPU was found.
---@param dev table the device from lib/devices.lua
---@param ops table newBuffer and present (see above)
function gpuLib.addGPU(self, dev, ops)
    listen(dev.object)
    insert(self.gpus, {
        dev = dev,
        object = dev.object,
        ops = ops,
        lessors = {}, -- screen owners, in the order they asked
        currlessor = nil -- index of the one shown on screen
    })
    pair(self)
end

--- Driver API: a GPU is gone.
function gpuLib.removeGPU(self, dev)
    local gpu, i = find(self.gpus, dev.object)
    if not gpu then
        return
    end
    pcall(ignore, dev.object)
    if gpu.screen then
        gpu.screen.gpu = nil
    end
    remove(self.gpus, i)
    log.status("WARN", "gpu", dev.name, " was removed")
    pair(self)
end

--- Driver API: a screen was found. onEvent (optional) gets the screen's
--- input events while no program draws on it.
function gpuLib.addScreen(self, dev, onEvent)
    insert(self.screens, {dev = dev, object = dev.object, onEvent = onEvent})
    pair(self)
end

--- Driver API: a screen is gone.
function gpuLib.removeScreen(self, dev)
    local screen, i = find(self.screens, dev.object)
    if not screen then
        return
    end
    if screen.gpu then
        log.status("WARN", "gpu", dev.name, " was disconnected from ", screen.gpu.dev.name)
        screen.gpu.screen = nil
    end
    remove(self.screens, i)
    pair(self)
end

--- The GPU entry showing on the screen `object`, or nil.
function gpuLib.gpuFor(self, object)
    local screen = find(self.screens, object)
    return screen and screen.gpu or nil
end

--- Writes lines of text on a screen that no program draws on (like a
--- control panel's screen module with a spare GPU). True, or false and why.
function gpuLib.showText(self, object, lines)
    local gpu = self:gpuFor(object)
    if not gpu then
        return false, "no GPU drives it (put a spare GPU card in the computer)"
    end
    if #gpu.lessors > 0 then
        return false, "a program is drawing on it"
    end
    local ok, err = pcall(function()
        local buffer = gpu.ops.newBuffer(gpu.object)
        local w, h = buffer:getSize()
        if not w or w <= 0 or not h or h <= 0 then
            buffer:setSize(40, 12)
            w, h = buffer:getSize()
        end
        -- Always all 7 arguments: fewer crashes the game.
        buffer:fill(0, 0, w, h, " ", DEFAULT_FG, DEFAULT_BG)
        for i, line in ipairs(lines) do
            if i > h then
                break
            end
            buffer:setText(0, i - 1, line:sub(1, w), DEFAULT_FG, DEFAULT_BG)
        end
        gpu.ops.present(gpu.object, buffer)
    end)
    return ok, not ok and tostring(err) or nil
end

--- Passes gpu events to lessors.
---@param self table
---@param estring string
---@param gpu table
---@param x number
---@param y number
---@param z number
---@return boolean true if the sender is one of our GPUs (the event is handled)
function gpuLib.gpuEvent(self, estring, sender, ...)
    local gpu_table = find(self.gpus, sender)
    if not gpu_table then
        return false
    end
    local lessor = gpu_table.lessors[gpu_table.currlessor]
    if lessor and lessor.owner then
        lessor.owner:pushEvent(estring, ...)
    elseif gpu_table.screen and gpu_table.screen.onEvent then
        -- No program on this screen: whoever gave the screen may want its
        -- input (a control panel's screen module: taps).
        pcall(gpu_table.screen.onEvent, estring, ...)
    end
    return true
end

--- Flushes the gpu buffer.
---@param self table
function gpuLib.buffer_flush(self)
    for _, gpu_table in ipairs(self.gpus) do
        local lessor = gpu_table.lessors[gpu_table.currlessor]
        if lessor and lessor.flushed and gpu_table.screen then
            lessor.flushed = false
            -- A GPU pulled out of the case is only noticed at the next scan,
            -- so drawing to it can fail until then.
            local ok, err = pcall(gpu_table.ops.present, gpu_table.object, lessor.buffer)
            if not ok and not gpu_table.present_error then
                gpu_table.present_error = true
                log.warn("gpu", "Could not draw on ", gpu_table.dev.name, ": ", err)
            end
        end
    end
end

--- Gives a process its own buffer on the screen. It is shown on screen, and
--- the screen's input events (keys, mouse) are pushed to the process.
---@param self table
---@param owner table the process (or thread) that gets the screen's events
---@return boolean
---@return string|table
function gpuLib.add_lessor(self, owner)
    local gpu_table, buffer = getGPU(self)
    if gpu_table then
        local w, h = buffer:getSize()
        buffer:fill(0, 0, w, h, "", DEFAULT_BG, DEFAULT_BG)
        local new_table = {
            count = #gpu_table.lessors + 1,
            owner = owner,
            buffer = buffer,
            flushed = false
        }
        -- GPU functions.
        function new_table.setText(self, x, y, text, fore, back)
            fore = fore or DEFAULT_FG
            back = back or DEFAULT_BG
            self.buffer:setText(x, y, text, fore, back)
        end
        function new_table.fill(self, x, y, w, h, char, fore, back)
            fore = fore or DEFAULT_FG
            back = back or DEFAULT_BG
            self.buffer:fill(x, y, w, h, char, fore, back)
        end
        function new_table.setSize(self, w, h)
            self.buffer:setSize(w, h)
        end
        function new_table.getSize(self)
            return self.buffer:getSize()
        end
        function new_table.setBuffer(self, new_buffer)
            if type(new_buffer) == "userdata" then
                self.buffer = new_buffer
                return true
            else
                return false
            end
        end
        function new_table.getBuffer(self)
            return self.buffer
        end
        function new_table.clear(self)
            local w, h = self.buffer:getSize()
            -- Always pass both colours: FicsIt-Networks crashes the whole game
            -- (not just the computer) when fill gets fewer than 7 arguments.
            self.buffer:fill(0, 0, w, h, "", DEFAULT_BG, DEFAULT_BG)
        end
        function new_table.flush(self)
            self.flushed = true
        end
        gpu_table.lessors[new_table.count] = new_table
        gpu_table.currlessor = new_table.count
        return true, new_table
    end
    return false, "Could not assign lessor."
end

-- function gpuLib.alternate_lessors(self, gpu, reverse)
--    --Basically alternates the lessors.
--    local gpu_table = self.gpus[gpu]
--    if not gpu_table then
--        return false
--    end
--    --Counts how many lessors the gpu has.
--    local count = 0
--    for i, _ in pairs(gpu_table.lessors) do
--        count = i
--    end
--    if count == 0 then
--        return false, "No process lessors."
--    end
--    --Sets the current lessor index number.
--    if not reverse then
--        --If not reverse then alternates forwards.
--        if gpu_table.currlessor + 1 > count then
--            gpu_table.currlessor = 1
--        else
--            gpu_table.currlessor = gpu_table.currlessor + 1
--        end
--    else
--        --If reverse then alternates backwards.
--        if gpu_table.currlessor - 1 <= 0 then
--            gpu_table.currlessor = count
--        else
--            gpu_table.currlessor = gpu_table.currlessor - 1
--        end
--    end
-- end

return gpuLib
