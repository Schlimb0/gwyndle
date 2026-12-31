--[[
Navigation bar: Back (triangle) and Home (circle), always at the bottom.

This is a KOReader user patch. It lives in koreader/patches/ and changes no
KOReader or SimpleUI files. To remove it, delete the file and restart KOReader.

How it works: KOReader can be told to use only part of the screen (a
"viewport"). We give it everything except a strip at the bottom, and draw the
bar in that strip. Nothing in KOReader can cover it, or be covered by it.
]]

local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
local Blitbuffer = require("ffi/blitbuffer")
local ffiUtil = require("ffi/util")
local logger = require("logger")

local Screen = Device.screen

-- Only an upright, touch, not already cropped screen is supported.
if not Device:isTouchDevice() or Screen.viewport or Screen:getRotationMode() ~= 0 then
    logger.warn("nav-bar: unsupported screen setup, not loading")
    return
end

local FULL_W, FULL_H = Screen:getWidth(), Screen:getHeight()
local BAR = math.floor(FULL_W * 0.075) -- about 8 mm on the Colorsoft
local ICON = math.floor(BAR * 0.40)    -- icon width
local LINE = math.max(3, math.floor(BAR * 0.05))
-- A jump counts as "just made" while the reader stays this close to it.
local NEAR_PAGES = 3

-- setViewport also flashes the whole screen white, and the next refresh has to wait
-- for that. Home is about to be drawn over it, so leave the flash out.
do
    local own = rawget(Screen, "refreshFull")
    Screen.refreshFull = function() end
    local ok, err = pcall(Screen.setViewport, Screen, Geom:new{ x = 0, y = 0, w = FULL_W, h = FULL_H - BAR })
    Screen.refreshFull = own
    if not ok then error(err, 0) end
end

-- ---------------------------------------------------------------------------
-- Drawing
-- ---------------------------------------------------------------------------

-- The strip stays at the same physical edge, so it moves when the page rotates.
local function barRect()
    local w, h = Screen.full_bb:getWidth(), Screen.full_bb:getHeight()
    local mode = Screen:getRotationMode()
    if mode == Screen.DEVICE_ROTATED_CLOCKWISE then
        return 0, 0, BAR, h, true
    elseif mode == Screen.DEVICE_ROTATED_UPSIDE_DOWN then
        return 0, 0, w, BAR, false
    elseif mode == Screen.DEVICE_ROTATED_COUNTER_CLOCKWISE then
        return w - BAR, 0, BAR, h, true
    end
    return 0, h - BAR, w, BAR, false
end

local function iconCentre(which)
    local x, y, w, h, vertical = barRect()
    local along = which == "home" and 0.5 or 0.2
    if vertical then
        return x + math.floor(w / 2), y + math.floor(h * (1 - along))
    end
    return x + math.floor(w * along), y + math.floor(h / 2)
end

-- Distance from the outline of each shape; negative inside.
local function circleDistance(dx, dy)
    return math.sqrt(dx * dx + dy * dy) - ICON / 2
end

local function triangleDistance(dx, dy)
    -- Points left. Slightly rounded by the outline itself.
    local r = ICON / 2
    local right = dx - r * 0.62
    local slope = (-dx * 0.5 + math.abs(dy) * 0.866) - r * 0.62
    return math.max(right, slope)
end

local function drawIcon(which, pressed)
    local cx, cy = iconCentre(which)
    local distance = which == "home" and circleDistance or triangleDistance
    local reach = math.ceil(ICON * 0.8)
    local bb = Screen.full_bb
    for dy = -reach, reach do
        for dx = -reach, reach do
            local d = distance(dx, dy)
            local ink
            if pressed then
                ink = 0.5 - d
            else
                ink = LINE / 2 + 0.5 - math.abs(d + LINE / 2)
            end
            if ink > 0 then
                if ink > 1 then ink = 1 end
                bb:setPixel(cx + dx, cy + dy, Blitbuffer.Color8(math.floor(255 * (1 - ink) + 0.5)))
            end
        end
    end
end

local function paintBar(pressed)
    if Device.screen_saver_mode then return end
    local x, y, w, h = barRect()
    Screen.full_bb:paintRect(x, y, w, h, Blitbuffer.COLOR_WHITE)
    drawIcon("back", pressed == "back")
    drawIcon("home", pressed == "home")
end

local function refreshBar(fast)
    if Device.screen_saver_mode then return end
    local x, y, w, h = barRect()
    if fast then
        Screen:refreshFastImp(x, y, w, h)
    else
        Screen:refreshUIImp(x, y, w, h)
    end
end

local function safely(what, func, ...)
    local ok, err = pcall(func, ...)
    if not ok then logger.warn("nav-bar:", what, "failed:", err) end
    return ok
end

local function showBar(pressed)
    safely("drawing", function()
        paintBar(pressed)
        refreshBar(pressed ~= nil)
    end)
end

-- When KOReader refreshes its whole area, refresh the strip with it. This also
-- repairs the bar if the Kindle drew over it, and clears its ghosting.
local orig_refreshFullImp = Screen.refreshFullImp
Screen.refreshFullImp = function(self, x, y, w, h, dither)
    if w >= self:getWidth() and h >= self:getHeight() and not Device.screen_saver_mode then
        safely("drawing", paintBar)
        x, y, w, h = 0, 0, self.full_bb:getWidth(), self.full_bb:getHeight()
    end
    return orig_refreshFullImp(self, x, y, w, h, dither)
end

-- These wipe or turn the whole screen buffer, strip included.
for _, name in ipairs({ "clear", "setRotationMode", "toggleNightMode" }) do
    local orig = Screen[name]
    Screen[name] = function(self, ...)
        local result = orig(self, ...)
        safely("drawing", paintBar)
        return result
    end
end

-- After sleep, the Kindle's own screensaver may have left something behind.
if Device.outofScreenSaver then
    local orig_outofScreenSaver = Device.outofScreenSaver
    Device.outofScreenSaver = function(self, ...)
        local result = orig_outofScreenSaver(self, ...)
        UIManager:scheduleIn(1, showBar)
        UIManager:scheduleIn(4, showBar)
        return result
    end
end

-- ---------------------------------------------------------------------------
-- What is on screen
-- ---------------------------------------------------------------------------

local function liveReader()
    local ReaderUI = package.loaded["apps/reader/readerui"]
    return ReaderUI and ReaderUI.instance
end

local function liveLibrary()
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    return FileManager and FileManager.instance
end

local function topWindow()
    local stack = UIManager._window_stack
    for i = #stack, 1, -1 do
        local widget = stack[i].widget
        if not widget.toast and not widget.invisible then return widget end
    end
end

local function isShown(widget)
    for _, window in ipairs(UIManager._window_stack) do
        if window.widget == widget then return true end
    end
    return false
end

local function kindOf(widget)
    if not widget then return nil end
    local reader, library = liveReader(), liveLibrary()
    if reader and (widget == reader or widget == reader.dialog) then return "reader" end
    if library and widget == library then return "library" end
    if widget.name == "homescreen" then return "home" end
    return "overlay"
end

local function isScreensaver(widget)
    local Screensaver = package.loaded["ui/screensaver"]
    return Screensaver and widget and (widget == Screensaver.screensaver_widget
        or widget == Screensaver.screensaver_lock_widget) or false
end

local function findTouchMenu(widget, depth)
    if type(widget) ~= "table" then return nil end
    if widget.backToUpperMenu and widget.item_table_stack then return widget end
    if depth == 0 then return nil end
    for i = 1, #widget do
        local found = findTouchMenu(widget[i], depth - 1)
        if found then return found end
    end
end

-- ---------------------------------------------------------------------------
-- Closing things
-- ---------------------------------------------------------------------------

-- The top and bottom menus of a book open and close together.
local function dismissReaderMenus(all)
    local reader = liveReader()
    if not reader then return false end
    local container = reader.menu and reader.menu.menu_container
    local config = reader.config and reader.config.config_dialog
    local menu_open = container and isShown(container)
    local config_open = config and isShown(config)
    if not menu_open and not config_open then return false end
    local top = topWindow()
    if top ~= container and top ~= config then return false end
    local menu = menu_open and findTouchMenu(container, 3)
    if menu and not all and #menu.item_table_stack > 0 then
        menu:backToUpperMenu()
    else
        if menu_open then reader:handleEvent(Event:new("CloseReaderMenu")) end
        if config_open then reader:handleEvent(Event:new("CloseConfigMenu")) end
    end
    return true
end

local function simpleUIWindow(widget)
    local SUI = package.loaded["engines/sui_window"]
    for _, window in ipairs(SUI and SUI._open_instances or {}) do
        if window._wrapper == widget then return window end
    end
end

local function dismissWidget(widget, all, depth)
    if type(widget) ~= "table" or widget.dismissable == false then return false end
    -- SimpleUI windows step back through their own pages.
    local sui = simpleUIWindow(widget)
    if sui then
        if sui._dismissable == false then return false end
        if all then sui:dismiss() else widget:onClose() end
        return true
    end
    -- Drop-down menus.
    if widget.backToUpperMenu and widget.item_table_stack then
        if all then widget:closeMenu() else widget:backToUpperMenu() end
        return true
    end
    -- Text entry: its own Close button may offer to save first.
    if widget._input_widget and widget.onCloseDialog then
        if not widget:onCloseDialog() then
            widget:onClose()
            UIManager:close(widget)
        end
        return true
    end
    if all and widget.onCloseAllMenus then
        widget:onCloseAllMenus()
        return true
    end
    -- Lists that remember the folders they came through.
    if widget.onReturn and type(widget.paths) == "table" and #widget.paths > 0 then
        widget:onReturn()
        return true
    end
    if widget.onCancelOrClose then widget:onCancelOrClose() return true end
    if widget.onClose then widget:onClose() return true end
    if widget.onAnyKeyPressed then widget:onAnyKeyPressed() return true end
    if depth > 0 then
        for i = 1, #widget do
            if dismissWidget(widget[i], all, depth - 1) then return true end
        end
    end
    return false
end

local function dismissTop(all)
    if dismissReaderMenus(all) then return true end
    return dismissWidget(topWindow(), all, 3)
end

-- ---------------------------------------------------------------------------
-- Home and Back
-- ---------------------------------------------------------------------------

local function simpleUI()
    local library, reader = liveLibrary(), liveReader()
    return library and (library._simpleui_plugin or library.simpleui)
        or reader and reader.simpleui
end

local function goTo(action)
    local plugin = simpleUI()
    if plugin and plugin._activateAction then
        plugin:_activateAction(action, plugin.ui)
        return
    end
    -- Without SimpleUI, the file browser is the home page.
    local target = liveReader() or liveLibrary()
    if target then target:onHome() end
end

local function goHome()
    for _ = 1, 30 do
        local top = topWindow()
        if kindOf(top) ~= "overlay" then break end
        -- Something needs an answer first, such as unsaved text.
        if not dismissTop(true) or topWindow() == top then return end
    end
    local top = topWindow()
    if kindOf(top) == "home" then
        if (top._current_page or 1) ~= 1 and top._setPage then top:_setPage(1) end
        return
    end
    goTo("homescreen")
end

local opened_from = "homescreen"
local landed_page

local function readerBack(reader)
    local link = reader.link
    if link and landed_page and #link.location_stack > 0 then
        local page = reader:getCurrentPage()
        if page and math.abs(page - landed_page) <= NEAR_PAGES and link:onGoBackLink(false) then
            UIManager:tickAfterNext(function()
                local now = liveReader()
                landed_page = now and now:getCurrentPage()
            end)
            return
        end
    end
    goTo(opened_from)
end

-- Up a folder only makes sense inside the books folder. At its top, or anywhere
-- outside it, Back leads home rather than into the Kindle's own folders.
local function canGoUp(chooser)
    -- A SimpleUI series group shares its parent folder's path.
    if chooser.item_table and chooser.item_table._sg_is_series_view then return true end
    local path = ffiUtil.realpath(chooser.path)
    if path then
        local books = G_reader_settings:readSetting("home_dir") or Device.home_dir
        books = books and ffiUtil.realpath(books)
        return books ~= nil and path:sub(1, #books + 1) == books .. "/"
    end
    -- Not a real folder: SimpleUI's Authors, Series and Tags pages.
    local TitleBar = package.loaded["screens/sui_titlebar"]
    return TitleBar ~= nil and TitleBar.isAtRoot ~= nil and not TitleBar.isAtRoot(chooser)
end

local function libraryBack(library)
    if library.selected_files then
        library:onToggleSelectMode(true)
    elseif canGoUp(library.file_chooser) then
        library.file_chooser:onFolderUp()
    else
        goHome()
    end
end

local function goBack()
    local top = topWindow()
    local kind = kindOf(top)
    if kind == "overlay" then
        dismissTop(false)
    elseif kind == "reader" then
        readerBack(liveReader())
    elseif kind == "library" then
        libraryBack(top)
    elseif kind == "home" then
        if (top._current_page or 1) ~= 1 and top._setPage then top:_setPage(1) end
    end
end

-- Remember where a book was opened from, and where each jump inside it landed.
-- Done once the app is up, so these modules load in their usual order.
UIManager:nextTick(function()
    safely("setup", function()
        local ReaderUI = require("apps/reader/readerui")
        local orig_showReader = ReaderUI.showReader
        ReaderUI.showReader = function(self, ...)
            if not self.reloading and not liveReader() then
                opened_from = "homescreen"
                landed_page = nil
                -- Whichever page is uppermost, below any dialog.
                local stack = UIManager._window_stack
                for i = #stack, 1, -1 do
                    local kind = kindOf(stack[i].widget)
                    if kind == "home" then break end
                    if kind == "library" then
                        opened_from = "home" -- SimpleUI's name for the library
                        break
                    end
                end
            end
            return orig_showReader(self, ...)
        end

        local ReaderLink = require("apps/reader/modules/readerlink")
        local orig_add = ReaderLink.addCurrentLocationToStack
        ReaderLink.addCurrentLocationToStack = function(self, ...)
            local result = orig_add(self, ...)
            UIManager:tickAfterNext(function()
                local reader = liveReader()
                landed_page = reader and reader.document and reader:getCurrentPage()
            end)
            return result
        end
    end)
end)

-- ---------------------------------------------------------------------------
-- Touch
-- ---------------------------------------------------------------------------

local function inBar(pos)
    if not pos then return false end
    -- Positions are relative to KOReader's area, so the strip lies outside it.
    return pos.x < 0 or pos.y < 0 or pos.x >= Screen:getWidth() or pos.y >= Screen:getHeight()
end

local function buttonAt(pos)
    local along
    if Screen:getScreenOrientation() == "landscape" then
        along = 1 - pos.y / Screen:getHeight()
    else
        along = pos.x / Screen:getWidth()
    end
    if along < 0.35 then return "back" end
    if along <= 0.65 then return "home" end
end

local busy = false
local function press(which)
    if busy then return end
    busy = true
    showBar(which)
    UIManager:nextTick(function()
        safely(which, which == "home" and goHome or goBack)
        busy = false
        UIManager:scheduleIn(0.3, showBar)
    end)
end

local touch_started_in_bar = false
local orig_handleInputEvent = UIManager.handleInputEvent
UIManager.handleInputEvent = function(self, event)
    if type(event) == "table" and event.handler == "onGesture" then
        local ges = event.args and event.args[1]
        if ges and ges.ges and not Device.screen_saver_mode and not isScreensaver(topWindow()) then
            if ges.ges == "touch" then
                touch_started_in_bar = inBar(ges.pos)
            end
            local is_tap = ges.ges == "tap" or ges.ges == "double_tap"
            if touch_started_in_bar or (is_tap and inBar(ges.pos)) then
                if is_tap and inBar(ges.pos) and not self._input_gestures_disabled then
                    local which = buttonAt(ges.pos)
                    if which then press(which) end
                end
                return
            end
        end
    end
    return orig_handleInputEvent(self, event)
end

-- Drawn now, shown once the first page is up.
safely("drawing", paintBar)
UIManager:tickAfterNext(function() showBar() end)
logger.info("nav-bar: ready, height", BAR)
