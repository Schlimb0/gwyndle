-- Makes our sleep pictures fill the whole panel. KOReader itself would stop above
-- the nav-bar patch's strip and leave the bar's last image showing below.
-- If anything here fails, KOReader's own version of the picture is shown instead.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Geom = require("ui/geometry")
local logger = require("logger")
local Screen = Device.screen

local SleepScreen = {
    folder = nil, -- only pictures inside this folder are handled
    active = false,
}

-- Always fills the screen, as the user asked: the picture is zoomed about its
-- centre and whatever overhangs is cut off. The half pixel is there because
-- ImageWidget rounds down, which could leave a one-pixel gap at the edge.
function SleepScreen.scale(img_w, img_h, w, h)
    return math.max((w + 0.5) / img_w, (h + 0.5) / img_h)
end

local function isOurs(file)
    local folder = SleepScreen.folder
    return folder ~= nil and type(file) == "string" and file:sub(1, #folder + 1) == folder .. "/"
end

-- Opened and resized, ready to be drawn. Nil if the picture cannot be read.
local function makeImage(file)
    local ImageWidget = require("ui/widget/imagewidget")
    local picture = require("ui/renderimage"):renderImageFile(file, false)
    if not picture then return nil end
    local panel = Screen.full_bb or Screen.bb
    local w, h = panel:getWidth(), panel:getHeight()
    -- The sleep screen is always upright.
    if w > h then w, h = h, w end
    local image = ImageWidget:new{
        image = picture,
        image_disposable = true,
        width = w,
        height = h,
        scale_factor = SleepScreen.scale(picture:getWidth(), picture:getHeight(), w, h),
        alpha = true,
    }
    image:getSize() -- does the resizing now, not when it is drawn
    return image
end

--- The next picture, made ready while nobody is waiting -----------------------

local ready -- { file, dir, image }

local function dropReady()
    if ready then ready.image:free() end
    ready = nil
end

local function currentFolder()
    local settings = G_reader_settings
    if settings:readSetting("screensaver_type") ~= "random_image" or settings:isTrue("screensaver_cycle_images_alphabetically") then return nil end
    local dir = settings:readSetting("screensaver_dir")
    return isOurs(dir) and dir or nil
end

local function isFile(path)
    local f = io.open(path, "r")
    if f then f:close() end
    return f ~= nil
end

local function prepare()
    local dir = currentFolder()
    if ready and ready.dir == dir and isFile(ready.file) then return end
    dropReady()
    if not dir then return end
    local DocumentRegistry = require("document/documentregistry")
    local file = require("apps/filemanager/filemanagerutil").getRandomFile(dir, function(name)
        return not name:match("/%._[^/]*$") and DocumentRegistry:isImageFile(name)
    end, G_reader_settings:readSetting("screensaver_max_files") or 256)
    local image = file and makeImage(file)
    if image then ready = { file = file, dir = dir, image = image } end
end

-- If anything goes wrong, the picture is simply opened at bedtime, as before.
function SleepScreen.prepare()
    local ok, err = pcall(prepare)
    if not ok then logger.warn("pinsleep: could not get a picture ready:", err) end
end

local function prepareIn(seconds)
    local UIManager = require("ui/uimanager")
    UIManager:unschedule(SleepScreen.prepare)
    UIManager:scheduleIn(seconds, SleepScreen.prepare)
end

local function takeOver(saver)
    local widget = saver.screensaver_widget
    if not widget or not widget[1] then return false end
    local panel = Screen.full_bb or Screen.bb
    local w, h = panel:getWidth(), panel:getHeight()
    local image
    if ready and ready.file == saver.image_file then
        image, ready = ready.image, nil
    else
        image = makeImage(saver.image_file)
    end
    if not image then return false end
    widget[1].dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    widget.paintTo = function(this)
        this.dimen = this[1].dimen
        panel:paintRect(0, 0, w, h, Blitbuffer.COLOR_BLACK)
        image:paintTo(panel, 0, 0)
    end
    local orig_onCloseWidget = widget.onCloseWidget
    widget.onCloseWidget = function(this, ...)
        SleepScreen.active = false
        image:free()
        return orig_onCloseWidget(this, ...)
    end
    return true
end

function SleepScreen.install()
    local Screensaver = require("ui/screensaver")
    if Screensaver._pinsleep_installed then return end
    Screensaver._pinsleep_installed = true

    -- KOReader picks a picture at random here. Ours was picked the same way, earlier.
    local orig_setup = Screensaver.setup
    Screensaver.setup = function(self, ...)
        local result = orig_setup(self, ...)
        if ready and self.screensaver_type == "random_image" and isOurs(self.image_file) then
            if ready.dir == currentFolder() and isFile(ready.file) then
                self.image_file = ready.file
            else
                dropReady()
            end
        end
        return result
    end
    prepareIn(20) -- once starting up is over

    local orig_show = Screensaver.show
    Screensaver.show = function(self, ...)
        local ours = self.ui and self.screensaver_type == "random_image" and isOurs(self.image_file)
            and not self.show_message and not self.overlay_message
        SleepScreen.active = ours and true or false
        local result = orig_show(self, ...)
        if ours then
            local ok, done = pcall(takeOver, self)
            if not ok or not done then
                SleepScreen.active = false
                logger.warn("pinsleep: showing the picture the plain way:", ok and "unreadable" or done)
            end
            prepareIn(6) -- the Kindle is still running, with nothing to do
        end
        return result
    end

    -- A full refresh covers KOReader's area only, so widen it while asleep.
    local orig_refreshFullImp = Screen.refreshFullImp
    Screen.refreshFullImp = function(self, x, y, w, h, dither)
        if SleepScreen.active and self.full_bb and w >= self:getWidth() and h >= self:getHeight() then
            x, y, w, h = 0, 0, self.full_bb:getWidth(), self.full_bb:getHeight()
        end
        return orig_refreshFullImp(self, x, y, w, h, dither)
    end
end

return SleepScreen
