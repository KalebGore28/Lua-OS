-- bin/uname.lua
-- uname [-asnrvmo]   prints system information, like coreutils uname.
--
-- From /etc/os-release: the kernel is Lua-OS itself, its release is
-- VERSION_ID and its version is "#" and the BUILD_ID, the way Linux numbers
-- its builds.
local command = require("command")
local release = require("release")

local uname = command("uname", "Print system information.",
    "With no option, same as -s. -a prints: system name, hostname, release, version, machine, operating system.")
uname:flag("-a --all", "Print all information.")
uname:flag("-s --kernel-name", "The system name (Lua-OS).")
uname:flag("-n --nodename", "The hostname.")
uname:flag("-r --kernel-release", "The release (VERSION_ID).")
uname:flag("-v --kernel-version", "The version: # and the build (BUILD_ID).")
uname:flag("-m --machine", "The machine (FicsIt-Networks' Lua processor).")
uname:flag("-o --operating-system", "The operating system.")

function uname.run(opts, shell)
    local u = release.uname()
    local none = not (opts.kernel_name or opts.nodename or opts.kernel_release or opts.kernel_version or
                     opts.machine or opts.operating_system)
    local fields = {
        {opts.kernel_name or none, u.sysname},
        {opts.nodename, u.nodename},
        {opts.kernel_release, u.release},
        {opts.kernel_version, u.version},
        {opts.machine, u.machine},
        {opts.operating_system, u.os}
    }
    local parts = {}
    for _, field in ipairs(fields) do
        if opts.all or field[1] then
            parts[#parts + 1] = field[2]
        end
    end
    shell.print(table.concat(parts, " "))
end

return uname
