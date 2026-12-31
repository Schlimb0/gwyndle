--[[
Speed: makes Home, Library and opening a book quicker.

This is a KOReader user patch. It lives in koreader/patches/ and changes no KOReader,
SimpleUI or plugin files. To undo it, delete this file and restart KOReader.

  1. The faded wallpaper is kept ready. SimpleUI fades it again for every drawing.
  2. Memory clean-ups wait until nobody is touching the screen.
  3. Covers made of text remember which letter size fitted.
  4. Home stays ready behind an open book (SimpleUI's own "Fast Book Closing").
  5. The last page read is kept as a picture and shown while its book opens. The five
     latest books each have one, in koreader/speed/last-page-*.zst.
  6. Finding the edges of a comic or scanned page is done on a smaller picture, and the
     answer is remembered in koreader/speed/page-edges.lua.

Each part is separate: if one fails, KOReader goes on as it would without it.
]]

local ffi = require("ffi")
local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
local Device = require("device")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local userpatch = require("userpatch")
local Screen = Device.screen

local function safely(what, func, ...)
    local ok, result = pcall(func, ...)
    if not ok then logger.warn("speed:", what, "failed:", result) end
    return ok, result
end

ffi.cdef([[
struct sp_ts { long s; long n; };
int sp_clock(int, struct sp_ts *) __asm__("clock_gettime");
size_t sp_fwrite(const void *, size_t, size_t, void *) __asm__("fwrite");
void sp_free(void *) __asm__("free");
void *sp_memcpy(void *, const void *, size_t) __asm__("memcpy");
]])
local ts = ffi.new("struct sp_ts")
local function now()
    ffi.C.sp_clock(1, ts)
    return tonumber(ts.s) + tonumber(ts.n) / 1e9
end

--- 1. The faded wallpaper ------------------------------------------------------

local function installWallpaper()
    local Wallpaper = require("features/sui_wallpaper")
    if Wallpaper._speed then return end
    Wallpaper._speed = true
    local faded, library -- { key, bb }
    local just_painted   -- the buffer that holds nothing but the faded wallpaper

    local function drop()
        if faded then faded.bb:free() end
        if library then library.bb:free() end
        faded, library, just_painted = nil, nil, nil
    end
    -- Everything the picture depends on. The picture file itself can only change
    -- through freeCache(), below.
    local function currentKey(bb)
        return table.concat({
            Screen:getWidth(), Screen:getHeight(), bb:getType(), tostring(Screen.night_mode),
            tostring(Wallpaper.styleGetWallpaper()),
            tostring(Wallpaper.styleGetWallpaperLighten()), tostring(Wallpaper.styleGetWallpaperDarken()),
            tostring(Wallpaper.styleGetWallpaperStretch()), tostring(Wallpaper.styleGetWallpaperAutoRotate()),
            tostring(Wallpaper.styleGetWallpaperInvertNight()),
        }, "|")
    end

    local orig_free = Wallpaper.freeCache
    Wallpaper.freeCache = function(...)
        drop()
        return orig_free(...)
    end

    local orig_background = Wallpaper.paintBackground
    Wallpaper.paintBackground = function(bb, x)
        just_painted = nil
        if x ~= 0 or bb:getInverse() == 1 or not Wallpaper.styleGetBgWidget() then return orig_background(bb, x) end
        local key = currentKey(bb)
        local w, h = Screen:getWidth(), Screen:getHeight()
        if not faded or faded.key ~= key then
            drop()
            local fresh = Blitbuffer.new(w, h, bb:getType())
            orig_background(fresh, 0)
            faded = { key = key, bb = fresh }
        end
        bb:blitFrom(faded.bb, 0, 0, 0, 0, w, h)
        just_painted = bb
    end

    -- The library puts a second, stronger fade on top straight afterwards.
    local orig_scrim = Wallpaper.paintLibraryScrim
    Wallpaper.paintLibraryScrim = function(bb, x, y, w, h)
        local straight = just_painted == bb and faded and x == 0
        just_painted = nil
        if not straight then return orig_scrim(bb, x, y, w, h) end
        local key = table.concat({ faded.key, tostring(Wallpaper.getLibraryStrength()), y, w, h }, "|")
        local sw, sh = Screen:getWidth(), Screen:getHeight()
        if library and library.key == key then
            bb:blitFrom(library.bb, 0, 0, 0, 0, sw, sh)
            return
        end
        orig_scrim(bb, x, y, w, h)
        if not library then library = { bb = Blitbuffer.new(sw, sh, bb:getType()) } end
        library.bb:blitFrom(bb, 0, 0, 0, 0, sw, sh)
        library.key = key
    end
end

--- 2. Memory clean-ups ---------------------------------------------------------

local QUIET = 2.5         -- seconds without a touch before cleaning up
local LONGEST = 30        -- but never put off for longer than this
local LOW_MEMORY = 160000 -- kB free: below this, clean up at once as KOReader would

local last_touch, owed_since = 0, nil
local real_collect = collectgarbage

local function plentyOfMemory()
    local f = io.open("/proc/meminfo", "r")
    if not f then return false end
    local text = f:read("*a")
    f:close()
    local free = tonumber(text:match("MemAvailable:%s*(%d+)"))
    return free ~= nil and free > LOW_MEMORY
end

local function cleanUp()
    if not owed_since then return end
    local time = now()
    if time - last_touch < QUIET and time - owed_since < LONGEST then
        UIManager:scheduleIn(QUIET, cleanUp)
        return
    end
    owed_since = nil
    real_collect()
    -- The second round frees what the first one closed. On its own, so that a tap
    -- never waits for both.
    UIManager:scheduleIn(0.5, function() if not owed_since then real_collect() end end)
end

local function installCleanUps()
    UIManager.event_hook:register("InputEvent", function() last_touch = now() end)
    collectgarbage = function(what, ...) -- luacheck: ignore
        if (what == nil or what == "collect") and plentyOfMemory() then
            if not owed_since then
                owed_since = now()
                UIManager:scheduleIn(QUIET, cleanUp)
            end
            return 0
        end
        if what == nil then return real_collect() end
        return real_collect(what, ...)
    end
end

--- 3. Covers made of text ------------------------------------------------------

local function installTextCovers()
    local Placeholder = require("engines/sui_cover_placeholder")
    if Placeholder._speed then return end
    Placeholder._speed = true
    local fitText, index = userpatch.getUpValue(Placeholder.build, "fitText")
    if type(fitText) ~= "function" then return end
    local fitted, count = {}, 0
    -- SimpleUI tries each size from the largest down. Start at the one that fitted.
    userpatch.replaceUpValue(Placeholder.build, index, function(text, width, max_h, max_size, min_size)
        local key = table.concat({ text, width, max_h, max_size, min_size }, "|")
        local size = fitted[key]
        if size then return fitText(text, width, max_h, size, min_size) end
        local box = fitText(text, width, max_h, max_size, min_size)
        size = box.face and box.face.orig_size
        if type(size) == "number" and size >= min_size and size <= max_size then
            if count >= 500 then fitted, count = {}, 0 end
            fitted[key], count = size, count + 1
        end
        return box
    end)
end

--- 4. Home behind a book -------------------------------------------------------

local FAST_CLOSE = "simpleui_hs_fast_book_close"
local function installFastClose()
    local Store = require("infra/sui_store")
    -- Only when never chosen, so switching it off in SimpleUI's settings lasts.
    if Store:readSetting(FAST_CLOSE) == nil then Store:saveSetting(FAST_CLOSE, true) end
end

--- 5. The last page ------------------------------------------------------------

-- Never in koreader/cache: KOReader keeps a list of that folder, and closes with an error
-- when a file on the list has gone.
local OWN = DataStorage:getDataDir() .. "/speed/"
lfs.mkdir(OWN)
local PAGES = 5 -- how many books keep a picture
local page -- { key, path, bb }: how the book looked when it was last on the screen

local function pagePath(file)
    return OWN .. "last-page-" .. require("ffi/sha2").md5(file) .. ".zst"
end

-- Removes the oldest pictures.
local function prunePages()
    local found = {}
    for name in lfs.dir(OWN) do
        if name:match("^last%-page%-%x+%.zst$") then
            found[#found + 1] = { path = OWN .. name, time = lfs.attributes(OWN .. name, "modification") or 0 }
        end
    end
    table.sort(found, function(a, b) return a.time > b.time end)
    for i = PAGES + 1, #found do os.remove(found[i].path) end
end

local function pageKey(file)
    local about = lfs.attributes(file) or {}
    return table.concat({
        "1", Screen:getWidth(), Screen:getHeight(), Screen:getRotationMode(), Screen.bb:getType(),
        tostring(Screen.night_mode), about.size or 0, about.modification or 0, file,
    }, " ")
end

local function openReader()
    local ReaderUI = package.loaded["apps/reader/readerui"]
    return ReaderUI and ReaderUI.instance
end

local function savePage()
    if not page or page.saved then return end
    if now() - last_touch < QUIET then return UIManager:scheduleIn(QUIET, savePage) end
    page.saved = true
    local zstd = require("ffi/zstd")
    local size = tonumber(page.bb.stride) * page.bb:getHeight()
    local data, length = zstd.zstd_compress(page.bb.data, size, 1)
    length = tonumber(length)
    local temp = page.path .. ".new"
    local f = io.open(temp, "wb")
    local good = f and f:write(page.key, "\n") and tonumber(ffi.C.sp_fwrite(data, 1, length, f)) == length
    ffi.C.sp_free(data)
    if f then good = f:close() and good end
    if not (good and os.rename(temp, page.path)) then os.remove(temp) end
    prunePages()
end

local function loadPage(key, file)
    local path = pagePath(file)
    local f = io.open(path, "rb")
    if not f then return end
    local same = f:read("*l") == key
    local data = same and f:read("*a")
    f:close()
    if not data then return end
    local zstd = require("ffi/zstd")
    local bb = Blitbuffer.new(Screen:getWidth(), Screen:getHeight(), Screen.bb:getType())
    local size = tonumber(bb.stride) * bb:getHeight()
    local raw, length = zstd.zstd_uncompress(data, #data)
    if tonumber(length) == size then
        ffi.C.sp_memcpy(bb.data, raw, size)
        page = { key = key, path = path, bb = bb, saved = true }
    else
        bb:free()
    end
    ffi.C.sp_free(raw)
end

local function installLastPage()
    local showing -- the reader whose bare page is on the screen
    local function top()
        local window = UIManager._window_stack[#UIManager._window_stack]
        return window and window.widget
    end
    -- Copies the page just before something else is drawn over it.
    local function keepPage()
        local reader = showing
        if reader ~= openReader() or not reader.document or Screen.bb:getInverse() == 1 then return end
        local w, h = Screen:getWidth(), Screen:getHeight()
        if page and (page.bb:getWidth() ~= w or page.bb:getHeight() ~= h or page.bb:getType() ~= Screen.bb:getType()) then
            page.bb:free()
            page = nil
        end
        page = page or { bb = Blitbuffer.new(w, h, Screen.bb:getType()) }
        page.bb:blitFrom(Screen.bb, 0, 0, 0, 0, w, h)
        local file = reader.document.file
        page.key, page.path, page.saved = pageKey(file), pagePath(file), false
    end

    local orig_repaint = UIManager._repaint
    UIManager._repaint = function(self, ...)
        if showing and top() ~= showing then
            safely("keeping the page", keepPage)
            showing = nil
        end
        orig_repaint(self, ...)
        local reader = openReader()
        showing = reader and top() == reader and reader or nil
    end

    local ReaderUI = require("apps/reader/readerui")
    local cover -- the picture standing in for the page while the book loads
    local function uncover()
        if not cover then return end
        local widget = cover
        cover = nil
        widget.invisible = true -- the real page is already on top of it
        UIManager:close(widget)
    end

    local orig_show = ReaderUI.showReaderCoroutine
    ReaderUI.showReaderCoroutine = function(self, file, provider, seamless, ...)
        if seamless or self.after_open_callback or UIManager._simpleui_reload_in_progress then
            return orig_show(self, file, provider, seamless, ...)
        end
        local ok = safely("showing the last page", function()
            local key = pageKey(file)
            if not page or page.key ~= key then
                if page then page.bb:free() end
                page = nil
                loadPage(key, file)
            end
            if not page then return end
            local Widget = require("ui/widget/widget")
            local picture = page.bb
            cover = Widget:new{
                name = "last_page",
                dimen = Screen:getSize(),
                paintTo = function(_, bb, x, y)
                    bb:blitFrom(picture, x, y, 0, 0, picture:getWidth(), picture:getHeight())
                end,
            }
            UIManager:show(cover, "ui")
            UIManager:forceRePaint()
        end)
        if not ok then uncover() end
        -- "Seamless" is KOReader's own way to open without a message or a flash.
        return orig_show(self, file, provider, cover ~= nil or seamless, ...)
    end

    local orig_do = ReaderUI.doShowReader
    ReaderUI.doShowReader = function(self, ...)
        local ok, err = pcall(orig_do, self, ...)
        uncover()
        if not ok then error(err, 0) end
    end

    local orig_close = ReaderUI.onClose
    ReaderUI.onClose = function(self, ...)
        UIManager:unschedule(savePage)
        UIManager:scheduleIn(QUIET, savePage)
        return orig_close(self, ...)
    end

    -- On closing a comic or PDF, KOReader packs the page into a file so that it opens
    -- sooner. That can take four seconds, and our picture already covers the wait.
    local DocCache = require("document/doccache")
    local orig_serialize = DocCache.serialize
    DocCache.serialize = function(self, doc_path, ...)
        if doc_path and page and page.path == pagePath(doc_path) then doc_path = nil end
        self:refreshSnapshot() -- so that a missing file cannot close KOReader
        return orig_serialize(self, doc_path, ...)
    end
end

--- 6. The edges of a page --------------------------------------------------------

local EDGES = OWN .. "page-edges.lua"
local MOST_EDGES = 1000
local ENOUGH = 700 * 1000 -- pixels: plenty for finding where a page's margins end

local function installEdges()
    local Document = require("document/document")
    local Kopt = require("document/koptinterface")
    local md5 = require("ffi/sha2").md5
    local kept, count, changed -- key to { x0, y0, x1, y1 }

    local function load()
        kept, count = {}, 0
        local f = io.open(EDGES, "r")
        if not f then return end
        for line in f:lines() do
            local key, x0, y0, x1, y1 = line:match("^(%x+) (%S+) (%S+) (%S+) (%S+)$")
            x0, y0, x1, y1 = tonumber(x0), tonumber(y0), tonumber(x1), tonumber(y1)
            if key and x0 and y0 and x1 and y1 then
                kept[key] = { x0, y0, x1, y1 }
                count = count + 1
            end
        end
        f:close()
    end
    local function save()
        if not changed then return end
        changed = false
        local lines = {}
        for key, e in pairs(kept) do
            lines[#lines + 1] = ("%s %.3f %.3f %.3f %.3f\n"):format(key, e[1], e[2], e[3], e[4])
        end
        local f = io.open(EDGES .. ".new", "w")
        if not f then return end
        local good = f:write(table.concat(lines))
        if f:close() and good then os.rename(EDGES .. ".new", EDGES) end
    end

    local orig = Kopt.getAutoBBox
    Kopt.getAutoBBox = function(self, doc, pageno)
        if not kept then safely("reading page edges", load) end
        local native = Document.getNativePageDimensions(doc, pageno)
        local list = {}
        self:getContextHash(doc, pageno, { x0 = 0, y0 = 0, x1 = native.w, y1 = native.h }, list)
        for i, value in ipairs(list) do list[i] = tostring(value) end
        local key = md5(table.concat(list, "|"))
        local e = kept[key]
        if e then return { x0 = e[1], y0 = e[2], x1 = e[3], y1 = e[4] } end

        -- Only pictures are ever this large: the pages of an ordinary PDF are not.
        local zoom = doc.configurable.font_size or 1
        local shrink = math.sqrt(ENOUGH / (native.w * native.h * zoom * zoom))
        local bbox
        if shrink < 0.8 then
            local create = rawget(self, "createContext")
            self.createContext = function(...)
                local context = (create or Kopt.createContext)(...)
                context:setZoom(zoom * shrink)
                return context
            end
            local ok, result = pcall(orig, self, doc, pageno)
            self.createContext = create
            if not ok then error(result, 0) end
            -- One small pixel wider all round, as the edge is only known to that much.
            local pad = 1 / (zoom * shrink)
            bbox = {
                x0 = math.max(0, result.x0 - pad), y0 = math.max(0, result.y0 - pad),
                x1 = math.min(native.w, result.x1 + pad), y1 = math.min(native.h, result.y1 + pad),
            }
        else
            bbox = orig(self, doc, pageno)
        end
        if count >= MOST_EDGES then kept, count = {}, 0 end
        kept[key], count = { bbox.x0, bbox.y0, bbox.x1, bbox.y1 }, count + 1
        changed = true
        UIManager:unschedule(save)
        UIManager:scheduleIn(4, save)
        return bbox
    end
end

safely("memory clean-ups", installCleanUps)
safely("last page", installLastPage)
safely("page edges", installEdges)
userpatch.registerPatchPluginFunc("simpleui", function()
    safely("wallpaper", installWallpaper)
    safely("text covers", installTextCovers)
    safely("fast closing", installFastClose)
end)
