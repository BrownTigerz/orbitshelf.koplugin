-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
local VERSION = "2.2.19"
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
-- Final build: no test marker beside the version.
O.BUILD = nil
O.BUILD_ID = nil
O.VERSION_SHOWN = VERSION
package.loaded["orbitshelf_core"] = O

-- The old patch (2-orbitshelf-tweaks.lua 1.6.1 or older) loads before plugins and sets
-- this; then it is the one running and the plugin stays off.
if package.loaded["orbitshelf_tweaks_patch"] then
    O.idle = true
    logger.warn(TAG, "the old patch patches/2-orbitshelf-tweaks.lua is still installed and running,"
        .. " so the plugin stays off. Delete that file and restart.")
end
package.loaded["orbitshelf_tweaks_patch"] = true

-- 2.2.17 (TK, Reddit): everything OrbitShelf keeps goes in its own folder, koreader/settings/
-- orbitshelf/, one file per job, and nothing big in KOReader's settings.reader.lua (which
-- KOReader writes whole every time it saves). Covers stay in cache/bookorbit.
local data_dir
function O.dataDir()
    if data_dir then return data_dir end
    local ok, DataStorage = pcall(require, "datastorage")
    local dir = (ok and DataStorage:getSettingsDir() or ".") .. "/orbitshelf"
    if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
    data_dir = dir
    return dir
end

-- a file in the folder; the first time, one at an older place is moved in (kept as is)
function O.dataFile(name, ...)
    local path = O.dataDir() .. "/" .. name
    if lfs.attributes(path, "mode") then return path end
    local olds = { ... }
    for i = 1, #olds do
        local old = olds[i]
        if old and lfs.attributes(old, "mode") == "file" then
            if not os.rename(old, path) then
                -- another file system: copy, then remove the old one
                local fi = io.open(old, "rb")
                local fo = fi and io.open(path, "wb")
                if fi and fo then
                    fo:write(fi:read("*a"))
                    fo:close()
                    os.remove(old)
                end
                if fi then fi:close() end
            end
            break
        end
    end
    return path
end

-- a sub-folder of it (made when missing)
function O.dataSubDir(name)
    local dir = O.dataDir() .. "/" .. name
    if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
    return dir
end


-- What OrbitShelf remembers that isn't a setting (library and collection names from
-- BookOrbit, books' files on the device, notices seen …): settings/orbitshelf/state.lua.
-- Same calls as KOReader's settings; a key still in KOReader's settings moves over the
-- first time it's read (and all of them once at start).
local Kept = { file = nil }
local function keptFile()
    if Kept.file == nil then
        Kept.file = false
        local okL, LuaSettings = pcall(require, "luasettings")
        if okL then
            local ok, f = pcall(LuaSettings.open, LuaSettings, O.dataDir() .. "/state.lua")
            if ok and f then Kept.file = f end
        end
    end
    return Kept.file or nil
end
function Kept.readSetting(_self, key, default)
    local f = keptFile()
    local grs = rawget(_G, "G_reader_settings")
    if not f then
        local v = grs and grs:readSetting(key)
        if v == nil then return default end
        return v
    end
    local v = f:readSetting(key)
    if v == nil and grs then
        local old = grs:readSetting(key)
        if old ~= nil then
            f:saveSetting(key, old)
            if pcall(f.flush, f) then grs:delSetting(key) end
            v = old
        end
    end
    if v == nil then return default end
    return v
end
function Kept.saveSetting(_self, key, v)
    local f = keptFile()
    local grs = rawget(_G, "G_reader_settings")
    if not f then
        if grs then grs:saveSetting(key, v) end
        return
    end
    f:saveSetting(key, v)
    local t0 = O.perfNow and O.perfNow()
    local ok = pcall(f.flush, f)
    if O.perf then O.perf("save: state", t0) end
    if ok and grs and grs:readSetting(key) ~= nil then grs:delSetting(key) end
end
function Kept.delSetting(_self, key)
    local f = keptFile()
    if f then f:delSetting(key) pcall(f.flush, f) end
    local grs = rawget(_G, "G_reader_settings")
    if grs and grs:readSetting(key) ~= nil then grs:delSetting(key) end
end
function Kept:isTrue(key) return self:readSetting(key) == true end
O.kept = Kept
-- moved out of KOReader's settings at start (Side Panel's own keys stay there)
-- (orbitshelf_api_key_notice_seen stays in KOReader's settings: BookOrbit Tweaks reads it too)
O.KEPT_KEYS = { "orbitshelf_book_files", "orbitshelf_narrated_copies",
    "orbitshelf_tweaks_collections", "orbitshelf_smart_scopes", "orbitshelf_libraries",
    "orbitshelf_tweaks_orig_tabs", "orbitshelf_stats_offline_at", "orbitshelf_queue" }

-- ---- Wi-Fi: run once the network really answers ----------------------------------------
-- 2.2.17 (TK's log, Dec 3): a download started with Wi-Fi off asks KOReader to turn it on,
-- and KOReader runs it as soon as there's an address, often while the router is still
-- handing one out, so the first request failed ("Couldn't download it. Check Wi-Fi").
-- When Wi-Fi had to come on for it: wait until names resolve (once a second, at most 20 s),
-- then run. Already connected: run now, as before.
function O.runWhenOnline(fn)
    local okN, NM = pcall(require, "ui/network/manager")
    if not (okN and NM and NM.runWhenConnected) then return fn() end
    local okC, connected = pcall(NM.isConnected, NM)
    if okC and connected then return fn() end
    NM:runWhenConnected(function()
        local tries = 0
        local function check()
            tries = tries + 1
            local okO, online = pcall(NM.isOnline, NM)
            if (okO and online) or tries >= 20 then
                if O.cfg and O.cfg.diagnostics then
                    O.logger.info(O.TAG, string.format("diag: Wi-Fi came on for an action: ran after %d s (%s)", tries, (okO and online) and "online" or "gave up waiting"))
                end
                fn()
            else
                O.UIManager:scheduleIn(1, check)
            end
        end
        O.UIManager:scheduleIn(1, check)
    end)
end

-- ---- Libraries: one folder each ------------------------------------------------------
-- settings/orbitshelf/libraries/<id>-<name>/ (genres.txt, offline.txt, lists/), named after
-- the BookOrbit library: lower case, accents folded, dashes for spaces, at most 40
-- characters; just the number when nothing is left of the name. Found by its number, so a
-- library renamed in BookOrbit renames its folder. Books whose library isn't known yet go in
-- libraries/other/. books.txt in each folder lists its books (which library a book is in
-- comes from that library's lists: BookOrbit's book records don't say).
local Libs = { where = nil, titles = nil, dirs = {}, dirty = {}, gen = 0 }
O.Libs = Libs

local FOLD = {
    ["à"] = "a", ["á"] = "a", ["â"] = "a", ["ã"] = "a", ["ä"] = "a", ["å"] = "a", ["æ"] = "ae",
    ["ç"] = "c", ["è"] = "e", ["é"] = "e", ["ê"] = "e", ["ë"] = "e", ["ì"] = "i", ["í"] = "i",
    ["î"] = "i", ["ï"] = "i", ["ñ"] = "n", ["ò"] = "o", ["ó"] = "o", ["ô"] = "o", ["õ"] = "o",
    ["ö"] = "o", ["ø"] = "o", ["ù"] = "u", ["ú"] = "u", ["û"] = "u", ["ü"] = "u", ["ý"] = "y",
    ["ÿ"] = "y", ["ß"] = "ss", ["œ"] = "oe",
}
function Libs.slug(title)
    local s = tostring(title or "")
    -- upper-case accented letters (two bytes, the second 0x80-0x9F) to lower case
    s = s:gsub("\195([\128-\158])", function(c) return "\195" .. string.char(c:byte() + 32) end)
    s = s:lower():gsub("[\195\197][\128-\191]", function(ch) return FOLD[ch] or ch end)
    s = s:gsub("[^%w]+", "-"):gsub("^%-+", ""):gsub("%-+$", "")
    if #s > 40 then s = s:sub(1, 40):gsub("%-+$", "") end
    return s
end

local function libsRoot()
    local dir = O.dataDir() .. "/libraries"
    if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
    return dir
end
Libs.root = libsRoot

-- the library names saved from BookOrbit: id -> title
function Libs.names()
    if Libs.titles then return Libs.titles end
    local t = {}
    local list = Kept:readSetting("orbitshelf_libraries") or {}
    for i = 1, #list do
        local c = list[i]
        local id = type(c) == "table" and tonumber(c.id)
        if id then t[id] = c.title end
    end
    Libs.titles = t
    return t
end
function Libs.setNames(list)
    if type(list) ~= "table" or #list == 0 then return end
    Kept:saveSetting("orbitshelf_libraries", list)
    Libs.titles, Libs.dirs = nil, {}
    -- 2.2.17 (TK): a library renamed in BookOrbit: its folder follows now, not on the next save
    local folders = Libs.folders()
    for i = 1, #folders do
        if folders[i].lib then pcall(Libs.dir, folders[i].lib) end
    end
end

-- a library's folder (made when missing; renamed when its name changed). nil: other/
function Libs.dir(lib)
    lib = tonumber(lib)
    local root = libsRoot()
    if not lib then
        local d = root .. "/other"
        if lfs.attributes(d, "mode") ~= "directory" then lfs.mkdir(d) end
        return d
    end
    if Libs.dirs[lib] then return Libs.dirs[lib] end
    local title = Libs.names()[lib]
    local slug = title and Libs.slug(title) or ""
    local want = slug ~= "" and (lib .. "-" .. slug) or tostring(lib)
    local have
    pcall(function()
        for name in lfs.dir(root) do
            if name == tostring(lib) or name:sub(1, #tostring(lib) + 1) == lib .. "-" then have = name break end
        end
    end)
    local path = root .. "/" .. want
    if have and have ~= want then
        -- renamed in BookOrbit (or the name wasn't known yet): the folder follows, by its number
        if not title or not os.rename(root .. "/" .. have, path) then path = root .. "/" .. have end
    elseif not have then
        lfs.mkdir(path)
    end
    Libs.dirs[lib] = path
    return path
end

-- which library a book is in: id (string) -> library number
local function loadWhere()
    if Libs.where then return Libs.where end
    local w = {}
    pcall(function()
        local root = libsRoot()
        for name in lfs.dir(root) do
            local lib = tonumber(name:match("^(%d+)"))
            local f = lib and io.open(root .. "/" .. name .. "/books.txt", "r")
            if f then
                for line in f:lines() do
                    local id = line:match("^(%d+)")
                    if id then w[id] = lib end
                end
                f:close()
            end
        end
    end)
    Libs.where = w
    return w
end
function Libs.of(id)
    if id == nil then return nil end
    return loadWhere()[tostring(id)]
end

-- test62 (Bear HIGH, counts csig): Libs.gen is session-local and
-- resets on restart, so a persisted counts signature carrying only
-- |g<gen> could collide with a different mapping correction after
-- a restart and serve stale counts. The mapping's own signature
-- (order-independent hash + count, cached per generation/table)
-- is part of the counts signature instead of relying on gen alone.
function Libs.mappingSig()
    local w = loadWhere()
    if Libs._sig_where == w and Libs._sig_gen == Libs.gen
            and Libs._sig then
        return Libs._sig
    end
    -- Bear test62 audit: a plain additive hash cannot see two books
    -- swapping libraries. Each term mixes id and library
    -- nonlinearly, so a swap changes the signature.
    local h, n = 0, 0
    for id, lib in pairs(w) do
        local idn = tonumber(id) or 0
        local libn = tonumber(lib) or 0
        local a, b = idn % 100000, math.floor(idn / 100000) % 100000
        local term = ((a * 31 + libn) * 1000003 + b * 97
            + libn * libn * 131 + a * libn * 17) % 2147483647
        h = (h + term) % 2147483647
        n = n + 1
    end
    Libs._sig = string.format("%d-%d", n, h)
    Libs._sig_where, Libs._sig_gen = w, Libs.gen
    return Libs._sig
end

-- books seen in a library's list (complete: the whole library, so books no longer in it
-- are taken off). Returns true when something changed.
function Libs.note(lib, ids, complete)
    lib = tonumber(lib)
    if not lib or type(ids) ~= "table" then return false end
    local w = loadWhere()
    local changed = false
    local inlist = {}
    for i = 1, #ids do
        local id = tostring(ids[i])
        inlist[id] = true
        if w[id] ~= lib then
            if w[id] then Libs.dirty[w[id]] = true end
            w[id], changed = lib, true
        end
    end
    if complete then
        for id, l in pairs(w) do
            if l == lib and not inlist[id] then w[id], changed = nil, true end
        end
    end
    if changed then
        Libs.dirty[lib] = true
        Libs.gen = Libs.gen + 1
    end
    return changed
end

-- write books.txt for the libraries that changed
function Libs.save()
    if next(Libs.dirty) == nil then return end
    local t0 = O.perfNow and O.perfNow()
    local w = loadWhere()
    local by = {}
    for id, lib in pairs(w) do
        if Libs.dirty[lib] then
            by[lib] = by[lib] or {}
            by[lib][#by[lib] + 1] = id
        end
    end
    for lib in pairs(Libs.dirty) do
        local list = by[lib] or {}
        table.sort(list, function(a, b) return tonumber(a) < tonumber(b) end)
        local path = Libs.dir(lib) .. "/books.txt"
        local f = io.open(path .. ".tmp", "w")
        if f then
            if #list > 0 then f:write(table.concat(list, "\n"), "\n") end
            f:close()
            if not os.rename(path .. ".tmp", path) then os.remove(path .. ".tmp") end
        end
    end
    Libs.dirty = {}
    if O.perf then O.perf("save: library books", t0) end
end

-- test 50 (memory): which library every book is in (the whole map) is read back from
-- books.txt when next asked; unsaved changes are written first, so nothing noted is lost
function Libs.forget()
    if next(Libs.dirty) ~= nil then pcall(Libs.save) end
    if next(Libs.dirty) == nil then Libs.where = nil end
    Libs.titles, Libs.dirs = nil, {}
end

-- every library folder (and other/), for reading back what's in them
function Libs.folders()
    local out = {}
    pcall(function()
        local root = libsRoot()
        for name in lfs.dir(root) do
            if name ~= "." and name ~= ".." and lfs.attributes(root .. "/" .. name, "mode") == "directory" then
                out[#out + 1] = { path = root .. "/" .. name, lib = tonumber(name:match("^(%d+)")) }
            end
        end
    end)
    return out
end

-- ---- Lines per library (genres.txt, offline.txt) ---------------------------------------
-- One line per book, the book's id first; a new line for a book is added at the end of its
-- library's file (the last one wins), and the files are written again when old lines pile
-- up or books changed library.
local LibLines = {}
LibLines.__index = LibLines
-- 2.2.18 (TK Dec 11: a forced reset mid-save lost the Offline Library's file): written
-- lines are pushed to the storage before going on (as KOReader does for its settings)
local function fsyncFile(f)
    f:flush()
    local ok, ffiutil = pcall(require, "ffi/util")
    if ok and type(ffiutil.fsyncOpenedFile) == "function" then pcall(ffiutil.fsyncOpenedFile, f) end
end
O.fsyncFile = fsyncFile

function O.libLines(name) return setmetatable({ name = name, lines = 0, from = {}, gen = -1 }, LibLines) end

function LibLines:path(lib) return Libs.dir(lib) .. "/" .. self.name end

-- read them all back: parse(line) -> id, entry
function LibLines:load(parse)
    local store, n = {}, 0
    self.from = {}
    local folders = Libs.folders()
    for i = 1, #folders do
        local fo = folders[i]
        local f = io.open(fo.path .. "/" .. self.name, "r")
        if f then
            for line in f:lines() do
                local id, e = parse(line)
                if id then
                    id = tostring(id)
                    -- the copy in the book's own library wins over one left elsewhere
                    if store[id] == nil or self.from[id] ~= Libs.of(id) or fo.lib == Libs.of(id) then
                        store[id], self.from[id] = e, fo.lib
                    end
                    n = n + 1
                end
            end
            f:close()
        end
    end
    self.lines, self.gen = n, Libs.gen
    return store
end

-- add lines at the end of each book's library file: list of { id, line }
function LibLines:append(list)
    local by = {}
    for i = 1, #list do
        local id, line = tostring(list[i][1]), list[i][2]
        local lib = Libs.of(id) or false
        by[lib] = by[lib] or {}
        by[lib][#by[lib] + 1] = line
        self.from[id] = Libs.of(id)
    end
    for lib, lines in pairs(by) do
        local f = io.open(self:path(lib or nil), "a")
        if f then
            f:write(table.concat(lines, "\n"), "\n")
            fsyncFile(f)
            f:close()
            self.lines = self.lines + #lines
        end
    end
end

-- write every library's file again: store id -> entry, line(id, entry)
function LibLines:rewrite(store, line)
    local by, n = {}, 0
    for id, e in pairs(store) do
        if type(e) == "table" then
            local lib = Libs.of(id) or false
            by[lib] = by[lib] or {}
            by[lib][#by[lib] + 1] = line(id, e)
            self.from[id] = Libs.of(id)
            n = n + 1
        end
    end
    local ok = true
    local folders = Libs.folders()
    for i = 1, #folders do
        local fo = folders[i]
        local path = fo.path .. "/" .. self.name
        local key = fo.lib or false
        if not by[key] and lfs.attributes(path, "mode") == "file" then os.remove(path) end
    end
    for lib, lines in pairs(by) do
        local path = self:path(lib or nil)
        local f = io.open(path .. ".tmp", "w")
        if f then
            f:write(table.concat(lines, "\n"), "\n")
            fsyncFile(f)
            f:close()
            if not os.rename(path .. ".tmp", path) then os.remove(path .. ".tmp") ok = false end
        else
            ok = false
        end
    end
    self.lines, self.gen = n, Libs.gen
    return ok
end

-- worth writing again: old lines piled up, or books changed library since
function LibLines:stale(count, slack)
    return self.lines > count + (slack or 200) or self.gen ~= Libs.gen
end

function LibLines:remove()
    local folders = Libs.folders()
    for i = 1, #folders do os.remove(folders[i].path .. "/" .. self.name) end
    self.lines, self.from = 0, {}
end

local DEFAULTS = {
    -- Everything is off on a new install, so Bookshelf stays as it is until you turn
    -- things on (the critter's four kinds stay on, they only matter with the critter)
    use_bookorbit = false,         -- register BookOrbit as a shelf source
    bookorbit_on = true,           -- 2.2.7 (TK): Use BookOrbit, the master switch: off (or BookOrbit not installed) = this device only
    auto_rewrite_stock = false,    -- Series / Authors / Genres / Recent use BO data
    close_only_menu = false,       -- footer hamburger becomes a one-tap close X
    close_menu_side = "bottom",    -- "left" | "right" | "bottom" (= Bookshelf's own side)
    cache_ttl = 4 * 3600,          -- test59 (TK): list/detail metadata held 4 h (was 30 min); Sync/manual refresh still forces, status patches win
    offline_ttl = 6 * 3600,        -- unused since 2.2.18 test 19 (O.LIST_TTL, 4 h); kept so saved settings stay as they are
    hero_pills = false,            -- Download / Remove / Open In BookOrbit on hero
    hero_sync = false,             -- Sync icon at the hero's bottom right
    hero_open = "bookorbit",       -- 2.2.14 (TK): a book on the device: the middle icon opens "bookorbit" | "bookpage"
    hero_time_left = false,        -- test72 (TK Dec 31): Show Time Left In Hero, off by default
    hero_button_size = "small",    -- hero buttons and icons: "small" | "medium" | "large"
    footer_critter = false,        -- replace bottom page nav with a critter
    page_picker = "slider",        -- test 40 (m111): tap the critter: "slider" | "numbers" in the footer
    bookorbit_offline = false,     -- BookOrbit's own lists from the Offline Library
    bookorbit_catchup = true,      -- test 40 (TK, Board 97): BookOrbit catch-up after reading offline (on: a fix)
    home_menu = "pills",           -- test 40 (m112): hold Home: a quick menu as "pills" | "list"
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
    offline_library = false,
    offline_optout = false, -- test 51: Delete All sticks until manual save       -- keep every book's details and cover on the device
    library_mode = false,          -- 2.2.18 (TK, m76): Library: false (not picked: BookOrbit Tweaks' filter or every library) | "all" | "custom"
    library_ids = false,           -- 2.2.18: the picked libraries when Library is Choose (kept while All Libraries)
    diagnostics = false,           -- write what OrbitShelf does to crash.log
    language = "auto",             -- 2.2.11 (TK): Settings › Advanced › Language: "auto" (KOReader's) or a locale ("pt_BR", "ta", "en")
    lang_diag = false,             -- 2.2.11 (TK): Translation Diagnostics (koreader/settings/orbitshelf/logs/translations.log), off by itself after 3 days
    lang_diag_since = false,       -- when it was turned on
    search_bookorbit = false,      -- Bookshelf's search looks in BookOrbit instead of the device
    -- test63 (TK Dec 30): tap options (test64a: in the BookOrbit
    -- Offline Use submenu), copied in concept from BookOrbit
    -- Tweaks; both off by default, current
    -- behaviour exact while off. OrbitShelf is main when installed:
    -- the Tweaks setting is copied once, then these decide, and a
    -- change here is written back so Tweaks' dashboard side agrees.
    bs_cover_bookpage = false,     -- Bookshelf: cover tap opens the Book Page
    bs_buttons_only = false,       -- Bookshelf: only buttons open the book
    bs_taps_copied = false,        -- one-time Tweaks copy done, or the tap options were chosen in OrbitShelf (0.2d)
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
    sheet_cover = "small",         -- 2.2.17 (TK, m50): Look › Book Sheet Cover: "small" | "top" (m48a)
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
    tile_icons = false,            -- 2.2.18 (TK, m86b): Look › Tile Icons (icons from KOReader's symbols font in the stats tiles' titles)
    flash_popup = "flashui",       -- 2.1.17: Look › Screen Flashes, each kind: "ui" | "flashui" | "full"
    -- test 47 (TK, Dec 19: "whatever you think is right"): the window only, not the whole
    -- screen, for new installs (a saved choice stays)
    flash_bookpage = "flashui",
    flash_bookpage_change = "flashui",
    flash_stats = "flashui",
    flash_stats_change = "flashui",
}

-- What the patch (up to 1.6.1) had on by default. Someone who used the patch but never
-- changed a setting has nothing saved; they keep what they had, not the new all-off.
local PATCH_DEFAULTS_ON = { "use_bookorbit", "auto_rewrite_stock", "hero_pills", "hero_sync", "footer_critter" }

local cfg = {}
for k, v in pairs(DEFAULTS) do cfg[k] = v end
local came_from_patch = false
-- 2.2.17 (TK): the settings live in settings/orbitshelf/settings.lua (one line per setting),
-- not in KOReader's settings.reader.lua. Moved over once; nothing you set changes. A copy
-- stays in KOReader's file (a few KB, marked as the copy) so going back to an older OrbitShelf
-- keeps them; settings there without the mark were saved by an older OrbitShelf that ran in
-- between, and are the newer ones.
local COPY_MARK = "_copy_of_settings_lua"
local settings_file -- LuaSettings, or false: KOReader's settings as before
local moved_settings = false
do
    local okL, LuaSettings = pcall(require, "luasettings")
    local path = O.dataDir() .. "/settings.lua"
    if okL then
        local ok, f = pcall(LuaSettings.open, LuaSettings, path)
        settings_file = ok and f or false
    end
    local grs = rawget(_G, "G_reader_settings")
    local old = grs and grs:readSetting(SETTINGS_KEY)
    local have_file = settings_file and type(settings_file.data) == "table" and next(settings_file.data) ~= nil
    local saved
    if type(old) == "table" and not (old[COPY_MARK] and have_file) then
        saved, moved_settings = old, settings_file and true or false
    elseif have_file then
        saved = settings_file.data
    end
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
    -- test59 migration: saveConfig writes every DEFAULTS key, so existing
    -- installs have the old 30 min cache_ttl stored and a raised default
    -- alone would never reach them. cache_ttl was never a menu setting,
    -- so a stored 1800 (or a non-number) is the old default, not a choice:
    -- move it to 4 h. Any other stored value is left alone. In memory
    -- here; the next saveConfig persists it.
    if type(cfg.cache_ttl) ~= "number" or cfg.cache_ttl == 30 * 60 then
        cfg.cache_ttl = DEFAULTS.cache_ttl
        logger.info(TAG, "diag: cache_ttl migrated to", cfg.cache_ttl, "s (4 h metadata cache)")
    end
    -- test63: copy the BookOrbit Tweaks tap settings once. Only when
    -- Tweaks settings exist; a later Tweaks install still copies.
    -- 0.2d: touching either option in OrbitShelf sets bs_taps_copied
    -- (menu), so an explicit both-off choice is recorded as a choice
    -- and this copy never overwrites it when Tweaks appears later.
    -- Both-off with the flag still false is never-chosen, as before.
    if not cfg.bs_taps_copied and G_reader_settings then
        local tw = G_reader_settings:readSetting("bookorbit_tweaks")
        if type(tw) == "table" then
            -- Bear test63 audit: never overwrite a choice already
            -- made in OrbitShelf; that choice wins and is written back
            if cfg.bs_cover_bookpage or cfg.bs_buttons_only then
                cfg.bs_taps_copied = true
                -- test64a: actually write it back, so the greyed
                -- Tweaks rows show the matching setting
                tw.cover_opens_detail = cfg.bs_cover_bookpage == true
                tw.buttons_only_open = cfg.bs_buttons_only == true
                pcall(G_reader_settings.saveSetting, G_reader_settings, "bookorbit_tweaks", tw)
                if G_reader_settings.flush then pcall(G_reader_settings.flush, G_reader_settings) end
            else
            cfg.bs_cover_bookpage = tw.cover_opens_detail == true
            cfg.bs_buttons_only = tw.buttons_only_open == true
            cfg.bs_taps_copied = true
            end
        end
    end
end
-- test63: BookOrbit Tweaks checks this and steps aside (its two rows
-- grey out as Set In OrbitShelf); OrbitShelf owns the setting
package.loaded.orbitshelf_bookshelf_taps = true
-- write a change back to the Tweaks settings table, so its dashboard
-- side reads the same values after a restart
function O.bsTapsWriteBack()
    if not G_reader_settings then return end
    local tw = G_reader_settings:readSetting("bookorbit_tweaks")
    -- test64a: no Tweaks table saved yet (never set anything there):
    -- make one with just these two, so the greyed Tweaks rows and a
    -- later Tweaks install read the matching setting
    if type(tw) ~= "table" then tw = {} end
    tw.cover_opens_detail = cfg.bs_cover_bookpage == true
    tw.buttons_only_open = cfg.bs_buttons_only == true
    pcall(G_reader_settings.saveSetting, G_reader_settings, "bookorbit_tweaks", tw)
    if G_reader_settings.flush then pcall(G_reader_settings.flush, G_reader_settings) end
    if cfg.diagnostics then
        logger.info(TAG, string.format(
            "tracer: Bookshelf tap options written back to BookOrbit Tweaks: cover=%s buttons-only=%s",
            tostring(cfg.bs_cover_bookpage), tostring(cfg.bs_buttons_only)))
    end
end

local function saveConfig()
    -- every setting there is (1.5.8-1.5.11 left the two flash settings out, so they
    -- went back to off at every start)
    if settings_file then
        for k in pairs(DEFAULTS) do settings_file:saveSetting(k, cfg[k]) end
        local t0 = O.perfNow and O.perfNow()
        local ok = pcall(settings_file.flush, settings_file)
        if O.perf then O.perf("save: settings", t0) end
        if ok then
            -- the copy for an older OrbitShelf (KOReader writes its file when it saves its own)
            if G_reader_settings then
                local copy = { [COPY_MARK] = true }
                for k in pairs(DEFAULTS) do copy[k] = cfg[k] end
                pcall(G_reader_settings.saveSetting, G_reader_settings, SETTINGS_KEY, copy)
            end
            return true
        end
    end
    if not G_reader_settings then return end
    local out = {}
    for k in pairs(DEFAULTS) do out[k] = cfg[k] end
    G_reader_settings:saveSetting(SETTINGS_KEY, out)
    if G_reader_settings.flush then pcall(G_reader_settings.flush, G_reader_settings) end
end
-- kept from then on, so a later default can't change it
if came_from_patch then saveConfig() end
-- the move: written to settings.lua first, then taken out of KOReader's settings
-- (the copy left in KOReader's file is marked as one from then on)
if moved_settings and saveConfig() == true then
    logger.info(TAG, "settings moved to settings/orbitshelf/settings.lua")
end
-- 2.2.17 (TK): genres an older OrbitShelf kept in KOReader's settings move out a few seconds
-- after start-up (before: only once Genres was first used). The saved lists move at start-up.
if G_reader_settings and G_reader_settings:readSetting("orbitshelf_genres") ~= nil then
    UIManager:scheduleIn(5, function()
        if O.Genres and O.Genres.load then
            local was = O.Genres.store
            pcall(O.Genres.load)
            if not was then O.Genres.store = nil end -- not kept in memory just for the move
        end
        if cfg.diagnostics then logger.info(TAG, "diag: old genres moved out of KOReader's settings") end
    end)
end
-- the rest OrbitShelf remembers, out of KOReader's settings too (once)
for i = 1, #O.KEPT_KEYS do pcall(Kept.readSetting, Kept, O.KEPT_KEYS[i]) end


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
    if fresh then
        os.remove(O.dataSubDir("logs") .. "/diagnostics.state")
        os.remove(require("datastorage"):getDataDir() .. "/orbitshelf-plugin-diagnostics.state")
    end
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
cfg.bookpage_stats = true -- no switch any more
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

-- 2.2.17 (TK): a book is open (the Book Page / stats page shown over it)
function O.inBook()
    local RUI = package.loaded["apps/reader/readerui"]
    return type(RUI) == "table" and RUI.instance ~= nil and RUI.instance.document ~= nil
end

-- the top-left back button: "‹ OrbitShelf", or from inside a book that book's title (it goes back to it)
-- a title for the back button: before a subtitle, at most 18 letters (…)
local function shortTitle(t)
    if type(t) ~= "string" or t == "" then return nil end
    t = t:gsub("%s*[:(].*$", "") -- the title before a subtitle
    if #t > 18 then
        t = t:sub(1, 17):gsub("[\128-\191]*$", ""):gsub("[\192-\255]$", ""):gsub("%s+$", "") .. "…"
    end
    return t ~= "" and t or nil
end
O.shortTitle = shortTitle
-- 2.2.18 (TK, m82a): opened over a Book Page, Reading Stats' back button says the book
-- (title given); inside a book it says that book; else OrbitShelf
-- test62: the open book's title on its own, so the Book Page can
-- resolve its origin once (trail label wins over this afterwards)
function O.inBookTitle()
    if not O.inBook() then return nil end
    local ui = package.loaded["apps/reader/readerui"].instance
    local props = ui.doc_props or {}
    local t = props.display_title or props.title
    if type(t) ~= "string" or t == "" then
        local f = ui.document and ui.document.file
        local base = type(f) == "string" and f:match("([^/]+)$") or nil
        t = base and (base:gsub("%.[^.]+$", "")) or nil
    end
    return shortTitle(t)
end
function O.backLabel(title)
    local in_book = O.inBookTitle()
    if in_book then return "‹ " .. in_book end
    local t = shortTitle(title)
    if t then return "‹ " .. t end
    return "‹ " .. O._("OrbitShelf")
end

-- 2.2.17: Test Mode (1.0.3+) puts OrbitShelf's files back from before a test, then calls this
-- so nothing read before (settings, state, a book's history, look-ups, stats) is written over
-- them again: the settings are read again, the rest on next use
function O.reloadData()
    Kept.file = nil
    pcall(function()
        local LuaSettings = require("luasettings")
        local f = LuaSettings:open(O.dataDir() .. "/settings.lua")
        settings_file = f
        if type(f.data) == "table" and next(f.data) ~= nil then
            for k, v in pairs(DEFAULTS) do
                local saved = f.data[k]
                if saved == nil then cfg[k] = v else cfg[k] = saved end
            end
            cfg.bookpage_stats = true
        end
    end)
    local mods = { O.History, O.Stats, O.XRay }
    for i = 1, #mods do
        local m = mods[i]
        if type(m) == "table" and type(m.forget) == "function" then pcall(m.forget) end
    end
    logger.info(TAG, "data read again (Test Mode put things back)")
end

-- test 33: a step timed into Diagnostics' speed list (label: min / average / max, and a line when
-- it took 250 ms or more); nothing changes when Diagnostics is off
function O.timed(label, fn, ...)
    local t0 = O.perfNow and O.perfNow()
    local function finish(...)
        if t0 and O.perf then O.perf(label, t0) end
        return ...
    end
    return finish(fn(...))
end

-- test 39 (TK, m108 A: "the look is ugly, same with the X"): line icons drawn the way
-- Bookshelf's own footer icons look: rounded strokes on a 24-unit grid. paint(x, y, w, h)
-- fills a box (the caller's colour); size is the icon's side in pixels; stroke in pixels.
local ICON_PATHS = {
    x = { { 6, 6, 18, 18 }, { 18, 6, 6, 18 } },
    home = { { 3, 10.5, 12, 3, 21, 10.5 }, { 5.5, 9, 5.5, 20, 18.5, 20, 18.5, 9 }, { 10, 20, 10, 14, 14, 14, 14, 20 } },
    -- Wi-Fi: two arcs drawn as short segments, and a dot
    wifi = { { 2, 9, 6, 6, 12, 4.5, 18, 6, 22, 9 }, { 6, 13, 9, 11, 12, 10.2, 15, 11, 18, 13 } },
}
O.ICON_PATHS = ICON_PATHS
local function dot(paint, cx, cy, d)
    -- a round dot d pixels across, from horizontal runs (caps and joins come out round)
    local n = math.max(1, math.floor(d + 0.5))
    local rr = (d / 2) ^ 2
    for i = 0, n - 1 do
        local dy = i - (n - 1) / 2
        local half = math.sqrt(math.max(0, rr - dy * dy))
        local w = math.max(1, math.floor(2 * half + 0.5))
        paint(math.floor(cx - w / 2 + 0.5), math.floor(cy + dy + 0.5), w, 1)
    end
end
function O.drawIcon(name, paint, x, y, size, stroke)
    local paths = ICON_PATHS[name]
    if not paths then return end
    local k = size / 24
    local d = stroke or math.max(2, size / 12)
    for _i, pts in ipairs(paths) do
        for j = 1, #pts - 2, 2 do
            local x1, y1, x2, y2 = x + pts[j] * k, y + pts[j + 1] * k, x + pts[j + 2] * k, y + pts[j + 3] * k
            local len = math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2)
            local steps = math.max(1, math.ceil(len))
            for t = 0, steps do
                dot(paint, x1 + (x2 - x1) * t / steps, y1 + (y2 - y1) * t / steps, d)
            end
        end
    end
    if name == "wifi" then dot(paint, x + 12 * k, y + 17.5 * k, d * 1.6) end
end


-- test 39 (m108 A): a tappable line X (size px square, icon ~60% of it), for windows that
-- aren't sheets (the stats cards, Book Description)
function O.xButton(size, callback)
    local Geom = require("ui/geometry")
    local GestureRange = require("ui/gesturerange")
    local InputContainer = require("ui/widget/container/inputcontainer")
    local Widget = require("ui/widget/widget")
    local Blitbuffer = require("ffi/blitbuffer")
    local XW = Widget:extend{}
    function XW:getSize() return Geom:new{ w = size, h = size } end
    function XW:paintTo(bb, x, y)
        local art = math.floor(size * 0.6)
        O.drawIcon("x", function(a, b, w, h) bb:paintRect(a, b, w, h, Blitbuffer.COLOR_BLACK) end,
            x + math.floor((size - art) / 2), y + math.floor((size - art) / 2), art, math.max(2, math.floor(art / 9)))
    end
    local c = InputContainer:new{ dimen = Geom:new{ w = size, h = size }, XW:new{} }
    c.ges_events = { TapX = { GestureRange:new{ ges = "tap", range = c.dimen } } }
    function c:onTapX() if callback then callback() end return true end
    return c
end

return O
