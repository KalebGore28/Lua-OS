-- Tests for lib/thread.lua and lib/process.lua.
local lu = luaunit
local threadLib = require("thread")
local processLib = require("process")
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

function TestThread:testFirstResumeGetsThreadAndParams()
    local got
    local ok, t = threadLib.create("params", function(thread, a, b)
        got = {thread, a .. b}
    end, "hello ", "world")
    lu.assertTrue(ok)
    t:resume()
    lu.assertIs(got[1], t)
    lu.assertEquals(got[2], "hello world")
end

function TestThread:testFinishedThreadIsKilledNotRestarted()
    local runs = 0
    local _, t = threadLib.create("once", function()
        runs = runs + 1
    end)
    lu.assertFalse(t:resume())
    lu.assertFalse(t.isAlive)
    t:resume()
    lu.assertEquals(runs, 1)
end

function TestThread:testPushedEventsReachPullEvent()
    local seen
    local _, t = threadLib.create("events", function(thread)
        while true do
            local e = thread:pullEvent()
            if e then
                seen = e[1]
            end
            coroutine.yield()
        end
    end)
    t:resume()
    lu.assertNil(seen)
    t:pushEvent("ping")
    t:resume()
    lu.assertEquals(seen, "ping")
end

function TestThread:testCrashIsLoggedAndThreadRestarts()
    local _, t = threadLib.create("boom", function()
        error("kaboom")
    end)
    t:resume()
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

function TestThread:testCrashingThreadIsKilledAfterItsRestarts()
    local _, t = threadLib.create("loop", function()
        error("again")
    end)
    for _ = 1, t.autoRestarts + 1 do
        t:resume()
    end
    lu.assertFalse(t.isAlive)
end

function TestThread:testProcessGetsItselfAndRunsChildThreads()
    local ticks = 0
    local ok, p = processLib.create("proc", function(process, step)
        process:newThread("child", function(thread)
            while true do
                ticks = ticks + step
                coroutine.yield()
            end
        end)
        while true do
            process:resumeThreads()
            coroutine.yield()
        end
    end, 2)
    lu.assertTrue(ok)
    p:resume()
    p:resume()
    lu.assertEquals(ticks, 4)
    lu.assertNotNil(p:getThread("child"))
end
