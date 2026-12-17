-- lib/command.lua
-- The base for shell commands: flags, arguments, --help and errors.
--
-- A command file in bin/ builds a command and returns it:
--
--   local command = require("command")
--   local ls = command("ls", "List folder contents.")
--   ls:flag("-a --all", "Show entries that start with a dot.")
--   ls:argument("folder", "Folder to list."):args("*")
--
--   function ls.run(opts, shell)
--       -- opts.all, opts.folder ...
--       return 0 -- exit status; nil also means 0
--   end
--
--   return ls
--
-- A command is an argparse parser (lib/argparse.lua, upstream 0.7.2,
-- unmodified), so every argparse feature works: flags, options with values,
-- :args("*"), :count("*"), mutexes, defaults, combined short flags (-la).
-- See https://github.com/luarocks/argparse for its documentation.
--
-- The shell calls cmd:execute(args, shell). It handles:
--   -h / --help   prints the help and exits with 0
--   bad usage     prints "<name>: <problem>" and a hint, exits with 2
--   errors        anything run() raises is printed, exit status 1
-- Both go to shell.eprint, the error output (stderr): a command's own error
-- messages should too, so they stay on the screen when its output is piped.

local argparse = require("argparse")

local command = {}

-- Exit statuses, as in Linux shells.
command.OK, command.FAILURE, command.USAGE = 0, 1, 2
-- Stopped by Ctrl+C (128 + SIGINT), like bash.
command.INTERRUPTED = 130

--- True if args asks for help before any "--".
local function wantsHelp(args)
    for _, arg in ipairs(args) do
        if arg == "--" then
            return false
        end
        if arg == "-h" or arg == "--help" then
            return true
        end
    end
    return false
end

--- Parses args and runs the command.
---@param args string[] the words after the command name
---@param shell table
---@return number exit status
local function execute(self, args, shell)
    local name = self._name
    if wantsHelp(args) then
        shell.print(self:get_help())
        return command.OK
    end
    -- Errors go to shell.eprint (stderr) where there is one.
    local eprint = shell.eprint or shell.print
    local ok, opts = self:pparse(args)
    if not ok then
        eprint(name .. ": " .. tostring(opts))
        eprint("Try '" .. name .. " --help' for more information.")
        return command.USAGE
    end
    if type(self.run) ~= "function" then
        eprint(name .. ": has no run function")
        return command.FAILURE
    end
    local ran, status = pcall(self.run, opts, shell)
    if not ran then
        eprint(name .. ": " .. tostring(status))
        return command.FAILURE
    end
    return tonumber(status) or command.OK
end

--- Creates a command.
---@param name string
---@param description string
---@param epilog string|nil text shown at the end of --help
---@return table an argparse parser with run() and execute()
function command.new(name, description, epilog)
    local parser = argparse(name, description, epilog)
    -- argparse's own -h prints with print() and calls os.exit(), neither of
    -- which reach the screen. execute() handles --help instead.
    parser:add_help(false)
    parser:flag("-h --help", "Show this help message and exit.")
    parser.execute = execute
    return parser
end

setmetatable(command, {
    __call = function(_, ...)
        return command.new(...)
    end
})

return command
