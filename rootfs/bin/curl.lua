-- bin/curl.lua
-- curl [options] URL   transfers a URL over the Internet Card, like curl.
--
-- The Internet Card is the computer's way out to the real internet, and it
-- only speaks HTTP and HTTPS. (The network card is the in-game LAN: see
-- ping, nc.) The request is driven by polling FIN's Future each tick, so
-- the screen stays live and Ctrl+C works while it waits.
--
-- Supported: -X, -d (and @file), --json, -H, -A, -i, -I, -o, -O, -s, -f,
-- -w, -m, -v. FIN's HTTP client follows redirects itself, so -L is accepted
-- and does nothing.
local command = require("command")
local internet = require("internet")

local curl = command("curl", "Transfer a URL with the Internet Card.",
    "Only http:// and https:// URLs work: the Internet Card speaks HTTP. A URL without a scheme means http://. " ..
    "-w understands %{http_code}, %{size_download}, %{time_total}, %{url_effective} and \\n.")
curl:argument("url", "The URL to fetch.")
curl:option("-X --request", "The request method, like GET, POST, PUT or DELETE."):argname("<method>")
curl:option("-d --data", "Send DATA as the body (POST). @FILE sends a file. Repeat to join with &."):argname(
    "<data>"):count("*")
curl:option("--json", "Send DATA as JSON (POST, with JSON Content-Type and Accept headers)."):argname("<data>")
curl:option("-H --header", "Add a header, like 'Accept: text/plain'. Repeatable."):argname("<header>"):count("*")
curl:option("-A --user-agent", "Send this User-Agent header."):argname("<name>")
curl:flag("-i --include", "Show the response headers before the body.")
curl:flag("-I --head", "Fetch the headers only (a HEAD request).")
curl:option("-o --output", "Write the body to FILE instead of the screen."):argname("<file>")
curl:flag("-O --remote-name", "Write the body to a file named like the URL's last part.")
curl:flag("-s --silent", "Don't show progress or errors.")
curl:flag("-S --show-error", "With -s, still show errors.")
curl:flag("-f --fail", "Fail with exit status 22 on HTTP errors (400 and up), without the body.")
curl:flag("-L --location", "Follow redirects (FIN's HTTP client always does).")
curl:flag("-v --verbose", "Show the request and the response headers.")
curl:option("-w --write-out", "Print FORMAT after the transfer."):argname("<format>")
curl:option("-m --max-time", "Give up after SECONDS."):argname("<seconds>"):convert(tonumber)

local millis = computer.millis

-- Reason phrases for the status line (curl shows what the server sent;
-- FIN only gives the number).
local REASONS = {
    [200] = "OK", [201] = "Created", [202] = "Accepted", [204] = "No Content", [301] = "Moved Permanently",
    [302] = "Found", [304] = "Not Modified", [307] = "Temporary Redirect", [308] = "Permanent Redirect",
    [400] = "Bad Request", [401] = "Unauthorized", [403] = "Forbidden", [404] = "Not Found",
    [405] = "Method Not Allowed", [408] = "Request Timeout", [409] = "Conflict", [418] = "I'm a teapot",
    [429] = "Too Many Requests", [500] = "Internal Server Error", [501] = "Not Implemented",
    [502] = "Bad Gateway", [503] = "Service Unavailable", [504] = "Gateway Timeout"
}

--- Splits a URL into scheme, host, port and path; nil and an error if it
--- isn't one curl can fetch.
local function parseUrl(url)
    if not url:find("://", 1, true) then
        url = "http://" .. url
    end
    local scheme, rest = url:match("^(%a[%w+.-]*)://(.*)$")
    if not scheme then
        return nil, 3, "URL rejected: Malformed input to a URL function"
    end
    scheme = scheme:lower()
    if scheme ~= "http" and scheme ~= "https" then
        return nil, 1, 'Protocol "' .. scheme .. '" not supported'
    end
    local authority, path = rest:match("^([^/?#]*)(.*)$")
    local host, port = authority:match("^(.-):(%d+)$")
    host = host or authority
    if host == "" then
        return nil, 3, "URL rejected: No host part in the URL"
    end
    return {
        url = url,
        scheme = scheme,
        host = host,
        port = tonumber(port) or (scheme == "https" and 443 or 80),
        path = path ~= "" and path or "/"
    }
end

--- Reads a whole file, or nil and an error.
local function readFile(path)
    if not filesystem.isFile(path) then
        return nil, "No such file or directory"
    end
    local f = filesystem.open(path, "r")
    if not f then
        return nil, "Permission denied"
    end
    local parts = {}
    while true do
        local chunk = f:read(4096)
        if not chunk then
            break
        end
        parts[#parts + 1] = chunk
    end
    f:close()
    return table.concat(parts)
end

--- The response headers as "Name: value" lines, whatever shape FIN gives
--- them in: a string, a list of lines, a list of name/value pairs or a map.
local function headerLines(headers)
    local lines = {}
    if type(headers) == "string" then
        for line in headers:gmatch("[^\r\n]+") do
            lines[#lines + 1] = line
        end
    elseif type(headers) == "table" then
        if #headers > 0 then
            if tostring(headers[1]):find(":", 1, true) then
                for _, line in ipairs(headers) do
                    lines[#lines + 1] = tostring(line)
                end
            else
                for i = 1, #headers - 1, 2 do
                    lines[#lines + 1] = tostring(headers[i]) .. ": " .. tostring(headers[i + 1])
                end
            end
        else
            for name, value in pairs(headers) do
                lines[#lines + 1] = tostring(name) .. ": " .. tostring(value)
            end
            table.sort(lines)
        end
    end
    return lines
end

local function statusLine(code)
    local reason = REASONS[code]
    return "HTTP/1.1 " .. tostring(code) .. (reason and " " .. reason or "")
end

--- Prints text, line by line.
local function printText(shell, text)
    text = text:gsub("\r\n", "\n")
    if text:sub(-1) == "\n" then
        text = text:sub(1, -2)
    end
    for line in (text .. "\n"):gmatch("(.-)\n") do
        shell.print(line)
    end
end

--- curl's progress meter, its last line only: shown when writing to a file.
local function progress(shell, bytes, ms)
    local speed = ms > 0 and math.floor(bytes * 1000 / ms) or bytes
    local floor = math.floor
    local time = ("%02d:%02d:%02d"):format(floor(ms / 3600000), floor(ms / 60000) % 60, floor(ms / 1000) % 60)
    shell.print("  % Total    % Received % Xferd  Average Speed   Time    Time     Time  Current")
    shell.print("                                 Dload  Upload   Total   Spent    Left  Speed")
    shell.print(("100 %5d  100 %5d    0     0  %5d      0 %s %s --:--:-- %5d"):format(bytes, bytes, speed, time,
        time, speed))
end

function curl.run(opts, shell)
    local quiet = opts.silent and not opts.show_error
    local function fail(code, message)
        if not quiet then
            shell.print(("curl: (%d) %s"):format(code, message))
        end
        return code
    end

    local url, code, err = parseUrl(opts.url)
    if not url then
        return fail(code, err)
    end

    -- The request
    local headers = {}
    local body
    if #opts.data > 0 then
        local parts = {}
        for _, data in ipairs(opts.data) do
            if data:sub(1, 1) == "@" then
                local text, file_err = readFile(shell.resolve(data:sub(2)))
                if not text then
                    return fail(26, "Failed to open " .. data:sub(2) .. ": " .. file_err)
                end
                data = text:gsub("[\r\n]", "")
            end
            parts[#parts + 1] = data
        end
        body = table.concat(parts, "&")
        headers[#headers + 1] = {"Content-Type", "application/x-www-form-urlencoded"}
    end
    if opts.json then
        body = opts.json
        headers[#headers + 1] = {"Content-Type", "application/json"}
        headers[#headers + 1] = {"Accept", "application/json"}
    end
    if opts.user_agent then
        headers[#headers + 1] = {"User-Agent", opts.user_agent}
    end
    for _, header in ipairs(opts.header) do
        local name, value = header:match("^%s*([^:]+):%s*(.*)$")
        if not name then
            return fail(43, "Bad header: " .. header)
        end
        -- A header given again replaces the default one, as in curl.
        for i = #headers, 1, -1 do
            if headers[i][1]:lower() == name:lower() then
                table.remove(headers, i)
            end
        end
        headers[#headers + 1] = {name, value}
    end
    local output = opts.output
    if opts.remote_name and not output then
        output = url.path:gsub("[?#].*", ""):match("([^/]+)$")
        if not output then
            return fail(23, "Remote file name has no length")
        end
    end
    local method = opts.request or (opts.head and "HEAD") or (body and "POST") or "GET"
    method = method:upper()

    local card = internet:getCard()
    if not card then
        return fail(7, ("Failed to connect to %s port %d: no Internet Card"):format(url.host, url.port))
    end
    if opts.verbose then
        shell.print("* Using " .. card.dev.name .. " (" .. card.dev.label .. ")")
        shell.print("> " .. method .. " " .. url.path .. " HTTP/1.1")
        shell.print("> Host: " .. url.host)
        for _, header in ipairs(headers) do
            shell.print("> " .. header[1] .. ": " .. header[2])
        end
        shell.print(">")
    end

    local started = millis()
    local request, request_err = internet:request(url.url, method, body, headers, card)
    if not request then
        return fail(7, ("Failed to connect to %s port %d: %s"):format(url.host, url.port, request_err))
    end
    while not request:poll() do
        if not shell.tick() then
            return command.INTERRUPTED
        end
        if opts.max_time and millis() - started > opts.max_time * 1000 then
            return fail(28, ("Operation timed out after %d milliseconds with 0 bytes received"):format(
                millis() - started))
        end
    end
    local elapsed = millis() - started
    if request.error then
        return fail(7, ("Failed to connect to %s port %d: %s"):format(url.host, url.port, request.error))
    end
    local status = tonumber(request.code) or 0
    if status == 0 then
        -- FIN gives no status when the connection itself failed.
        return fail(7, ("Failed to connect to %s port %d"):format(url.host, url.port))
    end
    local text = request.body ~= nil and tostring(request.body) or ""

    -- The response
    local lines = headerLines(request.headers)
    if opts.verbose then
        shell.print("< " .. statusLine(status))
        for _, line in ipairs(lines) do
            shell.print("< " .. line)
        end
        shell.print("<")
    end
    if opts.fail and status >= 400 then
        return fail(22, "The requested URL returned error: " .. status)
    end
    if (opts.include or opts.head) and not opts.verbose then
        shell.print(statusLine(status))
        for _, line in ipairs(lines) do
            shell.print(line)
        end
        if not opts.head then
            shell.print("")
        end
    end

    if not opts.head then
        if output then
            local path = shell.resolve(output)
            local f = filesystem.open(path, "wb")
            if not f then
                return fail(23, "Failure writing output to destination: " .. output)
            end
            f:write(text)
            f:close()
            if not opts.silent then
                progress(shell, #text, elapsed)
            end
        elseif text ~= "" then
            printText(shell, text)
        end
    end

    if opts.write_out then
        local out = opts.write_out:gsub("\\n", "\n"):gsub("\\t", "\t"):gsub("%%{([%w_]+)}", function(name)
            if name == "http_code" or name == "response_code" then
                return ("%03d"):format(status)
            elseif name == "size_download" then
                return tostring(#text)
            elseif name == "time_total" then
                return ("%.6f"):format(elapsed / 1000)
            elseif name == "url_effective" then
                return url.url
            end
            return ""
        end)
        printText(shell, out)
    end
end

return curl
