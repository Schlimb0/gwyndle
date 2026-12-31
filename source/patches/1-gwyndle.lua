-- Gwyndle's installer, first part. Does nothing unless an install or uninstall
-- was asked for, in the Gwyndle menu or with a file named gwyndle-uninstall in
-- the koreader folder. It runs this early because KOReader has not read its
-- settings yet, so they can be changed safely.
local logger = require("logger")
local core = loadfile("plugins/gwyndle.koplugin/gwyndle_core.lua")
if not core then
    -- Left behind by an uninstall that was cut short at its very last step.
    if not require("libs/libkoreader-lfs").attributes("gwyndle", "mode") then os.remove("patches/1-gwyndle.lua") end
    return
end
local ok, err = pcall(function() core().atStart(logger) end)
if not ok then logger.warn("gwyndle:", err) end
