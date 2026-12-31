--[[
orbitshelf.koplugin  ·  OrbitShelf
BookOrbit shelves inside Bookshelf (AndyHazz/bookshelf.koplugin).

Version: 2.2.18

Requires:
  * bookshelf.koplugin (SOURCE_API >= 1; best with Bookshelf 6.x)
  * bookorbit.koplugin signed in (server_url + username + userkey)

What it does
  * Toggle **Use BookOrbit In Bookshelf**. Registers a **BookOrbit** fetch-mode
    shelf source (books not on device included).
  * Source modes: Library, Recently added, Recently read, **Series**,
    **Authors**, **Genres**, and **Collections** (fetched from BookOrbit when
    Wi-Fi is on, the saved list otherwise). Series/Authors/Genres are folder
    drills (tap a group → its books), ordered the way Bookshelf orders its own
    Series / Authors / Genres stacks.
  * Toggle **Rewrite Stock Series/Author/Genre**: points the built-in Series,
    Authors, Genres, Recent and Latest chips at BookOrbit (restored when off).
  * Covers: shared cache/bookorbit/ folder with Side Panel; Clean Up Cache
    matches Reading Log Tweaks.
  * Hero: hold menu and, at the bottom of the banner, **Download / Open In
    BookOrbit** pills for a BookOrbit book not on the device; small round icons
    (Remove From Device, Open In BookOrbit, Sync) at the bottom right for one
    that is, so its description keeps the room.
  * Toggle **Close Only (No Hamburger)**: the footer hamburger is replaced by a
    plain close X. One tap closes Bookshelf, no menu in between. Placement is
    still left, right or Bookshelf's side (Close Control). Gesture / keyboard
    "open start menu" closes the shelf too while this is on.
  * Toggle **Footer Critter**: replaces the bottom page nav with your SimpleUI
    Tiny Critter (same critters as Quick Shelf / Reading Log). The bubble always
    carries where you are (page, pages, shelf) and says one of four things,
    moving to the next kind on every tap or page turn:
      Page    - "Page 3 of 9", "Books 25-36 of 104".
      Witty   - short remarks that know the page, shelf size and time of day.
      Picks   - recommendations from the books on this page: one to get back to,
                one nearly finished, the next in a series, two by one author.
      Sayings - original one-liners about books and shelves; add your own in
                koreader/settings/orbitshelf/quotes.txt (one per line, or
                `quote | author`).
    Each kind has its own switch (at least one stays on). Left/right edges
    still page; swipe still pages.

  * **Genres**: BookOrbit's lists carry no genres, so they are built once from each
    book's BookOrbit page (genres + tags), in the background, after a Start / Later
    question the first time the Genres shelf opens. Books on the device use their
    file's own genres. Wi-Fi off pauses it; it carries on when Wi-Fi is back.
    Shelf > Build Genres / Rebuild Genres.
  * **Flash** (both off by default): Hero > Flash When It Changes flashes the hero
    clean when it shows another book; Shelf > Flash On Every Page Turn makes every
    shelf page turn a full refresh. Both clear e-ink ghosting.
  * **Offline Library** (off by default): every BookOrbit book's cover and details
    (description, pages, published, language, genres) saved on the device, so the
    whole library shows with Wi-Fi off. Books themselves are not downloaded: those
    still show Download (dimmed with Wi-Fi off) and the hero says Not On Device ·
    Saved Offline at the top right, next to the rating stars. Built in the background with Wi-Fi on, new books added when
    Wi-Fi comes on. Details in koreader/settings/orbitshelf/library.txt, covers in the shared
    cover folder. Library > one window: what the shelves show, and Download Offline / Update / Remove Offline.

Reading Stats (2.2): Book | Stats | All Time on the Book Page: one book's stats (from
this Kobo's statistics or BookOrbit's sessions), All Time and Your Year, Moments with
X-Ray / KOAssistant, Glimpse and ReadMastery, spoiler-free; saved for offline.

Settings: Tools → OrbitShelf (or Add-ons with 2-tweaks-menu.lua) opens the Settings
window (2.2): BookOrbit Account, Books, Downloads, Footer, Look, Offline, Shelves,
Advanced and Help (with Quick Setup, shown once after install or update).

Problems go to crash.log, tagged "orbitshelf <version>:". With Diagnostics on, at start
it also writes the KOReader version, the device, the Bookshelf / BookOrbit / SimpleUI
versions and every patch and plugin present. When another patch or plugin changed a Bookshelf function
OrbitShelf hooks (hero, close X, footer, flash), or replaced the BookOrbit shelf
source, the line names that file. A part that fails writes its error and where it
happened, once per start, and Bookshelf's own version runs instead.

Install: copy the orbitshelf.koplugin folder into koreader/plugins/ and restart.
Everything is off on a new install (Reading Stats aside): Bookshelf stays as it is until
you turn things on in Tools > OrbitShelf (start with Use BookOrbit In Bookshelf).
Coming from the patch: delete koreader/patches/2-orbitshelf-tweaks.lua first. While
the old patch is there it runs and the plugin stays off (crash.log says so). Settings,
genres, saved lists, the offline library and covers carry over as they are.

Files: main.lua (start-up, menu, Wi-Fi and sleep), orbitshelf_core.lua (settings,
crash.log), orbitshelf_bookorbit.lua (BookOrbit lists, covers, offline details,
download / remove), orbitshelf_store.lua (big lists kept on disk, a piece at a time
in memory), orbitshelf_genres.lua (background lookups), orbitshelf_source.lua
(the Bookshelf source and its shelves), orbitshelf_hero.lua (hero buttons, flash),
orbitshelf_footer.lua (critter, close X, Home button), orbitshelf_menu.lua (settings menu),
orbitshelf_collections.lua (Add To Collection), orbitshelf_bulk.lua (Bulk Download / Remove),
orbitshelf_extras.lua (Reading Status, Next In Series, Not On Device mark),
orbitshelf_queue.lua (the Queue: downloads and statuses waiting for Wi-Fi),
orbitshelf_bookpage.lua (the Book Page), orbitshelf_placeholder.lua (placeholder descriptions), orbitshelf_stats.lua (Reading Stats),
orbitshelf_diag.lua (Diagnostics, loaded only while it's on).

Changelog: see CHANGELOG.md in the repo.
]]

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local O = require("orbitshelf_core")
-- this plugin's folder (diagnostics is loaded from it later, only while it's on)
O.dir = (debug.getinfo(1, "S").source or ""):match("^@(.+)/[^/]+$")

local OrbitShelf = WidgetContainer:extend{
    name = "orbitshelf",
    is_doc_only = false,
}

-- the old patch is running: stay off (crash.log already says why)
if O.idle then return OrbitShelf end

-- 2.2.18 (TK Dec 6, plan 7c): OrbitShelf in Patch Backup & Restore. OrbitShelf has no
-- backup of its own; this hands Backup Patches its settings and settings/orbitshelf/
-- (needs Backup Patches 3.3.0+ for the folder; older ones back up the settings only).
-- Left out: what can be rebuilt (offline details, the library and genre lists, X-Ray and
-- Glimpse caches, logs), and never a key or login file (those live outside the folder).
do
    local BK = package.loaded.backup_patches or { targets = {} }
    package.loaded.backup_patches = BK
    local target = {
        id = "orbitshelf",
        text = "OrbitShelf",
        keys = { "orbitshelf_tweaks", "orbitshelf_api_key_notice_seen" },
        folders = { { dir = "orbitshelf", skip = {
            "^libraries/", "^library%.txt$", "^genres%.txt$", "^glimpse/", "^xray/", "^logs/",
            "^similar%.lua$", "^views/", "^details/", "[Kk]ey", "[Ll]ogin", "%.tmp$",
        } } },
    }
    if type(BK.registerFromPatch) == "function" then pcall(BK.registerFromPatch, target)
    elseif type(BK.register) == "function" then pcall(BK.register, target)
    elseif type(BK.targets) == "table" then table.insert(BK.targets, target) end
end

-- 2.2.18 (TK Dec 10): every restart shows "Restarting…" until KOReader closes, so a
-- second tap can't land: KOReader's Restart Now / askForRestart, a plugin or patch
-- calling restartKOReader, or a Restart event. The same lines as the Debugging Menu
-- patch (1.6.1+): set once on UIManager (a field, not a global), so with that patch
-- installed it already did this and OrbitShelf leaves it alone.
do
    local UIManager = require("ui/uimanager")
    if not UIManager._restarting_note then
        UIManager._restarting_note = true
        local shown = false
        local function note()
            if shown then return end
            shown = true
            pcall(function()
                local InfoMessage = require("ui/widget/infomessage")
                UIManager:show(InfoMessage:new{ text = O._("Restarting…"), dismissable = false })
                UIManager:forceRePaint()
            end)
        end
        local orig_restart = UIManager.restartKOReader
        if type(orig_restart) == "function" then
            UIManager.restartKOReader = function(self, ...)
                note()
                return orig_restart(self, ...)
            end
        end
        local orig_broadcast = UIManager.broadcastEvent
        if type(orig_broadcast) == "function" then
            UIManager.broadcastEvent = function(self, ev, ...)
                if type(ev) == "table" and ev.handler == "onRestart" then note() end
                return orig_broadcast(self, ev, ...)
            end
        end
    end
end

-- 2.2.18: how long each part takes to load and how much Lua memory it adds, for
-- Diagnostics' start-up line (measured always: two numbers per part, nothing logged here)
O.startup = { parts = {} }
local function timedRequire(name)
    local t0, k0 = os.clock(), collectgarbage("count")
    local m = require(name)
    O.startup.parts[#O.startup.parts + 1] = { name, (os.clock() - t0) * 1000, collectgarbage("count") - k0 }
    return m
end
timedRequire("orbitshelf_theme") -- 2.1.15: Colour Theme
timedRequire("orbitshelf_sheet") -- 2.1.12: the popups
timedRequire("orbitshelf_bookmore") -- 2.1.14: More ▾, highlights, bookmarks
timedRequire("orbitshelf_xray") -- 2.1.23: X-Ray and ReadMastery in the stats
timedRequire("orbitshelf_glimpse") -- 2.1.26: Glimpse's pictures in the stats
-- 2.2.17: each book's status changes, finishes and rereads, for the stats to come
timedRequire("orbitshelf_history").hookStatus()
-- test 50: the device library loads before BookOrbit's file: that file used to put its
-- Library choice in package.loaded.orbitshelf_library, so this require returned the
-- function, the module never ran and O.Library stayed nil (no local Book Page)
timedRequire("orbitshelf_library") -- 2.2.7: the device's own books (no BookOrbit / Bookshelf needed)
timedRequire("orbitshelf_bookorbit")
timedRequire("orbitshelf_collections")
timedRequire("orbitshelf_genres")
timedRequire("orbitshelf_source")
timedRequire("orbitshelf_bulk")
timedRequire("orbitshelf_extras")
timedRequire("orbitshelf_queue")
timedRequire("orbitshelf_bookpage")
timedRequire("orbitshelf_hero")
timedRequire("orbitshelf_footer")
timedRequire("orbitshelf_menu")
timedRequire("orbitshelf_bocatalog")
timedRequire("orbitshelf_settings") -- 2.1.33: Settings as one window
timedRequire("orbitshelf_homescreens") -- 2.2.7: the Book Page on any home screen
timedRequire("orbitshelf_setup") -- 2.2.7: Get Setup, the walk-through
timedRequire("orbitshelf_watch") -- 2.2.18 (TK, m55): Save And Watch
timedRequire("orbitshelf_catchup") -- test 40 (Board 96/97): BookOrbit catch-up after reading offline

-- test 50: never boot without the device library again (see the load order above): if
-- something else claimed its package.loaded name first, clear it and load it for real
if type(O.Library) ~= "table" then
    package.loaded.orbitshelf_library = nil
    local okL, lib = pcall(require, "orbitshelf_library")
    if not (okL and type(O.Library) == "table") then
        O.problem("nolibrary", "device library didn't load (O.Library is", type(O.Library),
            "): local Book Pages fall back to the path alone;", tostring(lib))
    end
end

local UIManager, logger, TAG, cfg, _ = O.UIManager, O.logger, O.TAG, O.cfg, O._

-- one start-up step; a failure is written to crash.log with where it happened
local function step(label, fn, ...)
    local args = { n = select("#", ...), ... }
    local ok, err = xpcall(function() return fn(unpack(args, 1, args.n)) end, debug.traceback)
    if not ok then O.problem("boot:" .. label, label .. " failed at start:", err) end
end

local function boot()
    if cfg.diagnostics then O.environment() end -- what it runs with, for the log
    if cfg.use_bookorbit and O.boActive() then
        if not O.registerSource() then
            -- Bookshelf may not be ready yet
            UIManager:nextTick(function() step("BookOrbit source", O.registerSource) end)
            UIManager:scheduleIn(1, function() step("BookOrbit source", O.registerSource) end)
            UIManager:scheduleIn(3, function()
                step("BookOrbit source", O.registerSource)
                if cfg.use_bookorbit and not O.spec then
                    O.problem("nosource", "BookOrbit source not registered: Bookshelf missing, too old (needs source API 1), or turned off")
                end
            end)
        end
    elseif cfg.use_bookorbit and cfg.bookorbit_on ~= false then
        O.problem("nobo", "BookOrbit plugin not found: BookOrbit shelves are off")
    end
    step("hero", O.hookHero)
    step("flash", O.hookFlash)
    step("popup flash", O.hookPopupFlash)
    step("BookOrbit search", O.hookSearch)
    step("BookOrbit library", O.hookBoLibrary)
    -- Return To shelf (off by default): Bookshelf's instance may come a moment later
    if cfg.return_shelf then
        local ok, done = pcall(O.hookReturnShelf)
        if not (ok and done) then
            UIManager:scheduleIn(1, function() step("Return To shelf", O.hookReturnShelf) end)
            UIManager:scheduleIn(3, function() step("Return To shelf", O.hookReturnShelf) end)
        end
    end
    -- Offline Library: new books since last time, quietly, once shortly after start
    if cfg.offline_library and O.Genres.autoOn("wifi") then
        UIManager:scheduleIn(20, function()
            if O.isWifiOn() then
                O.Genres._force_list = true -- gated Wi-Fi start (offline_update) checks the list
                step("Offline Library", O.Genres.build, true)
            end
        end)
    end
    step("Remove From Device button", O.registerFileDialogButton)
    step("close-only menu", O.hookCloseOnlyMenu)
    step("footer critter", O.hookFooterCritter)
    -- test 41 (TK's log Dec 18: on Bookshelf close it freed 2-9 MB for ~0.4 s, 16 times):
    -- not at every close; test 18: again, but only after real growth. After the footer
    -- critter on purpose: the paging check wraps the same footer build, outermost, so
    -- arm()'s guard (remembered by the critter hook) covers it with Bookshelf's own
    -- footer as the fallback, and no second remember() reports a false pre-change
    step("memory on close", O.hookShelfTrim)
    if cfg.home_button then step("Home button", O.hookHomeButton) end
    if cfg.mark_not_on_device or not O.Queue.isEmpty() then step("Not On Device mark", O.Extras.hookNotOnDeviceMark) end
    step("rewrite stock chips", O.applyAutoRewrite)
    -- test56: a genre pick a restart interrupted resumes on its own
    if O.resumeGenreRewrite then
        UIManager:scheduleIn(8, function() step("genre rewrite resume", O.resumeGenreRewrite) end)
    end
    O.arm()
    if cfg.diagnostics then step("diagnostics", O.startDiag) end
end

local booted = false

function OrbitShelf:init()
    self:onDispatcherRegisterActions() -- 2.2.12: gestures
    if not booted then
        booted = true
        UIManager:nextTick(function() step("start-up", boot) end)
        logger.info(TAG, string.format("loaded (plugin), version %s", O.VERSION or "?"))
        -- 2.2.11: with Diagnostics on, one line on the language (Translation Diagnostics has its own file)
        if O.cfg.diagnostics and O.i18n then logger.info(TAG, O.i18n.describe()) end
    end
    -- the file manager's menu (Tools, unless the Add-ons patch shows it)
    if self.ui and self.ui.menu and not self.ui.document then
        self.ui.menu:registerToMainMenu(self)
    end
    -- 2.2.7 (TK): the home screens' book menus, and Get Setup once (any home screen)
    if self.ui and not self.ui.document then
        step("home screens", O.HomeScreens.onFileManager, self.ui)
        if not cfg.setup_walk_seen then
            UIManager:scheduleIn(2, function() step("setup", O.Setup.maybeShow) end)
        end
    end
    -- back home after finishing a book: Next In Series asks once the home screen is up
    if self.ui and not self.ui.document and O.Extras.hasPending() then
        UIManager:scheduleIn(1, function() step("next in series", O.Extras.offerNext) end)
    end
end

-- 2.2.12 (TK, plan row 76): gestures. KOReader's Gesture manager (and its other action lists)
-- can open Reading Stats for the book being read (on the home screen: the last book read), or
-- All Time. All are General, so they show in both lists (TK). None is set by default.
local Dispatcher = require("dispatcher")
function OrbitShelf:onDispatcherRegisterActions()
    if self.gestures_done then return end
    self.gestures_done = true
    -- 2.2.15 (TK): two for each page, one per side, with this device's name; the BookOrbit ones
    -- only with BookOrbit on, and only the sides Reading Stats Source shows
    local T = require("ffi/util").template
    local okN, dev = pcall(O.deviceName)
    dev = okN and type(dev) == "string" and dev ~= "" and dev or _("this device")
    local bo = not (O.boActive and not O.boActive())
    local src = O.cfg and O.cfg.stats_sources
    local want_dev = not bo or src ~= "bookorbit"
    local want_bo = bo and src ~= "device"
    local list = {}
    if want_dev then list[#list + 1] = { "orbitshelf_stats_device", "OrbitShelfStatsDevice", T(_("OrbitShelf: Reading Stats · %1"), dev) } end
    if want_bo then list[#list + 1] = { "orbitshelf_stats_bookorbit", "OrbitShelfStatsBookOrbit", _("OrbitShelf: Reading Stats · BookOrbit") } end
    if want_dev then list[#list + 1] = { "orbitshelf_all_time_device", "OrbitShelfAllTimeDevice", T(_("OrbitShelf: All Time · %1"), dev) } end
    if want_bo then list[#list + 1] = { "orbitshelf_all_time_bookorbit", "OrbitShelfAllTimeBookOrbit", _("OrbitShelf: All Time · BookOrbit") } end
    for k = 1, #list do
        Dispatcher:registerAction(list[k][1], { category = "none", event = list[k][2], title = list[k][3],
            general = true, separator = k == #list or nil })
    end
end

-- the open book's stats (KOReader's statistics written first, so they're up to the page)
function OrbitShelf:openStats(view, src)
    local path = self.ui and self.ui.document and self.ui.document.file
    local props = path and self.ui.doc_props or nil
    -- not reading: the last book opened (KOReader's history)
    if not path and view ~= "all" then
        local okH, RH = pcall(require, "readhistory")
        local h = okH and type(RH) == "table" and type(RH.hist) == "table" and RH.hist[1]
        path = h and h.file
        if not path then
            UIManager:show(require("ui/widget/infomessage"):new{ text = _("Open a book first."), timeout = 3 })
            return true
        end
    end
    if props and self.ui.statistics and type(self.ui.statistics.insertDB) == "function" then
        pcall(self.ui.statistics.insertDB, self.ui.statistics)
    end
    step("gesture: " .. view .. (src and (" · " .. src) or ""), function()
        local ok, BP = pcall(require, "orbitshelf_bookpage")
        if ok and BP.statsForPath then BP.statsForPath(path, view, src, props) end
    end)
    return true
end
function OrbitShelf:onOrbitShelfStatsDevice() return self:openStats("stats", "kobo") end
function OrbitShelf:onOrbitShelfStatsBookOrbit()
    if O.boActive and not O.boActive() then
        UIManager:show(require("ui/widget/infomessage"):new{ text = _("BookOrbit is off: Settings › BookOrbit › Use BookOrbit."), timeout = 3 })
        return true
    end
    return self:openStats("stats", "bookorbit")
end
function OrbitShelf:onOrbitShelfAllTimeDevice() return self:openStats("all", "kobo") end
function OrbitShelf:onOrbitShelfAllTimeBookOrbit()
    if O.boActive and not O.boActive() then
        UIManager:show(require("ui/widget/infomessage"):new{ text = _("BookOrbit is off: Settings › BookOrbit › Use BookOrbit."), timeout = 3 })
        return true
    end
    return self:openStats("all", "bookorbit")
end

function OrbitShelf:addToMainMenu(menu_items)
    step("menu", O.addMainMenu, menu_items)
end

-- Wi-Fi back: a paused Genres / Offline Library run carries on, new books are added
function OrbitShelf:onNetworkConnected()
    step("Wi-Fi back", O.Genres.onWifi)
    -- the Queue: once, a little after the connect (1.3.1)
    step("queue", O.Queue.onWifi)
    if O.CatchUp then step("bookorbit catch-up", O.CatchUp.connected) end
    if cfg.bookorbit_offline and O.saveBoCollections then
        UIManager:scheduleIn(8, function() step("BookOrbit collections", O.saveBoCollections) end)
    end
end
-- test 40: page turns count as real reading for the BookOrbit catch-up (a number, nothing else)
function OrbitShelf:onPageUpdate(page)
    if O.CatchUp then O.CatchUp.pageTurned(page) end
end

-- going to sleep: the background lookups stop (they carry on when Wi-Fi is back)
-- 2.0.0: Simple UI's Start With Home Screen puts its home back on top after sleep,
-- over a Bookshelf left open. Bookshelf closes any "homescreen" above it at the next
-- Wi-Fi change (its _evictHomescreenOverlay), so the shelf popped up by itself once
-- Wi-Fi connected. A second after waking (and after the sleep screen goes), if Simple
-- UI's home sits over the shelf and no book is open, the shelf under it is closed.
local wake_check
local function closeShelfUnderHome()
    wake_check = nil
    local RUI = package.loaded["apps/reader/readerui"]
    if RUI and RUI.instance then return end
    if require("device").screen_saver_lock then return end -- OutOfScreenSaver checks again
    local stack = UIManager._window_stack
    if type(stack) ~= "table" then return end
    local shelf
    if cfg.diagnostics then
        local names = {}
        for _i, entry in ipairs(stack) do names[#names + 1] = tostring(entry and entry.widget and entry.widget.name) end
        logger.info(TAG, "diag: wake window stack: " .. table.concat(names, " > "))
    end
    for _i, entry in ipairs(stack) do
        local w = entry and entry.widget
        if type(w) == "table" then
            if w.name == "bookshelf" then
                shelf = w
            elseif shelf and (w.name == "homescreen" or w.name == "simpleui" or w.name == "home") then -- test52 wake showed stock library
                logger.info(TAG, "woke to Simple UI's home over Bookshelf: closing Bookshelf under it")
                local ok = type(shelf.onClose) == "function" and pcall(shelf.onClose, shelf)
                if not ok then UIManager:close(shelf) end
                return
            end
        end
    end
end
local function checkShelfAfterWake()
    if wake_check then UIManager:unschedule(wake_check) end
    wake_check = function() step("shelf under home after wake", closeShelfUnderHome) end
    UIManager:scheduleIn(1, wake_check)
end

-- 2.2.18 test 28b (TK, after Storefront's memory conductor): when memory is short, let go of
-- what can be built again (the open stats books, X-Ray's cache); nothing saved is touched.
-- Storefront's conductor (if installed) sends MemoryReclaim; the save calls it too
-- test 40 (TK's log Dec 18: KOReader 80 -> 327 MB, never back; Lua itself 60-80 MB): when
-- Bookshelf closes and before sleep, a full clean-up and the freed memory handed back to the
-- Kobo (malloc_trim). Quick and silent; no restart prompt (TK: "can be annoying")
local trim_fn, trim_cdef
local function rssKB()
    local f = io.open("/proc/self/status", "r")
    if not f then return nil end
    local t = f:read("*a")
    f:close()
    return tonumber(t:match("VmRSS:%s*(%d+)"))
end
-- test 45 (TK's memory audit, Dec 19): a helper (a genre lookup, a list writer, the details
-- index) shares KOReader's memory until it ends; a full clean-up in KOReader then writes to
-- every shared page and the Kobo has to copy them (up to the whole Lua heap). So the
-- clean-up and the hand-back wait for the helpers: checked again every 5 s, 12 times at most
-- (a minute), then left to the next close or sleep. Nothing runs while asleep.
-- test 46 (TK's log Dec 19, 7:05-7:09 PM: a helper ran over a minute and the log didn't say
-- which): also returns what's running, for the diag line
function O.helpersAlive()
    local G = O.Genres
    local what = {}
    if G and type(G.jobs) == "table" then
        local n = 0
        for _k in pairs(G.jobs) do n = n + 1 end
        if n > 0 then what[#what + 1] = n .. " genre/save helper(s)" end
    end
    if type(O.list_writers) == "table" then
        for pid, name in pairs(O.list_writers) do what[#what + 1] = "list helper '" .. tostring(name) .. "' (" .. tostring(pid) .. ")" end
    end
    if #what > 0 then return true, table.concat(what, ", ") end
    return false
end
local trim_wait_fn, trim_wait_n, reclaim_trim_fn
local function trimLater(why)
    if trim_wait_fn then return end -- already waiting
    trim_wait_n = 0
    trim_wait_fn = function()
        trim_wait_n = trim_wait_n + 1
        if O.helpersAlive() then
            if trim_wait_n >= 12 then
                trim_wait_fn = nil
                if cfg.diagnostics then logger.info(TAG, "diag: memory hand-back (" .. tostring(why) .. "): still running after a minute: " .. tostring(select(2, O.helpersAlive())) .. "; left for the next one") end
                return
            end
            UIManager:scheduleIn(5, trim_wait_fn)
            return
        end
        trim_wait_fn = nil
        O.trimMemory(tostring(why) .. ", after the helper")
    end
    UIManager:scheduleIn(5, trim_wait_fn)
end
-- 2.2.18 test 18 (TK's log Dec 23: ticking books in Remove / Download took KOReader from
-- 155 to 270 MB, all of it freed by one clean-up): clean up after a popup or a window only
-- once KOReader has grown this much since the last clean-up, so most taps cost nothing
local GROWN_KB = 16 * 1024 -- test52 retained floor: hand back sooner on close
-- test60 (RSS ratchet 96.7 -> 198.9 MB while browsing, Lua itself cleaning up): growth
-- since the floor alone misses a slow climb in small steps, so there is also an absolute
-- ceiling. A full (close) check acts at 8 MB of growth or at the ceiling; a non-full
-- check acts at the ceiling. Bookshelf's sized-cover cache sat at 16.1 MB under a 32 MB
-- budget and was never evicted, so its budget is capped (bytes) at hand-back time
local CEILING_KB = 140 * 1024
-- test61 (Bear final logs: sampled RSS 253 MB, floor ratcheted to
-- 231-235 MB, ceiling 140 ineffective): act BEFORE the ceiling, at
-- 132 MB, on every paging/close/reclaim check, and the floor may
-- never sit above the ceiling -- a clean-up that lands at 208 MB
-- must not make 208 the new normal the next climb is measured from
local ACT_KB = CEILING_KB - 8 * 1024
local FULL_GROWN_KB = 8 * 1024
local COVER_BUDGET_CAP = 12 * 1024 * 1024
-- test 19: or sooner when the Kobo itself is short and there is something to get back
-- test 48 (TK's log Dec 26: +28 MB with 30 MB free and nothing was done): short of memory it acts
-- at any growth, and first ends a list refresh and lets go of what can be built again
local LOW_FREE_KB, LOW_GROWN_KB = 80 * 1024, 2 * 1024
local IDLE_S = 1.5 -- after the last popup redraw or close, so it isn't between quick taps
local function freeKB()
    local f = io.open("/proc/meminfo", "r")
    if not f then return nil end
    local t = f:read("*a")
    f:close()
    return tonumber(t:match("MemAvailable:%s*(%d+)"))
end
-- real time (not CPU time): what a clean-up is felt as
local function nowMs()
    local ok, time = pcall(require, "ui/time")
    if ok and type(time) == "table" and time.now then return time.to_ms(time.now()) end
    return os.clock() * 1000
end
local mem_floor = rssKB() -- KOReader's size at start, then after each clean-up
-- revised (Bear HIGH): the floor is clamped to the ceiling from
-- the very first sample, not only after a clean-up; a start
-- already over the ceiling must not make that the normal floor
if mem_floor and mem_floor > CEILING_KB then mem_floor = CEILING_KB end
local mem_peak = mem_floor -- highest RSS sampled at a memory check (device proof)
local check_fn, check_full
local last_cleanup_ms, last_trim_ms -- coalescing: no collect storm, no double hand-back
local mem_retry_fn -- one throttled-check retry waiting (revised again, Bear HIGH)
-- A check/trim turned away by a throttle is retried once the
-- window passes, instead of waiting for the next close/page that
-- may not come. Coalesced: one retry at a time, full wins.
local function scheduleMemRetry(why, full, delay_ms)
    if mem_retry_fn then return end
    local delay = math.max(0.2, (delay_ms or 0) / 1000 + 0.1)
    mem_retry_fn = function()
        mem_retry_fn = nil
        if O.memoryCheck then O.memoryCheck(why, full) end
    end
    UIManager:scheduleIn(delay, mem_retry_fn)
end
O.rssKB = rssKB
-- Bookshelf's sized-cover cache budget in bytes, or nil when the cache is not loaded
-- or the field is not a number (then nothing here touches it)
local function coverBudget()
    local ok, budget = pcall(function()
        local SCC = package.loaded["lib/bookshelf_scaled_cover_cache"]
        if type(SCC) == "table" and type(SCC._byte_budget) == "number" then return SCC._byte_budget end
        return nil
    end)
    return ok and budget or nil
end
-- Bear test60 gap-check: the ceiling is device proof only, so every
-- paging / close / sleep memory line carries the same snapshot: RSS,
-- Lua, device free, floor, ceiling, retained above the floor, the
-- the session peak sampled (never reset) and VmHWM since the
-- diagnostics detail-line reset, and
-- whether a helper is running (no clean-up or hand-back beside one)
local function hwmKB()
    local f = io.open("/proc/self/status", "r")
    if not f then return nil end
    local t = f:read("*a")
    f:close()
    return tonumber(t:match("VmHWM:%s*(%d+)"))
end
local clampCoverBudget -- below; every memory path clamps (test62)
local cover_budget_transitions = 0
local function memSnapshot(rss)
    -- Bear test62 audit: clamping before reading made the logged
    -- budget 12.0 by construction. Log the pre-clamp value and how
    -- many times it had been restored above the cap instead.
    local budget_before = coverBudget()
    if clampCoverBudget then clampCoverBudget("memory snapshot") end
    rss = rss or rssKB()
    -- Bear test61 audit (HIGH): diagnostics resets VmHWM after every
    -- detail line (clear_refs), so VmHWM here is peak since that
    -- reset, never "since start", and it falls. The one session
    -- peak is mem_peak: the highest RSS or VmHWM sample seen, kept
    -- in memory and never reset (a lower bound on the true peak).
    local hwm = hwmKB()
    if hwm and (not mem_peak or hwm > mem_peak) then mem_peak = hwm end
    if rss and (not mem_peak or rss > mem_peak) then mem_peak = rss end
    -- Bear revised audit: one shared session peak via O, so the
    -- diagnostics detail line and this snapshot cannot disagree
    if O._session_peak_kb and (not mem_peak or O._session_peak_kb > mem_peak) then
        mem_peak = O._session_peak_kb
    end
    if mem_peak and mem_peak ~= O._peak_traced_kb then
        -- TK tracer (Dec 30): every new session peak, with source
        O._peak_traced_kb = mem_peak
        if cfg.diagnostics then
            logger.info(TAG, string.format(
                "tracer: session peak now %.1f MB (rss %s MB, VmHWM-since-reset %s MB, version %s)",
                mem_peak / 1024, rss and string.format("%.1f", rss / 1024) or "?",
                hwm and string.format("%.1f", hwm / 1024) or "?",
                tostring(O.VERSION or "?")))
        end
    end
    O._session_peak_kb = mem_peak
    local alive, what = O.helpersAlive()
    local function mb(kb) return kb and string.format("%.1f", kb / 1024) or "?" end
    local budget = coverBudget()
    return string.format("version %s, RSS %s MB, Lua %.1f MB, device free %s MB, floor %s MB,"
        .. " ceiling %.0f MB, retained %s MB, session peak sampled (never reset) %s MB, VmHWM since last detail reset %s MB,"
        .. " cover budget %s (before clamp %s, re-capped %d times, last restore %s), helper %s",
        tostring(O.VERSION or "?"), mb(rss), collectgarbage("count") / 1024, mb(freeKB()), mb(mem_floor),
        CEILING_KB / 1024, mb(rss and mem_floor and rss - mem_floor or nil),
        mb(mem_peak), mb(hwm),
        budget and string.format("%.1f MB", budget / 1048576) or "n/a",
        budget_before and string.format("%.1f MB", budget_before / 1048576) or "n/a",
        cover_budget_transitions,
        tostring(O._cover_budget_last_restore or "none seen"),
        alive and tostring(what) or "none")
end
-- test60: a clean-up that got back under 1 MB must not raise the floor to the new
-- plateau, or the next climb is measured from the plateau and the ratchet repeats.
-- The floor only moves up when real memory came back; it can always move down
local function updateFloor(before_kb, after_kb)
    if not after_kb then return end
    if before_kb and after_kb > before_kb - 1024 then
        -- no real recovery: floor does not rise at all
        mem_floor = math.min(mem_floor or after_kb, after_kb)
    else
        mem_floor = after_kb
    end
    -- test61: never above the ceiling, whatever came back
    if mem_floor and mem_floor > CEILING_KB then mem_floor = CEILING_KB end
end
-- test60: cap Bookshelf's sized-cover budget. Only the number is lowered; Bookshelf
-- evicts its own covers on its own use. Nothing of another owner's is freed here, and
-- an absent cache or a non-number budget is a no-op
clampCoverBudget = function(why) -- why: path that found it restored
    pcall(function()
        local SCC = package.loaded["lib/bookshelf_scaled_cover_cache"]
        if type(SCC) ~= "table" then return end
        local before = SCC._byte_budget
        if type(before) ~= "number" or before <= COVER_BUDGET_CAP then return end
        SCC._byte_budget = COVER_BUDGET_CAP
        cover_budget_transitions = cover_budget_transitions + 1
        -- test63: name the last restore so the count is evidence,
        -- not noise (revised8: 71 at a constant logged 12 MB)
        O._cover_budget_last_restore = string.format("%.1f MB found at %s",
            before / 1048576, tostring(why or "memory path"))
        if cfg.diagnostics then
            logger.info(TAG, string.format("diag: Bookshelf sized-cover budget %.1f -> %.1f MB"
                .. " (restored above cap, found at %s; capped, Bookshelf evicts on its own use, nothing freed here)",
                before / 1048576, COVER_BUDGET_CAP / 1048576, tostring(why or "memory path")))
        end
    end)
end
-- test 47 (outside audits): a hand-back skipped at sleep (a helper was running) is done once
-- when the last helper ends (listHelper calls this); nothing repeats
O.clampCoverBudget = clampCoverBudget -- diag step path clamps too (Bear audit)
function O.helperEnded()
    if not O._trim_owed then return end
    UIManager:nextTick(function()
        if O._trim_owed and not O.helpersAlive() then
            O._trim_owed = nil
            O.trimMemory("after the helper, owed from sleep")
        end
    end)
end
function O.cancelTrimWait()
    if trim_wait_fn then UIManager:unschedule(trim_wait_fn) trim_wait_fn = nil end
    if reclaim_trim_fn then UIManager:unschedule(reclaim_trim_fn) reclaim_trim_fn = nil end
    if mem_retry_fn then UIManager:unschedule(mem_retry_fn) mem_retry_fn = nil end
    if check_fn then UIManager:unschedule(check_fn) check_fn, check_full = nil, nil end
end
local function memoryCheckNow(why, full)
    clampCoverBudget("memory check") -- test61: 12 MB consistently, not 32 between hand-backs
    local rss = rssKB()
    if not rss then return end
    mem_floor = math.min(mem_floor or rss, rss)
    if mem_floor > CEILING_KB then mem_floor = CEILING_KB end
    local grown = rss - mem_floor
    local free = freeKB()
    if free and free < LOW_FREE_KB then
        if O.stopRefresh then pcall(O.stopRefresh, string.format("%.0f MB free", free / 1024)) end
        if O.reclaim and (O._reclaimed_at or 0) < os.time() - 20 then
            O._reclaimed_at = os.time()
            pcall(O.reclaim, "soft")
        end
    end
    local low = free and free < LOW_FREE_KB and grown >= LOW_GROWN_KB
    -- test60: the ceiling acts even when growth since the floor is small, and a full
    -- (close) check acts sooner than a non-full one; the low-free path is unchanged
    local over = rss >= ACT_KB -- test61: act before/at the ceiling
    local threshold = full and FULL_GROWN_KB or GROWN_KB
    local function left(note)
        if cfg.diagnostics then
            logger.info(TAG, string.format("diag: memory check (%s): left%s; %s",
                why, note or "", memSnapshot(rss)))
        end
    end
    if grown < threshold and not low and not over then left() return end
    if full then
        -- coalescing: a hand-back moments ago (e.g. the reclaim's next-tick trim on
        -- this same close) already did this work; the next close or page retries.
        -- Revised (Bear HIGH, collect storm): being at/over the
        -- 132 MB action point no longer bypasses the throttle --
        -- that is exactly when repeated closes were collecting
        -- back to back. The window is longer while over.
        local trim_window = over and 10000 or 3000
        -- Revised again (Bear HIGH): low device-free no longer
        -- bypasses the throttle either -- with the floor clamped
        -- at the ceiling, grown is huge at high RSS, so low was
        -- true on every close/page and collected back to back.
        -- Low still triggers the check and the soft reclaim
        -- above; the hand-back itself is throttled, with a retry
        -- scheduled for when the window passes.
        if last_trim_ms and nowMs() - last_trim_ms < trim_window then
            scheduleMemRetry(why, true, trim_window - (nowMs() - last_trim_ms))
            left(" (handed back moments ago; retry scheduled)") return
        end
        O.trimMemory(why) return
    end
    -- while a popup is in use: the clean-up only (no hand-back), and not beside a helper
    if O.helpersAlive() then left(" (helper running, no clean-up beside it)") return end
    -- test60: with the floor no longer raised after a no-recovery clean-up, growth
    -- stays over the threshold, so collect-only checks are throttled (the paging
    -- check's own 12 s cadence still gets through)
    -- revised (Bear HIGH): over the action point does not bypass
    -- this throttle either; paging at/over 132 MB was collecting
    -- on every check. Revised again: low device-free does not
    -- bypass it either (see the full check above); a retry is
    -- scheduled instead of dropping the clean-up.
    if last_cleanup_ms and nowMs() - last_cleanup_ms < 10000 then
        scheduleMemRetry(why, false, 10000 - (nowMs() - last_cleanup_ms))
        left(" (cleaned up moments ago; retry scheduled)") return
    end
    local t0 = nowMs()
    collectgarbage("collect")
    last_cleanup_ms = nowMs()
    local after = rssKB() or rss
    updateFloor(rss, after)
    if cfg.diagnostics then
        logger.info(TAG, string.format("diag: memory check (%s): cleaned up%s, KOReader %.1f -> %.1f MB in %d ms; %s",
            why, low and " (device short)" or "", rss / 1024, after / 1024, math.floor(nowMs() - t0), memSnapshot(after)))
    end
end
-- once, a moment after the screen is drawn; a newer ask replaces the one waiting
function O.memoryCheck(why, full)
    if check_fn then UIManager:unschedule(check_fn) end
    check_full = check_full or full
    check_fn = function()
        local f = check_full
        check_fn, check_full = nil, nil
        step("memory check", memoryCheckNow, why, f)
    end
    UIManager:scheduleIn(IDLE_S, check_fn)
end
-- test60: while paging the shelf nothing checked memory, so RSS climbed page by page.
-- The footer build is the page-drawn signal diagnostics already uses; at most one
-- check every 12 s, only at or over the ceiling, never beside a helper, and collect
-- only through the non-full path above (which re-checks helpers when it runs, and
-- coalesces with any close check already waiting, keeping its full flag)
local last_page_check = 0
local function pagingCheck()
    local now = os.time()
    -- revised (Bear HIGH, collect storm): back to the 12 s cadence
    -- the comment above promises; 4 s paging checks at/over the
    -- action point collected far too often for the gain
    clampCoverBudget("shelf paging") -- every page, before the throttle
    if now - last_page_check < 12 then return end
    last_page_check = now
    local rss = rssKB()
    if cfg.diagnostics then
        logger.info(TAG, "diag: memory check (shelf paging): " .. memSnapshot(rss))
    end
    if O.helpersAlive() then return end -- never clean up beside a helper
    if rss and rss >= ACT_KB then O.memoryCheck("shelf paging", false) end
end
function O.trimMemory(why)
    clampCoverBudget("hand-back entry") -- test62: even a throttled/deferred hand-back clamps
    -- Revised again (Bear HIGH): direct callers (stats closed,
    -- save finished, after a helper) are throttled here, in the
    -- one place every hand-back goes through, not only on the
    -- memory-check path. Sleep is exempt: it is the final
    -- hand-back before the device rests, once per sleep. A
    -- throttled hand-back schedules its retry.
    if why ~= "sleep" and last_trim_ms then
        local rss_now = rssKB()
        local trim_window = (rss_now and rss_now >= ACT_KB) and 10000 or 3000
        local since = nowMs() - last_trim_ms
        if since < trim_window then
            if cfg.diagnostics then
                logger.info(TAG, string.format(
                    "diag: memory hand-back (%s): handed back %.1f s ago; retry scheduled; %s",
                    tostring(why), since / 1000, memSnapshot(rss_now)))
            end
            scheduleMemRetry(why, true, trim_window - since)
            return
        end
    end
    local alive, what = O.helpersAlive()
    if alive then
        if cfg.diagnostics then logger.info(TAG, "diag: memory hand-back (" .. tostring(why) .. "): waits, running: " .. tostring(what) .. "; " .. memSnapshot()) end
        -- asleep: no waiting (timers don't run); the wake or the next close does it
        if not (why == "sleep") then trimLater(why) else O._trim_owed = true end
        return
    end
    local t0 = nowMs()
    local rss0 = rssKB()
    clampCoverBudget("hand-back") -- test60: before the clean-up; Bookshelf evicts on its own use
    collectgarbage("collect")
    O.trimmed_at = os.time()
    last_trim_ms, last_cleanup_ms = nowMs(), nowMs()
    pcall(function()
        local SCC = package.loaded["lib/bookshelf_scaled_cover_cache"]
        if type(SCC) == "table" and type(SCC.resetOrphanBytes) == "function" then SCC:resetOrphanBytes() end
    end)
    local trimmed = false
    pcall(function()
        local ffi = require("ffi")
        if not trim_cdef then
            trim_cdef = true
            pcall(ffi.cdef, "int malloc_trim(size_t pad);")
        end
        if not trim_fn then trim_fn = ffi.C.malloc_trim end
        trim_fn(0)
        trimmed = true
    end)
    local rss1 = rssKB()
    updateFloor(rss0, rss1) -- test60: no floor raise after a no-recovery hand-back
    if cfg.diagnostics then
        logger.info(TAG, string.format("diag: memory hand-back (%s): KOReader %s -> %s MB%s in %d ms; %s", tostring(why),
            rss0 and string.format("%.1f", rss0 / 1024) or "?", rss1 and string.format("%.1f", rss1 / 1024) or "?",
            trimmed and "" or " (no malloc_trim here)", math.floor(nowMs() - t0), memSnapshot(rss1)))
    end
end

-- Bookshelf or BookOrbit's own window closing: a check (see memoryCheck)
function O.hookShelfTrim()
    local function hook(mod, why)
        local ok, C = pcall(require, mod)
        if not ok or type(C) ~= "table" or rawget(C, "_orbitshelf_trim") or type(C.onCloseWidget) ~= "function" then return end
        C._orbitshelf_trim = true
        O.remember(C, "onCloseWidget")
        local orig = C.onCloseWidget
        C.onCloseWidget = function(...)
            -- test 48: what its offline lists were made of goes with the window
            if why == "BookOrbit closed" and O.BoOffline then pcall(O.BoOffline.forget) end
            -- test60: at or over the ceiling, let go of the rebuildable caches first
            -- (the existing soft reclaim; pointers and the manifest are untouched),
            -- so the full check that follows can actually hand the memory back
            local rss = rssKB()
            if rss and rss >= ACT_KB and O.reclaim then pcall(O.reclaim, "soft") end
            O.memoryCheck(why, true)
            return orig(...)
        end
    end
    hook("lib/bookshelf_widget", "Bookshelf closed")
    hook("bookorbit_catalog", "BookOrbit closed")
    -- test60: the paging check rides the footer build, the same page-drawn signal
    -- diagnostics wraps. No remember() here: the footer critter hook already
    -- remembered this function, this wrapper sits outermost under arm()'s guard,
    -- and Bookshelf's own footer stays the fallback. Diagnostics wraps outside
    -- both, as before. Absent Bookshelf or footer: no paging check, nothing else
    local ok, BW = pcall(require, "lib/bookshelf_widget")
    if ok and type(BW) == "table" and not BW._orbitshelf_mem_page
            and type(BW._buildPaginationFooter) == "function" then
        BW._orbitshelf_mem_page = true
        local orig_footer = BW._buildPaginationFooter
        BW._buildPaginationFooter = function(...)
            pcall(pagingCheck)
            return orig_footer(...)
        end
    end
end

-- test 45 (TK's memory audit): soft lets go of the big rebuildable caches (Stats unless it's
-- on screen, X-Ray, the list pieces); critical also the genre tags and lists, History's
-- files and, with no helper running, a full clean-up. Nothing saved is touched, and a
-- running Bulk Download or save carries on (pausing it would ask to resume at every wake).
function O.reclaim(level)
    clampCoverBudget("reclaim") -- test62: reclaim path clamps too (was flipping to 32)
    -- test 29: the list pieces held, read again when needed; test 48: BookOrbit's offline lists,
    -- the device covers and the saved details in hand too
    -- test 50: every resident map that can be built again, in one place (the cover
    -- index, the book-page strips/state, which library every book is in too)
    local mods = { O.Stats, O.XRay, O.Lists, O.BoOffline, O.Library, O.Offline,
        O.BoCovers, O.BookPage, O.Libs, O.Genres, O.Bulk, O.BulkPick, O.Watch, O.Store, O.Glimpse }
    -- test59 (Bear HIGH16): Library too while a Book Page / Stats page is
    -- shown: its forget frees the device covers that page is painting
    local page_shown = (O.BookPage and O.BookPage.isShown and O.BookPage.isShown())
        or (O.Stats and O.Stats.isShown and O.Stats.isShown())
    for i = 1, 15 do -- test52: nil holes (unloaded Stats/BookPage) must not stop/crash reclaim
        local m = mods[i]
        local shown = type(m) == "table" and ((m == O.Stats or m == O.BookPage) and m.isShown and m.isShown()
            or (m == O.Library and page_shown))
        if type(m) == "table" and type(m.forget) == "function" and not shown then
            pcall(m.forget)
        end
    end
    if O.menuForget then pcall(O.menuForget) end
    local crit = level == "critical"
    local cleaned = false
    if crit then
        local G = O.Genres
        if G and type(G.forgetTagsMemory) == "function" then pcall(G.forgetTagsMemory) end
        if G and type(G.forgetLeft) == "function" then pcall(G.forgetLeft) end
        if O.History and type(O.History.forget) == "function" then pcall(O.History.forget) end
        -- revised (Bear HIGH): repeated critical reclaims do not
        -- collect back to back either
        if not O.helpersAlive()
                and not (last_cleanup_ms and nowMs() - last_cleanup_ms < 10000) then
            collectgarbage("collect")
            last_cleanup_ms = nowMs()
            cleaned = true
        end
    end
    if O.cfg and O.cfg.diagnostics then
        O.logger.info(O.TAG, "diag: memory reclaim (" .. tostring(level) .. "): rebuildable caches let go"
            .. (crit and (cleaned and ", genre tags / lists and History too, cleaned up" or ", genre tags / lists and History too (clean-up skipped: a helper is running)") or "")
            .. "; " .. memSnapshot())
    end
    -- test60: dropping the references alone handed nothing back. At or over the
    -- ceiling with no helper running, hand back on the next tick (never inside the
    -- reclaim itself, which can run inside another window's close or a low-memory
    -- call). One pending at a time; when it fires it re-checks the ceiling and a
    -- hand-back moments ago, so a close check or the sleep hand-back that already
    -- did the work is not repeated. trimMemory itself still defers beside a helper
    if not reclaim_trim_fn and not O.helpersAlive() then
        local rss = rssKB()
        if rss and rss >= ACT_KB then
            reclaim_trim_fn = function()
                reclaim_trim_fn = nil
                local now_rss = rssKB()
                if not now_rss or now_rss < ACT_KB then return end
                if last_trim_ms and nowMs() - last_trim_ms < 10000 then return end
                O.trimMemory("after reclaim")
            end
            UIManager:nextTick(reclaim_trim_fn)
        end
    end
end
function OrbitShelf:onMemoryReclaim(level) O.reclaim(level) end

function OrbitShelf:onSuspend()
    if O.saveLog and O.Genres then
        pcall(O.saveLog, "going to sleep: running=%s paused=%s", tostring(O.Genres.running and true or false), tostring(O.Genres.paused and true or false))
    end
    if O.diag and O.diag.perf then pcall(O.diag.perf, "sleep") end
    if O.diag and O.diag.crash then pcall(O.diag.crash, "going to sleep") end
    if O.Watch then pcall(O.Watch.onSuspend) end
    if O.Genres and O.Genres.onSuspend then pcall(O.Genres.onSuspend) end
    if O.BoOffline and O.BoOffline.onSuspend then pcall(O.BoOffline.onSuspend) end
    if O.BulkPick and O.BulkPick.onSuspend then pcall(O.BulkPick.onSuspend) end
    if O.menuOnSuspend then pcall(O.menuOnSuspend) end
    if O.finishSleep then pcall(O.finishSleep) end -- test 40: the finish window comes back after the wake
    if O.CatchUp then pcall(O.CatchUp.suspend) end
    if O.cancelTrimWait then O.cancelTrimWait() end
    if wake_check then UIManager:unschedule(wake_check); wake_check = nil end
    -- 2.2.11: Translation Diagnostics' running summary, at each sleep
    if O.i18n and O.i18n.diagOn() then pcall(O.i18n.summary) end
    if O.Genres.running then step("sleep", O.Genres.stop, true) end
    if O.Bulk.running() then step("bulk download pause", O.Bulk.pause) end
    if O.Queue.running() then step("queue pause", O.Queue.pause) end
    if O.BookPage and O.BookPage.isShown() then step("book page close", O.BookPage.close) end
    if O.Settings and O.Settings.current then step("settings close", O.Settings.closeOnSleep) end
    step("save lists", O.flushPageCache, true) -- 2.2.18: big lists not here (quick)
    -- test 29 (TK): the list pieces around the shelf let go while asleep (read again on
    -- wake); test 50: the same unified reclaim as low memory, not three of its maps
    step("memory reclaim (sleep)", O.reclaim, "soft")
    -- test 45 (TK's memory audit): last, once the genre lookups are stopped and Bulk paused
    -- (it ran first, while their helpers were still alive), and after the lists are let go
    step("memory hand-back", O.trimMemory, "sleep")
    -- test60: the sleep reclaim's next-tick hand-back would otherwise fire on wake;
    -- the sleep hand-back above already did it (or owes it after the helper)
    if O.cancelTrimWait then O.cancelTrimWait() end
end

-- a book opening (1.3.14): the Book Page closes. Opened from BookOrbit's own "open
-- now?" after a download it stayed under the book, and after Close Bookshelf it was
-- left under the stock library. ShowingReader reaches the file browser's copy of the
-- plugin, ReaderReady the book's; the page is shared, so either closes it.
local function closeBookPage()
    -- 2.1.14: the stats page too (a highlight or X-Ray opens the book from it)
    if O.Stats and O.Stats.closeForBook then step("stats page close (book opened)", O.Stats.closeForBook) end
    if O.BookPage and O.BookPage.isShown() then step("book page close (book opened)", O.BookPage.close) end
end
function OrbitShelf:onShowingReader()
    closeBookPage()
end
function OrbitShelf:onReaderReady()
    closeBookPage()
    if O.CatchUp then step("catch-up: book open", O.CatchUp.opened, self.ui) end
    -- test 29 (TK): a book open: the list pieces around the shelf let go (read again after)
    if O.Lists then step("lists let go (book opened)", O.Lists.forget) end
    if O.diag and O.diag.crash then pcall(O.diag.crash, "reading (book open)") end
    -- 2.1.14: what More ▾ or a highlight asked for once this book is open
    if O.runAfterOpen then step("after open", O.runAfterOpen, self.ui) end
    -- 2.1.23: with Reading Stats on, count X-Ray lookups and ReadMastery's rewards for this book
    if O.cfg and O.cfg.bookpage_stats and O.XRay then
        step("x-ray lookups", O.XRay.hookLookups, self.ui)
        -- 2.2.17: dictionary look-ups and searches (where in the book), the book's history
        step("dictionary look-ups", O.XRay.hookDictionary, self.ui)
        step("searches", O.XRay.hookSearch, self.ui)
        step("book history", O.History.opened, self.ui)
        step("readmastery rewards", O.XRay.hookReadMastery)
    end
end

-- awake again: a Bulk Download paused by sleep asks whether to continue, once the
-- sleep screen is gone (with "tap to exit" the screen stays until OutOfScreenSaver)
function OrbitShelf:onResume()
    if O.saveLog and O.Genres then
        pcall(O.saveLog, "woke up: running=%s paused=%s", tostring(O.Genres.running and true or false), tostring(O.Genres.paused and true or false))
    end
    -- 2.1.30 (TK): after sleep the stats open on Device first (BookOrbit's side would
    -- fetch as soon as Wi-Fi is back); picking BookOrbit again works as before
    O.stats_after_wake = true
    if O.diag and O.diag.perf then pcall(O.diag.perf, "wake") end
    if O.diag and O.diag.crash then pcall(O.diag.crash, "awake after sleep") end
    if O.Watch then pcall(O.Watch.onResume) end
    if O.menuOnResume then pcall(O.menuOnResume) end
    -- test65: slept during the finishing steps: redraw them and run
    -- their writer check now, before the queued summary check
    if O.Genres and O.Genres.finishWake then pcall(O.Genres.finishWake) end
    if O.finishWake then pcall(O.finishWake) end
    checkShelfAfterWake()
    if O.Bulk.running() then step("bulk download resume", O.Bulk.offerResume) end
end

function OrbitShelf:onOutOfScreenSaver()
    -- test66: a creating-list pop held by sleep retries here too
    -- (onResume can fire under the sleep screen); Watch's retry
    -- and the finishWake guards make the double call single-flight
    if O.Watch then pcall(O.Watch.onResume) end
    if O.menuOutOfScreenSaver then pcall(O.menuOutOfScreenSaver) end -- test67: home behind a live delete/save dialog
    checkShelfAfterWake()
    if O.Genres and O.Genres.finishWake then pcall(O.Genres.finishWake) end -- test65: finishing steps/check after the sleep screen
    if O.finishWake then pcall(O.finishWake) end -- a queued finish/removed dialog, if the wake retry ran out under the sleep screen
    if O.Bulk.running() then step("bulk download resume", O.Bulk.offerResume) end
    if O.Extras.hasPending() then step("next in series", O.Extras.offerNext) end
end

-- the last page of a book: Next In Series remembers what comes next (asks back home)
function OrbitShelf:onEndOfBook()
    if cfg.next_in_series then step("next in series", O.Extras.endOfBook, self.ui) end
end

-- 2.1.8: a book closing, with Reading Stats on: its stats are worked out and saved for
-- the Book Page a tick later (after KOReader's statistics have written its pages), so the
-- Book Page doesn't read the statistics again
function OrbitShelf:onCloseDocument()
    if O.diag and O.diag.perf then pcall(O.diag.perf, "book closed") end
    -- test 42: a book closed: spine lists are prepared again (its status / place may have changed)
    if O.prepSpineDirty then pcall(O.prepSpineDirty) end
    if O.diag and O.diag.crash then pcall(O.diag.crash, "in the library (after closing a book)") end
    if O.CatchUp then step("bookorbit catch-up", O.CatchUp.closing, self.ui) end
    if not cfg.bookpage_stats then return end
    local file = self.ui and self.ui.document and self.ui.document.file
    if type(file) ~= "string" then return end
    -- 2.2.17: the highlight / note count backup (only when it changed)
    step("book history at close", O.History.closing, self.ui)
    -- 2.1.11: the book's chapters (top level, at most 300), taken now while the book is open
    local toc, toc_total
    pcall(function()
        local rt = self.ui.toc
        if not rt then return end
        if type(rt.fillToc) == "function" then rt:fillToc() end
        local list = type(rt.toc) == "table" and rt.toc or {}
        local min_depth
        for _i, e in ipairs(list) do
            local dpt = tonumber(e.depth) or 1
            if not min_depth or dpt < min_depth then min_depth = dpt end
        end
        toc = {}
        for _i, e in ipairs(list) do
            if (tonumber(e.depth) or 1) == min_depth and tonumber(e.page) and #toc < 300 then
                toc[#toc + 1] = { title = tostring(e.title or ""):gsub("^%s+", ""):gsub("%s+$", ""), page = tonumber(e.page) }
            end
        end
        toc_total = self.ui.document:getPageCount()
    end)
    UIManager:nextTick(function()
        step("reading stats at close", function()
            local ok, Stats = pcall(require, "orbitshelf_stats")
            if ok and type(Stats) == "table" then Stats.saveOnClose(file, toc, toc_total) end
        end)
    end)
end

-- KOReader saving its settings (closing a book, exit, sleep): the saved lists, if changed
function OrbitShelf:onFlushSettings()
    step("save lists", O.flushPageCache, true) -- 2.2.18: big lists not here (quick)
end

return OrbitShelf
