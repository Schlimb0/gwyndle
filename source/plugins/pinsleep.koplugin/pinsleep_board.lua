-- Reads a public board's RSS feed, which Pinterest publishes for feed readers,
-- and saves the pictures in it. The feed holds only the newest 25 pins, so the
-- folder grows over time as new pins are added to the board.
--
-- Nothing here needs the screen, so it can be tested outside KOReader's window.
local lfs = require("libs/libkoreader-lfs")

local Board = {}

local MAX_FEED = 2 * 1024 * 1024
local MAX_IMAGE = 5 * 1024 * 1024
local BLOCK_TIMEOUT, TOTAL_TIMEOUT = 10, 45
local PAUSE = 400000 -- microseconds between pictures

-- First parts of a Pinterest address that are not a person's name.
local NOT_A_USER = {
    pin = true, search = true, ideas = true, today = true, explore = true,
    settings = true, business = true, login = true, _ = true,
}

-- Turns whatever was typed or pasted into "user/board".
function Board.parseLink(text)
    if type(text) ~= "string" then return nil, "empty" end
    text = text:gsub("%s+", "")
    if text == "" then return nil, "empty" end
    if text:find("pin%.it/") then return nil, "short" end
    text = text:gsub("^https?://", ""):gsub("[%?#].*$", "")
    local host, path = text:match("^([^/]+)/(.+)$")
    if not host then return nil, "invalid" end
    host = host:lower()
    if host:find("%.") then
        -- www.pinterest.com, uk.pinterest.com, pinterest.co.uk and so on.
        if not (host:find("^pinterest%.%a[%a%.]*$") or host:find("^%w+%.pinterest%.%a[%a%.]*$")) then
            return nil, "invalid"
        end
    else
        path = host .. "/" .. path -- "user/board" on its own
    end
    local user, board = path:match("^([^/]+)/([^/]+)")
    if not user then return nil, "invalid" end
    board = board:gsub("%.rss$", "")
    if NOT_A_USER[user:lower()] or board:sub(1, 1) == "_" or board == "" then return nil, "invalid" end
    local function encode(part)
        return (part:gsub("[^%w%-_%.~%%]", function(c) return ("%%%02X"):format(c:byte()) end))
    end
    return encode(user) .. "/" .. encode(board)
end

function Board.folderName(board)
    return (board:gsub("[^%w%-_]", "_"))
end

function Board.feedUrl(board)
    return "https://www.pinterest.com/" .. board .. ".rss"
end

-- Returns the pictures in a feed, newest first, as { id =, path =, ext = }.
function Board.parseFeed(xml)
    local pictures, seen = {}, {}
    for path, id, ext in xml:gmatch("https://i%.pinimg%.com/%w+/(%x%x/%x%x/%x%x/(%x+))%.(%a+)") do
        if not seen[id] then
            seen[id] = true
            pictures[#pictures + 1] = { id = id, path = path, ext = ext:lower() }
        end
    end
    return pictures
end

local function get(url, max_size)
    local http = require("socket.http")
    local socket = require("socket")
    local socketutil = require("socketutil")
    local body, size = {}, 0
    socketutil:set_timeout(BLOCK_TIMEOUT, TOTAL_TIMEOUT)
    local sink = socketutil.table_sink(body)
    local code = socket.skip(1, http.request{
        url = url,
        method = "GET",
        redirect = false,
        sink = function(chunk, err)
            if chunk then
                size = size + #chunk
                if size > max_size then return nil, "too large" end
            end
            return sink(chunk, err)
        end,
    })
    socketutil:reset_timeout()
    return code, table.concat(body)
end
Board.get = get -- replaced in tests

local function kindOfImage(data)
    if data:sub(1, 3) == "\255\216\255" then return "jpg" end
    if data:sub(1, 8) == "\137PNG\r\n\26\n" then return "png" end
end

local function isFile(path)
    return lfs.attributes(path, "mode") == "file"
end

function Board.has(dir, id)
    return isFile(dir .. "/" .. id .. ".jpg") or isFile(dir .. "/" .. id .. ".png")
end

function Board.count(dir)
    local n = 0
    if lfs.attributes(dir, "mode") ~= "directory" then return 0 end
    for name in lfs.dir(dir) do
        local ext = name:match("%.(%a+)$")
        ext = ext and ext:lower()
        if name:sub(1, 1) ~= "." and (ext == "jpg" or ext == "jpeg" or ext == "png") then n = n + 1 end
    end
    return n
end

local function writeFile(path, data)
    local part = path .. ".part"
    local f, err = io.open(part, "wb")
    if not f then return false, err end
    local ok = f:write(data)
    ok = f:close() and ok
    if not ok then
        os.remove(part)
        return false, "write failed"
    end
    return os.rename(part, path)
end

-- Saves one picture under its final name. Returns true, or false and a reason.
function Board.savePicture(dir, picture)
    local reason
    for _, size in ipairs({ "1200x", "736x" }) do
        local url = ("https://i.pinimg.com/%s/%s.%s"):format(size, picture.path, picture.ext)
        local code, body = Board.get(url, MAX_IMAGE)
        if code == 200 then
            local kind = kindOfImage(body)
            if kind then return writeFile(dir .. "/" .. picture.id .. "." .. kind, body) end
            reason = "not a picture"
        else
            reason = tostring(code)
            if code == 429 then break end
        end
    end
    return false, reason
end

-- Returns how many pictures were added, or nil and a reason:
-- "private" (not found, or a secret board), "busy", "offline" or "empty".
function Board.sync(board, dir, sleep)
    local code, xml = Board.get(Board.feedUrl(board), MAX_FEED)
    if code == 429 or code == 403 then return nil, "busy" end
    if type(code) ~= "number" then return nil, "offline" end
    if code ~= 200 or not xml:find("<rss", 1, true) then return nil, "private" end
    local pictures = Board.parseFeed(xml)
    if #pictures == 0 then return nil, "empty" end
    local added, misses = 0, 0
    for _, picture in ipairs(pictures) do
        if not Board.has(dir, picture.id) then
            local ok, reason = Board.savePicture(dir, picture)
            if ok then
                added, misses = added + 1, 0
            else
                misses = misses + 1
            end
            if reason == "429" or misses >= 4 then
                if added == 0 then return nil, reason == "429" and "busy" or "offline" end
                break
            end
            if sleep then sleep(PAUSE) end
        end
    end
    return added
end

return Board
