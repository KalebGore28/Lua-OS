local prvte_luaos = {
    _private = {
        _permissions = {},
        _envs = {},
    },
    _authorized = {
        _settings = {
            startup_apps = {},
            fps_limit = 100,
            timezone = nil,
            time_24hour = false,
        },
    },
    _public = {
        _sysinfo = {
            hostname = "nil",
            os_version = "nil",
            shell_version = "nil",
            timezone = "nil",
        },
        _stats = {
            ctime = {},
            uptime = {},
            fps = 0,
            exec_ms = 0,
            highest_ms = 0,
        },
    },
}

luaos = protectedTable(prvte_luaos)