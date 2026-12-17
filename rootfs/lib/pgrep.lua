-- lib/pgrep.lua
-- Builds pgrep and pkill (bin/pgrep.lua, bin/pkill.lua), like procps':
--   pgrep [-lfaxc] PATTERN   prints the PIDs of processes whose name matches
--   pkill [-SIGNAL] PATTERN  sends them a signal (TERM by default)
--
-- PATTERN is an extended regular expression (see lib/regex.lua), matched
-- against the command's name, or with -f its whole command line.
local command = require("command")
local processLib = require("process")
local regex = require("regex")

local SIGNALS = {HUP = 1, INT = 2, KILL = 9, TERM = 15, CONT = 18, STOP = 19}

--- Builds pgrep, or pkill when `kill` is true.
local function build(kill)
    local name = kill and "pkill" or "pgrep"
    local cmd = command(name, kill and "Send a signal to processes by name." or "List the PIDs of processes by name.",
        kill and "pkill -9 NAME sends KILL; the default is TERM. Signals: HUP INT KILL TERM CONT STOP." or nil)
    cmd:argument("pattern", "Extended regular expression for the name.")
    cmd:flag("-f --full", "Match the whole command line, not just the name.")
    cmd:flag("-x --exact", "The pattern must match the whole name.")
    if kill then
        cmd:option("-s --signal", "The signal to send."):argname("SIGNAL")
        cmd:flag("-e --echo", "Print what is killed.")
    else
        cmd:flag("-l --list-name", "Print the name too.")
        cmd:flag("-a --list-full", "Print the whole command line too.")
        cmd:flag("-c --count", "Print only how many processes match.")
    end

    function cmd.run(opts, shell)
        local ok, matcher = pcall(regex.compile, {opts.pattern}, {extended = true, line = opts.exact})
        if not ok then
            shell.eprint(name .. ": " .. tostring(matcher))
            return 2
        end
        local signal = "TERM"
        if kill and opts.signal then
            signal = opts.signal:upper():gsub("^SIG", "")
            local number = tonumber(signal)
            if number then
                for n, v in pairs(SIGNALS) do
                    if v == number then
                        signal = n
                    end
                end
            end
            if not SIGNALS[signal] then
                shell.eprint(name .. ": invalid signal: " .. opts.signal)
                return 2
            end
        end
        -- Never itself (or its own pipeline), as procps leaves itself out.
        local me = processLib.running()
        local found = {}
        for _, entry in ipairs(processLib.list()) do
            local subject = opts.full and entry.args or entry.comm
            if entry ~= me and matcher:test(subject) then
                found[#found + 1] = entry
            end
        end
        if opts.count then
            shell.print(tostring(#found))
        end
        for _, entry in ipairs(found) do
            if kill then
                local sent, err = processLib.signal(entry.pid, signal)
                if not sent then
                    shell.eprint(("%s: killing pid %d failed: %s"):format(name, entry.pid, err))
                elseif opts.echo then
                    shell.print(("%s killed (pid %d)"):format(entry.comm, entry.pid))
                end
            elseif not opts.count then
                if opts.list_full then
                    shell.print(entry.pid .. " " .. entry.args)
                elseif opts.list_name then
                    shell.print(entry.pid .. " " .. entry.comm)
                else
                    shell.print(tostring(entry.pid))
                end
            end
        end
        return #found > 0 and command.OK or command.FAILURE
    end

    -- pkill -9 NAME, pkill -KILL NAME: the signal as an option, like kill.
    if kill then
        local execute = cmd.execute
        function cmd.execute(self, args, shell)
            local fixed = {}
            for i, arg in ipairs(args) do
                local sig = i == 1 and arg:match("^%-(%u+)$") or (i == 1 and arg:match("^%-(%d+)$"))
                if sig and (SIGNALS[sig] or SIGNALS[sig:gsub("^SIG", "")] or tonumber(sig)) then
                    fixed[#fixed + 1] = "--signal=" .. sig
                else
                    fixed[#fixed + 1] = arg
                end
            end
            return execute(self, fixed, shell)
        end
    end
    return cmd
end

return build
