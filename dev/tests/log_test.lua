-- Tests for lib/log.lua.
local lu = luaunit
local log = require("log")

local function read(vpath)
    local f = filesystem.open(vpath, "r")
    if not f then return nil end
    local out = {}
    while true do
        local chunk = f:read(4096)
        if chunk == nil then break end
        out[#out + 1] = chunk
    end
    f:close()
    return table.concat(out)
end

TestLog = {}

function TestLog:setUp()
    -- Write to /tmp, not the OS's real log in /var/log.
    self.saved = { dir = log.dir, echo = log.echo, capture = log.capture_print }
    log.dir = "/tmp/test-logs"
    log.echo = false
    log.capture_print = false
    log.started = false
    log.buffer = {}
    filesystem.createDir(log.dir)
    filesystem.remove(log.dir .. "/lua-os.log")
    filesystem.remove(log.dir .. "/lua-os.log.1")
end

function TestLog:tearDown()
    log.dir, log.echo, log.capture_print = self.saved.dir, self.saved.echo, self.saved.capture
    log.started = false
    log.buffer = {}
end

function TestLog:testInfoIsBufferedUntilFlush()
    log.start()
    log.flush()
    log.info("test", "hello ", 42)
    lu.assertNotStrContains(read(log.dir .. "/lua-os.log"), "hello 42")
    log.flush()
    lu.assertStrContains(read(log.dir .. "/lua-os.log"), "INFO  test: hello 42")
end

function TestLog:testErrorIsWrittenImmediately()
    log.start()
    log.error("test", "it broke")
    lu.assertStrContains(read(log.dir .. "/lua-os.log"), "ERROR test: it broke")
end

function TestLog:testLevelFilter()
    log.level = log.levels.WARN
    log.start()
    log.info("test", "quiet")
    log.warn("test", "loud")
    log.flush()
    log.level = 1
    local text = read(log.dir .. "/lua-os.log")
    lu.assertNotStrContains(text, "quiet")
    lu.assertStrContains(text, "loud")
end

function TestLog:testPreviousBootIsKept()
    log.start()
    log.error("test", "first boot")
    -- Simulate a reboot.
    log.started = false
    log.start()
    log.flush()
    lu.assertStrContains(read(log.dir .. "/lua-os.log.1"), "first boot")
    lu.assertNotStrContains(read(log.dir .. "/lua-os.log"), "first boot")
end
