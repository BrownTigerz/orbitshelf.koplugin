-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
local VERSION = "2.2.16"
local TAG = "orbitshelf " .. VERSION .. ":"
local SETTINGS_KEY = "orbitshelf_tweaks"
local MENU_ID = "orbitshelf_tweaks"
local SOURCE_ID = "bookorbit"

local logger = require("logger")
-- 2.2.11 (TK): OrbitShelf's own translations (locale/*.po); KOReader's for what it doesn't have
local I18n = require("orbitshelf_i18n")
I18n.version = VERSION
local _ = I18n.tr
local T = require("ffi/util").template
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")

-- One table the plugin's files share.
local O = { plugin = true, VERSION = VERSION, TAG = TAG, SOURCE_ID = SOURCE_ID }
package.loaded["orbitshelf_core"] = O

-- The old patch (2-orbitshelf-tweaks.lua 1.6.1 or older) loads before plugins and sets
-- this; then it is the one running and the plugin stays off.
if package.loaded["orbitshelf_tweaks_patch"] then
    O.idle = true
    logger.warn(TAG, "the old patch patches/2-orbitshelf-tweaks.lua is still installed and running,"
        .. " so the plugin stays off. Delete that file and restart.")
end
package.loaded["orbitshelf_tweaks_patch"] = true

local DEFAULTS = {
    -- Everything is off on a new install, so Bookshelf stays as it is until you turn
    -- things on (the critter's four kinds stay on, they only matter with the critter)
    use_bookorbit = false,         -- register BookOrbit as a shelf source
    bookorbit_on = true,           -- 2.2.7 (TK): Use BookOrbit, the master switch: off (or BookOrbit not installed) = this device only
    auto_rewrite_stock = false,    -- Series / Authors / Genres / Recent use BO data
    close_only_menu = false,       -- footer hamburger becomes a one-tap close X
    close_menu_side = "bottom",    -- "left" | "right" | "bottom" (= Bookshelf's own side)
    cache_ttl = 30 * 60,           -- soft refresh window (seconds)
    offline_ttl = 6 * 3600,        -- keep offline lists this long
    hero_pills = false,            -- Download / Remove / Open In BookOrbit on hero
    hero_sync = false,             -- Sync icon at the hero's bottom right
    hero_open = "bookorbit",       -- 2.2.14 (TK): a book on the device: the middle icon opens "bookorbit" | "bookpage"
    hero_button_size = "small",    -- hero buttons and icons: "small" | "medium" | "large"
    footer_critter = false,        -- replace bottom page nav with a critter
    critter_say_page = true,       -- critter says which page / books you're on
    critter_say_witty = true,      -- witty remarks
    critter_say_recs = true,       -- picks from the books on this page
    critter_say_quotes = true,     -- shelf sayings (plus your own file)
    flash_hero = false,            -- flash the hero clean when it shows another book
    flash_hero_every = 1,          -- with flash_hero: flash every Nth hero change (1 = every one)
    flash_shelf = false,           -- flash the shelf clean on every page turn
    -- Flash menu: these popups flash (full refresh) when they open and when they close
    flash_description = false,     -- Book Description popup
    flash_hold_menu = false,       -- OrbitShelf's hero hold menu (BookOrbit books)
    flash_download_menu = false,   -- the Not On Device window (Download / Open In BookOrbit …)
    flash_book_menu = false,       -- Bookshelf's own book menu (hold a book on the device)
    flash_shelf_editor = false,    -- Bookshelf's shelf editor (hold a shelf tab)
    return_shelf = false,          -- shelf (Bookshelf tab id) to show on open / book close; false = Bookshelf's own
    add_to_collection = false,     -- Add To Collection row in the hold / Not On Device menus
    bulk_download = false,         -- Bulk Download… row in the hold / Not On Device menus
    bulk_view = "two",            -- 2.2.10 (TK, m24): the bulk picker's view: "two" (two columns) | "list" | "covers"
    bulk_remove = false,           -- Bulk Remove… row in the hold / book menus (books on the device)
    read_status = false,           -- Reading Status… row in the hold / Not On Device / book menus
    next_in_series = false,        -- after finishing a book, back home: offer the next in its series
    offline_library = false,       -- keep every book's details and cover on the device
    diagnostics = false,           -- write what OrbitShelf does to crash.log
    language = "auto",             -- 2.2.11 (TK): Settings › Advanced › Language: "auto" (KOReader's) or a locale ("pt_BR", "ta", "en")
    lang_diag = false,             -- 2.2.11 (TK): Translation Diagnostics (koreader/orbitshelf-lang.log), off by itself after 3 days
    lang_diag_since = false,       -- when it was turned on
    search_bookorbit = false,      -- Bookshelf's search looks in BookOrbit instead of the device
    finished_days = 30,            -- Remove Finished Books: not opened here for this many days (0 = any time)
    readalong_download = "text",   -- a read-along EPUB: "text" | "narration" | "both" | "bookorbit"
    offline_update = "wifi",       -- Offline Library checks for new books: "wifi" | "refresh" | "both" | "manual"
    mark_not_on_device = false,    -- download mark, bottom-left, on BookOrbit covers not on the device
    mark_style = "auto",           -- the mark: "auto" (black or white by the cover) | "badge" (on a round disc)
    home_button = false,           -- footer: Home button opposite the close X / hamburger
    home_target = false,           -- Home goes to: false = page 1 of this shelf; a shelf id = that shelf's page 1
    hold_opens = "menu",           -- holding a BookOrbit book not on the device: "menu" (quick menu) | "page" (Book Page)
    bookpage_stats = true,         -- 2.1.7: Book Page: Reading Stats (the Description box's other side + the stats page); on by default from 2.1.35 (TK)
    stats_source = "kobo",         -- 2.1.10: the stats page's last pick, "kobo" (This Kobo) or "bookorbit"
    next_series_mode = "ask",      -- with next_in_series on: "ask" (a question back home) | "queue" (into the Queue)
    whats_new_seen = false,        -- the last version whose What's New note was shown
    -- 2.1.34: these were set in Look but never kept after a restart (only the keys here
    -- are saved). Their defaults are what they already were, so nothing looks different.
    colour_theme = "vibrant",      -- 2.1.15: Look › Colour Theme
    theme_base = false,            -- Custom: the preset it started from
    theme_custom = false,          -- Custom: its own colours { name = { r, g, b } }
    popup_style = "standard",      -- 2.1.23: Look › Popup Style: "standard" | "rainbow" | "solid" (2.1.34)
    popup_colour = "blue",         -- 2.1.34: Solid's colour (one of the 8)
    setup_seen = false,            -- 2.2.0: Quick Setup shown once
    setup_walk_seen = false,       -- 2.2.7 (TK): Get Setup shown once (Done, Skip or ✕), on any home screen
    bookpage_menu = "bottom",      -- 2.2.7 (TK): the Book Page in KOReader's book menu: "bottom" | "top" | "hold" (hold a book opens it)
    bookpage_cyberui = "button",   -- 2.2.7: CyberUI: "button" (in its hold sheet) | "hold"
    bookpage_aleph = "switch",     -- 2.2.7: Aleph: "switch" (Aleph's page, a Book Page ⇄ button) | "hold"
    stats_sources = "both",        -- 2.2.1 (TK): Books › Reading Stats Source: "device" | "bookorbit" | "both" (as before)
    year_source = false,           -- 2.2.1: Your Year's own side with Both: "kobo" | "bookorbit" (false: the page's)
    at_cards = false,              -- 2.2.1: All Time's cards: { order = { id }, on = { [id] = bool } } (false: defaults)
    book_cards = false,            -- 2.2.3: the stats page's cards, the same way
    stats_rows = false,            -- 2.2.9: the stats page's own rows: { order = { id }, off = { [id] = true } } (false: as always)
    pill_colours = false,          -- 2.1.36 (TK): Look › Pill Colours (off: plain pills, "standard")
    flash_popup = "flashui",       -- 2.1.17: Look › Screen Flashes, each kind: "ui" | "flashui" | "full"
    flash_bookpage = "full",
    flash_bookpage_change = "flashui",
    flash_stats = "full",
    flash_stats_change = "full",
}

-- What the patch (up to 1.6.1) had on by default. Someone who used the patch but never
-- changed a setting has nothing saved; they keep what they had, not the new all-off.
local PATCH_DEFAULTS_ON = { "use_bookorbit", "auto_rewrite_stock", "hero_pills", "hero_sync", "footer_critter" }

local cfg = {}
for k, v in pairs(DEFAULTS) do cfg[k] = v end
local came_from_patch = false
do
    local saved = G_reader_settings and G_reader_settings:readSetting(SETTINGS_KEY)
    if saved == nil and G_reader_settings and (G_reader_settings:readSetting("orbitshelf_tweaks_pages_2") ~= nil
            or G_reader_settings:readSetting("orbitshelf_tweaks_pages") ~= nil
            or G_reader_settings:readSetting("orbitshelf_genres") ~= nil) then
        for _i, k in ipairs(PATCH_DEFAULTS_ON) do cfg[k] = true end
        came_from_patch = true
    end
    if type(saved) == "table" then
        for k, v in pairs(saved) do
            if DEFAULTS[k] ~= nil then cfg[k] = v end
        end
    end
end

local function saveConfig()
    if not G_reader_settings then return end
    -- every setting there is (1.5.8-1.5.11 left the two flash settings out, so they
    -- went back to off at every start)
    local out = {}
    for k in pairs(DEFAULTS) do out[k] = cfg[k] end
    G_reader_settings:saveSetting(SETTINGS_KEY, out)
    if G_reader_settings.flush then pcall(G_reader_settings.flush, G_reader_settings) end
end
-- kept from then on, so a later default can't change it
if came_from_patch then saveConfig() end


-- ---- Problems go to crash.log ------------------------------------------------------
-- Every problem is written once per start, with where it happened. When another patch
-- or plugin has changed a Bookshelf function OrbitShelf relies on, the line names that
-- file. Nothing shows on screen for these.
local seen_problem = {}

function O.problem(key, ...)
    if seen_problem[key] then return end
    seen_problem[key] = true
    logger.warn(TAG, ...)
end

-- the file a function was written in, shortened to patches/... or plugins/...
function O.fileOf(fn)
    if type(fn) ~= "function" then return "?" end
    local ok, info = pcall(debug.getinfo, fn, "S")
    local src = ok and type(info) == "table" and info.source or "?"
    src = tostring(src):gsub("^@", "")
    local short = src:match("(plugins/.+)$") or src:match("(patches/.+)$") or src:match("(frontend/.+)$")
    return short or src
end

-- OrbitShelf's own diagnostics (the plugin's, or the old patch) wraps on purpose
function O.isOwnDiag(file)
    return file:find("orbitshelf_diag", 1, true) or file:find("orbitshelf-tweaks-diagnostics", 1, true)
end

local function traceback(err)
    return tostring(err) .. "\n" .. debug.traceback("", 2)
end

local function pack(...) return { n = select("#", ...), ... } end

-- LuaJIT passes extra arguments through xpcall; plain Lua 5.1 does not
local XPCALL_ARGS = select(2, xpcall(function(a) return a end, function() end, true)) == true

local function guardedCall(fn, ...)
    if XPCALL_ARGS then return pack(xpcall(fn, traceback, ...)) end
    local args = pack(...)
    return pack(xpcall(function() return fn(unpack(args, 1, args.n)) end, traceback))
end

-- ours runs; if it fails the error and traceback go to crash.log (once) and the
-- original runs instead (or, with no original, the error carries on as before)
-- ---- Work in flight ---------------------------------------------------------------------
-- tbl[key] holds when a background job started. Sleep stops our workers without calling
-- back, so a mark older than the job's limit counts as free again (before 1.2.17 a job cut
-- off by sleep kept its shelf refresh, its download or the cover fetch blocked until a
-- restart).
function O.inFlight(tbl, key, max_s)
    local t = tbl[key]
    return type(t) == "number" and os.time() - t < (max_s or 120) + 15
end

-- ---- Popup flash ----------------------------------------------------------------------
-- A flash over the popup's own box when it opens and again when it closes, to clear
-- e-ink ghosting (Flash menu; every one off by default). 1.2.16 flashed the whole
-- screen. The box is the popup's movable frame or the first child smaller than the
-- screen (a dialog sits in a screen-sized container); failing that, the widget itself.
local function popupRegion(w)
    local Screen = require("device").screen
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local function small(d)
        return type(d) == "table" and d.w and d.h and d.w > 0 and d.h > 0 and (d.w < sw or d.h < sh)
    end
    if type(w.movable) == "table" and small(w.movable.dimen) then return w.movable.dimen end
    local node = w
    for _depth = 1, 4 do
        node = type(node) == "table" and node[1]
        if type(node) ~= "table" then break end
        if small(node.dimen) then return node.dimen end
    end
    return w.dimen
end

function O.flashPopup(w)
    if type(w) ~= "table" or w._orbitshelf_flash then return w end
    w._orbitshelf_flash = true
    -- worked out when the refresh runs, after the popup has painted and has its size
    UIManager:setDirty(w, function() return "flashui", popupRegion(w) end)
    local orig = w.onCloseWidget
    w.onCloseWidget = function(self, ...)
        local d = popupRegion(self)
        local region = type(d) == "table" and d.w and require("ui/geometry"):new{ x = d.x, y = d.y, w = d.w, h = d.h } or nil
        local r = orig and orig(self, ...)
        UIManager:setDirty(nil, function() return "flashui", region end)
        return r
    end
    return w
end

-- Runs fn; with cfg[key] on, every popup it shows in the next moment (also one shown
-- a tick later) flashes. Toasts and notes don't.
local flash_window_until = 0
local function wallMs()
    local ok, time = pcall(require, "ui/time")
    if ok and type(time) == "table" and time.now and time.to_ms then return time.to_ms(time.now()) end
    return os.time() * 1000
end
local flash_show_hooked = false
local flashed_in_window = 0
function O.flashShownBy(key, fn, ...)
    if not O.cfg[key] then
        flash_window_until = 0
        return fn(...)
    end
    if not flash_show_hooked then
        flash_show_hooked = true
        local orig_show = UIManager.show
        UIManager.show = function(self, w, ...)
            local r = orig_show(self, w, ...)
            if wallMs() < flash_window_until and type(w) == "table" and not w.toast then
                flashed_in_window = flashed_in_window + 1
                pcall(O.flashPopup, w)
            end
            return r
        end
    end
    -- open for as long as fn runs; if it showed nothing yet, a moment more for a popup
    -- it shows a tick later
    flash_window_until = math.huge
    flashed_in_window = 0
    local res = { pcall(fn, ...) }
    flash_window_until = flashed_in_window == 0 and wallMs() + 300 or 0
    if not res[1] then error(res[2], 0) end
    return unpack(res, 2, table.maxn(res))
end

function O.guard(label, ours, orig)
    return function(...)
        local res = guardedCall(ours, ...)
        if res[1] then return unpack(res, 2, res.n) end
        O.problem("err:" .. label, label .. " failed" .. (orig and ", using Bookshelf's own:" or ":"), res[2])
        if orig then return orig(...) end
        error(res[2], 0)
    end
end

-- Hooks into Bookshelf. remember() is called just before a function is replaced; arm()
-- then puts the guard around OrbitShelf's version and keeps watch on it.
local HOOK_LABELS = {
    onHold = "hero hold menu", _buildRightColumn = "hero buttons",
    _buildStartMenuIcon = "close X", _openStartMenu = "close X",
    _loadItems = "close-only menu", _activate = "close-only menu", open = "close-only menu",
    _startMenuPosition = "close control side", _buildPaginationFooter = "footer critter",
    _swapHeroInPlace = "hero flash", _pageTurnFlashDue = "shelf flash",
    _searchAndDrill = "BookOrbit search", show = "Return To shelf",
    _showBookDetail = "Flash: Bookshelf book menu", editTab = "Flash: shelf editor",
    _buildFooterRow = "Home button", _renderShadowedCard = "Not On Device mark",
    _launchReader = "book open refresh",
}
local remembered, armed = {}, {}

local function ownerName(owner)
    for name, mod in pairs(package.loaded) do
        if mod == owner and type(name) == "string" and name:find("bookshelf") then
            return (name:gsub("^lib/", ""))
        end
    end
    return "Bookshelf"
end

function O.remember(owner, name)
    if type(owner) ~= "table" then return end
    local orig = owner[name]
    if type(orig) ~= "function" then
        O.problem("missing:" .. name, (HOOK_LABELS[name] or name) .. " off: " .. ownerName(owner) .. "." .. name
            .. " not found (Bookshelf changed, or another patch removed it)")
        return
    end
    local file = O.fileOf(orig)
    -- OrbitShelf's own diagnostics wraps these too, on purpose
    if not file:find("bookshelf.koplugin", 1, true) and not O.isOwnDiag(file) then
        O.problem("pre:" .. name, ownerName(owner) .. "." .. name .. " (" .. (HOOK_LABELS[name] or name)
            .. ") was already changed by " .. file .. " before OrbitShelf loaded")
    end
    remembered[#remembered + 1] = { owner = owner, name = name, orig = orig }
end

function O.arm()
    for i = #remembered, 1, -1 do
        local r = remembered[i]
        local now = r.owner[r.name]
        if now ~= r.orig and type(now) == "function" then
            local label = HOOK_LABELS[r.name] or r.name
            local g = O.guard(label, now, r.orig)
            r.owner[r.name] = g
            armed[#armed + 1] = { owner = r.owner, name = r.name, fn = g, label = label }
        end
        table.remove(remembered, i)
    end
end

-- When the shelf opens (at most once a minute): a hook that is no longer OrbitShelf's
-- means another patch or plugin replaced or wrapped it after OrbitShelf loaded.
local last_check = 0
function O.checkHooks()
    O.arm()
    if os.time() - last_check < 60 then return end
    last_check = os.time()
    if O.spec then
        pcall(function()
            local S = require("lib/bookshelf_sources")
            local now = type(S.get) == "function" and S.get(O.SOURCE_ID) or nil
            if type(now) == "table" and now ~= O.spec then
                local file = O.fileOf(now.fetch or now.list)
                O.problem("spec:" .. file, "the BookOrbit shelf source was replaced by " .. file
                    .. "; BookOrbit shelves now come from that file")
            end
        end)
    end
    for _i, a in ipairs(armed) do
        local now = a.owner[a.name]
        local file = now ~= a.fn and O.fileOf(now) or nil
        if file and not O.isOwnDiag(file) then
            O.problem("post:" .. a.name .. file, ownerName(a.owner) .. "." .. a.name .. " (" .. a.label
                .. ") was changed after OrbitShelf by " .. file
                .. "; if " .. a.label .. " stopped working, that file is why")
        end
    end
end

-- what's installed, once at start
local function readVersion(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local text = f:read("*a") or ""
    f:close()
    return text:match('version%s*=%s*"([^"]+)"') or text:match("Version:?%s*v?([%d%.]+)")
end

-- a plugin's version: its _meta.lua, or (BookOrbit and others keep it there) the
-- PLUGIN_VERSION / VERSION line in its main.lua
local function pluginVersion(dir)
    local v = readVersion("plugins/" .. dir .. "/_meta.lua")
    if v then return v end
    local f = io.open("plugins/" .. dir .. "/main.lua", "r")
    if not f then return nil end
    local text = f:read("*a") or ""
    f:close()
    return text:match('PLUGIN_VERSION%s*=%s*"([^"]+)"') or text:match('[^%w_]VERSION%s*=%s*"([^"]+)"')
end

-- Diagnostics: the file is run only while the switch is on
function O.startDiag(fresh)
    if fresh then os.remove(require("datastorage"):getDataDir() .. "/orbitshelf-plugin-diagnostics.state") end
    if O.diag then O.diag.restart() return end
    local path = (O.dir or "plugins/orbitshelf.koplugin") .. "/orbitshelf_diag.lua"
    local fn, err = loadfile(path)
    if not fn then O.problem("diag-load", "Diagnostics could not load " .. path .. ":", err) return end
    local ok, run_err = xpcall(fn, debug.traceback)
    if not ok then O.problem("diag-run", "Diagnostics failed to start:", run_err) end
end

function O.environment()
    pcall(function()
        local Device = require("device")
        local okV, Version = pcall(require, "version")
        local kor = okV and Version.getCurrentRevision and Version:getCurrentRevision() or "?"
        local model = Device.model or (Device.getDeviceModel and Device:getDeviceModel()) or "?"
        local function plug(dir) return pluginVersion(dir) end
        logger.info(TAG, string.format("KOReader %s on %s; Bookshelf %s, BookOrbit %s, SimpleUI %s",
            tostring(kor), tostring(model),
            plug("bookshelf.koplugin") or (lfs.attributes("plugins/bookshelf.koplugin", "mode") and "?" or "not installed"),
            plug("bookorbit.koplugin") or (lfs.attributes("plugins/bookorbit.koplugin", "mode") and "?" or "not installed"),
            plug("simpleui.koplugin") or (lfs.attributes("plugins/simpleui.koplugin", "mode") and "?" or "not installed")))
        local data = require("datastorage"):getDataDir()
        local patches = {}
        if lfs.attributes(data .. "/patches", "mode") == "directory" then
            for name in lfs.dir(data .. "/patches") do
                if name:match("%.lua$") then patches[#patches + 1] = name end
            end
        end
        table.sort(patches)
        logger.info(TAG, "patches: " .. (#patches > 0 and table.concat(patches, ", ") or "none"))
        local off = G_reader_settings and G_reader_settings:readSetting("plugins_disabled") or {}
        local on_list, off_list, seen_ids = {}, {}, {}
        for _k, base in ipairs({ "plugins", data .. "/plugins" }) do
            if lfs.attributes(base, "mode") == "directory" then
                for name in lfs.dir(base) do
                    local id = name:match("^(.+)%.koplugin$")
                    if id and not seen_ids[id] then
                        seen_ids[id] = true
                        if off[id] then off_list[#off_list + 1] = id else on_list[#on_list + 1] = id end
                    end
                end
            end
        end
        table.sort(on_list); table.sort(off_list)
        logger.info(TAG, "plugins on: " .. table.concat(on_list, ", ")
            .. (#off_list > 0 and ("; off: " .. table.concat(off_list, ", ")) or ""))
    end)
end


-- shared with the other files
O.MENU_ID = MENU_ID
O.SOURCE_ID = SOURCE_ID
O.T = T
O.TAG = TAG
O.UIManager = UIManager
O._ = _
O.cfg = cfg
O.lfs = lfs

-- 2.2.1 (TK): this device by name, never "This Kobo": BookOrbit's name for the model when
-- the BookOrbit plugin is there ("Kobo Clara Colour"), else KOReader's model, else "This device"
local device_name
function O.deviceName()
    if device_name then return device_name end
    local okD, Device = pcall(require, "device")
    local model = okD and type(Device) == "table" and Device.model or nil
    local okN, Names = pcall(require, "bookorbit_device_names")
    local name = okN and type(Names) == "table" and type(Names.label) == "function" and Names.label(model) or nil
    if type(name) ~= "string" or name == "" or name == model then
        name = type(model) == "string" and model ~= "" and model:gsub("_", " ") or nil
        if name and not name:find(" ") and #name > 18 then name = nil end
    end
    device_name = name or _("This device")
    return device_name
end
-- 2.2.11 (row 87): a device or app as people know it, from BookOrbit's names ("Kobo_monza" ->
-- "Kobo Libra Colour"), else a tidy version of the code ("palma2_pro_c" -> "Boox Palma 2 Pro")
local OWN_NAMES = { palma = "Boox Palma", palma2 = "Boox Palma 2", palma2_pro = "Boox Palma 2 Pro",
    palma2_pro_c = "Boox Palma 2 Pro", go6 = "Boox Go 6", go7 = "Boox Go 7", gocolor7 = "Boox Go Color 7",
    note_air3_c = "Boox Note Air3 C", tab_mini_c = "Boox Tab Mini C" }
function O.deviceLabel(code)
    if type(code) ~= "string" or code == "" then return code end
    local okN, Names = pcall(require, "bookorbit_device_names")
    local n = okN and type(Names) == "table" and type(Names.label) == "function" and Names.label(code) or nil
    if type(n) == "string" and n ~= "" and n ~= code then return n end
    local low = code:lower()
    if OWN_NAMES[low] then return OWN_NAMES[low] end
    if not code:find("[_%d]") then return code end -- already a name ("iPhone", "web reader")
    local out = code:gsub("_", " "):gsub("(%a)(%d)", "%1 %2"):gsub("(%a)([%w]*)", function(a, b) return a:upper() .. b end)
    return out
end

-- Translation Diagnostics turns itself off after 3 days
if cfg.lang_diag and tonumber(cfg.lang_diag_since) and os.time() - cfg.lang_diag_since >= 3 * 86400 then
    cfg.lang_diag, cfg.lang_diag_since = false, false
    saveConfig()
end
O.i18n = I18n
O.logger = logger
O.saveConfig = saveConfig
return O
