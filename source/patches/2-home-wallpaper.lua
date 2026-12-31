--[[
Home wallpaper: SimpleUI's Home shows the last Pinterest sleep picture.

This is a KOReader user patch. It lives in koreader/patches/ and changes no
KOReader, SimpleUI or pinsleep files. Switch it off in the Pinterest sleep screen
menu first (that restores the old look), then delete this file and restart.

SimpleUI draws the wallpaper itself. This patch gives it the picture, cropped
exactly as on the sleep screen, and adds three things SimpleUI lacks: text on the
picture turns black or white to stay readable, the clock tile fills its half of
the row (with a long date made smaller if it must be), and the faint picture in the library reaches behind the status bar.
]]

local ffi = require("ffi")
local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
local Device = require("device")
local LuaSettings = require("luasettings")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local userpatch = require("userpatch")
local Screen = Device.screen

local PINS = DataStorage:getDataDir() .. "/pinsleep"
-- Stands for "the last sleep picture" in SimpleUI's settings. No such file
-- exists, so without this patch SimpleUI just shows its plain background.
local CURRENT = PINS .. "/Last sleep picture.jpg"

-- SimpleUI's own settings, as the user chose them. Opacities are 0 to 100.
local HOME = "simpleui_hs_"
local LOOK = {
    simpleui_style_wallpaper_enabled = true,
    simpleui_style_wallpaper = CURRENT,
    simpleui_style_wallpaper_opacity = 25,      -- picture lightened a little
    simpleui_style_wallpaper_darken = 0,
    simpleui_style_wallpaper_invert_night = false,
    simpleui_home_backdrop = 0,
    simpleui_library_backdrop = 85,             -- faint behind book lists
    simpleui_statusbar_backdrop = 0,
    simpleui_titlebar_backdrop = 0,
    simpleui_pagination_backdrop = 0,
    simpleui_navbar_backdrop = 95,
    [HOME .. "currently_backdrop"] = 60,        -- the three widgets
    [HOME .. "clock_backdrop"] = 60,
    [HOME .. "recent_backdrop"] = 60,
    [HOME .. "quick_actions_row_000001_backdrop"] = 0,
    [HOME .. "quick_actions_row_000001_btn_strength"] = 95,
}

local state = LuaSettings:open(DataStorage:getSettingsDir() .. "/home-wallpaper.lua")
local function read(key) return state:readSetting(key) end
local function save(key, value)
    state:saveSetting(key, value)
    state:flush()
end

local function safely(what, func, ...)
    local ok, result = pcall(func, ...)
    if not ok then logger.warn("home-wallpaper:", what, "failed:", result) end
    return ok, result
end

--- The picture ----------------------------------------------------------------

local function isFile(path) return type(path) == "string" and lfs.attributes(path, "mode") == "file" end

-- Only used until the Kindle first sleeps, or if the last picture was deleted.
local function anyPicture()
    if lfs.attributes(PINS, "mode") ~= "directory" then return nil end
    for folder in lfs.dir(PINS) do
        local path = PINS .. "/" .. folder
        if folder:sub(1, 1) ~= "." and lfs.attributes(path, "mode") == "directory" then
            for name in lfs.dir(path) do
                local ext = (name:match("%.(%a+)$") or ""):lower()
                if name:sub(1, 1) ~= "." and (ext == "jpg" or ext == "jpeg" or ext == "png") then
                    return path .. "/" .. name
                end
            end
        end
    end
end

local function currentPicture()
    local file = read("file")
    if isFile(file) then return file end
    file = anyPicture()
    if file then save("file", file) end
    return file
end

-- Where KOReader's area starts on the panel. The nav bar keeps a strip at one
-- physical edge, so this changes as the screen turns.
local function areaOffset(pw, ph)
    local view = Screen.viewport
    if not view then return 0, 0 end
    local mode = Screen:getRotationMode()
    if mode % 2 == 1 then pw, ph = ph, pw end -- upright size
    local right, bottom = pw - view.x - view.w, ph - view.y - view.h
    if mode == Screen.DEVICE_ROTATED_CLOCKWISE then return bottom, view.x end
    if mode == Screen.DEVICE_ROTATED_UPSIDE_DOWN then return right, bottom end
    if mode == Screen.DEVICE_ROTATED_COUNTER_CLOCKWISE then return view.y, right end
    return view.x, view.y
end

-- The finished picture is kept on disk, ready to be read straight into memory,
-- because opening and resizing the original takes longer on every start. The first
-- line says what it was made from, the second its colour type, and the last bytes
-- show that it was written to the end.
local COPY = PINS .. "/home-wallpaper.raw"
local MARK = "home-wallpaper end\n"
ffi.cdef([[size_t hw_fread(void *, size_t, size_t, void *) __asm__("fread");
size_t hw_fwrite(const void *, size_t, size_t, void *) __asm__("fwrite");]])

local function copyKey(file, ...)
    local about = lfs.attributes(file) or {}
    return table.concat({ "1", about.size or 0, about.modification or 0, ... }, " ") .. " " .. file
end

local function readCopy(key, w, h)
    local f = io.open(COPY, "rb")
    if not f then return nil end
    local bb
    local ok, whole = pcall(function()
        if f:read("*l") ~= key then return false end
        local kind = tonumber(f:read("*l"))
        if not kind then return false end
        bb = Blitbuffer.new(w, h, kind)
        local size = tonumber(bb.stride) * h
        return tonumber(ffi.C.hw_fread(bb.data, 1, size, f)) == size and f:read("*a") == MARK
    end)
    f:close()
    if ok and whole then return bb end
    if bb then bb:free() end
    return nil
end

local waiting -- { key, bb }: a copy still to be written

local function dropWaiting()
    if waiting then waiting.bb:free() end
    waiting = nil
end

-- Written under another name first, so that a half-written copy is never used.
local function writeCopy()
    if not waiting then return end
    local key, bb, temp = waiting.key, waiting.bb, COPY .. ".new"
    local ok, done = pcall(function()
        local f = io.open(temp, "wb")
        if not f then return false end
        local size = tonumber(bb.stride) * bb:getHeight()
        local good = f:write(key, "\n", bb:getType(), "\n")
            and tonumber(ffi.C.hw_fwrite(bb.data, 1, size, f)) == size and f:write(MARK)
        return f:close() and good and os.rename(temp, COPY)
    end)
    if not (ok and done) then
        os.remove(temp)
        logger.warn("home-wallpaper: could not save the ready-sized picture:", ok and "write failed" or done)
    end
    dropWaiting()
end

local function keepCopy(key, picture)
    UIManager:unschedule(writeCopy)
    dropWaiting()
    waiting = { key = key, bb = picture:copy() }
    UIManager:scheduleIn(3, writeCopy) -- not while someone is waiting for the screen
end

local function removeCopy()
    UIManager:unschedule(writeCopy)
    dropWaiting()
    os.remove(COPY)
end

-- Fills the whole panel, zoomed about the centre, as pinsleep does. KOReader's
-- area is then cut out of that, so the picture does not move on waking.
local function render(orig, RenderImage)
    local file = currentPicture()
    if not file then return nil end
    local panel = Screen.full_bb or Screen.bb
    local pw, ph = panel:getWidth(), panel:getHeight()
    local w, h = Screen:getWidth(), Screen:getHeight()
    local ox, oy = areaOffset(pw, ph)
    local key = copyKey(file, pw, ph, w, h, ox, oy)
    local ready = readCopy(key, w, h)
    if ready then return ready end
    local picture = orig(RenderImage, file, false)
    if not picture then return nil end
    local scale = math.max(pw / picture:getWidth(), ph / picture:getHeight())
    local sw = math.max(pw, math.floor(picture:getWidth() * scale + 0.5))
    local sh = math.max(ph, math.floor(picture:getHeight() * scale + 0.5))
    picture = RenderImage:scaleBlitBuffer(picture, sw, sh, true)
    local left = math.floor((sw - pw) / 2) + ox
    local top = math.floor((sh - ph) / 2) + oy
    local cut = Blitbuffer.new(w, h, picture:getType())
    cut:blitFrom(picture, 0, 0, left, top, w, h)
    picture:free()
    safely("keeping the ready-sized picture", keepCopy, key, cut)
    return cut
end

--- Text on the picture --------------------------------------------------------

local function linear(v)
    v = v / 255
    return v <= 0.03928 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4
end
local LINEAR = {}
for v = 0, 255 do LINEAR[v] = linear(v) end

-- Looks at what is already painted in a box. Returns whether white reads best
-- there, and whether the box is too mixed for either colour to work alone.
local function lookBehind(bb, x, y, w, h)
    local x2, y2 = math.min(bb:getWidth(), x + w) - 1, math.min(bb:getHeight(), y + h) - 1
    x, y = math.max(0, x), math.max(0, y)
    local night = Screen.night_mode -- the screen shows the buffer inverted
    local seen, sum = {}, 0
    for py = y, y2, 4 do
        for px = x, x2, 4 do
            local c = bb:getPixel(px, py):getColorRGB32()
            local r, g, b = c.r, c.g, c.b
            if night then r, g, b = 255 - r, 255 - g, 255 - b end
            local light = 0.2126 * LINEAR[r] + 0.7152 * LINEAR[g] + 0.0722 * LINEAR[b]
            seen[#seen + 1] = light
            sum = sum + light
        end
    end
    if #seen == 0 then return night or false, false end
    local white = sum / #seen < 0.179 -- where black and white contrast equally
    local poor = 0
    for _, light in ipairs(seen) do
        local contrast = white and 1.05 / (light + 0.05) or (light + 0.05) / 0.05
        if contrast < 3 then poor = poor + 1 end
    end
    return white, poor / #seen > 0.1
end

local function setInk(widget, ink)
    if type(widget) ~= "table" then return end
    if widget.fgcolor and widget.fgcolor ~= ink then
        widget.fgcolor = ink
        -- SimpleUI's battery keeps its number in the old colour.
        if widget._number and widget.free then widget:free() end
    end
    for i = 1, #widget do setInk(widget[i], ink) end
end

local OUTLINE = 3
local AROUND = { { -1, 0 }, { 1, 0 }, { 0, -1 }, { 0, 1 }, { -0.7, -0.7 }, { 0.7, -0.7 }, { -0.7, 0.7 }, { 0.7, 0.7 } }

-- Makes a widget choose its ink each time it is painted, so switching the
-- wallpaper on or off needs no rebuilding here.
local function adapt(widget, isOnPicture)
    local paint = widget.paintTo
    local changed = false
    widget.paintTo = function(self, bb, x, y)
        if not isOnPicture() then
            if changed then setInk(self, Blitbuffer.COLOR_BLACK) end
            changed = false
            return paint(self, bb, x, y)
        end
        changed = true
        local size = self:getSize()
        local white, mixed = lookBehind(bb, x, y, size.w, size.h)
        if Screen.night_mode then white = not white end
        local ink = white and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK
        if mixed then
            setInk(self, white and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE)
            for _, step in ipairs(AROUND) do
                paint(self, bb, x + math.floor(step[1] * OUTLINE + 0.5), y + math.floor(step[2] * OUTLINE + 0.5))
            end
        end
        setInk(self, ink)
        return paint(self, bb, x, y)
    end
    return widget
end

--- Joining up with SimpleUI ---------------------------------------------------

local function isOurs()
    local Store = package.loaded["infra/sui_store"]
    return read("enabled") == true and Store ~= nil
        and Store:isTrue("simpleui_style_wallpaper_enabled")
        and Store:readSetting("simpleui_style_wallpaper") == CURRENT
end

local function isOnPicture()
    local Wallpaper = package.loaded["features/sui_wallpaper"]
    return isOurs() and Wallpaper ~= nil and Wallpaper.styleGetBgWidget() ~= nil
end

-- The same steps as SimpleUI's own wallpaper switch. Rebuilding the layouts only
-- redoes what is inside the bars: the plain background belongs to the frame
-- around them, and the library under Home has its own.
local function redraw()
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    local fm = FileManager and FileManager.instance
    local plugin = fm and fm._simpleui_plugin -- not there yet while starting up
    if plugin then safely("redrawing the bars", plugin._rewrapAllWidgets, plugin) end
    local Engine = package.loaded["engines/sui_screen_engine"]
    if Engine then safely("redrawing", Engine.rebuildAllLayouts) end
    if plugin then
        safely("redrawing the library", function()
            fm._navbar_inner = nil
            fm:setupLayout()
            UIManager:setDirty(fm, "ui")
        end)
    end
end

local function switchOn()
    local Store = package.loaded["infra/sui_store"]
    if not Store or not currentPicture() then return false end
    if not read("before") then
        local before = {}
        for key in pairs(LOOK) do before[key] = Store:readSetting(key) end
        save("before", before)
    end
    for key, value in pairs(LOOK) do Store:setNoFlush(key, value) end
    Store:flush()
    save("enabled", true)
    redraw()
    return true
end

local function switchOff()
    local Store = package.loaded["infra/sui_store"]
    local before = read("before")
    if Store and before then
        for key, value in pairs(LOOK) do
            -- Leave anything the user has since changed by hand.
            if Store:readSetting(key) == value then
                if before[key] == nil then Store:delNoFlush(key) else Store:setNoFlush(key, before[key]) end
            end
        end
        Store:flush()
    end
    removeCopy()
    state:delSetting("before")
    save("enabled", false)
    redraw()
end

-- The sleep screen has just been shown with this picture.
local function follow(file)
    if not isFile(file) or file:sub(1, #PINS + 1) ~= PINS .. "/" then return end
    if read("file") ~= file then save("file", file) end
    if not isOurs() then return end
    local Wallpaper = package.loaded["features/sui_wallpaper"]
    if not Wallpaper then return end
    local had_picture = Wallpaper.isWallpaperPaintedOnHome()
    Wallpaper.freeCache()
    package.loaded["infra/sui_store"]:invalidateDerived()
    -- Get it ready now, so waking up on Home is not slower.
    UIManager:scheduleIn(1, function()
        local ReaderUI = package.loaded["apps/reader/readerui"]
        if ReaderUI and ReaderUI.instance then return end
        safely("preparing", function()
            -- SimpleUI decides whether to paint a picture when it lays Home out.
            if Wallpaper.isWallpaperPaintedOnHome() ~= had_picture then redraw() end
        end)
    end)
end

-- A long date can be wider than the clock's box, above all when the screen is
-- sideways. Draw such a line in a smaller size of the same font.
local function fitText(content, width)
    local rows = content[1]
    if type(rows) ~= "table" then return end
    local Font = require("ui/font")
    for _, row in ipairs(rows) do
        local holder = row[1]
        local text = holder and (holder._inner or holder)
        if row.dimen and row.dimen.w > width and text and text.face and text.text then
            local name, size = text.face.realname, text.face.orig_size
            size = math.min(size, math.floor(size * width / row.dimen.w) + 1)
            repeat
                size = size - 1
                text:free()
                text.face = Font:getFace(name, size)
                text._updated = nil -- measure again
            until text:getSize().w <= width or size <= 8
            holder.dimen = text:getSize()
            row.dimen.w = holder.dimen.w
            if rows.resetLayout then rows:resetLayout() end
        end
    end
end

local function installSimpleUI()
    local Wallpaper = require("features/sui_wallpaper")
    if Wallpaper._home_wallpaper then return end
    Wallpaper._home_wallpaper = true

    local RenderImage = require("ui/renderimage")
    if not RenderImage._home_wallpaper then
        RenderImage._home_wallpaper = true
        local orig = RenderImage.renderImageFile
        RenderImage.renderImageFile = function(self, file, ...)
            if file == CURRENT then
                local ok, picture = safely("reading the picture", render, orig, self)
                return ok and picture or nil
            end
            return orig(self, file, ...)
        end
    end

    local orig_scrim = Wallpaper.paintLibraryScrim
    Wallpaper.paintLibraryScrim = function(bb, x, y, w, h)
        if isOurs() then y, h = 0, Screen:getHeight() end
        return orig_scrim(bb, x, y, w, h)
    end

    -- Names under the app icons.
    local Actions = require("engines/sui_quickactions_render")
    local Style = require("features/sui_style")
    local orig_label = Actions.buildLabel
    Actions.buildLabel = function(opts)
        local label = orig_label(opts)
        if opts.fgcolor == Style.COLOR.text_primary then adapt(label, isOnPicture) end
        return label
    end

    -- Status bar: the left, right and middle parts each choose for themselves.
    local Topbar = require("screens/sui_topbar")
    local orig_topbar = Topbar.buildTopbarWidget
    Topbar.buildTopbarWidget = function(...)
        local bar = orig_topbar(...)
        safely("status bar", function()
            for _, side in ipairs(bar[1]) do adapt(side[1], isOnPicture) end
        end)
        return bar
    end

    -- The clock's box normally hugs the time; let it fill its half of the row.
    local Chrome = require("features/sui_module_chrome")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local Geom = require("ui/geometry")
    local orig_wrap = Chrome.wrap
    Chrome.wrap = function(content, chrome, col_w, scale, body, min_h)
        if content and content.fit_align then
            safely("fitting the date", fitText, content, Chrome.contentWidth(col_w, chrome))
        end
        if read("enabled") and content and content.fit_align == "center" and Chrome.hasChrome(chrome)
                and (body == nil or body == content) then
            content = CenterContainer:new{
                dimen = Geom:new{ w = Chrome.contentWidth(col_w, chrome), h = content:getSize().h },
                content,
            }
            body = content
        end
        return orig_wrap(content, chrome, col_w, scale, body, min_h)
    end

    local Screensaver = require("ui/screensaver")
    local orig_show = Screensaver.show
    Screensaver.show = function(self, ...)
        local file = self.screensaver_type == "random_image" and self.image_file
        local result = orig_show(self, ...)
        if file then safely("following the sleep screen", follow, file) end
        return result
    end

    -- On from the first start, until the user switches it off. After that, only
    -- redraw what was built before this patch was in place.
    if read("enabled") == nil then switchOn() elseif read("enabled") then redraw() end
end

userpatch.registerPatchPluginFunc("simpleui", function() safely("setup", installSimpleUI) end)

-- One switch, next to the sleep screen's own.
userpatch.registerPatchPluginFunc("pinsleep", function(plugin)
    if plugin._home_wallpaper then return end
    plugin._home_wallpaper = true
    local orig = plugin.addToMainMenu
    plugin.addToMainMenu = function(self, menu_items)
        orig(self, menu_items)
        local menu = menu_items.pinsleep and menu_items.pinsleep.sub_item_table
        if not menu then return end
        table.insert(menu, 2, {
            text = "Use the sleep picture as Home wallpaper",
            checked_func = isOurs,
            enabled_func = function() return package.loaded["infra/sui_store"] ~= nil and currentPicture() ~= nil end,
            callback = function()
                if isOurs() then safely("switching off", switchOff) else safely("switching on", switchOn) end
            end,
        })
    end
end)
