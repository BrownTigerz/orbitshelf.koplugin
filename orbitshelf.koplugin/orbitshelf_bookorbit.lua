-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
local O = require("orbitshelf_core")
local SOURCE_ID, T, TAG, UIManager, _, cfg = O.SOURCE_ID, O.T, O.TAG, O.UIManager, O._, O.cfg
local lfs, logger = O.lfs, O.logger

-- ---- Presence checks --------------------------------------------------------------

local bo_installed
local function bookOrbitInstalled()
    if bo_installed ~= nil then return bo_installed end
    if lfs.attributes("plugins/bookorbit.koplugin/main.lua", "mode") == "file"
        or lfs.attributes("plugins/BookOrbit.koplugin/main.lua", "mode") == "file" then
        bo_installed = true
    else
        bo_installed = pcall(require, "bookorbit_api") and true or false
    end
    return bo_installed
end

-- 2.2.7 (TK): Use BookOrbit, the one switch. Off, or BookOrbit not installed: OrbitShelf is
-- this device's only. Nothing from BookOrbit shows (not even what's saved; it stays on
-- the device for when it's on again) and nothing waits on Wi-Fi for it.
function O.boActive()
    return cfg.bookorbit_on ~= false and bookOrbitInstalled()
end

local function bookOrbitSignedIn()
    local s = G_reader_settings and G_reader_settings:readSetting("bookorbit")
    return type(s) == "table" and s.server_url and s.username and s.userkey and true or false
end

local function getBookshelf(ui)
    ui = ui or (package.loaded["apps/filemanager/filemanager"]
        and package.loaded["apps/filemanager/filemanager"].instance)
    if type(ui) == "table" and type(ui.bookshelf) == "table" then return ui.bookshelf end
    -- Reader context
    local ReaderUI = package.loaded["apps/reader/readerui"]
    if type(ReaderUI) == "table" and type(ReaderUI.instance) == "table"
            and type(ReaderUI.instance.bookshelf) == "table" then
        return ReaderUI.instance.bookshelf
    end
    return nil
end

-- ---- BookOrbit API helpers (aligned with 2-simpleui-sidepanel) --------------------

local function boApiClient()
    -- 2.2.7: Use BookOrbit off: nothing asks BookOrbit for anything
    if not O.boActive() then return nil, "BookOrbit is off" end
    local s = G_reader_settings and G_reader_settings:readSetting("bookorbit")
    if type(s) ~= "table" or not s.server_url or not s.username or not s.userkey then
        return nil, "not signed in"
    end
    local ok, BookOrbitApi = pcall(require, "bookorbit_api")
    if not ok or type(BookOrbitApi) ~= "table" or type(BookOrbitApi.new) ~= "function" then
        return nil, "BookOrbit not installed"
    end
    -- BookOrbit's own options when its plugin is loaded: the server wants the device
    -- id, model and plugin version on device calls (match-check answered 400 without
    -- them, so downloads weren't linked for syncing)
    local okP, PL = pcall(require, "pluginloader")
    local inst = okP and type(PL) == "table" and type(PL.getPluginInstance) == "function"
        and PL:getPluginInstance("bookorbit")
    if type(inst) == "table" and type(inst.apiOpts) == "function" then
        local okO, opts = pcall(inst.apiOpts, inst, false)
        if okO and type(opts) == "table" and opts.server_url then return BookOrbitApi.new(opts) end
    end
    local cls = type(inst) == "table" and getmetatable(inst)
    return BookOrbitApi.new({
        server_url = s.server_url,
        username = s.username,
        userkey = s.userkey,
        device_id = G_reader_settings:readSetting("device_id") or s.device_id,
        device_model = require("device").model,
        plugin_version = type(inst) == "table" and inst.PLUGIN_VERSION
            or (type(cls) == "table" and cls.PLUGIN_VERSION) or nil,
    })
end

local function isWifiOn()
    local ok, NetworkMgr = pcall(require, "ui/network/manager")
    if ok and type(NetworkMgr) == "table" then
        if type(NetworkMgr.isWifiOn) == "function" then
            local a, b = pcall(NetworkMgr.isWifiOn, NetworkMgr)
            if a then return b end
        end
        if type(NetworkMgr.isConnected) == "function" then
            local a, b = pcall(NetworkMgr.isConnected, NetworkMgr)
            if a then return b end
        end
    end
    return false
end

local function onDeviceByBookId(refresh)
    local ok, SM = pcall(require, "bookorbit_state_manager")
    if not (ok and type(SM) == "table") then return {} end
    if refresh and type(SM.invalidate) == "function" then pcall(SM.invalidate) end
    if type(SM.onDeviceMaps) == "function" then
        local okm, maps = pcall(SM.onDeviceMaps)
        if okm and type(maps) == "table" and type(maps.byBookId) == "table" then
            return maps.byBookId
        end
    end
    return {}
end

local function liveBookPath(book_id)
    if book_id == nil then return nil end
    local on_device = onDeviceByBookId(false)
    local fp = on_device[book_id] or on_device[tostring(book_id)] or on_device[tonumber(book_id)]
    if type(fp) == "string" and fp ~= "" and lfs.attributes(fp, "mode") == "file" then
        return fp
    end
    -- Side Panel local downloads waiting to be linked
    local mine = G_reader_settings and G_reader_settings:readSetting("simpleui_sidepanel_bo_local")
    local own = type(mine) == "table" and mine[tostring(book_id)] or nil
    if type(own) == "string" and lfs.attributes(own, "mode") == "file" then return own end
    return nil
end

-- books removed this session: BookOrbit's on-device map can list them until it next
-- rebuilds, so the Show filter (On Device / Not On Device) leaves them out at once
local removed_ids = {}

-- Book ids on the device, from BookOrbit's map and the Side Panel's own downloads (no
-- file checks: the shelf filter runs over whole lists). Kept for 2 s, so a page of
-- covers asking one by one (Not On Device mark) builds it once; a download or a
-- removal drops it at once.
local id_set_cache, id_set_at
local function onDeviceIdSetChanged() id_set_cache = nil end
local function onDeviceIdSet()
    local now = os.time()
    if id_set_cache and id_set_at and now >= id_set_at and now - id_set_at < 2 then return id_set_cache end
    local set = {}
    for id in pairs(onDeviceByBookId(false)) do
        local n = tonumber(id)
        if n and not removed_ids[n] then set[n] = true end
    end
    local mine = G_reader_settings and G_reader_settings:readSetting("simpleui_sidepanel_bo_local")
    if type(mine) == "table" then
        for id, fp in pairs(mine) do
            local n = tonumber(id)
            if n and type(fp) == "string" and not removed_ids[n] then set[n] = true end
        end
    end
    id_set_cache, id_set_at = set, now
    return set
end

-- Bookshelf wants `authors` as a list of names and `author` as the first one.
local function authorList(book)
    local out = {}
    if type(book.authors) == "table" then
        for _j, a in ipairs(book.authors) do
            if type(a) == "string" and a ~= "" then out[#out + 1] = a
            elseif type(a) == "table" and type(a.name) == "string" and a.name ~= "" then out[#out + 1] = a.name end
        end
    elseif type(book.authors) == "string" and book.authors ~= "" then
        out[1] = book.authors
    end
    if #out == 0 and type(book.author) == "string" and book.author ~= "" then out[1] = book.author end
    return out
end

-- "2026-10-31T14:03:22.000Z" -> unix time (UTC), nil when it does not parse
local function isoToUnix(str)
    if type(str) ~= "string" then return nil end
    local y, mo, d, h, mi, se = str:match("^(%d+)-(%d+)-(%d+)[T ](%d+):(%d+):(%d+)")
    if not y then return nil end
    y, mo, d, h, mi, se = tonumber(y), tonumber(mo), tonumber(d), tonumber(h), tonumber(mi), tonumber(se)
    local yy = mo <= 2 and y - 1 or y
    local era = math.floor(yy / 400)
    local yoe = yy - era * 400
    local doy = math.floor((153 * (mo + (mo > 2 and -3 or 9)) + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return (era * 146097 + doe - 719468) * 86400 + h * 3600 + mi * 60 + se
end

local function coverVersion(book)
    local t = tostring(book.updatedAt or book.coverUpdatedAt or ""):gsub("%D", "")
    if #t > 32 then t = t:sub(1, 16) .. t:sub(-16) end
    return t ~= "" and t or "0"
end

-- Covers live in the same folder BookOrbit and Side Panel use:
--   <datadir>/cache/bookorbit/<id>_<cv>.jpg
-- Prefer an already-cached cover; missing ones are fetched in the background
-- (Wi-Fi only, up to 8 at a time) via downloadCatalogThumbnail, so BookOrbit
-- sees them too. Clean Up Cache matches Reading Log Tweaks: newest of each
-- book kept, at most 600, half-finished .part files dropped.
local BoCovers = {}
do
    local index, index_at
    local wanted, tried, job = {}, {}, {}

    local function dir()
        return require("datastorage"):getDataDir() .. "/cache/bookorbit"
    end

    local function buildIndex()
        index = {}
        local d = dir()
        if lfs.attributes(d, "mode") ~= "directory" then return end
        for f in lfs.dir(d) do
            -- same pattern Side Panel / Reading Log use
            local id, tok = f:match("^(%d+)_(%d+)%.jpg$")
            if id and (not index[id] or tok > index[id].tok) then
                index[id] = { tok = tok, path = d .. "/" .. f }
            end
        end
    end

    function BoCovers.forget()
        index, tried, wanted = nil, {}, {}
    end

    function BoCovers.path(book_id, cv)
        if book_id == nil then return nil end
        if not index or os.time() - (index_at or 0) > 600 then
            buildIndex()
            index_at = os.time()
        end
        local id = tostring(book_id)
        local hit = index[id]
        if hit and lfs.attributes(hit.path, "mode") ~= "file" then
            index[id] = nil
            tried[tonumber(book_id)] = nil
            hit = nil
        end
        if hit then return hit.path end
        -- exact version path (even if index is stale)
        if cv then
            local exact = string.format("%s/%s_%s.jpg", dir(), id, tostring(cv))
            if lfs.attributes(exact, "mode") == "file" then return exact end
        end
        return nil
    end

    function BoCovers.want(book_id, cv)
        local id = tonumber(book_id)
        if id and not tried[id] and not BoCovers.path(id, cv) then
            wanted[id] = tostring(cv or "0")
        end
    end

    function BoCovers.fetch(on_done)
        if O.inFlight(job, "covers", 90) or next(wanted) == nil or not isWifiOn() then return end
        if type(O.runWorker) ~= "function" then return end
        local client = boApiClient()
        if not client then wanted = {} return end
        local jobs, d = {}, dir()
        for id, cv in pairs(wanted) do
            if #jobs < 8 then
                tried[id] = true
                jobs[#jobs + 1] = { id = id, path = string.format("%s/%d_%s.jpg", d, id, cv) }
            end
        end
        for _i, j in ipairs(jobs) do wanted[j.id] = nil end
        if #jobs == 0 then return end
        job.covers = os.time()
        require("util").makePath(d)
        -- in OrbitShelf's worker: BookOrbit's runInSubprocess (used before 1.2.17) only
        -- forks with its background_requests flag on, which our client doesn't set, so
        -- each batch of 8 covers downloaded on the screen's thread and froze it
        O.runWorker(client, function()
            local n = 0
            for _i, j in ipairs(jobs) do
                local ok = client:downloadCatalogThumbnail(j.id, j.path, {
                    temp_path = j.path .. ".part",
                    max_bytes = 4 * 1024 * 1024,
                    background = false,
                })
                if ok then n = n + 1 end
            end
            return { n = n }
        end, function(res)
            job.covers = nil
            local got = type(res) == "table" and tonumber(res.n) or 0
            if next(wanted) ~= nil then
                UIManager:nextTick(function() BoCovers.fetch(on_done) end)
            end
            if got > 0 then
                index = nil
                local bs = getBookshelf()
                if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
                if on_done then pcall(on_done, got) end
            end
        end, 90)
    end

    -- Reading Log style: newest cover per book, max 600, drop old + .part leftovers
    function BoCovers.cleanUp()
        local res = { files = 0, bytes = 0, entries = 0 }
        local function gone(path)
            local size = lfs.attributes(path, "size") or 0
            if os.remove(path) then
                res.files = res.files + 1
                res.bytes = res.bytes + size
            end
        end
        local d = dir()
        local newest, all = {}, {}
        if lfs.attributes(d, "mode") == "directory" then
            for name in lfs.dir(d) do
                -- half-finished downloads, ten minutes old or more
                if name:match("%.part$") then
                    local path = d .. "/" .. name
                    local at = lfs.attributes(path, "modification") or 0
                    if os.time() - at >= 600 then gone(path) end
                else
                    local id = name:match("^a?(%d+)_[%w]+%.jpg$")
                    if id then
                        local path = d .. "/" .. name
                        local at = lfs.attributes(path, "modification") or 0
                        local who = (name:sub(1, 1) == "a" and "a" or "") .. id
                        local e = { path = path, at = at }
                        all[#all + 1] = e
                        local cur = newest[who]
                        if not cur or at > cur.at then
                            if cur then cur.old = true end
                            newest[who] = e
                        else
                            e.old = true
                        end
                    end
                end
            end
            for _i, e in ipairs(all) do
                if e.old then gone(e.path) end
            end
            local keep = {}
            for _k, e in pairs(newest) do
                if not e.old then keep[#keep + 1] = e end
            end
            table.sort(keep, function(a, b) return a.at > b.at end)
            -- Offline Library keeps a cover for every book, so no cap then
            if not cfg.offline_library then
                for i = 601, #keep do gone(keep[i].path) end
            end
        end
        -- Side Panel local downloads whose file is gone
        local mine = G_reader_settings and G_reader_settings:readSetting("simpleui_sidepanel_bo_local")
        if type(mine) == "table" then
            local changed = false
            for k, path in pairs(mine) do
                if type(path) ~= "string" or lfs.attributes(path, "mode") ~= "file" then
                    mine[k] = nil
                    changed = true
                    res.entries = res.entries + 1
                end
            end
            if changed then G_reader_settings:saveSetting("simpleui_sidepanel_bo_local", mine) end
        end
        BoCovers.forget()
        -- Side Panel / Reading Log forget hooks when present
        pcall(function()
            local SP = package.loaded.simpleui_sidepanel
            if type(SP) == "table" and type(SP.boCoverForget) == "function" then SP.boCoverForget() end
        end)
        return res
    end
end

local function coverPathFor(book_id, cv)
    return BoCovers.path(book_id, cv)
end

-- ---- Offline Library: saved details for every BookOrbit book ----------------------
-- One line per book in its library's folder, settings/orbitshelf/libraries/<library>/
-- offline.txt (book id, cover version, page count, published, language, publisher, genres,
-- description). New lines are added at the end (cheap: nothing is rewritten while it
-- builds); the last line for a book wins, and the files are tidied at the end of a build.
-- Covers go in the shared BookOrbit cover folder. Book files are never downloaded by this.
local Offline = { store = nil }
local offline_files = O.libLines("offline.txt")
-- before 2.2.17: one file in the KOReader folder (2.2.17's first test: settings/orbitshelf)
local function oldOfflineFiles()
    return { require("datastorage"):getDataDir() .. "/orbitshelf-library.txt", O.dataDir() .. "/library.txt" }
end

local function esc(v)
    return (tostring(v or ""):gsub("\\", "\\\\"):gsub("\t", "\\t"):gsub("\r?\n", "\\n"):gsub("\31", " "))
end

local UNESC = { t = "\t", n = "\n", ["\\"] = "\\" }
local function unesc(v)
    return (v:gsub("\\(.)", function(c) return UNESC[c] or c end))
end

function Offline.line(e)
    local g = {}
    for _i, t in ipairs(type(e.g) == "table" and e.g or {}) do g[#g + 1] = esc(t) end
    return table.concat({ esc(e.id), esc(e.cv), esc(e.p), esc(e.pub), esc(e.lang), esc(e.publisher),
        table.concat(g, "\31"), esc(e.d), e.nc and "1" or "" }, "\t")
end

function Offline.parse(line)
    local f = {}
    for part in (line .. "\t"):gmatch("([^\t]*)\t") do f[#f + 1] = part end
    if #f < 8 or f[1] == "" then return nil end
    local g = {}
    for t in f[7]:gmatch("[^\31]+") do g[#g + 1] = unesc(t) end
    local function opt(v) v = unesc(v) return v ~= "" and v or nil end
    return { id = unesc(f[1]), cv = unesc(f[2]), p = tonumber(f[3]), pub = opt(f[4]), lang = opt(f[5]),
        publisher = opt(f[6]), g = g, d = opt(f[8]), nc = f[9] == "1" or nil }
end

local function parseOffline(line)
    local e = Offline.parse(line)
    if e then return e.id, e end
    return nil
end

local function lineOf(_id, e) return Offline.line(e) end

function Offline.load()
    if Offline.store then return Offline.store end
    local store = offline_files:load(parseOffline)
    -- once: the single file of before, into the library folders
    local olds, moved = oldOfflineFiles(), false
    for i = 1, #olds do
        local f = io.open(olds[i], "r")
        if f then
            for line in f:lines() do
                local e = Offline.parse(line)
                if e then store[e.id] = e end -- the last line for a book wins
            end
            f:close()
            moved = true
        end
    end
    if moved and offline_files:rewrite(store, lineOf) then
        for i = 1, #olds do os.remove(olds[i]) end
    end
    Offline.store = store
    return store
end

-- save a batch: add its lines at the end of each book's library file
function Offline.put(list)
    local store = Offline.load()
    local out = {}
    for _i, e in ipairs(list or {}) do
        e.id = tostring(e.id)
        store[e.id] = e
        out[#out + 1] = { e.id, Offline.line(e) }
    end
    if #out == 0 then return end
    local t0 = O.perfNow and O.perfNow()
    offline_files:append(out)
    if O.perf then O.perf("save: offline details", t0) end
end

function Offline.count()
    local n, k = 0, next(Offline.load())
    while k ~= nil do n, k = n + 1, next(Offline.store, k) end
    return n
end

-- write the files again once old lines pile up, or books changed library
function Offline.tidy()
    local store = Offline.load()
    if offline_files:stale(Offline.count(), 50) then
        local t0 = O.perfNow and O.perfNow()
        offline_files:rewrite(store, lineOf)
        if O.perf then O.perf("save: offline details (tidy)", t0) end
    end
end

function Offline.delete()
    offline_files:remove()
    local olds = oldOfflineFiles()
    for i = 1, #olds do os.remove(olds[i]) end
    Offline.store = {}
end

function Offline.entry(id)
    if not cfg.offline_library or id == nil then return nil end
    return Offline.load()[tostring(id)]
end

-- A list record gets the saved details (BookOrbit's lists don't carry them). The
-- fields it adds are noted on the record (bookorbit_filled), so they come off again
-- once Offline Library is off or deleted: the saved lists keep these records.
local FILL_FIELDS = { "description", "pages", "page_count", "published", "lang", "publisher", "genres" }
-- 1.6.0 filled records without noting it; BookOrbit's lists carry none of these
-- fields, so such a record had them all from the saved details
local function filledOf(rec)
    if type(rec.bookorbit_filled) == "table" then return rec.bookorbit_filled end
    if rec.bookorbit_saved then
        local all = {}
        for _i, k in ipairs(FILL_FIELDS) do all[k] = true end
        return all
    end
    return nil
end

function Offline.unfill(rec)
    local f = type(rec) == "table" and filledOf(rec)
    if type(f) == "table" then
        for _i, k in ipairs(FILL_FIELDS) do
            if f[k] then rec[k] = nil end
        end
    end
    if type(rec) == "table" then rec.bookorbit_filled, rec.bookorbit_saved = nil, nil end
    return rec
end

function Offline.fill(rec)
    if type(rec) ~= "table" then return rec end
    local e = Offline.entry(rec.bookorbit_id)
    if not e then return Offline.unfill(rec) end
    local f = filledOf(rec) or {}
    local function set(k, v)
        if v == nil then return end
        if rec[k] == nil or rec[k] == "" or f[k] then rec[k] = v; f[k] = true end
    end
    set("description", e.d)
    if e.p and e.p > 0 then set("pages", e.p); set("page_count", e.p) end
    set("published", e.pub)
    set("lang", e.lang)
    set("publisher", e.publisher)
    if #e.g > 0 and (rec.genres == nil or #rec.genres == 0 or f.genres) then rec.genres = e.g; f.genres = true end
    rec.bookorbit_filled = next(f) and f or nil
    rec.bookorbit_saved = true
    return rec
end

-- size on the device: the details file plus the covers (counted at most once a minute)
local offline_size, offline_size_at
function Offline.size()
    if offline_size and os.time() - (offline_size_at or 0) < 60 then return offline_size end
    local bytes = 0
    local folders = O.Libs.folders()
    for i = 1, #folders do bytes = bytes + (lfs.attributes(folders[i].path .. "/offline.txt", "size") or 0) end
    local d = require("datastorage"):getDataDir() .. "/cache/bookorbit"
    if lfs.attributes(d, "mode") == "directory" then
        for name in lfs.dir(d) do
            if name:match("^%d+_%d+%.jpg$") then bytes = bytes + (lfs.attributes(d .. "/" .. name, "size") or 0) end
        end
    end
    offline_size, offline_size_at = bytes, os.time()
    return bytes
end
function Offline.sizeChanged() offline_size = nil end

-- Saved lists (page cache): key -> { t=, items=, total= }
-- In their own file, koreader/orbitshelf-lists.lua (1.2.17). Before, they sat in
-- KOReader's settings, so every settings save, by any plugin, rewrote all of them.
-- Written when KOReader saves its settings (sleep, closing a book, exit) and only when
-- something changed; moved over from the settings once.
local page_cache = {}
local CACHE_KEY = "orbitshelf_tweaks_pages_2" -- 1.5.2 - 1.2.16: in KOReader's settings
local OLD_CACHE_KEY = "orbitshelf_tweaks_pages" -- 1.5.1 and older: authors saved as one string
local lists_store, lists_dirty

-- 2.2.17 (TK, Reddit): one file per list in settings/orbitshelf/lists/, and only the lists
-- that changed are written (a library of thousands of books made the single file several MB,
-- written whole on every KOReader settings save). The old orbitshelf-lists.lua is split once.
local written = {} -- list key -> what was last written (when fetched, size, edits)
local function sig(v)
    return type(v) == "table" and (tostring(v.t) .. ":" .. tostring(type(v.items) == "table" and #v.items or 0) .. ":" .. tostring(v.rev or 0)) or nil
end

local function listsStore()
    if lists_store == nil then
        lists_store = false
        local ok, LuaSettings = pcall(require, "luasettings")
        local okD, dir = pcall(O.dataSubDir, "lists")
        if ok and type(LuaSettings) == "table" and okD and dir then
            lists_store = { dir = dir, LS = LuaSettings }
        end
    end
    return lists_store or nil
end

-- A library's lists go in its folder (libraries/<library>/lists/), named after what they
-- show (sort-title.lua …); lists of several libraries (smart scopes, collections, search,
-- the whole catalog) in lists/.
local at = {} -- list key -> the file it was read from or written to
local function listLib(key) return tonumber(tostring(key):match("libraryId=(%d+)")) end

-- 2.2.17: a library's list says which books are in it (BookOrbit's records don't)
local function noteLibrary(key, items, total)
    local lib = listLib(key)
    if not lib or type(items) ~= "table" then return end
    local ids = {}
    for i = 1, #items do
        local id = type(items[i]) == "table" and items[i].bookorbit_id
        if id then ids[#ids + 1] = id end
    end
    -- the whole library (no filter, every page): books not in it any more come off
    local rest = tostring(key):gsub("libraryId=%d+", ""):gsub("sort=[^&]*", ""):gsub("order=[^&]*", ""):gsub("&", "")
    local whole = rest == "" and tonumber(total) ~= nil and #ids >= tonumber(total)
    O.Libs.note(lib, ids, whole)
end

local function listFile(st, key)
    local k = tostring(key)
    local lib = listLib(k)
    local dir = st.dir
    if lib then
        dir = O.Libs.dir(lib) .. "/lists"
        if O.lfs.attributes(dir, "mode") ~= "directory" then O.lfs.mkdir(dir) end
        k = k:gsub("&?libraryId=%d+", ""):gsub("^&", "")
    end
    k = k:gsub("=", "-"):gsub("[^%w%-_]", "_")
    if k == "" then k = "all" end
    return dir .. "/" .. k .. ".lua"
end

-- every folder lists are kept in
local function listDirs(st)
    local out = { st.dir }
    local folders = O.Libs.folders()
    for i = 1, #folders do
        local d = folders[i].path .. "/lists"
        if O.lfs.attributes(d, "mode") == "directory" then out[#out + 1] = d end
    end
    return out
end

local function loadPageCache()
    if G_reader_settings and G_reader_settings:readSetting(OLD_CACHE_KEY) ~= nil then
        G_reader_settings:delSetting(OLD_CACHE_KEY)
    end
    local st = listsStore()
    local saved
    if st then
        -- the lists' files (each holds its key, so odd characters in a key don't matter)
        local dirs = listDirs(st)
        for i = 1, #dirs do
            local dir = dirs[i]
            pcall(function()
                for name in O.lfs.dir(dir) do
                    if name:match("%.lua$") then
                        local okO, f = pcall(st.LS.open, st.LS, dir .. "/" .. name)
                        local k, v = okO and f and f:readSetting("key"), okO and f and f:readSetting("data")
                        if type(k) == "string" and type(v) == "table" then
                            saved = saved or {}
                            saved[k] = v
                            written[k], at[k] = sig(v), dir .. "/" .. name
                        end
                    end
                end
            end)
        end
        -- once: the old single file (2.2.16 and before)
        local old = require("datastorage"):getDataDir() .. "/orbitshelf-lists.lua"
        if not saved and O.lfs.attributes(old, "mode") == "file" then
            local okO, f = pcall(st.LS.open, st.LS, old)
            saved = okO and f and f:readSetting("pages") or nil
            if saved ~= nil then lists_dirty = true end
        end
    end
    if saved == nil and G_reader_settings then
        saved = G_reader_settings:readSetting(CACHE_KEY)
        if saved ~= nil then lists_dirty = true end -- moves to the files at the next save
    end
    if type(saved) == "table" then
        for k, v in pairs(saved) do page_cache[k] = v end
        -- an empty list saved from a failed fetch must not hide the shelf
        for k, v in pairs(page_cache) do
            if type(v) ~= "table" or type(v.items) ~= "table" or #v.items == 0 then
                page_cache[k] = nil
            end
        end
        -- which books are in which library (moving up from 2.2.16: before any build runs)
        for k, v in pairs(page_cache) do noteLibrary(k, v.items, v.total) end
    end
end
loadPageCache()

local function savePageCache()
    if not G_reader_settings then return end
    -- Keep the cache small: drop entries older than offline_ttl
    local now = os.time()
    local slim = {}
    for k, v in pairs(page_cache) do
        -- Offline Library: lists are kept until they're pulled fresh, however old
        if type(v) == "table" and type(v.t) == "number"
                and (cfg.offline_library or (now - v.t) < (cfg.offline_ttl or 21600)) then
            slim[k] = v
        end
    end
    for k in pairs(page_cache) do if slim[k] == nil then page_cache[k] = nil end end
    lists_dirty = true
end

-- KOReader is saving its settings: write the lists that changed (each its own file)
local function flushPageCache()
    if not lists_dirty then return end
    local st = listsStore()
    if not st then return end
    local t0 = os.clock()
    local p0 = O.perfNow and O.perfNow()
    local n = 0
    for k, v in pairs(page_cache) do
        local s = sig(v)
        local path = listFile(st, k)
        if s and (written[k] ~= s or at[k] ~= path) then
            local okO, f = pcall(st.LS.open, st.LS, path)
            if okO and f then
                f:saveSetting("key", k)
                f:saveSetting("data", v)
                if pcall(f.flush, f) then
                    -- kept somewhere else before (2.2.17's first test, a renamed library): moved
                    if at[k] and at[k] ~= path then os.remove(at[k]) os.remove(at[k] .. ".old") end
                    written[k], at[k], n = s, path, n + 1
                end
            end
        end
    end
    -- lists that are gone
    for k in pairs(written) do
        if page_cache[k] == nil then
            local path = at[k] or listFile(st, k)
            os.remove(path)
            os.remove(path .. ".old")
            written[k], at[k] = nil, nil
        end
    end
    O.Libs.save()
    lists_dirty = false
    local old = require("datastorage"):getDataDir() .. "/orbitshelf-lists.lua"
    if O.lfs.attributes(old, "mode") == "file" then os.remove(old) os.remove(old .. ".old") end
    if G_reader_settings and G_reader_settings:readSetting(CACHE_KEY) ~= nil then
        G_reader_settings:delSetting(CACHE_KEY)
    end
    if n > 0 and O.perf then O.perf("save: lists", p0) end
    if cfg.diagnostics and n > 0 then
        O.logger.info(O.TAG, string.format("diag: saved %d list%s in %d ms", n, n == 1 and "" or "s", math.floor((os.clock() - t0) * 1000)))
    end
end

-- forget every saved list (the table itself stays: other files hold it)
local function clearPageCache()
    for k in pairs(page_cache) do page_cache[k] = nil end
end

-- 1.3.0: BookOrbit's reading status and progress, kept on the record as
-- bookorbit_status / bookorbit_pct and shown through Bookshelf's own cover badges
-- (status, read_status, book_pct, percent_finished) for books that aren't on the
-- device. On the device KOReader's own status wins: the fields come off and
-- Bookshelf reads the book's file as it always has. A list saved before 1.3.0
-- has no bookorbit_status and is left as it was until its next refresh.
local BO_STATUS = {
    read = "finished", skimmed = "finished",
    reading = "reading", rereading = "reading",
    on_hold = "on_hold", abandoned = "abandoned",
    unread = "unread", want_to_read = "unread",
}
local function applyReadState(rec)
    if type(rec) ~= "table" then return rec end
    if rec.downloaded or rec.bookorbit_status == nil then
        if rec.bookorbit_state_on then
            rec.status, rec.read_status, rec.book_pct, rec.percent_finished = nil, nil, nil, nil
            rec.bookorbit_state_on = nil
        end
        return rec
    end
    local pct = tonumber(rec.bookorbit_pct)
    -- a status waiting in the Queue (1.3.1) shows until it's sent
    local queued = O.Queue and O.Queue.statusOf(rec.bookorbit_id)
    local st = BO_STATUS[queued or rec.bookorbit_status]
    if not st then
        -- no status set in BookOrbit: progress alone says reading
        st = (pct and pct > 0 and pct < 1) and "reading" or "unread"
    end
    if st == "finished" then pct = pct or 1 end
    rec.status, rec.read_status = st, st
    rec.book_pct, rec.percent_finished = pct, pct
    rec.bookorbit_state_on = true
    return rec
end

-- 2.1.15: the book's files, kept small for the Book Page: format, role, size, read-along
local function filesOf(book)
    if type(book.files) ~= "table" then return nil end
    local out = {}
    for _i, f in ipairs(book.files) do
        if type(f) == "table" and type(f.format) == "string" and (f.role == "primary" or f.role == "content") then
            local mo = type(f.mediaOverlay) == "table" and f.mediaOverlay.available == true
                or f.mediaOverlayAvailable == true or f.sourceMediaOverlayAvailable == true
            out[#out + 1] = { id = tonumber(f.id), fmt = f.format:lower(), role = f.role, size = tonumber(f.sizeBytes),
                ra = mo or nil }
        end
    end
    return #out > 0 and out or nil
end
O.filesOf = filesOf

local function recordFromBo(book)
    local id = book.id
    local fp = liveBookPath(id)
    local cv = coverVersion(book)
    local cover = coverPathFor(id, cv)
    if not cover then
        -- queue background fetch into the shared BookOrbit cache folder
        BoCovers.want(id, cv)
    end
    local series = book.seriesName or book.series or ""
    local series_index = tonumber(book.seriesIndex) or tonumber(book.series_index)
    local genres
    if type(book.genres) == "table" then
        genres = {}
        for _i, g in ipairs(book.genres) do
            if type(g) == "string" then genres[#genres + 1] = g
            elseif type(g) == "table" and g.name then genres[#genres + 1] = g.name end
        end
    elseif type(book.genre) == "string" and book.genre ~= "" then
        genres = { book.genre }
    elseif type(book.tags) == "table" then
        genres = {}
        for _i, t in ipairs(book.tags) do
            if type(t) == "string" then genres[#genres + 1] = t
            elseif type(t) == "table" and t.name then genres[#genres + 1] = t.name end
        end
    end
    local remote = "bookorbit://" .. tostring(id)
    local authors = authorList(book)
    local bo_pct = tonumber(book.progressPercentage)
    if bo_pct then bo_pct = math.max(0, math.min(1, bo_pct / 100)) end
    return applyReadState(Offline.fill({
        filepath = fp or remote,
        title = book.title or book.name or _("Untitled"),
        authors = authors,
        author = authors[1] or "",
        series = series,
        series_name = series,
        series_index = series_index,
        series_num = series_index and tostring(series_index) or nil,
        genres = genres,
        description = book.description or book.summary,
        cover_image_path = cover,
        pages = tonumber(book.pageCount) or tonumber(book.pages),
        last_opened = isoToUnix(book.lastReadAt),
        last_read_time = isoToUnix(book.lastReadAt),
        added_time = isoToUnix(book.addedAt),
        downloaded = fp and true or nil,
        bookorbit_id = id,
        bookorbit_cv = cv,
        is_bookorbit = true,
        -- Bookshelf stamps source_kind itself; we also mark for owns()
        source_kind = SOURCE_ID,
        -- "" when BookOrbit has no status for it (so a 1.3.0 record is told apart
        -- from an older saved one, which has none at all)
        bookorbit_status = type(book.readStatus) == "string" and book.readStatus or "",
        bookorbit_pct = bo_pct,
        files = filesOf(book),
    }))
end

local function refreshCoverPaths(items)
    if type(items) ~= "table" then return items end
    for _i, rec in ipairs(items) do
        if type(rec) == "table" and rec.bookorbit_id then
            -- on the device or not, as of now (a download or a removal since the list was saved)
            local live = liveBookPath(rec.bookorbit_id)
            if live then
                rec.filepath, rec.downloaded = live, true
            else
                rec.filepath, rec.downloaded = "bookorbit://" .. tostring(rec.bookorbit_id), nil
            end
            local path = coverPathFor(rec.bookorbit_id, rec.bookorbit_cv)
            if path then
                rec.cover_image_path = path
            else
                BoCovers.want(rec.bookorbit_id, rec.bookorbit_cv)
            end
            Offline.fill(rec)
            applyReadState(rec)
        end
    end
    return items
end

-- A saved list that's over cache_ttl old (30 min) is shown as it is, and a fresh copy
-- is fetched in the background worker; the shelf is redrawn only if the list changed.
-- (Before 1.2.10 the shelf waited on the network, about 1 s, before showing.)
local refreshing = {}

local function listSignature(items)
    local parts = {}
    for _i, r in ipairs(items or {}) do
        -- the reading status and progress too (1.3.0): a change there is saved and redrawn
        parts[#parts + 1] = tostring(r.bookorbit_id) .. ":" .. tostring(r.bookorbit_cv)
            .. ":" .. tostring(r.bookorbit_status) .. ":" .. tostring(r.bookorbit_pct)
    end
    return table.concat(parts, ",")
end

local function refreshInBackground(key, api_params, client)
    if O.inFlight(refreshing, key, 120) or type(O.runWorker) ~= "function" then return false end
    refreshing[key] = os.time()
    O.runWorker(client, function()
        local books, seen, page, total = {}, {}, 1, nil
        for _guard = 1, 20 do
            local q = {}
            for k, v in pairs(api_params or {}) do q[k] = v end
            q.page, q.size = page, 100
            local body = client:catalogBooks(q)
            if type(body) ~= "table" then return nil end
            local items = body.items or body.books or body.entries or {}
            if type(items) ~= "table" or #items == 0 then break end
            for _i, book in ipairs(items) do
                if type(book) == "table" and book.id and not seen[book.id] then
                    seen[book.id] = true
                    books[#books + 1] = recordFromBo(book)
                end
            end
            total = tonumber(body.total) or tonumber(body.totalCount) or total
            if (total and page * 100 >= total) or #items < 100 then break end
            page = page + 1
        end
        return { items = books, total = total or #books }
    end, function(res)
        refreshing[key] = nil
        if type(res) ~= "table" or type(res.items) ~= "table" then return end
        local old = page_cache[key]
        if type(old) == "table" and listSignature(old.items) == listSignature(res.items) then
            old.t = os.time() -- same list: only its age changes, nothing to redraw
            lists_dirty = true
            return
        end
        page_cache[key] = { t = os.time(), items = res.items, total = res.total }
        noteLibrary(key, res.items, res.total)
        savePageCache()
        local bs = getBookshelf()
        if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
    end, 120)
    return true
end

local function fetchBoPage(api_params, force)
    local client, err = boApiClient()
    if not client then return {}, nil, err end

    local key_parts = {}
    for k, v in pairs(api_params or {}) do
        key_parts[#key_parts + 1] = tostring(k) .. "=" .. tostring(v)
    end
    table.sort(key_parts)
    local key = table.concat(key_parts, "&")
    local now = os.time()
    local entry = page_cache[key]
    local wifi = isWifiOn()

    -- 2.2.12 (TK, WTS 114): the whole library newest first is the same list as by title, in
    -- another order: sorted here from the other saved list (while it's fresh) instead of
    -- fetched again (TK's log: both pulled within minutes, ~0.4 s and twice the memory)
    -- 2.2.14 (TK's log: Recent came first, then by title was fetched anyway): either way round
    local other_key = key == "sort=recently_added" and "sort=title" or (key == "sort=title" and "sort=recently_added") or nil
    local by_title = other_key and page_cache[other_key]
    if other_key and not force and type(by_title) == "table" and type(by_title.items) == "table"
            and #by_title.items > 0 and #by_title.items >= (tonumber(by_title.total) or 0) then
        local age = now - (by_title.t or 0)
        if (not wifi and age < (cfg.offline_ttl or 21600)) or (wifi and age < (cfg.cache_ttl or 1800)) then
            local list, dated = {}, 0
            for k = 1, #by_title.items do
                local r = by_title.items[k]
                list[k] = r
                if tonumber(r.added_time) then dated = dated + 1 end
            end
            -- newest first only when every book has its date (else BookOrbit's own order)
            if key == "sort=title" or dated == #list then
                if key == "sort=title" then
                    table.sort(list, function(a, b)
                        local ta, tb = tostring(a.title or ""):lower(), tostring(b.title or ""):lower()
                        if ta ~= tb then return ta < tb end
                        return (tonumber(a.bookorbit_id) or 0) < (tonumber(b.bookorbit_id) or 0)
                    end)
                else
                    table.sort(list, function(a, b)
                        local ta, tb = tonumber(a.added_time), tonumber(b.added_time)
                        if ta ~= tb then return ta > tb end
                        return (tonumber(a.bookorbit_id) or 0) > (tonumber(b.bookorbit_id) or 0)
                    end)
                end
                if O.cfg and O.cfg.diagnostics then
                    logger.info(TAG, "diag:", key, "sorted from the saved library list:", #list, "books, no fetch")
                end
                BoCovers.fetch()
                return refreshCoverPaths(list), by_title.total or #list
            end
        end
    end

    if not force and type(entry) == "table" and type(entry.items) == "table" then
        local age = now - (entry.t or 0)
        if (not wifi and age < (cfg.offline_ttl or 21600))
                or (wifi and age < (cfg.cache_ttl or 1800)) then
            local items = refreshCoverPaths(entry.items)
            BoCovers.fetch()
            return items, entry.total
        end
    end

    if not wifi and type(entry) == "table" and type(entry.items) == "table" then
        return refreshCoverPaths(entry.items), entry.total
    end

    -- old but usable: show it now, refresh it in the background
    local usable = not force and type(entry) == "table" and type(entry.items) == "table" and #entry.items > 0
    if usable and wifi and (O.inFlight(refreshing, key, 120) or refreshInBackground(key, api_params, client)) then
        local items = refreshCoverPaths(entry.items)
        BoCovers.fetch()
        return items, entry.total
    end

    local books, seen, page, page_size = {}, {}, 1, 100
    local total
    local failed = false
    for _guard = 1, 20 do
        local q = {}
        for k, v in pairs(api_params or {}) do q[k] = v end
        q.page, q.size = page, page_size
        local ok_body, body = pcall(function() return client:catalogBooks(q) end)
        if not ok_body or type(body) ~= "table" then
            failed = true
            logger.warn(TAG, "catalog fetch failed on page", page, "-", ok_body and "no usable reply" or tostring(body),
                "(wifi " .. (wifi and "on" or "off") .. ")")
            break
        end
        local items = body.items or body.books or body.entries or {}
        if type(items) ~= "table" or #items == 0 then break end
        for _i, book in ipairs(items) do
            if type(book) == "table" and book.id and not seen[book.id] then
                seen[book.id] = true
                books[#books + 1] = recordFromBo(book)
            end
        end
        total = tonumber(body.total) or tonumber(body.totalCount) or total
        if total and page * page_size >= total then break end
        if #items < page_size then break end
        page = page + 1
    end

    if failed then
        -- never cache a failed fetch: keep the last good list, or show what came in
        if #books == 0 and type(entry) == "table" and type(entry.items) == "table" and #entry.items > 0 then
            return refreshCoverPaths(entry.items), entry.total, "catalog fetch failed"
        end
        return books, total or #books, "catalog fetch failed"
    end
    if #books == 0 then
        logger.info(TAG, "catalog returned no books for", key ~= "" and key or "(all)")
    end
    page_cache[key] = { t = now, items = books, total = total or #books }
    noteLibrary(key, books, total or #books)
    savePageCache()
    -- pull missing covers into the shared cache (Side Panel / BookOrbit folder)
    BoCovers.fetch()
    return books, total or #books
end

-- ---- Download / remove (Side Panel style) -----------------------------------------

local function rememberLocalDownload(book_id, path)
    if tonumber(book_id) then removed_ids[tonumber(book_id)] = nil end
    onDeviceIdSetChanged()
    if not G_reader_settings or not book_id or not path then return end
    local mine = G_reader_settings:readSetting("simpleui_sidepanel_bo_local")
    if type(mine) ~= "table" then mine = {} end
    mine[tostring(book_id)] = path
    G_reader_settings:saveSetting("simpleui_sidepanel_bo_local", mine)
end

local function forgetLocalDownload(book_id)
    if not G_reader_settings or not book_id then return end
    local mine = G_reader_settings:readSetting("simpleui_sidepanel_bo_local")
    if type(mine) ~= "table" then return end
    mine[tostring(book_id)] = nil
    G_reader_settings:saveSetting("simpleui_sidepanel_bo_local", mine)
end

-- The hero shows a book picked on the shelf as Bookshelf's preview record. After a
-- download (or a removal) that record still points at the old place, so the hero kept
-- its old look until another book was picked and this one again. It is pointed at the
-- book's new place here, before the shelf redraws.
local function retargetHeroPreview(id, local_path)
    pcall(function()
        local bs = getBookshelf()
        local w = bs and bs._widget
        local pb = w and w._preview_book
        -- a record rebuilt from the file gets its id back when the hero draws it
        -- (asBookOrbit), so the id is enough
        if type(pb) ~= "table" or tonumber(pb.bookorbit_id) ~= tonumber(id) then return end
        if local_path then
            -- read from the file now, the way Bookshelf does for a book on the device
            local fresh = type(w._hydrateBook) == "function" and w:_hydrateBook({ filepath = local_path }) or nil
            if type(fresh) == "table" then
                fresh.bookorbit_id = tonumber(id) or id
                fresh.is_bookorbit = true
                w._preview_book = fresh
            else
                pb.filepath = local_path
                pb.downloaded = true
            end
        else
            -- back to the BookOrbit record (Download / Open In BookOrbit)
            local rec
            for _k, entry in pairs(page_cache) do
                for _i, r in ipairs(type(entry) == "table" and entry.items or {}) do
                    if type(r) == "table" and tonumber(r.bookorbit_id) == tonumber(id) then rec = r break end
                end
                if rec then break end
            end
            local remote = "bookorbit://" .. tostring(id)
            local copy = {}
            for k, v in pairs(rec or pb) do copy[k] = v end
            copy.filepath, copy.downloaded = remote, nil
            copy.bookorbit_id, copy.is_bookorbit, copy.source_kind = tonumber(id) or id, true, SOURCE_ID
            w._preview_book = copy
        end
        w._hero_book_cache = nil
    end)
end


-- Book Type › Both keeps a second copy, with the narration; its path
-- per book, so Remove From Device / Bulk Remove take it too
local function rememberNarratedCopy(book_id, path)
    if not G_reader_settings or not book_id or not path then return end
    local m = O.kept:readSetting("orbitshelf_narrated_copies")
    if type(m) ~= "table" then m = {} end
    m[tostring(book_id)] = path
    O.kept:saveSetting("orbitshelf_narrated_copies", m)
end

local function takeNarratedCopy(book_id)
    if not G_reader_settings or not book_id then return nil end
    local m = O.kept:readSetting("orbitshelf_narrated_copies")
    if type(m) ~= "table" or not m[tostring(book_id)] then return nil end
    local path = m[tostring(book_id)]
    m[tostring(book_id)] = nil
    O.kept:saveSetting("orbitshelf_narrated_copies", m)
    return path
end

-- books being downloaded right now (a second tap doesn't start another)
local downloading = {}

-- 2.1.15 (TK): a book's own pick on the Book Page's Files line, over Downloads › Book
-- Type for this book only: { mode = "text" | "narration" | "both", file = file id }
function O.bookPick(id)
    local m = O.kept:readSetting("orbitshelf_book_files")
    local p = type(m) == "table" and m[tostring(id)]
    return type(p) == "table" and p or nil
end
function O.setBookPick(id, pick)
    local m = O.kept:readSetting("orbitshelf_book_files")
    m = type(m) == "table" and m or {}
    m[tostring(id)] = (type(pick) == "table" and next(pick)) and pick or nil
    O.kept:saveSetting("orbitshelf_book_files", m)
end

-- opts (Bulk Download): quiet = no corner note and no "Open it now?"; no_redraw = the
-- shelf isn't redrawn per book (the batch redraws once); on_fail(msg) instead of a
-- popup, called for every way it can stop, so a queue always moves on.
local function downloadBookOrbitBook(book, on_done, opts)
    opts = opts or {}
    local function fail(msg)
        if opts.on_fail then
            pcall(opts.on_fail, msg)
        else
            UIManager:show(require("ui/widget/infomessage"):new{ text = msg })
        end
    end
    local id = tonumber(book and (book.bookorbit_id or book.id))
    if not id then return fail(_("No BookOrbit id")) end
    local client = boApiClient()
    if not client then return fail(_("BookOrbit is not signed in")) end

    -- the file a download takes: the main supported one
    local function pickFile(detail)
        local okU, CU = pcall(require, "bookorbit_catalog_util")
        local function usable(f) return type(f) == "table" and f.id and (not okU or CU.isSupportedFormat(f.format)) end
        -- 2.1.15: the file picked for this book on its Book Page, when there is one
        local want = tonumber(opts.file_id) or tonumber((O.bookPick(id) or {}).file)
        if want then
            for _i, f in ipairs(type(detail) == "table" and detail.files or {}) do
                if usable(f) and tonumber(f.id) == want then return f end
            end
        end
        for _i, f in ipairs(type(detail) == "table" and detail.files or {}) do
            if usable(f) and f.role == "primary" then return f end
        end
        for _i, f in ipairs(type(detail) == "table" and detail.files or {}) do
            if usable(f) then return f end
        end
        return nil
    end

    -- Same way the Side Panel and BookOrbit's own book page download: BookOrbit's
    -- download folder and layout, checked against the server's hash, then linked.
    -- The detail call, the download and the hash check run in OrbitShelf's background
    -- worker, so the shelf keeps drawing and taking taps; a corner note says what's
    -- happening. (Before 1.2.6 it showed BookOrbit's own loading pill, made for
    -- BookOrbit's pages, over Bookshelf's footer, and the download ran on the screen's
    -- thread, so the pill and the shelf glitched while it ran.)
    local function run()
        if O.inFlight(downloading, id, (cfg.readalong_download or "text") == "text" and 600 or 1800) then
            if opts.on_fail then pcall(opts.on_fail, _("Already downloading")) end
            return
        end
        local okR, Root = pcall(require, "bookorbit_download_root")
        local root = okR and type(Root) == "table" and Root.get and Root.get()
            or (G_reader_settings and G_reader_settings:readSetting("home_dir"))
        if type(root) ~= "string" or root == "" then
            return fail(_("Set a download folder in BookOrbit first."))
        end
        if type(O.runWorker) ~= "function" then return fail(_("Couldn't download it.")) end
        downloading[id] = os.time()
        local short = tostring(book.title or _("book"))
        if #short > 28 then short = short:sub(1, 26):gsub("[\128-\191]+$", ""):gsub("[\192-\255]$", "") .. "…" end
        local label = opts.progress_label or T(_("Downloading %1"), short)
        if not opts.quiet then O.Genres.note(label) end

        -- Progress for a big file (1.5 MB+): the worker leaves the file's size next to
        -- BookOrbit's partial download; the worker's own checks compare the two and the
        -- corner note shows the % (every 10%, at most every 3 s). No timer of its own.
        local tmpdir = (root ~= "/" and root or "") .. "/.bookorbit-tmp"
        local size_file = tmpdir .. "/orbitshelf-" .. tostring(id) .. ".size"
        local started = os.time()
        local last_pct, last_t = 0, 0
        local function progress(waited)
            if waited - last_t < 3 then return end
            local f = io.open(size_file, "r")
            if not f then return end
            local total = tonumber(f:read("*l") or "")
            f:close()
            if not total or total < 1500000 then return end
            local got, newest
            for name in lfs.dir(tmpdir) do
                if name:match("^bo_.*%.part$") then
                    local a = lfs.attributes(tmpdir .. "/" .. name)
                    if a and a.modification >= started - 2 and (not newest or a.modification > newest) then
                        got, newest = a.size, a.modification
                    end
                end
            end
            if not got then return end
            local pct = math.min(99, math.floor(100 * got / total))
            if pct - last_pct < 10 then return end
            last_pct, last_t = pct, waited
            O.Genres.note(label .. " " .. pct .. "%")
        end

        -- 2.0.2: which form of a read-along EPUB (Downloads › Book Type)
        -- 2.1.15: this book's own pick (Book Page › Files) over Book Type
        local mode = opts.book_type or (O.bookPick(id) or {}).mode or cfg.readalong_download or "text"
        O.runWorker(client, function()
            -- in the worker: everything that waits on the network or the disk
            local util = require("util")
            -- one file: variant nil = the server's plain delivery (a read-along EPUB
            -- comes text only); "original" = with its narration. suffix: added to the
            -- file name (Both keeps the two copies apart).
            -- require_narration: fail with no_narration before writing a file when the
            -- book has no media-overlay / read-along (Book Type › With Narration).
            local function getOne(variant, suffix, require_narration)
                local detail = client:catalogBook(id, variant)
                if type(detail) ~= "table" then return { err = "details" } end
                local file = pickFile(detail)
                if not file then return { err = "nofile" } end
                local has_narration = file.sourceMediaOverlayAvailable == true
                if require_narration and not has_narration then
                    return { err = "no_narration" }
                end
                -- asked for the narration, but the server sent the text only: a BookOrbit
                -- server from before read-along variants
                if variant == "original" and has_narration
                    and file.downloadVariant ~= "original" then
                    return { err = "variant" }
                end
                -- the Queue (1.3.1): enough room for this book? (50 MB kept free)
                if opts.check_space then
                    local size = tonumber(file.sizeBytes)
                    local du = util.diskUsage and util.diskUsage(root)
                    local free = type(du) == "table" and tonumber(du.available) or nil
                    if size and free and size + 50 * 1024 * 1024 > free then
                        return { err = "space", need = size, free = free }
                    end
                end
                -- the server's folder layout under the download folder
                local rel
                local dp = tostring(file.devicePath or ""):gsub("\\", "/"):gsub("^/+", "")
                if dp ~= "" then
                    local segs, bad = {}, false
                    for seg in dp:gmatch("[^/]+") do
                        if seg == ".." then bad = true break end
                        if seg ~= "." then segs[#segs + 1] = util.getSafeFilename(seg, root) end
                    end
                    if not bad and #segs > 0 then rel = table.concat(segs, "/") end
                end
                if not rel then
                    local okC, CU = pcall(require, "bookorbit_catalog_util")
                    local base = okC and CU.safeFilenameBase(detail) or tostring(detail.title or ("book-" .. id))
                    rel = util.getSafeFilename(base .. "." .. tostring(file.format or "epub"):lower(), root)
                end
                if suffix then
                    local stem, ext = rel:match("^(.*)(%.[^./]+)$")
                    rel = stem and (stem .. suffix .. ext) or (rel .. suffix)
                end
                local dest = (root ~= "/" and root or "") .. "/" .. rel
                local parent = dest:match("^(.*)/[^/]+$")
                if parent then util.makePath(parent) end
                if lfs.attributes(dest, "mode") ~= "file" then
                    local okX, Transfer = pcall(require, "bookorbit_download_transfer")
                    if not okX then return { err = "old" } end
                    pcall(Transfer.sweepStale, root)
                    -- the file's size, for the progress % (see progress above)
                    pcall(function()
                        Transfer.ensureTempDir(root)
                        local f = io.open(size_file, "w")
                        if f then
                            f:write(tostring(tonumber(file.sizeBytes) or ""))
                            f:close()
                        end
                    end)
                    local ok_t, ok, err = pcall(Transfer.run, {
                        root = root, destination = dest, generation = os.time(),
                        expected_bytes = file.sizeBytes, expected_hash = file.fileHash, hash = "partial_md5",
                        perform = function(o)
                            o.variant = file.selection and (file.requestedVariant or file.downloadVariant) or nil
                            o.selection = file.selection
                            return client:downloadCatalogFile(file.id, dest, o)
                        end,
                    })
                    if not (ok_t and ok) then return { err = tostring(ok_t and err or ok) } end
                end
                return { dest = dest, file_id = file.id, title = detail.title,
                    read_along = file.sourceMediaOverlayAvailable == true }
            end

            -- mark a successful result that has no media-overlay so callers can say so
            local function noNarration(r)
                if not r.err and not r.read_along then r.no_narration = true end
                return r
            end
            -- With Narration only: require a real read-along file; no silent text fallback
            if mode == "narration" then
                return getOne("original", nil, true)
            end
            if mode == "bookorbit" then
                -- BookOrbit's own EPUB delivery setting for this device
                local v
                pcall(function()
                    local s = G_reader_settings:readSetting("bookorbit")
                    if type(s) == "table" then v = require("bookorbit_delivery").resolve(s, client) end
                end)
                if v == "original" then
                    -- same rule as With Narration: only the narrated file if one exists
                    return getOne("original", nil, true)
                end
                return getOne(nil)
            end
            local res = getOne(nil)
            if mode == "both" then noNarration(res) end
            -- Both: text-only first, then the narrated copy beside it when the book has one
            if mode == "both" and not res.err then
                if res.read_along then
                    local r2 = getOne("original", " - With Narration", true)
                    if r2.err then
                        res.extra_err = r2.err
                    else
                        res.extra, res.extra_file_id = r2.dest, r2.file_id
                    end
                else
                    -- book has no narration at all
                    res.no_narration = true
                end
            end
            return res
        end, function(res)
            downloading[id] = nil
            pcall(os.remove, size_file)
            if type(res) ~= "table" then
                logger.warn(TAG, "download failed: no answer from the download (network?)", tostring(id))
                return fail(_("Couldn't download it. Check Wi-Fi and try again."))
            end
            if res.err then
                logger.warn(TAG, "download failed:", res.err)
                if res.err == "details" then return fail(_("Could not load book details")) end
                if res.err == "nofile" then return fail(_("No file this reader can open")) end
                if res.err == "old" then return fail(_("This BookOrbit version can't download from here.")) end
                if res.err == "no_narration" then
                    return fail(_("No narration file for this book."))
                end
                if res.err == "variant" then
                    return fail(_("This BookOrbit server can't send the narration. Update BookOrbit, or set Downloads › Book Type to Text Only."))
                end
                if res.err == "space" then
                    local mb = O.mb or function(b) return tostring(math.floor((b or 0) / 1048576)) .. " MB" end
                    return fail(T(_("Not enough space: needs %1, %2 free"), mb(res.need), mb(res.free)))
                end
                if res.err ~= "cancelled" then
                    fail(T(_("Couldn't download it:\n%1"), res.err))
                elseif opts.on_fail then
                    pcall(opts.on_fail, _("Cancelled"))
                end
                return
            end
            local dest = res.dest
            -- on the device straight away, before BookOrbit links it
            rememberLocalDownload(id, dest)
            -- downloaded some other way while it was queued: off the Queue
            if O.Queue then pcall(O.Queue.removeDownload, id, true) end
            -- Bulk / Queue: which parts came back
            if on_done then
                pcall(on_done, dest, {
                    no_narration = res.no_narration == true,
                    narration_failed = res.extra_err ~= nil,
                    narration_ok = res.extra ~= nil,
                })
            end
            -- the shelf shows it as on the device now, whoever started the download;
            -- before the link below, which is a network call
            retargetHeroPreview(id, dest)
            if not opts.no_redraw then
                local bs = getBookshelf()
                if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
            end

            -- the copy with narration (Both): remembered, so removing the book removes it too
            if res.extra then rememberNarratedCopy(id, res.extra) end
            if res.extra_err then logger.warn(TAG, "narration copy not downloaded:", res.extra_err) end

            -- linked to its BookOrbit book, so it syncs: in the worker too
            local function link(path, file_id)
                O.runWorker(client, function()
                    local util = require("util")
                    local digest = util.partialMD5(path)
                    if not digest then return nil end
                    local body = client:matchCheck({ digest }, { [digest] = { source = "file", book_file_id = file_id } })
                    return type(body) == "table" and { digest = digest, body = body } or nil
                end, function(m)
                    pcall(function()
                        if type(m) ~= "table" then return end
                        local SM = require("bookorbit_state_manager")
                        if SM.applyLibraryVersion then SM.applyLibraryVersion(m.body.libraryVersion) end
                        for _i, x in ipairs(m.body.matches or {}) do
                            if x.hash == m.digest then
                                SM.linkFile(m.digest, x.bookFileId, x.bookId, path)
                                return
                            end
                        end
                    end)
                end, 60)
            end
            UIManager:scheduleIn(0.5, function()
                link(dest, res.file_id)
                if res.extra then link(res.extra, res.extra_file_id) end
            end)

            -- it is not opened by itself: the reader chooses
            if opts.quiet then return end
            local title = tostring(res.title or book.title or "")
            local body
            if mode == "both" then
                -- say clearly what arrived and what didn't
                if res.extra then
                    body = T(_("Downloaded %1:\n• Text\n• With Narration"), title)
                elseif res.no_narration then
                    body = T(_("Downloaded %1:\n• Text\n• Narration: none for this book"), title)
                elseif res.extra_err then
                    body = T(_("Downloaded %1:\n• Text\n• Narration: failed"), title)
                else
                    body = T(_("Downloaded %1:\n• Text"), title)
                end
            elseif res.no_narration then
                body = T(_("Downloaded %1."), title)
                    .. "\n\n" .. _("This book has no narration, so only the regular EPUB was downloaded.")
            else
                body = T(_("Downloaded %1."), title)
            end
            UIManager:show(require("ui/widget/confirmbox"):new{
                text = body .. "\n\n" .. _("Open it now?"),
                ok_text = _("Open"),
                cancel_text = _("Later"),
                ok_callback = function()
                    require("apps/reader/readerui"):showReader(dest)
                end,
            })
        end, mode == "text" and 600 or 1800, progress) -- narration copies are big: 30 minutes
    end

    -- 2.2.17: waits for the network to answer when Wi-Fi had to come on (TK: a download
    -- started offline woke Wi-Fi, then failed)
    O.runWhenOnline(run)
end

-- Bulk Download, after sleep cut a download off: its worker was stopped without
-- reporting back, so the book isn't blocked for 10 minutes when the batch continues.
local function forgetDownloading(id)
    downloading[tonumber(id) or id] = nil
end

-- the book's file on the device, or nil
local function devicePathOf(book)
    local path = book and book.filepath
    if type(path) ~= "string" or path:match("^bookorbit://") then
        path = liveBookPath(book and book.bookorbit_id)
    end
    if type(path) ~= "string" or lfs.attributes(path, "mode") ~= "file" then return nil end
    return path
end

-- Deletes a book's file, its sidecar and its history / collection entries; no
-- questions and no redraw (Remove From Device and Bulk Remove ask first). True when
-- the file is gone.
local function deleteBookFiles(book, path)
    path = path or devicePathOf(book)
    if not path then return false end
    pcall(os.remove, path)
    -- the copy with narration (Book Type › Both), if there is one
    local extra = takeNarratedCopy(book.bookorbit_id)
    if extra and extra ~= path and lfs.attributes(extra, "mode") == "file" then
        pcall(os.remove, extra)
        local esdr = extra:match("^(.*)%.[^.]+$")
        if esdr then
            local dir = esdr .. ".sdr"
            if lfs.attributes(dir, "mode") == "directory" then
                pcall(function()
                    for f in lfs.dir(dir) do
                        if f ~= "." and f ~= ".." then pcall(os.remove, dir .. "/" .. f) end
                    end
                    lfs.rmdir(dir)
                end)
            end
        end
    end
    -- sidecar
    local sdr = path:match("^(.*)%.[^.]+$")
    if sdr then
        local dir = sdr .. ".sdr"
        if lfs.attributes(dir, "mode") == "directory" then
            pcall(function()
                for f in lfs.dir(dir) do
                    if f ~= "." and f ~= ".." then pcall(os.remove, dir .. "/" .. f) end
                end
                lfs.rmdir(dir)
            end)
        end
    end
    -- history / collections best-effort
    pcall(function()
        local ReadHistory = require("readhistory")
        if ReadHistory and ReadHistory.removeItemByPath then
            ReadHistory:removeItemByPath(path)
        end
    end)
    pcall(function()
        local RC = require("readcollection")
        if type(RC) == "table" and type(RC.coll) == "table" then
            for name in pairs(RC.coll) do
                if RC.removeItem then pcall(RC.removeItem, RC, path, name) end
            end
        end
    end)
    forgetLocalDownload(book.bookorbit_id)
    if book.bookorbit_id then retargetHeroPreview(book.bookorbit_id, nil) end
    local gone = lfs.attributes(path, "mode") ~= "file"
    if gone and tonumber(book.bookorbit_id) then
        removed_ids[tonumber(book.bookorbit_id)] = true
        onDeviceIdSetChanged()
        pcall(function()
            local SM = require("bookorbit_state_manager")
            if type(SM.invalidate) == "function" then SM.invalidate() end
        end)
    end
    return gone
end

local function removeFromDevice(book, on_done)
    local path = devicePathOf(book)
    if not path then
        UIManager:show(require("ui/widget/infomessage"):new{ text = _("Not on this device") })
        return
    end
    UIManager:show(require("ui/widget/confirmbox"):new{
        text = T(_("Remove %1 from this device?\n\nIt stays in BookOrbit."), tostring(book.title or path)),
        ok_text = _("Remove"),
        ok_callback = function()
            deleteBookFiles(book, path)
            -- the Book Page (1.3.4) draws itself again first, so the note shows over it
            if on_done then pcall(on_done) end
            UIManager:show(require("ui/widget/infomessage"):new{
                text = _("Removed from device"),
                timeout = 2,
            })
            local bs = getBookshelf()
            if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
        end,
    })
end

-- 1.3.24: Remove Finished Books (Tools > OrbitShelf > Downloads). BookOrbit books on
-- this Kobo that are finished (KOReader's own status, else BookOrbit's Read / Skimmed)
-- and not opened here for N days (KOReader's history; never opened counts as old).
-- Always asks first; the books stay in BookOrbit.
local function finishedOnDevice(days)
    local by_id = {}
    for _k, e in pairs(page_cache) do
        for _i, r in ipairs(type(e) == "table" and type(e.items) == "table" and e.items or {}) do
            local rid = type(r) == "table" and tonumber(r.bookorbit_id)
            if rid and not by_id[rid] then by_id[rid] = r end
        end
    end
    local opened = {}
    local RH = package.loaded["readhistory"]
    if RH and type(RH.hist) == "table" then
        for _i, h in ipairs(RH.hist) do
            if type(h) == "table" and h.file and not opened[h.file] then opened[h.file] = tonumber(h.time) or 0 end
        end
    end
    local cut = os.time() - math.max(0, tonumber(days) or 0) * 86400
    local out = {}
    for id, path in pairs(onDeviceByBookId(false)) do
        local nid = tonumber(id)
        if nid and type(path) == "string" then
            local st, title
            pcall(function()
                local DocSettings = require("docsettings")
                if DocSettings.hasSidecarFile and not DocSettings:hasSidecarFile(path) then return end
                local ds = DocSettings:open(path)
                local summary = ds:readSetting("summary")
                st = type(summary) == "table" and summary.status or nil
                local props = ds:readSetting("doc_props")
                title = type(props) == "table" and props.title or nil
            end)
            local rec = by_id[nid]
            local done
            if st == "complete" then done = true
            elseif st == nil or st == "" or st == "new" then
                local bo = rec and rec.bookorbit_status
                done = bo == "read" or bo == "skimmed"
            end
            if done and (opened[path] or 0) <= cut then
                out[#out + 1] = { id = nid, path = path,
                    title = tostring(rec and (rec.display_title or rec.title) or title or path:match("[^/]+$") or path),
                    rec = rec or { bookorbit_id = nid, filepath = path } }
            end
        end
    end
    table.sort(out, function(a, b) return a.title < b.title end)
    return out
end

local function removeFinishedBooks()
    local days = tonumber(cfg.finished_days) or 30
    local list = finishedOnDevice(days)
    if #list == 0 then
        UIManager:show(require("ui/widget/infomessage"):new{
            text = days > 0 and T(_("No finished books here that you haven't opened in %1 days."), days)
                or _("No finished books on this device."),
        })
        return
    end
    local names = {}
    for i = 1, math.min(8, #list) do names[#names + 1] = "• " .. list[i].title end
    if #list > 8 then names[#names + 1] = T(_("…and %1 more"), #list - 8) end
    UIManager:show(require("ui/widget/confirmbox"):new{
        text = T(_("Remove %1 finished books from this device?\n\n%2\n\nThey stay in BookOrbit."), #list, table.concat(names, "\n")),
        ok_text = _("Remove"),
        ok_callback = function()
            local n = 0
            for _i, b in ipairs(list) do
                if deleteBookFiles(b.rec, b.path) ~= false then n = n + 1 end
            end
            UIManager:show(require("ui/widget/infomessage"):new{
                text = T(_("Removed %1 books from this device."), n), timeout = 3 })
            local bs = getBookshelf()
            if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
        end,
    })
end

-- BookOrbit book id for a file on the device, or nil when it is not one of theirs
local function bookIdForPath(file)
    if type(file) ~= "string" or file == "" then return nil end
    for id, fp in pairs(onDeviceByBookId(false)) do
        if fp == file then return tonumber(id) or id end
    end
    local mine = G_reader_settings and G_reader_settings:readSetting("simpleui_sidepanel_bo_local")
    if type(mine) == "table" then
        for id, fp in pairs(mine) do
            if fp == file then return tonumber(id) or id end
        end
    end
    return nil
end

-- Remove From Device in the long-press menu of a BookOrbit book that is on the device.
-- Bookshelf shows buttons registered here in its own book menu; the file browser's
-- long-press menu shows them too.
local FILE_DIALOG_ID = "orbitshelf_remove_from_device"
-- close the book menu a button was tapped in (the top window that has a rebuildTab),
-- like Bookshelf's own Delete does
local function closeBookMenu()
    pcall(function()
        local stack = UIManager._window_stack or {}
        for i = #stack, 1, -1 do
            local w = stack[i].widget
            if type(w) == "table" and type(w.rebuildTab) == "function" then
                UIManager:close(w)
                break
            end
        end
    end)
    -- 2.0.0: the file browser's own long-press menu too
    pcall(function()
        local FM = package.loaded["apps/filemanager/filemanager"]
        local fm = type(FM) == "table" and FM.instance
        if type(fm) == "table" and fm.file_dialog then
            UIManager:close(fm.file_dialog)
            fm.file_dialog = nil
        end
    end)
end

local function registerFileDialogButton()
    local okFM, FileManager = pcall(require, "apps/filemanager/filemanager")
    if not (okFM and type(FileManager) == "table" and type(FileManager.addFileDialogButtons) == "function") then
        return false
    end
    FileManager.addFileDialogButtons(FileManager, FILE_DIALOG_ID, function(file, is_file, book_props)
        -- 2.2.6 (TK): with the Book Page, Remove From Device sits in its row (below)
        if not is_file or O.BookPage or not O.boActive() then return nil end
        local id = bookIdForPath(file)
        if not id then return nil end
        local title = type(book_props) == "table" and book_props.title or nil
        local rec = { bookorbit_id = id, filepath = file,
            title = title or (file:match("([^/]+)%.[^./]+$") or file:match("([^/]+)$") or file) }
        -- 2.2.4 (TK): sui_icon: SimpleUI's book menu draws an icon for each row (KOReader's
        -- own menu ignores it); without one, ours had none beside the others
        return {{
            text = _("Remove From Device"),
            sui_icon = "remove",
            callback = function()
                closeBookMenu()
                removeFromDevice(rec)
            end,
        }}
    end)
    -- 2.0.0: Book Page, for a BookOrbit book on the device too (holding one opens
    -- Bookshelf's own book menu). Its own registration, so the cards already there
    -- keep their places in an arranged book menu.
    FileManager.addFileDialogButtons(FileManager, "orbitshelf_book_page", function(file, is_file, book_props)
        if not (is_file and O.BookPage) then return nil end
        local id = O.boActive() and bookIdForPath(file) or nil
        local title = type(book_props) == "table" and book_props.title or nil
        -- 2.2.7 (TK): every book on the device has a Book Page (BookOrbit's or not). A book
        -- that isn't BookOrbit's: Book Page and Reading Stats as the row of two
        if not id then
            if not (O.HomeScreens and O.HomeScreens.isBook(file)) then return nil end
            return {
                {
                    text = _("Book Page"),
                    sui_icon = "book_open",
                    orbitshelf_bp = true, -- Book Page At The Top finds its row by this
                    callback = function()
                        closeBookMenu()
                        UIManager:nextTick(function() O.HomeScreens.openPage(file) end)
                    end,
                },
                {
                    text = _("Reading Stats"),
                    sui_icon = "chart",
                    callback = function()
                        closeBookMenu()
                        UIManager:nextTick(function()
                            if O.HomeScreens.openPage(file) and O.BookPage.openStats then O.BookPage.openStats("stats") end
                        end)
                    end,
                },
            }
        end
        local rec = { bookorbit_id = id, filepath = file,
            title = title or (file:match("([^/]+)%.[^./]+$") or file:match("([^/]+)$") or file) }
        -- 2.2.6 (TK): Book Page and Remove From Device as one row of two: SimpleUI puts rows
        -- of two in its grid, on the book menu's first page (one-button rows go to its list)
        return {
            {
                text = _("Book Page"),
                sui_icon = "book_open",
                orbitshelf_bp = true,
                callback = function()
                    closeBookMenu()
                    UIManager:nextTick(function() O.BookPage.show(rec) end)
                end,
            },
            {
                text = _("Remove From Device"),
                sui_icon = "remove",
                callback = function()
                    closeBookMenu()
                    removeFromDevice(rec)
                end,
            },
        }
    end)
    -- a second row: Bulk Remove… / Reading Status… (always there since 1.3.8)
    FileManager.addFileDialogButtons(FileManager, FILE_DIALOG_ID .. "_more", function(file, is_file, book_props)
        if not is_file or not O.boActive() then return nil end
        local id = bookIdForPath(file)
        if not id then return nil end
        local title = type(book_props) == "table" and book_props.title or nil
        local rec = { bookorbit_id = id, filepath = file,
            title = title or (file:match("([^/]+)%.[^./]+$") or file:match("([^/]+)$") or file) }
        local row = {}
        local bulk = O.Bulk and O.Bulk.removeRow(rec, nil, closeBookMenu)
        if bulk then bulk.sui_icon = bulk.sui_icon or "select" row[#row + 1] = bulk end
        local status = O.readStatusRow and O.readStatusRow(rec, closeBookMenu)
        if status then status.sui_icon = status.sui_icon or "check" row[#row + 1] = status end
        return #row > 0 and row or nil
    end)
    return true
end

local function openInBookOrbit(book)
    -- 2.2.7 (TK): Use BookOrbit off: anything that would open BookOrbit opens the Book Page
    if not O.boActive() then
        local path = type(book) == "table" and (book.filepath or (book.bookorbit_id and O.liveBookPath and O.liveBookPath(book.bookorbit_id)))
        if path and O.HomeScreens then return O.HomeScreens.openPage(path) end
        return false
    end
    local id = book and book.bookorbit_id
    if not id then return false end
    local plugin
    pcall(function()
        local FM = package.loaded["apps/filemanager/filemanager"]
        local fm = type(FM) == "table" and FM.instance
        if type(fm) == "table" then
            plugin = fm.bookorbit or fm._bookorbit_plugin
        end
    end)
    if not plugin then
        -- discover via package
        local ok, main = pcall(require, "bookorbit")
        if ok and type(main) == "table" then plugin = main end
    end
    -- Try common open paths (same as Side Panel)
    local function tryOpenDetail(p)
        if type(p) ~= "table" then return false end
        if not p.catalog_browser then
            if type(p.openBookOrbit) == "function" then pcall(p.openBookOrbit, p) end
            if not p.catalog_browser and type(p.browseCatalog) == "function" then
                pcall(p.browseCatalog, p, false)
            end
            if not p.catalog_browser and type(p.openCatalogBrowser) == "function" then
                pcall(p.openCatalogBrowser, p)
            end
        end
        local catalog = p.catalog_browser
        if type(catalog) == "table" and type(catalog.loadBookDetail) == "function" then
            return pcall(catalog.loadBookDetail, catalog, id)
        end
        return false
    end
    if tryOpenDetail(plugin) then return true end
    -- Dispatcher / global
    local okD, Dispatcher = pcall(require, "dispatcher")
    if okD and Dispatcher and Dispatcher.execute then
        pcall(Dispatcher.execute, { "BookOrbit" })
    end
    return false
end

-- ---- Book Description popup ---------------------------------------------------------
-- A compact window sized to the description (bigger or smaller as needed, scrolls only
-- when it's longer than about 70% of the screen). Closes on the X or a tap outside it.
local desc_memo = {} -- book id -> description, for this session (not saved)

local function plainText(s)
    s = tostring(s or "")
    s = s:gsub("\r", ""):gsub("<[Bb][Rr]%s*/?>", "\n"):gsub("</[Pp]>", "\n\n"):gsub("<[^>]+>", "")
    s = s:gsub("&nbsp;", " "):gsub("&quot;", '"'):gsub("&#0*39;", "'"):gsub("&apos;", "'")
        :gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&#(%d+);", function(n)
            n = tonumber(n)
            return n and n < 128 and string.char(n) or ""
        end):gsub("&amp;", "&")
    s = s:gsub("[ \t]+\n", "\n"):gsub("\n\n\n+", "\n\n"):gsub("^%s+", ""):gsub("%s+$", "")
    return s
end

local function popupDescription(book, text)
    local Device = require("device")
    local Screen = Device.screen
    local Blitbuffer = require("ffi/blitbuffer")
    local Font = require("ui/font")
    local Geom = require("ui/geometry")
    local GestureRange = require("ui/gesturerange")
    local InputContainer = require("ui/widget/container/inputcontainer")
    local FrameContainer = require("ui/widget/container/framecontainer")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local VerticalSpan = require("ui/widget/verticalspan")
    local TextWidget = require("ui/widget/textwidget")
    local TextBoxWidget = require("ui/widget/textboxwidget")
    local ScrollTextWidget = require("ui/widget/scrolltextwidget")
    local Button = require("ui/widget/button")
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local pad = Screen:scaleBySize(12)
    local face = Font:getFace("cfont", 18)
    -- width: as wide as the text needs, up to 86% of the screen
    local max_w = math.floor(sw * 0.86)
    local probe = TextWidget:new{ text = text:gsub("\n", " "), face = face }
    local natural = probe:getSize().w
    probe:free()
    local inner_w = math.max(math.floor(sw * 0.5), math.min(max_w - 2 * pad, natural))
    local close
    local xbtn = Button:new{
        text = "\u{2715}",
        bordersize = 0,
        padding = Screen:scaleBySize(4),
        callback = function() if close then close() end end,
    }
    local title = TextWidget:new{
        text = tostring(book.display_title or book.title or _("Book")),
        face = Font:getFace("cfont", 18),
        bold = true,
        max_width = inner_w - xbtn:getSize().w - Screen:scaleBySize(8),
    }
    local head = HorizontalGroup:new{ align = "center", title,
        require("ui/widget/horizontalspan"):new{ width = inner_w - title:getSize().w - xbtn:getSize().w }, xbtn }
    local body = TextBoxWidget:new{ text = text, face = face, width = inner_w }
    local text_h = body:getSize().h
    local max_h = math.floor(sh * 0.7) - head:getSize().h - 3 * pad
    if text_h > max_h then
        body:free()
        body = ScrollTextWidget:new{ text = text, face = face, width = inner_w, height = max_h }
    end
    local frame = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = Screen:scaleBySize(2),
        radius = Screen:scaleBySize(10),
        padding = pad,
        VerticalGroup:new{ align = "left", head, VerticalSpan:new{ width = Screen:scaleBySize(6) }, body },
    }
    -- 2.1.24 (TK): Look › Popup Style reaches this popup too. Rainbow: the edge in the
    -- 8 colours and the colour line under the title, like the other popups. Standard: as before.
    local Sh = O.Sheet
    local SP = Sh and Sh.palette and Sh.palette() or nil
    local rainbow = SP and Sh.rainbow and Sh.rainbow(SP) or false
    local shown = frame
    if rainbow then
        local Widget = require("ui/widget/widget")
        local Edge = Widget:extend{}
        function Edge.getSize(_s) return frame:getSize() end
        function Edge:paintTo(bb, x, y)
            frame:paintTo(bb, x, y)
            local sz = frame:getSize()
            local t = Screen:scaleBySize(2) -- 2.1.30 (TK): thinner, sleeker
            Sh.edge(bb, x, y, sz.w, sz.h, t, Screen:scaleBySize(10), SP)
            -- the colour line under the title
            local n = #Sh.CYCLE
            local lx, lw = x + pad + Screen:scaleBySize(2), inner_w
            local ly = y + Screen:scaleBySize(2) + pad + head:getSize().h + Screen:scaleBySize(1)
            local seg = math.floor(lw / n)
            for i, name in ipairs(Sh.CYCLE) do
                local sx = lx + (i - 1) * seg
                local k = Sh.cycleHue and Sh.cycleHue(SP, name) or SP.hue(name)
                local ww = i == n and (lx + lw - sx) or seg
                if k.rgb and bb.paintRectRGB32 then bb:paintRectRGB32(sx, ly, ww, Screen:scaleBySize(3), k.v)
                else bb:paintRect(sx, ly, ww, Screen:scaleBySize(3), k.v) end
            end
            self.dimen = frame.dimen
        end
        -- taps and scrolling still reach ✕ and the text inside
        function Edge.handleEvent(_s, ev) return frame:handleEvent(ev) end
        shown = Edge:new{}
    end
    local popup = InputContainer:new{
        dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh },
        CenterContainer:new{ dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }, shown },
    }
    -- ScrollTextWidget refreshes through its dialog when it scrolls (1.2.0-1.2.2 left
    -- this empty, so scrolling a long description crashed KOReader)
    body.dialog = popup
    if Device:isTouchDevice() then
        popup.ges_events = {
            TapClose = { GestureRange:new{ ges = "tap", range = popup.dimen } },
        }
    end
    popup.key_events = { Close = { { Device.input and Device.input.group and Device.input.group.Back or "Back" } } }
    close = function()
        UIManager:close(popup)
        UIManager:setDirty(nil, function() return "ui", frame.dimen end)
    end
    function popup:onTapClose(_arg, ges)
        -- a tap inside the box does nothing (the X closes); outside closes
        if ges and ges.pos and frame.dimen and frame.dimen:contains(ges.pos) then return true end
        close()
        return true
    end
    function popup:onClose() close() return true end
    UIManager:show(popup)
    if O.cfg.flash_description then O.flashPopup(popup) end
    UIManager:setDirty(popup, function() return "ui", frame.dimen, rainbow or nil end)
end

-- Saved description first (Offline Library, or looked up earlier this session);
-- otherwise one lookup in the background (the screen keeps working).
local function showDescription(book)
    local id = O.boActive() and book and (book.bookorbit_id or (book.filepath and bookIdForPath(book.filepath))) or nil
    local have = book and type(book.description) == "string" and book.description ~= "" and book.description
        or (id and desc_memo[tostring(id)])
    if have then
        popupDescription(book, plainText(have))
        return
    end
    if not id then
        O.Genres.note(_("No description for this book."))
        return
    end
    if not isWifiOn() then
        O.Genres.note(_("No description saved: Wi-Fi is off"))
        return
    end
    local client = boApiClient()
    if not client or type(O.runWorker) ~= "function" then return end
    O.runWorker(client, function()
        local d = client:catalogBook(id)
        return type(d) == "table" and { d = d.description } or nil
    end, function(res)
        local text = type(res) == "table" and type(res.d) == "string" and res.d or nil
        if not text or text == "" then
            O.Genres.note(_("No description in BookOrbit"))
            return
        end
        desc_memo[tostring(id)] = text
        popupDescription(book, plainText(text))
    end, 30)
end

-- ---- Add To Collection (with BookOrbit Tweaks) ------------------------------------
-- BookOrbit's KOReader sign-in can't change collections; the website sign-in can.
-- With BookOrbit Tweaks (2.15.8 on) its picker opens; without it, OrbitShelf's own
-- copy (orbitshelf_collections.lua, same messages and the same saved login).
-- Only with the Add To Collection setting on (off by default).

local function collectionsApi()
    local C = package.loaded["bookorbit_tweaks_collections"]
    if type(C) == "table" and type(C.show) == "function" then return C end
    C = O.Collections
    return type(C) == "table" and type(C.show) == "function" and C or nil
end

local function collectionBookId(book)
    if type(book) ~= "table" or book.is_folder then return nil end
    return tonumber(book.bookorbit_id) or tonumber(bookIdForPath(book.filepath))
end

local function canAddToCollection(book)
    return collectionsApi() ~= nil and collectionBookId(book) ~= nil and bookOrbitSignedIn()
end

local function addToCollection(book)
    local C, id, client = collectionsApi(), collectionBookId(book), O.boApiClient()
    if not (C and id) then return end
    if not client then
        UIManager:show(require("ui/widget/infomessage"):new{ text = _("Couldn't open your BookOrbit collections.") })
        return
    end
    local ok, err = pcall(C.show, client, id, book.display_title or book.title)
    if not ok then
        O.problem("collections", "Add To Collection failed:", err)
        UIManager:show(require("ui/widget/infomessage"):new{ text = _("Couldn't open your BookOrbit collections.") })
    end
end

-- A tap or a long-press on a book that is not on the device: say so and offer
-- Download. Nothing downloads or opens until a button is pressed.
local function showNotOnDevice(book, ctx)
    -- 2.1.12: the sectioned sheet
    if O.bookSheet and O.bookSheet(book, { ctx = ctx, widget = ctx and ctx.widget, flash = O.cfg.flash_download_menu }) then return end
    local ButtonDialog = require("ui/widget/buttondialog")
    local lines = { tostring(book.display_title or book.title or "") }
    local who = book.author
    if type(who) ~= "string" or who == "" then who = type(book.authors) == "table" and book.authors[1] or "" end
    if type(who) == "string" and who ~= "" then lines[#lines + 1] = who end
    if type(book.series) == "string" and book.series ~= "" then
        local n = tonumber(book.series_index)
        lines[#lines + 1] = n and T(_("%1 #%2"), book.series, tostring(n)) or book.series
    end
    lines[#lines + 1] = _("Not On Device")
    local dialog
    -- 1.3.1: Wi-Fi off, the book goes into the Queue (Download Now still offers Wi-Fi)
    local Q = O.Queue
    local queued = Q and Q.has(book)
    local buttons = {}
    if queued then
        lines[#lines] = _("Not On Device · Queued")
        buttons[#buttons + 1] = {{ text = _("Remove From Queue"), callback = function()
            UIManager:close(dialog)
            Q.removeDownload(tonumber(book.bookorbit_id))
        end }}
        buttons[#buttons + 1] = {{ text = _("Move To Top Of Queue"), callback = function()
            UIManager:close(dialog)
            Q.moveToTop(tonumber(book.bookorbit_id))
        end }}
    elseif Q and not isWifiOn() then
        buttons[#buttons + 1] = {{ text = _("Add To Queue"), callback = function()
            UIManager:close(dialog)
            Q.addDownload(book)
        end }}
    end
    buttons[#buttons + 1] = {{ text = (Q and not isWifiOn()) and _("Download Now") or _("Download"), callback = function()
        UIManager:close(dialog)
        downloadBookOrbitBook(book)
    end }}
    for _i, row in ipairs({
        {{ text = _("Open In BookOrbit"), callback = function()
            UIManager:close(dialog)
            openInBookOrbit(book)
        end }},
        {{ text = _("Book Description"), callback = function()
            UIManager:close(dialog)
            showDescription(book)
        end }},
        -- 1.3.3: everything about the book on one page
        O.BookPage and {{ text = _("Book Page"), callback = function()
            UIManager:close(dialog)
            O.BookPage.show(book, ctx)
        end }} or nil,
    }) do buttons[#buttons + 1] = row end
    -- 1.3.8: Add To Collection, Reading Status… and Bulk Download… are always there,
    -- under one More… row (one row, not three)
    local more = O.moreRow and O.moreRow(book, ctx and ctx.widget, function() UIManager:close(dialog) end)
    if more then buttons[#buttons + 1] = { more } end
    buttons[#buttons + 1] = {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }}
    dialog = ButtonDialog:new{ title = table.concat(lines, "\n"), buttons = buttons }
    UIManager:show(dialog)
    if O.cfg.flash_download_menu then O.flashPopup(dialog) end
end


-- shared with the other files
O.BoCovers = BoCovers
O.addToCollection = addToCollection
O.canAddToCollection = canAddToCollection
O.Offline = Offline
O.boApiClient = boApiClient
O.bookIdForPath = bookIdForPath
O.onDeviceByBookId = onDeviceByBookId -- 2.1.29: Your Year / All Time find books marked finished
O.bookOrbitInstalled = bookOrbitInstalled
O.bookOrbitSignedIn = bookOrbitSignedIn
O.clearPageCache = clearPageCache
O.coverPathFor = coverPathFor
O.downloadBookOrbitBook = downloadBookOrbitBook
O.showDescription = showDescription
O.fetchBoPage = fetchBoPage
O.getBookshelf = getBookshelf
O.isWifiOn = isWifiOn
O.liveBookPath = liveBookPath
O.openInBookOrbit = openInBookOrbit
O.page_cache = page_cache
O.flushPageCache = flushPageCache
O.forgetDownloading = forgetDownloading
O.deleteBookFiles = deleteBookFiles
O.onDeviceIdSet = onDeviceIdSet
O.recordFromBo = recordFromBo

-- Reading Status… saved a status: every saved copy of that book takes it now, so
-- its cover changes without waiting for the next refresh. status false (2.0.1, Don't
-- Send for a book that had none): the status comes off again
function O.noteReadStatus(id, status)
    id = tonumber(id)
    if not id or (type(status) ~= "string" and status ~= false) then return end
    status = status or nil
    local changed = false
    local title
    for _k, entry in pairs(page_cache) do
        for _i, r in ipairs(type(entry) == "table" and type(entry.items) == "table" and entry.items or {}) do
            if type(r) == "table" and tonumber(r.bookorbit_id) == id and r.bookorbit_status ~= status then
                r.bookorbit_status = status
                title = title or r.title
                applyReadState(r)
                changed = true
                entry.rev = (entry.rev or 0) + 1 -- 2.2.17: this list is written again
            end
        end
    end
    if O.BookPage then pcall(O.BookPage.changed, id) end
    -- 2.2.17: noted in the book's history (by title, like the rest)
    if title and O.History then pcall(O.History.bookOrbitStatus, title, status) end
    if not changed then return end
    savePageCache()
    local bs = getBookshelf()
    if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
end
O.registerFileDialogButton = registerFileDialogButton
O.removeFromDevice = removeFromDevice
O.removeFinishedBooks = removeFinishedBooks
O.savePageCache = savePageCache
O.showNotOnDevice = showNotOnDevice
return O
