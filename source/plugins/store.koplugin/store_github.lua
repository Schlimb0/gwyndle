-- Reads GitHub's public listings. No login and no token: GitHub then allows
-- about 10 searches a minute and 60 other requests an hour.
local Net = require("store_net")
local json = require("json")

local GitHub = {
    PER_PAGE = 100,
    LAST_PAGE = 10, -- GitHub shows only the first 1000 results of a search
    MAX_DOWNLOAD = 40 * 1024 * 1024,
}

local API = "https://api.github.com"
local MAX_JSON = 6 * 1024 * 1024
local FILTERS = { "topic:koreader-plugin", ".koplugin in:name" }

-- JSON's null arrives as a function, so every field is checked before use.
local function text(value, limit)
    if type(value) ~= "string" then return nil end
    limit = limit or 600
    value = value:gsub("%c+", " ")
    if #value > limit then
        -- Cut between characters, never inside one.
        while limit > 0 and value:byte(limit + 1) >= 0x80 and value:byte(limit + 1) < 0xC0 do limit = limit - 1 end
        value = value:sub(1, limit) .. "..."
    end
    return value ~= "" and value or nil
end

function GitHub.isRepo(repo)
    if type(repo) ~= "string" then return false end
    local owner, name = repo:match("^(%w[%w%-_]*)/([%w%-_%.]+)$")
    return owner ~= nil and name ~= "." and name ~= ".."
end

function GitHub.titleOf(name)
    local title = name:gsub("%.koplugin$", ""):gsub("[%-_%.]+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    if title == "" then return name end
    return (title:gsub("^%l", string.upper))
end

-- One search result as we keep it, or nil if it cannot be an installable plugin.
function GitHub.clean(item)
    if type(item) ~= "table" or not GitHub.isRepo(item.full_name) then return nil end
    if item.fork ~= false or item.archived ~= false or item.disabled == true or item.size == 0 then return nil end
    local owner, name = item.full_name:match("^(.-)/(.+)$")
    local language = text(item.language)
    -- Other projects use the topic too, such as companion apps for a computer.
    if not name:lower():find(".koplugin", 1, true) and language and language ~= "Lua" then return nil end
    return {
        repo = item.full_name, owner = owner, name = name, title = GitHub.titleOf(name),
        stars = type(item.stargazers_count) == "number" and item.stargazers_count or 0,
        updated = (text(item.pushed_at) or ""):match("^%d%d%d%d%-%d%d%-%d%d"),
        description = text(item.description),
    }
end

local function decode(body)
    local ok, data = pcall(json.decode, body)
    if ok and type(data) == "table" then return data end
end

-- Seconds to wait if this answer says we asked too often, else nil.
function GitHub.limitDelay(response, now, longest)
    if response.code ~= 403 and response.code ~= 429 then return nil end
    local headers = response.headers
    local wait = tonumber(headers["retry-after"])
    if not wait and headers["x-ratelimit-remaining"] == "0" then
        wait = (tonumber(headers["x-ratelimit-reset"]) or 0) - now
    elseif not wait and response.code == 403 and not response.body:lower():find("rate limit", 1, true) then
        return nil
    end
    -- Nothing given, or nonsense because the Kindle's clock is wrong.
    if not wait or wait < 1 then wait = 60 end
    return math.min(math.ceil(wait), longest)
end

-- GETs from the API. Returns the response, or nil, reason, seconds to wait.
local function api(path, accept, longest)
    local response, reason = Net.get(API .. path, {
        accept = accept or "application/vnd.github+json", max = MAX_JSON,
    })
    if not response then return nil, reason end
    local wait = GitHub.limitDelay(response, os.time(), longest or 3600)
    if wait then return nil, "limited", wait end
    if response.code >= 500 then return nil, "busy" end
    return response
end

local function escape(s)
    return (s:gsub("[^%w%-_%.~]", function(c) return ("%%%02X"):format(c:byte()) end))
end

function GitHub.searchPath(filter, words, page)
    -- No punctuation, so typed text cannot change what the search means.
    words = (words or ""):gsub("[%c%p%s]+", " "):gsub("^ ", ""):gsub(" $", "")
    local query = (words ~= "" and words .. " " or "") .. filter .. " archived:false"
    return ("/search/repositories?q=%s&sort=stars&order=desc&per_page=%d&page=%d"):format(
        escape(query), GitHub.PER_PAGE, page)
end

-- Both listings, merged. Returns { items =, more = }, or nil, reason, wait.
function GitHub.search(words, page)
    local items, seen, more = {}, {}, false
    for _, filter in ipairs(FILTERS) do
        local response, reason, wait = api(GitHub.searchPath(filter, words, page), nil, 60)
        if not response then return nil, reason, wait end
        local data = response.code == 200 and decode(response.body)
        if not data or type(data.items) ~= "table" then return nil, "bad" end
        for _, raw in ipairs(data.items) do
            local item = GitHub.clean(raw)
            if item and not seen[item.repo] then
                seen[item.repo] = true
                items[#items + 1] = item
            end
        end
        if #data.items >= GitHub.PER_PAGE and page < GitHub.LAST_PAGE then more = true end
    end
    return { items = items, more = more }
end

local OTHER_DEVICES = { "kobo", "pocketbook", "android", "remarkable", "cervantes", "bookeen",
    "windows", "win32", "win64", "macos", "darwin", "linux", "x86", "amd64", "arm64", "aarch64", "source" }

-- The release file meant for us, or nil. Files for other devices are left alone.
function GitHub.pickAsset(assets, name)
    if type(assets) ~= "table" then return nil end
    local best, best_score
    local base = name:lower():gsub("%.koplugin$", "")
    for _, asset in ipairs(assets) do
        local file = type(asset) == "table" and text(asset.name)
        local rest = file and file:lower()
        if rest and rest:find("%.zip$") and Net.allowed(asset.browser_download_url) then
            local score = rest:find("koplugin", 1, true) and 4 or 0
            -- The app's own name may hold a device's name, as in kobo.koplugin.
            local from, to = rest:find(base, 1, true)
            if from then
                score = score + 2
                rest = rest:sub(1, from - 1) .. " " .. rest:sub(to + 1)
            end
            if rest:find("kindle", 1, true) then
                score = score + 1
            else
                for _, device in ipairs(OTHER_DEVICES) do
                    if rest:find(device, 1, true) then score = -1 break end
                end
            end
            if (score > 0 or score == 0 and #assets == 1) and score > (best_score or -1) then
                best, best_score = asset, score
            end
        end
    end
    if best then
        return { url = best.browser_download_url, file = best.name,
            size = type(best.size) == "number" and best.size or nil }
    end
end

-- What to download for a repo now: the latest release if it has a fitting file,
-- otherwise the newest state of the main branch. `id` tells versions apart.
function GitHub.latest(repo)
    if not GitHub.isRepo(repo) then return nil, "missing" end
    local response, reason, wait = api("/repos/" .. repo .. "/releases/latest")
    if not response then return nil, reason, wait end
    if response.code == 200 then
        local release = decode(response.body)
        if not release then return nil, "bad" end
        local tag = text(release.tag_name, 100)
        local asset = tag and GitHub.pickAsset(release.assets, repo:match("/(.+)$"))
        if asset then
            if asset.size and asset.size > GitHub.MAX_DOWNLOAD then return nil, "large" end
            return { kind = "release", id = tag, label = tag, url = asset.url, file = asset.file }
        end
    elseif response.code ~= 404 then
        return nil, "missing"
    end
    response, reason, wait = api("/repos/" .. repo .. "/commits/HEAD", "application/vnd.github.sha")
    if not response then return nil, reason, wait end
    local sha = response.code == 200 and response.body:match("^%x+$")
    if not sha or #sha < 40 then return nil, "missing" end
    -- Naming the exact commit means we install the version we recorded.
    return { kind = "branch", id = sha, label = sha:sub(1, 7),
        url = "https://codeload.github.com/" .. repo .. "/zip/" .. sha }
end

function GitHub.download(url, file)
    local response, reason = Net.get(url, { max = GitHub.MAX_DOWNLOAD, seconds = 240, file = file })
    if not response then return nil, reason end
    if response.code ~= 200 then return nil, response.code == 404 and "missing" or "busy" end
    return true
end

return GitHub
