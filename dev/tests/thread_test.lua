-- Tests for lib/thread.lua.
local lu = luaunit
local threadLib = require("thread")
local log = require("log")

TestThread = {}

function TestThread:setUp()
    self.saved = { dir = log.dir, echo = log.echo }
    log.dir = "/root/test-logs"
    log.echo = false
    filesystem.createDir(log.dir)
end

function TestThread:tearDown()
    log.dir, log.echo = self.saved.dir, self.saved.echo
end

function TestThread:testCreateNeedsAFunction()
    local ok, err = threadLib.create("bad", "not a function")
    lu.assertFalse(ok)
    lu.assertStrContains(err, "must have a function")
end

function TestThread:testEnvOnlyAffectsTheThreadFunction()
    local env = {}
    local function sibling()
        return filesystem
    end
    threadLib.create("env", function()
        marker = true
    end, env)
    -- Another function from the same file still sees the normal globals.
    lu.assertNotNil(sibling())
    lu.assertNil(rawget(_G, "marker"))
end

function TestThread:testFirstResumeGetsParams()
    local env = {}
    local ok, t = threadLib.create("params", function(params)
        got = params[1] .. params[2]
    end, env, "hello ", "world")
    lu.assertTrue(ok)
    t:resume()
    lu.assertEquals(env.got, "hello world")
end

function TestThread:testPushedEventsReachPullEvent()
    local env = { pairs = pairs }
    local _, t = threadLib.create("events", function()
        while true do
            local e = pullEvent()
            if e[1] then
                seen = e[1]
            end
            coroutine.yield()
        end
    end, env)
    t:resume()
    lu.assertNil(env.seen)
    t:pushEvent("ping")
    t:resume()
    lu.assertEquals(env.seen, "ping")
end

function TestThread:testCrashIsLoggedAndThreadRestarts()
    local env = { error = error }
    local _, t = threadLib.create("boom", function()
        error("kaboom")
    end, env)
    t:resume()
    -- restart() clears t.logs, so the log file is the only record of the crash.
    log.flush()
    local f = filesystem.open(log.dir .. "/latest.log", "r")
    local text = f:read(1000000)
    f:close()
    lu.assertStrContains(text, "thread:boom")
    lu.assertStrContains(text, "kaboom")
    -- It was set up to start again from the top.
    lu.assertTrue(t.isFirstStart)
    lu.assertTrue(t.isAlive)
end
