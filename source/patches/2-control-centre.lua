--[[
Control centre: tap or swipe down at the top right to open it.

This is a KOReader user patch. It lives in koreader/patches/ and changes no
KOReader or SimpleUI files. To remove it, delete the file and restart KOReader.

It only claims the corner while Home, Library or a book page is uppermost, so
the close buttons of menus and dialogs keep working.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Event = require("ui/event")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local IconWidget = require("ui/widget/iconwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local Widget = require("ui/widget/widget")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local datetime = require("datetime")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local time = require("ui/time")

local Screen = Device.screen
if not Device:isTouchDevice() then return end

local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
local FILL = Blitbuffer.Color8(0xB8) -- the filled part of a slider

-- Everything is sized from the short edge, so it also fits a rotated screen.
local UNIT = math.min(Screen:getWidth(), Screen:getHeight()) / 1272
local function px(n) return math.floor(n * UNIT + 0.5) end

local TAP_HEIGHT = px(84)    -- level with the status icons, above Library's buttons
local SWIPE_HEIGHT = px(200) -- where a swipe down may start
local CORNER_WIDTH = px(330)
local PULL = px(40)          -- how far down counts as a swipe

local function safely(what, func, ...)
    local ok, result = pcall(func, ...)
    if not ok then
        logger.warn("control-centre:", what, "failed:", result)
        return nil
    end
    return result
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

local function onPlainPage()
    local stack = UIManager._window_stack
    for i = #stack, 1, -1 do
        local widget = stack[i].widget
        if not widget.toast and not widget.invisible then
            local reader = liveReader()
            return widget.name == "homescreen" or widget == liveLibrary()
                or (reader ~= nil and (widget == reader or widget == reader.dialog))
        end
    end
    return false
end

-- ---------------------------------------------------------------------------
-- What the tiles do
-- ---------------------------------------------------------------------------

-- Search, Settings, Power and Wi-Fi are SimpleUI's own actions.
local function quickAction(id)
    local QA = package.loaded["features/sui_quickactions"]
    if not QA then
        logger.warn("control-centre: SimpleUI is not loaded, cannot run", id)
        return
    end
    local library, reader = liveLibrary(), liveReader()
    local plugin = library and (library._simpleui_plugin or library.simpleui)
        or reader and reader.simpleui
    QA.execute(id, { plugin = plugin, fm = library })
end

local function wifiOn()
    local Wifi = package.loaded["infra/sui_wifi"]
    if Wifi then return Wifi.isOn() end
    return require("ui/network/manager"):isWifiOn()
end

local function isLandscape() return Screen:getRotationMode() % 2 == 1 end

local function icon(name, fallback)
    local path = "plugins/simpleui.koplugin/icons/" .. name .. ".svg"
    if lfs.attributes(path, "mode") == "file" then return { file = path } end
    return { icon = fallback }
end

-- Clean screen. One full refresh of the finished page leaves a faint copy of the
-- panel, so drive every pixel to black, then white, and only then draw the page.
-- Not marked covers_fullscreen: SimpleUI closes Home for such a window, and Library shows.
local Cover = Widget:extend{ name = "control_centre_cover", colour = BLACK }
function Cover:getSize() return Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() } end
function Cover:paintTo(bb) bb:paintRect(0, 0, Screen:getWidth(), Screen:getHeight(), self.colour) end

local function cleanScreen()
    local cover = Cover:new{}
    cover.dimen = cover:getSize()
    safely("cleaning the screen", function()
        UIManager:show(cover, "full")
        UIManager:forceRePaint()
        UIManager:waitForVSync()
        cover.colour = WHITE
        UIManager:setDirty(cover, "full")
        UIManager:forceRePaint()
        UIManager:waitForVSync()
    end)
    UIManager:close(cover) -- whatever happened, never leave the cover up
    UIManager:setDirty("all", "full")
end

-- stay = the panel stays open; is_on = the tile turns black while true.
local function makeTiles()
    local reader = liveReader()
    local tiles = {
        { id = "wifi", label = "Wi-Fi", icon = { icon = "wifi" }, col = 1, row = 1, stay = true,
          is_on = wifiOn, run = function() quickAction("wifi_toggle") end },
        { id = "night", label = "Night mode", icon = icon("night", "appbar.contrast"), col = 2, row = 1, stay = true,
          is_on = function() return Screen.night_mode and true or false end,
          run = function() UIManager:broadcastEvent(Event:new("ToggleNightMode")) end },
        { id = "rotate", label = "Rotate", icon = { icon = "appbar.rotation" }, col = 1, row = 2,
          is_on = isLandscape,
          run = function()
              local mode = Screen:getRotationMode()
              UIManager:broadcastEvent(Event:new("SetRotationMode", mode % 2 == 0 and mode + 1 or mode - 1))
          end },
        { id = "refresh", label = "Clean screen", icon = { icon = "cre.render.reload" }, col = 2, row = 2,
          run = cleanScreen },
        { id = "search", label = "Search", icon = { icon = "appbar.search" }, col = 1, row = 3,
          run = function() quickAction("search_library") end },
        { id = "settings", label = "Settings", icon = icon("settings", "appbar.settings"), col = 2, row = 3,
          run = function() quickAction("sui_settings") end },
        { id = "power", label = "Power", icon = icon("power", "exit"), col = 4, row = 3,
          run = function() quickAction("power") end },
    }
    if reader and reader.bookmark then
        tiles[#tiles + 1] = { id = "bookmark", label = "Bookmark", icon = { icon = "bookmark" }, col = 3, row = 3, stay = true,
            is_on = function() return reader.bookmark:isPageBookmarked() end,
            run = function() reader.bookmark:onToggleBookmark() end }
    else
        tiles[#tiles + 1] = { id = "menu", label = "Menu", icon = { icon = "appbar.menu" }, col = 3, row = 3,
            run = function()
                local library = liveLibrary()
                if library and library.menu then library.menu:onShowMenu() end
            end }
    end

    local powerd = Device:getPowerDevice()
    if Device:hasFrontlight() then
        tiles[#tiles + 1] = { id = "light", label = "Brightness", icon = icon("frontlight", "appbar.contrast"), col = 3, row = 1,
            min = powerd.fl_min, max = powerd.fl_max,
            get = function() return powerd:frontlightIntensity() end,
            set = function(v) powerd:setIntensity(v) end }
    end
    if Device:hasNaturalLight() then
        tiles[#tiles + 1] = { id = "warmth", label = "Warmth", icon = { icon = "appbar.contrast" }, col = 4, row = 1,
            min = powerd.fl_warmth_min, max = powerd.fl_warmth_max,
            get = function() return powerd:toNativeWarmth(powerd:frontlightWarmth()) end,
            set = function(v) powerd:setWarmth(powerd:fromNativeWarmth(v)) end }
    end
    return tiles
end

-- ---------------------------------------------------------------------------
-- Drawing
-- ---------------------------------------------------------------------------

-- Calls paint(x, y, w, h) for the strips that make up part of a rounded box.
local function roundedStrips(box, radius, from_y, to_y, paint)
    local y = from_y
    while y < to_y do
        local edge = math.min(y - box.y, box.y + box.h - 1 - y)
        if edge >= radius then
            local stop = math.min(to_y, box.y + box.h - radius)
            paint(box.x, y, box.w, stop - y)
            y = stop
        else
            local up = radius - edge - 0.5
            local inset = math.floor(radius - math.sqrt(radius * radius - up * up) + 0.5)
            paint(box.x + inset, y, box.w - 2 * inset, 1)
            y = y + 1
        end
    end
end

local function drawText(bb, text, size, bold, max_width, place)
    local widget = TextWidget:new{
        text = text, face = Font:getFace("cfont", size), bold = bold, max_width = max_width,
    }
    local dimen = widget:getSize()
    local x, y = place(dimen.w, dimen.h)
    widget:paintTo(bb, math.floor(x), math.floor(y))
    widget:free()
end

local function drawIcon(bb, spec, size, x, y)
    local widget = IconWidget:new{
        icon = spec.icon, file = spec.file, width = size, height = size, alpha = true,
    }
    widget:paintTo(bb, math.floor(x), math.floor(y))
    widget:free()
end

local ControlCentre = WidgetContainer:extend{ name = "control_centre" }
local open_panel

function ControlCentre:init()
    local w = px(1224)
    local pad, gap, row_h = px(36), px(24), px(216)
    self.radius, self.tile_radius, self.line = px(48), px(40), math.max(2, px(4))
    self.pad, self.header_h = pad, px(70)
    local top = pad + self.header_h + gap
    local col_w = math.floor((w - 2 * pad - 3 * gap) / 4)
    local h = top + 3 * row_h + 2 * gap + px(56)
    self.dimen = Geom:new{ x = Screen:getWidth() - w - px(24), y = px(16), w = w, h = h }
    self.tiles = makeTiles()
    for _, tile in ipairs(self.tiles) do
        tile.box = Geom:new{
            x = self.dimen.x + pad + (tile.col - 1) * (col_w + gap),
            y = self.dimen.y + top + (tile.row - 1) * (row_h + gap),
            w = col_w,
            h = tile.get and 2 * row_h + gap or row_h, -- sliders are two rows tall
        }
        if tile.get then tile.value = tile.get() end
    end
end

function ControlCentre:drawTile(bb, tile)
    local box, r = tile.box, self.tile_radius
    if tile.get then
        local share = (tile.value - tile.min) / (tile.max - tile.min)
        local fill_top = box.y + box.h - math.floor(box.h * share + 0.5)
        roundedStrips(box, r, fill_top, box.y + box.h, function(x, y, w, h) bb:paintRect(x, y, w, h, FILL) end)
        drawText(bb, string.format("%d%%", math.floor(share * 100 + 0.5)), 18, true, box.w - px(20),
            function(w) return box.x + (box.w - w) / 2, box.y + px(26) end)
    end
    local size = px(84)
    local base = box.y + box.h - px(216) -- icon and label sit at the bottom of a slider
    drawIcon(bb, tile.icon, size, box.x + (box.w - size) / 2, base + px(34))
    drawText(bb, tile.label, 15, false, box.w - px(20),
        function(w, h) return box.x + (box.w - w) / 2, base + px(166) - h / 2 end)
    if tile.is_on and safely(tile.id .. " state", tile.is_on) then
        roundedStrips(box, r, box.y, box.y + box.h, function(x, y, w, h) bb:invertRect(x, y, w, h) end)
    end
    bb:paintBorder(box.x, box.y, box.w, box.h, self.line, BLACK, r)
end

function ControlCentre:paintTo(bb)
    local d = self.dimen
    roundedStrips(d, self.radius, d.y, d.y + d.h, function(x, y, w, h) bb:paintRect(x, y, w, h, WHITE) end)
    bb:paintBorder(d.x, d.y, d.w, d.h, self.line, BLACK, self.radius)

    local middle = d.y + self.pad + self.header_h / 2
    local inset = self.pad + px(12)
    local clock = datetime.secondsToHour(os.time(), G_reader_settings:isTrue("twelve_hour_clock"))
    drawText(bb, clock, 24, true, d.w / 2, function(_, h) return d.x + inset, middle - h / 2 end)
    local powerd = Device:getPowerDevice()
    local battery = string.format("%d%%", powerd:getCapacity())
    if powerd:isCharging() then battery = "Charging  " .. battery end
    drawText(bb, battery, 18, false, d.w / 2, function(w, h) return d.x + d.w - inset - w, middle - h / 2 end)

    for _, tile in ipairs(self.tiles) do
        safely("drawing " .. tile.id, self.drawTile, self, bb, tile)
    end
    -- The handle: swipe up to close.
    local bar_w, bar_h = px(200), px(10)
    bb:paintRoundedRect(d.x + math.floor((d.w - bar_w) / 2), d.y + d.h - px(28) - bar_h, bar_w, bar_h, BLACK, math.floor(bar_h / 2))
end

function ControlCentre:refresh(region)
    if open_panel == self then UIManager:setDirty(self, "ui", region or self.dimen) end
end

-- ---------------------------------------------------------------------------
-- Touch
-- ---------------------------------------------------------------------------

function ControlCentre:tileAt(pos)
    for _, tile in ipairs(self.tiles) do
        if pos:intersectWith(tile.box) then return tile end
    end
end

function ControlCentre:slide(tile, pos, final)
    local share = (tile.box.y + tile.box.h - pos.y) / tile.box.h
    share = math.max(0, math.min(1, share))
    local value = math.floor(tile.min + share * (tile.max - tile.min) + 0.5)
    if value ~= tile.value then
        tile.value = value
        tile.stale = true
        tile.set(value)
    end
    -- The light follows the finger; e-ink cannot, so redraw a few times a second.
    local now = time.now()
    if tile.stale and (final or not tile.drawn or now - tile.drawn > time.ms(300)) then
        tile.stale, tile.drawn = false, now
        self:refresh(tile.box)
    end
end

function ControlCentre:press(tile)
    if tile.stay then
        safely(tile.id, tile.run)
        self:refresh(tile.box)
        if tile.id == "wifi" then
            -- Connecting takes a while; show how it ended.
            for _, delay in ipairs({ 2, 6, 12 }) do
                UIManager:scheduleIn(delay, function() self:refresh(tile.box) end)
            end
        end
        return
    end
    self:onClose()
    UIManager:nextTick(function() safely(tile.id, tile.run) end)
end

local FINAL = { tap = true, swipe = true, multiswipe = true, pan_release = true, hold_release = true }

function ControlCentre:onGesture(ges)
    if not ges.pos then return true end
    if ges.ges == "touch" then
        local tile = self:tileAt(ges.pos)
        self.sliding = tile and tile.get and tile or nil
    elseif self.sliding then
        self:slide(self.sliding, ges.end_pos or ges.pos, FINAL[ges.ges])
        if FINAL[ges.ges] then self.sliding = nil end
    elseif ges.ges == "tap" then
        local tile = self:tileAt(ges.pos)
        if tile then
            self:press(tile)
        elseif not ges.pos:intersectWith(self.dimen) then
            self:onClose()
        end
    elseif ges.ges == "swipe" and ges.direction == "north" then
        self:onClose()
    end
    return true
end

function ControlCentre:onClose()
    UIManager:close(self, "flashui", self.dimen)
    return true
end

function ControlCentre:onCloseWidget() if open_panel == self then open_panel = nil end end

-- Not left open behind the lock screen, nor drawn for the wrong orientation.
function ControlCentre:onSuspend() self:onClose() end
function ControlCentre:onSetRotationMode() self:onClose() end

local function openPanel()
    if open_panel then return end
    safely("opening", function()
        open_panel = ControlCentre:new{}
        UIManager:show(open_panel, "ui", open_panel.dimen)
    end)
end

-- ---------------------------------------------------------------------------
-- Opening from the top right
-- ---------------------------------------------------------------------------

-- Book text can reach the corner. Links and Who's Where names there come first.
local function onBookLink(ges)
    local reader = liveReader()
    return reader and reader.link and G_reader_settings:nilOrTrue("tap_to_follow_links")
        and reader.link:getLinkFromGes(ges) ~= nil
end

local SOUTHWARD ={ south = true, southwest = true, southeast = true }
-- nil: not ours; "watching": may become a tap or swipe; "done": already opened.
local corner

local function handleCorner(ges)
    if ges.ges == "touch" then
        corner = nil
        if ges.pos and ges.pos.x >= Screen:getWidth() - CORNER_WIDTH and ges.pos.x < Screen:getWidth()
            and ges.pos.y >= 0 and ges.pos.y <= SWIPE_HEIGHT and onPlainPage() then
            corner = "watching"
        end
        return false
    end
    if corner == "done" then return true end
    if corner ~= "watching" then return false end
    if ges.ges == "tap" then
        corner = nil
        if ges.pos.y > TAP_HEIGHT or safely("link check", onBookLink, ges) then return false end
        openPanel()
        return true
    elseif (ges.ges == "pan" or ges.ges == "swipe") and SOUTHWARD[ges.direction] then
        if ges.ges == "swipe" or (ges.distance or 0) >= PULL then
            corner = "done" -- swallow the rest of this touch
            openPanel()
        end
        return true
    elseif ges.ges ~= "pan" then
        corner = nil
    end
    return false
end

local orig_handleInputEvent = UIManager.handleInputEvent
UIManager.handleInputEvent = function(self, event)
    if type(event) == "table" and event.handler == "onGesture" and not Device.screen_saver_mode
        and not self._input_gestures_disabled then
        local ges = event.args and event.args[1]
        if ges and ges.ges and safely("touch", handleCorner, ges) then return end
    end
    return orig_handleInputEvent(self, event)
end

logger.info("control-centre: ready")
