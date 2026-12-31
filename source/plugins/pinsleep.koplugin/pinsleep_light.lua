--[[
A tap on the sleep picture turns the light on for 15 seconds.

Amazon's software locks the touchscreen as sleep starts and unlocks it on waking.
We unlock it again for the short time the Kindle is still running behind the
picture. Once it is about to suspend, KOReader stops running, so by then:
  - the light must be off, or it would stay on for the whole sleep;
  - the touchscreen must be locked again, as Amazon left it.
And once it wakes, the touchscreen must never be left locked.

The light is turned on through Amazon's power service, at the user's own level.
If it were set directly, the service would still think it was off, and on waking
would drop it to nothing and fade it back up. It is turned off directly, so that
the service keeps the user's level and restores it at once on waking.
]]
local Device = require("device")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")

local Light = {
    enabled = function() return false end, -- set by main.lua
    instant = function() return false end, -- set by main.lua
    seconds = 15,
    touch_file = "/proc/touch",
    armed = false,
    lit = false,
}

local ARM_AFTER = 2.5 -- seconds; Amazon locks touch and fades the light out first
local MAX_TAP = 0.8   -- seconds; a longer touch is probably a hand or a bag
-- The Kindle runs for 60 seconds after going to sleep, then gives about 5 seconds'
-- notice. We ask once for a little longer, and finish well before that runs out.
local EXTRA = 60
local DEFER = 75
local DIM_LEVEL = 400 -- of 2047, if the light was off before sleeping
local TRACKING_ID = 0x39

local levels = {} -- light file -> value from before sleep
local own_level = 0 -- the user's brightness, as the power service counts it
local asked_service = false -- once for each sleep
local pressed_at
local extended = false
local function readFile(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    return text
end

local function writeFile(path, value)
    local f = io.open(path, "w")
    if not f then return false end
    local ok = f:write(tostring(value))
    return f:close() and ok and true or false
end

local function powerState()
    local ok, state = pcall(function() return Device.powerd:getPowerdState() end)
    return ok and state or nil
end

local function rememberLevels()
    levels = {}
    asked_service = false
    local powerd = Device.powerd
    local ok, level = pcall(function() return powerd.lipc_handle:get_int_property("com.lab126.powerd", "flIntensity") end)
    own_level = ok and tonumber(level) or 0
    local on = false
    for _, list in ipairs({ powerd.fl_intensity_files or {}, powerd.warmth_intensity_files or {} }) do
        for _, path in ipairs(list) do
            levels[path] = tonumber(readFile(path)) or 0
            if levels[path] > 0 then on = true end
        end
    end
    if not on then
        for _, path in ipairs(powerd.fl_intensity_files or {}) do levels[path] = DIM_LEVEL end
    end
end

local function setLevels()
    for path, level in pairs(levels) do writeFile(path, level) end
end

-- Shortly after the service was asked: learn its levels for the next tap (ours may
-- have been read while the light was already fading), or do it ourselves.
local function checkLit()
    if not Light.lit then return end
    local on = false
    for path, level in pairs(levels) do
        local now = tonumber(readFile(path)) or 0
        if now > 0 then on = true end
        levels[path] = math.max(level, now)
    end
    if not on then setLevels() end
end

local function lightOff()
    UIManager:unschedule(checkLit)
    UIManager:unschedule(lightOff)
    if not Light.lit then return end
    Light.lit = false
    for path in pairs(levels) do writeFile(path, 0) end
end

local function lightOn()
    local state = powerState()
    if not Light.armed or not (state == "screenSaver" or extended and state == "readyToSuspend") then return end
    Light.lit = true
    if own_level > 0 and not asked_service then
        asked_service = true
        local ok = pcall(function() Device.powerd.lipc_handle:set_int_property("com.lab126.powerd", "flIntensity", own_level) end)
        if ok then UIManager:scheduleIn(0.3, checkLit) else setLevels() end
    else
        setLevels()
    end
    UIManager:unschedule(lightOff)
    UIManager:scheduleIn(Light.seconds, lightOff)
end

-- Stands in for KOReader's touch handling, which ignores everything while asleep.
-- KOReader puts its own handler back when it wakes.
local function onTouch(_, ev)
    if ev.code ~= TRACKING_ID then return end
    if ev.value ~= -1 then
        pressed_at = time.now()
    elseif pressed_at then
        local held = time.to_s(time.now() - pressed_at)
        pressed_at = nil
        if held <= MAX_TAP then
            local ok, err = pcall(lightOn)
            if not ok then logger.warn("pinsleep: light failed:", err) end
        end
    end
end

local function ignoreTouch() end

local function arm()
    if not Device.screen_saver_mode or powerState() ~= "screenSaver" then return end
    -- Not if KOReader is still listening to the screen itself.
    if not Device.input._abs_ev_handler then return end
    if not writeFile(Light.touch_file, "unlock") then
        logger.warn("pinsleep: cannot unlock the touchscreen")
        return
    end
    Light.armed = true
    extended = false
    pressed_at = nil
    Device.input.handleTouchEv = onTouch
end

local function disarm()
    UIManager:unschedule(arm)
    Light.armed = false
    if Device.input.handleTouchEv == onTouch then Device.input.handleTouchEv = ignoreTouch end
end

local beforeSuspend
beforeSuspend = function()
    local was_armed = Light.armed
    UIManager:unschedule(beforeSuspend)
    disarm()
    lightOff()
    -- Not if the user has just woken it: that would leave touch dead.
    if was_armed and powerState() ~= "active" then writeFile(Light.touch_file, "lock") end
end

-- Returns true only if the Kindle confirms that it will wait.
local function askForLonger()
    local ok, status = pcall(function()
        local lipc = Device.powerd.lipc_handle
        lipc:set_int_property("com.lab126.powerd", "deferSuspend", DEFER)
        return lipc:get_string_property("com.lab126.powerd", "status")
    end)
    local left = ok and type(status) == "string" and tonumber(status:match("Remaining time in this state: ([%d%.]+)"))
    return left and left > EXTRA + 5 or false
end

local function onReadyToSuspend()
    if Light.armed and not extended and askForLonger() then
        extended = true
        UIManager:scheduleIn(EXTRA, beforeSuspend)
        return
    end
    beforeSuspend()
end

-- In case our lock landed just after Amazon's unlock.
local function checkTouchWorks()
    if powerState() ~= "active" then return end
    local state = readFile(Light.touch_file)
    if state and state:find("is locked", 1, true) then
        logger.warn("pinsleep: touchscreen was still locked after waking, unlocking it")
        writeFile(Light.touch_file, "unlock")
    end
end

local function safely(func)
    local ok, err = pcall(func)
    if not ok then logger.warn("pinsleep: light:", err) end
end

--- Full light at once when waking ----------------------------------------------

-- On waking, Amazon's power service fades the light up over about 2.5 seconds.
-- Asking it for the user's own level as that starts makes it jump straight there.
local wake_level -- nil unless the light was on before sleep

local function lightProperty(name)
    local ok, value = pcall(function() return Device.powerd.lipc_handle:get_int_property("com.lab126.powerd", name) end)
    return ok and tonumber(value) or nil
end

local function rememberWakeLevel()
    wake_level = nil
    local level = lightProperty("flIntensity")
    -- With automatic brightness the level is Amazon's business.
    if level and level > 0 and lightProperty("flAuto") ~= 1 then wake_level = level end
end

local function askForWakeLevel()
    Device.powerd.lipc_handle:set_int_property("com.lab126.powerd", "flIntensity", wake_level)
end

-- Once more, in case the first came before the fade began. Not if the user has
-- already changed the brightness or gone back to sleep.
local function askAgain()
    if wake_level and powerState() == "active" and lightProperty("flIntensity") == wake_level then
        pcall(askForWakeLevel)
    end
    wake_level = nil
end

function Light.install()
    if Device._pinsleep_light then return end
    -- Only where the lock, the light and the sleep events are what we expect.
    if not (Device.intoScreenSaver and Device.outofScreenSaver and Device.readyToSuspend)
            or not (Device.powerd and Device.powerd.fl_intensity_files)
            or not (readFile(Light.touch_file) or ""):find("Touch is", 1, true) then
        return
    end
    Device._pinsleep_light = true

    local orig_into = Device.intoScreenSaver
    Device.intoScreenSaver = function(self, ...)
        local use = not self.screen_saver_mode and Light.enabled()
        if not self.screen_saver_mode then
            UIManager:unschedule(askAgain)
            wake_level = nil
            if Light.instant() then safely(rememberWakeLevel) end
        end
        if use then safely(rememberLevels) end
        local result = orig_into(self, ...)
        if use then UIManager:scheduleIn(ARM_AFTER, arm) end
        return result
    end

    local orig_ready = Device.readyToSuspend
    Device.readyToSuspend = function(self, ...)
        safely(onReadyToSuspend)
        return orig_ready(self, ...)
    end

    -- Waking: Amazon's software sets the light and unlocks touch by itself.
    local orig_out = Device.outofScreenSaver
    Device.outofScreenSaver = function(self, ...)
        if wake_level then
            safely(askForWakeLevel)
            UIManager:scheduleIn(0.3, askAgain)
        end
        safely(disarm)
        UIManager:unschedule(beforeSuspend)
        UIManager:unschedule(lightOff)
        UIManager:unschedule(checkLit)
        Light.lit = false
        local result = orig_out(self, ...)
        UIManager:scheduleIn(2, checkTouchWorks)
        return result
    end
end

return Light
