-- coverframe: full-screen cover slideshow for Kobo (KOReader plugin)
-- Awake-mode slideshow. Images are pre-sized to the screen (1264x1680)
-- by tools/prepare_covers.py, so this plugin only displays and rotates them.
-- v0.2: auto-start on launch + dispatcher actions. v0.3: menu-settable interval.
-- v0.4: prevent device standby/suspend while the slideshow is running.
-- v0.5: auto-import high-res covers (N3_FULL) that the stock UI generated
-- for newly bought/opened books, converting them on-device into covers/.
-- v0.6: fix menu placement. sorting_hint "tools" matches no menu item id in
-- current KOReader, so the sorter silently dropped the entry. Register the
-- key in the menu order tables directly, and use hint "more_tools" as fallback.
-- v0.7: center tap opens a control menu instead of exiting (Next/Prev,
-- order: sequential/random, series filter by subfolder, Exit, Reboot).
-- v0.8: auto-file imported covers into their series folder, looked up by
-- image id in a throwaway copy of the Kobo library database (read via
-- KOReader's bundled lua-ljsqlite3, the same binding statistics uses).
-- v0.9: remove stale root duplicates of books already filed in a series
-- folder (older versions left one copy in each place).
-- v0.10: control menu docks at the top of the screen (custom panel)
-- instead of a centered dialog.
-- v0.11: fix Exit (defer stop until the menu is gone; force a full repaint
-- in stop) and Reboot (current KOReader uses UIManager.reboot_action).
-- v0.12-v0.15: menu registration diagnostics (debug file in covers/).
-- v0.16: root cause of the missing main-menu entry found: in the switch
-- interval loop, the loop variable "_" shadowed the gettext function,
-- so addToMainMenu died on its first iteration and KOReader silently
-- dropped the entry. Fixed by renaming the loop variable. Also added
-- Sleep (control panel + main menu).
-- v0.17: Sleep hardening after a cross-check with Claude and the
-- v2026.03 sources: allowStandby() asserts on a prevent/allow
-- mismatch, so the standby block is now paired via a flag; the
-- RequestSuspend event is broadcast (sendEvent would not reach the
-- app's power handler under the frame widget); onSuspend parks the
-- rotation timer and onResume restarts it; the v0.14 probe menu
-- entry is removed.
-- v0.18: field results from v0.16 confirmed both Sleep failure
-- modes (first press no-op via sendEvent, second press crashed on
-- the allowStandby assert). Suspend now calls UIManager:suspend()
-- directly, with the broadcast as fallback. The main-menu entry
-- starts the slideshow immediately (no submenu); the settings
-- (Stop, Sleep, auto-start, interval, import) moved to a separate
-- "Cover Frame settings" entry right below it.
-- v0.19: field result for v0.18: suspend works, but only the
-- power button (on the back, hard to press with the sleep cover
-- folded over it) wakes the device; the side page-turn buttons
-- do not. Sleep now uses Device:standby() (light sleep, wakes on
-- any input including the side buttons), falling back to deep
-- suspend when standby is unavailable or Wi-Fi is on.
-- v0.20: field result for v0.19: Sleep still ended in deep
-- suspend (the "Sleeping" screensaver stayed on screen and the
-- side buttons did not wake), so the standby path never engaged
-- on this device. Sleep while framing is now "lights-out": the
-- frontlight turns off and rotation parks, but the device stays
-- awake, so any tap or key press (side buttons included) brings
-- the frame back. The kernel paths remain for the not-framing
-- case, and deep suspend is a separate "Deep sleep" action.
-- v0.21: Sleep / Deep sleep now run only after the menu has been
-- put away: the panel buttons stash a pending action that
-- onMenuClosed executes via nextTick, and the main-menu items
-- defer via nextTick as well (the main menu closes after the
-- item callback returns).
-- v0.22: field result for v0.21: with Sleep the menu stayed on
-- screen. The deferred action now forces a full repaint (and
-- flushes it) before running, so the panel is really erased
-- from the e-ink first; debug lines trace the flow.
-- v0.23: field result for v0.22: "Import new covers" crashed
-- KOReader ("Don't panic!"). crash.log gave the cause, and it was
-- NOT native: DataStorage:getCacheDir() does not exist in
-- KOReader v2026.03, and openSeriesLookup called it outside any
-- pcall (old main.lua:555), so the Lua error propagated out of
-- the menu callback and killed KOReader. Worse, init wraps the
-- startup import in pcall, so the same error was silently
-- swallowed there: auto-import had been failing at this line on
-- every launch since v0.8 (which is why a newly bought book's
-- cover never showed up). Fixes: use getDataDir() .. "/cache"
-- (the idiom convertCover already used), wrap the whole series
-- lookup in pcall so any failure falls back to root filing, and
-- wrap the menu callback's import in pcall, showing the error
-- in an InfoMessage instead of crashing. Import also logs each
-- stage to the debug file (open / write / close per stage, so
-- the last line names the stage that was running). As a safety
-- measure the default import path no longer touches the still
-- unverified RenderImage / BlitBuffer conversion either: the
-- N3_FULL JPEG is copied as-is to auto-<id>.jpg (FrameWidget's
-- ImageWidget scales by width/height, so display still works).
-- The old conversion survives only behind the
-- "convert_on_device" setting (default false) and still writes
-- auto-<id>.png.
--
-- Controls while the frame is shown:
--   tap right third  -> next cover
--   tap left third   -> previous cover
--   tap center third -> open the control menu

local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local ImageWidget = require("ui/widget/imagewidget")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local LuaSettings = require("luasettings")
local Screen = require("device").screen
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local BlitBuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local FFIUtil = require("ffi/util")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local RenderImage = require("ui/renderimage")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local _ = require("gettext")

-- Register "coverframe" in KOReader's menu order tables so the entry is
-- placed deterministically in the Tools tab (right after Calibre).
-- Without this, the entry is an "orphan" and only the sorting_hint applies.
-- DIAG records what actually happened, for the debug file written in init.
local DIAG = {}
local function insertIntoOrder(order_module, key)
        local ok, order = pcall(require, order_module)
        DIAG[key .. "_require"] = ok and "OK" or "FAILED"
        if not ok or type(order) ~= "table" then return end
        local list = order["tools"]
        if type(list) ~= "table" then
            DIAG[key .. "_tools"] = "no tools list"
            return
        end
        local function indexOf(id)
            for i, v in ipairs(list) do
                if v == id then return i end
            end
            return nil
        end
        if not indexOf("coverframe") then
            local pos = #list + 1
            local ci = indexOf("calibre")
            if ci then pos = ci + 1 end
            table.insert(list, pos, "coverframe")
        end
        if not indexOf("coverframe_settings") then
            table.insert(list, indexOf("coverframe") + 1, "coverframe_settings")
        end
        DIAG[key .. "_tools"] = indexOf("coverframe") and "coverframe present" or "INSERT FAILED"
    end
local function ensureMenuOrder()
    insertIntoOrder("ui/elements/filemanager_menu_order", "fm")
    insertIntoOrder("ui/elements/reader_menu_order", "reader")
end
ensureMenuOrder()
do
    local settings_dir = DataStorage:getSettingsDir()
    DIAG.fm_override = lfs.attributes(
        settings_dir .. "/filemanager_menu_order.lua", "mode") and "exists" or "absent"
    DIAG.reader_override = lfs.attributes(
        settings_dir .. "/reader_menu_order.lua", "mode") and "exists" or "absent"
end

-- Full-screen widget that shows one cover image and forwards taps to the plugin.
local FrameWidget = InputContainer:extend{}

function FrameWidget:init()
    local w, h = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = w, h = h }
    self[1] = ImageWidget:new{
        file = self.file,
        width = w,
        height = h,
    }
    self.ges_events = {
        TapFrame = {
            GestureRange:new{
                ges = "tap",
                range = self.dimen,
            },
        },
    }
end

function FrameWidget:onTapFrame(arg, ges_ev)
    if self.plugin.lights_out then
        self.plugin:wakeLightsOut()
        return true
    end
    local x = ges_ev.pos.x
    local w = self.dimen.w
    if x < w / 3 then
        self.plugin:prevCover()
    elseif x > 2 * w / 3 then
        self.plugin:nextCover()
    else
        self.plugin:showMenu()
    end
    return true
end

-- Physical keys (the side page-turn buttons): while lights-out,
-- any key press wakes the frame. Otherwise keys are left alone.
function FrameWidget:onKeyPress(key)
    if self.plugin.lights_out then
        self.plugin:wakeLightsOut()
        return true
    end
end

function FrameWidget:onKeyRepeat(key)
    if self.plugin.lights_out then
        self.plugin:wakeLightsOut()
        return true
    end
end

local CoverFrame = WidgetContainer:extend{
    name = "coverframe",
    is_doc_only = false,
}

function CoverFrame:init()
    self.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/coverframe.lua")
    self.folder = self.settings:readSetting("folder") or "/mnt/onboard/covers"
    self.interval = self.settings:readSetting("interval") or 300 -- seconds (default 5 min)
    -- Auto-start is on unless the user explicitly turned it off in the menu.
    self.autostart = self.settings:readSetting("autostart") ~= false
    -- On-device cover conversion (RenderImage / BlitBuffer) is off by
    -- default since v0.23: it is still unverified on real hardware,
    -- so import copies the cached JPEG as-is unless this is
    -- explicitly enabled. (The v0.22 import crash itself turned out
    -- to be the getCacheDir call in openSeriesLookup, not this.)
    self.convert_on_device = self.settings:readSetting("convert_on_device") == true
    self.order = self.settings:readSetting("order") or "sequential"
    self.filter = self.settings:readSetting("filter") or "all"
    math.randomseed(os.time())
    self.images = {}
    self.groups = {}
    self.group_by_name = {}
    self.history = {}
    self.menu_open = false
    self._pending_panel_action = nil
    self.index = 0
    self.active = false
    self.lights_out = false
    self._fl_saved = nil
    self._standby_blocked = false
    self.frame = nil
    self._task = nil
    self._tick = function() self:tick() end
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
    -- Pick up covers of newly bought/opened books automatically.
    -- Debug file in the covers folder: tells us why the menu entry is
    -- (or is not) showing up on this particular KOReader build.
    pcall(function()
        local f = io.open(self.folder .. "/coverframe-debug.txt", "w")
        if f then
            f:write("Cover Frame debug v0.23\n")
            f:write("time: " .. os.date("%Y-%m-%d %H:%M:%S") .. "\n")
            f:write("fm order require: " .. tostring(DIAG.fm_require) .. "\n")
            f:write("fm tools list: " .. tostring(DIAG.fm_tools) .. "\n")
            f:write("reader order require: " .. tostring(DIAG.reader_require) .. "\n")
            f:write("reader tools list: " .. tostring(DIAG.reader_tools) .. "\n")
            f:write("fm menu order override file: " .. tostring(DIAG.fm_override) .. "\n")
            f:write("reader menu order override file: " .. tostring(DIAG.reader_override) .. "\n")
            f:close()
        end
    end)
    -- Register Dispatcher actions directly, too: if the broadcast event
    -- does not reach user plugins on this build, the actions would
    -- otherwise never show up in the gesture manager.
    pcall(function() self:onDispatcherRegisterActions() end)
    pcall(function() self:importNewCovers() end)
    if self.autostart then
        -- Give the file manager / reader UI a moment to settle, then start.
        UIManager:scheduleIn(2, function()
            if not self.active then self:start() end
        end)
    end
end

function CoverFrame:addToMainMenu(menu_items)
    pcall(function()
        local f = io.open(self.folder .. "/coverframe-debug.txt", "a")
        if f then
            f:write("addToMainMenu called: " .. os.date("%H:%M:%S") .. "\n")
            f:close()
        end
    end)
    -- Re-assert the order registration at menu build time: the file
    -- manager sorts the menu right after collecting plugin items, so
    -- registering here cannot get lost between plugin load and sort.
    -- Also log the actual tools order the sorter is about to see.
    pcall(ensureMenuOrder)
    pcall(function()
        local ok, order = pcall(require, "ui/elements/filemanager_menu_order")
        local f = io.open(self.folder .. "/coverframe-debug.txt", "a")
        if f then
            if ok and type(order) == "table" and type(order.tools) == "table" then
                f:write("at menu build, fm tools order: " .. table.concat(order.tools, ",") .. "\n")
            else
                f:write("at menu build, fm tools order: unavailable\n")
            end
            f:close()
        end
    end)
    local interval_items = {}
    for i, minutes in ipairs({1, 3, 5, 10, 15, 30}) do
        local seconds = minutes * 60
        table.insert(interval_items, {
            text = minutes == 1 and _("1 minute") or string.format(_("%d minutes"), minutes),
            checked_func = function() return self.interval == seconds end,
            callback = function() self:setInterval(seconds) end,
        })
    end
    menu_items.coverframe = {
        text = _("Cover Frame"),
        sorting_hint = "more_tools",
        callback = function() self:start() end,
    }
    menu_items.coverframe_settings = {
        text = _("Cover Frame settings"),
        sorting_hint = "more_tools",
        sub_item_table = {
            {
                text = _("Stop"),
                callback = function() self:stop() end,
            },
            {
                text = _("Sleep"),
                -- The main menu closes right after this callback;
                -- nextTick runs the action once it is away, after
                -- a forced full repaint has cleared it from the
                -- e-ink.
                callback = function()
                    UIManager:nextTick(function()
                        UIManager:setDirty(nil, "full")
                        if UIManager.forceRePaint then UIManager:forceRePaint() end
                        self:sleepDevice()
                    end)
                end,
            },
            {
                text = _("Deep sleep"),
                callback = function()
                    UIManager:nextTick(function()
                        UIManager:setDirty(nil, "full")
                        if UIManager.forceRePaint then UIManager:forceRePaint() end
                        self:deepSleep()
                    end)
                end,
            },
            {
                text = _("Auto-start on launch"),
                checked_func = function() return self.autostart end,
                callback = function()
                    self.autostart = not self.autostart
                    self.settings:saveSetting("autostart", self.autostart)
                    self.settings:flush()
                end,
            },
            {
                text = _("Switch interval"),
                sub_item_table = interval_items,
            },
            {
                text = _("Import new covers"),
                callback = function()
                    -- pcall is load-bearing: in v0.22 an error inside
                    -- the import propagated out of this callback and
                    -- crashed KOReader ("Don't panic!"). Show the
                    -- error instead of dying.
                    local ok, added, moved, cleaned, failed = pcall(function()
                        return self:importNewCovers()
                    end)
                    if not ok then
                        self:importLog("menu import failed: " .. tostring(added))
                        UIManager:show(InfoMessage:new{
                            text = _("Cover Frame: import failed: ") .. tostring(added),
                        })
                        return
                    end
                    UIManager:show(InfoMessage:new{
                        text = string.format(
                            _("Cover Frame: %d new, %d filed, %d duplicates removed, %d failed."),
                            added, moved, cleaned, failed),
                    })
                    if self.active then self:scan() end
                end,
            },
            {
                -- Legacy path (v0.5-v0.22): convert covers on-device
                -- with RenderImage / BlitBuffer. Still unverified on
                -- real hardware, so it stays opt-in only.
                text = _("Convert covers on device (legacy)"),
                checked_func = function() return self.convert_on_device end,
                callback = function()
                    self.convert_on_device = not self.convert_on_device
                    self.settings:saveSetting("convert_on_device", self.convert_on_device)
                    self.settings:flush()
                end,
            },
        },
    }
    pcall(function()
        local f = io.open(self.folder .. "/coverframe-debug.txt", "a")
        if f then
            f:write("addToMainMenu completed: " .. os.date("%H:%M:%S") .. "\n")
            f:close()
        end
    end)
end

local function isImageFile(name)
    local lower = name:lower()
    return lower:match("%.jpe?g$") or lower:match("%.png$")
end

-- Scan the covers folder into groups: image files in the root form the
-- "Uncategorized" group, each subfolder is a group of its own (used as a
-- series filter). self.images becomes the active list per the filter.
function CoverFrame:scan()
    self.groups = {}
    self.group_by_name = {}
    local function addToGroup(name, label, path)
        local g = self.group_by_name[name]
        if not g then
            g = { name = name, label = label, files = {} }
            self.group_by_name[name] = g
            table.insert(self.groups, g)
        end
        table.insert(g.files, path)
    end
    local ok, iter, dir_obj = pcall(lfs.dir, self.folder)
    if not ok then
        logger.warn("coverframe: cannot open folder", self.folder)
    else
        for entry in iter, dir_obj do
            if entry ~= "." and entry ~= ".." then
                local path = self.folder .. "/" .. entry
                local mode = lfs.attributes(path, "mode")
                if mode == "file" and isImageFile(entry) then
                    addToGroup("__root", _("Uncategorized"), path)
                elseif mode == "directory" then
                    local ok2, iter2, dir2 = pcall(lfs.dir, path)
                    if ok2 then
                        for e2 in iter2, dir2 do
                            local p2 = path .. "/" .. e2
                            if isImageFile(e2) and lfs.attributes(p2, "mode") == "file" then
                                addToGroup(entry, entry, p2)
                            end
                        end
                    end
                end
            end
        end
    end
    for _, g in ipairs(self.groups) do table.sort(g.files) end
    self:applyFilter(self.filter)
end

function CoverFrame:applyFilter(name)
    self.filter = name or "all"
    self.images = {}
    if self.filter ~= "all" and self.group_by_name[self.filter] then
        for _, p in ipairs(self.group_by_name[self.filter].files) do
            table.insert(self.images, p)
        end
    else
        self.filter = "all"
        for _, g in ipairs(self.groups) do
            for _, p in ipairs(g.files) do table.insert(self.images, p) end
        end
    end
    if self.index > #self.images then self.index = #self.images end
    if self.index < 1 and #self.images > 0 then self.index = 1 end
end

function CoverFrame:filterLabel()
    if self.filter == "all" then return _("All") end
    local g = self.group_by_name[self.filter]
    return g and g.label or _("All")
end

function CoverFrame:cycleFilter()
    local names = { "all" }
    for _, g in ipairs(self.groups) do table.insert(names, g.name) end
    local idx = 1
    for i, n in ipairs(names) do
        if n == self.filter then idx = i break end
    end
    local next_name = names[idx % #names + 1]
    self:applyFilter(next_name)
    self.settings:saveSetting("filter", self.filter)
    self.settings:flush()
    self.history = {}
    self.index = 1
    if self.active and #self.images > 0 then self:showCover() end
end

function CoverFrame:cycleOrder()
    self.order = (self.order == "random") and "sequential" or "random"
    self.settings:saveSetting("order", self.order)
    self.settings:flush()
    self.history = {}
end

-- ==== Auto-import of new book covers ======================================
-- The stock Kobo UI stores cover images under /mnt/onboard/.kobo-images.
-- Only books that were opened on the device get a high-resolution
-- "N3_FULL" image; those are the ones worth framing. Sideloaded launcher
-- icons (kfmon/koreader) use non-UUID ids and are skipped by the pattern.

local KOBO_IMAGES_DIR = "/mnt/onboard/.kobo-images"

local function collectFullCovers(dir, out)
    local ok, iter, dir_obj = pcall(lfs.dir, dir)
    if not ok then return end
    for entry in iter, dir_obj do
        if entry ~= "." and entry ~= ".." then
            local path = dir .. "/" .. entry
            local mode = lfs.attributes(path, "mode")
            if mode == "directory" then
                collectFullCovers(path, out)
            elseif mode == "file" then
                local id = entry:match("^([0-9a-fA-F%-]+) %- N3_FULL%.parsed$")
                if id and #id >= 32 then
                    table.insert(out, { id = id, path = path })
                end
            end
        end
    end
end

local function copyFile(src, dst)
    local fin = io.open(src, "rb")
    if not fin then return false end
    local fout = io.open(dst, "wb")
    if not fout then fin:close() return false end
    local ok = true
    while true do
        local chunk = fin:read(65536)
        if not chunk then break end
        if not fout:write(chunk) then ok = false break end
    end
    fin:close()
    fout:close()
    return ok
end

-- Stage logger for the import path (v0.23). Each stage is appended
-- to the debug file and the file is closed right away, so if a later
-- stage fails or crashes, the last line in the file still names
-- the stage that was running when it died.
function CoverFrame:importLog(stage)
    pcall(function()
        local f = io.open(self.folder .. "/coverframe-debug.txt", "a")
        if f then
            f:write(os.date("%H:%M:%S ") .. "import: " .. tostring(stage) .. "\n")
            f:close()
        end
    end)
end

-- LEGACY (v0.5-v0.22) conversion, kept only behind the
-- "convert_on_device" setting. Convert one cached cover to a
-- screen-sized PNG in the covers folder. Center-crops via a
-- cover-fit render plus a centered blit; falls back to saving the
-- cover-fit render itself if the canvas route fails. Still
-- unverified on real hardware, so the default import path below
-- does not call it anymore (plain JPEG copy instead).
function CoverFrame:convertCover(src, dst)
    local tmp = DataStorage:getDataDir() .. "/cache/coverframe-tmp.jpg"
    if not copyFile(src, tmp) then return false end
    local W, H = Screen:getWidth(), Screen:getHeight()
    local ok, result = pcall(function()
        local native = RenderImage:renderImageFile(tmp, false)
        if not native then return false end
        local nw, nh = native:getWidth(), native:getHeight()
        native:free()
        if nw <= 0 or nh <= 0 then return false end
        local scale = math.max(W / nw, H / nh)
        local rw, rh = math.ceil(nw * scale), math.ceil(nh * scale)
        local bb = RenderImage:renderImageFile(tmp, false, rw, rh)
        if not bb then return false end
        local saved = false
        local canvas_ok, canvas = pcall(BlitBuffer.new, W, H, BlitBuffer.TYPE_BBRGB32)
        if canvas_ok and canvas then
            canvas:blitFrom(bb, 0, 0, math.floor((rw - W) / 2), math.floor((rh - H) / 2), W, H)
            saved = canvas:writePNG(dst) and true or false
            canvas:free()
        end
        if not saved then
            saved = bb:writePNG(dst) and true or false
        end
        bb:free()
        return saved
    end)
    os.remove(tmp)
    if not ok then
        logger.warn("coverframe: convert failed for", src)
        return false
    end
    return result
end

local KOBO_DB = "/mnt/onboard/.kobo/KoboReader.sqlite"

local function sanitizeFolderName(name)
    local s = name:gsub('[\\/:*?"<>|]', "_")
    s = s:gsub("^%s+", ""):gsub("[%s%.]+$", "")
    if s == "" then return nil end
    return s
end

-- Look up series names in a throwaway copy of the Kobo library database
-- (a copy, so a lock held by the stock UI cannot block the read).
-- Returns a lookup function id -> series folder name (or nil) and a close
-- callback. Any failure returns nil: filing falls back to the root group.
-- The wrapper pcall is load-bearing, not decoration: v0.22 crashed
-- KOReader because DataStorage:getCacheDir() (which does not exist
-- in KOReader v2026.03) was called in this function outside any
-- pcall, and the error propagated out of the menu callback. The
-- whole lookup now runs inside pcall, and the temp path uses
-- getDataDir() .. "/cache", the idiom convertCover already used.
function CoverFrame:openSeriesLookup()
    local ok, lookup, close = pcall(self.openSeriesLookupImpl, self)
    if not ok then
        self:importLog("db lookup: failed (" .. tostring(lookup)
            .. "), falling back to root")
        return nil
    end
    return lookup, close
end

function CoverFrame:openSeriesLookupImpl()
    self:importLog("db lookup: start")
    local ok_req, SQ3 = pcall(require, "lua-ljsqlite3/init")
    if not ok_req then
        self:importLog("db lookup: lua-ljsqlite3 require failed, falling back to root")
        return nil
    end
    self:importLog("db lookup: sqlite3 binding loaded, copying database")
    local tmp = DataStorage:getDataDir() .. "/cache/coverframe-kobodb.sqlite"
    local copied = pcall(function()
        lfs.mkdir(DataStorage:getDataDir() .. "/cache")
        FFIUtil.copyFile(KOBO_DB, tmp)
        if lfs.attributes(KOBO_DB .. "-wal", "mode") then
            FFIUtil.copyFile(KOBO_DB .. "-wal", tmp .. "-wal")
        end
        if lfs.attributes(KOBO_DB .. "-shm", "mode") then
            FFIUtil.copyFile(KOBO_DB .. "-shm", tmp .. "-shm")
        end
    end)
    if not copied then
        self:importLog("db lookup: database copy failed, falling back to root")
        return nil
    end
    self:importLog("db lookup: opening database copy")
    local ok_open, conn = pcall(SQ3.open, tmp)
    if not ok_open or not conn then
        self:importLog("db lookup: database open failed, falling back to root")
        return nil
    end
    self:importLog("db lookup: database open")
    local cache = {}
    local function lookup(id)
        if cache[id] ~= nil then return cache[id] or nil end
        cache[id] = false
        local ok_q, series, title = pcall(function()
            return conn:rowexec(string.format(
                "SELECT Series, Title FROM content WHERE ImageId = '%s'"
                .. " AND ContentType = 6 LIMIT 1", id))
        end)
        if ok_q and series and series ~= "" and series ~= title then
            cache[id] = sanitizeFolderName(series) or false
        end
        return cache[id] or nil
    end
    local function close()
        pcall(function() conn:close() end)
        os.remove(tmp)
        os.remove(tmp .. "-wal")
        os.remove(tmp .. "-shm")
    end
    self:importLog("db lookup: ready")
    return lookup, close
end

function CoverFrame:importNewCovers()
    -- v0.23: default path is a plain file copy of the cached JPEG
    -- (auto-<id>.jpg). The legacy RenderImage / BlitBuffer conversion
    -- (auto-<id>.png) runs only with convert_on_device enabled.
    local convert = self.convert_on_device == true
    self:importLog("start (convert_on_device=" .. tostring(convert) .. ")")
    local found = {}
    collectFullCovers(KOBO_IMAGES_DIR, found)
    self:importLog("scan done: " .. #found .. " N3_FULL cover(s) found")
    -- Map image id -> { root = path, folder = path } for covers already
    -- in the tree, so duplicates can be told apart from single copies.
    local existing = {}
    local function collectExisting(dir, is_root)
        local ok, iter, dir_obj = pcall(lfs.dir, dir)
        if not ok then return end
        for entry in iter, dir_obj do
            if entry ~= "." and entry ~= ".." then
                local path = dir .. "/" .. entry
                local mode = lfs.attributes(path, "mode")
                if mode == "file" then
                    local id = entry:match("auto%-([0-9a-fA-F%-]+)%.")
                    if id then
                        existing[id] = existing[id] or {}
                        if is_root then
                            existing[id].root = path
                        else
                            existing[id].folder = path
                        end
                    end
                elseif mode == "directory" then
                    collectExisting(path, false)
                end
            end
        end
    end
    collectExisting(self.folder, true)
    self:importLog("existing covers scanned")
    self:importLog("db lookup: begin")
    local lookup, closeLookup = self:openSeriesLookup()
    self:importLog(lookup and "db lookup: available"
        or "db lookup: unavailable, filing everything to root")
    local added, moved, cleaned, failed = 0, 0, 0, 0
    for _, item in ipairs(found) do
        local folder_name = lookup and lookup(item.id) or nil
        local dir = folder_name and (self.folder .. "/" .. folder_name)
            or self.folder
        -- The extension follows the path that creates the file:
        -- plain copy -> .jpg, legacy conversion -> .png. Existing
        -- covers are matched by image id regardless of extension
        -- (see collectExisting), so both generations coexist.
        local dst = dir .. "/auto-" .. item.id .. (convert and ".png" or ".jpg")
        local ex = existing[item.id]
        if ex and ex.folder and ex.root then
            -- The same book sits in a series folder and in the root:
            -- the root copy is a stale duplicate, remove it.
            if os.remove(ex.root) then cleaned = cleaned + 1 end
        elseif ex and ex.folder then
            -- Already filed in a subfolder: leave it as arranged.
        elseif ex and ex.root then
            -- Sitting in the root while its series is known:
            -- file it into the series folder, keeping whatever
            -- filename (and extension) the root copy already has.
            if folder_name then
                local target = dir .. "/" .. ex.root:match("[^/]+$")
                lfs.mkdir(dir)
                if os.rename(ex.root, target) then moved = moved + 1 end
            end
        else
            if folder_name then lfs.mkdir(dir) end
            self:importLog("add start: " .. item.id .. " -> " .. dst)
            local ok_add
            if convert then
                ok_add = self:convertCover(item.path, dst)
            else
                ok_add = copyFile(item.path, dst)
            end
            self:importLog("add done: " .. item.id
                .. " ok=" .. tostring(ok_add))
            if ok_add then
                added = added + 1
            else
                failed = failed + 1
            end
        end
    end
    if closeLookup then closeLookup() end
    self:importLog(string.format(
        "finish: %d new, %d filed, %d duplicates removed, %d failed",
        added, moved, cleaned, failed))
    if added > 0 or moved > 0 or cleaned > 0 then
        logger.info("coverframe: imported", added, "moved", moved,
            "cleaned", cleaned)
        self:scan()
    end
    return added, moved, cleaned, failed
end

function CoverFrame:showCover()
    if self.frame then
        UIManager:close(self.frame)
        self.frame = nil
    end
    local path = self.images[self.index]
    if not path then return end
    self.frame = FrameWidget:new{
        plugin = self,
        file = path,
    }
    -- "full" refresh type: e-ink needs a full refresh to avoid ghosting
    -- when a photo-like image stays on screen for a long time.
    UIManager:show(self.frame, "full")
end

function CoverFrame:start()
    self:scan()
    if #self.images == 0 then
        UIManager:show(InfoMessage:new{
            text = _("Cover Frame: no images found in ") .. self.folder,
        })
        return
    end
    if not self.active then
        -- Keep the device awake while framing.
        self:blockStandby()
    end
    self.active = true
    self.index = 1
    self:showCover()
    self._task = UIManager:scheduleIn(self.interval, self._tick)
end

function CoverFrame:advance(push_history)
    if #self.images == 0 then return end
    if self.order == "random" and #self.images > 1 then
        if push_history then
            table.insert(self.history, self.index)
            if #self.history > 100 then table.remove(self.history, 1) end
        end
        local idx = self.index
        repeat idx = math.random(#self.images) until idx ~= self.index
        self.index = idx
    else
        self.index = self.index % #self.images + 1
    end
    self:showCover()
end

function CoverFrame:tick()
    if not self.active then return end
    self:advance(false)
    self._task = UIManager:scheduleIn(self.interval, self._tick)
end

function CoverFrame:nextCover()
    if not self.active then return end
    self:advance(true)
end

function CoverFrame:prevCover()
    if not self.active or #self.images == 0 then return end
    if self.order == "random" and #self.history > 0 then
        self.index = table.remove(self.history)
    else
        self.index = (self.index - 2) % #self.images + 1
    end
    self:showCover()
end

function CoverFrame:stop()
    if self.lights_out then self:wakeLightsOut() end
    self.active = false
    if self._task then
        UIManager:unschedule(self._task)
        self._task = nil
    end
    if self.frame then
        UIManager:close(self.frame)
        self.frame = nil
        -- Force a full repaint so no cover ghost is left on screen.
        UIManager:setDirty(nil, "full")
    end
    self:unblockStandby()
end

-- Standby block pairing: UIManager:allowStandby() asserts when the
-- prevent counter is already 0, so prevent/allow must be paired
-- exactly. The flag tracks whether WE currently hold a block.
function CoverFrame:blockStandby()
    if self._standby_blocked then return end
    if UIManager.preventStandby then
        UIManager:preventStandby()
        self._standby_blocked = true
    end
end

function CoverFrame:unblockStandby()
    if not self._standby_blocked then return end
    self._standby_blocked = false
    if UIManager.allowStandby then UIManager:allowStandby() end
end

function CoverFrame:debugLog(msg)
    pcall(function()
        local f = io.open(self.folder .. "/coverframe-debug.txt", "a")
        if f then
            f:write(os.date("%H:%M:%S ") .. tostring(msg) .. "\n")
            f:close()
        end
    end)
end

-- Lights-out: the frame's "Sleep". The frontlight goes off and
-- the rotation parks, but the device itself stays awake, so the
-- standby block is kept (it also keeps AutoSuspend at bay, on top
-- of the PluginShare pause below). The cover stays frozen on the
-- e-ink at zero power. Any tap or key press wakes it again --
-- including the side page-turn buttons, which is exactly what
-- kernel sleep could not do on this device.
function CoverFrame:enterLightsOut()
    if not self.active or self.lights_out then return end
    if self._task then
        UIManager:unschedule(self._task)
        self._task = nil
    end
    local Device = require("device")
    local powerd = Device.getPowerDevice and Device:getPowerDevice()
    self._fl_saved = nil
    if powerd then
        local is_off = powerd.isFrontlightOff and powerd:isFrontlightOff()
        if not is_off then
            if powerd.frontlightIntensity then
                self._fl_saved = powerd:frontlightIntensity()
            end
            if powerd.turnOffFrontlight then powerd:turnOffFrontlight() end
        end
    end
    pcall(function()
        require("pluginshare").pause_auto_suspend = true
    end)
    self.lights_out = true
    self:debugLog("lights-out entered")
end

function CoverFrame:wakeLightsOut()
    if not self.lights_out then return end
    self.lights_out = false
    pcall(function()
        require("pluginshare").pause_auto_suspend = false
    end)
    local Device = require("device")
    local powerd = Device.getPowerDevice and Device:getPowerDevice()
    if powerd and self._fl_saved and powerd.setIntensity then
        powerd:setIntensity(self._fl_saved)
    end
    self._fl_saved = nil
    if self.frame then
        UIManager:setDirty(self.frame, "full")
    end
    if self.active and not self.menu_open and not self._task then
        self._task = UIManager:scheduleIn(self.interval, self._tick)
    end
    self:debugLog("lights-out wake")
end

function CoverFrame:sleepDevice()
    self:debugLog("sleepDevice")
    -- While framing, Sleep is lights-out (see enterLightsOut):
    -- kernel power states are a dead end for waking with the side
    -- buttons on this device -- deep suspend only wakes on the
    -- power button, and the v0.19 standby attempt still ended in
    -- suspend (the "Sleeping" screensaver was shown), so the
    -- input-wake standby never engaged here.
    if self.active then
        self:enterLightsOut()
        return
    end
    -- Not framing: light standby if possible, else deep suspend.
    if self._task then
        UIManager:unschedule(self._task)
        self._task = nil
    end
    self:unblockStandby()
    local Device = require("device")
    local wifi_on = false
    local ok_nm, NetworkMgr = pcall(require, "ui/network/manager")
    if ok_nm and NetworkMgr and NetworkMgr.getWifiState then
        wifi_on = NetworkMgr:getWifiState() and true or false
    end
    local can_standby = Device.canStandby and Device:canStandby() and Device.standby
    self:debugLog("sleepDevice (not framing): wifi=" .. tostring(wifi_on)
        .. " canStandby=" .. tostring(can_standby and true or false))
    if not wifi_on and can_standby then
        Device:standby(math.huge)
        if Device.last_standby_time and UIManager.shiftScheduledTasksBy then
            UIManager:shiftScheduledTasksBy(-Device.last_standby_time)
        end
        if UIManager.consumeInputEarlyAfterPM then
            UIManager:consumeInputEarlyAfterPM(true)
        end
        return
    end
    if UIManager.suspend then
        UIManager:suspend()
    else
        UIManager:broadcastEvent(Event:new("RequestSuspend"))
    end
end

function CoverFrame:deepSleep()
    self:debugLog("deepSleep")
    -- Kernel deep suspend: the lowest power draw, but only the
    -- power button (or opening the sleep cover) wakes the device.
    if self.lights_out then self:wakeLightsOut() end
    if self._task then
        UIManager:unschedule(self._task)
        self._task = nil
    end
    self:unblockStandby()
    if UIManager.suspend then
        UIManager:suspend()
    else
        UIManager:broadcastEvent(Event:new("RequestSuspend"))
    end
end

function CoverFrame:onSuspend()
    -- Any suspend route (our Sleep, power button, auto): park the
    -- rotation timer; onResume restarts it.
    if self._task then
        UIManager:unschedule(self._task)
        self._task = nil
    end
end

function CoverFrame:onResume()
    if not self.active then return end
    -- Woke up while framing: make sure the standby block is held
    -- (it survives a suspend, so this is usually a no-op), repaint
    -- the current cover in full and restart the rotation timer.
    self:blockStandby()
    if self.frame then
        UIManager:setDirty(self.frame, "full")
    else
        UIManager:setDirty(nil, "full")
    end
    if self._task then UIManager:unschedule(self._task) end
    self._task = nil
    if not self.menu_open and not self.lights_out then
        self._task = UIManager:scheduleIn(self.interval, self._tick)
    end
end

function CoverFrame:setInterval(seconds)
    self.interval = seconds
    self.settings:saveSetting("interval", seconds)
    self.settings:flush()
    if self.active then
        -- Restart the rotation timer with the new interval.
        if self._task then UIManager:unschedule(self._task) end
        self._task = UIManager:scheduleIn(self.interval, self._tick)
    end
end

-- Control menu docked at the TOP of the screen, shown on a center tap
-- while the frame is displayed. The cover stays visible below it.
-- Rotation pauses while it is open; closing it (any route) resumes.
local FrameTopMenu = InputContainer:extend{
    plugin = nil,
    panel_h = 0,
}

function FrameTopMenu:init()
    local plugin = self.plugin
    local width = Screen:getWidth()
    self.dimen = Geom:new{ x = 0, y = 0, w = width, h = Screen:getHeight() }
    self.ges_events = {
        TapClose = {
            GestureRange:new{ ges = "tap", range = self.dimen },
        },
    }
    local pad = Size.padding.large
    local full_w = width - 2 * pad
    local btn_w = math.floor(full_w / 2)
    local function makeButton(text, w, cb)
        return Button:new{
            text = text,
            width = w,
            show_parent = self,
            callback = cb,
        }
    end
    local content = VerticalGroup:new{
        align = "center",
        TextWidget:new{
            text = _("Cover Frame"),
            face = Font:getFace("cfont", 27),
            bold = true,
        },
        VerticalSpan:new{ width = 10 },
        HorizontalGroup:new{
            makeButton(_("Next cover"), btn_w, function()
                UIManager:close(self)
                plugin:nextCover()
            end),
            makeButton(_("Previous cover"), btn_w, function()
                UIManager:close(self)
                plugin:prevCover()
            end),
        },
        makeButton(
            string.format(_("Order: %s"),
                plugin.order == "random" and _("Random") or _("Sequential")),
            full_w,
            function()
                plugin:cycleOrder()
                UIManager:close(self)
                UIManager:scheduleIn(0.1, function() plugin:showMenu() end)
            end),
        makeButton(
            string.format(_("Series: %s"), plugin:filterLabel()),
            full_w,
            function()
                plugin:cycleFilter()
                UIManager:close(self)
                UIManager:scheduleIn(0.1, function() plugin:showMenu() end)
            end),
        HorizontalGroup:new{
            makeButton(_("Sleep"), btn_w, function()
                -- Put the menu away first; onMenuClosed runs the
                -- pending action once the menu is gone.
                plugin._pending_panel_action = function() plugin:sleepDevice() end
                UIManager:close(self)
            end),
            makeButton(_("Deep sleep"), btn_w, function()
                plugin._pending_panel_action = function() plugin:deepSleep() end
                UIManager:close(self)
            end),
        },
        HorizontalGroup:new{
            makeButton(_("Exit to KOReader"), btn_w, function()
                UIManager:close(self)
                -- Defer the stop until the menu is fully gone, otherwise
                -- the close/repaint sequence can leave the cover on screen.
                UIManager:scheduleIn(0.1, function() plugin:stop() end)
            end),
            makeButton(_("Reboot device"), btn_w, function()
                UIManager:close(self)
                UIManager:scheduleIn(0.1, function()
                    -- Current KOReader exposes reboot as reboot_action,
                    -- not as a UIManager:reboot() method.
                    local ok = pcall(function()
                        if UIManager.reboot_action then
                            UIManager.reboot_action()
                        else
                            UIManager:reboot()
                        end
                    end)
                    if not ok then
                        UIManager:show(InfoMessage:new{
                            text = _("Reboot is not available."),
                        })
                    end
                end)
            end),
        },
    }
    local frame = FrameContainer:new{
        background = BlitBuffer.COLOR_WHITE,
        bordersize = Size.border.window,
        padding = pad,
        content,
    }
    self[1] = frame
    self.panel_h = frame:getSize().h
end

function FrameTopMenu:onTapClose(arg, ges_ev)
    -- Taps below the panel close the menu; taps on the panel itself
    -- fall through to the buttons.
    if ges_ev.pos.y > self.panel_h then
        UIManager:close(self)
        return true
    end
    return false
end

function FrameTopMenu:onCloseWidget()
    if self.plugin then self.plugin:onMenuClosed() end
end

function CoverFrame:showMenu()
    if not self.active then return end
    self.menu_open = true
    if self._task then
        UIManager:unschedule(self._task)
        self._task = nil
    end
    UIManager:show(FrameTopMenu:new{ plugin = self })
end

function CoverFrame:onMenuClosed()
    self.menu_open = false
    local action = self._pending_panel_action
    self._pending_panel_action = nil
    if action then
        -- The menu has just been put away. On the next tick,
        -- force a full repaint first -- the panel's close refresh
        -- alone can leave the menu on the e-ink -- and only then
        -- run the action.
        self:debugLog("panel action after menu close")
        UIManager:nextTick(function()
            UIManager:setDirty(nil, "full")
            if UIManager.forceRePaint then UIManager:forceRePaint() end
            action()
        end)
        return
    end
    if self.active and not self._task then
        self._task = UIManager:scheduleIn(self.interval, self._tick)
    end
end

function CoverFrame:onCloseDocument()
    self:stop()
end

-- Dispatcher actions, so Start/Stop can be bound to a gesture or the
-- quick menu in KOReader's settings (Settings -> Gesture manager).
function CoverFrame:onDispatcherRegisterActions()
    pcall(function()
        local f = io.open(self.folder .. "/coverframe-debug.txt", "a")
        if f then
            f:write("dispatcher actions registered: " .. os.date("%H:%M:%S") .. "\n")
            f:close()
        end
    end)
    Dispatcher:registerAction("coverframe_start", {
        category = "none",
        event = "CoverFrameStart",
        title = _("Cover Frame: Start"),
        general = true,
    })
    Dispatcher:registerAction("coverframe_stop", {
        category = "none",
        event = "CoverFrameStop",
        title = _("Cover Frame: Stop"),
        general = true,
    })
end

function CoverFrame:onCoverFrameStart()
    self:start()
    return true
end

function CoverFrame:onCoverFrameStop()
    self:stop()
    return true
end

return CoverFrame
