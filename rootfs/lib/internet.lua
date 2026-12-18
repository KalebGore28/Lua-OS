-- lib/internet.lua
local objects = require("objects")
local log = require("log")
local internetLib = {
    intcards = {}
}

-- Local Functions --
local insert, remove = table.insert, table.remove
---------------------

-- The internet subsystem. The internet_card driver hands it cards, which are
-- named inet0, inet1, ...
--
-- self.intcards: {dev, object}

--- Driver API: an internet card was found.
---@param dev table the device from lib/devices.lua
function internetLib.addCard(self, dev)
    insert(self.intcards, {dev = dev, object = dev.object})
    log.status("OK", "inet", "Found Internet Card ", dev.name)
end

--- Driver API: an internet card is gone.
function internetLib.removeCard(self, dev)
    for i, card in ipairs(self.intcards) do
        if objects.same(card.object, dev.object) then
            remove(self.intcards, i)
            log.status("WARN", "inet", "Internet Card ", dev.name, " was removed")
            return
        end
    end
end

--- The card named `name` (like "inet0"), or the first one.
function internetLib.getCard(self, name)
    for _, card in ipairs(self.intcards) do
        if not name or card.dev.name == name then
            return card
        end
    end
    return nil
end

-- What the HTTP replies look like is logged once, to learn FIN's format.
local logged_shape = false

local Request = {}
Request.__index = Request

--- Drives the request on and checks whether it finished. Once it has,
--- self.code, self.body and self.headers are set (or self.error). Doesn't
--- wait.
---@return boolean true once finished (or failed)
function Request.poll(self)
    if self.done then
        return true
    end
    local ok, ready = pcall(self.future.poll, self.future)
    if not ok then
        self.done, self.error = true, tostring(ready)
        return true
    end
    if not ready then
        return false
    end
    local results = table.pack(pcall(self.future.get, self.future))
    self.done = true
    if not results[1] then
        self.error = tostring(results[2])
        return true
    end
    self.code, self.body, self.headers = results[2], results[3], results[4]
    if not logged_shape then
        logged_shape = true
        local shape = {}
        for i = 2, results.n do
            shape[#shape + 1] = type(results[i])
        end
        log.debug("inet", "HTTP reply values: ", table.concat(shape, ", "))
    end
    return true
end

--- Starts an HTTP request on the card (the first one by default). FIN's
--- request(url, method, data, header, value, ...) returns a Future; poll()
--- the returned request until it is done.
---@param url string
---@param method string like "GET" or "POST"
---@param body string|nil
---@param headers table|nil {{"Name", "value"}, ...}
---@param card table|nil
---@return table|nil request, string|nil error
function internetLib.request(self, url, method, body, headers, card)
    card = card or self.intcards[1]
    if not card then
        return nil, "No internet card"
    end
    -- Every argument must be a string: FIN crashes the game on missing ones.
    local args = {tostring(url), tostring(method or "GET"), tostring(body or "")}
    for _, header in ipairs(headers or {}) do
        args[#args + 1] = tostring(header[1])
        args[#args + 1] = tostring(header[2])
    end
    local ok, future = pcall(card.object.request, card.object, table.unpack(args))
    if not ok then
        return nil, tostring(future)
    end
    if future == nil then
        return nil, "the internet card returned no request"
    end
    return setmetatable({future = future, card = card, done = false}, Request)
end

return internetLib
