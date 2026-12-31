--[[
Reading settings: one short pop-up while a book is open, in place of KOReader's
two menus (one at the top and one at the bottom).

A tap or swipe that used to open either menu opens this instead. Up to seven
short rows lead to everything else, like the Settings page. The pop-up sits in the
middle, so text changes can be seen in the book above and below it.

This is a KOReader user patch. It lives in koreader/patches/ and changes no
KOReader or SimpleUI files. To remove it, delete the file and restart KOReader.
If the pop-up cannot open, KOReader's own menus open as before.

Other parts can open it with the event ShowReaderSettings, optionally with the
name of a page: text or more.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
local Widget = require("ui/widget/widget")
local logger = require("logger")

local Screen = Device.screen
if not Device:isTouchDevice() then return end

local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
local GREY = Blitbuffer.Color8(0x99)

-- The number changes at once; the book follows when the tapping stops, so five
-- quick taps lay the book out once and not five times.
local APPLY_DELAY = 0.4
-- Lists stay this short, so the book shows above and below them.
local SHORT_LIST = 7

local function safely(what, func, ...)
    local ok, result = pcall(func, ...)
    if not ok then
        logger.warn("reader-settings:", what, "failed:", result)
        return nil
    end
    return result
end

local function liveReader()
    local ReaderUI = package.loaded["apps/reader/readerui"]
    return ReaderUI and ReaderUI.instance
end

local function liveLibrary()
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    return FileManager and FileManager.instance
end

local function px(n)
    return math.floor(n * math.min(Screen:getWidth(), Screen:getHeight()) / 1272 + 0.5)
end

-- ---------------------------------------------------------------------------
-- An on/off switch, the same as on the Settings page
-- ---------------------------------------------------------------------------

local Switch = Widget:extend{ on = false }

function Switch:getSize() return Geom:new{ w = px(104), h = px(58) } end

function Switch:paintTo(bb, x, y)
    local size = self:getSize()
    self.dimen = Geom:new{ x = x, y = y, w = size.w, h = size.h }
    local r, line, gap = math.floor(size.h / 2), math.max(2, math.floor(size.h * 0.07)), math.floor(size.h * 0.14)
    local knob = size.h - 2 * gap
    if self.on then
        bb:paintRoundedRect(x, y, size.w, size.h, BLACK, r)
        bb:paintRoundedRect(x + size.w - gap - knob, y + gap, knob, knob, WHITE, math.floor(knob / 2))
    else
        bb:paintBorder(x, y, size.w, size.h, line, BLACK, r)
        bb:paintBorder(x + gap, y + gap, knob, knob, line, BLACK, math.floor(knob / 2))
    end
end

-- ---------------------------------------------------------------------------
-- A round minus or plus button
-- ---------------------------------------------------------------------------

local Round = Widget:extend{ plus = false, enabled = true }

function Round:getSize() return Geom:new{ w = px(84), h = px(84) } end

function Round:paintTo(bb, x, y)
    local side = self:getSize().w
    self.dimen = Geom:new{ x = x, y = y, w = side, h = side }
    local colour = self.enabled and BLACK or GREY
    bb:paintBorder(x, y, side, side, math.max(2, px(4)), colour, math.floor(side / 2))
    local length, thick = px(34), math.max(2, px(6))
    local across, along = math.floor((side - thick) / 2), math.floor((side - length) / 2)
    bb:paintRect(x + along, y + across, length, thick, colour)
    if self.plus then bb:paintRect(x + across, y + along, thick, length, colour) end
end

-- ---------------------------------------------------------------------------
-- Reading and changing KOReader's own options
-- ---------------------------------------------------------------------------

-- KOReader describes every option of its bottom menu in a table. Using that table
-- means values, names and limits always match KOReader's.
local function findOption(reader, name)
    for _, tab in ipairs(reader.config and reader.config.options or {}) do
        for _, option in ipairs(tab.options) do
            if option.name == name then return option end
        end
    end
end

local function same(a, b)
    if type(a) == "table" and type(b) == "table" then return a[1] == b[1] and a[2] == b[2] end
    return a == b
end

local function currentValue(reader, option)
    if option.current_func then
        local value = option.current_func()
        if value ~= nil then return value end
    end
    return reader.document.configurable[option.name]
end

-- The same two steps KOReader's bottom menu takes for a tap.
local function choose(reader, option, value, arg)
    reader:handleEvent(Event:new("ConfigChange", option.name, value))
    if option.event then reader:handleEvent(Event:new(option.event, arg)) end
end

local function usable(reader, option)
    return not option.enabled_func or option.enabled_func(reader.document.configurable, reader.document) and true or false
end

local function shown(reader, option)
    return option.show ~= false
        and (not option.show_func or option.show_func(reader.document.configurable, reader.document) and true or false)
end

local function choiceName(option, i)
    local names = option.labels or type(option.toggle) == "table" and option.toggle
    local name = names and names[i] or nil
    if name == nil then
        name = option.values[i]
        if type(name) == "table" then name = name[1] end
    end
    name = tostring(name)
    return (name:gsub("^%l", string.upper))
end

local function valueText(reader, option)
    local value = currentValue(reader, option)
    for i, candidate in ipairs(option.values) do
        if same(candidate, value) then return choiceName(option, i) end
    end
    if type(value) == "table" then return tostring(value[1]) end
    return value ~= nil and tostring(value) or ""
end

-- The place in an ordered list that is nearest to a value.
local function nearest(list, value)
    local best, distance = 1, math.huge
    for i, candidate in ipairs(list) do
        local away = math.abs(candidate - value)
        if away < distance then best, distance = i, away end
    end
    return best
end

-- The next value up (1) or down (-1). A value between two steps goes to the nearest one that way.
local function stepFrom(list, value, direction)
    if direction > 0 then
        for i = 1, #list do if list[i] > value + 0.001 then return list[i] end end
    else
        for i = #list, 1, -1 do if list[i] < value - 0.001 then return list[i] end end
    end
end

local SIZES = { 12, 14, 16, 18, 20, 22, 24, 26, 28, 30, 34, 38, 44, 50, 60, 72 }

local STEPS = {
    -- Books whose text can flow
    font_size = { title = "Text size", list = SIZES, text = function(v) return string.format("%g", v) end },
    line_spacing = { title = "Line spacing", text = function(v) return string.format("%d%%", v) end },
    h_page_margins = { title = "Side margins", pair = true, text = function(v, list) return string.format("%d of %d", nearest(list, v), #list) end },
    font_base_weight = { title = "Boldness", text = function(v) return v == 0 and "0" or string.format("%+g", v) end },
    -- PDFs and comics
    contrast = { title = "Contrast", text = function(v) return string.format("%g", v) end },
    kopt_font_size = { title = "Text size", name = "font_size", text = function(v) return string.format("%d%%", math.floor(v * 100 + 0.5)) end },
}

-- Plainer names for the less-used options. Anything not listed keeps KOReader's name.
local PLAIN = {
    visible_pages = "Two columns", t_page_margin = "Top margin", b_page_margin = "Bottom margin",
    sync_t_b_page_margins = "Same top and bottom margin", view_mode = "Turn pages or scroll",
    block_rendering_mode = "Layout style", render_dpi = "Image and layout scale",
    word_spacing = "Space between words", word_expansion = "Stretch words to fit", font_gamma = "Darkness",
    font_hinting = "Letter sharpening", font_kerning = "Letter fitting", status_line = "Second status bar, at the top",
    embedded_css = "Use the book's own style", embedded_fonts = "Use the book's own fonts",
    smooth_scaling = "Picture quality", nightmode_images = "Invert pictures at night",
    page_scroll = "Turn pages or scroll", trim_page = "Crop margins", page_margin = "Margin", text_wrap = "Reflow text",
    white_threshold = "Whiten the background", page_opt = "Remove watermark", quality = "Quality",
}

-- Options that have a place of their own, so "More options" leaves them out.
local PLACED = {
    rotation_mode = true, font_size = true, font_fine_tune = true, line_spacing = true, h_page_margins = true, font_base_weight = true,
}
local PLACED_PDF = {
    rotation_mode = true, font_size = true, font_fine_tune = true, contrast = true, trim_page = true, page_scroll = true, text_wrap = true,
}

-- Most of the Kindle's fonts are for other scripts, or too fancy for a whole book.
-- These are listed first; the rest are one tap further on.
local READING_FONTS = {
    "Bookerly", "Amazon Ember", "Amazon Ember Serif", "Atkinson Hyperlegible Next", "Baskerville", "PMN Caecilia LT", "Futura Medium",
    "Helvetica Neue LT 65 Kindle Medium", "Literata", "Noto Serif", "OpenDyslexic", "Palatino",
}

local FITS = {
    { "page", "Whole page" }, { "pagewidth", "Page width" }, { "pageheight", "Page height" },
    { "content", "Whole page, no margins" }, { "contentwidth", "Text width" }, { "contentheight", "Text height" },
}

local ALIGN = {
    { "As the book has it", "The book's" },
    { "Straight on both sides", "Both sides", "text_align_most_justify", "text_align_all_justify" },
    { "Straight on the left only", "Left only", "text_align_most_left", "text_align_all_left" },
}

-- ---------------------------------------------------------------------------
-- The pop-up
-- ---------------------------------------------------------------------------

local open_win

local function build(reader, first_page)
    local SUI = require("engines/sui_window")
    local SUIStyle = require("features/sui_style")
    local Font = require("ui/font")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local HorizontalSpan = require("ui/widget/horizontalspan")
    local TextWidget = require("ui/widget/textwidget")
    SUIStyle.ICON.reader_text = SUIStyle.ICON.reader_text or "\u{F031}" -- the letter A

    local win, broken
    local paged = reader.paging ~= nil

    local function alive() return liveReader() == reader and reader.document ~= nil end

    local function repaint(ctx)
        if win:isOpen() then ctx.repaint() end
    end

    -- Close first, then act: what opens next must not lie under the pop-up.
    local function leave(what, func)
        win:close()
        UIManager:nextTick(function() safely(what, func) end)
    end

    local function send(name, ...)
        local event = Event:new(name, ...)
        return function() reader:handleEvent(event) end
    end

    -- Changes waiting for the tapping to stop -----------------------------------

    local waiting = {}

    local function applyWaiting()
        local due = waiting
        waiting = {}
        if not alive() then return end
        for _, change in pairs(due) do
            safely(change.option.name, choose, reader, change.option, change.value, change.value)
        end
    end

    local function applySoon(option, value)
        waiting[option.name] = { option = option, value = value }
        UIManager:unschedule(applyWaiting)
        UIManager:scheduleIn(APPLY_DELAY, applyWaiting)
    end

    local function applyNow()
        UIManager:unschedule(applyWaiting)
        applyWaiting()
    end

    -- Rows --------------------------------------------------------------------

    local function row(ctx, opts)
        opts.inner_w = ctx.inner_w
        -- Sideways there is less height; without second lines every row still fits on one page.
        if Screen:getWidth() > Screen:getHeight() then opts.subtitle = nil end
        local tap = opts.on_tap
        if tap then opts.on_tap = function() safely(opts.title, tap) end end
        return SUI.ListRow(opts)
    end

    -- SimpleUI's framed icons make a row a third taller. Plain ones leave room for more rows.
    local function icon(name)
        return { left_widget = CenterContainer:new{ dimen = Geom:new{ w = px(64), h = px(56) },
            TextWidget:new{ text = SUIStyle.icon(name), face = Font:getFace(SUIStyle.FACE_ICONS, 22) } } }
    end

    local function link(ctx, title, value, on_tap, more)
        local opts = more or {}
        opts.title, opts.right_value, opts.on_tap = title, value, on_tap
        opts.show_chevron = true
        return row(ctx, opts)
    end

    local function to(ctx, page) return function() ctx.push(page) end end

    local function switch(ctx, title, on, toggle, more)
        local opts = more or {}
        opts.title, opts.right_widget = title, Switch:new{ on = on and true or false }
        opts.on_tap = function()
            safely(title, toggle)
            repaint(ctx)
        end
        return row(ctx, opts)
    end

    local function stepper(ctx, key, more)
        local step = STEPS[key]
        local option = findOption(reader, step.name or key)
        local list = step.list or option.values
        if step.pair then
            list = {}
            for i, pair in ipairs(option.values) do list[i] = pair[1] end
        end
        local pending = waiting[option.name]
        local value
        if pending then value = pending.value else value = currentValue(reader, option) end
        if type(value) == "table" then value = value[1] end
        local enabled = usable(reader, option)

        local function button(direction)
            local target = enabled and stepFrom(list, value, direction)
            local face = Round:new{ plus = direction > 0, enabled = target and true or false }
            if not target then return face end
            return SUI.Input.tapable(face, { on_tap = function()
                safely(step.title, applySoon, option, step.pair and { target, target } or target)
                repaint(ctx)
            end }, nil, { hit = { left = px(16), right = px(16), top = px(20), bottom = px(20) } })
        end

        local opts = more or {}
        opts.title, opts.enabled = step.title, enabled
        opts.right_widget = HorizontalGroup:new{ align = "center",
            button(-1),
            CenterContainer:new{
                dimen = Geom:new{ w = px(150), h = px(84) },
                TextWidget:new{ text = step.text(value, list), face = Font:getFace("cfont", 18), bold = true, max_width = px(146),
                    fgcolor = enabled and BLACK or GREY },
            },
            button(1),
        }
        return row(ctx, opts)
    end

    local function slider(ctx, title, min, max, value, set, more)
        local SUISlider = require("engines/sui_slider")
        local opts = more or {}
        opts.title = title
        opts.right_widget = SUISlider:new{
                width = math.floor(ctx.inner_w * 0.56), height = px(56), min = min, max = max, value = value,
                face = Font:getFace("cfont", 14),
                format = function(v) return string.format("%d%%", math.floor((v - min) / (max - min) * 100 + 0.5)) end,
                on_change = function(v) safely(title, set, v) end,
        }
        return row(ctx, opts)
    end

    -- Every option of KOReader's bottom menu that is not placed elsewhere, as one row.
    local function optionRow(ctx, option)
        local title = PLAIN[option.name] or option.name_text_func and option.name_text_func(reader.document.configurable)
            or option.name_text or option.name
        local can = usable(reader, option)
        local function pick(i)
            applyNow()
            choose(reader, option, option.values[i], option.args and option.args[i])
        end
        local names = type(option.toggle) == "table" and option.toggle
        local on_off = names and #option.values == 2 and tostring(names[1]):lower() == "off" and tostring(names[2]):lower() == "on"
        if on_off then
            local on = same(currentValue(reader, option), option.values[2])
            return row(ctx, { title = title, enabled = can, right_widget = Switch:new{ on = on },
                on_tap = can and function()
                    pick(on and 1 or 2)
                    repaint(ctx)
                end or nil })
        end
        return link(ctx, title, valueText(reader, option), can and function()
            ctx.push("choices", { title = title, option = option, pick = pick })
        end or nil, { enabled = can })
    end

    -- KOReader menu entries as rows. The entries expect the menu they came from.
    local function menuRows(ctx, items)
        local menu = setmetatable({
            updateItems = function() repaint(ctx) end,
            closeMenu = function() win:close() end,
        }, { __index = function() return function() end end })
        local rows = {}
        for _, item in ipairs(items or {}) do
            local title = item.text_func and item.text_func() or item.text
            if title and not item.tap_input and not item.tap_input_func then
                local can = not item.enabled_func or item.enabled_func() and true or false
                local checked
                if item.checked_func then checked = item.checked_func() and true or false end
                local sub = item.sub_item_table_func or item.sub_item_table
                local held = item.hold_callback
                local mark
                if item.radio and not sub then mark = checked end
                rows[#rows + 1] = row(ctx, {
                    title = title, enabled = can, show_chevron = sub ~= nil,
                    radio = item.radio, checked = mark,
                    right_widget = checked ~= nil and not item.radio and not sub and Switch:new{ on = checked } or nil,
                    on_hold = can and held and function() safely(title, held, menu, item) end or nil,
                    on_tap = can and function()
                        if sub then
                            ctx.push("list", { title = title, items_func = function() return type(sub) == "function" and sub() or sub end })
                            return
                        end
                        local callback = item.callback_func and item.callback_func() or item.callback
                        if not callback then return end
                        -- KOReader closes its menu for entries that are not a choice.
                        if checked == nil and not item.keep_menu_open then
                            leave(title, function() callback(menu) end)
                            return
                        end
                        safely(title, callback, menu)
                        repaint(ctx)
                    end or nil,
                })
            end
        end
        return rows
    end

    -- The entries a part of KOReader or a plugin adds to the menu.
    local function menuEntry(owner, id)
        if not owner or not owner.addToMainMenu then return nil end
        local menu = {}
        safely(id .. " menu", owner.addToMainMenu, owner, menu)
        return menu[id]
    end

    local function pushMenu(ctx, title, owner, id)
        return function()
            ctx.push("list", { title = title, items_func = function()
                local entry = menuEntry(owner, id)
                return entry and (entry.sub_item_table_func and entry.sub_item_table_func() or entry.sub_item_table)
            end })
        end
    end

    -- Starts a new page after every few rows, so a list never hides the book.
    local function short(rows)
        for i = SHORT_LIST + 1, #rows, SHORT_LIST do rows[i].force_new_page = true end
        return rows
    end

    local function fitName()
        local mode = reader.zooming and reader.zooming.zoom_mode
        for _, fit in ipairs(FITS) do if fit[1] == mode then return fit[2] end end
        return "Custom"
    end

    -- KOReader keeps this among its style tweaks, in a mild and a strong form each.
    local function alignTweaks()
        local ids = {}
        for i = 2, #ALIGN do ids[#ids + 1], ids[#ids + 2] = ALIGN[i][3], ALIGN[i][4] end
        return ids
    end

    local function align()
        for i = 2, #ALIGN do
            if reader.styletweak:isTweakEnabled(ALIGN[i][3]) or reader.styletweak:isTweakEnabled(ALIGN[i][4]) then return i end
        end
        return 1
    end

    local function setAlign(i)
        if align() == i then return end
        local tweak = reader.styletweak
        applyNow()
        if i > 1 then
            -- Naming the others as clashes turns them off in the same step.
            tweak:onToggleStyleTweak({ ALIGN[i][3], true }, { conflicts_with = alignTweaks() }, true)
            return
        end
        for _, id in ipairs(alignTweaks()) do tweak:onToggleStyleTweak({ id, false }, {}, true) end
    end

    local function whereabouts()
        local page, count = reader:getCurrentPage(), reader.document:getPageCount()
        return page and count and string.format("%d of %d", page, count) or nil
    end

    local function askForNewBooks()
        UIManager:show(require("ui/widget/confirmbox"):new{
            text = "Open every new book with this book's font, size, spacing and style?\n\nBooks you have already opened keep their own.",
            ok_text = "Use for new books",
            ok_callback = function()
                safely("saving defaults", function()
                    applyNow()
                    reader.menu:saveDocumentSettingsAsDefault()
                    UIManager:show(require("ui/widget/notification"):new{ text = "New books will look like this one." })
                end)
            end,
        })
    end

    -- A row that closes the pop-up and opens something of KOReader's.
    local function open(title, value, event, ctx, more)
        return link(ctx, title, value, function() leave(title, send(event)) end, more)
    end

    local function brightness(ctx)
        local powerd = Device:getPowerDevice()
        return slider(ctx, "Brightness", powerd.fl_min, powerd.fl_max, powerd:frontlightIntensity(),
            function(v) powerd:setIntensity(v) end, icon("brightness"))
    end

    -- Pages --------------------------------------------------------------------

    local pages = {}

    function pages.__root__(ctx)
        local rows = {}
        if paged then
            rows[1] = link(ctx, "Page fit", fitName(), to(ctx, "fit"), icon("layout"))
        else
            rows[1] = stepper(ctx, "font_size", icon("reader_text"))
        end
        if Device:hasFrontlight() then rows[#rows + 1] = brightness(ctx) end
        rows[#rows + 1] = open("Contents", nil, "ShowToc", ctx, icon("list"))
        rows[#rows + 1] = open("Go to page", whereabouts(), "ShowGotoDialog", ctx, icon("book_open"))
        rows[#rows + 1] = open("Search this book", nil, "ShowFulltextSearchInput", ctx, icon("search"))
        rows[#rows + 1] = link(ctx, paged and "Page and screen" or "Text and screen", nil, to(ctx, "text"), icon("description"))
        rows[#rows + 1] = link(ctx, "Bookmarks and more", nil, to(ctx, "more"), icon("bookmark"))
        return rows
    end

    function pages.text(ctx)
        local rows
        if paged then
            rows = {
                link(ctx, "Crop margins", valueText(reader, findOption(reader, "trim_page")), to(ctx, "crop")),
                stepper(ctx, "contrast"),
                optionRow(ctx, findOption(reader, "page_scroll")),
            }
        else
            rows = {
                link(ctx, "Font", reader.font and reader.font.font_face, to(ctx, "font")),
                stepper(ctx, "line_spacing"),
                stepper(ctx, "h_page_margins"),
                stepper(ctx, "font_base_weight"),
            }
        end
        rows[#rows + 1] = switch(ctx, "Night mode", Screen.night_mode, function() UIManager:broadcastEvent(Event:new("ToggleNightMode")) end)
        if Device:hasNaturalLight() then
            local powerd = Device:getPowerDevice()
            rows[#rows + 1] = slider(ctx, "Warmth", powerd.fl_warmth_min, powerd.fl_warmth_max, powerd:toNativeWarmth(powerd:frontlightWarmth()),
                function(v) powerd:setWarmth(powerd:fromNativeWarmth(v)) end)
        end
        rows[#rows + 1] = link(ctx, "More options", nil, to(ctx, "options"))
        return rows
    end

    function pages.fit(ctx)
        local rows = {}
        for i, fit in ipairs(FITS) do
            rows[i] = row(ctx, { title = fit[2], radio = true, checked = reader.zooming.zoom_mode == fit[1],
                on_tap = function()
                    reader:handleEvent(Event:new("SetZoomMode", fit[1]))
                    repaint(ctx)
                end })
        end
        return rows
    end

    function pages.crop(ctx)
        local option = findOption(reader, "trim_page")
        local names = { [0] = "Draw the edges yourself", "Automatic", "Automatic, inside an area you draw", "Off" }
        local rows = {}
        for i, value in ipairs(option.values) do
            rows[i] = row(ctx, { title = names[value] or choiceName(option, i), radio = true, checked = currentValue(reader, option) == value,
                on_tap = function()
                    -- Drawing the edges needs the whole screen.
                    if value == 0 or value == 2 then
                        leave("crop", function() choose(reader, option, value, option.args[i]) end)
                    else
                        choose(reader, option, value, option.args[i])
                        repaint(ctx)
                    end
                end })
        end
        return rows
    end

    -- KOReader adds marks after some names, such as a star for the usual font.
    local function readingPlace(name)
        for i, wanted in ipairs(READING_FONTS) do
            if name:sub(1, #wanted) == wanted and not name:sub(#wanted + 1):find("^ ?%w") then return i end
        end
    end

    -- While fonts are being tried out, the one you came from and your usual one stay in
    -- the short list, and no row moves.
    local kept, kept_known = {}, false
    local function fontPage(ctx, everything)
        local entry = menuEntry(reader.font, "change_font")
        local main, others, settings, by_name = {}, {}, {}, {}
        local function nameOf(item) return ((item.text_func and item.text_func() or item.text):gsub("  .*$", "")) end
        local function keep(name, first)
            for _, known in ipairs(kept) do if known == name then return end end
            table.insert(kept, first and 1 or #kept + 1, name)
        end
        for _, item in ipairs(entry and entry.sub_item_table_func() or {}) do
            if not item.radio then
                settings[#settings + 1] = item
            else
                local text = item.text_func and item.text_func() or item.text
                local place, name = readingPlace(text), nameOf(item)
                if not everything then
                    by_name[name] = item
                    if item.checked_func() and not (kept_known and place) then keep(name, not kept_known) end
                    if text:find("★", 1, true) and not (kept_known and place) then keep(name) end
                end
                if place then
                    main[#main + 1] = { place = place + #main / 1000, item = item }
                else
                    others[#others + 1] = item
                end
            end
        end
        table.sort(main, function(a, b) return a.place < b.place end)
        local fonts, on_top = {}, {}
        if not everything then
            kept_known = true
            for _, name in ipairs(kept) do
                if by_name[name] then
                    fonts[#fonts + 1] = by_name[name]
                    on_top[by_name[name]] = true
                end
            end
            for _, found in ipairs(main) do if not on_top[found.item] then fonts[#fonts + 1] = found.item end end
            for i = #others, 1, -1 do if on_top[others[i]] then table.remove(others, i) end end
        end
        -- With hardly any of them present, a short list would only hide the others.
        local split = #main >= 3 and #others > 0
        if everything or not split then for _, item in ipairs(others) do fonts[#fonts + 1] = item end end

        local rows = {}
        for i, item in ipairs(fonts) do
            -- Only the page on show loads its fonts: loading all of them takes too long.
            local sample = math.ceil(i / SHORT_LIST) == win._current_page and item.font_func
                and safely("font sample", item.font_func, 20)
            rows[i] = row(ctx, {
                title = item.text_func and item.text_func() or item.text, radio = true, checked = item.checked_func() and true or false,
                right_widget = sample and HorizontalGroup:new{ align = "center",
                    TextWidget:new{ text = "Abcg", face = sample, forced_height = px(60), forced_baseline = px(44), max_width = px(200) },
                    HorizontalSpan:new{ width = px(24) },
                } or nil,
                on_tap = function()
                    applyNow()
                    item.callback()
                    repaint(ctx)
                end,
                on_hold = item.hold_callback and function()
                    safely("default font", item.hold_callback, { updateItems = function() repaint(ctx) end })
                end or nil,
            })
        end
        if not everything then
            if split then rows[#rows + 1] = link(ctx, "Other fonts", tostring(#others), to(ctx, "fonts")) end
            for _, extra in ipairs(menuRows(ctx, settings)) do rows[#rows + 1] = extra end
        end
        return short(rows)
    end

    function pages.font(ctx) return fontPage(ctx) end
    function pages.fonts(ctx) return fontPage(ctx, true) end

    function pages.options(ctx)
        local rows, placed = {}, paged and PLACED_PDF or PLACED
        if not paged then
            rows[1] = link(ctx, "Alignment", ALIGN[align()][2], to(ctx, "align"))
            rows[2] = link(ctx, "Use for new books", nil, askForNewBooks)
        else
            rows[1] = optionRow(ctx, findOption(reader, "text_wrap"))
            rows[2] = stepper(ctx, "kopt_font_size")
        end
        for _, tab in ipairs(reader.config.options) do
            for _, option in ipairs(tab.options) do
                if not placed[option.name] and option.event ~= "DefineZoom" and type(option.values) == "table" and #option.values > 0 and shown(reader, option) then
                    rows[#rows + 1] = safely(option.name, optionRow, ctx, option)
                end
            end
        end
        if not paged then
            rows[#rows + 1] = link(ctx, "Style changes", nil, pushMenu(ctx, "Style changes", reader.styletweak, "style_tweaks"))
        end
        rows[#rows + 1] = link(ctx, "Exact values", nil, function() leave("KOReader's text menu", send("ShowConfigMenu")) end)
        return short(rows)
    end

    function pages.align(ctx)
        local rows = {}
        for i, entry in ipairs(ALIGN) do
            rows[i] = row(ctx, { title = entry[1], radio = true, checked = align() == i, on_tap = function()
                setAlign(i)
                repaint(ctx)
            end })
        end
        return rows
    end

    function pages.choices(ctx)
        local params = ctx.current().params
        local rows = {}
        for i, value in ipairs(params.option.values) do
            rows[i] = row(ctx, { title = choiceName(params.option, i), radio = true, checked = same(currentValue(reader, params.option), value),
                on_tap = function()
                    params.pick(i)
                    repaint(ctx)
                end })
        end
        return short(rows)
    end

    function pages.more(ctx)
        local rows = {
            switch(ctx, "Bookmark this page", reader.bookmark:isPageBookmarked(), function() reader.bookmark:onToggleBookmark() end),
            open("Bookmarks and highlights", nil, "ShowBookmark", ctx),
            open("Look through pages", nil, "ShowPageBrowser", ctx),
            row(ctx, { title = "Rotate screen", on_tap = function()
                leave("rotating", function()
                    local mode = Screen:getRotationMode()
                    UIManager:broadcastEvent(Event:new("SetRotationMode", mode % 2 == 0 and mode + 1 or mode - 1))
                end)
            end }),
            link(ctx, "Page number and progress", nil,
                pushMenu(ctx, "Page number and progress", reader.view and reader.view.footer, "status_bar")),
        }
        local names = menuEntry(reader.whoswhere, "whoswhere")
        if names and names.sub_item_table then
            rows[#rows + 1] = link(ctx, "Who's Where", nil, pushMenu(ctx, "Who's Where", reader.whoswhere, "whoswhere"))
        end
        rows[#rows + 1] = link(ctx, "Other settings", nil, to(ctx, "other"))
        return rows
    end

    function pages.other(ctx)
        local rows = {}
        rows[#rows + 1] = link(ctx, "Page turning", nil, function()
            ctx.push("list", { title = "Page turning", items_func = function()
                return dofile("frontend/ui/elements/page_turns.lua").sub_item_table
            end })
        end)
        rows[#rows + 1] = link(ctx, "Kindle settings", nil, function()
            leave("Kindle settings", function()
                local library = liveLibrary()
                local plugin = library and (library._simpleui_plugin or library.simpleui) or reader.simpleui
                require("features/sui_quickactions").execute("sui_settings", { plugin = plugin, fm = library })
            end)
        end)
        rows[#rows + 1] = link(ctx, "All KOReader options", nil, function()
            leave("KOReader's menu", function() reader.menu:onShowMenu() end)
        end)
        return rows
    end

    function pages.list(ctx)
        return short(menuRows(ctx, ctx.current().params.items_func()))
    end

    -- A page that fails must still offer a way on, never an empty box.
    local screens = {}
    for id, builder in pairs(pages) do
        screens[id] = function(ctx)
            local ok, rows = pcall(builder, ctx)
            if ok and #rows > 0 then return rows end
            logger.warn("reader-settings: page", id, "failed:", rows)
            if id == "__root__" then broken = true end
            return { row(ctx, { title = "KOReader's menu", subtitle = "This page could not be shown", show_chevron = true,
                on_tap = function() leave("KOReader's menu", function() reader.menu:onShowMenu() end) end }) }
        end
    end

    win = SUI:new{
        name = "reader_settings",
        title = "Reading",
        icon = "book_open",
        screens = screens,
        screen_titles = {
            __root__ = "Reading", text = paged and "Page and screen" or "Text and screen", fit = "Page fit", crop = "Crop margins",
            font = "Font", fonts = "Other fonts", options = "More options", align = "Alignment", more = "Bookmarks and more", other = "Other settings",
            list = SUI.paramsTitle("Reading"), choices = SUI.paramsTitle("Reading"),
        },
        nav_path = first_page and pages[first_page] and { { id = first_page } } or nil,
        auto_height_per_screen = true,
        on_close = function()
            if open_win == win then open_win = nil end
            applyNow()
            if paged then reader:handleEvent(Event:new("RestoreHinting")) end
        end,
    }

    -- SimpleUI keeps room for its dock, which is not there in a book. Without this
    -- the pop-up would sit above the middle.
    local rebuild = win._rebuildFrame
    function win:_rebuildFrame(...)
        self._bot_h_cache = 0
        -- Sideways, seven rows need more of the height than SimpleUI allows.
        if self._screen_w > self._screen_h then self._modal_max_h = math.max(self._modal_max_h, self._screen_h - px(40)) end
        rebuild(self, ...)
        local frame = self._modal_frame
        frame.overlap_offset = { frame.overlap_offset[1], math.floor((self._screen_h - frame.dimen.h) / 2) }
    end

    -- One dot for each page: with very many pages they would run off the sides.
    local dots = win._buildDotBar
    function win:_buildDotBar(count)
        local bar = dots(self, count)
        if bar._dot_sz and bar._dot_sz.w > self._inner_w then
            bar._dot.paintTo = function() end
            bar.ges_events.TapDot = nil
        end
        return bar
    end

    win:show()
    if broken then
        win:close()
        error("the first page could not be built")
    end
    return win
end

local function openPopup(first_page)
    if open_win then return true end
    local reader = liveReader()
    if not reader or not reader.document then return false end
    local ok, result = pcall(build, reader, first_page)
    if not ok then
        logger.warn("reader-settings: opening failed:", result)
        return false
    end
    open_win = result
    safely("getting ready", function()
        if reader.keyselection then reader.keyselection:stopHighlightIndicator(true) end
        if reader.paging then reader:handleEvent(Event:new("DisableHinting")) end
        reader:handleEvent(Event:new("HandledAsSwipe")) -- cancel any scroll the swipe began
    end)
    return true
end

-- ---------------------------------------------------------------------------
-- Opening it where KOReader's menus opened
-- ---------------------------------------------------------------------------

-- KOReader's own touch zones stay as they are, so page turning, links, the status
-- bar tap and corner gestures keep their places. Only what the menu zones do changes.
local function setup()
    require("apps/reader/readerui") -- loads its parts in their usual order
    local ReaderMenu = require("apps/reader/modules/readermenu")
    local ReaderConfig = require("apps/reader/modules/readerconfig")

    local function replace(class, name, wanted)
        local original = class[name]
        class[name] = function(self, ges)
            if wanted(self, ges) and openPopup() then return true end
            return original(self, ges)
        end
    end
    local function tapped(self) return self.activation_menu ~= "swipe" end
    local function pulled(direction)
        return function(self, ges) return self.activation_menu ~= "tap" and ges and ges.direction == direction end
    end
    replace(ReaderMenu, "onTapShowMenu", tapped)
    replace(ReaderMenu, "onSwipeShowMenu", pulled("south"))
    replace(ReaderConfig, "onTapShowConfigMenu", tapped)
    replace(ReaderConfig, "onSwipeShowConfigMenu", pulled("north"))

    function ReaderMenu.onShowReaderSettings(_, page) return openPopup(page) end

    -- After a change of text KOReader draws its status bar straight onto the screen,
    -- over anything in front of it. Whatever lies in front is drawn again on top.
    local widgetRepaint = UIManager.widgetRepaint
    function UIManager.widgetRepaint(self, widget, ...)
        widgetRepaint(self, widget, ...)
        local reader = open_win and liveReader()
        if not (reader and reader.view and widget and widget == reader.view.footer) then return end
        local above = false
        for _, entry in ipairs(self._window_stack) do
            above = above or entry.widget == open_win._wrapper
            if above then entry.widget:paintTo(Screen.bb, entry.x or 0, entry.y or 0) end
        end
    end

    -- A book can close or reload while the pop-up is open.
    local onCloseDocument = ReaderMenu.onCloseDocument
    function ReaderMenu.onCloseDocument(self, ...)
        if open_win then
            local win = open_win
            safely("closing with the book", win.close, win)
        end
        if onCloseDocument then return onCloseDocument(self, ...) end
    end
    logger.info("reader-settings: ready")
end

UIManager:nextTick(function() safely("setup", setup) end)
