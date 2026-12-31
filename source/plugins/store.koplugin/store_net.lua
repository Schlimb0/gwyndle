-- HTTPS downloads that check who is at the other end.
--
-- KOReader's own requests encrypt but accept any certificate. Here the
-- certificate must be signed by an authority in KOReader's data/ca-bundle.crt
-- and must name the site we asked for. Only GitHub's addresses are allowed,
-- including after a redirect.
local Net = {
    CA_FILE = "data/ca-bundle.crt",
    BLOCK_TIMEOUT = 15, -- seconds without any data
    USER_AGENT = "koreader-store", -- says nothing about the device or its owner
}

local HOSTS = {
    ["api.github.com"] = true, ["github.com"] = true, ["codeload.github.com"] = true,
    ["objects.githubusercontent.com"] = true, ["release-assets.githubusercontent.com"] = true,
}

function Net.allowed(url)
    local host = type(url) == "string" and url:match("^https://([%w%.%-]+)/")
    return host ~= nil and HOSTS[host:lower()] == true
end

-- "*.github.com" covers one more level only: api.github.com, not a.b.github.com.
function Net.nameMatches(pattern, host)
    pattern, host = pattern:lower(), host:lower()
    if pattern == host then return true end
    local rest = pattern:match("^%*(%..+%..+)$")
    return rest ~= nil and host:match("^[^%.]+(%..+)$") == rest
end

local function certificateCovers(cert, host)
    local extension = cert and cert:extensions()["2.5.29.17"] -- subjectAltName
    for _, name in ipairs(extension and extension.dNSName or {}) do
        if Net.nameMatches(name, host) then return true end
    end
    return false
end

-- The connection object LuaSocket's http module works with.
local function connection()
    local socket, ssl = require("socket"), require("ssl")
    local sock = assert(socket.tcp())
    local conn = {}
    function conn:settimeout() return 1 end -- ours are set below
    function conn:close() return sock:close() end
    function conn:connect(host, port)
        sock:settimeout(Net.BLOCK_TIMEOUT)
        local ok, err = sock:connect(host, port)
        if not ok then return nil, err end
        local secure
        secure, err = ssl.wrap(sock, {
            mode = "client", protocol = "any",
            options = { "all", "no_sslv2", "no_sslv3", "no_tlsv1", "no_tlsv1_1" },
            verify = { "peer", "fail_if_no_peer_cert" }, cafile = Net.CA_FILE,
        })
        if not secure then return nil, "certificate setup: " .. tostring(err) end
        sock = secure
        sock:sni(host)
        sock:settimeout(Net.BLOCK_TIMEOUT)
        ok, err = sock:dohandshake()
        if not ok then return nil, err end
        if not certificateCovers(sock:getpeercertificate(), host) then
            return nil, "certificate is for another site"
        end
        for name, method in pairs(getmetatable(sock).__index) do
            if type(method) == "function" and not conn[name] then
                conn[name] = function(_, ...) return method(sock, ...) end
            end
        end
        return 1
    end
    return conn
end

local function reasonFor(err)
    err = tostring(err)
    for word, reason in pairs({ ["too large"] = "large", disk = "disk", certificate = "insecure",
            timeout = "timeout", wantread = "timeout" }) do
        if err:find(word, 1, true) then return reason end
    end
    return "offline"
end

-- One request, no redirects. Replaced in tests.
function Net.request(url, headers, sink)
    local http, socket = require("socket.http"), require("socket")
    local code, response = socket.skip(1, http.request{
        url = url, method = "GET", headers = headers, sink = sink, redirect = false, create = connection,
    })
    return code, response
end

-- options: max (bytes), accept, seconds (in all), file (save there, not in memory).
-- Returns { code =, headers =, body = }, or nil and "offline", "timeout",
-- "insecure", "large" or "disk".
function Net.get(url, options)
    local headers = { ["User-Agent"] = Net.USER_AGENT, ["Accept"] = options.accept or "*/*" }
    local deadline = os.time() + (options.seconds or 45)
    for _ = 1, 5 do
        if not Net.allowed(url) then return nil, "insecure" end
        local chunks, size, file = {}, 0, nil
        if options.file then
            file = io.open(options.file, "wb")
            if not file then return nil, "disk" end
        end
        local code, response = Net.request(url, headers, function(chunk)
            if not chunk then return 1 end
            size = size + #chunk
            if size > options.max then return nil, "too large" end
            if os.time() > deadline then return nil, "timeout" end
            if file then
                if not file:write(chunk) then return nil, "disk" end
            else
                chunks[#chunks + 1] = chunk
            end
            return 1
        end)
        if file and not file:close() then return nil, "disk" end
        if type(code) ~= "number" then return nil, reasonFor(code) end
        local location = response and response.location
        if code >= 301 and code <= 308 and code ~= 304 and location then
            url = require("socket.url").absolute(url, location)
        else
            return { code = code, headers = response or {}, body = table.concat(chunks) }
        end
    end
    return nil, "offline"
end

return Net
