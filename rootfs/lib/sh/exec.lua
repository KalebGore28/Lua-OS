-- lib/sh/exec.lua
-- Runs shell-language trees (lib/sh/parse.lua): for the interactive shell
-- (bin/sh.lua) and for scripts (sh FILE, ./script.sh, services).
--
-- A context (ctx) is one shell's state: variables, functions, $1..., $?,
-- options (set -e, set -x), the current folder and where output goes. Two
-- kinds of "host" run its commands:
--   - the interactive shell gives each pipeline to its job control
--     (bin/sh.lua), so Ctrl+Z, & and jobs work as before;
--   - a script runs inside one job (or service) of its own: its commands
--     run as coroutines it schedules itself (nestedHost below), each with
--     a PID of its own in the process table.
--
-- Built-in commands that change the shell itself live here: : true false
-- exit return break continue export unset set shift . source eval read
-- local test [ type wait. Everything else is a command in $PATH: a .lua
-- file, or a script (a text file starting with #!).
local parse = require("sh/parse")
local expand = require("sh/expand")
local io_ = require("sh/io")
local files = require("files")
local log = require("log")

local exec = {}

local concat, insert, remove = table.concat, table.insert, table.remove

-- How often a long-running script lets the rest of the computer run: after
-- this many ms, or this many commands and loop rounds, whichever is first.
local SLICE_MS = 20
local SLICE_STEPS = 200

--- Control flow travels as errors: break, continue, return, exit, and
--- interrupt (Ctrl+C or kill).
local function control(kind, value)
    error({sh_control = kind, value = value}, 0)
end

local function isControl(err, kind)
    return type(err) == "table" and err.sh_control ~= nil and (kind == nil or err.sh_control == kind)
end

--- Resolves "." and ".." in a path, relative to `cwd`.
local function normalize(path, cwd)
    if path:sub(1, 1) ~= "/" then
        path = (cwd or "/") .. "/" .. path
    end
    local parts = {}
    for part in path:gmatch("[^/]+") do
        if part == ".." then
            remove(parts)
        elseif part ~= "." then
            insert(parts, part)
        end
    end
    return "/" .. concat(parts, "/")
end
exec.normalize = normalize

---------------------------------------------------------------------------
-- Contexts

local Ctx = {}
Ctx.__index = Ctx

--- A new context.
---   api        where it prints and reads (a shell API: print, eprint,
---              readLine, tick, stopped, ...)
---   host       how pipelines run (exec.nestedHost by default)
---   vars       variables (a table to share, or nil for a new one)
---   exported   names that commands and scripts started from here see
---   positional {[0] = name, ...}
---   cwd        the current folder (scripts); the interactive shell's host
---              gives resolve/setCwd instead
function exec.newContext(opts)
    local ctx = setmetatable({
        api = opts.api,
        host = opts.host or exec.nestedHost,
        vars = opts.vars or {},
        exported = opts.exported or {},
        functions = opts.functions or {},
        positional = opts.positional or {[0] = "sh"},
        options = opts.options or {},
        status = 0,
        pid = opts.pid,
        cwd = opts.cwd,
        io = {}, -- redirections in force: out, err, input (nil: the api's own)
        background = {}, -- scripts: jobs started with &
        frames = {}, -- function calls: {saved locals}
        loops = 0, -- how many loops we're in (for break/continue)
        conditions = 0, -- inside an if/while condition or && || (set -e)
        last_yield = computer.millis(),
        interactive = opts.interactive
    }, Ctx)
    if ctx.cwd then
        ctx.vars.PWD = ctx.cwd
    end
    return ctx
end

function Ctx:get(name)
    local value = self.vars[name]
    if value == nil then
        return nil
    end
    return tostring(value)
end

function Ctx:set(name, value)
    self.vars[name] = value
end

function Ctx:resolve(path)
    if self.host.resolve then
        return self.host.resolve(self, path)
    end
    if path == nil or path == "" then
        return self.cwd or "/"
    end
    return normalize(path, self.cwd or "/")
end

function Ctx:setCwd(path)
    if self.host.setCwd then
        return self.host.setCwd(self, path)
    end
    local full = self:resolve(path)
    if not filesystem.exists(full) then
        return false, "No such file or directory"
    elseif not filesystem.isDir(full) then
        return false, "Not a directory"
    end
    self.vars.OLDPWD = self.cwd
    self.cwd, self.vars.PWD = full, full
    return true
end

--- Where output goes now: a sink (lib/sh/io.lua).
function Ctx:outSink()
    return self.io.out or self.host.screenOut(self)
end

function Ctx:errSink()
    return self.io.err or self.host.screenErr(self)
end

--- Where input comes from now: a source, or nil for the keyboard of the
--- interactive shell.
function Ctx:inputSource()
    return self.io.input or self.host.input(self)
end

function Ctx:print(...)
    self:outSink().print(...)
end

function Ctx:eprint(...)
    self:errSink().print(...)
end

--- True after Ctrl+C or kill.
function Ctx:stopped()
    if self.interrupted then
        return true
    end
    local api = self.api
    return api ~= nil and api.stopped ~= nil and api.stopped() == true
end

--- Lets the rest of the computer run if this context has run for a while.
--- Raises an interrupt if it was stopped meanwhile.
function Ctx:maybeYield()
    local now = computer.millis()
    self.steps = (self.steps or 0) + 1
    if now - self.last_yield >= SLICE_MS or self.steps >= SLICE_STEPS then
        self.last_yield, self.steps = now, 0
        if not self.host.idle(self) then
            self.interrupted = true
        end
    end
    if self:stopped() then
        control("interrupt")
    end
end

--- The variables a command started from here sees: exported ones.
function Ctx:environment()
    local env = {}
    for name in pairs(self.exported) do
        if self.vars[name] ~= nil then
            env[name] = self.vars[name]
        end
    end
    return env
end

--- A copy for ( ... ), a pipeline's built-ins and background jobs: its
--- variable changes don't come back.
function Ctx:subshell(api, host)
    local vars, exported, functions = {}, {}, {}
    for k, v in pairs(self.vars) do
        vars[k] = v
    end
    for k, v in pairs(self.exported) do
        exported[k] = v
    end
    for k, v in pairs(self.functions) do
        functions[k] = v
    end
    local positional = {}
    for k, v in pairs(self.positional) do
        positional[k] = v
    end
    local options = {e = self.options.e, x = self.options.x}
    local child = exec.newContext({
        api = api or self.api,
        host = host or (api and exec.nestedHost) or self.host,
        vars = vars,
        exported = exported,
        functions = functions,
        positional = positional,
        options = options,
        pid = api and api.pid or self.pid,
        cwd = (api or host) and self:resolve(".") or self.cwd
    })
    child.status = self.status
    child.lastBg = self.lastBg
    if not api then
        child.io = {out = self.io.out, err = self.io.err, input = self.io.input}
    end
    return child
end

--- Runs source text and returns what it printed (for $(...)), with the
--- last newlines removed.
function Ctx:capture(code)
    local tree, err = parse.parse(code)
    if not tree then
        expand.fail(err)
    end
    -- In a subshell, as sh does: its variables don't come back.
    local pipe = io_.pipe()
    local sub = self:subshell()
    sub.io.out = pipe
    local status = exec.runTop(sub, tree)
    if sub.interrupted then
        control("interrupt")
    end
    self.captured, self.status = status, status
    local text = concat(pipe.drain(), "\n")
    return (text:gsub("\n+$", ""))
end

---------------------------------------------------------------------------
-- Showing commands (for jobs and ps): the tree back as text.

local describeList

local function describeRedirs(redirs)
    local parts = {}
    for _, r in ipairs(redirs or {}) do
        local fd = (r.fd == 2 or (r.fd == 0 and r.op ~= "<" and r.op ~= "<&")) and tostring(r.fd) or ""
        parts[#parts + 1] = fd .. r.op .. (r.dup and "" or " ") .. r.target
    end
    return #parts > 0 and " " .. concat(parts, " ") or ""
end

--- A command as text.
function exec.describe(cmd)
    local t = cmd.type
    if t == "simple" then
        local parts = {}
        for _, a in ipairs(cmd.assigns) do
            parts[#parts + 1] = a.name .. "=" .. a.value
        end
        for _, w in ipairs(cmd.words) do
            parts[#parts + 1] = w
        end
        return concat(parts, " ") .. describeRedirs(cmd.redirs)
    elseif t == "group" then
        return "{ " .. describeList(cmd.body) .. "; }" .. describeRedirs(cmd.redirs)
    elseif t == "subshell" then
        return "( " .. describeList(cmd.body) .. " )" .. describeRedirs(cmd.redirs)
    elseif t == "loop" then
        return (cmd.until_ and "until " or "while ") .. describeList(cmd.cond) .. "; do " .. describeList(cmd.body) ..
                   "; done" .. describeRedirs(cmd.redirs)
    elseif t == "for" then
        return "for " .. cmd.name .. (cmd.words and " in " .. concat(cmd.words, " ") or "") .. "; do " ..
                   describeList(cmd.body) .. "; done" .. describeRedirs(cmd.redirs)
    elseif t == "if" then
        return "if " .. describeList(cmd.clauses[1].cond) .. "; then ...; fi" .. describeRedirs(cmd.redirs)
    elseif t == "case" then
        return "case " .. cmd.word .. " in ...; esac" .. describeRedirs(cmd.redirs)
    elseif t == "function" then
        return cmd.name .. " () ..."
    end
    return t
end

local function describePipeline(p)
    local parts = {}
    for _, c in ipairs(p.commands) do
        parts[#parts + 1] = exec.describe(c)
    end
    return (p.bang and "! " or "") .. concat(parts, " | ")
end

describeList = function(list)
    local parts = {}
    for _, item in ipairs(list.items) do
        local text = describePipeline(item.node.first)
        for _, r in ipairs(item.node.rest) do
            text = text .. " " .. r.op .. " " .. describePipeline(r.pipeline)
        end
        parts[#parts + 1] = text .. (item.background and " &" or "")
    end
    return concat(parts, "; ")
end
exec.describeList = describeList

---------------------------------------------------------------------------
-- Redirections

--- Applies redirections to an io table {out, err, input} (sinks), in
--- order, like sh: "> f 2>&1" sends both to f, "2>&1 > f" only the output.
--- Returns the new io table and the sinks opened (to close), or nil and an
--- error.
function exec.redirect(ctx, io, redirs)
    io = {out = io.out, err = io.err, input = io.input}
    local opened = {}
    for _, r in ipairs(redirs or {}) do
        if r.dup then
            if r.fd == 2 and r.dup == 1 then
                io.err = io.out
            elseif r.fd == 1 and r.dup == 2 then
                io.out = io.err
            elseif r.fd == r.dup then
                -- >&1: nothing to do
            else
                return nil, nil, r.dup .. ": Bad file descriptor"
            end
        else
            -- The target must be one word, as in sh ("> $EMPTY" is an error).
            local words = expand.fields(r.target, ctx)
            if #words ~= 1 then
                return nil, opened, r.target .. ": ambiguous redirect"
            end
            local shown = words[1]
            local path = ctx:resolve(shown)
            if r.op == "<" then
                local source, err = io_.openInput(path, shown)
                if not source then
                    return nil, opened, err
                end
                io.input = source
            else
                local sink, err = io_.openOutput(path, shown, r.op == ">>")
                if not sink then
                    return nil, opened, err
                end
                opened[#opened + 1] = sink
                if r.fd == 2 then
                    io.err = sink
                else
                    io.out = sink
                end
            end
        end
    end
    return io, opened
end

local function closeAll(list)
    for _, sink in ipairs(list or {}) do
        sink.close()
    end
end

--- Runs fn with redirections in force in ctx. Returns fn's status.
local function withRedirects(ctx, redirs, fn)
    if not redirs or #redirs == 0 then
        return fn()
    end
    local current = {out = ctx:outSink(), err = ctx:errSink(), input = ctx.io.input}
    local io, opened, err = exec.redirect(ctx, current, redirs)
    if not io then
        closeAll(opened)
        ctx:eprint("sh: " .. err)
        return 1
    end
    local saved = ctx.io
    ctx.io = io
    local ok, result = pcall(fn)
    ctx.io = saved
    closeAll(opened)
    if not ok then
        error(result, 0)
    end
    return result
end

---------------------------------------------------------------------------
-- Commands

local builtins = {}
exec.builtins = builtins

-- Built-ins that read input; the interactive shell runs them as a job so
-- they get the keyboard (and Ctrl+C).
local READS = {read = true}

--- Where a command is: "builtin", "function", or a file path ("lua" or
--- "script"), or nil.
function exec.find(ctx, name)
    if ctx.functions[name] then
        return "function"
    end
    if (ctx.host.builtins and ctx.host.builtins[name]) or builtins[name] then
        return "builtin"
    end
    local function check(path)
        if filesystem.isFile(path) then
            return path:match("%.lua$") and "lua" or "script", path
        end
        if filesystem.isFile(path .. ".lua") then
            return "lua", path .. ".lua"
        end
        return nil
    end
    if name:find("/") then
        return check(ctx:resolve(name))
    end
    if not name:match("^[%w_%-%.%+]+$") then
        return nil
    end
    for dir in (ctx:get("PATH") or "/bin"):gmatch("[^:]+") do
        local path = dir .. "/" .. name .. ".lua"
        if filesystem.isFile(path) then
            return "lua", path
        end
        path = dir .. "/" .. name
        if filesystem.isFile(path) then
            return "script", path
        end
    end
    return nil
end

--- Expands a simple command: its words, assignments and redirections.
function exec.prepare(ctx, cmd)
    local fields = {}
    for _, word in ipairs(cmd.words) do
        for _, field in ipairs(expand.fields(word, ctx)) do
            fields[#fields + 1] = field
        end
    end
    local assigns = {}
    for _, a in ipairs(cmd.assigns) do
        assigns[#assigns + 1] = {name = a.name, value = expand.string(a.value, ctx)}
    end
    return {fields = fields, assigns = assigns, redirs = cmd.redirs}
end

local function trace(ctx, fields, assigns)
    if ctx.options.x then
        local parts = {}
        for _, a in ipairs(assigns or {}) do
            parts[#parts + 1] = a.name .. "=" .. a.value
        end
        for _, f in ipairs(fields) do
            parts[#parts + 1] = f
        end
        ctx:eprint("+ " .. concat(parts, " "))
    end
end

--- Calls a shell function with arguments.
local function callFunction(ctx, name, args)
    local saved = ctx.positional
    local positional = {[0] = saved[0]}
    for i, v in ipairs(args) do
        positional[i] = v
    end
    ctx.positional = positional
    local frame = {}
    insert(ctx.frames, frame)
    local ok, result = pcall(exec.runCommand, ctx, ctx.functions[name])
    remove(ctx.frames)
    -- local variables go back to what they were
    for var, old in pairs(frame) do
        if old == false then
            ctx.vars[var] = nil
        else
            ctx.vars[var] = old
        end
    end
    ctx.positional = saved
    if ok then
        return result
    elseif isControl(result, "return") then
        return result.value
    end
    error(result, 0)
end

--- Runs a built-in or function in ctx itself, with its redirections.
local function runInShell(ctx, kind, prepared)
    local name = prepared.fields[1]
    local args = {table.unpack(prepared.fields, 2)}
    return withRedirects(ctx, prepared.redirs, function()
        if kind == "function" then
            return callFunction(ctx, name, args)
        elseif ctx.host.builtins and ctx.host.builtins[name] then
            return ctx.host.builtins[name](ctx, args) -- the interactive shell's own
        end
        return builtins[name](ctx, args)
    end)
end

--- One command of a pipeline, ready for a host to run:
---   {name, args, kind = "lua"|"script"|"builtin"|"function"|"node"|"none",
---    path, fn = function(api) -> status (for everything but "lua"),
---    env (assignments just for it)}
function exec.stage(ctx, cmd, prepared, inShell)
    if cmd.type ~= "simple" then
        -- A compound command in a pipeline runs in a subshell.
        return {
            name = cmd.type == "loop" and (cmd.until_ and "until" or "while") or cmd.type,
            args = {},
            kind = "node",
            redirs = {},
            fn = function(api)
                local sub = ctx:subshell(api)
                return exec.runTop(sub, cmd)
            end
        }
    end
    prepared = prepared or exec.prepare(ctx, cmd)
    local name = prepared.fields[1]
    local args = {table.unpack(prepared.fields, 2)}
    local stage = {name = name, args = args, redirs = prepared.redirs}
    if not name then
        stage.kind = "none"
        stage.fn = function()
            return 0
        end
        return stage
    end
    local env = {}
    for _, a in ipairs(prepared.assigns) do
        env[a.name] = a.value
    end
    stage.env = next(env) and env or nil
    trace(ctx, prepared.fields, prepared.assigns)
    local kind, path = exec.find(ctx, name)
    stage.kind, stage.path = kind, path
    if kind == "lua" then
        return stage
    elseif kind == "script" then
        stage.fn = function(api)
            local script_args = {path}
            for _, a in ipairs(args) do
                script_args[#script_args + 1] = a
            end
            return exec.shCommand(script_args, api)
        end
    elseif (kind == "builtin" or kind == "function") and inShell then
        -- read typed at the prompt: a job (for the keyboard), but its
        -- variables are the shell's.
        stage.fn = function(api)
            local proxy = setmetatable({api = api, io = {input = {readLine = api.readLine}}}, {__index = ctx})
            local ok, result = pcall(runInShell, proxy, kind, {fields = prepared.fields, redirs = {}})
            if ok then
                return result
            end
            return exec.finish(proxy, result)
        end
    elseif kind == "builtin" or kind == "function" then
        -- The interactive shell's own (jobs, kill...) stay its own.
        local own = kind == "builtin" and ctx.host.builtins and ctx.host.builtins[name]
        stage.fn = function(api)
            local sub = ctx:subshell(api)
            for k, v in pairs(env) do
                sub.vars[k] = v
            end
            local ok, result
            if own then
                ok, result = pcall(own, sub, args)
            else
                ok, result = pcall(runInShell, sub, kind, {fields = prepared.fields, redirs = {}})
            end
            if ok then
                return result
            end
            return exec.finish(sub, result)
        end
    else
        stage.kind = "missing"
        stage.fn = function(api)
            api.eprint(name .. ": command not found")
            return 127
        end
    end
    return stage
end

--- Turns a caught error into an exit status (printing it if it's one).
function exec.finish(ctx, err)
    if isControl(err, "exit") or isControl(err, "return") then
        return err.value
    elseif isControl(err, "interrupt") then
        return 130
    elseif isControl(err) then
        return ctx.status or 0 -- break/continue outside a loop
    elseif type(err) == "table" and err.sh_error then
        ctx:eprint("sh: " .. err.sh_error)
        return 1
    end
    error(err, 0)
end

--- Runs a pipeline of one simple command in the current shell if it's a
--- built-in or function (so cd-like changes stay), else through the host.
local function runSimple(ctx, cmd)
    ctx.captured = nil
    local prepared = exec.prepare(ctx, cmd)
    local name = prepared.fields[1]
    if not name then
        -- NAME=value alone, or only redirections ("> file").
        for _, a in ipairs(prepared.assigns) do
            ctx:set(a.name, a.value)
        end
        trace(ctx, {}, prepared.assigns)
        if #prepared.redirs > 0 then
            return withRedirects(ctx, prepared.redirs, function()
                return 0
            end)
        end
        return ctx.captured or 0
    end
    local kind = exec.find(ctx, name)
    if (kind == "builtin" or kind == "function") and not (READS[name] and ctx.host.interactive) then
        trace(ctx, prepared.fields, prepared.assigns)
        -- Assignments before a built-in or function stay, as in sh.
        for _, a in ipairs(prepared.assigns) do
            ctx:set(a.name, a.value)
        end
        return runInShell(ctx, kind, prepared)
    end
    return ctx.host.runPipeline(ctx, {cmd}, false, {[1] = prepared})
end

--- Runs any command node in ctx and returns its status.
function exec.runCommand(ctx, cmd)
    local t = cmd.type
    if t == "simple" then
        return runSimple(ctx, cmd)
    elseif t == "function" then
        ctx.functions[cmd.name] = cmd.body
        return 0
    end
    return withRedirects(ctx, cmd.redirs, function()
        if t == "group" then
            return exec.run(ctx, cmd.body)
        elseif t == "subshell" then
            local sub = ctx:subshell()
            local ok, result = pcall(exec.run, sub, cmd.body)
            if ok then
                return result
            end
            return exec.finish(sub, result)
        elseif t == "if" then
            for _, clause in ipairs(cmd.clauses) do
                ctx.conditions = ctx.conditions + 1
                local ok, s = pcall(exec.run, ctx, clause.cond)
                ctx.conditions = ctx.conditions - 1
                if not ok then
                    error(s, 0)
                end
                if s == 0 then
                    return exec.run(ctx, clause.body)
                end
            end
            if cmd.otherwise then
                return exec.run(ctx, cmd.otherwise)
            end
            return 0
        elseif t == "loop" then
            return exec.loop(ctx, function()
                ctx.conditions = ctx.conditions + 1
                local ok, s = pcall(exec.run, ctx, cmd.cond)
                ctx.conditions = ctx.conditions - 1
                if not ok then
                    error(s, 0)
                end
                if cmd.until_ then
                    return s ~= 0
                end
                return s == 0
            end, function()
                return exec.run(ctx, cmd.body)
            end)
        elseif t == "for" then
            local words = {}
            if cmd.words then
                for _, word in ipairs(cmd.words) do
                    for _, field in ipairs(expand.fields(word, ctx)) do
                        words[#words + 1] = field
                    end
                end
            else
                for i = 1, #ctx.positional do
                    words[i] = ctx.positional[i]
                end
            end
            local index = 0
            return exec.loop(ctx, function()
                index = index + 1
                if index > #words then
                    return false
                end
                ctx:set(cmd.name, words[index])
                return true
            end, function()
                return exec.run(ctx, cmd.body)
            end)
        elseif t == "case" then
            local word = expand.string(cmd.word, ctx)
            for _, item in ipairs(cmd.items) do
                for _, pattern in ipairs(item.patterns) do
                    if word:match(expand.pattern(pattern, ctx)) then
                        return exec.run(ctx, item.body)
                    end
                end
            end
            return 0
        end
        error("unknown command type " .. tostring(t))
    end)
end

--- A loop: while more() do body() end, with break and continue.
function exec.loop(ctx, more, body)
    local status = 0
    ctx.loops = ctx.loops + 1
    while true do
        ctx:maybeYield()
        local ok, keep = pcall(more)
        if not ok then
            ctx.loops = ctx.loops - 1
            error(keep, 0)
        end
        if not keep then
            break
        end
        local ok2, result = pcall(body)
        if ok2 then
            status = result
        elseif isControl(result, "break") then
            if result.value > 1 then
                ctx.loops = ctx.loops - 1
                control("break", result.value - 1)
            end
            break
        elseif isControl(result, "continue") then
            if result.value > 1 then
                ctx.loops = ctx.loops - 1
                control("continue", result.value - 1)
            end
        else
            ctx.loops = ctx.loops - 1
            error(result, 0)
        end
    end
    ctx.loops = ctx.loops - 1
    return status
end

--- Runs a pipeline node.
local function runPipeline(ctx, node)
    local status
    if #node.commands == 1 then
        status = exec.runCommand(ctx, node.commands[1])
    else
        status = ctx.host.runPipeline(ctx, node.commands, false)
    end
    if node.bang then
        status = status == 0 and 1 or 0
    end
    return status
end

--- Runs a list (commands separated by ; & or new lines).
function exec.run(ctx, list)
    local status = 0
    for _, item in ipairs(list.items) do
        ctx:maybeYield()
        if item.background then
            status = exec.background(ctx, item.node)
        else
            local andor = item.node
            local last = #andor.rest == 0
            if not last then
                ctx.conditions = ctx.conditions + 1
            end
            local ok, s = pcall(runPipeline, ctx, andor.first)
            if not last then
                ctx.conditions = ctx.conditions - 1
            end
            if not ok then
                error(s, 0)
            end
            status = s
            local final_ran = last and not andor.first.bang
            for k, part in ipairs(andor.rest) do
                ctx.status = status
                if (part.op == "&&" and status == 0) or (part.op == "||" and status ~= 0) then
                    local final = k == #andor.rest
                    if not final then
                        ctx.conditions = ctx.conditions + 1
                    end
                    ok, s = pcall(runPipeline, ctx, part.pipeline)
                    if not final then
                        ctx.conditions = ctx.conditions - 1
                    end
                    if not ok then
                        error(s, 0)
                    end
                    status = s
                    final_ran = final and not part.pipeline.bang
                end
            end
            -- set -e: a failure that isn't being tested ends the script
            -- (the commands before && and || are being tested).
            if status ~= 0 and ctx.options.e and ctx.conditions == 0 and final_ran then
                ctx.status = status
                control("exit", status)
            end
        end
        ctx.status = status
    end
    return status
end

--- cmd & : runs an and-or list in the background.
function exec.background(ctx, andor)
    -- A single simple command or pipeline: the host's own background job.
    if #andor.rest == 0 and not andor.first.bang then
        local commands = andor.first.commands
        local simple = true
        for _, c in ipairs(commands) do
            if c.type ~= "simple" then
                simple = false
            end
        end
        if simple then
            return ctx.host.runPipeline(ctx, commands, true)
        end
    end
    -- Anything else: a subshell as one job (shown as typed).
    local node = {type = "subshell", body = {type = "list", items = {{node = andor, background = false}}}, redirs = {},
                  shown = describeList({items = {{node = andor}}})}
    return ctx.host.runPipeline(ctx, {node}, true)
end

--- Runs a tree at the top of a script, sourced file or typed line: control
--- flow that escapes becomes a status. Returns the status.
function exec.runTop(ctx, tree)
    local ok, result
    if tree.type == "list" then
        ok, result = pcall(exec.run, ctx, tree)
    else
        ok, result = pcall(exec.runCommand, ctx, tree)
    end
    if ok then
        ctx.status = result
        return result
    end
    local status = exec.finish(ctx, result)
    ctx.status = status
    return status
end

---------------------------------------------------------------------------
-- The host for scripts: commands run as coroutines inside the script's own
-- job or service.

local nested = {}
exec.nestedHost = nested

function nested.screenOut(ctx)
    ctx.base_out = ctx.base_out or io_.apiSink(ctx.api)
    ctx.base_out.tty = ctx.api.isatty and ctx.api.isatty()
    return ctx.base_out
end

function nested.screenErr(ctx)
    ctx.base_err = ctx.base_err or io_.apiSink(ctx.api, true)
    return ctx.base_err
end

function nested.input(ctx)
    ctx.base_in = ctx.base_in or {
        readLine = function()
            return ctx.api.readLine()
        end
    }
    return ctx.base_in
end

--- Waits one tick (and runs background jobs once). False if stopped.
function nested.idle(ctx)
    exec.stepBackground(ctx)
    return ctx.api.tick()
end

--- The shell API a command in a script gets.
local SLEEP_PIECE_S = 0.25 -- the longest a command's sleep waits before looking for Ctrl+C

local function stageApi(ctx, stage)
    local api = setmetatable({}, {__index = ctx.api})
    local out, err, input = stage.io.out, stage.io.err, stage.io.input
    local env = ctx.vars
    if stage.env then
        env = setmetatable(stage.env, {__index = ctx.vars})
    end
    api.env = env
    api.cwd = ctx:resolve(".")
    api.pid = stage.pid
    api.exported = ctx.exported
    api.tty = ctx.api.tty
    function api.resolve(path)
        return ctx:resolve(path)
    end
    function api.setCwd(path)
        local ok, problem = ctx:setCwd(path)
        api.cwd = ctx:resolve(".")
        return ok, problem
    end
    function api.print(...)
        out.print(...)
    end
    function api.printSpans(spans)
        out.printSpans(spans)
    end
    function api.eprint(...)
        err.print(...)
    end
    function api.isatty()
        return out.tty == true
    end
    function api.readLine()
        if not input then
            return nil, true
        end
        return input.readLine()
    end
    function api.stopped()
        return stage.killed or stage.interrupted or out.broken == true or ctx:stopped()
    end
    function api.tick()
        coroutine.yield()
        return not api.stopped()
    end
    -- With nothing in the background to keep running, a command sleeps
    -- through its caller's own sleep (a service's isn't resumed until it is
    -- due), in pieces short enough to see Ctrl+C or a kill.
    function api.sleep(seconds)
        local deadline = computer.millis() + seconds * 1000
        local base = ctx.api and ctx.api.sleep
        while computer.millis() < deadline do
            if base and #ctx.background == 0 then
                if not base(math.min((deadline - computer.millis()) / 1000, SLEEP_PIECE_S)) or api.stopped() then
                    return false
                end
            elseif not api.tick() then
                return false
            end
        end
        return true
    end
    return api
end

--- Builds a pipeline's stages: pipes first, then each command's own
--- redirections, as sh does. `prepared` holds simple commands already
--- expanded. Returns the stages, or nil and an error.
function exec.buildStages(ctx, commands, prepared)
    local stages, pipes = {}, {}
    for k = 1, #commands - 1 do
        pipes[k] = io_.pipe()
    end
    for k, cmd in ipairs(commands) do
        local stage
        -- A command runSimple already expanded isn't expanded again (its
        -- $(...) would run twice); a lone one stays in the shell.
        stage = exec.stage(ctx, cmd, prepared and prepared[k], #commands == 1 and prepared ~= nil)
        local io = {
            out = pipes[k] or ctx:outSink(),
            err = ctx:errSink(),
            input = pipes[k - 1] or ctx:inputSource()
        }
        local final, opened, err = exec.redirect(ctx, io, stage.redirs)
        if not final then
            closeAll(opened)
            for _, s in ipairs(stages) do
                closeAll(s.opened)
            end
            return nil, err
        end
        stage.io, stage.opened = final, opened
        stage.pipe = pipes[k] -- its own output pipe, used or not
        stages[k] = stage
    end
    for k, pipe in ipairs(pipes) do
        if stages[k].io.out ~= pipe and stages[k].io.err ~= pipe then
            pipe.close() -- its output went to a file
        end
    end
    return stages
end

--- Runs stages as coroutines, in order, once per round. Returns a step
--- function: step() runs one round and returns false once all have ended.
local function scheduler(ctx, stages)
    local processLib = require("process")
    for _, stage in ipairs(stages) do
        stage.pid = processLib:newPid()
        stage.api = stageApi(ctx, stage)
        stage.co = coroutine.create(function()
            if stage.fn then
                return stage.fn(stage.api)
            end
            local cmd = filesystem.doFile(stage.path)
            if type(cmd) == "table" and cmd.execute then
                return cmd:execute(stage.args, stage.api)
            elseif type(cmd) == "function" then
                return cmd(stage.args, stage.api)
            end
            error(stage.path .. " doesn't return a command")
        end)
        local words = {stage.name or "sh"}
        for _, a in ipairs(stage.args or {}) do
            words[#words + 1] = a
        end
        stage.entry = processLib.register({
            pid = stage.pid,
            ppid = ctx.pid or 1,
            comm = stage.name or "sh",
            args = concat(words, " "),
            tty = ctx.api and ctx.api.tty or "?",
            state = function()
                return processLib.running() == stage.entry and "R" or "S"
            end,
            signal = function(name)
                if stage.done then
                    return false, "No such process"
                end
                if name == "KILL" then
                    stage.done, stage.status, stage.co = true, 137, nil
                    processLib.unregister(stage.pid)
                elseif name == "INT" then
                    stage.interrupted = true
                elseif name ~= "STOP" and name ~= "CONT" then
                    stage.killed = true
                end
                return true
            end
        })
    end
    local function finishStage(stage, ok, result)
        stage.done = true
        processLib.unregister(stage.pid)
        if ok then
            stage.status = stage.killed and 143 or (tonumber(result) or 0)
        else
            stage.api.eprint(tostring(stage.name) .. ": " .. tostring(result))
            log.warn("sh", "'", stage.name, "' failed: ", result)
            stage.status = 1
        end
        closeAll(stage.opened)
        if stage.pipe then
            stage.pipe.close()
        end
        if stage.io.input and stage.io.input ~= ctx:inputSource() then
            stage.io.input.broken = true
        end
    end
    return function()
        local running = false
        for _, stage in ipairs(stages) do
            if not stage.done and stage.co then
                processLib.enter(stage.entry)
                local ok, result = coroutine.resume(stage.co)
                processLib.leave()
                if coroutine.status(stage.co) == "dead" then
                    finishStage(stage, ok, result)
                else
                    running = true
                end
            elseif not stage.done then
                stage.done = true
            end
        end
        return running
    end
end

--- Runs a script's background jobs once each, dropping those that ended.
function exec.stepBackground(ctx)
    for k = #ctx.background, 1, -1 do
        local job = ctx.background[k]
        if not job.step() then
            remove(ctx.background, k)
        end
    end
end

function nested.runPipeline(ctx, commands, background, prepared)
    local stages, err = exec.buildStages(ctx, commands, prepared)
    if not stages then
        ctx:eprint("sh: " .. err)
        return 1
    end
    local step = scheduler(ctx, stages)
    if background then
        ctx.background[#ctx.background + 1] = {step = step, pid = stages[#stages].pid, stages = stages}
        ctx.lastBg = stages[#stages].pid
        return 0
    end
    while step() do
        if not nested.idle(ctx) then
            -- Stopped: tell the commands, then let them finish.
            for _, stage in ipairs(stages) do
                stage.interrupted = true
            end
            ctx.interrupted = true
        end
    end
    return stages[#stages].status or 0
end

---------------------------------------------------------------------------
-- Running scripts

--- Runs source text as a script with its own context. Returns the status.
---@param source string
---@param args table {[0] = name, ...}
---@param api table the shell API it runs with
---@param env table|nil variables it starts with
function exec.runScript(source, args, api, env, options)
    local vars, exported = {}, {}
    for name, value in pairs(env or {}) do
        vars[name] = value
        exported[name] = true
    end
    local ctx = exec.newContext({
        api = api,
        vars = vars,
        exported = exported,
        positional = args,
        options = options,
        pid = api.pid,
        cwd = api.cwd or (api.env and api.env.PWD) or vars.PWD or "/"
    })
    local tree, err = parse.parse(source)
    if not tree then
        api.eprint((args[0] or "sh") .. ": " .. err)
        return 2
    end
    local status = exec.runTop(ctx, tree)
    -- Like a shell waiting for its children: background jobs finish first.
    while #ctx.background > 0 do
        exec.stepBackground(ctx)
        if #ctx.background > 0 and not api.tick() then
            for _, job in ipairs(ctx.background) do
                for _, stage in ipairs(job.stages) do
                    stage.killed = true
                end
            end
        end
    end
    return status
end

--- The sh command: sh [-ex] [-c COMMANDS [NAME [ARG...]] | FILE [ARG...]].
--- With neither, it runs what standard input sends (echo ls | sh).
function exec.shCommand(args, api)
    local options = {}
    local i = 1
    local command_text
    while args[i] and args[i]:match("^[-+]%a+$") do
        local on = args[i]:sub(1, 1) == "-"
        for letter in args[i]:sub(2):gmatch(".") do
            if letter == "c" then
                command_text = true
            elseif letter == "e" or letter == "x" then
                options[letter] = on
            else
                api.eprint("sh: -" .. letter .. ": invalid option")
                api.eprint("Usage: sh [-ex] [-c COMMANDS [NAME [ARG...]] | FILE [ARG...]]")
                return 2
            end
        end
        i = i + 1
    end
    -- The variables it starts with: those the caller exported.
    local env = {}
    for name, value in pairs(api.env or {}) do
        if not api.exported or api.exported[name] then
            env[name] = value
        end
    end
    local source, positional
    if command_text then
        source = args[i]
        if not source then
            api.eprint("sh: -c: option requires an argument")
            return 2
        end
        positional = {[0] = args[i + 1] or "sh"}
        for k = i + 2, #args do
            positional[#positional + 1] = args[k]
        end
    elseif args[i] then
        local name = args[i]
        local path = normalize(name, api.cwd or (api.env and api.env.PWD) or "/")
        if filesystem.isDir(path) then
            api.eprint("sh: " .. name .. ": Is a directory")
            return 126
        end
        local data = files.read(path)
        if not data then
            api.eprint("sh: " .. name .. ": No such file or directory")
            return 127
        end
        source = data:gsub("\r\n", "\n")
        positional = {[0] = name}
        for k = i + 1, #args do
            positional[#positional + 1] = args[k]
        end
    else
        -- Standard input, to the end.
        local lines = {}
        while true do
            local line, eof = api.readLine()
            if line then
                lines[#lines + 1] = line
            elseif eof then
                break
            elseif not api.tick() then
                return 130
            end
        end
        source = concat(lines, "\n")
        positional = {[0] = "sh"}
    end
    return exec.runScript(source, positional, api, env, options)
end

---------------------------------------------------------------------------
-- Built-ins: function(ctx, args) -> status. They print with ctx:print and
-- ctx:eprint, so redirections apply.

builtins[":"] = function()
    return 0
end
builtins["true"] = builtins[":"]
builtins["false"] = function()
    return 1
end

local function number(ctx, name, text, default)
    if text == nil then
        return default
    end
    local n = tonumber(text)
    if not n or n ~= math.floor(n) then
        ctx:eprint("sh: " .. name .. ": " .. text .. ": numeric argument required")
        return nil
    end
    return n
end

builtins.exit = function(ctx, args)
    local n = number(ctx, "exit", args[1], ctx.status)
    control("exit", (n or 2) % 256)
end

builtins["return"] = function(ctx, args)
    if #ctx.frames == 0 and not ctx.sourcing then
        ctx:eprint("sh: return: can only `return' from a function or sourced script")
        return 1
    end
    local n = number(ctx, "return", args[1], ctx.status)
    control("return", (n or 2) % 256)
end

local function loopControl(kind)
    return function(ctx, args)
        local n = number(ctx, kind, args[1], 1)
        if not n then
            return 1
        end
        if n < 1 then
            ctx:eprint("sh: " .. kind .. ": " .. args[1] .. ": loop count out of range")
            return 1
        end
        if ctx.loops == 0 then
            ctx:eprint("sh: " .. kind .. ": only meaningful in a `for', `while', or `until' loop")
            return 0
        end
        control(kind, math.min(n, ctx.loops))
    end
end
builtins["break"] = loopControl("break")
builtins["continue"] = loopControl("continue")

--- NAME or NAME=value arguments of export, local.
local function assignments(ctx, args, each)
    local status = 0
    for _, arg in ipairs(args) do
        local name, value = arg:match("^([^=]*)=(.*)$")
        name = name or arg
        if not name:match("^[%a_][%w_]*$") then
            ctx:eprint("sh: `" .. arg .. "': not a valid identifier")
            status = 1
        else
            each(name, value)
        end
    end
    return status
end

--- A value quoted so the shell would read it back the same.
local function quote(value)
    if value:match("^[%w_%-%./:,@%%+]*$") and value ~= "" then
        return value
    end
    return "'" .. value:gsub("'", "'\\''") .. "'"
end
exec.quote = quote

builtins.export = function(ctx, args)
    local list = args[1] == "-p" or #args == 0
    if list then
        local names = {}
        for name in pairs(ctx.exported) do
            names[#names + 1] = name
        end
        table.sort(names)
        for _, name in ipairs(names) do
            local value = ctx:get(name)
            ctx:print("export " .. name .. (value and "=" .. quote(value) or ""))
        end
        return 0
    end
    local unexport = args[1] == "-n"
    if unexport then
        table.remove(args, 1)
    end
    return assignments(ctx, args, function(name, value)
        if value then
            ctx:set(name, value)
        end
        ctx.exported[name] = (not unexport) or nil
    end)
end

builtins["local"] = function(ctx, args)
    local frame = ctx.frames[#ctx.frames]
    if not frame then
        ctx:eprint("sh: local: can only be used in a function")
        return 1
    end
    return assignments(ctx, args, function(name, value)
        if frame[name] == nil then
            -- What it was before (false: unset), put back when the function returns.
            local before = ctx.vars[name]
            if before == nil then
                before = false
            end
            frame[name] = before
        end
        ctx:set(name, value or "")
    end)
end

builtins.unset = function(ctx, args)
    local functions = false
    for _, name in ipairs(args) do
        if name == "-f" then
            functions = true
        elseif name ~= "-v" then
            if functions then
                ctx.functions[name] = nil
            else
                ctx.vars[name] = nil
                ctx.exported[name] = nil
            end
        end
    end
    return 0
end

builtins.set = function(ctx, args)
    if #args == 0 then
        local names = {}
        for name in pairs(ctx.vars) do
            if type(name) == "string" and name:match("^[%a_][%w_]*$") then
                names[#names + 1] = name
            end
        end
        table.sort(names)
        for _, name in ipairs(names) do
            ctx:print(name .. "=" .. quote(tostring(ctx.vars[name])))
        end
        return 0
    end
    local i = 1
    while args[i] and args[i]:match("^[-+]%a+$") do
        local on = args[i]:sub(1, 1) == "-"
        for letter in args[i]:sub(2):gmatch(".") do
            if letter == "e" or letter == "x" then
                ctx.options[letter] = on
            else
                ctx:eprint("sh: set: -" .. letter .. ": invalid option")
                return 2
            end
        end
        i = i + 1
    end
    if args[i] == "--" or args[i] then
        if args[i] == "--" then
            i = i + 1
        end
        local positional = {[0] = ctx.positional[0]}
        for k = i, #args do
            positional[#positional + 1] = args[k]
        end
        ctx.positional = positional
    end
    return 0
end

builtins.shift = function(ctx, args)
    local n = number(ctx, "shift", args[1], 1)
    if not n then
        return 1
    end
    if n > #ctx.positional or n < 0 then
        ctx:eprint("sh: shift: " .. n .. ": shift count out of range")
        return 1
    end
    for _ = 1, n do
        remove(ctx.positional, 1)
    end
    return 0
end

--- . FILE / source FILE: runs a file in this shell.
local function source(ctx, args)
    local name = args[1]
    if not name then
        ctx:eprint("sh: .: filename argument required")
        return 2
    end
    local path = ctx:resolve(name)
    if not name:find("/") and not filesystem.isFile(path) then
        for dir in (ctx:get("PATH") or ""):gmatch("[^:]+") do
            if filesystem.isFile(dir .. "/" .. name) then
                path = dir .. "/" .. name
                break
            end
        end
    end
    local data = files.read(path)
    if not data then
        ctx:eprint("sh: " .. name .. ": No such file or directory")
        return 1
    end
    local tree, err = parse.parse((data:gsub("\r\n", "\n")))
    if not tree then
        ctx:eprint("sh: " .. name .. ": " .. err)
        return 2
    end
    local saved = ctx.positional
    if #args > 1 then
        ctx.positional = {[0] = saved[0], table.unpack(args, 2)}
    end
    local was = ctx.sourcing
    ctx.sourcing = true
    local ok, result = pcall(exec.run, ctx, tree)
    ctx.sourcing = was
    ctx.positional = saved
    if ok then
        return result
    elseif isControl(result, "return") then
        return result.value
    end
    error(result, 0)
end
builtins["."] = source
builtins.source = source

builtins.eval = function(ctx, args)
    local text = concat(args, " ")
    if text:match("^%s*$") then
        return 0
    end
    local tree, err = parse.parse(text)
    if not tree then
        ctx:eprint("sh: eval: " .. err)
        return 2
    end
    return exec.run(ctx, tree)
end

--- read [-r] [-p PROMPT] NAME...: a line of input into variables.
builtins.read = function(ctx, args)
    local raw, prompt = false, nil
    local i = 1
    while args[i] and args[i]:match("^%-") do
        if args[i] == "-r" then
            raw = true
        elseif args[i] == "-p" then
            i = i + 1
            prompt = args[i]
        else
            ctx:eprint("sh: read: " .. args[i] .. ": invalid option")
            return 2
        end
        i = i + 1
    end
    local names = {table.unpack(args, i)}
    if #names == 0 then
        names = {"REPLY"}
    end
    if prompt then
        ctx:eprint(prompt)
    end
    local source = ctx:inputSource()
    local line
    while true do
        local got, eof
        if source then
            got, eof = source.readLine()
        else
            got, eof = nil, true
        end
        if got then
            line = got
            break
        elseif eof then
            break
        elseif not ctx.api.tick() then
            control("interrupt")
        end
    end
    if line == nil then
        for _, name in ipairs(names) do
            ctx:set(name, "")
        end
        return 1
    end
    if not raw then
        line = line:gsub("\\(.)", "%1")
    end
    -- Split on spaces; the last name gets the rest of the line.
    local rest = line:match("^%s*(.-)%s*$")
    for k, name in ipairs(names) do
        if k == #names then
            ctx:set(name, rest)
        else
            local word, after = rest:match("^(%S*)%s*(.*)$")
            ctx:set(name, word)
            rest = after
        end
    end
    return 0
end

--- test EXPR / [ EXPR ]: file checks, strings and numbers.
local function test(ctx, args)
    local pos = 1
    local function fail2(message)
        error({sh_test = message}, 0)
    end
    local function int(text)
        local n = tonumber(text)
        if not n or n ~= math.floor(n) then
            fail2(tostring(text) .. ": integer expression expected")
        end
        return n
    end
    local UNARY = {
        ["-e"] = function(a)
            return filesystem.exists(ctx:resolve(a))
        end,
        ["-f"] = function(a)
            return filesystem.isFile(ctx:resolve(a))
        end,
        ["-d"] = function(a)
            return filesystem.isDir(ctx:resolve(a))
        end,
        ["-s"] = function(a)
            local data = filesystem.isFile(ctx:resolve(a)) and files.read(ctx:resolve(a), 1)
            return data ~= nil and data ~= ""
        end,
        ["-r"] = function(a)
            return filesystem.exists(ctx:resolve(a))
        end,
        ["-w"] = function(a)
            return filesystem.exists(ctx:resolve(a))
        end,
        ["-x"] = function(a)
            return filesystem.exists(ctx:resolve(a))
        end,
        ["-z"] = function(a)
            return a == ""
        end,
        ["-n"] = function(a)
            return a ~= ""
        end
    }
    local BINARY = {
        ["="] = function(a, b)
            return a == b
        end,
        ["=="] = function(a, b)
            return a == b
        end,
        ["!="] = function(a, b)
            return a ~= b
        end,
        ["-eq"] = function(a, b)
            return int(a) == int(b)
        end,
        ["-ne"] = function(a, b)
            return int(a) ~= int(b)
        end,
        ["-lt"] = function(a, b)
            return int(a) < int(b)
        end,
        ["-le"] = function(a, b)
            return int(a) <= int(b)
        end,
        ["-gt"] = function(a, b)
            return int(a) > int(b)
        end,
        ["-ge"] = function(a, b)
            return int(a) >= int(b)
        end
    }
    local expr -- forward
    local function primary()
        local a = args[pos]
        if a == nil then
            fail2("argument expected")
        end
        if a == "!" then
            pos = pos + 1
            return not primary()
        elseif a == "(" then
            pos = pos + 1
            local value = expr()
            if args[pos] ~= ")" then
                fail2("`)' expected")
            end
            pos = pos + 1
            return value
        end
        local op = args[pos + 1]
        if op and BINARY[op] and args[pos + 2] ~= nil then
            pos = pos + 3
            return BINARY[op](a, args[pos - 1])
        end
        if UNARY[a] and args[pos + 1] ~= nil then
            pos = pos + 2
            return UNARY[a](args[pos - 1])
        end
        pos = pos + 1
        return a ~= "" -- a lone string: true if not empty
    end
    local function conj()
        local value = primary()
        while args[pos] == "-a" do
            pos = pos + 1
            local right = primary()
            value = value and right
        end
        return value
    end
    expr = function()
        local value = conj()
        while args[pos] == "-o" do
            pos = pos + 1
            local right = conj()
            value = value or right
        end
        return value
    end
    if #args == 0 then
        return 1
    end
    local ok, result = pcall(expr)
    if not ok then
        if type(result) == "table" and result.sh_test then
            ctx:eprint("sh: test: " .. result.sh_test)
            return 2
        end
        error(result, 0)
    end
    if pos <= #args then
        ctx:eprint("sh: test: " .. tostring(args[pos]) .. ": unexpected argument")
        return 2
    end
    return result and 0 or 1
end
builtins.test = test
builtins["["] = function(ctx, args)
    if args[#args] ~= "]" then
        ctx:eprint("sh: [: missing `]'")
        return 2
    end
    return test(ctx, {table.unpack(args, 1, #args - 1)})
end

builtins.type = function(ctx, args)
    local status = 0
    for _, name in ipairs(args) do
        local kind, path = exec.find(ctx, name)
        if kind == "function" then
            ctx:print(name .. " is a function")
        elseif kind == "builtin" then
            ctx:print(name .. " is a shell builtin")
        elseif parse.KEYWORDS[name] then
            ctx:print(name .. " is a shell keyword")
        elseif path then
            ctx:print(name .. " is " .. path)
        else
            ctx:eprint("sh: type: " .. name .. ": not found")
            status = 1
        end
    end
    return status
end

--- wait: until the script's background jobs have ended.
builtins.wait = function(ctx)
    while #ctx.background > 0 do
        if not nested.idle(ctx) then
            control("interrupt")
        end
    end
    return 0
end

return exec
