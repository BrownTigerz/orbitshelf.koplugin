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
    -- test 49: BookOrbit's next version can send custom headers, only to the server they
    -- were set for
    local headers = s.custom_headers
    if headers and s.custom_headers_server_url and type(BookOrbitApi.sameServer) == "function"
            and not BookOrbitApi.sameServer(s.custom_headers_server_url, s.server_url) then
        headers = nil
    end
    return BookOrbitApi.new({
        custom_headers = headers,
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

-- test53 (Device tab showed 2, History all): on-device truth is the merge of
-- BookOrbit's state map, the Side Panel's own downloads, narrated copies, and
-- saved-list filepaths that still exist. The saved scan is cached and dropped
-- by onDeviceIdSetChanged (download / remove / Library switch / list replace).
local removed_ids = {}
local LB = { cache = {} } -- id-set/path caches + link batch (200-local limit)
-- test55: a link write must not throw the path->id answers away (the History
-- walk re-walked the whole catalog per file that way); only a download /
-- removal / Library switch / list replace (the default) clears them.
local function onDeviceIdSetChanged(keep_path_cache)
    LB.id_cache, O._saved_path_cache = nil, nil
    if not keep_path_cache then LB.cache = {} end
end
O.onDeviceIdSetChanged = onDeviceIdSetChanged
-- test54 (TK: Silent Patient downloaded using BookOrbit, link lost): download
-- links persist in OrbitShelf's own kept map. Any link seen once (BookOrbit
-- state map, OrbitShelf/SidePanel download, unique title/author resolve) is
-- written here, so a later state-map drop cannot unlink the book again.
-- test55: writes batch. Inside a batch both maps change in memory only and
-- are saved once at the end (a History walk linking many books wrote the
-- whole manifest + sidepanel map per book before).
-- LB.batch: { depth, dirty, side } while batching
function LB.side()
    if LB.batch then
        if not LB.batch.side then
            local mine = G_reader_settings
                and G_reader_settings:readSetting("simpleui_sidepanel_bo_local")
            LB.batch.side = type(mine) == "table" and mine or {}
        end
        return LB.batch.side
    end
    local mine = G_reader_settings
        and G_reader_settings:readSetting("simpleui_sidepanel_bo_local")
    return type(mine) == "table" and mine or {}
end
function LB.save()
    if O.kept then O.kept:saveSetting("orbitshelf_bo_download_links", O.downloadLinks()) end
    if G_reader_settings then
        G_reader_settings:saveSetting("simpleui_sidepanel_bo_local", LB.side())
    end
end
function LB.begin()
    if LB.batch then LB.batch.depth = LB.batch.depth + 1
    else LB.batch = { depth = 1, dirty = false } end
end
function LB.finish()
    if not LB.batch then return end
    LB.batch.depth = LB.batch.depth - 1
    if LB.batch.depth > 0 then return end
    local dirty = LB.batch.dirty
    if dirty then LB.save() end -- LB.side() still reads the batch copy
    LB.batch = nil
    if dirty then onDeviceIdSetChanged(true) end -- path answers survive
end
function O.downloadLinks()
    if O._download_links then return O._download_links end
    local m = O.kept and O.kept:readSetting("orbitshelf_bo_download_links")
    O._download_links = type(m) == "table" and m or {}
    return O._download_links
end
function O.rememberDownloadLink(book_id, path, src)
    local id = tonumber(book_id)
    if not id or type(path) ~= "string" or path == "" or path:match("^bookorbit://")
            or lfs.attributes(path, "mode") ~= "file" then return false end
    if removed_ids[id] then return false end
    local m = O.downloadLinks()
    local side = LB.side()
    local is_new = m[tostring(id)] ~= path or side[tostring(id)] ~= path
    if is_new then
        m[tostring(id)] = path
        side[tostring(id)] = path
        if LB.batch then
            LB.batch.dirty = true
        else
            if O.kept then O.kept:saveSetting("orbitshelf_bo_download_links", m) end
            if G_reader_settings then
                G_reader_settings:saveSetting("simpleui_sidepanel_bo_local", side)
            end
            onDeviceIdSetChanged(true)
        end
        if cfg.diagnostics then
            logger.info(TAG, string.format(
                "diag: download link persisted: book %d via %s", id, tostring(src or "?")))
        end
    end
    return true
end
-- test55: forget clears BOTH maps (kept manifest + sidepanel), not just the
-- manifest, plus this book's path answers; other path answers stay valid.
function O.forgetDownloadLink(book_id)
    local id = tonumber(book_id)
    if not id then return end
    local m, side = O.downloadLinks(), LB.side()
    local changed = m[tostring(id)] ~= nil or side[tostring(id)] ~= nil
    m[tostring(id)], side[tostring(id)] = nil, nil
    for path, pid in pairs(LB.cache) do
        if pid == id then LB.cache[path] = nil end
    end
    if not changed then return end
    if LB.batch then
        LB.batch.dirty = true
    else
        if O.kept then O.kept:saveSetting("orbitshelf_bo_download_links", m) end
        if G_reader_settings then
            G_reader_settings:saveSetting("simpleui_sidepanel_bo_local", side)
        end
        onDeviceIdSetChanged(true)
    end
end
function O._savedPathMap() -- not a local: 200-local limit
    if O._saved_path_cache then return O._saved_path_cache end
    local pc = O.page_cache
    if type(pc) ~= "table" then return {} end -- not loaded yet: never cache empty
    local map, n = {}, 0
    for _k, e in pairs(pc) do
        if type(e) == "table" and type(e.items) == "table" then
            for i = 1, #e.items do
                local r = e.items[i]
                local id = type(r) == "table" and tonumber(r.bookorbit_id)
                local fp = type(r) == "table" and r.filepath
                if id and type(fp) == "string" and fp ~= ""
                        and not fp:match("^bookorbit://") and not map[id]
                        and lfs.attributes(fp, "mode") == "file" then
                    map[id] = fp
                    n = n + 1
                end
            end
        end
    end
    O._saved_path_cache = map
    return map
end
local function liveBookPath(book_id)
    if book_id == nil then return nil end
    if removed_ids[tonumber(book_id) or -1] then return nil end
    local on_device = onDeviceByBookId(false)
    local fp = on_device[book_id] or on_device[tostring(book_id)] or on_device[tonumber(book_id)]
    if type(fp) == "string" and fp ~= "" and lfs.attributes(fp, "mode") == "file" then
        O.rememberDownloadLink(book_id, fp, "state map")
        return fp
    end
    local own = LB.side()[tostring(book_id)]
    if type(own) == "string" and lfs.attributes(own, "mode") == "file" then
        O.rememberDownloadLink(book_id, own, "sidepanel")
        return own
    end
    local man = O.downloadLinks()[tostring(tonumber(book_id) or book_id)]
    if type(man) == "string" and lfs.attributes(man, "mode") == "file" then return man end
    local saved = O._savedPathMap()[tonumber(book_id) or -1]
    if saved and lfs.attributes(saved, "mode") == "file" then return saved end
    return nil
end

-- test55 History resolver, batched: resolve many paths in ONE catalog pass.
-- Exact maps first (state / sidepanel / manifest / in-memory saved filepath),
-- then title/author against a wanted-titles index built in a single
-- Lists.lines walk: O(library + history), memory O(history + matches).
-- Author rules (strict, no silent wrong link): a normalized author must be
-- present on the file AND match a catalog author exactly (no substring, no
-- authorless match). Tier 1 is the exact normalized title; only when tier 1
-- finds ZERO candidates does tier 2 strip the subtitle ("No Exit: A Novel"
-- vs "No Exit") on BOTH sides, still strict author, still unique-only.
-- Ambiguous (2+) never links. All links found persist in one batched write
-- and path cache (hits and misses) survives that write.
function LB.norm(s)
    s = tostring(s or ""):lower():gsub("[^%w]+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    return (s:gsub("^the ", ""):gsub("^a ", ""):gsub("^an ", ""))
end
function LB.resolve(paths)
    local out, todo = {}, {}
    -- reverse exact maps, built once for the whole batch
    local by_path = {}
    local function indexMap(map, src)
        for id, fp in pairs(type(map) == "table" and map or {}) do
            local nid = tonumber(id)
            if nid and type(fp) == "string" and fp ~= "" and not by_path[fp] then
                by_path[fp] = { id = nid, src = src }
            end
        end
    end
    indexMap(onDeviceByBookId(false), "state map")
    indexMap(LB.side(), "sidepanel")
    indexMap(O.downloadLinks(), "manifest")
    LB.begin()
    for _i, file in ipairs(paths) do
        if type(file) == "string" and file ~= "" and out[file] == nil
                and not todo[file] then
            local cached = LB.cache[file]
            if cached ~= nil then
                if cached then out[file] = cached end
            elseif by_path[file] and not removed_ids[by_path[file].id] then
                local hit = by_path[file]
                if hit.src ~= "manifest" then
                    O.rememberDownloadLink(hit.id, file, hit.src)
                end
                LB.cache[file] = hit.id
                out[file] = hit.id
            elseif lfs.attributes(file, "mode") == "file" then
                todo[file] = true
            else
                LB.cache[file] = false
            end
        end
    end
    -- exact saved filepath from lists already in memory (disk pieces drop
    -- filepath on write, so a piece walk for it was nearly always empty)
    if next(todo) ~= nil and type(O.page_cache) == "table" then
        for _k, e in pairs(O.page_cache) do
            if next(todo) == nil then break end
            if type(e) == "table" and type(e.items) == "table" then
                for i = 1, #e.items do
                    local r = e.items[i]
                    local fp = type(r) == "table" and r.filepath
                    local id = type(r) == "table" and tonumber(r.bookorbit_id)
                    if fp and todo[fp] and id and not removed_ids[id] then
                        todo[fp] = nil
                        O.rememberDownloadLink(id, fp, "saved filepath")
                        LB.cache[fp] = id
                        out[fp] = id
                    end
                end
            end
        end
    end
    if next(todo) ~= nil and O.Lists and O.Lists.lines then
        local function stripSub(raw)
            local t = tostring(raw or "")
            t = t:match("^(.-)%s*:") or t:match("^(.-)%s+%-%s")
                or t:match("^(.-)%s+–%s") or t:match("^(.-)%s+—%s") or t
            return LB.norm(t)
        end
        local want, wanted = {}, {}
        for file in pairs(todo) do
            local title, author
            pcall(function()
                local DocSettings = require("docsettings")
                if DocSettings.hasSidecarFile and not DocSettings:hasSidecarFile(file) then return end
                local ds = DocSettings:open(file)
                local props = ds and ds:readSetting("doc_props")
                if type(props) == "table" then
                    title = type(props.title) == "string" and props.title or nil
                    author = type(props.authors) == "string" and props.authors
                        or type(props.author) == "string" and props.author or nil
                end
            end)
            if not title or title == "" then
                title = (file:match("([^/]+)%.[^./]+$") or ""):gsub("[_%-]+", " ")
            end
            local w = { title = title, author = author,
                t = LB.norm(title), a = LB.norm(author) }
            w.st = stripSub(title)
            want[file] = w
            if w.t ~= "" and w.a ~= "" then
                wanted[w.t], wanted[w.st] = true, true
            end
        end
        -- one catalog walk; only wanted titles are kept
        local cands = {} -- norm title (exact or stripped) -> candidate list
        if next(wanted) ~= nil then
            pcall(O.Lists.lines, function(b)
                if not b.id or removed_ids[tonumber(b.id) or -1] then return end
                local nt, st = LB.norm(b.title), stripSub(b.title)
                if not (wanted[nt] or wanted[st]) then return end
                local authors = {}
                local list = type(b.authors) == "table" and b.authors or { b.authors }
                for _j, a in ipairs(list) do
                    local na = LB.norm(a)
                    if na ~= "" then authors[na] = true end
                end
                local c = { id = tonumber(b.id), t = nt, st = st, authors = authors }
                if wanted[nt] then
                    cands[nt] = cands[nt] or {}
                    table.insert(cands[nt], c)
                end
                if st ~= nt and wanted[st] then
                    cands[st] = cands[st] or {}
                    table.insert(cands[st], c)
                end
            end)
        end
        for file, w in pairs(want) do
            local found, cand_n, tier = nil, 0, 1
            if w.t ~= "" and w.a ~= "" then
                local seen = {}
                for _j, c in ipairs(cands[w.t] or {}) do
                    if c.t == w.t and c.authors[w.a] and not seen[c.id] then
                        seen[c.id] = true
                        cand_n, found = cand_n + 1, c.id
                    end
                end
                if cand_n == 0 then -- tier 2 only on a tier-1 shutout
                    tier, seen = 2, {}
                    for _j, c in ipairs(cands[w.st] or {}) do
                        if c.st == w.st and c.authors[w.a] and not seen[c.id] then
                            seen[c.id] = true
                            cand_n, found = cand_n + 1, c.id
                        end
                    end
                end
            end
            if cand_n == 1 and found then
                if cfg.diagnostics then
                    logger.info(TAG, string.format(
                        "diag: book link resolved by unique title/author candidate (tier %d): book %d (%s)",
                        tier, found, tostring(w.title)))
                end
                O.rememberDownloadLink(found, file, "title/author candidate")
                LB.cache[file] = found
                out[file] = found
            else
                if cfg.diagnostics then
                    logger.info(TAG, string.format(
                        "diag: book link miss: %s title=%q author=%q candidates=%d%s",
                        file, tostring(w.title), tostring(w.author or ""), cand_n,
                        cand_n > 1 and " (ambiguous, not linked)"
                            or (w.a == "" and " (no author, not linked)" or "")))
                end
                LB.cache[file] = false
            end
        end
    end -- no Lists yet (load order): leave uncached, asked again later
    LB.finish() -- one manifest + sidepanel write for the whole batch
    return out
end
O._LB = { resolve = LB.resolve } -- test55: exposed for env/device diag

local function onDeviceIdSet()
    local now = os.time()
    if LB.id_cache and LB.id_at and now >= LB.id_at and now - LB.id_at < 2 then
        return LB.id_cache
    end
    local set = {}
    local counts = { state = 0, sidepanel = 0, saved = 0, narrated = 0, stale = 0,
        manifest = 0, history = 0 }
    local function add(id, fp, source)
        local n = tonumber(id)
        if not n or removed_ids[n] then return end
        if type(fp) ~= "string" or fp == "" or fp:match("^bookorbit://")
                or lfs.attributes(fp, "mode") ~= "file" then
            counts.stale = counts.stale + 1
            return
        end
        if not set[n] then counts[source] = counts[source] + 1 end
        set[n] = true
    end
    LB.begin() -- state + history links persist in one write, below
    for id, fp in pairs(onDeviceByBookId(false)) do
        add(id, fp, "state")
        if set[tonumber(id) or -1] then O.rememberDownloadLink(id, fp, "state map") end
    end
    for id, fp in pairs(O.downloadLinks()) do add(id, fp, "manifest") end
    for id, fp in pairs(LB.side()) do add(id, fp, "sidepanel") end
    for id, fp in pairs(O._savedPathMap()) do add(id, fp, "saved") end
    local narrated = O.kept and O.kept:readSetting("orbitshelf_narrated_copies")
    if type(narrated) == "table" then
        for id, fp in pairs(narrated) do add(id, fp, "narrated") end
    end
    -- test54/55: History files resolved in one batched catalog pass (unique
    -- exact title/author, subtitle tier only on a shutout; see above).
    -- Cached answers make repeat walks catalog-free.
    if not O._resolving_history then
        local RH = package.loaded["readhistory"]
        if RH and type(RH.hist) == "table" then
            O._resolving_history = true
            local paths, seen_path = {}, {}
            for _i, h in ipairs(RH.hist) do
                local path = type(h) == "table" and h.file or nil
                if type(path) == "string" and not seen_path[path]
                        and lfs.attributes(path, "mode") == "file" then
                    seen_path[path] = true
                    paths[#paths + 1] = path
                end
            end
            local depth0 = LB.batch and LB.batch.depth or 0
            local okR, resolved = pcall(LB.resolve, paths)
            if not okR and LB.batch then LB.batch.depth = depth0 end
            if okR and type(resolved) == "table" then
                for path, id in pairs(resolved) do add(id, path, "history") end
            end
            O._resolving_history = nil
        end
    end
    LB.finish()
    local total = 0
    for _id in pairs(set) do total = total + 1 end
    local sig = table.concat({ total, counts.state, counts.sidepanel,
        counts.saved, counts.narrated, counts.stale, counts.manifest, counts.history }, ":")
    if cfg.diagnostics and sig ~= O._on_device_sig then
        O._on_device_sig = sig
        logger.info(TAG, string.format(
            "diag: on-device set: %d (state %d, sidepanel %d, saved filepath %d, narrated %d, manifest %d, history %d, stale/missing %d)",
            total, counts.state, counts.sidepanel, counts.saved, counts.narrated,
            counts.manifest, counts.history, counts.stale))
    end
    LB.id_cache, LB.id_at = set, now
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
    -- test 51 (device test env, Dec 28): a thumbnail that failed (ok=no) was only
    -- remembered for the session, so every restart re-asked the same dead covers
    -- (TK's log: 384 failed of 425). Failures now persist 7 days in
    -- settings/orbitshelf/cover-failed.txt (id, when), capped, pruned on load;
    -- a cover that lands (note/fetch) clears its entry at once.
    local FAILED_TTL, FAILED_CAP = 7 * 86400, 2000
    local failed, failed_loaded -- id (number) -> when it failed
    local function failedPath() return O.dataDir() .. "/cover-failed.txt" end
    local function loadFailed()
        if failed_loaded then return failed end
        failed_loaded, failed = true, {}
        local f = io.open(failedPath(), "r")
        if f then
            local now = os.time()
            for line in f:lines() do
                local id, at = line:match("^(%d+)%s+(%d+)")
                id, at = tonumber(id), tonumber(at)
                if id and at and now - at < FAILED_TTL then failed[id] = at end
            end
            f:close()
        end
        for id in pairs(failed) do tried[id] = true end
        return failed
    end
    local function saveFailed()
        local ids = {}
        for id in pairs(failed or {}) do ids[#ids + 1] = id end
        table.sort(ids, function(a, b) return failed[a] > failed[b] end)
        local f = io.open(failedPath() .. ".tmp", "w")
        if not f then return end
        for i = 1, math.min(#ids, FAILED_CAP) do
            f:write(ids[i], " ", failed[ids[i]], "\n")
        end
        O.fsyncFile(f)
        if f:close() then os.rename(failedPath() .. ".tmp", failedPath())
        else os.remove(failedPath() .. ".tmp") end
    end
    local function noteFailed(id)
        loadFailed()
        if not failed[id] then failed[id] = os.time() saveFailed() end
        tried[id] = true
    end
    local function clearFailed(id)
        loadFailed()
        if failed[id] then failed[id] = nil saveFailed() end
        tried[id] = nil
    end
    -- test 20 (TK: "download covers of the screen your on shelf so it looks full quick"): the
    -- page on screen (and the next) first, in the order shown
    local urgent = {}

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
            -- test 29: just the version per book (the path is made when asked): a third of
            -- the memory with thousands of covers
            if id and (not index[id] or tok > index[id]) then
                index[id] = tok
            end
        end
    end

    -- test 35 (m102b): the covers of these books (number -> true), for one library's delete;
    -- run in a background helper (thousands of files)
    -- test 40 (TK's log Dec 18, 8:52 AM: the helper couldn't start, low on memory, and the
    -- clean-up held the screen 241 s): paths removed in slices between redraws when sliced_done
    -- is given (then sliced_done(res), nothing returned); else all at once (in a helper)
    local function removePaths(paths, res, sliced_done)
        local total = #paths
        BoCovers.progress(0, total)
        local i = 0
        local function step(n)
            local stop = math.min(total, i + n)
            while i < stop do
                i = i + 1
                local path = paths[i]
                local size = lfs.attributes(path, "size") or 0
                if os.remove(path) then res.files, res.bytes = res.files + 1, res.bytes + size end
                if i % 100 == 0 then BoCovers.progress(i, total) end
            end
        end
        if not sliced_done then step(total) BoCovers.progress(total, total) return res end
        local function slice()
            step(150)
            if i < total then return UIManager:scheduleIn(0.05, slice) end
            BoCovers.progress(total, total)
            sliced_done(res)
        end
        slice()
    end
    BoCovers.removePaths = removePaths
    function BoCovers.removeIds(set, sliced_done)
        local res = { files = 0, bytes = 0 }
        local d = dir()
        if lfs.attributes(d, "mode") ~= "directory" then
            if sliced_done then sliced_done(res) return end
            return res
        end
        local paths = {}
        for name in lfs.dir(d) do
            local id = name:match("^a?(%d+)_[%w]+%.jpg$")
            if id and set[id] then paths[#paths + 1] = d .. "/" .. name end
        end
        return removePaths(paths, res, sliced_done)
    end
    -- test 37 (m106b): how far a delete's cover removal got, for the popup (written by the
    -- helper into BoCovers.progress_path every 200 covers; read by KOReader)
    function BoCovers.progress(n, total)
        local path = BoCovers.progress_path
        if not path then return end
        local f = io.open(path, "w")
        if f then f:write(tostring(n), " ", tostring(total or 0)) f:close() end
    end
    function BoCovers.readProgress(path)
        local f = path and io.open(path, "r")
        if not f then return nil end
        local line = f:read("*l") f:close()
        local n, total = tostring(line or ""):match("^(%d+) (%d+)")
        return tonumber(n), tonumber(total)
    end

    -- test53 (pictures/RSS): BoCovers holds no pictures, only the cover index
    -- and queues. Measure that logical owner before any budget/freeing; the
    -- held-picture owner is whoever drew them (diag.lua), not this file.
    function BoCovers.stats()
        local function count(t)
            local n, bytes = 0, 0
            for k, v in pairs(t or {}) do
                n = n + 1
                bytes = bytes + 48 + #tostring(k) + #tostring(v)
            end
            return n, bytes
        end
        local in_n, in_b = count(index)
        local w_n, w_b = count(wanted)
        local t_n, t_b = count(tried)
        BoCovers._wn = w_n -- resync the cap counter from truth
        return { index_n = in_n, wanted_n = w_n, urgent_n = #urgent,
            tried_n = t_n, bytes = in_b + w_b + t_b + #urgent * 64,
            shown_cap = 48, wanted_cap = 256 }
    end
    function BoCovers.diag(owner)
        if not cfg.diagnostics then return BoCovers.stats() end
        local st = BoCovers.stats()
        logger.info(TAG, string.format(
            "diag: pictures owner BoCovers (%s): index %d, wanted %d/%d, shown %d/%d, tried %d, est %.2f MB held (no pictures)",
            tostring(owner or "check"), st.index_n, st.wanted_n, st.wanted_cap,
            st.urgent_n, st.shown_cap, st.tried_n, st.bytes / 1048576))
        return st
    end
    function BoCovers.forget()
        if cfg.diagnostics and (index or next(wanted) ~= nil or #urgent > 0) then
            BoCovers.diag("forget")
        end
        -- failed covers stay remembered (on disk); tried is rebuilt from them
        index, wanted, urgent = nil, {}, {}
        tried, failed_loaded = {}, nil
        job.covers = nil -- a killed helper never calls back to clear it
        BoCovers._wn, BoCovers._once, BoCovers._once_got = 0, nil, nil
        BoCovers._gen = (BoCovers._gen or 0) + 1
    end
    -- test55: quiesce for Delete All: queued/shown wants dropped and the
    -- in-flight marker cleared (the helper itself is ended by Genres.stop,
    -- which owns every runWorker job, covers included). Index stays: cover
    -- files are not offline content and clean-up owns them.
    function BoCovers.cancel()
        wanted, urgent = {}, {}
        job.covers = nil
        BoCovers._wn, BoCovers._once, BoCovers._once_got = 0, nil, nil
    end
    -- free on close/reclaim: same as forget, named for callers that close a view
    function BoCovers.free(owner)
        local before = BoCovers.diag(owner or "close")
        BoCovers.forget()
        return before
    end
    BoCovers.close = BoCovers.free
    -- 2.2.18: a cover saved elsewhere (the Offline Library save) goes into the listing,
    -- instead of forgetting it (the folder read again: seconds with thousands of covers)
    function BoCovers.note(book_id, cv)
        if not index or book_id == nil then return end
        local id = tostring(book_id)
        local tok = tostring(cv ~= nil and cv ~= "" and cv or "0")
        local cur = index[id]
        if not cur or tok > cur then
            index[id] = tok
            BoCovers._gen = (BoCovers._gen or 0) + 1
        end
        clearFailed(tonumber(book_id))
    end

    function BoCovers.path(book_id, cv)
        if book_id == nil then return nil end
        -- 2.2.18: kept up to date as covers come in, so read again only every 30 min
        if not index or os.time() - (index_at or 0) > 1800 then
            buildIndex()
            index_at = os.time()
        end
        local id = tostring(book_id)
        local hit = index[id]
        -- 2.2.18: the folder listing (index) is trusted until its next rebuild (30 min):
        -- checking each file again cost a file look-up per book, thousands per shelf page
        -- with a big library. A cover that's gone just shows the plain card until then.
        if hit then return string.format("%s/%s_%s.jpg", dir(), id, hit) end
        -- 2.2.18: a fresh listing is trusted for misses too (no look-up per missing cover;
        -- 2,000 of them per shelf page with a big library took ~5 s)
        -- test 50: exact file first even on fresh index miss (downloaded since listing)
        if cv then
            local exact = string.format("%s/%s_%s.jpg", dir(), id, tostring(cv))
            if lfs.attributes(exact, "mode") == "file" then return exact end
        end
        return nil
    end

    -- test55: index-only cover lookup for whole-list passes: builds the
    -- index once, then a table hit per book, never a stat per miss (path()
    -- stats the exact file on a miss, thousands of look-ups a shelf).
    function BoCovers.indexPath(book_id)
        if book_id == nil then return nil end
        if not index or os.time() - (index_at or 0) > 1800 then
            buildIndex()
            index_at = os.time()
            BoCovers._gen = (BoCovers._gen or 0) + 1
        end
        local id = tostring(book_id)
        local hit = index[id]
        if hit then return string.format("%s/%s_%s.jpg", dir(), id, hit) end
        return nil
    end
    -- test55: the exact on-disk file for a cover version, existence checked
    -- (bounded callers only: a spine page / folder face, offline fallback
    -- when the index has not seen a cover saved since it was built).
    function BoCovers.exactPath(book_id, cv)
        if book_id == nil or cv == nil or cv == "" then return nil end
        local exact = string.format("%s/%s_%s.jpg", dir(), tostring(book_id), tostring(cv))
        if lfs.attributes(exact, "mode") == "file" then
            BoCovers.note(book_id, cv)
            return exact
        end
        return nil
    end
    -- test55: a cover path that turned out stale (file gone): drop it from
    -- the index so the next ask can fetch/fall back instead of trusting it
    -- for the index's 30 minutes.
    function BoCovers.dropIndex(book_id)
        if index and book_id ~= nil and index[tostring(book_id)] then
            index[tostring(book_id)] = nil
            BoCovers._gen = (BoCovers._gen or 0) + 1
        end
    end

    function BoCovers.want(book_id, cv)
        loadFailed()
        local id = tonumber(book_id)
        if id and not tried[id] and not BoCovers.path(id, cv) then
            if not wanted[id] then
                -- test53: bounded queue; shown covers (wantNow) bypass this.
                -- Dropped wants are re-asked when their page is shown again.
                if (BoCovers._wn or 0) >= 256 then
                    if cfg.diagnostics and not BoCovers._wn_full then
                        BoCovers._wn_full = true
                        BoCovers.diag("wanted cap reached")
                    end
                    return
                end
                BoCovers._wn = (BoCovers._wn or 0) + 1
            end
            wanted[id] = tostring(cv or "0")
        end
    end

    -- the shelf page on screen: these go before anything else (a cover that failed once
    -- this session isn't asked again)
    function BoCovers.wantNow(recs, once)
        loadFailed()
        -- test 42: a spine page's covers redraw the shelf once, when all of them are in (a spine
        -- level is laid out whole each time)
        if once then BoCovers._once = true end
        -- this page's covers in the order shown (already queued ones move up too), then
        -- what was queued before, in its order; at most 48 waiting
        local out, put = {}, {}
        for i = 1, #recs do
            if #out >= 96 then break end -- shown 48 + bounded requeue; rest re-asked on their page
            local r = recs[i]
            local id = type(r) == "table" and tonumber(r.bookorbit_id)
            if id and not put[id] and not tried[id] and not BoCovers.path(id, r.bookorbit_cv) then
                out[#out + 1] = { id = id, cv = tostring(r.bookorbit_cv or "0") }
                put[id] = true
                if wanted[id] then wanted[id] = nil BoCovers._wn = math.max(0, (BoCovers._wn or 1) - 1) end
            end
        end
        local accepted = #out -- test55: caller knows if its ask was starved
        if #out == 0 then return 0 end
        for i = 1, #urgent do
            local u = urgent[i]
            if not put[u.id] then out[#out + 1] = u put[u.id] = true end
        end
        urgent = {}
        for i = 1, math.min(#out, 48) do urgent[i] = out[i] end
        -- test53: shown cap is 48; the rest go back to the bounded queue
        for i = 49, #out do BoCovers.want(out[i].id, out[i].cv) end
        BoCovers.fetch()
        return accepted
    end

    function BoCovers.fetch(on_done)
        loadFailed()
        if O.inFlight(job, "covers", 90) or (next(wanted) == nil and #urgent == 0) or not isWifiOn() then return end
        if type(O.runWorker) ~= "function" then return end
        local client = boApiClient()
        if not client then wanted, BoCovers._wn = {}, 0 return end
        local jobs, d = {}, dir()
        local had_urgent = #urgent > 0
        while #jobs < 8 and #urgent > 0 do
            local u = table.remove(urgent, 1)
            if not tried[u.id] then
                tried[u.id] = true
                jobs[#jobs + 1] = { id = u.id, path = string.format("%s/%d_%s.jpg", d, u.id, u.cv) }
            end
        end
        for id, cv in pairs(wanted) do
            if #jobs < 8 and not had_urgent then
                tried[id] = true
                jobs[#jobs + 1] = { id = id, path = string.format("%s/%d_%s.jpg", d, id, cv) }
            end
        end
        for _i, j in ipairs(jobs) do
            if wanted[j.id] then wanted[j.id] = nil BoCovers._wn = math.max(0, (BoCovers._wn or 1) - 1) end
        end
        if #jobs == 0 then return end
        if O.cfg and O.cfg.diagnostics then
            local left = 0
            for _id in pairs(wanted) do left = left + 1 end
            logger.info(TAG, "diag: covers: batch of", #jobs, had_urgent and "(on screen)" or "(queue)",
                "queued", left, "on screen waiting", #urgent)
        end
        job.covers = os.time()
        require("util").makePath(d)
        -- in OrbitShelf's worker: BookOrbit's runInSubprocess (used before 1.2.17) only
        -- forks with its background_requests flag on, which our client doesn't set, so
        -- each batch of 8 covers downloaded on the screen's thread and froze it
        O.runWorker(client, function()
            local n, landed = 0, {}
            for _i, j in ipairs(jobs) do
                local ok = client:downloadCatalogThumbnail(j.id, j.path, {
                    temp_path = j.path .. ".part",
                    max_bytes = 4 * 1024 * 1024,
                    background = false,
                })
                if ok then n, landed[#landed + 1] = n + 1, j.id end
            end
            return { n = n, landed = landed }
        end, function(res)
            job.covers = nil
            -- test 51: what didn't land is remembered for 7 days, what did is cleared
            do
                local landed = {}
                if type(res) == "table" and type(res.landed) == "table" then
                    for _i, lid in ipairs(res.landed) do landed[tonumber(lid)] = true end
                end
                for _i, j in ipairs(jobs) do
                    if landed[j.id] then clearFailed(j.id) else noteFailed(j.id) end
                end
            end
            local got = type(res) == "table" and tonumber(res.n) or 0
            -- 2.2.18: the new covers go into the listing; the folder isn't read again
            -- (thousands of files with a big Offline Library: ~2 s each time)
            if index and type(res) == "table" and type(res.landed) == "table" then
                local by_id = {}
                for _i, j in ipairs(jobs) do by_id[j.id] = j.path end
                for _i, lid in ipairs(res.landed) do
                    local p = by_id[lid]
                    local tok = p and p:match("_(%d+)%.jpg$")
                    if p then
                        index[tostring(lid)] = tok or "0"
                        BoCovers._gen = (BoCovers._gen or 0) + 1
                    end
                end
            end
            if next(wanted) ~= nil or #urgent > 0 then
                UIManager:nextTick(function() BoCovers.fetch(on_done) end)
            end
            if got == 0 and BoCovers._once_got and #urgent == 0 then got = 1 end
            if got > 0 then
                -- 2.2.18: one redraw when the covers asked for are in (or every 4 s at most),
                -- not one per batch of 8: each redraw builds the shelf page again
                -- test 20: covers for the page on screen show as soon as they're in
                local now_t = os.time()
                if BoCovers._once and #urgent > 0 then
                    BoCovers._once_got = true -- the rest of the page's covers are coming
                elseif had_urgent or next(wanted) == nil or now_t - (BoCovers._redrawn or 0) >= 4 then
                    local spine = BoCovers._once and O.spineCoversLanded and O.spineCoversLanded()
                    BoCovers._once, BoCovers._once_got = nil, nil
                    BoCovers._redrawn = now_t
                    local bs = not spine and getBookshelf()
                    if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
                end
                if on_done then pcall(on_done, got) end
            end
        end, 90)
    end

    -- Reading Log style: newest cover per book, max 600, drop old + .part leftovers
    function BoCovers.cleanUp(sliced_done)
        local cu_t0 = O.perfNow and O.perfNow() -- test 33
        local res = { files = 0, bytes = 0, entries = 0 }
        -- test 40 (m110a): the covers to go are listed first, so the window shows "x of total"
        local doom = {}
        local function gone(path) doom[#doom + 1] = path end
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
                -- test 20 (TK's log: 1,623 covers down to 600 after Keep What's Saved, and Books'
                -- saved covers were the ones that went): books whose details are still saved keep
                -- their cover, so turning Offline Library back on doesn't save them all again.
                -- Only Delete Offline Library (details gone first) lets them go.
                -- (test 48: read from the saved book numbers; it asked for a function that went in
                -- test 29, so with Offline Library off a clean-up could take saved covers)
                local n = 0
                for i = 1, #keep do
                    local id = keep[i].path:match("/(%d+)_[%w]+%.jpg$")
                    if not (id and O.Offline and O.Offline.has(id)) then
                        n = n + 1
                        if n > 600 then gone(keep[i].path) end
                    end
                end
            end
        end
        local function finish()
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
        if cu_t0 and cfg.diagnostics then
            local ms = O.perfNow() - cu_t0
            if ms >= 100 then
                logger.info(TAG, string.format("diag: cover clean-up: %d files, %.1f MB removed in %d ms%s", res.files, res.bytes / 1048576, math.floor(ms),
                    sliced_done and " (in slices on the screen's thread: no helper)" or ""))
            end
        end
        return res
        end
        if sliced_done then
            removePaths(doom, res, function() sliced_done(finish()) end)
            return
        end
        removePaths(doom, res)
        return finish()
    end
end

local function coverPathFor(book_id, cv)
    return BoCovers.path(book_id, cv)
end
-- test66 (Bear test64 gap: merge groups step 15,574 ms): whole-list
-- passes (a merge's groups phase asks once per book, 15k times in one
-- helper) use the cover index alone, never BoCovers.path's stat of
-- the exact file on every index miss (the test55 whole-list rule,
-- which the merge opts bypassed). Only truthiness/a folder face is
-- read from it there; a cover saved since the index was built is
-- picked up at the next index rebuild or by the bounded page-scope
-- exact checks, as before. Single-book callers keep coverPathFor and
-- its exact-file check, and prepSpine's first 2,000 keep theirs too
-- (revised, Bear: index-only there dangled deleted covers and hid
-- newly saved ones; past 2,000 stays index-only).
O.coverPathForList = function(book_id) return BoCovers.indexPath(book_id) end

-- ---- Offline Library: saved details for every BookOrbit book ----------------------
-- One line per book in its library's folder, settings/orbitshelf/libraries/<library>/
-- offline.txt (book id, cover version, page count, published, language, publisher, genres,
-- description). New lines are added at the end (cheap: nothing is rewritten while it
-- builds); the last line for a book wins, and the files are tidied at the end of a build.
-- Covers go in the shared BookOrbit cover folder. Book files are never downloaded by this.
local Store = require("orbitshelf_store")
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
        table.concat(g, "\31"), esc(e.d), e.nc and "1" or "", esc(e.fmt), esc(e.fsize) }, "\t")
end

function Offline.parse(line)
    local f = {}
    for part in (line .. "\t"):gmatch("([^\t]*)\t") do f[#f + 1] = part end
    if #f < 8 or f[1] == "" then return nil end
    local g = {}
    for t in f[7]:gmatch("[^\31]+") do g[#g + 1] = unesc(t) end
    local function opt(v) v = unesc(v) return v ~= "" and v or nil end
    return { id = unesc(f[1]), cv = unesc(f[2]), p = tonumber(f[3]), pub = opt(f[4]), lang = opt(f[5]),
        publisher = opt(f[6]), g = g, d = opt(f[8]), nc = f[9] == "1" or nil,
        fmt = f[10] and opt(f[10]) or nil, fsize = f[11] and tonumber(f[11]) or nil }
end

-- test 48: a file's lines, read through one small buffer outside Lua's memory: fn(ptr, len, at)
-- for each line (at: where it starts). 15 MB of descriptions go by without being kept.
local ffiC
local function eachLine(path, fn)
    local f = io.open(path, "rb")
    if not f then return false end
    if ffiC == nil then
        local okF, ffi = pcall(require, "ffi")
        ffiC = false
        if okF then
            pcall(ffi.cdef, "size_t fread(void *ptr, size_t size, size_t nmemb, void *stream);")
            pcall(ffi.cdef, "void *memchr(const void *s, int c, size_t n);")
            pcall(ffi.cdef, "void *memmove(void *dest, const void *src, size_t n);")
            local okT = pcall(function()
                local b = ffi.new("uint8_t[4]")
                b[1] = 10
                return ffi.C.memchr(b, 10, 4) ~= nil and ffi.C.fread and ffi.C.memmove
            end)
            if okT then ffiC = ffi end
        end
    end
    local ffi = ffiC
    if not ffi then
        -- (no direct reading here: the plain way)
        local at = 0
        for line in f:lines() do
            fn(line, #line, at)
            at = at + #line + 1
        end
        f:close()
        return true
    end
    local C, size = ffi.C, 256 * 1024
    local buf, have, base = ffi.new("uint8_t[?]", size), 0, 0
    while true do
        local got = tonumber(C.fread(buf + have, 1, size - have, f)) or 0
        have = have + got
        if have == 0 then break end
        local from = 0
        while from < have do
            local nl = C.memchr(buf + from, 10, have - from)
            if nl == nil then break end
            local len = tonumber(ffi.cast("uint8_t *", nl) - (buf + from))
            fn(buf + from, len, base + from)
            from = from + len + 1
        end
        if got == 0 then
            if from < have then fn(buf + from, have - from, base + from) end -- a last line with no end
            break
        end
        if from == 0 and have == size then
            -- one line longer than the buffer: a bigger one
            local nb = ffi.new("uint8_t[?]", size * 2)
            ffi.copy(nb, buf, have)
            buf, size = nb, size * 2
        elseif from > 0 then
            C.memmove(buf, buf + from, have - from)
            base, have = base + from, have - from
        end
    end
    f:close()
    return true
end
local function textOf(p, len) return type(p) == "string" and p:sub(1, len) or ffiC.string(p, len) end
local function byteOf(p, i) return type(p) == "string" and p:byte(i + 1) or p[i] end
-- a line's first n fields as text (n = 7: everything but the description), or nil
local function fieldsOf(p, len, n)
    local seen = 0
    for i = 0, len - 1 do
        if byteOf(p, i) == 9 then
            seen = seen + 1
            if seen == n then return textOf(p, i) end
        end
    end
    return nil
end

-- the files the saved details are in, in reading order: { path, lib }
local function detailFiles()
    local out = {}
    local folders = O.Libs.folders()
    for i = 1, #folders do
        local path = folders[i].path .. "/offline.txt"
        if lfs.attributes(path, "mode") == "file" then out[#out + 1] = { path = path, lib = folders[i].lib } end
    end
    -- the single file of before 2.2.17: the last line for a book wins
    local olds = oldOfflineFiles()
    for i = 1, #olds do
        if lfs.attributes(olds[i], "mode") == "file" then out[#out + 1] = { path = olds[i], old = true } end
    end
    return out
end
-- test 51 (TK's log Dec 28 11:09 AM: Delete All removed the 39 No Library books, 0 left,
-- then the menu showed 39 again and a second delete found the same 39): removeLibrary only
-- tombstones ids.txt and removes that library's own file; a no-library book's line lives in
-- some other library's offline.txt, so the rebuild helper (tidyFiles/writeIndex, both fed by
-- lineMap) rewrote ids.txt from those files and resurrected them. The tombstones in ids.txt
-- (last line for a book is "-") now win over every offline.txt copy until the book is saved
-- again (put appends a fresh ids line after the tombstone).
-- test 51 again (TK Dec 28 11:15 AM: still resurrecting, comics too): that pattern used
-- %t, which is not a Lua pattern class, so it never matched and the tombstones were
-- always empty. Fixed above, and removeLibrary now purges the lines physically (below),
-- so no rebuild can bring a deleted book back whatever ids.txt says.
local function tombstones()
    local dead = {}
    local f = io.open(O.dataSubDir("details") .. "/ids.txt", "r")
    if not f then return dead end
    for line in f:lines() do
        local id, flag = line:match("^([^\t]+)\t[^\t]*\t?(.*)$")
        if id then dead[id] = flag == "-" or nil end
    end
    f:close()
    return dead
end
-- which line of these files counts for each book: id (text) -> place in at / len / file
-- (the copy in the book's own library wins over one left elsewhere, then the last one)
local function lineMap(files)
    local dead = tombstones()
    local place, at, len, file, n = {}, {}, {}, {}, 0
    for fi = 1, #files do
        local fo = files[fi]
        eachLine(fo.path, function(p, l, from)
            local id = fieldsOf(p, l, 1)
            if not id or id == "" or dead[id] then return end
            local k = place[id]
            if k and not fo.old then
                local own = O.Libs.of(id)
                if files[file[k]].lib == own and fo.lib ~= own then return end
            end
            if not k then n = n + 1 k = n place[id] = k end
            at[k], len[k], file[k] = from, l, fi
        end)
    end
    return place, at, len, file, n
end

-- 2.2.18 test 29 (TK Dec 13: nothing for the whole library held in memory): the saved
-- details stay on disk. KOReader keeps which books are saved (book number -> cover version,
-- ~1 MB for 15,000 books) and reads a book's details from details/d<n>.txt, a small file
-- per 256 book numbers (the last line for a book wins), a few of them kept at a time.
-- The per-library offline.txt files stay as they were (what's saved, its size, backups).
local DETAILS_V = 1
local BUCKET = 256
local function detailsDir() return O.dataSubDir("details") end
local idx, nocover, idx_n -- book number (text) -> cover version; no cover on the server
-- test70: Offline._fmtknown (book number -> fmt/size recorded) rides on the table: this file is at the 200-local limit
local buckets, bucket_used = {}, {}
local BUCKETS_KEPT = 4
local function bucketOf(id) return math.floor((tonumber(id) or 0) / BUCKET) end
local function bucketPath(k) return detailsDir() .. "/d" .. k .. ".txt" end

local function readIdx()
    local path = detailsDir() .. "/ids.txt"
    local f = io.open(path, "r")
    if not f then return nil end
    local v = f:read("*l")
    if tonumber(v and v:match("^v(%d+)")) ~= DETAILS_V then f:close() return nil end
    local map, nc, fk, n = {}, {}, {}, 0
    for line in f:lines() do
        local id, cv, flag = line:match("^([^\t]+)\t([^\t]*)\t?(.*)$")
        if id then
            if flag == "-" then
                if map[id] then n = n - 1 end
                map[id], nc[id], fk[id] = nil, nil, nil
            else
                if not map[id] then n = n + 1 end
                map[id] = cv
                nc[id] = flag:sub(1, 1) == "1" or nil
                fk[id] = flag:find("f", 1, true) ~= nil or nil
            end
        end
    end
    f:close()
    return map, nc, n, fk
end

-- written whole (in a helper): every bucket and the book-number file, from the per-library files.
-- test 48 (the outside audit; made to happen on a PC: a Library switch ended this half way, and
-- books counted as saved with their details gone): written into a new folder, put in place in
-- one go once it's complete. One line in hand at a time (it held every description, ~70 MB).
function Offline.writeIndex()
    local dir = detailsDir()
    local new = dir .. "-new"
    Store.rmtree(new)
    if not Store.mkdirs(new) then return false end
    local files = detailFiles()
    local place, at, len, file = lineMap(files)
    local by, keys = {}, {}
    for id in pairs(place) do
        local k = bucketOf(id)
        if not by[k] then by[k] = {} keys[#keys + 1] = k end
        by[k][#by[k] + 1] = id
    end
    table.sort(keys)
    local ids = io.open(new .. "/ids.txt", "w")
    if not ids then return false end
    ids:write("v" .. DETAILS_V .. "\n")
    local facts = io.open(new .. "/facts.txt", "w") -- test59: see Offline.filler
    if not facts then ids:close() return false end
    local fh, ok = {}, true
    for i = 1, #files do fh[i] = io.open(files[i].path, "rb") end
    for _i, k in ipairs(keys) do
        local f = io.open(new .. "/d" .. k .. ".txt", "w")
        if not f then ok = false break end
        for _j, id in ipairs(by[k]) do
            local w = place[id]
            local src = fh[file[w]]
            local line = src and src:seek("set", at[w]) and src:read(len[w]) or nil
            if line and #line == len[w] then
                local cv = line:match("^[^\t]*\t([^\t]*)") or ""
                if not f:write(line, "\n") then ok = false end
                local f9, f10, f11 = line:match("^[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t([^\t]*)\t?([^\t]*)\t?([^\t]*)")
                ids:write(id, "\t", unesc(cv), "\t", (f9 == "1" and "1" or "")
                    .. ((f10 and f10 ~= "" and f11 and f11 ~= "") and "f" or ""), "\n") -- test70 per-book fmt/size flag
                -- fields 1-7 (everything but the description) for the filler
                local cut, seen = nil, 0
                for i = 1, #line do
                    if line:byte(i) == 9 then seen = seen + 1 if seen == 7 then cut = i - 1 break end end
                end
                if cut then facts:write(line:sub(1, cut), "\n") end
            else
                ok = false
            end
        end
        if not f:close() then ok = false end
        if not ok then break end
    end
    if not ids:close() then ok = false end
    if not facts:close() then ok = false end
    for i = 1, #files do if fh[i] then fh[i]:close() end end
    if not ok then Store.rmtree(new) return false end
    local old = dir .. "-old"
    Store.rmtree(old)
    os.rename(dir, old)
    if not os.rename(new, dir) then os.rename(old, dir) return false end
    Store.rmtree(old)
    return true
end

-- the per-library files written again, only what counts (old lines and lines of another library
-- gone), one line in hand at a time; the files of before 2.2.17 go once theirs are in
function Offline.tidyFiles()
    local files = detailFiles()
    local place, at, len, file, n = lineMap(files)
    local total, moved = 0, false
    for i = 1, #files do
        if files[i].old then moved = true end
        eachLine(files[i].path, function(_p, l) if l > 0 then total = total + 1 end end)
    end
    if not moved and total == n then
        local same = true
        for id, k in pairs(place) do if files[file[k]].lib ~= O.Libs.of(id) then same = false break end end
        if same then return true end
    end
    local by = {}
    for id in pairs(place) do
        local lib = O.Libs.of(id) or false
        by[lib] = by[lib] or {}
        by[lib][#by[lib] + 1] = id
    end
    local fh, out, ok = {}, {}, true
    for i = 1, #files do fh[i] = io.open(files[i].path, "rb") end
    for lib, list in pairs(by) do
        local path = offline_files:path(lib or nil)
        local f = io.open(path .. ".tmp", "w")
        if not f then ok = false break end
        out[#out + 1] = path
        table.sort(list, function(a, b) return place[a] < place[b] end)
        for i = 1, #list do
            local k = place[list[i]]
            local src = fh[file[k]]
            local line = src and src:seek("set", at[k]) and src:read(len[k]) or nil
            if not (line and #line == len[k] and f:write(line, "\n")) then ok = false break end
        end
        O.fsyncFile(f)
        if not f:close() then ok = false end
        if not ok then break end
    end
    for i = 1, #files do if fh[i] then fh[i]:close() end end
    if not ok then
        for i = 1, #out do os.remove(out[i] .. ".tmp") end
        return false
    end
    local kept = {}
    for i = 1, #out do
        kept[out[i]] = true
        if not os.rename(out[i] .. ".tmp", out[i]) then ok = false end
    end
    if ok then for i = 1, #files do if not kept[files[i].path] then os.remove(files[i].path) end end end
    return ok
end

-- a book's saved details added to its record, for helpers writing a list: every book's details
-- but the description are kept as one short text (~2 MB for 15,000 books), read once.
-- test 48 (TK's log Dec 25: this read every details file again for every 250 books, and the
-- save's last helper took all the memory there was)
function Offline.filler()
    if not cfg.offline_library then return function() end end
    local facts = {}
    local function take(p, len)
        local t = fieldsOf(p, len, 7)
        if t then facts[t:match("^[^\t]*")] = t end
    end
    local dir, any = detailsDir(), false
    -- test59: facts.txt (fields 1-7 only, no descriptions, written by
    -- writeIndex and appended by Offline.put) is ~2 MB at 15k books; scanning
    -- every bucket with descriptions in every merge step was a large part of
    -- the 24.5/17.2 s test58 merge steps. Last line for a book wins, and the
    -- fill below still checks Offline.has, so deleted books stay out.
    if lfs.attributes(dir .. "/facts.txt", "mode") == "file" then
        any = true
        eachLine(dir .. "/facts.txt", take)
    elseif lfs.attributes(dir .. "/ids.txt", "mode") == "file" then
        for name in lfs.dir(dir) do
            if name:match("^d%d+%.txt$") then any = true eachLine(dir .. "/" .. name, take) end
        end
    end
    if not any then
        local files = detailFiles()
        for i = 1, #files do eachLine(files[i].path, take) end
    end
    return function(rec)
        local id = rec.bookorbit_id ~= nil and tostring(rec.bookorbit_id)
        local t = id and facts[id]
        if not t or not Offline.has(id) then return end
        local e = Offline.parse(t .. "\t\t")
        if e then Offline.fillFrom(rec, e, true) end
    end
end

-- the book-number files rebuilt from offline.txt by a helper (first start of test 29, after a
-- tidy or a library's details removed); until then the old way: everything read in
local rebuilding = false
local dups = 0 -- books saved again this session (old lines left behind in the files)
local legacy -- true only while there are no book-number files yet (read from the library files)
-- test59 HIGH22: details index boot recovery. writeIndex swaps folders
-- (details -> details-old, details-new -> details); a crash in between
-- left details missing/torn with complete copies beside it, ignored at
-- boot. Restore the last complete copy; a torn ids.txt with buckets
-- present schedules a rebuild instead of being accepted as truth.
function O.recoverDetailsIndex()
    local dir = detailsDir()
    local function idsOk(path)
        local f = io.open(path .. "/ids.txt", "r")
        if not f then return false, 0 end
        local v = f:read("*l")
        if tonumber(v and v:match("^v(%d+)")) ~= DETAILS_V then f:close() return false, 0 end
        local n = 0
        for line in f:lines() do if line:match("^[^\t]+\t") then n = n + 1 end end
        f:close()
        return true, n
    end
    local ok, n = idsOk(dir)
    if ok then
        if cfg.diagnostics and (lfs.attributes(dir .. "-new", "mode") == "directory"
                or lfs.attributes(dir .. "-old", "mode") == "directory") then
            logger.info(TAG, string.format(
                "diag: details index ok (%d lines); details-new/-old copies left for prune/purge", n))
        end
        return true
    end
    for _i, cand in ipairs({ dir .. "-old", dir .. "-new" }) do
        local cok, cn = idsOk(cand)
        if cok and cn > 0 then
            local broken = nil
            if lfs.attributes(dir, "mode") == "directory" then
                broken = dir .. "-broken-" .. os.time()
                os.rename(dir, broken)
            end
            if os.rename(cand, dir) then
                idx, nocover, Offline._fmtknown, idx_n, buckets, bucket_used = nil, nil, nil, nil, {}, {}
                if cfg.diagnostics then
                    logger.info(TAG, string.format(
                        "diag: details index recovered from %s (%d lines)%s",
                        cand:match("[^/]+$"), cn, broken and "; torn copy kept as " .. broken:match("[^/]+$") or ""))
                end
                return true
            elseif broken then
                os.rename(broken, dir)
            end
        end
    end
    -- torn/missing ids but bucket files present: rebuild from library files
    local buckets_present = false
    pcall(function()
        for name in lfs.dir(dir) do
            if name:match("^d%d+%.txt$") then buckets_present = true break end
        end
    end)
    if buckets_present then
        if cfg.diagnostics then
            logger.info(TAG, "diag: details ids.txt torn/missing but buckets present; rebuild scheduled")
        end
        UIManager:scheduleIn(3, function() pcall(Offline.rebuild) end)
        return false
    end
    return false
end

function Offline.rebuild(done)
    if rebuilding then return end
    -- not while the save adds lines (they'd miss the rewrite): once it's stopped
    if O.Genres and O.Genres.running then
        Offline.rebuild_pending = done or true -- (Genres.stop runs it)
        return
    end
    -- test 45 (TK's log Dec 19, 3:01 PM: rebuilt twice while Delete All ran, 16 s for nothing):
    -- once the delete is done
    if O.offline_deleting then
        UIManager:scheduleIn(5, function() Offline.rebuild(done) end)
        return
    end
    Offline.rebuild_pending = nil
    local rb_t0 = O.perfNow and O.perfNow() -- test 33: how long the book-number files take
    local okU, util = pcall(require, "ffi/util")
    if not (okU and util.runInSubProcess and (not O.canFork or O.canFork())) then
        Offline.tidyFiles()
        if Offline.writeIndex() then idx, nocover, Offline._fmtknown, legacy, buckets, bucket_used = nil, nil, nil, nil, {}, {} end
        if done then done() end
        return
    end
    rebuilding = true
    local rev0 = Offline.rev or 0
    -- (kept by a Library switch, parkLists: these are every library's details)
    O.listHelper("details", function()
        Offline.tidyFiles()
        return { ok = Offline.writeIndex() }
    end, function(res)
        rebuilding = false
        local good = type(res) == "table" and res.ok == true
        local again = good and (Offline.rev or 0) ~= rev0 -- saved meanwhile: not in what it read
        idx, nocover, Offline._fmtknown, buckets, bucket_used = nil, nil, nil, {}, {}
        if good then legacy, dups = nil, 0 end
        Offline.rev = (Offline.rev or 0) + 1
        if cfg.diagnostics then
            logger.info(TAG, string.format("diag: saved details: book-number files %s in %d s", good and "written" or "NOT written (tried again at the next start)",
                rb_t0 and math.floor((O.perfNow() - rb_t0) / 1000) or -1))
        end
        if rb_t0 and O.perf then O.perf("saved details: book-number files (helper)", rb_t0) end
        if again then Offline.rebuild(done) return end
        if done then pcall(done) end
    end, 900)
end

local function index()
    if idx then return idx end
    -- test 31: timed, so the next log shows whether the menu's saved-books lookups read the big file
    local t0 = O.perfNow and O.perfNow()
    local function timed(what, count)
        if t0 and cfg.diagnostics then
            local ms = O.perfNow() - t0
            if ms >= 150 then logger.info(TAG, string.format("diag: saved details index read (%s): %d books in %d ms", what, count or 0, ms)) end
        end
    end
    local map, nc, n, fk = readIdx()
    if map then
        idx, nocover, Offline._fmtknown, idx_n = map, nc, fk, n
        timed("book-number file", n)
        return idx
    end
    -- none yet (moving up from 2.2.17, or a rebuild that didn't finish): which books are saved is
    -- read from the library files, nothing else kept, and the files are made in the background
    -- (test 48: it held every description until the helper was done, tens of MB)
    local map2, nc2, fk2, n2 = {}, {}, {}, 0
    local dead = tombstones()
    local files = detailFiles()
    for i = 1, #files do
        eachLine(files[i].path, function(p, len)
            local id, cv = (fieldsOf(p, len, 2) or ""):match("^([^\t]*)\t(.*)$")
            if not id or id == "" or dead[id] then return end
            if not map2[id] then n2 = n2 + 1 end
            map2[id] = unesc(cv)
            local tail9 = fieldsOf(p, len, 9) or ""
            nc2[id] = tail9:match("\t([^\t]*)$") == "1" or nil
            -- test70: fields 9/10/11 are nc/fmt/fsize (real tabs
            -- are separators; descriptions escape theirs)
            local _nc9, fmt10, fsize11 = textOf(p, len):match(
                "^[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t([^\t]*)\t?([^\t]*)\t?([^\t]*)")
            fk2[id] = (fmt10 and fmt10 ~= "" and fsize11 and fsize11 ~= "") or nil
        end)
    end
    idx, nocover, Offline._fmtknown, idx_n = map2, nc2, fk2, n2
    timed("the library files, no book-number file yet", n2)
    if not legacy then
        legacy = true
        if n2 > 0 then
            UIManager:nextTick(function() Offline.rebuild() end)
        else
            -- nothing saved: an empty book-number file, so it isn't looked for again
            local f = io.open(detailsDir() .. "/ids.txt", "w")
            if f then f:write("v" .. DETAILS_V .. "\n") f:close() legacy = nil end
        end
    end
    return idx
end

-- one book's details from its library's file (only while the book-number files are being made)
local function fromLibraryFile(id)
    local found
    local files = detailFiles()
    for i = 1, #files do
        eachLine(files[i].path, function(p, len)
            if fieldsOf(p, len, 1) == id and (files[i].lib == O.Libs.of(id) or not found) then found = textOf(p, len) end
        end)
    end
    return found and Offline.parse(found) or nil
end

local function bucket(k)
    local b = buckets[k]
    if not b then
        b = {}
        local f = io.open(bucketPath(k), "r")
        if f then
            for line in f:lines() do
                local e = Offline.parse(line)
                if e then b[e.id] = e end
            end
            f:close()
        end
        buckets[k] = b
    end
    for i = #bucket_used, 1, -1 do if bucket_used[i] == k then table.remove(bucket_used, i) break end end
    bucket_used[#bucket_used + 1] = k
    while #bucket_used > BUCKETS_KEPT do buckets[table.remove(bucket_used, 1)] = nil end
    return b
end

-- a book is saved (cover version as saved), and whether the server has no cover for it
function Offline.has(id) return id ~= nil and index()[tostring(id)] ~= nil end
function Offline.cvOf(id) return id ~= nil and index()[tostring(id)] or nil end
function Offline.noCover(id)
    index()
    return id ~= nil and nocover and nocover[tostring(id)] == true
end
-- test70 (Bear): this book's format/size are already recorded
function Offline.fmtSizeKnown(id)
    index()
    return id ~= nil and Offline._fmtknown and Offline._fmtknown[tostring(id)] == true
end

-- save a batch: add its lines at the end of each book's library file and its bucket
function Offline.put(list)
    local map = index()
    local out, by, ids = {}, {}, {}
    for _i, e in ipairs(list or {}) do
        e.id = tostring(e.id)
        if map[e.id] == nil then idx_n = (idx_n or 0) + 1 else dups = dups + 1 end
        map[e.id] = tostring(e.cv or "")
        if nocover then nocover[e.id] = e.nc or nil end
        if Offline._fmtknown then Offline._fmtknown[e.id] = (e.fmt and e.fmt ~= "" and e.fsize) and true or nil end -- test70
        local line = Offline.line(e)
        out[#out + 1] = { e.id, line }
        local k = bucketOf(e.id)
        by[k] = by[k] or {}
        by[k][#by[k] + 1] = line
        if buckets[k] then buckets[k][e.id] = e end
        ids[#ids + 1] = e.id .. "\t" .. tostring(e.cv or "") .. "\t" .. (e.nc and "1" or "") .. ((e.fmt and e.fmt ~= "" and e.fsize) and "f" or "") -- test70
    end
    if #out == 0 then return end
    Offline.rev = (Offline.rev or 0) + 1 -- 2.2.18: the Wi-Fi-off shelves know to look again
    local t0 = O.perfNow and O.perfNow()
    offline_files:append(out)
    if not legacy then
        for k, lines in pairs(by) do
            local f = io.open(bucketPath(k), "a")
            if f then f:write(table.concat(lines, "\n"), "\n") f:close() end
        end
        local f = io.open(detailsDir() .. "/ids.txt", "a")
        if f then f:write(table.concat(ids, "\n"), "\n") O.fsyncFile(f) f:close() end
        -- test59: keep facts.txt current for the merge filler (append-only,
        -- last line wins there; a missing facts.txt is rebuilt by writeIndex)
        if lfs.attributes(detailsDir() .. "/facts.txt", "mode") == "file" then
            local ff = io.open(detailsDir() .. "/facts.txt", "a")
            if ff then
                for _i, pair in ipairs(out) do
                    local line, cut, seen = pair[2], nil, 0
                    for i = 1, #line do
                        if line:byte(i) == 9 then seen = seen + 1 if seen == 7 then cut = i - 1 break end end
                    end
                    if cut then ff:write(line:sub(1, cut), "\n") end
                end
                ff:close()
            end
        end
    end
    if O.perf then O.perf("save: offline details", t0) end
end

function Offline.count()
    index()
    if idx_n then return idx_n end
    local n, k = 0, next(index())
    while k ~= nil do n, k = n + 1, next(idx, k) end
    return n
end

-- write the files again once old lines pile up, or books changed library (in a helper)
function Offline.tidy()
    if dups > 50 then Offline.rebuild() end
end

function Offline.delete()
    local del_t0 = O.perfNow and O.perfNow() -- test 33
    offline_files:remove()
    local olds = oldOfflineFiles()
    for i = 1, #olds do os.remove(olds[i]) end
    local dir = detailsDir()
    for name in lfs.dir(dir) do
        if name ~= "." and name ~= ".." then os.remove(dir .. "/" .. name) end
    end
    local f = io.open(dir .. "/ids.txt", "w")
    if f then f:write("v" .. DETAILS_V .. "\n") f:close() end
    idx, nocover, Offline._fmtknown, idx_n, legacy, buckets, bucket_used = {}, {}, {}, 0, nil, {}, {}
    Offline.rev = (Offline.rev or 0) + 1
    if del_t0 and cfg.diagnostics then
        logger.info(TAG, string.format("diag: saved details removed in %d ms", math.floor(O.perfNow() - del_t0)))
    end
end

-- test 51 (TK Dec 28 11:15 AM): a delete physically purges the books' detail lines from
-- every file they could live in (each library's offline.txt, other/, the pre-2.2.17
-- files, the details buckets), then ids.txt is rewritten whole from what is left: one
-- source of truth for the count, and nothing on disk for a rebuild to resurrect.
-- Only files that hold a deleted line are rewritten (scanned first, ids only).
local function purgeFile(path, gone)
    local hit = false
    eachLine(path, function(p, l)
        if not hit and gone[fieldsOf(p, l, 1) or ""] then hit = true end
    end)
    if not hit then return 0, true end
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then return 0, false end
    local purged, kept, ok = 0, 0, true
    eachLine(path, function(p, l)
        if l == 0 then return end
        if gone[fieldsOf(p, l, 1) or ""] then
            purged = purged + 1
        elseif f:write(textOf(p, l), "\n") then
            kept = kept + 1
        else
            ok = false
        end
    end)
    O.fsyncFile(f)
    if not f:close() then ok = false end
    if not ok then os.remove(tmp) return 0, false end
    if kept == 0 then
        os.remove(tmp)
        os.remove(path)
    elseif not os.rename(tmp, path) then
        os.remove(tmp)
        return 0, false
    end
    return purged, true
end

local function purgeIds(gone, map, nc, fk)
    local purged, files, ok = 0, 0, true
    local detail = detailFiles()
    for i = 1, #detail do
        local n, good = purgeFile(detail[i].path, gone)
        purged = purged + n
        if n > 0 then files = files + 1 end
        ok = ok and good
    end
    local dir = detailsDir()
    pcall(function()
        for name in lfs.dir(dir) do
            if name:match("^d%d+%.txt$") then
                local n, good = purgeFile(dir .. "/" .. name, gone)
                purged = purged + n
                if n > 0 then files = files + 1 end
                ok = ok and good
            end
        end
    end)
    if legacy then
        -- no bucket files yet: ids.txt must not claim them. Tombstones (pattern fixed
        -- above) carry the delete until the rebuild writes buckets + ids from the
        -- purged library files.
        local f = io.open(dir .. "/ids.txt", "a")
        if f then
            for id in pairs(gone) do f:write(id, "\t\t-\n") end
            O.fsyncFile(f)
            f:close()
        else
            ok = false
        end
    else
        local ids = {}
        for id in pairs(map) do ids[#ids + 1] = id end
        table.sort(ids, function(a, b) return (tonumber(a) or 0) < (tonumber(b) or 0) end)
        local tmp = dir .. "/ids.txt.tmp"
        local f = io.open(tmp, "w")
        if f then
            f:write("v" .. DETAILS_V .. "\n")
            for i = 1, #ids do
                local cv = tostring(map[ids[i]] or ""):gsub("[\t\r\n]", " ")
                f:write(ids[i], "\t", cv, "\t", (nc and nc[ids[i]] and "1" or "") .. (fk and fk[ids[i]] and "f" or ""), "\n") -- test70
            end
            O.fsyncFile(f)
            if not f:close() or not os.rename(tmp, dir .. "/ids.txt") then
                os.remove(tmp)
                ok = false
            end
        else
            ok = false
        end
    end
    buckets, bucket_used = {}, {}
    return purged, files, ok
end

-- 2.2.18 (TK, m72d): one library's saved details go; the others stay saved.
-- test 51: purged physically (above), no rebuild after: the rebuild was the
-- resurrection path, and with the lines gone there is nothing for it to redo.
function Offline.removeLibrary(lib)
    lib = tonumber(lib)
    if not lib then return 0 end
    local map, gone, set = index(), {}, {}
    for id in pairs(map) do
        -- countByLibrary buckets unknown/nil as 0; match that bucket too
        if (O.Libs.of(id) or 0) == lib then gone[#gone + 1] = id set[id] = true end
    end
    local n = #gone
    if n > 0 then
        for i = 1, n do
            map[gone[i]] = nil
            if nocover then nocover[gone[i]] = nil end
            if Offline._fmtknown then Offline._fmtknown[gone[i]] = nil end -- test70
        end
        local purged, files, ok = purgeIds(set, map, nocover, Offline._fmtknown)
        local left = 0
        for _id in pairs(map) do left = left + 1 end
        idx_n = left
        Offline.rev = (Offline.rev or 0) + 1
        if cfg.diagnostics then
            logger.info(TAG, string.format(
                "diag: delete purge: library %s: %d books, %d detail lines purged from %d files, %d left, version %s%s",
                tostring(lib), n, purged, files, left, O.VERSION or "?",
                ok and "" or " (PURGE INCOMPLETE)"))
        end
    end
    Offline.sizeChanged()
    return n, gone -- (test 35: the book numbers, for their covers)
end
-- saved books per library: lib -> count
function Offline.countByLibrary()
    local out = {}
    for id in pairs(index()) do
        local lib = O.Libs.of(id) or 0
        out[lib] = (out[lib] or 0) + 1
    end
    return out
end

function Offline.ids()
    local out = {}
    for id in pairs(index()) do out[#out + 1] = id end
    return out
end

function Offline.entry(id)
    if not cfg.offline_library or id == nil then return nil end
    id = tostring(id)
    if index()[id] == nil then return nil end
    if legacy then return fromLibraryFile(id) end
    return bucket(bucketOf(id))[id]
end
-- test 50 (memory): the book-number index too (every saved book), not just the detail
-- buckets: index() reads it back from ids.txt / the library files when next asked
function Offline.forget()
    -- test59 reclaim inventory: in-memory detail index/buckets only; the
    -- details files and every saved-list pointer stay on disk untouched.
    if cfg.diagnostics and idx_n then
        logger.info(TAG, string.format(
            "diag: reclaim inventory: saved-details index (%d books) let go; details files and saved-list pointers untouched", idx_n))
    end
    buckets, bucket_used, idx, nocover, Offline._fmtknown, idx_n = {}, {}, nil, nil, nil, nil
end

-- many records at once (a helper writing a list): each details file read once
function Offline.fillMany(records, nodesc)
    if not cfg.offline_library then return records end
    local map = index()
    if legacy then -- no small files yet: the library files, read once
        local fill = nodesc and Offline.filler() or nil
        for i = 1, fill and #records or 0 do fill(records[i]) end
        return records
    end
    local by = {}
    for i = 1, #records do
        local id = records[i].bookorbit_id
        if id ~= nil and map[tostring(id)] then
            local k = bucketOf(id)
            by[k] = by[k] or {}
            by[k][#by[k] + 1] = records[i]
        end
    end
    for k, recs in pairs(by) do
        local b = {}
        local f = io.open(bucketPath(k), "r")
        if f then
            for line in f:lines() do
                local e = Offline.parse(line)
                if e then b[e.id] = e end
            end
            f:close()
        end
        for j = 1, #recs do
            local e = b[tostring(recs[j].bookorbit_id)]
            if e then Offline.fillFrom(recs[j], e, nodesc) end
        end
    end
    return records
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

-- test 29: list records go without the description (shelves don't show it; the Book Page
-- and Book Description read it from the saved details): nodesc
function Offline.fill(rec, nodesc)
    if type(rec) ~= "table" then return rec end
    local e = Offline.entry(rec.bookorbit_id)
    if not e then return Offline.unfill(rec) end
    return Offline.fillFrom(rec, e, nodesc)
end
function Offline.fillFrom(rec, e, nodesc)
    local f = filledOf(rec) or {}
    local function set(k, v)
        if v == nil then return end
        if rec[k] == nil or rec[k] == "" or f[k] then rec[k] = v; f[k] = true end
    end
    if not nodesc then set("description", e.d) end
    if e.p and e.p > 0 then set("pages", e.p); set("page_count", e.p) end
    set("published", e.pub)
    set("lang", e.lang)
    set("publisher", e.publisher)
    set("fmt", e.fmt); set("fsize", e.fsize)
    -- test 39: What Counts As A Genre
    local eg = O.Genres and O.Genres.pick and O.Genres.pick(e.g) or e.g
    -- test53: saved details win over genres already on the record. The
    -- bookorbit_filled flag is dropped from stored lists, so the old
    -- "only when empty/filled" rule kept pre-pick genres through every
    -- rewrite and What Counts totals never changed.
    if #e.g > 0 then rec.genres = eg; f.genres = true end
    rec.bookorbit_filled = next(f) and f or nil
    rec.bookorbit_saved = true
    return rec
end

-- size on the device: the details files plus the covers.
-- test 31 (TK's log, Dec 14: tapping Offline Library froze the Kobo for 118.8 s; the covers'
-- sizes were looked up one file at a time, 14,000 of them, ~124 s when the files aren't in
-- the Kobo's memory, as the boot scan showed): the covers' total is kept (on disk too) and
-- shown at once; a recount runs in the background, 40 files every 0.3 s, never while a save
-- runs (each saved cover is added as it lands instead) and only when the folder changed
local SIZE_KEY = "orbitshelf_offline_cover_bytes"
local cover_bytes, cover_n, cover_mtime, cover_scan, cover_dirty
local size_watchers = {} -- test 51: menu rows waiting on a fresh size count
local function sizeCounted()
    local w = size_watchers size_watchers = {}
    for i = 1, #w do pcall(w[i]) end
end
local function coverDir() return require("datastorage"):getDataDir() .. "/cache/bookorbit" end
local function saveRunning() return O.Genres and O.Genres.running and O.Genres.full end
-- 0.2d: low free memory may pause/defer the sliced count, never
-- forever. After 120 s continuously low it gives up: the last
-- known size stays on show (or unknown, never a partial count), the
-- waiting rows are told so the display settles, and the existing
-- 10 min backoff keeps the next menu open from restarting it at once.
-- (on O, not a local: this file sits at Lua's 200-local limit)
function O._coverScanGiveUp(free_kb, paused_s, counted)
    cover_scan, cover_dirty = nil, true
    O._cover_scan_failed_at = os.time()
    O._cover_scan_low_since = nil
    sizeCounted() -- watchers must not hang on a give-up either
end

local function loadCoverSize()
    if cover_bytes ~= nil then return end
    local v = O.kept and O.kept:readSetting(SIZE_KEY)
    if type(v) == "table" and tonumber(v.bytes) then
        cover_bytes, cover_n, cover_mtime = tonumber(v.bytes), tonumber(v.n) or 0, tonumber(v.mtime)
    end
end

local function startCoverScan()
    -- test 40 (TK's log Dec 18: the size count read the same covers a delete was removing, 352 s
    -- beside its 241 s): not while a delete runs; asked again when it ends (sizeChanged)
    if cover_scan or saveRunning() or O.offline_deleting then
        if O.offline_deleting then cover_dirty = true end
        return
    end
    -- test54 (coversize helper 119 s starved a tap 14 s; screen-held 4129 ms):
    -- never beside a merge/genre rewrite or another helper, and a known total
    -- younger than 10 min is reused instead of recounting 14k files again.
    loadCoverSize()
    -- test62: a timed-out count backs off instead of restarting
    -- beside the next menu open (the helper ran over a minute
    -- under memory pressure and blocked hand-back)
    -- Bear test62 audit HIGH2: failure sets cover_dirty, so gating
    -- the backoff on "not cover_dirty" made it dead code and the
    -- timed-out count restarted beside the next menu open. The
    -- backoff now holds regardless; a success or Delete All clears it.
    if O._cover_scan_failed_at
            and os.time() - O._cover_scan_failed_at < 600 then
        if cfg.diagnostics then
            logger.info(TAG, string.format(
                "tracer: coversize backoff holds, failed %d s ago, dirty=%s",
                os.time() - O._cover_scan_failed_at, tostring(cover_dirty)))
        end
        return
    end
    if cover_bytes ~= nil and O._cover_scan_at
            and os.time() - O._cover_scan_at < 600 and not cover_dirty then
        if cfg.diagnostics then
            logger.info(TAG, "diag: offline size: recent count reused, no coversize helper")
        end
        return
    end
    -- Bear test61 audit: hand-back still waits beside this helper,
    -- so do not start it under memory pressure at all (it only
    -- feeds a size display; the feature is kept, the scan waits)
    local free_kb = O.Genres and O.Genres.memFreeKB and O.Genres.memFreeKB()
    if free_kb and free_kb < 80 * 1024 then
        cover_dirty = true
        -- 0.2d: the deferral is bounded too, not a 60 s retry forever
        O._cover_scan_low_since = O._cover_scan_low_since or os.time()
        if os.time() - O._cover_scan_low_since >= 120 then
            O._coverScanGiveUp(free_kb, os.time() - O._cover_scan_low_since, 0)
            return
        end
        if cfg.diagnostics then
            logger.info(TAG, string.format(
                "tracer: coversize deferred low-free %.0f MB, defer_already_scheduled=%s",
                free_kb / 1024, tostring(O._cover_scan_defer_scheduled or false)))
        end
        if not O._cover_scan_defer_scheduled then
            O._cover_scan_defer_scheduled = true
            -- Bear revised2: a throwing scheduleIn must not stick the flag
            local okS = pcall(UIManager.scheduleIn, UIManager, 60, function()
                O._cover_scan_defer_scheduled = nil
                if cover_dirty and not cover_scan and not saveRunning() then startCoverScan() end
            end)
            if not okS then O._cover_scan_defer_scheduled = nil end
        end
        return
    end
    O._cover_scan_low_since = nil -- free memory recovered: the bound is continuous-low only
    if (O.merging or 0) > 0 or (O.Genres and O.Genres.running)
            or (O.helpersAlive and O.helpersAlive()) then
        cover_dirty = true
        if cfg.diagnostics then
            logger.info(TAG, "diag: offline size count deferred (merge/helper running)")
        end
        if not O._cover_scan_defer_scheduled then
            O._cover_scan_defer_scheduled = true
            local okS = pcall(UIManager.scheduleIn, UIManager, 30, function()
                O._cover_scan_defer_scheduled = nil
                if cover_dirty and not cover_scan and not saveRunning() then startCoverScan() end
            end)
            if not okS then O._cover_scan_defer_scheduled = nil end
        end
        return
    end
    local d = coverDir()
    if lfs.attributes(d, "mode") ~= "directory" then
        cover_bytes, cover_n, cover_mtime, cover_dirty = 0, 0, nil, false
        sizeCounted()
        return
    end
    -- test 35 (TK's log, Dec 16: the recount held the screen 1.8 s when it started, opening a
    -- folder of 14,000 covers): counted in a background helper when there is one
    -- test63 (revised8 log, Bear audit): the forked coversize helper
    -- held ~164 MB of its own, hit its 60 s bound twice without
    -- finishing, and blocked memory hand-back the whole time. The
    -- count now runs in short in-process slices below (no fork, no
    -- extra process memory, progress logged, hand-back not held).
    if false and O.listHelper and (not O.canFork or O.canFork()) then
        local hs = { helper = true }
        cover_scan = hs
        local t0 = O.perfNow and O.perfNow()
        local mtime = lfs.attributes(d, "modification")
        local ok = O.listHelper("coversize", function()
            -- test54: lowest priority + yield slices, so counting covers
            -- cannot starve taps/screen (helper churn / IO thrash)
            pcall(function()
                local f = io.open("/proc/self/stat", "r")
                local pid = f and (f:read("*a") or ""):match("^(%d+)")
                if f then f:close() end
                if pid then
                    os.execute("renice 10 -p " .. pid .. " >/dev/null 2>&1; "
                        .. "ionice -c3 -p " .. pid .. " >/dev/null 2>&1")
                end
            end)
            local bytes, n, seen = 0, 0, 0
            for name in lfs.dir(d) do
                seen = seen + 1
                if seen % 250 == 0 then os.execute("sleep 0.05") end
                if name:match("^%d+_%d+%.jpg$") then
                    bytes = bytes + (lfs.attributes(d .. "/" .. name, "size") or 0)
                    n = n + 1
                end
            end
            return { bytes = bytes, n = n }
        end, function(res)
            if cover_scan ~= hs then return end
            cover_scan = nil
            if type(res) ~= "table" then
                cover_dirty = true
                O._cover_scan_failed_at = os.time()
                sizeCounted() -- watchers must not hang on a failure
                if cfg.diagnostics then
                    logger.info(TAG, "diag: offline size count did not finish; backing off 10 min")
                end
                return
            end
            cover_bytes, cover_n, cover_mtime, cover_dirty = tonumber(res.bytes) or 0, tonumber(res.n) or 0, mtime, false
            O._cover_scan_failed_at = nil
            O._cover_scan_at = os.time()
            sizeCounted()
            O.kept:saveSetting(SIZE_KEY, { bytes = cover_bytes, n = cover_n, mtime = mtime })
            if cfg.diagnostics then
                logger.info(TAG, string.format("diag: offline size counted (helper): %d covers, %.1f MB, %.1f s",
                    cover_n, cover_bytes / 1048576, (O.perfNow and t0) and (O.perfNow() - t0) / 1000 or 0))
            end
        end, 60) -- test62 revised (Bear audit): 60 s bound, tens of seconds; it only feeds a size display
        if ok then return end
        cover_scan = nil
    end
    local iter, dobj = lfs.dir(d)
    local t0 = O.perfNow and O.perfNow()
    if cfg.diagnostics then
        logger.info(TAG, "tracer: coversize count started (sliced, in-process)")
    end
    local s = { d = d, iter = iter, dobj = dobj, bytes = 0, n = 0, ticks = 0,
        mtime = lfs.attributes(d, "modification") }
    cover_scan = s
    local function step()
        if cover_scan ~= s then return end
        if saveRunning() or O.offline_deleting then -- a save adds covers itself: start again after it
            cover_scan, cover_dirty = nil, true
            return
        end
        -- Bear test63 audit: pause the sliced count under memory
        -- pressure instead of adding IO beside paging
        local free_kb = O.Genres and O.Genres.memFreeKB and O.Genres.memFreeKB()
        if free_kb and free_kb < 60 * 1024 then
            -- 0.2d: bounded pause. Continuously low this long, the
            -- count gives up instead of rescheduling every 5 s forever;
            -- a slice that runs resets the clock below.
            s.paused_since = s.paused_since or os.time()
            if os.time() - s.paused_since >= 120 then
                O._coverScanGiveUp(free_kb, os.time() - s.paused_since, s.n)
                return
            end
            if cfg.diagnostics and not s.paused_low then
                s.paused_low = true
                logger.info(TAG, string.format(
                    "tracer: coversize paused low-free %.0f MB at %d covers",
                    free_kb / 1024, s.n))
            end
            UIManager:scheduleIn(5, step)
            return
        end
        s.paused_low, s.paused_since = nil, nil
        s.ticks = s.ticks + 1
        -- test 32 (TK's log, Dec 15: 40 files took ~300 ms a slice on cold files, so the recount
        -- held the screen half the time for 137 s): a slice ends after about 25 ms
        local started = O.perfNow and O.perfNow() or 0
        for _i = 1, 400 do
            if _i > 1 and _i % 20 == 0 and O.perfNow and O.perfNow() - started > 25 then break end
            local name = s.iter(s.dobj)
            if not name then
                cover_bytes, cover_n, cover_mtime, cover_dirty, cover_scan = s.bytes, s.n, s.mtime, false, nil
                O._cover_scan_failed_at = nil -- Bear revised audit: inline success clears the backoff too
                O._cover_scan_at = os.time()
                sizeCounted()
                O.kept:saveSetting(SIZE_KEY, { bytes = s.bytes, n = s.n, mtime = s.mtime })
                if cfg.diagnostics then
                    logger.info(TAG, string.format("tracer: coversize finished: %d covers, %.1f MB, %d slices, %.1f s",
                        s.n, s.bytes / 1048576, s.ticks, (O.perfNow and t0) and (O.perfNow() - t0) / 1000 or 0))
                end
                return
            end
            if name:match("^%d+_%d+%.jpg$") then
                s.bytes = s.bytes + (lfs.attributes(s.d .. "/" .. name, "size") or 0)
                s.n = s.n + 1
            end
        end
        if cfg.diagnostics and s.ticks % 20 == 0 then
            logger.info(TAG, string.format(
                "tracer: coversize progress: %d covers counted so far, %d slices",
                s.n, s.ticks))
        end
        UIManager:scheduleIn(0.1, step)
    end
    UIManager:scheduleIn(0.1, step)
end

-- bytes on the device, at once: the last count (a recount starts in the background when the
-- cover folder changed since)
function Offline.size()
    local bytes = 0
    local folders = O.Libs.folders()
    for i = 1, #folders do bytes = bytes + (lfs.attributes(folders[i].path .. "/offline.txt", "size") or 0) end
    loadCoverSize()
    if not cover_scan and not saveRunning() then
        local m = lfs.attributes(coverDir(), "modification")
        if cover_bytes == nil or cover_dirty or m ~= cover_mtime then startCoverScan() end
    end
    return bytes + (cover_bytes or 0)
end
-- "460.1", or "…" while the first count is still running; "—" when
-- no count is known and the last one gave up / failed (0.2d: the
-- display settles on unknown instead of sitting on "…" through the
-- whole backoff; a partial count is never shown as the size)
function Offline.sizeText()
    local bytes = Offline.size()
    if cover_bytes == nil then
        if not cover_scan and O._cover_scan_failed_at
                and os.time() - O._cover_scan_failed_at < 600 then
            return "—"
        end
        return "…"
    end
    return string.format("%.1f", bytes / 1048576)
end
-- a cover that just landed (the save): its size is added, no recount
function Offline.addCover(book_id, cv)
    loadCoverSize()
    if cover_bytes == nil or cover_scan then return end
    local path = BoCovers.path(book_id, cv)
    local sz = path and lfs.attributes(path, "size")
    if sz then cover_bytes, cover_n = cover_bytes + sz, (cover_n or 0) + 1 end
end
-- test 51 (TK's screenshot Dec 28: Delete All done, row still "39 books · 2.4 MB"): a delete
-- invalidates the kept cover total at once and recounts now, not in 30 s; refresh (the menu
-- row) runs again when the recount lands, so the row never sits on the pre-delete size
function Offline.sizeChanged(now, refresh)
    if O.Genres and O.Genres.forgetLeft then O.Genres.forgetLeft() end -- test 34: what is left changed too
    cover_dirty = true
    if refresh then size_watchers[#size_watchers + 1] = refresh end
    if now then
        cover_bytes, cover_n, cover_mtime = nil, nil, nil -- sizeText shows … until counted
        if O.kept then O.kept:delSetting(SIZE_KEY) end
        if not cover_scan and not saveRunning() and not O.offline_deleting then startCoverScan() end
        return
    end
    -- a while after (a save just ended: its helpers and list rewrite first)
    if not O._cover_scan_defer_scheduled then
        O._cover_scan_defer_scheduled = true
        local okS = pcall(UIManager.scheduleIn, UIManager, 30, function()
            O._cover_scan_defer_scheduled = nil
            if cover_dirty and not saveRunning() then startCoverScan() end
        end)
        if not okS then O._cover_scan_defer_scheduled = nil end
    end
end

-- Saved lists (page cache): key -> { t=, items=, total= }
-- In their own file, koreader/orbitshelf-lists.lua (1.2.17). Before, they sat in
-- KOReader's settings, so every settings save, by any plugin, rewrote all of them.
-- Written when KOReader saves its settings (sleep, closing a book, exit) and only when
-- something changed; moved over from the settings once.
local page_cache = {}
-- 2.2.18 test 29: a list of more than BIG_LIST books is kept on disk (orbitshelf_store.lua);
-- its entry here holds only where it is and its book numbers in order
local isBig = Store.isBig
local function entryCount(v)
    if isBig(v) then return tonumber(v.total) or 0 end
    return type(v) == "table" and type(v.items) == "table" and #v.items or 0
end
O.entryCount = entryCount
-- test 19 (TK, Dec 12: "4hr"): without Offline Library, a fetched list is kept this long for
-- Wi-Fi off. Fixed here, not cfg.offline_ttl: that was never a menu setting, and the 6 h every
-- settings file already holds would have kept it at 6 h (the saved value is left alone, unused)
local LIST_TTL = 4 * 3600
O.LIST_TTL = LIST_TTL
-- test 36: saved lists are kept however old while Offline Library is on or anything is saved
-- (only Delete removes them)
function O.keepLists()
    if cfg.offline_library then return true end
    local ok, n = pcall(Offline.count)
    return ok and (tonumber(n) or 0) > 0
end
local CACHE_KEY = "orbitshelf_tweaks_pages_2" -- 1.5.2 - 1.2.16: in KOReader's settings
local OLD_CACHE_KEY = "orbitshelf_tweaks_pages" -- 1.5.1 and older: authors saved as one string
local lists_store, lists_dirty

-- 2.2.17 (TK, Reddit): one file per list in settings/orbitshelf/lists/, and only the lists
-- that changed are written (a library of thousands of books made the single file several MB,
-- written whole on every KOReader settings save). The old orbitshelf-lists.lua is split once.
local written = {} -- list key -> what was last written (when fetched, size, edits)
local function sig(v)
    if isBig(v) then return tostring(v.t) .. ":" .. tostring(v.sig) .. ":" .. v.dir end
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
    if Store.isView(items) then
        ids = items.ids -- a list on disk: its book numbers
    else
        for i = 1, #items do
            local id = type(items[i]) == "table" and items[i].bookorbit_id
            if id then ids[#ids + 1] = id end
        end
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


-- test59 (TK Dec 30, test58: a healthy 14,975 saved list was gone after a
-- refresh + save-build + stopRefresh/reclaim + Wi-Fi-off window, details and
-- covers intact): atomic last-good commit. Every verified big-list commit
-- records the current generation per protected key (title / recently_added /
-- OFF_KEY) plus the previous generation in lists/last-good.txt, written by
-- tmp+rename (Store.dump). A new generation is verified complete
-- (Store.verifyInfo) before any pointer swaps to it; an interrupted or
-- partial refresh/save therefore always leaves the last good list usable
-- offline, and prune keeps both generations. If the saved-list files are
-- lost but the manifest generation is still on disk, it is restored at load;
-- if that is gone too, O.recoverSavedList rebuilds from the views catalog /
-- saved details. Reclaim never touches these pointers.
-- one table for all of it: this file is at Lua's 200-local main-chunk limit, so no new top-level local
Store._lg = { off_key = "offline:libraries", gen = 0, last_commit_at = 0, protected_dirs = {} }
Store._lg.protected_keys = { ["sort=title"] = true, ["sort=recently_added"] = true, [Store._lg.off_key] = true }
function Store._lg.dirName(dir) return tostring(dir or "-"):match("[^/]+$") or tostring(dir or "-") end
O.listDirName = Store._lg.dirName
-- test59 HIGH4: in-progress/resumable folders (merge generation, refresh
-- parts, save-build parts, recovery parts) register here at creation;
-- prune keeps them whatever their wall-clock age (sleep included)
function O.protectDir(dir)
    if type(dir) == "string" then Store._lg.protected_dirs[dir] = os.time() end
end
function O.unprotectDir(dir)
    if type(dir) == "string" then Store._lg.protected_dirs[dir] = nil end
end
function Store._lg.manifestPath()
    local st = listsStore()
    return st and (st.dir .. "/last-good.txt") or nil
end
function Store._lg.slimEntry(e)
    if not isBig(e) then return nil end
    return { t = e.t, total = e.total, dir = e.dir, ids = e.ids, order = e.order,
        sig = e.sig, v = e.v, fmt = e.fmt, lv = e.lv, libs = e.libs,
        full_t = e.full_t, patches = e.patches }
end
function Store._lg.readManifest()
    if Store._lg.manifest then return Store._lg.manifest end
    Store._lg.manifest = { v = 1, gen = 0, entries = {}, prev = {} }
    local path = Store._lg.manifestPath()
    local m = path and Store.load(path) or nil
    if type(m) == "table" and type(m.entries) == "table" then
        Store._lg.manifest = m
        Store._lg.manifest.prev = type(m.prev) == "table" and m.prev or {}
        Store._lg.gen = tonumber(m.gen) or 0
    end
    return Store._lg.manifest
end
-- record the protected entries now in page_cache as the last-good generation.
-- Entries for keys not currently loaded are kept (a Library switch or reclaim
-- must not erase the last good pointer); only an explicit delete clears them
-- (O.manifestClear). Refuses to write an empty manifest over a good one.
function Store._lg.writeManifest(why)
    local path = Store._lg.manifestPath()
    if not path then return false end
    local m = Store._lg.readManifest()
    local entries, prev = {}, {}
    for k, e in pairs(m.entries) do entries[k] = e end
    for k, e in pairs(m.prev or {}) do prev[k] = e end
    local any = false
    for k in pairs(Store._lg.protected_keys) do
        local e = Store._lg.slimEntry(page_cache[k])
        if e then
            any = true
            local old = entries[k]
            if old and old.dir ~= e.dir then prev[k] = old end -- one generation back
            entries[k] = e
            -- test62 (log analysis: prev stuck at 163 books under a
            -- 14,975 current list): a far-smaller previous pointer
            -- is a different scope or a partial list, never a safe
            -- fallback for this generation; drop it so restore
            -- cannot resurrect it and prune can let its folder go
            if prev[k] and (tonumber(e.total) or 0) >= 2000
                    and (tonumber(prev[k].total) or 0) < (tonumber(e.total) or 0) * 0.5 then
                if cfg.diagnostics then
                    logger.info(TAG, string.format(
                        "diag: manifest: previous %s pointer dropped (%d books under a %d-book list)",
                        k, tonumber(prev[k].total) or 0, tonumber(e.total) or 0))
                end
                prev[k] = nil
            end
            Store._lg.protected_dirs[e.dir] = os.time()
        end
    end
    if not any and next(entries) == nil then return false end
    -- test61: only keys explicitly deleted may empty the manifest;
    -- clearing one key must not unprotect the others
    local all_deleted = O._lists_deleted == true
    if not all_deleted and type(O._lists_deleted_keys) == "table" then
        all_deleted = next(entries) ~= nil
        for k in pairs(entries) do
            if not O._lists_deleted_keys[k] then all_deleted = false break end
        end
    end
    if not any and not all_deleted then
        if cfg.diagnostics then
            logger.info(TAG, "diag: manifest: refusing to overwrite last-good with an empty set (", tostring(why), ")")
        end
        return false
    end
    Store._lg.gen = Store._lg.gen + 1
    Store._lg.manifest = { v = 1, gen = Store._lg.gen, at = os.time(), entries = entries, prev = prev }
    local ok = Store.dump(path, Store._lg.manifest)
    if ok then Store._lg.last_commit_at = os.time() end
    if cfg.diagnostics then
        local parts = {}
        for k in pairs(Store._lg.protected_keys) do
            local e = entries[k]
            if e then parts[#parts + 1] = string.format("%s=%d@%s", k, tonumber(e.total) or 0, Store._lg.dirName(e.dir)) end
        end
        table.sort(parts)
        local prev_parts = {}
        for k, e in pairs(prev) do
            if type(e) == "table" then prev_parts[#prev_parts + 1] = string.format("%s=%d@%s", k, tonumber(e.total) or 0, Store._lg.dirName(e.dir)) end
        end
        table.sort(prev_parts)
        logger.info(TAG, string.format("diag: manifest gen %d (%s): %s%s", Store._lg.gen, tostring(why),
            table.concat(parts, " "), #prev_parts > 0 and (" prev: " .. table.concat(prev_parts, " ")) or ""))
    end
    return ok
end
O.writeListManifest = Store._lg.writeManifest
-- explicit delete only (Delete All / forget the offline list / clear lists):
-- the last-good pointers go with the lists they name, so recovery can never
-- resurrect deleted content. key nil clears every protected key.
function O.manifestClear(key)
    local m = Store._lg.readManifest()
    if key then
        m.entries[key], m.prev[key] = nil, nil
    else
        m.entries, m.prev = {}, {}
    end
    if key then
        O._lists_deleted_keys = O._lists_deleted_keys or {}
        O._lists_deleted_keys[key] = true
    else
        O._lists_deleted = true
        O._lists_deleted_keys = nil
    end
    local path = Store._lg.manifestPath()
    if path then Store.dump(path, m) end
    if cfg.diagnostics then
        logger.info(TAG, "diag: manifest cleared", key and ("for " .. key) or "(all protected lists, explicit delete)")
    end
end
function Store._lg.manifestDirs()
    local m, out = Store._lg.readManifest(), {}
    for _k, e in pairs(m.entries) do if type(e) == "table" and e.dir then out[e.dir] = true end end
    for _k, e in pairs(m.prev or {}) do if type(e) == "table" and e.dir then out[e.dir] = true end end
    return out
end
-- restore protected entries from the manifest when the saved-list files lost
-- them (or point at a folder that is gone). Verified complete first; a
-- manifest entry whose folder is gone falls back to the previous generation.
function Store._lg.restoreManifest()
    local m = Store._lg.readManifest()
    local restored = 0
    for k in pairs(Store._lg.protected_keys) do
        local cur = page_cache[k]
        local cur_ok = isBig(cur) and O.lfs.attributes(cur.dir, "mode") == "directory"
        if not cur_ok then
            for _i, e in ipairs({ m.entries[k], (m.prev or {})[k] }) do
                -- Bear test61 audit: prev is one generation back and
                -- is only tried after the current entry fails, never
                -- preferred over it; a far-smaller prev (163 under
                -- 14,975) is not a rollback for this generation
                if _i == 2 and type(e) == "table" and type(m.entries[k]) == "table"
                        and (tonumber(m.entries[k].total) or 0) >= 2000
                        and ((tonumber(e.total) or 0) < (tonumber(m.entries[k].total) or 0) * 0.5
                            or (tonumber(e.total) or 0) > (tonumber(m.entries[k].total) or 0) * 2) then
                    if cfg.diagnostics then
                        logger.info(TAG, string.format(
                            "diag: manifest previous %s not restored (%d books under a %d-book current entry; not a rollback)",
                            k, tonumber(e.total) or 0, tonumber(m.entries[k].total) or 0))
                    end
                    break
                end
                -- test60 temp cache: with no saved offline details, a
                -- manifest generation older than LIST_TTL is expired
                -- temp cache and is not restored at serve/load time
                local okC, details_n = pcall(Offline.count)
                local temp_expired = not (okC and (tonumber(details_n) or 0) > 0)
                    and type(e) == "table"
                    and os.time() - (tonumber(e.t) or 0) >= LIST_TTL
                if temp_expired and cfg.diagnostics then
                    logger.info(TAG, string.format(
                        "diag: manifest entry %s not restored: temp cache expired (%d books @%s, no offline details)",
                        k, tonumber(e.total) or 0, Store._lg.dirName(e.dir)))
                end
                if not temp_expired and type(e) == "table" and e.dir and e.dir ~= (cur and cur.dir) then
                    local ok, why = Store.verifyInfo(e)
                    if ok then
                        page_cache[k] = e
                        Store._lg.protected_dirs[e.dir] = os.time()
                        restored = restored + 1
                        if cfg.diagnostics then
                            logger.info(TAG, string.format(
                                "diag: recovered saved list %s from last-good Store._lg.manifest gen %d: %d books @%s",
                                k, Store._lg.gen, tonumber(e.total) or 0, Store._lg.dirName(e.dir)))
                        end
                        break
                    elseif cfg.diagnostics then
                        logger.info(TAG, string.format(
                            "diag: manifest entry %s @%s not usable (%s); trying previous generation",
                            k, Store._lg.dirName(e.dir), tostring(why)))
                    end
                end
            end
        end
    end
    if restored > 0 then lists_dirty = true end
    return restored
end
O.restoreListManifest = Store._lg.restoreManifest
function Store._lg.savedListInventory()
    local parts, big, small = {}, 0, 0
    for k, v in pairs(page_cache) do
        if isBig(v) then
            big = big + 1
            if Store._lg.protected_keys[k] then
                parts[#parts + 1] = string.format("%s=%d@%s", k, tonumber(v.total) or 0, Store._lg.dirName(v.dir))
            end
        elseif type(v) == "table" then small = small + 1 end
    end
    table.sort(parts)
    return big, small, table.concat(parts, " ")
end
O.savedListInventory = Store._lg.savedListInventory

-- lists saved whole by 2.2.17 - test 28 (one file of thousands of books) are put on disk the
-- new way by a helper after start (O.convertLists, below)
local LEGACY_MAX = 512 * 1024
local BIG_LIST = 2000
local to_convert = {}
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
                    local path = dir .. "/" .. name
                    -- test 29: a list saved whole before (thousands of books, MBs): not read
                    -- here; a helper puts it on disk the new way and hands back its entry
                    if name:match("%.lua$") and (O.lfs.attributes(path, "size") or 0) > LEGACY_MAX then
                        to_convert[#to_convert + 1] = path
                    elseif name:match("%.lua$") then
                        local okO, f = pcall(st.LS.open, st.LS, path)
                        local k, v = okO and f and f:readSetting("key"), okO and f and f:readSetting("data")
                        if type(k) == "string" and type(v) == "table" then
                            if type(v.items) == "table" and #v.items > BIG_LIST then
                                to_convert[#to_convert + 1] = path
                            else
                                saved = saved or {}
                                saved[k] = v
                                written[k], at[k] = sig(v), path
                            end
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
        -- an empty list saved from a failed fetch must not hide the shelf; test 17 (TK): lists
        -- past the 4 hours (Offline Library off) go now, not at the next save, so they never
        -- sit in memory
        local now, ttl, gone = os.time(), LIST_TTL, 0
        local keep = O.keepLists()
        for k, v in pairs(page_cache) do
            if entryCount(v) == 0 or (isBig(v) and O.lfs.attributes(v.dir, "mode") ~= "directory") then
                if isBig(v) and cfg.diagnostics then
                    logger.info(TAG, string.format(
                        "diag: saved list %s dropped at load: %d books @%s (folder %s); manifest recovery next",
                        k, tonumber(v.total) or 0, Store._lg.dirName(v.dir),
                        O.lfs.attributes(v.dir, "mode") == "directory" and "present but empty" or "gone"))
                end
                page_cache[k] = nil
            elseif not keep and (type(v.t) ~= "number" or now - v.t >= ttl) then
                page_cache[k], gone = nil, gone + 1
            end
        end
        if gone > 0 then
            lists_dirty = true
            if cfg.diagnostics then logger.info(TAG, "diag: start: " .. gone .. " list(s) older than "
                .. math.floor(ttl / 3600) .. " h dropped") end
        end
        -- test 37 (TK's log Dec 17): once, and only with nothing saved offline, the shelf lists
        -- go (shown now and set aside): a list that landed after a Library switch could hold
        -- another library's books. They're fetched again with Wi-Fi.
        if not O.kept:readSetting("orbitshelf_t37_lists") then
            O.kept:saveSetting("orbitshelf_t37_lists", true)
            local okN, n = pcall(Offline.count)
            if okN and (tonumber(n) or 0) == 0 then
                local dropped = 0
                for k in pairs(page_cache) do page_cache[k], dropped = nil, dropped + 1 end
                lists_dirty = true
                UIManager:scheduleIn(2, function()
                    -- test62: honour the return (false = retrying)
                    if O.clearParkedLists then
                        local okC, cleared = pcall(O.clearParkedLists)
                        if not (okC and cleared == true) and cfg.diagnostics then
                            logger.info(TAG, "diag: start: set-aside lists not cleared yet; retry scheduled")
                        end
                    end
                end)
                if cfg.diagnostics then logger.info(TAG, "diag: start: " .. dropped .. " shelf list(s) dropped once (test 37: fetched again)") end
            end
        end
        -- which books are in which library (moving up from 2.2.16: before any build runs)
        for k, v in pairs(page_cache) do
            if isBig(v) then noteLibrary(k, Store.view(v), v.total) else noteLibrary(k, v.items, v.total) end
            for id, p in pairs(isBig(v) and type(v.patches) == "table" and v.patches or {}) do Store.patches[id] = p end
        end
    end
    -- test59: last-good manifest restore + recovery scheduling. Runs even
    -- when no saved-list file loaded at all (the test58 restart state:
    -- saved lists 0, offline details 14,975).
    pcall(O.recoverDetailsIndex)
    pcall(Store._lg.restoreManifest)
    -- revised test59: the startup inventory is diagnostics only; it must
    -- never stop the plugin loading (a duplicated Store._lg segment here
    -- did exactly that on TK's device when a protected list was present)
    local ok_inv, big_n, small_n, inv = pcall(Store._lg.savedListInventory)
    if not ok_inv then big_n, small_n, inv = 0, 0, "inventory failed: " .. tostring(big_n) end
    if cfg.diagnostics then
        logger.info(TAG, string.format(
            "diag: saved lists at load: %d on disk, %d in memory; %s; manifest gen %d",
            big_n, small_n, inv ~= "" and inv or "no protected list", Store._lg.gen))
    end
    if not (isBig(page_cache["sort=title"]) or isBig(page_cache[Store._lg.off_key])) then
        local okC, n = pcall(Offline.count)
        if okC and (tonumber(n) or 0) > 0 and cfg.offline_library then
            if cfg.diagnostics then
                logger.info(TAG, string.format(
                    "diag: no saved list but %d offline details present: recovery from details scheduled", n))
            end
            UIManager:scheduleIn(5, function()
                if O.recoverSavedList then pcall(O.recoverSavedList, "load: details present, no saved list") end
            end)
        end
    end
end
loadPageCache()

-- 2.2.18 test 29: a job on a list in a background copy of KOReader (the lists on disk are
-- written there, so KOReader never holds them). The result comes back in a small file.
-- Ended with KOReader (Genres.killAll ends O.list_writers). Without helpers: run here.
local helper_n = 0
local function listHelper(name, child_fn, done, max_s, _alloc_try, _purge_gen)
    -- test59 CRIT1: alloc-wait retries and landings from before a Delete
    -- All are dropped, never resurrected
    local purge_gen = _purge_gen or (O._purge_gen or 0)
    if purge_gen ~= (O._purge_gen or 0) then
        if cfg.diagnostics then
            logger.info(TAG, "diag: helper", tostring(name), "dropped: started before Delete All (purge gen", purge_gen, ")")
        end
        UIManager:nextTick(function() pcall(done, nil) end)
        return false
    end
    local okU, util = pcall(require, "ffi/util")
    helper_n = helper_n + 1
    local out = Store.root() .. string.format("/.%s-%d-%d.res", name, os.time(), helper_n)
    if not (okU and util.runInSubProcess and (not O.canFork or O.canFork())) then
        if name == "prune" then
            -- HIGH12: prune is optional; never run it whole on the UI thread
            if cfg.diagnostics then logger.info(TAG, "diag: prune skipped: no helper available (not run inline)") end
            UIManager:nextTick(function() pcall(done, nil) end)
            return false
        end
        local okR, res = pcall(child_fn)
        if not okR then logger.warn(TAG, "list job", name, "failed:", tostring(res)) end
        done(okR and res or nil)
        return true
    end
    -- test58 alloc guard: same 60 MB floor as runWorker (Dec 30 crash);
    -- wait up to a minute for memory, then fail as an ended helper
    local free = O.Genres and O.Genres.memFreeKB and O.Genres.memFreeKB()
    -- test58 Bear order2: no list helper beside a running worker under 110 MB
    if free and free < 110 * 1024 and ((O.Genres and O.Genres.jobs and next(O.Genres.jobs) ~= nil)
            or (O.list_writers and next(O.list_writers) ~= nil)) then
        _alloc_try = (_alloc_try or 0) + 1
        if _alloc_try > 24 then
            if cfg.diagnostics then
                logger.info(TAG, "diag: helper cap: list helper", tostring(name),
                    "not started beside a running worker")
            end
            UIManager:nextTick(function() pcall(done, nil) end)
            return false
        end
        UIManager:scheduleIn(5, function()
            listHelper(name, child_fn, done, max_s, _alloc_try, purge_gen)
        end)
        return true
    end
    if free and free < 60 * 1024 then
        _alloc_try = (_alloc_try or 0) + 1
        if _alloc_try > 12 then
            if cfg.diagnostics then
                logger.info(TAG, string.format(
                    "diag: alloc guard: list helper %s not started, only %.0f MB free",
                    tostring(name), free / 1024))
            end
            UIManager:nextTick(function() pcall(done, nil) end)
            return false
        end
        if _alloc_try == 1 and cfg.diagnostics then
            logger.info(TAG, string.format(
                "diag: alloc guard: list helper %s waits, only %.0f MB free",
                tostring(name), free / 1024))
        end
        UIManager:scheduleIn(5, function()
            listHelper(name, child_fn, done, max_s, _alloc_try, purge_gen)
        end)
        return true
    end
    -- test 47 (outside audits): KOReader cleans up once just before the copy (when no other
    -- helper is running), so the helper starts from the smallest memory it can
    -- test66 (Bear test64: 565 helper starts, slow timers 25-42 s per
    -- 60 s): a full collectgarbage on the UI thread before every fork
    -- made back-to-back merge steps pay a full GC each. Coalesce a
    -- burst: collect only when 20 s passed or Lua grew 16 MB since
    -- the last pre-fork collect. The child stops its own GC either
    -- way; the growth bound caps what it inherits uncollected.
    if not (O.helpersAlive and O.helpersAlive()) then
        local lua_kb = collectgarbage("count")
        if not O._helper_gc_at or os.time() - O._helper_gc_at >= 20
                or lua_kb - (O._helper_gc_kb or 0) >= 16 * 1024 then
            collectgarbage()
            O._helper_gc_at, O._helper_gc_kb = os.time(), collectgarbage("count")
        else
            O._helper_gc_skipped = (O._helper_gc_skipped or 0) + 1
        end
    end
    local okF, pid = pcall(util.runInSubProcess, function()
        -- the helper never cleans up (that would touch every page it shares with KOReader
        -- and the Kobo would copy them all); its work is written to keep little
        collectgarbage("stop")
        pcall(function()
            local f = io.open("/proc/self/oom_score_adj", "w")
            if f then f:write("800") f:close() end
        end)
        local okR, res = pcall(child_fn)
        -- test 47: its peak memory, for the diagnostics
        local vm
        pcall(function()
            local f = io.open("/proc/self/status", "r")
            if not f then return end
            local st = f:read("*a") f:close()
            vm = { hwm = tonumber(st:match("VmHWM:%s*(%d+)")), rss = tonumber(st:match("VmRSS:%s*(%d+)")) }
        end)
        if okR and res ~= nil then
            if type(res) == "table" then res._vm = vm end
            Store.dump(out, res)
        end
        if not okR then Store.dump(out, { err = tostring(res), _vm = vm }) end
        pcall(os.execute, "sync")
    end)
    if not (okF and pid) then
        -- test 47 (outside audits: Building… stayed up and the build stayed marked as
        -- running): the caller is told nothing was made, as if the helper had ended
        logger.warn(TAG, "list job", name, "couldn't start a helper:", tostring(pid))
        UIManager:nextTick(function() pcall(done, nil) end)
        return false
    end
    O.list_writers = O.list_writers or {}
    -- test 37: by its kind, so a Library switch only ends the list writers (TK's log Dec 17: it
    -- ended the cover delete too, and the menu stayed greyed out until a restart)
    O.list_writers[pid] = name
    -- test66: session helper starts by name (Bear test64 counted 565;
    -- the per-helper lines alone never totalled them)
    O._helper_starts = O._helper_starts or {}
    O._helper_starts[name] = (O._helper_starts[name] or 0) + 1
    O._helper_starts_total = (O._helper_starts_total or 0) + 1
    if cfg.diagnostics then
        logger.info(TAG, string.format(
            "diag: helper %s started (pid %s, bound %d s)",
            tostring(name), tostring(pid), max_s or 600))
    end
    local t0 = os.time()
    local ticks, awake_s, poll_s = 0, 0, 0.05
    local function reap()
        if O.list_writers[pid] == nil then
            -- ended from outside (KOReader quitting, a Library switch): still told, so nothing
            -- waits on it for ever
            if cfg.diagnostics then logger.info(TAG, "diag: helper " .. tostring(name) .. " was ended before it finished") end
            os.remove(out)
            if O.Genres and O.Genres.reapLater then O.Genres.reapLater(pid) end -- (collected, not left behind)
            pcall(done, nil)
            return
        end
        if not util.isSubProcessDone(pid) then
            -- test 47: the limit in real seconds of running (KOReader's clock stops in sleep),
            -- checked every second at first, then every 3 s
            ticks = ticks + 1
            awake_s = awake_s + poll_s
            local ran = os.time() - t0
            -- test62: coversize bounds on wall time alone (its
            -- ticks run at 3 s intervals, so the tick count made
            -- the bound three times longer than named)
            -- test67 revised (Bear supplement): fast early polls
            -- made tick count reach the bound in seconds, so a
            -- short bound was tick-gated, not second-gated. The
            -- awake-seconds estimate (poll intervals summed, sleep
            -- excluded) is the second gate now, not tick count.
            if (awake_s > (max_s or 600) and ran > (max_s or 600))
                    or (name == "coversize" and ran > (max_s or 600)) then
                if cfg.diagnostics then
                    logger.info(TAG, string.format(
                        "diag: helper %s stopped at its %d s bound (ran %d s)",
                        tostring(name), max_s or 600, ran))
                end
                pcall(util.terminateSubProcess, pid)
                pcall(util.isSubProcessDone, pid) -- (collected, not left as a zombie)
                O.list_writers[pid] = nil
                os.remove(out)
                if O.helperEnded then pcall(O.helperEnded) end
                done(nil)
                return
            end
            -- test67 (Bear residual poll): 0.4 s early ticks made
            -- every merge step wait out a poll tick (residual
            -- 270-1,053 ms even on 11-book lists). Poll fast while
            -- the helper is young, then back off; the bound still
            -- needs real seconds (ran), so tick rate cannot stop
            -- a helper early.
            poll_s = ticks < 20 and 0.1 or (ticks < 40 and 0.5 or 3)
            UIManager:scheduleIn(poll_s, reap)
            return
        end
        O.list_writers[pid] = nil
        local res = Store.load(out)
        os.remove(out)
        if type(res) == "table" and type(res._vm) == "table" and cfg.diagnostics then
            logger.info(TAG, string.format("diag: helper %s: peak %.1f MB, at the end %.1f MB (%d s)", name,
                (res._vm.hwm or 0) / 1024, (res._vm.rss or 0) / 1024, os.time() - t0))
        end
        if type(res) == "table" and res.err then
            logger.warn(TAG, "list job", name, "failed:", res.err)
            res = nil
        end
        if O.helperEnded then pcall(O.helperEnded) end
        if purge_gen ~= (O._purge_gen or 0) then
            if cfg.diagnostics then
                logger.info(TAG, "diag: helper", tostring(name), "result dropped: Delete All ran meanwhile")
            end
            done(nil)
            return
        end
        done(res)
    end
    UIManager:scheduleIn(0.05, reap) -- test67: first reap fast (see poll note)
    return true
end
O.listHelper = listHelper

-- test 48: a list put together from others in steps, one short helper each (orbitshelf_store.lua,
-- mergeBegin): done(info), or done(nil, why). A step waits for MERGE_FREE_KB free, 2 min at
-- most, then the list stays as it was ("memory"). A Library switch or quitting ends it.
local MERGE_FREE_KB = 65 * 1024
O.list_gen = 0
-- test59 single-flight: merges (refresh landing, save-build parts, genre
-- rewrite, combine/split/subset, quick update) never run beside each other;
-- a second merge queues FIFO and starts when the running one finishes.
-- Callers already sequence their own merges, so the queue only ever holds
-- work from a different writer that collided (the test58 loss window).
Store._lg.merge_queue = {}
Store._lg.merge_gen = 0
local mergeLists -- queue wrapper below; the worker is Store._lg.mergeListsNow (no new main local: 200 limit)
Store._lg.mergeListsNow = function(name, srcs, rsrcs, opts, done, state)
    opts = type(opts) == "table" and opts or {}
    -- test61 revised (Bear HIGH, merge queue wedge residual): every step
    -- that can throw -- mergeBegin, the cancelled predicate, the
    -- memory wait, the helper start, the step body -- ends this
    -- merge through finish(), which releases the queue exactly
    -- once. A throw anywhere must not strand the merges behind it
    -- or leave O.merging raised.
    local function drainQueue()
        local nxt = table.remove(Store._lg.merge_queue, 1)
        if nxt then
            local okS = pcall(UIManager.scheduleIn, UIManager, 0.05, function()
                mergeLists(nxt[1], nxt[2], nxt[3], nxt[4], nxt[5])
            end)
            if not okS then
                -- scheduling itself failed: run it now rather than strand it
                pcall(mergeLists, nxt[1], nxt[2], nxt[3], nxt[4], nxt[5])
            end
        end
    end
    local okB, st = pcall(Store.mergeBegin, srcs, rsrcs, opts)
    if not okB or not st then
        -- revised again (Bear MEDIUM): done/drain below are this
        -- merge's exactly-once ending; the wrapper must not repeat
        -- them if anything here throws after they run
        if state then state.done = true end
        if cfg.diagnostics then
            logger.info(TAG, "diag: merge", tostring(name), "could not start:",
                okB and "no state" or tostring(st))
        end
        local okT = pcall(UIManager.nextTick, UIManager, function()
            pcall(done, nil, "write")
            drainQueue()
        end)
        if not okT then pcall(done, nil, "write") drainQueue() end
        return
    end
    -- test66 tracer (Bear test64: groups step 15,574 ms, cause split
    -- unproven): while diagnostics is on, count/time the two bookorbit
    -- callbacks a groups step runs per book / per mode -- opts.cover
    -- (once per record) and opts.groups (buildGroups) -- inside the
    -- helper, and return the delta with the step result. The parent
    -- logs cover vs groups vs residual (catalog read, writeGroups,
    -- fork + reap-poll latency) for spine/groups steps. Diagnostics
    -- off: nothing is wrapped, the merge is byte-for-byte as before.
    local trace, trace_total
    if cfg.diagnostics and (type(opts.cover) == "function" or type(opts.groups) == "function") then
        trace = { cover_n = 0, cover_hit = 0, cover_ms = 0,
            groups_n = 0, groups_records = 0, groups_ms = 0 }
        trace_total = { cover_n = 0, cover_hit = 0, cover_ms = 0,
            groups_n = 0, groups_records = 0, groups_ms = 0 }
        local orig_cover, orig_groups = opts.cover, opts.groups
        if orig_cover then
            opts.cover = function(id, cv)
                local c0 = os.clock()
                local r = orig_cover(id, cv)
                trace.cover_n = trace.cover_n + 1
                if r then trace.cover_hit = trace.cover_hit + 1 end
                trace.cover_ms = trace.cover_ms + (os.clock() - c0) * 1000
                return r
            end
        end
        if orig_groups then
            opts.groups = function(mode, records)
                local g0 = os.clock()
                local a, b = orig_groups(mode, records)
                trace.groups_n = trace.groups_n + 1
                trace.groups_records = trace.groups_records + (type(records) == "table" and #records or 0)
                trace.groups_ms = trace.groups_ms + (os.clock() - g0) * 1000
                return a, b
            end
        end
        trace.restore = function() opts.cover, opts.groups = orig_cover, orig_groups end
    end
    -- test61: the Building window is shown from here, when this merge
    -- really starts, never while it waits behind an unrelated merge
    if type(opts.on_start) == "function" then pcall(opts.on_start) end
    local gen, t0 = O.list_gen, os.time()
    Store._lg.merge_gen = Store._lg.merge_gen + 1
    local merge_gen = Store._lg.merge_gen
    pcall(O.protectDir, st.dir)
    local max_step_ms, max_phase = 0, "-"
    O.merging = (O.merging or 0) + 1
    if state then state.counted = true end
    if cfg.diagnostics then
        pcall(logger.info, TAG, string.format("diag: merge gen %d %s started -> @%s", merge_gen, name, Store._lg.dirName(st.dir)))
    end
    local finished = false
    local function finish(info, why)
        if finished then return end
        finished = true
        if trace and trace.restore then trace.restore() end
        if cfg.diagnostics and trace_total then
            pcall(logger.info, TAG, string.format(
                "tracer: merge gen %d %s totals: cover calls %d hits %d cpu %.0f ms, groups calls %d records %d cpu %.0f ms; helpers started this session %d, pre-fork GC coalesced %d",
                merge_gen, name, trace_total.cover_n, trace_total.cover_hit,
                trace_total.cover_ms, trace_total.groups_n,
                trace_total.groups_records, trace_total.groups_ms,
                O._helper_starts_total or 0, O._helper_gc_skipped or 0))
        end
        if state then state.done = true end
        O.merging = math.max(0, (O.merging or 1) - 1)
        if not info then pcall(Store.rmtree, st.dir) end
        if cfg.diagnostics then
            pcall(logger.info, TAG, string.format(
                "diag: list %s gen %d: %s in %d step(s), %d s, max step %.0f ms (%s, target <200)%s", name, merge_gen,
                info and (tostring(info.total) .. " books") or ("not made (" .. tostring(why or "helper ended") .. ")"),
                st.steps or 0, os.time() - t0, max_step_ms, max_phase,
                info and (" @" .. Store._lg.dirName(info.dir)) or ""))
        end
        pcall(done, info, why) -- a throwing done must not wedge the queue
        pcall(drainQueue) -- nor may draining throw back into the wrapper
    end
    local purge_gen = O._purge_gen or 0
    local function stopped()
        if gen ~= O.list_gen or purge_gen ~= (O._purge_gen or 0) then return true end
        if type(opts.cancelled) == "function" then
            local okC, res = pcall(opts.cancelled)
            if not okC then return true end -- a throwing predicate stops the merge
            return res and true or false
        end
        return false
    end
    local step
    step = function()
        local okStep, errStep = pcall(function()
            if stopped() then return finish(nil, "stopped") end
            local okW, errW = pcall(O.whenMemory, MERGE_FREE_KB, function(enough)
                local okCb, errCb = pcall(function()
                    if stopped() then return finish(nil, "stopped") end
                    if not enough then return finish(nil, "memory") end
                    local step_t0 = O.perfNow and O.perfNow()
                    local phase = st.phase
                    pcall(O.protectDir, st.dir) -- heartbeat: live merge generation is prune-proof
                    local okH, errH = pcall(listHelper, name,
                        function()
                            if not trace then return Store.mergeStep(st) end
                            local c_n, c_h, c_ms = trace.cover_n, trace.cover_hit, trace.cover_ms
                            local g_n, g_r, g_ms = trace.groups_n, trace.groups_records, trace.groups_ms
                            local res = Store.mergeStep(st)
                            if type(res) == "table" then
                                res._trace = { cover_n = trace.cover_n - c_n,
                                    cover_hit = trace.cover_hit - c_h,
                                    cover_ms = trace.cover_ms - c_ms,
                                    groups_n = trace.groups_n - g_n,
                                    groups_records = trace.groups_records - g_r,
                                    groups_ms = trace.groups_ms - g_ms }
                            end
                            return res
                        end, function(res)
                        local okR, errR = pcall(function()
                            if step_t0 and O.perfNow then
                                local ms = O.perfNow() - step_t0
                                if ms > max_step_ms then max_step_ms, max_phase = ms, phase end
                                if cfg.diagnostics and ms > 200 then
                                    logger.info(TAG, string.format(
                                        "diag: merge step %s gen %d phase %s took %.0f ms (target <200)", name, merge_gen, phase, ms))
                                end
                            end
                            if trace_total and type(res) == "table" and type(res._trace) == "table" then
                                local tr = res._trace
                                trace_total.cover_n = trace_total.cover_n + (tr.cover_n or 0)
                                trace_total.cover_hit = trace_total.cover_hit + (tr.cover_hit or 0)
                                trace_total.cover_ms = trace_total.cover_ms + (tr.cover_ms or 0)
                                trace_total.groups_n = trace_total.groups_n + (tr.groups_n or 0)
                                trace_total.groups_records = trace_total.groups_records + (tr.groups_records or 0)
                                trace_total.groups_ms = trace_total.groups_ms + (tr.groups_ms or 0)
                                if cfg.diagnostics and (phase == "groups" or phase == "spine") then
                                    logger.info(TAG, string.format(
                                        "tracer: merge step %s gen %d phase %s mode %s: wall %.0f ms = cover %d calls/%d hits cpu %.0f ms + groups %d calls/%d records cpu %.0f ms + residual %.0f ms (catalog read/writeGroups/fork/reap poll)",
                                        name, merge_gen, phase, tostring(st.modes and st.modes[st.mi] or "-"),
                                        step_t0 and O.perfNow and (O.perfNow() - step_t0) or -1,
                                        tr.cover_n or 0, tr.cover_hit or 0, tr.cover_ms or 0,
                                        tr.groups_n or 0, tr.groups_records or 0, tr.groups_ms or 0,
                                        (step_t0 and O.perfNow and (O.perfNow() - step_t0) or 0)
                                            - (tr.cover_ms or 0) - (tr.groups_ms or 0)))
                                end
                                res._trace = nil
                            end
                            if stopped() then return finish(nil, "stopped") end
                            local okA, what, info = pcall(Store.mergeApply, st, res)
                            if not okA then return finish(nil, "write") end
                            if what == "more" then
                                local okS = pcall(UIManager.scheduleIn, UIManager, 0.05, step)
                                if not okS then return finish(nil, "write") end
                                return
                            end
                            finish(what == "done" and info or nil, info)
                        end)
                        if not okR then finish(nil, "write") end
                    end, 300)
                    if not okH then
                        if cfg.diagnostics then
                            logger.info(TAG, "diag: merge", tostring(name), "helper start failed:", tostring(errH))
                        end
                        return finish(nil, "write")
                    end
                end)
                if not okCb then finish(nil, "write") end
            end)
            if not okW then
                if cfg.diagnostics then
                    logger.info(TAG, "diag: merge", tostring(name), "memory wait failed:", tostring(errW))
                end
                return finish(nil, "write")
            end
        end)
        if not okStep then finish(nil, "write") end
    end
    step()
end
mergeLists = function(name, srcs, rsrcs, opts, done)
    if (O.merging or 0) > 0 then
        Store._lg.merge_queue[#Store._lg.merge_queue + 1] = { name, srcs, rsrcs, opts, done }
        if cfg.diagnostics then
            logger.info(TAG, string.format(
                "diag: merge %s queued behind running merge (%d waiting); single-flight",
                name, #Store._lg.merge_queue))
        end
        return
    end
    -- a throw starting the head merge must not strand the queue.
    -- Revised again (Bear MEDIUM, exactly-once): the state token
    -- says whether this merge already ended (done called, queue
    -- drained, O.merging released by finish) and whether it ever
    -- counted itself in O.merging. A throw after finish must not
    -- decrement the next merge's count, call done again, or drain
    -- a second merge; a throw before finish ends it here, once.
    local state = {}
    local ok, err = pcall(Store._lg.mergeListsNow, name, srcs, rsrcs, opts, done, state)
    if not ok and not state.done then
        if cfg.diagnostics then
            logger.info(TAG, "diag: merge", tostring(name), "start threw:", tostring(err))
        end
        if state.counted then O.merging = math.max(0, (O.merging or 1) - 1) end
        pcall(done, nil, "write")
        local nxt = table.remove(Store._lg.merge_queue, 1)
        if nxt then mergeLists(nxt[1], nxt[2], nxt[3], nxt[4], nxt[5]) end
    elseif not ok and cfg.diagnostics then
        logger.info(TAG, "diag: merge", tostring(name),
            "threw after it had already finished; ending not repeated:", tostring(err))
    end
end
O.mergeLists = mergeLists

-- a list from the parts it came in as (each written by the helper that fetched it, in both
-- orders). parts: { { lib = number or nil, info = } } in the order fetched. libs (two or more):
-- each library's own list first, then the list of all of them. done(info, per, why)
function O.listFromParts(name, parts, libs, filled, done, cancelled)
    local function entriesOf(lib)
        local ts, rs = {}, {}
        for _i, p in ipairs(parts) do
            if lib == nil or p.lib == lib then
                local e, er = Store.entries(p.info)
                ts[#ts + 1], rs[#rs + 1] = e, er
            end
        end
        return ts, #rs == #ts and rs or nil
    end
    local function opts(concat, fill)
        return { groups = O.groupsBuilder, tag = "sort=title", concat = concat, filler = fill and Offline.filler or nil, cover = O.coverPathForList, cancelled = cancelled }
    end
    if not (libs and #libs > 1) then
        local ts, rs = entriesOf(nil)
        return mergeLists(name, ts, rs, opts(true, not filled), function(info, why) done(info, nil, why) end)
    end
    local per = {}
    local function one(i)
        local lib = libs[i]
        if not lib then
            local ts, rs = {}, {}
            for _j, pl in ipairs(per) do
                local e, er = Store.entries(pl.info)
                ts[#ts + 1], rs[#rs + 1] = e, er
            end
            return mergeLists(name, ts, #rs == #ts and rs or nil, opts(false, false), function(info, why)
                if not info then
                    for _j, pl in ipairs(per) do pcall(Store.rmtree, pl.info.dir) end
                end
                done(info, per, why)
            end)
        end
        local ts, rs = entriesOf(lib)
        if #ts == 0 then return one(i + 1) end
        mergeLists(name, ts, rs, opts(true, not filled), function(info, why)
            if info then per[#per + 1] = { lib = lib, info = info }
            elseif why ~= "empty" then
                for _j, pl in ipairs(per) do pcall(Store.rmtree, pl.info.dir) end
                return done(nil, nil, why)
            end
            one(i + 1)
        end)
    end
    one(1)
end
-- a list saved by title only gets its newest-first order (older test saves): its pieces sorted
-- a few at a time, then put together
function O.withRecent(name, e, done)
    local dir = Store.root() .. "/parts-" .. Store.uniqueName(name)
    local parts, from, step = {}, 1, Store.PIECE * 8
    local function job()
        if from > (tonumber(e.total) or 0) then
            return O.listFromParts(name, parts, nil, true, function(info)
                pcall(Store.rmtree, dir)
                done(info)
            end)
        end
        local n = #parts + 1
        listHelper(name, function()
            local recs, v = {}, Store.view(e)
            for i = from, math.min(from + step - 1, v:count()) do
                local r = v:raw(i)
                if r then recs[#recs + 1] = r end
            end
            return #recs > 0 and Store.write(recs, { recent = true, part = true, dir = dir .. "/" .. n }) or nil
        end, function(info)
            if type(info) ~= "table" or not info.dir then pcall(Store.rmtree, dir) return done(nil) end
            parts[n] = { info = info }
            from = from + step
            job()
        end, 300)
    end
    job()
end

-- a list written to disk: its entries in place (and the newest-first one with it), the old
-- folders go at the next tidy
local PAIR_OF = { ["sort=title"] = "sort=recently_added" }
-- test 46: the newest-first entry of a list (same folder), for writing a new list from it a
-- piece at a time: in use, or set aside beside it (file), else nil
local function rEntryOf(e, file)
    if not isBig(e) then return nil end
    for _k, v in pairs(page_cache) do
        if isBig(v) and v.dir == e.dir and v.order == "r" then return v end
    end
    if file then
        local st = listsStore()
        if not st then return nil end
        local okO, f = pcall(st.LS.open, st.LS, file)
        local v = okO and f and f:readSetting("data")
        if isBig(v) and v.dir == e.dir and v.order == "r" then return v end
    end
    return nil
end
O.rEntryOf = rEntryOf
local function putBig(key, info, extra)
    -- test59 atomic commit: the new generation must verify complete, and
    -- must not be a partial/shrunk replacement for a big saved list, before
    -- any pointer swaps to it. On refusal the last good list stays installed
    -- and is returned, so callers carry on with it; the refused folder goes
    -- unless another entry/manifest generation still names it.
    local old = page_cache[key]
    -- test59 CRIT1: a generation built before a Delete All never lands after it
    if type(info) == "table" and info.purge_gen ~= nil
            and info.purge_gen ~= (O._purge_gen or 0) then
        if cfg.diagnostics then
            logger.info(TAG, string.format(
                "diag: list %s landing refused: built in purge gen %s, now %d (deleted content stays deleted)",
                key, tostring(info.purge_gen), O._purge_gen or 0))
        end
        if info.dir then pcall(Store.rmtree, info.dir) end
        return old
    end
    local ok, why = Store.verifyInfo(info)
    -- test61 revised (Bear CRITICAL, shrink-guard bypass): the guard
    -- stands down ONLY on proven different scope. A claimed
    -- extra.libs / allow_shrink, an untagged old list, or an
    -- inconclusive scan of either list never bypasses it: both the
    -- saved list and the new list must conclusively prove their
    -- libraries from their own books, the proven sets must differ,
    -- and the new list must not be contradicted by the saved
    -- details / library totals for its proven scope (a partial
    -- subset is not a whole smaller library). Anything else keeps
    -- the saved list. Proof runs only on a shrink candidate.
    -- Revised again (Bear CRITICAL residual): proving SOME smaller
    -- scope is not enough. The new list's proven set must equal
    -- the intended scope (extra.shrink_scope, else extra.libs --
    -- recovery included), so a partial All Libraries fetch whose
    -- landed books happen to sit in one library proves {A} against
    -- an intended All and is refused, never replacing the saved
    -- All list. And the expected size for that scope must be
    -- known (>0 from saved details / library totals) or the
    -- caller must carry whole-fetch proof (extra.shrink_whole:
    -- every intended library fetched to its last page against a
    -- known server total, or built whole from a covering saved
    -- list); expected 0 / unknown proves nothing.
    local shrink_ok, proven_libs = false, nil
    if ok and isBig(old) and type(info) == "table" and old.dir ~= info.dir
            and (tonumber(old.total) or 0) >= 2000
            and (tonumber(info.total) or 0) < (tonumber(old.total) or 0) * 0.5 then
        local intended = type(extra) == "table"
            and (extra.shrink_scope or extra.libs) or nil
        local whole_proof = type(extra) == "table"
            and extra.shrink_whole == true or false
        local shrink_why
        if O._shrinkProvenDifferent then
            local okP, proven, sig = pcall(O._shrinkProvenDifferent,
                old, info, intended, whole_proof)
            if okP and proven then shrink_ok, proven_libs = true, sig
            elseif okP then shrink_why = sig end
        end
        if not shrink_ok then
            ok, why = false, string.format(
                "shrink %d -> %d (partial list refused; %s)",
                old.total, info.total,
                shrink_why or "different scope not proven")
        elseif cfg.diagnostics then
            logger.info(TAG, string.format(
                "diag: list %s shrink %d -> %d allowed: proven scope %s differs from saved",
                key, old.total, info.total, tostring(proven_libs)))
        end
    end
    if not ok then
        if cfg.diagnostics then
            logger.info(TAG, string.format(
                "diag: aborted-kept-saved: list %s commit refused (%s); saved %s kept, new %s @%s not installed",
                key, tostring(why),
                isBig(old) and (old.total .. " books @" .. Store._lg.dirName(old.dir)) or "none",
                tostring(info and info.total), Store._lg.dirName(info and info.dir)))
        end
        if type(info) == "table" and info.dir then
            local named = Store._lg.manifestDirs()[info.dir]
            if not named then
                for _k, v in pairs(page_cache) do if isBig(v) and v.dir == info.dir then named = true break end end
            end
            if not named then pcall(Store.rmtree, info.dir) end
        end
        return old
    end
    Store.patches = {} -- (statuses changed meanwhile came with the new list)
    -- gate-only fields never persist on the entry; a shrink that was
    -- allowed on proof is tagged with the proven scope, not the claim
    local entry_extra = {}
    for k2, v2 in pairs(extra or {}) do
        if k2 ~= "allow_shrink" and k2 ~= "shrink_scope"
                and k2 ~= "shrink_whole" then entry_extra[k2] = v2 end
    end
    if proven_libs then entry_extra.libs = proven_libs end
    local e, er = Store.entries(info, entry_extra)
    page_cache[key] = e
    noteLibrary(key, Store.view(e), e.total)
    local pk = PAIR_OF[key]
    if pk and er then page_cache[pk] = er
    elseif pk and isBig(old) and isBig(page_cache[pk]) and page_cache[pk].dir == old.dir then
        page_cache[pk] = nil -- HIGH8: no newest-first order in the new generation; no stale pair
        if cfg.diagnostics then logger.info(TAG, "diag: stale pair", pk, "cleared (new list has no recent order)") end
    end
    lists_dirty = true
    O._lists_deleted = nil -- a fresh commit after Delete All is legitimate again
    if type(O._lists_deleted_keys) == "table" then O._lists_deleted_keys[key] = nil end
    Store._lg.protected_dirs[info.dir] = os.time()
    if cfg.diagnostics then
        logger.info(TAG, string.format("diag: list %s committed: %d books @%s (was %s)",
            key, info.total, Store._lg.dirName(info.dir),
            isBig(old) and (old.total .. " @" .. Store._lg.dirName(old.dir)) or "none"))
    end
    if Store._lg.protected_keys[key] or key == "sort=title" then
        pcall(Store._lg.writeManifest, "commit " .. key)
    end
    onDeviceIdSetChanged() -- test53: saved filepaths may have changed with the list
    return e
end
O.putBigList = function(key, info, extra) return putBig(key, info, extra) end

-- test59 recovery: no saved list but offline details present (test58
-- restart: lists 0, details 14,975, covers/books intact). The details
-- records themselves carry no title/authors/series/added date, so the
-- first choice is a complete views generation still on disk (its cat.txt
-- has every field), verified piece by piece and matched against the
-- details ids. Only if no generation survives is a minimal index built
-- from the details alone (covers/genres/pages; titles return on the next
-- Wi-Fi refresh) -- honest shelves, never empty ones. Runs in a helper,
-- single-flight, and installs through the same verified putBig commit.
function O.recoverSavedList(why)
    -- test60: a wrong-scope big list (Books-only claimed as all) does
    -- not block recovery of the scope actually picked
    if O.coveringList and O.coveringList() then return false end
    if not O.coveringList
            and (isBig(page_cache["sort=title"]) or isBig(page_cache[Store._lg.off_key])) then
        return false
    end
    if Store._lg.recovering then return false end
    if (O.merging or 0) > 0 or (O.Genres and (O.Genres.running or O.Genres.listing))
            or (O.refreshActive and O.refreshActive()) then
        if cfg.diagnostics then logger.info(TAG, "diag: recovery deferred: another list writer is running") end
        UIManager:scheduleIn(30, function() pcall(O.recoverSavedList, why) end)
        return false
    end
    local okC, details_n = pcall(Offline.count)
    if not (okC and (tonumber(details_n) or 0) > 0) then return false end
    Store._lg.recovering = true
    local purge_gen = O._purge_gen or 0
    if cfg.diagnostics then
        logger.info(TAG, string.format(
            "diag: recovery from details started (%s): %d offline details, no saved list",
            tostring(why), details_n))
    end
    local function install(info, source)
        Store._lg.recovering = nil
        if purge_gen ~= (O._purge_gen or 0) then return end
        if O.coveringList and O.coveringList() then return end
        local old_title = page_cache["sort=title"]
        local e = putBig("sort=title", info, { lv = 2, full_t = 0,
            shrink_scope = O.listFilterNow and O.listFilterNow() or "all",
            -- whole proof only when the recovered list holds at
            -- least every saved detail it was recovered from
            shrink_whole = (tonumber(info.total) or 0) >= (tonumber(details_n) or 0)
                and (tonumber(details_n) or 0) > 0 or nil })
        if isBig(e) and e.dir == info.dir then
            -- tag from proof of its own books; the offline pointer only
            -- moves when the recovered list covers the picked scope
            if O.provenScope then pcall(O.provenScope, e) end
            if cfg.offline_library and O.scopeCovers and O.scopeCovers(e) then
                page_cache[Store._lg.off_key] = e
            end
            lists_dirty = true
            if O.flushPageCacheSoon then O.flushPageCacheSoon() end
            if cfg.diagnostics then
                logger.info(TAG, string.format(
                    "diag: recovered saved list from %s: %d books @%s (details %d)",
                    source, info.total, Store._lg.dirName(info.dir), details_n))
            end
            local bs = getBookshelf()
            if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
        end
    end
    listHelper("recover", function()
        -- details ids (tombstones win)
        local saved = {}
        local idf = io.open(detailsDir() .. "/ids.txt", "r")
        if idf then
            for line in idf:lines() do
                local id, flag = line:match("^([^\t]+)\t[^\t]*\t?(.*)$")
                if id and tonumber(id) then saved[tonumber(id)] = flag ~= "-" or nil end
            end
            idf:close()
        end
        local saved_n = 0
        for _id in pairs(saved) do saved_n = saved_n + 1 end
        -- best complete views generation matching the details
        local root, best = Store.root(), nil
        pcall(function()
            for name in lfs.dir(root) do
                if name ~= "." and name ~= ".." and not name:match("^parts%-") then
                    local dir = root .. "/" .. name
                    local cat = io.open(dir .. "/cat.txt", "r")
                    if cat and lfs.attributes(dir, "mode") == "directory" then
                        local ids, overlap = {}, 0
                        for line in cat:lines() do
                            local id = tonumber(line:match("^([^\t]*)\t"))
                            if id then
                                ids[#ids + 1] = id
                                if saved[id] then overlap = overlap + 1 end
                            end
                        end
                        cat:close()
                        local total = #ids
                        if total > 0 and (saved_n == 0 or overlap >= math.min(saved_n, total) * 0.9) then
                            local ext = lfs.attributes(dir .. "/t1.bin", "mode") == "file" and "bin" or "lua"
                            local pieces, complete = math.ceil(total / Store.PIECE), true
                            for k = 1, pieces do
                                if lfs.attributes(string.format("%s/t%d.%s", dir, k, ext), "mode") ~= "file" then
                                    complete = false break
                                end
                            end
                            if complete and (not best or total > best.total) then
                                best = { dir = dir, total = total, ids = ids, ext = ext,
                                    overlap = overlap,
                                    t = lfs.attributes(dir, "modification") or os.time() }
                            end
                        end
                    elseif cat then cat:close() end
                end
            end
        end)
        if best then
            local rids, rcomplete = {}, true
            for k = 1, math.ceil(best.total / Store.PIECE) do
                local piece = Store.load(string.format("%s/r%d.%s", best.dir, k, best.ext))
                if type(piece) ~= "table" then rcomplete = false break end
                for _i, r in ipairs(piece) do
                    if type(r) == "table" and tonumber(r.bookorbit_id) then
                        rids[#rids + 1] = tonumber(r.bookorbit_id)
                    end
                end
            end
            return { info = { dir = best.dir, total = best.total,
                ids = table.concat(best.ids, ","),
                rids = rcomplete and #rids == best.total and table.concat(rids, ",") or nil,
                sig = "recover:" .. best.total, v = Store.V, t = best.t,
                fmt = best.ext == "bin" and "b" or nil, purge_gen = purge_gen },
                source = "views catalog @" .. best.dir:match("[^/]+$") }
        end
        -- minimal index from the details alone, in parts
        local by_id = {}
        local dir = detailsDir()
        pcall(function()
            for name in lfs.dir(dir) do
                if name:match("^d%d+%.txt$") then
                    local f = io.open(dir .. "/" .. name, "r")
                    if f then
                        for line in f:lines() do
                            local e = Offline.parse(line)
                            local id = e and tonumber(e.id)
                            if id and saved[id] then by_id[id] = e end
                        end
                        f:close()
                    end
                end
            end
        end)
        local ids = {}
        for id in pairs(by_id) do ids[#ids + 1] = id end
        table.sort(ids)
        if #ids == 0 then return nil end
        local parts_dir = Store.root() .. "/parts-recover-" .. Store.uniqueName("recover")
        local parts, recs = {}, {}
        local function flush_part()
            if #recs == 0 then return true end
            local info = Store.write(recs, { recent = true, part = true,
                dir = parts_dir .. "/" .. (#parts + 1) })
            if not info then return false end
            parts[#parts + 1] = { info = info }
            recs = {}
            return true
        end
        for _i, id in ipairs(ids) do
            local e = by_id[id]
            recs[#recs + 1] = { bookorbit_id = id, bookorbit_cv = e.cv,
                title = _("Untitled"), authors = {}, author = "",
                genres = e.g, pages = e.p, page_count = e.p,
                published = e.pub, lang = e.lang, publisher = e.publisher,
                fmt = e.fmt, fsize = e.fsize, bookorbit_saved = true,
                bookorbit_status = "", is_bookorbit = true,
                filepath = "bookorbit://" .. id, source_kind = SOURCE_ID }
            if #recs >= 1000 and not flush_part() then return nil end
        end
        if not flush_part() then return nil end
        return { parts = parts, parts_dir = parts_dir, total = #ids,
            source = "saved details (minimal index; titles return on Wi-Fi refresh)" }
    end, function(res)
        if type(res) == "table" and type(res.info) == "table" then
            install(res.info, res.source or "views catalog")
        elseif type(res) == "table" and type(res.parts) == "table" and #res.parts > 0 then
            O.listFromParts("recover", res.parts, nil, true, function(info, _per, why2)
                pcall(Store.rmtree, res.parts_dir)
                if info then
                    install(info, res.source or "saved details")
                else
                    Store._lg.recovering = nil
                    if cfg.diagnostics then
                        logger.info(TAG, "diag: recovery from details failed:", tostring(why2 or "helper ended"))
                    end
                end
            end)
        else
            Store._lg.recovering = nil
            if cfg.diagnostics then
                logger.info(TAG, "diag: recovery from details found nothing usable; shelves stay empty until Wi-Fi")
            end
        end
    end, 600)
    return true
end

-- the Series / Authors / Genres groups as the shelf builds them (orbitshelf_source.lua)
local function groupsBuilder(mode, records)
    if type(O.buildGroups) ~= "function" then return nil end
    return O.buildGroups(mode, records)
end
O.groupsBuilder = groupsBuilder

-- lists saved whole by an older version: to disk the new way, one helper at a time
-- test 48 (TK, Dec 26: "it needs to survive 2.2.17 updates … seamless"): a whole-library list by
-- title is read out of the old file a thousand books at a time, a helper each (loading a file of
-- 15,000 books at once took a 100 MB helper at the first start). Anything unexpected in the
-- file: the whole of it is loaded, as before. The old file stays until the new list is in place
local CONVERT_STEP = 1000
local function oldFileTail(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local size = f:seek("end")
    f:seek("set", math.max(0, size - 4096))
    local tail = f:read("*a") or ""
    f:seek("set", 0)
    local head = f:read(4096) or ""
    f:close()
    local both = head .. "\n" .. tail
    return { key = tail:match('\n    %["key"%] = "([^"\n]*)"') or head:match('\n    %["key"%] = "([^"\n]*)"'),
        t = tonumber(both:match('\n        %["t"%] = (%d+)')), total = tonumber(both:match('\n        %["total"%] = (%d+)')),
        lv = tonumber(both:match('\n        %["lv"%] = (%d+)')), libs = both:match('\n        %["libs"%] = "([^"\n]*)"') }
end
local function convertStep(path, from, dir)
    local f = io.open(path, "rb")
    if not f then return nil end
    f:seek("set", from)
    local recs, block, all = {}, nil, true
    for line in f:lines() do
        if block then
            if line == "            }," or line == "            }" then
                block[#block + 1] = "}"
                local fn = loadstring(table.concat(block, "\n"))
                if not fn then f:close() return { bad = true } end
                setfenv(fn, {})
                local okR, r = pcall(fn)
                if not okR or type(r) ~= "table" or not r.bookorbit_id then f:close() return { bad = true } end
                recs[#recs + 1] = r
                block = nil
                if #recs >= CONVERT_STEP then all = false break end
            else
                block[#block + 1] = line
            end
        elseif line:match("^            %[%d+%] = {$") then
            block = { "return {" }
        end
    end
    local at = f:seek()
    f:close()
    if block then return { bad = true } end
    local info
    if #recs > 0 then
        table.sort(recs, Store.titleLess)
        info = Store.write(recs, { recent = true, part = true, dir = dir })
        if not info then return nil end
    end
    return { at = at, n = #recs, info = info, all = all }
end
function O.convertLists()
    local path = table.remove(to_convert, 1)
    if not path then return end
    local st = listsStore()
    if not st then return end
    local t0 = os.time()
    local function ended(res)
        if type(res) == "table" and res.key and res.info and page_cache[res.key] == nil then
            local put = putBig(res.key, res.info, { lv = res.lv, libs = res.libs })
            if not (isBig(put) and put.dir == res.info.dir) then
                -- test61: refused commit is not a conversion; old file stays
                if cfg.diagnostics then logger.info(TAG, "diag: list", res.key, "conversion refused; saved list kept") end
                UIManager:scheduleIn(1, O.convertLists)
                return
            end
            written[res.key], at[res.key] = nil, path -- the small entry goes over the old file
            if cfg.diagnostics then
                logger.info(TAG, "diag: list", res.key, "put on disk the new way:", res.info.total, "books in",
                    os.time() - t0, "s")
            end
            local bs = getBookshelf()
            if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
            if O.flushPageCacheSoon then O.flushPageCacheSoon() end
        elseif type(res) == "table" and res.bad then
            os.remove(path)
        end
        UIManager:scheduleIn(1, O.convertLists)
    end
    local function whole()
        listHelper("convert", function()
            local okO, f = pcall(st.LS.open, st.LS, path)
            local k, v = okO and f and f:readSetting("key"), okO and f and f:readSetting("data")
            if type(k) ~= "string" or type(v) ~= "table" or type(v.items) ~= "table" then return { bad = true } end
            local info = Store.write(v.items, { recent = PAIR_OF[k] ~= nil, groups = groupsBuilder, tag = k })
            if not info then return nil end
            info.t = v.t
            return { key = k, info = info, lv = v.lv, libs = v.libs }
        end, ended, 900)
    end
    local about = oldFileTail(path)
    if not (about and about.key == "sort=title" and about.t and about.total) then return whole() end
    local dir = Store.root() .. "/parts-" .. Store.uniqueName("convert")
    local parts, from, n = {}, 0, 0
    local function giveUp()
        pcall(Store.rmtree, dir)
        whole()
    end
    local function job()
        listHelper("convert", function() return convertStep(path, from, dir .. "/" .. (#parts + 1)) end, function(res)
            if type(res) ~= "table" or res.bad or not res.at then return giveUp() end
            if res.info then parts[#parts + 1] = { info = res.info } end
            from, n = res.at, n + res.n
            if not res.all then return job() end
            if n < about.total then return giveUp() end -- (not every book found: the sure way)
            local ts, rs = {}, {}
            for i, p in ipairs(parts) do ts[i], rs[i] = Store.entries(p.info) end
            mergeLists("convert", ts, #rs == #ts and rs or nil, { groups = groupsBuilder, tag = "sort=title", filler = Offline.filler, cover = O.coverPathForList }, function(info)
                pcall(Store.rmtree, dir)
                if not info then return whole() end
                info.t = about.t
                ended({ key = about.key, info = info, lv = about.lv, libs = about.libs })
            end)
        end, 300)
    end
    job()
end
if #to_convert > 0 then UIManager:scheduleIn(3, function() pcall(O.convertLists) end) end

-- test 48: a build ended because the Library changed under it: the one picked now gets its own
-- (asked for while the old one was still stopping, it was turned away and never made)
local function buildForNow()
    UIManager:nextTick(function()
        local mode, list = O.libraryChoice()
        if O.lib_window or (O.coveringList and O.coveringList()) then return end
        if mode == "custom" and type(list) == "table" and #list >= 1 then
            pcall(O.buildCombination, list)
        elseif mode == "all" then
            pcall(O.buildCombination, "all")
        end
    end)
end

-- a list on disk written again from its own pieces (after the Offline Library or genres
-- test 47 (outside audits): a build that didn't make a list says why, and its half-written
-- folder (or one made for a Library no longer picked) goes at the next tidy
local function buildFailNote(label, why)
    if not (O.Genres and O.Genres.note) then return end
    local text
    if why == "read" then
        text = T(_("Couldn't put %1 together: part of a saved list couldn't be read. Remove it and save it again."), label)
    elseif why == "write" then
        text = T(_("Couldn't put %1 together: the Kobo's storage couldn't be written. Is it full?"), label)
    elseif why == "failed" then
        text = T(_("Couldn't put %1 together: the last try stopped part way. Remove it and save it again."), label)
    elseif why == "empty" then
        text = T(_("No books to show for %1."), label)
    else
        text = T(_("Couldn't put %1 together: the Kobo was low on memory. Pick it again in a moment."), label)
    end
    O.Genres.note(text, true)
end
local function dropMade(res)
    if type(res) == "table" and type(res.info) == "table" and res.info.dir then pcall(Store.rmtree, res.info.dir) end
    UIManager:scheduleIn(5, function() pcall(O.pruneLists) end)
end

-- save: the details, genres and groups go into it), in a helper
local rewriting = {}
-- test 31 (TK, Dec 14: "ready" showed 13 s before the list was written): done() is called
-- once the helper is through (written, failed or nothing to write); true when a helper
-- started (done comes later), false when there is nothing to do (done is not called)
-- opts (test53): entry = rewrite this saved entry even if not loaded under
-- key; install = only put the result in place when page_cache[key] is still
-- absent/same-dir; from_recent = entry synthesized from the newest-first
-- entry of the same folder (whole-list only, ids are recent-order);
-- genre_gen = the pick generation this rewrite belongs to.
function O.rewriteBigList(key, done, opts)
    opts = opts or {}
    local e = opts.entry or page_cache[key]
    if not isBig(e) then return false, e == nil and "list not loaded" or "not a list on disk" end
    if e.order == "r" then return false, "recent order" end
    -- test60: validate the libs claim before it decides per-library
    -- rewrites (a contradicted claim retags from proof)
    if O.scopeCovers then pcall(O.scopeCovers, e, e.libs or (O.listFilterNow and O.listFilterNow())) end
    if rewriting[key] then return false, "already rewriting" end
    -- test 45 (TK's log Dec 19, 1:21 PM: the 14,934-book rewrite ran the Kobo down to 21 MB
    -- free and wrote nothing): not with too little memory (the list stays as saved)
    if O.buildAllowed and not O.buildAllowed(e.dir, "list " .. tostring(key) .. " rewrite") then return false, "low memory" end
    local genre_gen = opts.genre_gen ~= nil and opts.genre_gen or O._genre_gen
    rewriting[key] = genre_gen or true
    if cfg.diagnostics then logger.info(TAG, "diag: list", key, "rewrite started (" .. tostring(e.total) .. " books)") end
    -- test 45: a list of several libraries (or All Libraries saved library by library): each
    -- library's own lists are written again with the details too, from the same books
    local per_libs
    if opts.from_recent then per_libs = nil
    elseif key == O.OFF_KEY and type(e.libs) == "string" and e.libs:find(",", 1, true) then
        per_libs = {}
        for id in e.libs:gmatch("%d+") do per_libs[#per_libs + 1] = tonumber(id) end
    elseif key == "sort=title" and e.libs == "all" then
        local ids = {}
        for id in pairs(O.Libs.names() or {}) do ids[#ids + 1] = tonumber(id) end
        table.sort(ids)
        local st = listsStore()
        -- only when this save made them (a library's own set-aside list is there)
        if st and #ids > 1 and O.parkedListFile and O.lfs.attributes(O.parkedListFile(st, tostring(ids[1]), "sort=title"), "mode") == "file" then
            per_libs = ids
        end
    end
    -- test56 scoped first inside a multi-library rewrite too: the library
    -- on screen is written first, the rest follow, whole list last as before
    if per_libs and #per_libs > 1 then
        local cur = tonumber(O.listFilterNow and O.listFilterNow())
        if cur then
            for i = 2, #per_libs do
                if per_libs[i] == cur then
                    table.remove(per_libs, i)
                    table.insert(per_libs, 1, cur)
                    break
                end
            end
        end
    end
    local Libs = O.Libs
    local t0 = os.time()
    local called = false
    local function finish(ok, why)
        if called then return end
        called = true
        if done then pcall(done, ok, why) end
    end
    local re = rEntryOf(e)
    -- test 48: in steps (see mergeLists), the details from one read (Offline.filler). With
    -- several libraries each library's own lists first (from their own files when they have them,
    -- else picked out of the whole list), then the whole list from those: every book filled once
    local off = key == O.OFF_KEY
    local with_r = PAIR_OF[key] ~= nil or off
    local made, per = {}, {}
    local function dropAll()
        for i = 1, #made do pcall(Store.rmtree, made[i]) end
    end
    local function ended(info, why)
        if rewriting[key] == (genre_gen or true) then rewriting[key] = nil end
        local cur = page_cache[key]
        local superseded = genre_gen ~= O._genre_gen
            or (opts.entry and not opts.install and cur ~= e)
            or (opts.install and cur ~= nil and cur ~= e
                and not (isBig(cur) and cur.dir == e.dir))
            or (not opts.entry and cur ~= e)
        if superseded then
            if cfg.diagnostics then logger.info(TAG, "diag: list", key, "rewrite dropped: superseded or fetched again meanwhile") end
            if info then pcall(Store.rmtree, info.dir) end
            dropAll()
            finish(false, "superseded") return
        end
        if not info then
            if cfg.diagnostics then
                logger.info(TAG, "diag: list", key, "rewrite ended with nothing written (" .. tostring(why or "helper ended") .. "); the list stays as saved")
            end
            dropAll()
            UIManager:scheduleIn(5, function() pcall(O.pruneLists) end)
            finish(false, why or "helper ended") return
        end
        info.t = e.t
        local keep = { lv = e.lv, libs = e.libs, full_t = e.full_t }
        local put = putBig(off and "sort=title" or key, info, keep)
        if not (isBig(put) and put.dir == info.dir) then
            -- test61: refused rewrite keeps the saved list and its
            -- pointers exactly as they were; nothing is marked done
            if cfg.diagnostics then logger.info(TAG, "diag: list", key, "rewrite refused; saved list kept") end
            dropAll()
            UIManager:scheduleIn(5, function() pcall(O.pruneLists) end)
            finish(false, "refused") return
        end
        if off then page_cache[key] = put end
        local parked_ok = #per > 0
        for _i, pl in ipairs(per) do
            pl.info.t = e.t
            local okP, resP = false, nil
            if O.parkOwnLists then okP, resP = pcall(O.parkOwnLists, pl.lib, pl.info, "the save, with details") end
            if not (okP and resP) then parked_ok = false end
        end
        if parked_ok then O.markSplit(info.dir) end
        if cfg.diagnostics then
            logger.info(TAG, "diag: list", key, "written again with the saved details:", info.total, "books in",
                os.time() - t0, "s")
        end
        if O.flushPageCacheSoon then O.flushPageCacheSoon() end
        UIManager:scheduleIn(5, function() pcall(O.pruneLists) end)
        local bs = getBookshelf()
        if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
        finish(true)
    end
    local function whole(srcs, rsrcs, filled)
        mergeLists("rewrite", srcs, with_r and rsrcs or nil, { groups = groupsBuilder,
            tag = off and "sort=title" or key,
            filler = not filled and Offline.filler or nil, cover = O.coverPathForList,
            cancelled = function() return genre_gen ~= O._genre_gen end }, ended)
    end
    local function lib_n(i, sum)
        local lib = per_libs[i]
        if not lib then
            -- every book is in one of them: the whole list from those; else from itself
            local ts, rs = {}, {}
            for _j, pl in ipairs(per) do
                local et, er = Store.entries(pl.info)
                ts[#ts + 1], rs[#rs + 1] = et, er
            end
            if #ts > 0 and sum == (tonumber(e.total) or -1) and #rs == #ts then return whole(ts, rs, true) end
            return whole({ e }, re and { re } or nil, false)
        end
        local own, own_r = nil, nil
        local st = listsStore()
        if st then
            local dir = O.parkedDir(st, tostring(lib), false)
            local okO, f = pcall(st.LS.open, st.LS, O.parkName(dir, "sort=title"))
            local v = okO and f and f:readSetting("data")
            if isBig(v) and O.lfs.attributes(v.dir, "mode") == "directory" and (v.t or 0) >= (e.t or 0) then
                own, own_r = v, rEntryOf(v, O.parkName(dir, PAIR_OF["sort=title"]))
            end
        end
        local src, rsrc = own or e, own and own_r or (not own and re or nil)
        mergeLists("rewrite", { src }, rsrc and { rsrc } or nil, { groups = groupsBuilder, tag = "sort=title", filler = Offline.filler, cover = O.coverPathForList,
            cancelled = function() return genre_gen ~= O._genre_gen end,
            only = not own and function(id) return Libs.of(id) == lib end or nil }, function(info, why)
            if info then
                per[#per + 1] = { lib = lib, info = info }
                made[#made + 1] = info.dir
                sum = sum + info.total
            elseif why == "stopped" or why == "memory" then
                return ended(nil, why)
            end
            lib_n(i + 1, sum)
        end)
    end
    if per_libs then lib_n(1, 0) else whole({ e }, re and { re } or nil, false) end
    return true
end

-- the list folders no saved list names any more (in a helper: hundreds of files)
-- test54 Delete All leftover (views 528 files/69.1 MB, libraries 1, lists
-- 0.3 MB after "done"): purge every offline-content folder to zero content
-- and verify by recounting. Stats, history and settings/state are kept.
-- test55 Delete All purge, hardened:
-- * quiesce first: no helper may write offline content back while/after it
--   is wiped. Genres.cancelSave ends every runWorker job (save, cover fetch,
--   list refresh -- Genres.jobs owns them all) and clears waiting/paused;
--   cancelMissing ends the chunked which-left scan; list helpers
--   (O.list_writers: list writes, merges, details rebuild, coversize,
--   cover delete) are terminated by pid. Killed helpers' done(nil) still
--   fires on their reap tick; those callbacks check generation/superseded
--   state against the cleared caches below and drop their result.
-- * .old copies are swept ONLY inside the offline folders (they go with the
--   folder wipe and are counted there), never elsewhere under OrbitShelf
--   data (stats/history/settings .old files are not offline content).
-- * symlink-safe: measure/wipe use lstat (symlinkattributes). A link counts
--   as itself (1 file, its own size) and only the link is removed; its
--   target is never followed, measured or deleted.
-- * loose files beside the folders are measured before and recounted
--   after, like the folders, so before/after cover everything removed.
-- * Genres.store and the in-memory list/detail/cover/spine/group caches are
--   cleared so nothing resurrects purged content from memory.
-- Report: before_* is the residual at purge time (per-library cover bytes
-- were already counted by the menu and covers live outside these folders,
-- so adding before_bytes there does not double-count); freed_bytes is
-- before-after, for the menu to prefer if a purge ever ends incomplete.
function O.purgeOfflineContent()
    local root = O.dataDir()
    -- test59 CRIT1 (Bear source audit): one purge generation, bumped first.
    -- Every wait/timer/landing that started before it checks the generation
    -- and drops its result (putBig, mergeLists, listHelper retries/reaps,
    -- flush reaps, runWorker alloc retries), so nothing resurrects deleted
    -- content after the wipe or on the next boot.
    O._purge_gen = (O._purge_gen or 0) + 1
    local purge_gen = O._purge_gen
    O._lists_deleted = true
    O.list_gen = (O.list_gen or 0) + 1 -- merges between steps stop
    O._genre_gen = (O._genre_gen or 0) + 1 -- genre rewrites stop
    O._genre_rewrite_handle = nil
    to_convert = {} -- legacy conversions never land after delete
    Store._lg.merge_queue = {}
    rewriting = {}
    if O.stopRefresh then pcall(O.stopRefresh, "delete all") end
    if O.cancelFlushSoon then pcall(O.cancelFlushSoon) end
    if O.Genres and O.Genres.cancelTimers then pcall(O.Genres.cancelTimers) end
    -- test59 CRIT3: details-new/-old are full copies of the details; loose
    -- .tmp files beside the folders go too
    local targets = { "views", "libraries", "lists", "details", "details-new", "details-old", "glimpse" }
    -- test61 (Bear CRITICAL): a torn details copy set aside at boot
    -- (details-broken-<time>) is offline content too; Delete All takes
    -- every one, and does not recreate it as an empty folder.
    -- Revised (Bear HIGH): they are enumerated only AFTER the
    -- helpers are killed (a dying helper can set a new one aside
    -- meanwhile), and re-enumerated before the second wipe.
    local broken_targets = {}
    local broken_seen = {}
    local function findBroken()
        pcall(function()
            for name in lfs.dir(root) do
                if name:match("^details%-broken%-%d+$") and not broken_seen[name] then
                    broken_seen[name] = true
                    broken_targets[#broken_targets + 1] = name
                end
            end
        end)
        table.sort(broken_targets)
        return broken_targets
    end
    local loose = { "genres.txt", "library.txt", "bo_collections.lua",
        "cover-failed.txt", "orbitshelf-library.txt" }
    -- quiesce helpers (see above); rebuild_pending/dups cleared first so
    -- Genres.stop's tidy cannot start a details rebuild into the wipe
    Offline.rebuild_pending, dups, rebuilding = nil, 0, false
    -- collect every helper pid before cancelling (CRIT2: terminate, then
    -- wait/reap before wiping, so a dying helper cannot recreate files
    -- after the recount)
    local pids = {}
    if O.Genres and O.Genres.jobs then for pid in pairs(O.Genres.jobs) do pids[#pids + 1] = pid end end
    if O.list_writers then for pid in pairs(O.list_writers) do pids[#pids + 1] = pid end end
    if O.Genres then
        if O.Genres.cancelMissing then pcall(O.Genres.cancelMissing) end
        if O.Genres.cancelSave then pcall(O.Genres.cancelSave)
        elseif O.Genres.stop then pcall(O.Genres.stop, false) end
    end
    if O.stopWorkers then pcall(O.stopWorkers, "refresh") end
    if BoCovers.cancel then pcall(BoCovers.cancel) end
    Offline.rebuild_pending = nil
    local helpers_killed, helpers_alive = 0, 0
    do
        local okU, util = pcall(require, "ffi/util")
        for _i, pid in ipairs(pids) do
            if okU and util.terminateSubProcess then
                pcall(util.terminateSubProcess, pid)
            end
            helpers_killed = helpers_killed + 1
        end
        O.list_writers = {}
        -- Revised again (Bear HIGH, bounded-wait race): wait for
        -- them to actually die, re-terminating as we wait. The
        -- wait expiring is not proof of death: helpers still
        -- alive are counted, the purge can never report ok while
        -- one lives, and the wipe/recount loop below re-checks
        -- for anything a dying helper sets aside late.
        if #pids > 0 then
            local waited = 0
            while waited < 100 do
                helpers_alive = 0
                for _i, pid in ipairs(pids) do
                    local okD, done = false, false
                    if okU and util.isSubProcessDone then
                        okD, done = pcall(util.isSubProcessDone, pid)
                    end
                    if not (okD and done) then helpers_alive = helpers_alive + 1 end
                end
                if helpers_alive == 0 then break end
                if waited > 0 and waited % 20 == 0 and okU
                        and util.terminateSubProcess then
                    for _i, pid in ipairs(pids) do
                        pcall(util.terminateSubProcess, pid)
                    end
                end
                os.execute("sleep 0.05")
                waited = waited + 1
            end
            if cfg.diagnostics then
                logger.info(TAG, string.format(
                    "diag: delete-all purge gen %d: %d helper(s) ended, %d still alive, reap wait %d ms",
                    purge_gen, helpers_killed, helpers_alive, waited * 50))
            end
        end
    end
    findBroken() -- helpers ended (or counted alive above); late ones are re-found below
    local function lmode(path)
        if lfs.symlinkattributes then
            local a = lfs.symlinkattributes(path)
            return a and a.mode, a and a.size or 0
        end
        return lfs.attributes(path, "mode"), lfs.attributes(path, "size") or 0
    end
    local old_n = 0
    local function measure(path, count_old)
        local mode, size = lmode(path)
        if mode == "directory" then
            local files, bytes = 0, 0
            pcall(function()
                for name in lfs.dir(path) do
                    if name ~= "." and name ~= ".." then
                        local f2, b2 = measure(path .. "/" .. name, count_old)
                        files, bytes = files + f2, bytes + b2
                    end
                end
            end)
            return files, bytes
        elseif mode ~= nil then -- file, link, anything else: itself only
            if count_old and path:match("%.old$") then old_n = old_n + 1 end
            return 1, size
        end
        return 0, 0
    end
    local function wipe(path)
        local mode = lmode(path)
        if mode == "directory" then
            pcall(function()
                for name in lfs.dir(path) do
                    if name ~= "." and name ~= ".." then wipe(path .. "/" .. name) end
                end
            end)
            lfs.rmdir(path)
        elseif mode ~= nil then
            os.remove(path) -- a link: the link itself, never its target
        end
    end
    local before_f, before_b = 0, 0
    for _i, name in ipairs(targets) do
        local f2, b2 = measure(root .. "/" .. name, true)
        before_f, before_b = before_f + f2, before_b + b2
        wipe(root .. "/" .. name)
        lfs.mkdir(root .. "/" .. name) -- empty folder stays, zero content
    end
    for _i, name in ipairs(broken_targets) do
        local f2, b2 = measure(root .. "/" .. name, true)
        before_f, before_b = before_f + f2, before_b + b2
        wipe(root .. "/" .. name) -- gone, not recreated
    end
    local loose_paths = {}
    for _i, name in ipairs(loose) do
        loose_paths[#loose_paths + 1] = root .. "/" .. name
        loose_paths[#loose_paths + 1] = root .. "/" .. name .. ".old" -- test58 residue: bo_collections.lua.old survived
        loose_paths[#loose_paths + 1] = root .. "/" .. name .. ".tmp"
    end
    pcall(function() -- any other loose .tmp beside the folders
        for name in lfs.dir(root) do
            if name:match("%.tmp$") and lfs.attributes(root .. "/" .. name, "mode") == "file" then
                loose_paths[#loose_paths + 1] = root .. "/" .. name
            end
        end
    end)
    loose_paths[#loose_paths + 1] =
        require("datastorage"):getDataDir() .. "/orbitshelf-library.txt"
    local loose_f, loose_b = 0, 0
    for _i, path in ipairs(loose_paths) do
        local f2, b2 = measure(path)
        loose_f, loose_b = loose_f + f2, loose_b + b2
        wipe(path)
    end
    before_f, before_b = before_f + loose_f, before_b + loose_b
    -- in-memory truth follows disk: no list/detail/genre/cover/spine cache
    -- resurrects it (Lists.forget first: it nils the detail index, which is
    -- then pinned empty below so it is not re-read from the wiped folders)
    if O.Lists and O.Lists.forget then pcall(O.Lists.forget) end
    if O.BoOffline and O.BoOffline.forget then pcall(O.BoOffline.forget) end
    for k in pairs(page_cache) do page_cache[k] = nil end
    Store.patches = {} -- test58: status patches must not survive delete
    written, at, lists_dirty, rewriting = {}, {}, false, {}
    if O.manifestClear then pcall(O.manifestClear) end -- Delete All: manifest goes too
    Store._lg.protected_dirs = {}
    idx, nocover, Offline._fmtknown, idx_n, legacy, buckets, bucket_used = {}, {}, {}, 0, nil, {}, {}
    Offline.rev = (Offline.rev or 0) + 1
    cover_bytes, cover_n, cover_mtime, cover_dirty, cover_scan = 0, 0, nil, false, nil
    O._cover_scan_failed_at = nil -- Bear revised audit: Delete All really clears the backoff
    O._cover_scan_at = os.time()
    if O.kept then
        O.kept:delSetting(SIZE_KEY)
        -- test58 Bear order5: stale counts/totals must not survive delete
        -- test59 CRIT3: pending/checkpoint keys too, in the purge itself, so
        -- nothing re-runs or claims done after a delete (genre pending,
        -- split done, library map checked, build run/failed, tag names,
        -- size backfill, offline waiting/active)
        for _i, key in ipairs({ "orbitshelf_bo_counts", "orbitshelf_library_totals",
            "orbitshelf_genre_rewrite_pending", "orbitshelf_split_done",
            "orbitshelf_libraries_checked", "orbitshelf_build_running",
            "orbitshelf_build_failed", "orbitshelf_build_steps",
            "orbitshelf_tag_names", "orbitshelf_fmt_size_backfilled",
            "orbitshelf_offline_waiting", "orbitshelf_offline_active",
            "orbitshelf_offline_started" }) do
            O.kept:delSetting(key)
        end
    end
    if O.Libs and O.Libs.forget then pcall(O.Libs.forget) end -- library map in memory goes too
    if O.Genres then
        O.Genres.store = {} -- pinned empty: no reload of wiped genre files
        O.Genres.rev = (O.Genres.rev or 0) + 1
        if O.Genres.forgetLeft then pcall(O.Genres.forgetLeft) end
        if O.Genres.cancelMissing then pcall(O.Genres.cancelMissing) end
    end
    if O.clearGroupMemo then pcall(O.clearGroupMemo) end
    -- Revised again (Bear HIGH): the in-memory library-counts map
    -- goes too, not only its kept key, or stale counts serve from
    -- memory after Delete All
    if O.clearCountsCache then pcall(O.clearCountsCache) end
    O._spine_level = nil
    if O._clearSpineState then pcall(O._clearSpineState) end
    if BoCovers.forget then pcall(BoCovers.forget) end
    onDeviceIdSetChanged()
    -- Revised again (Bear HIGH, late broken copy): recount, and
    -- while anything is left -- including a details-broken copy
    -- set aside after the previous recount, or when the first
    -- recount was already zero -- wipe again and recount again,
    -- up to three extra rounds with a settle pause and a fresh
    -- findBroken() before every recount. The report's ok is only
    -- ever set from the final recount, never from an earlier one.
    local after_f, after_b, parts = 0, 0, {}
    local loose_after_f, loose_after_b = 0, 0
    local function recount()
        findBroken()
        after_f, after_b, parts = 0, 0, {}
        for _i, name in ipairs(broken_targets) do
            local f2, b2 = measure(root .. "/" .. name)
            after_f, after_b = after_f + f2, after_b + b2
            parts[#parts + 1] = string.format("%s %d files/%.1f MB", name, f2, b2 / 1048576)
        end
        for _i, name in ipairs(targets) do
            local f2, b2 = measure(root .. "/" .. name)
            after_f, after_b = after_f + f2, after_b + b2
            parts[#parts + 1] = string.format("%s %d files/%.1f MB", name, f2, b2 / 1048576)
        end
        loose_after_f, loose_after_b = 0, 0
        for _i, path in ipairs(loose_paths) do
            local f2, b2 = measure(path)
            loose_after_f, loose_after_b = loose_after_f + f2, loose_after_b + b2
        end
        after_f, after_b = after_f + loose_after_f, after_b + loose_after_b
        return after_f
    end
    local function wipeAll()
        findBroken()
        for _i, name in ipairs(targets) do
            wipe(root .. "/" .. name)
            lfs.mkdir(root .. "/" .. name)
        end
        for _i, name in ipairs(broken_targets) do
            wipe(root .. "/" .. name) -- gone, not recreated
        end
        for _i, path in ipairs(loose_paths) do wipe(path) end
    end
    recount()
    for round = 1, 3 do
        -- settle, then look again: a broken copy set aside just
        -- after the recount above is found here, not missed
        os.execute("sleep 0.2")
        if recount() == 0 and after_b == 0 then break end
        if cfg.diagnostics then
            logger.info(TAG, string.format(
                "diag: delete-all purge gen %d: %d file(s) left/landed late; wipe round %d",
                purge_gen, after_f, round))
        end
        wipeAll()
        recount()
    end
    -- helpers re-checked at the end: one that outlived the wait
    -- and the wipes means the purge is not verified complete.
    -- test62 (Bear HIGH): recount AFTER that final recheck too --
    -- a helper that landed a file and then died was counted dead
    -- with the landed file never recounted, reporting ok falsely.
    -- If the recount finds landed files and no helper lives, wipe
    -- and recount once more; the report only ever reads the last
    -- recount, taken after the last helper check.
    local function recheckHelpers()
        if helpers_alive <= 0 then return end
        local okU2, util2 = pcall(require, "ffi/util")
        local still = 0
        for _i, pid in ipairs(pids) do
            local okD, done = false, false
            if okU2 and util2.isSubProcessDone then
                okD, done = pcall(util2.isSubProcessDone, pid)
            end
            if not (okD and done) then still = still + 1 end
        end
        helpers_alive = still
    end
    recheckHelpers()
    recount()
    if (after_f > 0 or after_b > 0) and helpers_alive == 0 then
        if cfg.diagnostics then
            logger.info(TAG, string.format(
                "diag: delete-all purge gen %d: %d file(s) landed before the last helper ended; final wipe",
                purge_gen, after_f))
        end
        wipeAll()
        recheckHelpers()
        recount()
    end
    local report = { purge_gen = purge_gen, before_files = before_f, before_bytes = before_b,
        after_files = after_f, after_bytes = after_b, old_removed = old_n,
        loose_files = loose_f, loose_bytes = loose_b,
        freed_bytes = math.max(0, before_b - after_b),
        helpers_killed = helpers_killed,
        helpers_alive = helpers_alive,
        ok = after_f == 0 and after_b == 0 and helpers_alive == 0 }
    -- test58 Bear order7: name any residual cover (1 cover survived test57
    -- delete, identity unknown) instead of only counting it
    local cover_left = {}
    pcall(function()
        for name in lfs.dir(coverDir()) do
            if name ~= "." and name ~= ".." then
                cover_left[#cover_left + 1] = name
                if #cover_left >= 5 then break end
            end
        end
    end)
    report.cover_residual = cover_left
    if cfg.diagnostics then
        logger.info(TAG, "diag: delete-all cover residual:",
            #cover_left > 0 and table.concat(cover_left, ", ") or "none")
        logger.info(TAG, string.format(
            "diag: delete-all purge: %d files/%.1f MB -> %d files/%.1f MB (%s, loose %d files/%.1f MB -> %d), .old in offline folders removed %d, helpers ended %d, stats/history/settings kept%s",
            before_f, before_b / 1048576, after_f, after_b / 1048576,
            table.concat(parts, ", "), loose_f, loose_b / 1048576, loose_after_f,
            old_n, helpers_killed,
            report.ok and " (zero content verified)" or " (PURGE INCOMPLETE)"))
    end
    -- test58 tombstone: empty details index written by purge itself, so
    -- post-delete disk state is self-describing before any restart
    pcall(function()
        local dir = root .. "/details"
        if O.lfs.attributes(dir, "mode") ~= "directory" then
            require("util").makePath(dir)
        end
        local f = io.open(dir .. "/ids.txt", "w")
        if f then f:write("v1\n") f:close() end
    end)
    return report
end

function O.pruneLists()
    local st = listsStore()
    if not st then return end
    -- test59 prune safety (P1 hardening; Bear largely exonerated prune for
    -- test58): never beside a save/refresh/merge/rewrite/helper, and not
    -- within 2 min of a list commit -- defer and retry instead. The keep-set
    -- is every folder any pointer names: page_cache (incl. OFF_KEY), parked
    -- lists, every saved-list file on disk, the last-good manifest current +
    -- previous generations, and recently committed save-rewrite outputs.
    local busy = (O.list_writers and next(O.list_writers) ~= nil and "a list helper is running")
        or ((O.merging or 0) > 0 and "a merge is running")
        or (O.Genres and (O.Genres.running or O.Genres.listing) and "a save build is running")
        or (O.refreshActive and O.refreshActive() and "a refresh is running")
        or (next(rewriting) ~= nil and "a list rewrite is running")
        or (Store._lg.flush_pending and next(Store._lg.flush_pending) ~= nil and "a list flush is unverified")
        or (os.time() - (Store._lg.last_commit_at or 0) < 120 and "a list was committed under 2 min ago")
        or nil
    if busy then
        if cfg.diagnostics then logger.info(TAG, "diag: prune deferred:", busy) end
        if not Store._lg.prune_retry then
            Store._lg.prune_retry = true
            UIManager:scheduleIn(60, function()
                Store._lg.prune_retry = nil
                pcall(O.pruneLists)
            end)
        end
        return
    end
    local keep = {}
    for _k, v in pairs(page_cache) do if isBig(v) then keep[v.dir] = true end end
    for dir in pairs(Store._lg.manifestDirs()) do keep[dir] = true end
    for dir, at in pairs(Store._lg.protected_dirs) do
        -- HIGH4: in-progress/resumable folders heartbeat their registration
        -- (merge step, refresh part, save part), so a live one is always
        -- recent; a committed generation ages out and becomes prunable
        -- once the manifest prev generation has rotated past it
        if O.lfs.attributes(dir, "mode") == "directory" and os.time() - (at or 0) < 1800 then
            keep[dir] = true
        else
            Store._lg.protected_dirs[dir] = nil
        end
    end
    -- every saved-list file on disk names its folder too (lists/, each
    -- library's lists/, parked/<tag>/), whether or not it is loaded
    local scan_ok = true
    local okScan = pcall(function()
        local dirs = listDirs(st)
        local base = st.dir .. "/parked"
        if O.lfs.attributes(base, "mode") == "directory" then
            for d in O.lfs.dir(base) do
                local sub = base .. "/" .. d
                if d ~= "." and d ~= ".." and O.lfs.attributes(sub, "mode") == "directory" then
                    dirs[#dirs + 1] = sub
                end
            end
        end
        for _i, dir in ipairs(dirs) do
            local okDir = pcall(function()
                for name in O.lfs.dir(dir) do
                    if name:match("%.lua$") then
                        local okO, f = pcall(st.LS.open, st.LS, dir .. "/" .. name)
                        local v = okO and f and f:readSetting("data")
                        if isBig(v) then keep[v.dir] = true end
                    end
                end
            end)
            if not okDir then scan_ok = false end
        end
    end)
    if not okScan then scan_ok = false end
    if not scan_ok then
        -- HIGH4 fail closed: a partial keep-set must never prune
        if cfg.diagnostics then logger.info(TAG, "diag: prune aborted: saved-list scan failed (fail closed, nothing removed)") end
        return
    end
    -- test66: several merge finishes each schedule a prune 5 s out;
    -- a second actual prune within a minute, with no list committed
    -- since the last one, can only re-find the same keep-set. Skip
    -- it (the busy/commit deferral above still retries a real one).
    if Store._lg.prune_last_at and os.time() - Store._lg.prune_last_at < 60
            and (Store._lg.last_commit_at or 0) <= Store._lg.prune_last_at then
        if cfg.diagnostics then logger.info(TAG, "diag: prune coalesced: ran under a minute ago, nothing committed since") end
        return
    end
    Store._lg.prune_last_at = os.time()
    listHelper("prune", function()
        local gone, removed, kept = Store.prune(keep)
        return { gone = gone, removed = removed, kept = kept }
    end, function(res)
        if cfg.diagnostics and type(res) == "table" then
            logger.info(TAG, string.format("diag: prune: removed %d folder(s) [%s]; kept [%s]",
                res.gone or 0, table.concat(res.removed or {}, ", "),
                table.concat(res.kept or {}, ", ")))
        end
    end, 300)
end
-- once, a minute after start: folders left by an earlier run (a helper cut off, a list let go)
UIManager:scheduleIn(60, function() pcall(O.pruneLists) end)

local function savePageCache()
    if not G_reader_settings then return end
    -- Keep the cache small: drop entries older than LIST_TTL (4 h)
    local now = os.time()
    local slim = {}
    -- test 36 (TK's log, Dec 17: Offline Library unticked and ticked again, and the shelves
    -- were empty while BookOrbit couldn't be reached): with anything saved offline, the
    -- lists stay however old, so they're only ever gone by Delete
    local keep_all = O.keepLists()
    for k, v in pairs(page_cache) do
        -- Offline Library: lists are kept until they're pulled fresh, however old
        -- test59: a protected big list (title/recent/OFF_KEY) is never
        -- slim-dropped while anything is saved offline, whatever its age --
        -- an emptied set must never be what gets persisted (test58 suspect).
        if type(v) == "table" and type(v.t) == "number"
                and (keep_all or (now - v.t) < LIST_TTL
                    or (Store._lg.protected_keys[k] and isBig(v) and O.keepLists())) then
            slim[k] = v
        elseif Store._lg.protected_keys[k] and isBig(v) and cfg.diagnostics then
            -- nothing saved offline and Offline Library off: the 4 h expiry
            -- still applies, but it is named in the log now
            logger.info(TAG, string.format(
                "diag: saved list %s (%d books @%s) dropped by age (nothing saved offline)",
                k, tonumber(v.total) or 0, Store._lg.dirName(v.dir)))
        end
    end
    for k in pairs(page_cache) do if slim[k] == nil then page_cache[k] = nil end end
    lists_dirty = true
    -- 2.2.18: written a few seconds later (big ones in the background), not only when
    -- KOReader saves its settings (which now skips big lists)
    if O.flushPageCacheSoon then O.flushPageCacheSoon() end
end

-- KOReader is saving its settings: write the lists that changed (each its own file)
-- 2.2.18 (TK Dec 11-12: Restart KOReader hung, and "saved 3 lists in 13020 ms"): a list
-- of thousands of books takes many seconds to write, and it was written on the screen's
-- thread, also while KOReader was shutting down. Big lists (over BIG_LIST books) are now
-- written by a background copy of KOReader as soon as they change, and never at shut-down
-- or sleep (quick): what's on disk then is at most that one change behind.
local function writeList(st, k, v, path)
    -- revised (Bear HIGH): no second writer to a list file a flush
    -- helper already holds. Parked copies live at other paths and
    -- are not gated; the flush helper's own fork predates the
    -- pending mark, so it is not gated either.
    if type(Store._lg.flush_pending) == "table" and Store._lg.flush_pending[k]
            and path == listFile(st, k) then
        if cfg.diagnostics then
            logger.info(TAG, "diag: list", k, "write refused: a flush helper holds it")
        end
        return false
    end
    local okO, f = pcall(st.LS.open, st.LS, path)
    if not (okO and f) then return false end
    f:saveSetting("key", k)
    f:saveSetting("data", v)
    return pcall(f.flush, f)
end
Store._lg.flush_pending = Store._lg.flush_pending or {}
Store._lg.flush_retries = Store._lg.flush_retries or {}
-- test59 HIGH5: a list file counts as written only when its content reads
-- back as this entry (key + signature), never from size alone -- a stale
-- pre-existing file at the same path is not proof the helper landed.
function Store._lg.verifyListFile(st, k, v, path)
    local okO, f = pcall(st.LS.open, st.LS, path)
    if not (okO and f) then return false end
    local kk, vv = f:readSetting("key"), f:readSetting("data")
    if kk ~= k or type(vv) ~= "table" then return false end
    return sig(vv) == sig(v)
end
local function flushPageCache(quick)
    if not lists_dirty then return end
    local purge_gen = O._purge_gen or 0
    local st = listsStore()
    if not st then return end
    local t0 = os.clock()
    local p0 = O.perfNow and O.perfNow()
    local n, left = 0, false
    for k, v in pairs(page_cache) do
        local s = sig(v)
        local path = listFile(st, k)
        -- test61 (Bear CRITICAL, concurrent flush race): one writer per
        -- list file; a second flush while a helper holds this key waits
        -- for the reap instead of racing its LuaSettings write
        if s and Store._lg.flush_pending[k] then
            left = true
        elseif s and (written[k] ~= s or at[k] ~= path) then
            local big = type(v.items) == "table" and #v.items > BIG_LIST
            local util = big and require("ffi/util")
            local free_kb = O.Genres and O.Genres.memFreeKB and O.Genres.memFreeKB()
            if big and (quick or (free_kb and free_kb < 60 * 1024)) then
                left = true -- written next time a list is saved, in the background (test58 alloc guard)
            elseif big and util and util.runInSubProcess then
                local pid = util.runInSubProcess(function()
                    collectgarbage("stop") -- leaves KOReader's memory alone (see runWorker)
                    pcall(function() -- test 28b: ended before KOReader if memory runs out
                        local f = io.open("/proc/self/oom_score_adj", "w")
                        if f then f:write("800") f:close() end
                    end)
                    -- test 28: and out to storage before the helper ends (a hard reset right
                    -- after lost it)
                    if writeList(st, k, v, path) then pcall(os.execute, "sync") end
                end)
                if pid then
                    -- test59 HIGH5: NOT marked written at fork. written/at
                    -- are set in the reap, after the file content verifies
                    -- as this entry; until then the list stays dirty and
                    -- prune defers (flush pending). A killed helper leaves
                    -- the old file, which does not verify, so it retries.
                    local prev = at[k]
                    -- Revised again (Bear HIGH): the pending mark is
                    -- this helper's own token, not the signature. A
                    -- killed flush's reap can then never clear a
                    -- newer flush's mark for a same-signature entry.
                    local pending_token = { sig = s, pid = pid }
                    Store._lg.flush_pending[k] = pending_token
                    left = true
                    O.list_writers = O.list_writers or {}
                    O.list_writers[pid] = "flush"
                    local ticks = 0
                    local function reap()
                        ticks = ticks + 1
                        if ticks > 150 and not util.isSubProcessDone(pid) then
                            pcall(util.terminateSubProcess, pid) -- HIGH12: no reap polls forever
                        end
                        if util.isSubProcessDone(pid) then
                            O.list_writers[pid] = nil
                            if O.helperEnded then pcall(O.helperEnded) end
                            if Store._lg.flush_pending[k] == pending_token then
                                Store._lg.flush_pending[k] = nil
                            end
                            if purge_gen ~= (O._purge_gen or 0) then
                                if cfg.diagnostics then
                                    logger.info(TAG, "diag: flush reap for", k, "dropped: Delete All ran meanwhile")
                                end
                                return
                            end
                            if page_cache[k] ~= v and sig(page_cache[k]) ~= s then
                                lists_dirty = true -- superseded meanwhile; the new entry flushes itself
                                if O.flushPageCacheSoon then O.flushPageCacheSoon() end
                                return
                            end
                            if Store._lg.verifyListFile(st, k, v, path) then
                                if prev and prev ~= path then os.remove(prev) os.remove(prev .. ".old") end
                                written[k], at[k] = s, path
                                Store._lg.flush_retries[k] = nil
                                -- revised (Bear HIGH): never wipe the
                                -- dirty flag here. Other keys may have
                                -- changed while this helper ran; only a
                                -- flush pass that re-checks every key
                                -- may clear it. Stay dirty and let that
                                -- pass run (it clears the flag itself
                                -- when everything is verified written).
                                lists_dirty = true
                                if next(Store._lg.flush_pending) == nil
                                        and O.flushPageCacheSoon then
                                    UIManager:scheduleIn(1, function()
                                        pcall(O.flushPageCacheSoon)
                                    end)
                                end
                                if cfg.diagnostics then
                                    logger.info(TAG, string.format(
                                        "diag: saved list %s verified on disk (%d books%s); persist complete",
                                        k, entryCount(v), isBig(v) and (" @" .. Store._lg.dirName(v.dir)) or ""))
                                end
                                pcall(Store._lg.writeManifest, "flush verified " .. k)
                            else
                                written[k] = nil
                                lists_dirty = true
                                Store._lg.flush_retries[k] = (Store._lg.flush_retries[k] or 0) + 1
                                if cfg.diagnostics then
                                    logger.info(TAG, string.format(
                                        "diag: list %s not verified after its helper (try %d); kept dirty, retry scheduled",
                                        k, Store._lg.flush_retries[k]))
                                end
                                if Store._lg.flush_retries[k] <= 3 and O.flushPageCacheSoon then
                                    UIManager:scheduleIn(10, function() pcall(O.flushPageCacheSoon) end)
                                end
                            end
                            return
                        end
                        UIManager:scheduleIn(2, reap)
                    end
                    UIManager:scheduleIn(2, reap)
                else
                    left = true
                end
            elseif writeList(st, k, v, path) and Store._lg.verifyListFile(st, k, v, path) then
                -- kept somewhere else before (2.2.17's first test, a renamed library): moved
                if at[k] and at[k] ~= path then os.remove(at[k]) os.remove(at[k] .. ".old") end
                written[k], at[k], n = s, path, n + 1
                Store._lg.flush_retries[k] = nil
            else
                -- test59 HIGH7: a failed/skipped write stays dirty and retries
                left = true
                if cfg.diagnostics then logger.info(TAG, "diag: list", k, "write failed/unverified; kept dirty") end
            end
        end
    end
    -- lists that are gone (2.2.18 test 28: not while a helper is still writing one)
    -- test59: a protected list file is never deleted here just because the
    -- in-memory entry is absent (reclaim/restart emptied set): only an
    -- explicit delete (O._lists_deleted, set by manifestClear) lets it go.
    local writing = O.list_writers and next(O.list_writers) ~= nil
    if writing then left = true end -- HIGH7: sweep skipped = still dirty, retry later
    for k in pairs(writing and {} or written) do
        if page_cache[k] == nil then
            if Store._lg.protected_keys[k] and not O._lists_deleted
                    and not (type(O._lists_deleted_keys) == "table"
                        and O._lists_deleted_keys[k]) then
                if cfg.diagnostics then
                    logger.info(TAG, "diag: persist guard: saved-list file for", k,
                        "kept (entry absent in memory, no explicit delete)")
                end
            else
                local path = at[k] or listFile(st, k)
                os.remove(path)
                os.remove(path .. ".old")
                written[k], at[k] = nil, nil
            end
        end
    end
    if not (O._lists_deleted and next(page_cache) == nil) then O.Libs.save() end
    lists_dirty = left or next(Store._lg.flush_pending) ~= nil
    -- HIGH7: the legacy single file / settings cache go only after a
    -- verified commit (nothing left dirty or pending), never before it
    if not lists_dirty then
        local old = require("datastorage"):getDataDir() .. "/orbitshelf-lists.lua"
        if O.lfs.attributes(old, "mode") == "file" then os.remove(old) os.remove(old .. ".old") end
        if G_reader_settings and G_reader_settings:readSetting(CACHE_KEY) ~= nil then
            G_reader_settings:delSetting(CACHE_KEY)
        end
    elseif O.flushPageCacheSoon and not quick then
        UIManager:scheduleIn(15, function() pcall(O.flushPageCacheSoon) end)
    end
    if n > 0 and O.perf then O.perf("save: lists", p0) end
    -- test59: a persist line on every write, with counts and folder names,
    -- and the last-good manifest refreshed from what is actually installed
    if n > 0 then pcall(Store._lg.writeManifest, "flush") end
    if cfg.diagnostics and n > 0 then
        local big_n, small_n, inv = Store._lg.savedListInventory()
        O.logger.info(O.TAG, string.format(
            "diag: saved %d list%s in %d ms; saved lists now %d on disk, %d in memory; %s",
            n, n == 1 and "" or "s", math.floor((os.clock() - t0) * 1000),
            big_n, small_n, inv ~= "" and inv or "no protected list"))
    end
end

-- forget every saved list (the table itself stays: other files hold it)
local function clearPageCache()
    for k in pairs(page_cache) do page_cache[k] = nil end
    if O.manifestClear then pcall(O.manifestClear) end -- explicit clear: no resurrection
    onDeviceIdSetChanged()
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
    -- test58: master on + explicit BookOrbit status: downloaded books keep
    -- BookOrbit's badge too (was stripped, shelf read stale sidecar)
    local master_status = O.boActive() and type(rec.bookorbit_status) == "string"
        and rec.bookorbit_status ~= ""
    if (rec.downloaded and not master_status) or rec.bookorbit_status == nil then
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

local function recordFromBo(book, nofill)
    local id = book.id
    local fp = liveBookPath(id)
    local cv = coverVersion(book)
    local cover = coverPathFor(id, cv)
    if not cover and cfg.offline_library then
        -- queue background fetch into the shared BookOrbit cache folder
        -- test 20 (TK's log: ~2,350 covers in 10 min with Offline Library off, most cut
        -- again at the 600 cap): without Offline Library only the pages you look at ask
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
    local rec = {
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
    }
    -- test 29: a whole list's details are filled in one go (Offline.fillMany), not per book
    if not nofill then Offline.fill(rec, true) end
    return applyReadState(rec)
end

-- where a record's book is now, its cover, and its saved details
-- (test 29: details filled from the files once per record, many at a time)
local function prepOne(rec, i, need_fill, no_want)
    if type(rec) ~= "table" or not rec.bookorbit_id then return end
    -- on the device or not, as of now (a download or a removal since the list was saved)
    local live = liveBookPath(rec.bookorbit_id)
    if live then
        rec.filepath, rec.downloaded = live, true
    else
        rec.filepath, rec.downloaded = "bookorbit://" .. tostring(rec.bookorbit_id), nil
    end
    local path = coverPathFor(rec.bookorbit_id, rec.bookorbit_cv)
    -- test66 revised (Bear prepSpine risk): the cover index is trusted
    -- for up to 30 min, so a cover deleted since it was built comes
    -- back as a dangling path (blank face). prepOne is bounded, so
    -- prove the file here, drop the stale index entry, and fall back
    -- to the exact cover file (record's version, then the saved one).
    if path and lfs.attributes(path, "mode") ~= "file" then
        if BoCovers.dropIndex then BoCovers.dropIndex(rec.bookorbit_id) end
        path = (BoCovers.exactPath and BoCovers.exactPath(rec.bookorbit_id, rec.bookorbit_cv))
            or (Offline.cvOf and BoCovers.exactPath
                and BoCovers.exactPath(rec.bookorbit_id, Offline.cvOf(rec.bookorbit_id)))
            or nil
    end
    if path then
        rec.cover_image_path = path
    elseif rec.cover_image_path
            and lfs.attributes(rec.cover_image_path, "mode") ~= "file" then
        -- stale path from an earlier prep: clear it so the placeholder
        -- card / page-scope fetch takes over instead of a blank face
        if BoCovers.dropIndex then BoCovers.dropIndex(rec.bookorbit_id) end
        rec.cover_image_path = nil
    end
    -- test66 revised2 (Bear supplement): spine heavy slices pass
    -- no_want -- a whole level prepping in slices must not queue a
    -- cover fetch for every missing cover; the page on screen asks
    -- for its own covers (wantNow), shown covers first.
    if not path and not no_want and (cfg.offline_library or (i and i <= 16)) then
        -- test 20: without Offline Library only the first few (home screens, Side
        -- Panel); a shelf asks for the page it shows
        BoCovers.want(rec.bookorbit_id, rec.bookorbit_cv)
    end
    local patch = Store.patches[tonumber(rec.bookorbit_id) or -1]
    if patch then
        for k, v in pairs(patch) do
            if v == false then rec[k] = nil else rec[k] = v end
        end
    end
    local has = cfg.offline_library and Offline.has(rec.bookorbit_id)
    if has and not rec.bookorbit_saved then
        if need_fill then need_fill[#need_fill + 1] = rec else Offline.fill(rec, true) end
    elseif not has and rec.bookorbit_saved then
        Offline.unfill(rec)
    end
    applyReadState(rec)
end

local function refreshCoverPaths(items)
    if type(items) ~= "table" or Store.isView(items) then return items end
    local need = {}
    for _i, rec in ipairs(items) do prepOne(rec, _i, need) end
    if #need > 0 then
        Offline.fillMany(need, true)
        for i = 1, #need do applyReadState(need[i]) end
    end
    return items
end
Store.prep = function(rec) prepOne(rec, nil, nil) end

-- test 42 (Board 118, TK Dec 19: "with wifi on, shouldnt it fetch covers"): a spine page asks
-- for the covers of the books and folders on it and on the next page, once per page, with
-- Wi-Fi on; the shelf is drawn again once they're all in. Nothing while asleep.
-- test55: the on-disk half runs Wi-Fi off too (offline covers already saved
-- are applied to folders/first_book/members); only fetching needs Wi-Fi.
-- A page whose ask was truncated (48 cap) or starved (offline / no cover id /
-- already tried / fetch missed) does not keep spine_asked_at, so the next
-- draw asks again for what is still missing instead of never.
local spine_asked_at
-- test 42 (TK Dec 19, the Bookshelf dev: a spine refetch is the whole shelf): covers that land
-- for a spine page go straight onto the records and folders Bookshelf already holds; only those
-- books' drawn spines are dropped (SpineShelf.invalidateBook) and the page is drawn again. No
-- sourceChanged (that fetched all 14,801 books again)
local spine_wait -- { bw = , by_id = { [id] = { tables } } }
function O._clearSpineState() spine_asked_at, spine_wait = nil, nil end
-- test55 spine cover helpers (one local, 200-local limit). Existence is only
-- stat-checked for bounded sets (a page, a folder face); whole-list passes
-- use the cover index alone. A stale cover path is cleared and dropped from
-- the index so fallback/fetch can replace it instead of trusting it.
local SC = {}
function SC.exists(path)
    return type(path) == "string" and path ~= ""
        and lfs.attributes(path, "mode") == "file"
end
function SC.apply(t, path)
    if type(t) ~= "table" or not path then return false end
    local changed = t.cover_image_path ~= path or t.has_cover ~= true
    t.cover_image_path, t.has_cover = path, true
    return changed
end
function SC.valid(t, id, check) -- existing cover path; check=false trusts it (whole-list: no stats)
    if type(t) ~= "table" then return nil end
    local path = t.cover_image_path
    if path and (check == false or SC.exists(path)) then t.has_cover = true return path end
    if path then
        t.cover_image_path, t.has_cover = nil, false
        if id and BoCovers.dropIndex then BoCovers.dropIndex(id) end
    end
    return nil
end
function SC.disk(id, cv) -- index, then exact file (offline-saved cover)
    if not id then return nil end
    local path = BoCovers.indexPath and BoCovers.indexPath(id) or nil
    if path and SC.exists(path) then return path end
    if path then BoCovers.dropIndex(id) end
    path = BoCovers.exactPath and BoCovers.exactPath(id, cv) or nil
    if not path and Offline.cvOf then
        path = BoCovers.exactPath(id, Offline.cvOf(id))
    end
    return path
end
-- folder + first_book fields and face: first_book filled from books[1],
-- cover id/version from first_book when the folder has none, face from the
-- folder's cover id, else first_book's own cover, else any member's indexed
-- cover (member scan bounded). disk=true allows exact-file checks (page
-- scope); disk=false is index-only (whole-list scope).
function SC.folder(r, disk)
    if type(r) ~= "table" or not r.is_folder then return nil end
    if type(r.books) == "table" and not r.first_book then r.first_book = r.books[1] end
    local fb = type(r.first_book) == "table" and r.first_book or nil
    if fb then
        if fb.source_kind == nil then fb.source_kind = SOURCE_ID end
        if not fb.filepath and fb.bookorbit_id then
            fb.filepath = "bookorbit://" .. tostring(fb.bookorbit_id)
        end
        if not r.bookorbit_cid and fb.bookorbit_id then
            r.bookorbit_cid, r.bookorbit_ccv = fb.bookorbit_id, fb.bookorbit_cv
        end
    end
    local path = SC.valid(r, r.bookorbit_cid, disk)
    if not path and r.bookorbit_cid then
        local ccv = r.bookorbit_ccv ~= "" and r.bookorbit_ccv or nil
        path = disk and SC.disk(r.bookorbit_cid, ccv)
            or (BoCovers.indexPath and BoCovers.indexPath(r.bookorbit_cid))
        if path then SC.apply(r, path) end
    end
    if fb and fb.bookorbit_id then
        local fp = SC.valid(fb, fb.bookorbit_id, disk)
        if not fp then
            fp = disk and SC.disk(fb.bookorbit_id, fb.bookorbit_cv)
                or (BoCovers.indexPath and BoCovers.indexPath(fb.bookorbit_id))
            if fp then SC.apply(fb, fp) end
        end
        if not path and fp then path = fp SC.apply(r, path) end
        if path and not fp and tonumber(r.bookorbit_cid) == tonumber(fb.bookorbit_id) then
            SC.apply(fb, path)
        end
    end
    if not path and type(r.books) == "table" then
        for j = 1, math.min(#r.books, disk and 32 or 16) do
            local b = r.books[j]
            if type(b) == "table" and b.bookorbit_id then
                local mp = SC.valid(b, b.bookorbit_id, disk)
                    or (BoCovers.indexPath and BoCovers.indexPath(b.bookorbit_id))
                if mp then
                    SC.apply(b, mp)
                    path = mp
                    SC.apply(r, path)
                    break
                end
            end
        end
    end
    if not path then r.has_cover = false end
    return path
end
function O.spineCoversLanded()
    local w = spine_wait
    spine_wait = nil
    if not w then return false end
    local okS, SS = pcall(require, "lib/bookshelf_spine_shelf")
    local n, asked_ids, delivered_ids, missed_ids, fallback = 0, 0, 0, 0, 0
    for id, list in pairs(w.by_id) do
        asked_ids = asked_ids + 1
        local p = BoCovers.path(id, list[1] and list[1].cv)
        if p and not SC.exists(p) then -- index trusted a cover that is gone
            BoCovers.dropIndex(id)
            p = SC.disk(id, list[1] and list[1].cv)
        end
        if p then delivered_ids = delivered_ids + 1 else missed_ids = missed_ids + 1 end
        for _i, it in ipairs(list) do
            local pp = p or SC.disk(id, it.cv)
            if pp and SC.apply(it.t, pp) then
                n = n + 1
                if okS and SS and SS.invalidateBook and it.t.filepath then pcall(SS.invalidateBook, it.t.filepath, true) end
            elseif not pp then
                if it.t.is_folder then
                    -- folder face from first_book / any member cover on disk,
                    -- existence-checked, stale member paths invalidated
                    if SC.folder(it.t, true) then
                        fallback = fallback + 1
                        n = n + 1
                        if okS and SS and SS.invalidateBook and it.t.filepath then pcall(SS.invalidateBook, it.t.filepath, true) end
                    end
                elseif not it.t.cover_image_path then
                    it.t.has_cover = false
                end
            end
            -- folder and its first_book carry the same face when they are
            -- the same book
            local fb = it.t.is_folder and type(it.t.first_book) == "table"
                and it.t.first_book or nil
            if fb and tonumber(fb.bookorbit_id) == tonumber(id) and it.t.cover_image_path then
                SC.apply(fb, it.t.cover_image_path)
            end
        end
    end
    if missed_ids > 0 then spine_asked_at = nil end -- starved: ask again
    if cfg.diagnostics then
        logger.info(TAG, string.format(
            "diag: spine page covers: asked %d ids, delivered %d, missed %d (no cover file: fetch failed/absent), folder fallback %d, applied %d, drawn again without a refetch%s",
            asked_ids, delivered_ids, missed_ids, fallback, n,
            missed_ids > 0 and " (asked_at cleared: starved)" or ""))
    end
    if n == 0 then return true end
    local bw = w.bw
    local live = package.loaded["lib/bookshelf_widget"]
    live = live and live.live
    if bw and live == bw and not require("device").screen_saver_mode then
        pcall(function()
            if type(bw._swapShelvesInPlace) == "function" then bw:_swapShelvesInPlace()
            elseif type(bw._rebuild) == "function" then bw:_rebuild() end
            UIManager:setDirty(bw, "ui")
        end)
    end
    return true
end

function O.spinePageCovers(bw)
    -- test66: Bookshelf restores its 32 MB sized-cover budget on its
    -- own use (124 re-caps in test64); clamp again before this page's
    -- covers are applied/redrawn, not only on memory paths after it
    if O.clampCoverBudget then pcall(O.clampCoverBudget, "spine page covers") end
    if require("device").screen_saver_mode then return end
    local lvl = O._spine_level and O._spine_level.out
    if type(lvl) ~= "table" or type(bw) ~= "table" then return end
    local cursor = tonumber(bw._cursor) or 1
    local key = tostring(lvl) .. "#" .. cursor
    if key == spine_asked_at then return end
    local wifi = isWifiOn()
    local stop = cursor + 40
    pcall(function()
        local pg = bw:_spinePageIndexForCursor(cursor)
        local c3 = pg and bw:_spineCursorForPage(pg + 2)
        if tonumber(c3) and c3 > cursor then stop = c3 - 1 end
    end)
    local want = {}
    local wait = { bw = bw, by_id = {} }
    local seen_n, have_n, no_id_n, fallback_n = 0, 0, 0, 0
    local missing_n, truncated, disk_left, asked_ids = 0, false, 64, {}
    local missing_who = {} -- test56: identity of missing covers (was count only)
    local function note(id, t, cv)
        id = tonumber(id)
        if not id then return end
        wait.by_id[id] = wait.by_id[id] or {}
        table.insert(wait.by_id[id], { t = t, cv = cv })
    end
    local function ask(id, t, cv)
        if not id or t.cover_image_path then return end
        note(id, t, cv) -- every table waiting on this id, asked once
        if asked_ids[id] then return end
        asked_ids[id] = true
        missing_n = missing_n + 1
        if #missing_who < 8 then
            missing_who[#missing_who + 1] = string.format("%s id=%s cv=%s%s",
                tostring(t.title or t.name or "?"), tostring(id), tostring(cv),
                t.is_folder and " (folder)" or "")
        end
        if not wifi then return end -- offline: disk fallback only, no fetch
        if #want >= 48 then truncated = true return end
        want[#want + 1] = { bookorbit_id = id, bookorbit_cv = cv }
    end
    for i = cursor, math.min(stop, #lvl) do
        local r = lvl[i]
        if type(r) == "table" then
            seen_n = seen_n + 1
            if r.is_folder then
                local had = r.cover_image_path ~= nil
                if SC.folder(r, true) then
                    have_n = have_n + 1
                    if not had then fallback_n = fallback_n + 1 end
                else
                    if not r.bookorbit_cid then no_id_n = no_id_n + 1 end
                    ask(r.bookorbit_cid,
                        r, r.bookorbit_ccv ~= "" and r.bookorbit_ccv or nil)
                end
                if type(r.books) == "table" then
                    for j = 1, #r.books do
                        if j > 512 or (wifi and #want >= 48 and j > 64) then
                            truncated = true -- rest asked on a later draw
                            break
                        end
                        local b = r.books[j]
                        if type(b) == "table" and b.bookorbit_id then
                            local have_b = b.cover_image_path
                                and (disk_left <= 0 or SC.valid(b, b.bookorbit_id))
                            if disk_left > 0 and b.cover_image_path then
                                disk_left = disk_left - 1
                            end
                            if not have_b then
                                local mp = BoCovers.indexPath
                                    and BoCovers.indexPath(b.bookorbit_id)
                                if not mp and disk_left > 0 then
                                    disk_left = disk_left - 1
                                    mp = SC.disk(b.bookorbit_id, b.bookorbit_cv)
                                end
                                if mp then SC.apply(b, mp) end
                            end
                            ask(b.bookorbit_id, b, b.bookorbit_cv)
                        end
                    end
                elseif type(r.first_book) == "table" and r.first_book.bookorbit_id then
                    ask(r.first_book.bookorbit_id, r.first_book,
                        r.first_book.bookorbit_cv)
                end
            elseif r.bookorbit_id then
                if SC.valid(r, r.bookorbit_id) then
                    have_n = have_n + 1
                else
                    local mp = disk_left > 0 and SC.disk(r.bookorbit_id, r.bookorbit_cv)
                    if disk_left > 0 then disk_left = disk_left - 1 end
                    if mp then SC.apply(r, mp) have_n = have_n + 1
                    else ask(r.bookorbit_id, r, r.bookorbit_cv) end
                end
            end
        end
    end
    local accepted = 0
    if #want > 0 then
        -- merge into a wait still outstanding for this shelf, so a truncated
        -- page's earlier chunk is not forgotten when the next chunk asks
        if spine_wait and spine_wait.bw == bw then
            for id, list in pairs(wait.by_id) do
                spine_wait.by_id[id] = spine_wait.by_id[id] or {}
                for _j, it in ipairs(list) do
                    table.insert(spine_wait.by_id[id], it)
                end
            end
        else
            spine_wait = wait
        end
        accepted = BoCovers.wantNow(want, true) or 0
        if accepted < #want then truncated = true end -- tried/capped: starved
    end
    local starved = missing_n > 0 and accepted == 0
    if truncated or starved then
        spine_asked_at = nil -- next draw asks for what is still missing
    else
        spine_asked_at = key
    end
    if cfg.diagnostics then
        logger.info(TAG, string.format(
            "diag: spine page covers: seen %d, already have %d, asked %d (accepted %d), folder fallback %d, no cover id %d, missing %d%s%s%s",
            seen_n, have_n, #want, accepted, fallback_n, no_id_n, missing_n,
            wifi and "" or " (offline: disk fallback only)",
            truncated and " (truncated: asked_at cleared)" or "",
            starved and " (starved: asked_at cleared)" or ""))
        if missing_n > 0 then
            logger.info(TAG, "diag: spine page covers missing who:",
                table.concat(missing_who, "; "),
                missing_n > #missing_who and ("(+" .. (missing_n - #missing_who) .. " more)") or "")
        end
    end
end

-- 2.2.18 test 35: a spine shelf's whole level (light records, see orbitshelf_store.lua): the
-- books on this Kobo get the full preparation; the rest only what can change (where the book
-- is, its cover once it's there, a status changed meanwhile, the read state). Each record
-- once per hand-over, however many folders it stands in.
-- test 42 (TK Dec 19): Bookshelf asks for a spine level again every 30 s of swiping (its own
-- list keeps 30 s), and each time all 14,801 records went through this. Now only when something
-- they depend on changed: the books on this Kobo, edits waiting (patches), the Queue, a book
-- closed (O.prepSpineDirty), covers landed (BoCovers._gen), or 10 minutes passed.
-- test55: heavy prep stays capped at the first 2,000, but a cheap whole-list
-- pass (cover-index hit per book, no stats) now covers the rest too, folders
-- and their first_book included, so has_cover/cover_image_path are true past
-- 2,000 wherever a cover is already on the Kobo. On-device books past 2,000
-- still get full prep (bounded by how many are on the device).
local prep_sig = setmetatable({}, { __mode = "k" })
O._prep_token = 0 -- test56: newest spine prep owns the heavy slices
local prep_gen = 0
function O.prepSpineDirty() prep_gen = prep_gen + 1 end
function O.prepSpine(list)
    if type(list) ~= "table" then return end
    -- test66: clamp before the level is handed to Bookshelf to draw
    -- (see spinePageCovers: the budget is restored on Bookshelf use)
    if O.clampCoverBudget then pcall(O.clampCoverBudget, "spine list prep") end
    local t0 = O.perfNow and O.perfNow()
    local on = onDeviceIdSet()
    local n_on, n_patch = 0, 0
    for _k in pairs(on) do n_on = n_on + 1 end
    for _k in pairs(Store.patches or {}) do n_patch = n_patch + 1 end
    if BoCovers.indexPath then BoCovers.indexPath(0) end -- index built once, _gen stable
    local psig = table.concat({ #list, n_on, n_patch,
        O.Queue and O.Queue.count and O.Queue.count() or 0, prep_gen,
        BoCovers._gen or 0 }, ":")
    local was = prep_sig[list]
    if was and was.sig == psig and os.time() - was.at < 600 then
        if cfg.diagnostics then logger.info(TAG, "diag: spine list prep skipped (nothing changed)") end
        return
    end
    prep_sig[list] = { sig = psig, at = os.time() }
    local patches = Store.patches
    local prep_n = math.min(#list, 2000) -- test 50: heavy-prep cap; cheap pass below is whole-list
    local prepped, cover_n, folder_n = {}, 0, 0
    -- test56: heavy prep (prepOne/read-state) is chunked after the cheap
    -- whole-list pass, so handing Bookshelf the level no longer holds the
    -- screen for seconds. Every record still leaves here tappable
    -- (filepath + has_cover set in the cheap pass); heavy fields land in
    -- slices and the shelf is told once they are in.
    local heavy = {}
    O._prep_token = (O._prep_token or 0) + 1
    local my_token = O._prep_token
    for i = 1, #list do
        local r = list[i]
        if type(r) == "table" and r.is_folder then
            folder_n = folder_n + 1
            if SC.folder(r, false) then cover_n = cover_n + 1 end
            local fb = type(r.first_book) == "table" and r.first_book or nil
            local fid = fb and tonumber(fb.bookorbit_id)
            if fid and on[fid] and not prepped[fid] then
                prepped[fid] = true
                heavy[#heavy + 1] = { rec = fb, folder = r }
            end
        else
            local id = type(r) == "table" and tonumber(r.bookorbit_id) or nil
            if id then
                if r.source_kind == nil then r.source_kind = SOURCE_ID end
                if on[id] then
                    prepped[id] = true
                    if not r.filepath then r.filepath = "bookorbit://" .. tostring(id) end
                    if not r.cover_image_path and BoCovers.indexPath then
                        r.cover_image_path = BoCovers.indexPath(id)
                    end
                    heavy[#heavy + 1] = { rec = r }
                elseif i <= prep_n and not on[id] then
                    if r.downloaded or not r.filepath then
                        r.filepath, r.downloaded = "bookorbit://" .. tostring(id), nil
                    end
                    -- test66 revised2 (Bear supplement): exact cover
                    -- proof for the first 2,000 (stale path cleared,
                    -- cover saved since the index found by exact file)
                    -- runs in the time-sliced heavy prep below, not
                    -- here: up to ~2,000 synchronous stats on FAT in
                    -- this pass could freeze the hand-over on device.
                    -- This pass stays index-only, like past 2,000; the
                    -- page scope still proves what it draws.
                    if not r.cover_image_path and BoCovers.indexPath then
                        r.cover_image_path = BoCovers.indexPath(id)
                    end
                    local patch = patches[id]
                    if patch then
                        for k, v in pairs(patch) do
                            if v == false then r[k] = nil else r[k] = v end
                        end
                    end
                    heavy[#heavy + 1] = { rec = r, read_state = true, cover_proof = true }
                else -- past 2,000, not on device: cheap index-only pass
                    if r.downloaded or not r.filepath then
                        r.filepath, r.downloaded = "bookorbit://" .. tostring(id), nil
                    end
                    if not r.cover_image_path and BoCovers.indexPath then
                        r.cover_image_path = BoCovers.indexPath(id)
                    end
                    local patch = patches[id]
                    if patch then
                        for k, v in pairs(patch) do
                            if v == false then r[k] = nil else r[k] = v end
                        end
                    end
                end
                r.has_cover = r.cover_image_path ~= nil
                if r.has_cover then cover_n = cover_n + 1 end
                -- test61: Bookshelf's placeholder card and caption read
                -- author/title; make sure both are on the record, and
                -- mark coverless books so the placeholder is the clean
                -- title+author card, never a blank
                if (type(r.author) ~= "string" or r.author == "")
                        and type(r.authors) == "table" then
                    local a = r.authors[1]
                    r.author = type(a) == "table" and a.name or a or r.author
                end
                r.orbit_placeholder = not r.has_cover
                    and ((Offline.noCover and Offline.noCover(id))
                        and "no-cover-on-server" or "not-saved-offline") or nil
            end
        end
    end
    if cfg.diagnostics then
        logger.info(TAG, string.format(
            "diag: spine list prep: %d records (%d folders), %d with cover on disk (whole-list index pass, heavy prep first %d + on-device, %d heavy in slices)",
            #list, folder_n, cover_n, prep_n, #heavy))
    end
    if t0 and O.perf then O.perf("lists: spine list prepared (" .. #list .. " books)", t0) end
    if #heavy == 0 then return end
    local hi, proofs, slice_max_ms = 0, 0, 0
    local slice
    slice = function()
        if my_token ~= O._prep_token then return end -- a newer prep owns it
        local s0 = O.perfNow and O.perfNow() or 0
        local n = 0
        while hi < #heavy do
            hi = hi + 1
            local job = heavy[hi]
            if job.read_state then
                if job.cover_proof then
                    -- exact proof, sliced (see cheap pass note): a
                    -- stale path is cleared, a cover saved since the
                    -- index was built is found by its exact file
                    proofs = proofs + 1
                    local r, id = job.rec, tonumber(job.rec.bookorbit_id)
                    if id and not SC.valid(r, id) then
                        local mp = SC.disk(id, r.bookorbit_cv)
                        if mp then r.cover_image_path = mp end
                    end
                    r.has_cover = r.cover_image_path ~= nil
                    r.orbit_placeholder = not r.has_cover
                        and ((Offline.noCover and Offline.noCover(id))
                            and "no-cover-on-server" or "not-saved-offline") or nil
                end
                applyReadState(job.rec)
            else
                prepOne(job.rec, nil, nil, true)
                if job.folder and job.rec.cover_image_path then SC.folder(job.folder, false) end
            end
            n = n + 1
            -- test67 (Bear): check every 4 jobs, not 32 -- proof
            -- stats on FAT dominate and 32 overshot to 295 ms on
            -- device; target longest slice <50 ms, diag kept
            if n % 4 == 0 and O.perfNow and O.perfNow() - s0 >= 10 then break end
            if not O.perfNow and n >= 200 then break end
        end
        if O.perfNow then
            local ms = O.perfNow() - s0
            if ms > slice_max_ms then slice_max_ms = ms end
        end
        if hi < #heavy then
            UIManager:scheduleIn(0.01, slice)
        else
            if cfg.diagnostics then
                logger.info(TAG, string.format(
                    "diag: spine heavy prep done: %d records in slices, %d exact cover proofs, longest slice %.1f ms",
                    #heavy, proofs, slice_max_ms))
            end
            local bs = getBookshelf()
            if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
        end
    end
    UIManager:nextTick(slice)
end

-- A saved list that's over cache_ttl old (30 min) is shown as it is, and a fresh copy
-- is fetched in the background worker; the shelf is redrawn only if the list changed.
-- (Before 1.2.10 the shelf waited on the network, about 1 s, before showing.)
local refreshing = {}
-- test59 single-flight: other writers (save build, prune) ask here
function O.refreshActive() return next(refreshing) ~= nil end
Store._lg.refresh_gen = 0
-- test59 HIGH15: a refresh slot is { gen, token, heartbeat }, not a bare
-- timestamp. Only the owning generation clears it (an old completion must
-- not clear a newer slot or overwrite its wait), the heartbeat is touched
-- on every part so sleep-aged slots are distinguishable from live ones,
-- and coalescing is pair-only (a non-pair key defers and retries instead
-- of returning "handled" with nothing ever landing).
Store._lg.refresh_slots = {}
function O.refreshSlotAcquire(key, gen)
    local slot = Store._lg.refresh_slots[key]
    if slot and slot.gen ~= gen and os.time() - (slot.heartbeat or 0) < 900 then
        return nil
    end
    Store._lg.refresh_slots[key] = { gen = gen, token = O._refresh_token or 0,
        t = os.time(), heartbeat = os.time() }
    refreshing[key] = os.time()
    return gen
end
function O.refreshSlotBeat(key, gen)
    local slot = Store._lg.refresh_slots[key]
    if slot and slot.gen == gen then
        slot.heartbeat = os.time()
        refreshing[key] = os.time()
    end
end
function O.refreshSlotRelease(key, gen)
    local slot = Store._lg.refresh_slots[key]
    if slot and slot.gen == gen then
        Store._lg.refresh_slots[key] = nil
        refreshing[key] = nil
        return true
    end
    if not slot and gen == nil then refreshing[key] = nil return true end
    return false
end

local function listSignature(items)
    local parts = {}
    for _i, r in ipairs(items or {}) do
        -- the reading status and progress too (1.3.0): a change there is saved and redrawn
        parts[#parts + 1] = tostring(r.bookorbit_id) .. ":" .. tostring(r.bookorbit_cv)
            .. ":" .. tostring(r.bookorbit_status) .. ":" .. tostring(r.bookorbit_pct)
    end
    return table.concat(parts, ",")
end

-- 2.2.18: the whole library by title and newest first are one list in two orders. key is the
-- order wanted; nil when it can't be sorted here (newest first needs every book's date)
local PAIR = { ["sort=title"] = "sort=recently_added", ["sort=recently_added"] = "sort=title" }
local function sortLibrary(items, key)
    local list, dated = {}, 0
    for k = 1, #items do
        list[k] = items[k]
        if tonumber(items[k].added_time) then dated = dated + 1 end
    end
    if key == "sort=title" then
        table.sort(list, function(a, b)
            local ta, tb = tostring(a.title or ""):lower(), tostring(b.title or ""):lower()
            if ta ~= tb then return ta < tb end
            return (tonumber(a.bookorbit_id) or 0) < (tonumber(b.bookorbit_id) or 0)
        end)
        return list
    end
    if dated < #list then return nil end
    table.sort(list, function(a, b)
        local ta, tb = tonumber(a.added_time), tonumber(b.added_time)
        if ta ~= tb then return ta > tb end
        return (tonumber(a.bookorbit_id) or 0) > (tonumber(b.bookorbit_id) or 0)
    end)
    return list
end

-- test 20 (TK's log: Bulk Books fetched page 1 again ten times in 12 s while its whole list
-- was on its way): the first page shown is kept until the list lands (memory only)
local first_pages = {}
-- test 21: a whole library list just checked against BookOrbit (kept as it is): not again
-- for cache_ttl (memory only)
local full_kept = {}
local REFRESH_PAGES = 20 -- pages of 100 per helper (a helper's leftovers stay small)
-- test 37 (TK's log Dec 17, 5:29 PM: a whole-library list still coming in when the Library was
-- switched to Books landed as Books' list, 8,000 books of every library, so Download Offline
-- found nothing of Books to save): which Library a list is for, the same key checkListsFilter
-- keeps
local tweaksFilter -- (below)
local function filterNow()
    local mode, list = O.libraryChoice()
    if mode == "all" then return "all" end
    if mode == "custom" then return #list > 0 and table.concat(list, ",") or "none" end
    return tweaksFilter()
end
O.listFilterNow = filterNow

-- fn(true) once the Kobo has min_kb free, checked every 5 s for 2 min at most, then fn(false)
-- (test 48: it ran anyway, which is how the Kobo ran out); asleep, the wait doesn't count down.
-- The caches that can be built again are let go first
function O.whenMemory(min_kb, fn)
    local tries, called = 0, false
    local function deliver(enough)
        if called then return end
        called = true
        fn(enough)
    end
    local function check()
        -- revised (Bear HIGH): a throw in the wait itself (memory
        -- read, device, scheduling) delivers "not enough" once
        -- instead of wedging the merge waiting on it
        local ok, err = pcall(function()
            local free = O.Genres and O.Genres.memFreeKB and O.Genres.memFreeKB()
            if not free or free >= min_kb or tries >= 24 then
                if tries > 0 and O.cfg and O.cfg.diagnostics then
                    logger.info(TAG, string.format("diag: waited %d s for memory (%s MB free)", tries * 5,
                        free and string.format("%.0f", free / 1024) or "?"))
                end
                return deliver(not free or free >= min_kb)
            end
            if tries == 0 and O.reclaim then pcall(O.reclaim, "soft") end
            local okD, device = pcall(require, "device")
            if not (okD and type(device) == "table" and device.screen_saver_mode) then
                tries = tries + 1
            end
            UIManager:scheduleIn(5, check)
        end)
        if not ok then
            if cfg.diagnostics then
                logger.info(TAG, "diag: memory wait failed:", tostring(err))
            end
            deliver(false)
        end
    end
    check()
end

-- test 48 (TK's log Dec 26, 7:21 AM: opening Bookshelf fetched all 14,801 books again in the
-- background with 112 MB free, beside a Bulk list, and the Kobo restarted): what a library list
-- needs before it may be fetched whole, and what is never done beside it
local FULL_FREE_KB, QUICK_FREE_KB = 110 * 1024, 75 * 1024
local FULL_EVERY = 7 * 86400 -- a list kept up to date by quick checks is fetched whole this often
local RETRY_S = 600
local refresh_wait = {} -- key -> not before (memory only)
local refresh_token = 0
O._refresh_token = 0
local function busyWindow() return (O.BulkPick and O.BulkPick.isOpen and O.BulkPick.isOpen()) or (O.Stats and O.Stats.isShown and O.Stats.isShown()) or (O.BookPage and O.BookPage.isShown and O.BookPage.isShown()) or false end -- test58: no refresh beside BookPage
local function refreshAllowed(key, need_kb)
    if (refresh_wait[key] or 0) > os.time() then return false end
    local free = O.Genres and O.Genres.memFreeKB and O.Genres.memFreeKB()
    local why = (busyWindow() and "a big window is open") or (free and free < need_kb and string.format("only %.0f MB free", free / 1024))
        or ((O.merging or 0) > 0 and "a list is being put together") or nil
    if why then
        refresh_wait[key] = os.time() + (free and free < need_kb and RETRY_S or 60)
        if cfg.diagnostics then logger.info(TAG, "diag: library list " .. key .. ": not refreshed now (" .. why .. "); the saved list is used") end
        return false
    end
    return true
end
-- low on memory, or a big window opening: a list being fetched stops (the saved one stays)
function O.stopRefresh(why)
    if next(refreshing) == nil then return false end
    refresh_token = refresh_token + 1
    O._refresh_token = refresh_token
    for k in pairs(refreshing) do
        refreshing[k], refresh_wait[k] = nil, os.time() + RETRY_S
        first_pages[k] = nil -- partial first page never outlives its refresh
        if PAIR[k] then first_pages[PAIR[k]] = nil end
    end
    Store._lg.refresh_slots = {}
    -- HIGH14: a stopped quick check must not wedge _quick_state.inflight
    if O._quick_state then
        for _k, qst in pairs(O._quick_state) do
            if type(qst) == "table" and qst.inflight then
                O._quick_state[_k] = { what = "stopped", at = os.time() }
            end
        end
    end
    if O.stopWorkers then O.stopWorkers("refresh") end
    if cfg.diagnostics then
        local _b, _s, inv = Store._lg.savedListInventory()
        logger.info(TAG, string.format(
            "diag: list refresh stopped: %s; aborted-kept-saved: %s",
            tostring(why), inv ~= "" and inv or "no protected saved list"))
    end
    return true
end

-- which libraries a list request stands for: { ids } (several), or { one id or false }
local function libsFor(api_params)
    local mode, list = O.libraryChoice()
    if mode == "custom" and type(list) == "table" and #list > 1 and not (api_params and api_params.libraryId) then return list, true end
    local q = O.libQuery({ libraryId = api_params and api_params.libraryId or nil })
    return { q.libraryId or false }, false
end

-- test 48: a saved list brought up to date without fetching it whole: only the newest books, the
-- ones changed lately and the ones read lately are asked for (a few pages), and what's new or
-- different is put into the saved list. done("same" | "updated" | "full" (it has to be fetched
-- whole: books were removed, or too much changed) | nil (couldn't tell))
function O.quickRefresh(key, e, client, done, slot_key, slot_gen)
    if not (isBig(e) and client and type(O.runWorker) == "function") then return done(nil) end
    -- test60: validate the libs claim first (proof retags a
    -- contradicted claim, so the check fetches its proven scope)
    if O.scopeCovers then pcall(O.scopeCovers, e, e.libs or (O.listFilterNow and O.listFilterNow())) end
    -- test54 dedupe (fetched-whole x3 on Wi-Fi return, +8 new waiting manual
    -- Update): one check per saved list at a time; a "full" verdict is not
    -- re-fetched for 10 min (manual Update is the way out), "same" for 2 min.
    O._quick_state = O._quick_state or {}
    local qdir = e.dir or key
    local qst = O._quick_state[qdir]
    if qst and qst.inflight and os.time() - (qst.at or 0) > 180 then
        -- HIGH14: sleep/stop killed the worker with no callback; an inflight
        -- mark older than 3 min is stale, not a wedge until restart
        if cfg.diagnostics then
            logger.info(TAG, "diag: quick check stale inflight cleared for", tostring(key))
        end
        O._quick_state[qdir] = nil
        qst = nil
    end
    if qst and qst.inflight then
        if cfg.diagnostics then
            logger.info(TAG, "diag: quick check deduped: already running for", tostring(key))
        end
        return done("same")
    end
    if qst and qst.what == "full" and qst.total == e.total
            and os.time() - qst.at < 600 then
        if cfg.diagnostics then
            logger.info(TAG, "diag: quick check deduped: full rebuild already waiting manual Update for", tostring(key))
        end
        return done("full")
    end
    if qst and qst.what == "same" and os.time() - qst.at < 120 then
        if cfg.diagnostics then
            logger.info(TAG, "diag: quick check deduped: checked just now for", tostring(key))
        end
        return done("same")
    end
    -- HIGH14: shared refresh slot (stopRefresh reaches the quick check,
    -- and a save-build caller cannot bypass single-flight), done once
    Store._lg.refresh_gen = Store._lg.refresh_gen + 1
    local qgen = Store._lg.refresh_gen
    -- the refresh that called us may already hold the slot (title or its
    -- pair); then we run under its generation and do not release it
    local caller_slot = slot_gen and Store._lg.refresh_slots[slot_key or key]
        and Store._lg.refresh_slots[slot_key or key].gen == slot_gen
    local own_slot = false
    if not caller_slot then
        own_slot = O.refreshSlotAcquire and O.refreshSlotAcquire(key, qgen) ~= nil
        if not own_slot then
            if cfg.diagnostics then
                logger.info(TAG, "diag: quick check deferred: refresh slot held for", tostring(key))
            end
            return done("stopped")
        end
    end
    O._quick_state[qdir] = { inflight = true, at = os.time(), gen = qgen }
    local done0, done_called = done, false
    done = function(what, ...)
        if done_called then return end
        done_called = true
        if own_slot and O.refreshSlotRelease then O.refreshSlotRelease(key, qgen) end
        O._quick_state[qdir] = { what = what, total = e.total, at = os.time() }
        return done0(what, ...)
    end
    -- test52: check the libraries the saved list stands for, not today's pick
    -- test53 (Bear P0): same scope only. Saved scope unknown + a picked library
    -- (157) against an all-libraries saved total (14,969) fetched whole, nagged
    -- for a rebuild, then scanned 0 todo. That is a scope mismatch, not news:
    -- no fetch, no "full", diag both scopes. done("scope") for callers.
    local libs, multi
    local saved_scope, fetch_scope
    if e.libs == "all" then
        libs, multi, saved_scope = { false }, false, "all"
    elseif type(e.libs) == "string" and e.libs:find("%d") then
        libs = {} for id in e.libs:gmatch("%d+") do libs[#libs + 1] = tonumber(id) end
        table.sort(libs)
        multi, saved_scope = #libs > 1, table.concat(libs, ",")
    elseif listLib(key) then
        libs, multi = { listLib(key) }, false
        saved_scope = tostring(listLib(key))
    else
        saved_scope = "unknown"
        libs, multi = libsFor(nil)
    end
    fetch_scope = (libs[1] == false) and "all" or table.concat(libs, ",")
    local current_scope = filterNow()
    if cfg.diagnostics then
        logger.info(TAG, string.format(
            "diag: quick check scopes: key=%s saved=%s fetch=%s current=%s saved_total=%s",
            tostring(key), saved_scope, fetch_scope, tostring(current_scope),
            tostring(e.total)))
    end
    if saved_scope == "unknown" and fetch_scope ~= "all" then
        if cfg.diagnostics then
            logger.info(TAG, "diag: quick check skipped: scope mismatch (saved unknown/all vs fetch "
                .. fetch_scope .. "); no fetched-whole, no rebuild nag")
        end
        return done("scope")
    end
    if saved_scope ~= "unknown" and saved_scope ~= fetch_scope then
        return done("scope")
    end
    local token, gen = refresh_token, O.list_gen
    local dir = Store.root() .. "/parts-new-" .. Store.uniqueName("n")
    O.runWorker(client, function()
        local have, state = {}, {}
        Store.view(e):scan(function(_pos, id, cv, _t, _a, _s, _si, _ad, status, pct)
            have[id] = cv
            if status ~= "" or pct ~= "" then state[id] = status .. "|" .. pct end
        end)
        for id, p in pairs(e.patches or {}) do
            state[id] = tostring(p.bookorbit_status or "") .. "|" .. (p.bookorbit_pct and string.format("%.4f", p.bookorbit_pct) or "")
        end
        local states = {}
        local out, picked, total, new, changed = {}, {}, 0, 0, {}
        local function take(book, is_new)
            if picked[book.id] then return end
            picked[book.id] = true
            out[#out + 1] = recordFromBo(book, true)
            if is_new then new = new + 1 else changed[#changed + 1] = book.id end
        end
        for _i, lib in ipairs(libs) do
            local function pages(sort, max, want)
                for page = 1, max do
                    local q = { sort = sort, page = page, size = 100 }
                    if lib then q.libraryId = lib end
                    local body = client:catalogBooks(lib and q or O.libQuery(q))
                    if type(body) ~= "table" then return nil end
                    local items = body.items or body.books or body.entries or {}
                    local hit = 0
                    for _j, b in ipairs(items) do
                        if type(b) == "table" and tonumber(b.id) and want(b) then hit = hit + 1 end
                    end
                    local n = tonumber(body.total) or tonumber(body.totalCount)
                    if hit == 0 or #items < 100 then return n or false end
                    if page == max then return n or false, true end
                end
            end
            local n, more = pages("recently_added", 5, function(b)
                if have[tonumber(b.id)] then return false end
                take(b, true)
                return true
            end)
            if not n then return nil end
            if more then return { full = true } end
            total = total + n
            local _n2, more2 = pages("recently_updated", 5, function(b)
                local cv = have[tonumber(b.id)]
                if not cv or cv == coverVersion(b) then return false end
                take(b, false)
                return true
            end)
            if more2 then return { full = true } end
            pages("recently_read", 1, function(b)
                local id = tonumber(b.id)
                if not have[id] then return false end
                local r = recordFromBo(b, true)
                local now = tostring(r.bookorbit_status or "") .. "|" .. (r.bookorbit_pct and string.format("%.4f", r.bookorbit_pct) or "")
                if now ~= (state[id] or "|") then
                    states[#states + 1] = { id = id, bookorbit_status = r.bookorbit_status, bookorbit_pct = r.bookorbit_pct, last_opened = r.last_opened, book = b }
                end
                return false
            end)
        end
        local info
        -- only the reading state of a few books: noted beside the list (reading a book every day
        -- would otherwise write the whole list again at every Wi-Fi connect)
        if #out > 0 or #states > 60 then
            for _i, x in ipairs(states) do take(x.book, false) end
            states = {}
        end
        for _i, x in ipairs(states) do x.book = nil end
        if #out > 0 then
            table.sort(out, Store.titleLess)
            for i = 1, #out do out[i].bookorbit_new = true end
            info = Store.write(out, { recent = true, part = true, dir = dir })
            if not info then return nil end
        end
        return { total = total, new = new, changed = changed, info = info, states = states }
    end, function(res)
        local function drop() pcall(Store.rmtree, dir) end
        if token ~= refresh_token or gen ~= O.list_gen or page_cache[key] ~= e then drop() return done("stopped") end
        if type(res) ~= "table" then drop() return done(nil) end
        if res.full or tonumber(res.total) ~= (tonumber(e.total) or 0) + res.new then
            -- test53: a wild total gap with nothing new is scope metadata lying
            -- (157 vs 14,969), not a mass removal: no rebuild nag. A genuine
            -- same-scope change still returns "full" for manual Update.
            local saved_n, got_n = tonumber(e.total) or 0, tonumber(res.total) or 0
            if not res.full and (res.new or 0) == 0 and saved_n > 0
                    and (got_n < saved_n * 0.5 or got_n > saved_n * 2 + 100) then
                if cfg.diagnostics then
                    logger.info(TAG, string.format(
                        "diag: quick check scope mismatch: fetch=%s has %d, saved=%s has %d, +0 new; no fetched-whole, no rebuild nag",
                        fetch_scope, got_n, saved_scope, saved_n))
                end
                drop()
                return done("scope")
            end
            if cfg.diagnostics then logger.info(TAG, "diag: library list", key, "quick check: BookOrbit has", tostring(res.total), "books, saved", tostring(e.total), "+", tostring(res.new), "new: fetched whole (scope", fetch_scope, ")") end
            drop()
            return done("full")
        end
        if not res.info then
            local ns = type(res.states) == "table" and #res.states or 0
            if cfg.diagnostics then logger.info(TAG, "diag: library list", key, "quick check: nothing new in", tostring(e.total), "books,", ns, "read since") end
            drop()
            if ns > 0 then
                local add, n = {}, 0
                for id, p in pairs(e.patches or {}) do add[id] = p end
                for _i, x in ipairs(res.states) do
                    add[tonumber(x.id)] = { bookorbit_status = x.bookorbit_status or "", bookorbit_pct = x.bookorbit_pct or false, last_opened = x.last_opened }
                end
                for _id in pairs(add) do n = n + 1 end
                for _k, v in pairs(page_cache) do
                    if isBig(v) and v.dir == e.dir then
                        v.patches = add
                        v.sig = tostring(v.sig):gsub("%+.*$", "") .. "+" .. n .. "." .. os.time()
                    end
                end
                for id, p in pairs(add) do Store.patches[id] = p end
                lists_dirty = true
                savePageCache()
                local bs = getBookshelf()
                if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
                for _i, x in ipairs(res.states) do
                    O.statusChanged(x.id, x.bookorbit_status, "quickRefresh")
                end
            end
            return done("same")
        end
        local changed = {}
        for _i, id in ipairs(res.changed) do changed[tonumber(id)] = true end
        local re = rEntryOf(e)
        local ne, nr = Store.entries(res.info)
        mergeLists("update", { e, ne }, re and nr and { re, nr } or nil, { groups = O.groupsBuilder, tag = "sort=title", cover = O.coverPathForList,
            cancelled = function() return token ~= refresh_token end,
            filler = Offline.filler, keep = function(id, r)
                if r.bookorbit_new then r.bookorbit_new = nil return true end
                return not changed[id]
            end }, function(info, why)
            drop()
            if not info then return done(nil, why) end
            if token ~= refresh_token or page_cache[key] ~= e then pcall(Store.rmtree, info.dir) return done("stopped") end
            if info.total ~= (tonumber(e.total) or 0) + res.new then
                pcall(Store.rmtree, info.dir)
                return done("full")
            end
            local keep = { lv = e.lv, libs = e.libs, full_t = e.full_t or e.t }
            local off = page_cache[O.OFF_KEY]
            local shared = isBig(off) and off.dir == e.dir
            local put = putBig("sort=title", info, keep)
            if not (isBig(put) and put.dir == info.dir) then
                if cfg.diagnostics then logger.info(TAG, "diag: library list", key, "update refused; saved list kept") end
                return done(nil, "refused")
            end
            if shared then page_cache[O.OFF_KEY] = put end
            if cfg.diagnostics then logger.info(TAG, "diag: library list", key, "updated:", res.new, "new,", #res.changed, "changed,", info.total, "books") end
            savePageCache()
            UIManager:scheduleIn(5, function() pcall(O.pruneLists) end)
            local bs = getBookshelf()
            if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
            done("updated")
        end)
        if multi and cfg.diagnostics then logger.info(TAG, "diag: library list", key, "quick check of", #libs, "libraries") end
    end, 120, nil, "refresh") -- HIGH14: tagged, so stopRefresh kills it
end

local function refreshInBackground(key, api_params, client)
    if O.inFlight(refreshing, key, 900) or type(O.runWorker) ~= "function" then return false end
    -- test59 single-flight: a refresh never pages beside a save build or a
    -- genre/list rewrite (test58: refresh + save-build interleaved page by
    -- page, then stopRefresh/reclaim in the same window). Deferred, not
    -- dropped: the saved list is shown and the next shelf ask retries.
    local busy = (O.Genres and (O.Genres.running or O.Genres.listing) and "a save build is running")
        or (next(rewriting) ~= nil and "a list rewrite is running")
        or nil
    if busy then
        refresh_wait[key] = os.time() + 60
        if cfg.diagnostics then
            local _b, _s, inv = Store._lg.savedListInventory()
            logger.info(TAG, string.format(
                "diag: refresh %s deferred/coalesced: %s; saved list shown (%s)",
                key, busy, inv ~= "" and inv or "none"))
        end
        return true -- handled: caller shows the saved list, no foreground fetch
    end
    -- test58 Bear order1: single-flight. Title + recently_added paging ran
    -- interleaved (324 calls, crash); one refresh/merge at a time, retrigger
    -- coalesced into the running one (its list fills the pair on landing).
    for other in pairs(refreshing) do
        if other ~= key and O.inFlight(refreshing, other, 900) then
            if PAIR[key] == other or PAIR[other] == key then
                if cfg.diagnostics then
                    logger.info(TAG, "diag: refresh coalesced (pair):", key, "waits on", other)
                end
                return true
            end
            -- HIGH15: non-pair coalesce returned true with nothing landing;
            -- defer with a wait so the next ask actually refreshes it
            refresh_wait[key] = os.time() + 60
            if cfg.diagnostics then
                logger.info(TAG, "diag: refresh deferred (single-flight):", key, "behind", other, "; retry in 60 s")
            end
            return true -- handled: saved list shown
        end
    end
    local old = page_cache[key]
    local whole = PAIR[key] ~= nil -- the whole library, in one order or the other
    if isBig(old) then
        if not refreshAllowed(key, QUICK_FREE_KB) then return true end -- handled: saved shown
        if whole and os.time() - (tonumber(old.full_t) or tonumber(old.t) or 0) < FULL_EVERY then
            -- the title list is the one brought up to date (the newest-first one is the same folder)
            local base = page_cache["sort=title"]
            if isBig(base) and base.dir == old.dir then
                Store._lg.refresh_gen = Store._lg.refresh_gen + 1
                local qgen = Store._lg.refresh_gen
                if not O.refreshSlotAcquire(key, qgen) then return true end
                O.quickRefresh("sort=title", base, client, function(what)
                    O.refreshSlotRelease(key, qgen)
                    if what == "same" then
                        for _i, k in ipairs({ key, PAIR[key], O.OFF_KEY }) do
                            local e = page_cache[k]
                            if type(e) == "table" and e.dir == base.dir then
                                e.full_t = e.full_t or e.t
                                e.t = os.time()
                            end
                        end
                        lists_dirty = true
                        if O.Genres and O.Genres.prewarmMissing then
                            UIManager:scheduleIn(2, function()
                                pcall(O.Genres.prewarmMissing, cfg.offline_library and true or false)
                            end)
                        end
                    elseif what == "scope" then
                        -- test53: another scope's list; silent, retry later, and
                        -- warm which-left in chunks so the next save tap is cached
                        refresh_wait[key] = os.time() + RETRY_S
                        if O.Genres and O.Genres.prewarmMissing then
                            UIManager:scheduleIn(2, function()
                                pcall(O.Genres.prewarmMissing, cfg.offline_library and true or false)
                            end)
                        end
                    elseif what == "stopped" then
                        refresh_wait[key] = os.time() + RETRY_S
                    elseif what == "full" then
                        -- test51: removals/too much changed never refetch whole automatically;
                        -- only new books via chosen sync, full rebuild is manual Update
                        if cfg.diagnostics then logger.info(TAG, "diag: quick check needs full rebuild; waiting manual Update") end
                    elseif not what then
                        refresh_wait[key] = os.time() + RETRY_S
                    end
                end, key, qgen)
                return true
            end
        end
        if not refreshAllowed(key, FULL_FREE_KB) then return true end
    else
        -- HIGH15: small/non-big lists go through the same gate (busy
        -- window, memory, merge running), not around it
        if not refreshAllowed(key, QUICK_FREE_KB) then return true end
    end
    Store._lg.refresh_gen = Store._lg.refresh_gen + 1
    local refresh_gen = Store._lg.refresh_gen
    if not O.refreshSlotAcquire(key, refresh_gen) then
        refresh_wait[key] = os.time() + 60
        return true -- handled: saved list shown
    end
    local token = refresh_token
    -- test 37: the Library it's for, and its library number fixed at the start (every job the same)
    local for_filter = filterNow()
    -- test 39 (TK's log Dec 17, 8:23 PM: Library 2,4 fetched all 14,945 books of every library,
    -- Comics too, 150 pages): several libraries: each picked one by its number, one after another
    local libs, multi = libsFor(api_params)
    local li, parts = 1, {}
    -- shrink whole-fetch proof: per intended library, its server
    -- total and whether its last page was reached, and how many
    -- books the parts actually brought in
    local fetch_totals, fetch_last, fetch_got = {}, {}, 0
    if cfg.diagnostics then
        local old_e = page_cache[key]
        logger.info(TAG, string.format(
            "diag: library list %s refreshing in the background (gen %d); saved %s kept until verified commit",
            key, refresh_gen,
            isBig(old_e) and (old_e.total .. " books @" .. Store._lg.dirName(old_e.dir)) or "none"))
    end
    -- 2.2.18 test 29 (TK: "downloading doesn't need any in memory"): every page is fetched,
    -- REFRESH_PAGES per helper. test 48: each helper writes its books as a finished part, and
    -- the parts are put together a piece at a time (one helper held them all, 218 MB)
    local dir = Store.root() .. "/parts-refresh-" .. Store.uniqueName(key)
    O.protectDir(dir)
    local landed
    local function stopped()
        if token == refresh_token and filterNow() == for_filter then return false end
        pcall(Store.rmtree, dir)
        landed(nil)
        return true
    end
    local function job(page0)
        local n = #parts + 1
        O.runWorker(client, function()
            local books, seen, page, total, last = {}, {}, page0, nil, false
            for _n = 1, REFRESH_PAGES do
                local q = {}
                for k, v in pairs(api_params or {}) do q[k] = v end
                q.page, q.size = page, 100
                if libs[li] then q.libraryId = libs[li] end
                local body = client:catalogBooks(q.libraryId ~= nil and q or O.libQuery(q))
                if type(body) ~= "table" then return nil end
                local items = body.items or body.books or body.entries or {}
                if type(items) ~= "table" or #items == 0 then last = true break end
                for _i, book in ipairs(items) do
                    if type(book) == "table" and book.id and not seen[book.id] then
                        seen[book.id] = true
                        books[#books + 1] = recordFromBo(book, true)
                    end
                end
                total = tonumber(body.total) or tonumber(body.totalCount) or total
                if (total and page * 100 >= total) or #items < 100 then last = true break end
                page = page + 1
            end
            -- all of it in one go and small: as before (kept in memory)
            if last and n == 1 and #books <= BIG_LIST and not multi then
                Offline.fillMany(books, true)
                return { items = books, total = total or #books }
            end
            local info
            if #books > 0 then
                -- (asked newest first: put in title order here, the parts are merged by title)
                if key ~= "sort=title" then table.sort(books, Store.titleLess) end
                info = Store.write(books, { recent = true, part = true, dir = dir .. "/" .. n })
                if not info then return nil end
            end
            -- (the loop has already moved page on to the next one to fetch)
            return { part = true, info = info, next_page = page, last = last, total = total }
        end, function(res)
            if token ~= refresh_token then pcall(Store.rmtree, dir) return end
            if type(res) == "table" and res.part then
                -- test 37: the Library changed meanwhile: the rest isn't fetched, nothing lands
                if stopped() then return end
                O.refreshSlotBeat(key, refresh_gen)
                O.protectDir(dir)
                if res.info then
                    parts[#parts + 1] = { lib = multi and libs[li] or nil, info = res.info }
                    fetch_got = fetch_got + (tonumber(res.info.total) or 0)
                end
                if tonumber(res.total) then fetch_totals[li] = tonumber(res.total) end
                if res.last then fetch_last[li] = true end
                if cfg.diagnostics then
                    logger.info(TAG, string.format(
                        "diag: refresh gen %d part %d: %s books (server total %s)%s",
                        refresh_gen, n, tostring(res.info and res.info.total or 0),
                        tostring(res.total), res.last and " last" or ""))
                end
                -- test 48: short of memory half way: the saved list stays, tried again later
                if isBig(old) and not refreshAllowed(key, QUICK_FREE_KB) then
                    pcall(Store.rmtree, dir)
                    return landed(nil)
                end
                if not res.last then return job(res.next_page) end
                if li < #libs then
                    li = li + 1
                    return job(1)
                end
                first_pages[key] = nil
                if PAIR[key] then first_pages[PAIR[key]] = nil end
                if #parts == 0 then pcall(Store.rmtree, dir) return landed(nil) end
                if whole and key ~= "sort=title" and not multi then
                    -- newest first asked: its parts are each in title order: merged, not one after another
                    local ts, rs = {}, {}
                    for _i, p in ipairs(parts) do
                        local e, er = Store.entries(p.info)
                        ts[#ts + 1], rs[#rs + 1] = e, er
                    end
                    return mergeLists("refresh", ts, #rs == #ts and rs or nil, { groups = O.groupsBuilder, tag = "sort=title",
                        filler = Offline.filler, cover = O.coverPathForList,
                        cancelled = function() return token ~= refresh_token end }, function(info)
                        pcall(Store.rmtree, dir)
                        landed(info and { big = info, key = "sort=title" } or nil)
                    end)
                end
                return O.listFromParts("refresh", parts, multi and libs or nil, false, function(info, per, why)
                    if not info and cfg.diagnostics then
                        logger.info(TAG, "diag: refresh list nil:", tostring(why),
                            "-- saved list kept, retry later")
                    end
                    pcall(Store.rmtree, dir)
                    landed(info and { big = info, per = per, key = whole and "sort=title" or key } or nil)
                end, function() return token ~= refresh_token end)
            end
            pcall(Store.rmtree, dir)
            landed(res)
        end, 120, nil, "refresh")
    end
    landed = function(res)
        -- HIGH13: token rechecked at landing -- a refresh stopped during
        -- its merge phase never installs or redraws
        if token ~= refresh_token then
            O.refreshSlotRelease(key, refresh_gen)
            first_pages[key] = nil
            if PAIR[key] then first_pages[PAIR[key]] = nil end
            if type(res) == "table" and type(res.big) == "table" then dropMade({ info = res.big }) end
            if cfg.diagnostics then
                local _b, _s, inv = Store._lg.savedListInventory()
                logger.info(TAG, string.format(
                    "diag: refresh gen %d landing dropped (stopped meanwhile); aborted-kept-saved: %s",
                    refresh_gen, inv ~= "" and inv or "none"))
            end
            return
        end
        O.refreshSlotRelease(key, refresh_gen)
        first_pages[key] = nil
        if PAIR[key] then first_pages[PAIR[key]] = nil end
        if type(res) ~= "table" then
            refresh_wait[key] = os.time() + 60
            if cfg.diagnostics then
                local _b, _s, inv = Store._lg.savedListInventory()
                logger.info(TAG, string.format(
                    "diag: refresh gen %d aborted (Wi-Fi off / low memory / helper ended); aborted-kept-saved: %s",
                    refresh_gen, inv ~= "" and inv or "no protected saved list"))
            end
            return
        end
        -- test 37: a list for another Library than the one shown now never lands
        if filterNow() ~= for_filter then
            if cfg.diagnostics then
                logger.info(TAG, "diag: library list", key, "for library", for_filter, "dropped: the Library is now", filterNow())
            end
            if type(res.big) == "table" then dropMade({ info = res.big }) end
            return
        end
        local cur = page_cache[key]
        if type(res.big) == "table" then
            local to = res.key or key
            local was = page_cache[to]
            if cfg.diagnostics then
                logger.info(TAG, "diag: list replaced:", to, entryCount(was), "->", res.big.total)
            end
            local off = page_cache[O.OFF_KEY]
            local shared = isBig(off) and isBig(was) and off.dir == was.dir
            -- test60: tag the scope this refresh actually fetched (a
            -- libraryId key stands for that library alone), never the
            -- replaced list's claim; replacing a wrong-scope list with
            -- the picked scope may legitimately shrink (All -> Books)
            local fetched_libs = whole and (tonumber(api_params and api_params.libraryId)
                    and tostring(tonumber(api_params.libraryId)) or for_filter)
                or (type(was) == "table" and was.libs or nil)
            local fetch_whole = whole and #libs > 0
            if fetch_whole then
                local want_n = 0
                for i = 1, #libs do
                    if not fetch_last[i] or not fetch_totals[i] then
                        fetch_whole = false break
                    end
                    want_n = want_n + fetch_totals[i]
                end
                if fetch_whole and (want_n <= 0 or fetch_got < want_n) then
                    fetch_whole = false
                end
            end
            local put = putBig(to, res.big, { lv = type(was) == "table" and was.lv or 2,
                libs = fetched_libs, full_t = os.time(),
                shrink_whole = fetch_whole or nil })
            local landed = isBig(put) and put.dir == res.big.dir
            if shared and landed then page_cache[O.OFF_KEY] = put end
            if not landed then
                -- test61: refused refresh keeps the saved list; do not
                -- park split lists or mark the split for a list that
                -- never landed
                if cfg.diagnostics then logger.info(TAG, "diag: refresh list", to, "refused; saved list kept") end
                savePageCache()
                local bs = getBookshelf()
                if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
                return
            end
            local parked_ok = res.per and #res.per > 0
            for _i, pl in ipairs(res.per or {}) do
                local okP, resP = false, nil
                if O.parkOwnLists then okP, resP = pcall(O.parkOwnLists, pl.lib, pl.info, "the refresh") end
                if not (okP and resP) then parked_ok = false end
            end
            if parked_ok then O.markSplit(res.big.dir) end
            if cfg.diagnostics then
                logger.info(TAG, "diag: library list", key, "on disk:", res.big.total, "books (KOReader keeps the book numbers)")
            end
            savePageCache()
            UIManager:scheduleIn(5, function() pcall(O.pruneLists) end)
            local bs = getBookshelf()
            if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
            return
        end
        if type(res.items) ~= "table" then return end
        -- test59: a partial small result never replaces a saved list
        if tonumber(res.total) and #res.items < tonumber(res.total) then
            if cfg.diagnostics then
                logger.info(TAG, string.format(
                    "diag: refresh gen %d partial (%d of %d) not installed; aborted-kept-saved: %s",
                    refresh_gen, #res.items, tonumber(res.total),
                    type(cur) == "table" and (entryCount(cur) .. " books") or "none"))
            end
            return
        end
        -- 2.2.18: the whole library, fetched once, fills the other order too (small lists)
        local other = PAIR[key]
        if other and #res.items > 0 and #res.items >= (tonumber(res.total) or 0) then
            local sorted = sortLibrary(res.items, other)
            if sorted then
                local o = page_cache[other]
                if not (type(o) == "table" and type(o.items) == "table"
                        and listSignature(o.items) == listSignature(sorted)) then
                    page_cache[other] = { t = os.time(), items = sorted, total = res.total,
                        libs = PAIR[other] and (tonumber(api_params and api_params.libraryId)
                            and tostring(tonumber(api_params.libraryId)) or for_filter) or nil }
                    lists_dirty = true
                elseif type(o) == "table" then
                    o.t = os.time()
                end
                if O.cfg and O.cfg.diagnostics then
                    logger.info(TAG, "diag: library list", other, "filled from", key,
                        "(" .. #sorted .. " books, no fetch)")
                end
            end
        end
        if type(cur) == "table" and type(cur.items) == "table" and listSignature(cur.items) == listSignature(res.items) then
            cur.t = os.time() -- same list: only its age changes, nothing to redraw
            lists_dirty = true
            return
        end
        if O.cfg and O.cfg.diagnostics then
            logger.info(TAG, "diag: list replaced:", key, type(cur) == "table" and cur.items and #cur.items or 0,
                "->", #res.items, "server total", tostring(res.total))
        end
        page_cache[key] = { t = os.time(), items = res.items, total = res.total,
            libs = PAIR[key] and (tonumber(api_params and api_params.libraryId)
                and tostring(tonumber(api_params.libraryId)) or for_filter) or nil }
        noteLibrary(key, res.items, res.total)
        savePageCache()
        local bs = getBookshelf()
        if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
    end
    job(1)
    return true
end
-- test 48: BookOrbit's own Home says another number of books than the saved list: checked soon
function O.checkLibraryList()
    local client = boApiClient()
    local e = page_cache["sort=title"]
    -- test60: BookOrbit Home's total is for the picked scope; only an
    -- exact-scope saved list may be checked against it (a covering
    -- All list while Books is picked is not a mismatch)
    if client and isWifiOn() and isBig(e) and next(refreshing) == nil
            and (not O.scopeMatches or O.scopeMatches(e, filterNow())) then
        refreshInBackground("sort=title", { sort = "title" }, client)
    end
end


-- 2.2.18 (TK Dec 11: switched BookOrbit Tweaks' Library Filter to another library and the
-- shelves and Offline Library kept the old one's list for up to 30 min): BookOrbit Tweaks
-- puts its library into every list request, so the saved lists belong to that library.
-- When it (or OrbitShelf's own Library) changes, they go (the offline list of several libraries stays: it names its
-- libraries itself).
local OFF_KEY = "offline:libraries"
local FILTER_KEY = "orbitshelf_lists_filter"

-- 2.2.18 (TK, m76, Dec 12): OrbitShelf's own Library choice: what the shelves show and
-- what Offline Library saves. cfg.library_mode: nil (not picked yet: as before, BookOrbit
-- Tweaks' Library Filter or every library), "all", or "custom" with cfg.library_ids.
function O.libraryChoice()
    local mode = cfg.library_mode
    if mode == "all" then return "all", nil end
    if mode == "custom" then
        local out, seen = {}, {}
        for _i, v in ipairs(type(cfg.library_ids) == "table" and cfg.library_ids or {}) do
            local n = tonumber(v)
            if n and not seen[n] then out[#out + 1], seen[n] = n, true end
        end
        table.sort(out)
        return "custom", out
    end
    return nil, nil
end
-- test 50: NOT package.loaded.orbitshelf_library: that name is the device-library
-- module's, and claiming it here (this file loads first) meant require returned this
-- function, the module never ran and O.Library stayed nil. BookOrbit Tweaks follows
-- the choice under its own name now.
package.loaded.orbitshelf_library_choice = O.libraryChoice
-- test 36 (TK, m103): libraries in the Library that aren't kept offline (cfg.offline_skip, a
-- list of numbers; none = every library in the Library is kept, as before). nil: none skipped
function O.offlineSkip()
    local s, any = {}, false
    if type(cfg.offline_skip) == "table" then
        for _i, v in ipairs(cfg.offline_skip) do
            local n = tonumber(v)
            if n then s[n], any = true, true end
        end
    end
    return any and s or nil
end
-- a list request for the Library: one library by its number; every library (or several,
-- sorted out here) with an empty number, which BookOrbit Tweaks leaves alone and BookOrbit
-- drops from the request, so its Library Filter steps aside
function O.libQuery(q)
    local mode, list = O.libraryChoice()
    if not mode or type(q) ~= "table" or q.libraryId ~= nil then return q end
    if mode == "custom" and #list == 1 then q.libraryId = list[1] else q.libraryId = "" end
    return q
end
tweaksFilter = function()
    local Gn = O.Genres
    if Gn and Gn.tweaksOn and not Gn.tweaksOn() then return "all" end
    local t = G_reader_settings and G_reader_settings:readSetting("bookorbit_tweaks")
    local id = type(t) == "table" and t.library_filter_id
    if id == false or id == nil or id == "" then return "all" end
    return tostring(id)
end
-- test 18 (TK: "with wifi off and switching bulk books and back to books show empty shelv
-- until restarting koreader"): switching the Library put the old library's lists away for
-- good, and with Wi-Fi off nothing could fill the shelves again. Now each library's lists are
-- set aside on disk (lists/parked/<library>/) and brought back when it's picked again, with
-- Wi-Fi or without. Only the Library's lists stay in memory.
local function parkedBase(st) return st.dir .. "/parked" end
local function parkedDir(st, tag, make)
    local base = parkedBase(st)
    local d = base .. "/" .. (tostring(tag):gsub(",", "-"):gsub("[^%w%-_]", "_"))
    if make then
        if O.lfs.attributes(base, "mode") ~= "directory" then O.lfs.mkdir(base) end
        if O.lfs.attributes(d, "mode") ~= "directory" then O.lfs.mkdir(d) end
    end
    return d
end
local function parkName(dir, k)
    local n = tostring(k):gsub("=", "-"):gsub("[^%w%-_]", "_")
    if n == "" then n = "all" end
    return dir .. "/" .. n .. ".lua"
end
O.parkedDir, O.parkName = parkedDir, parkName
O.parkedListFile = function(st, tag, k) return parkName(parkedDir(st, tag, false), k) end
local function emptyDir(dir)
    if O.lfs.attributes(dir, "mode") ~= "directory" then return end
    local names = {}
    pcall(function() for name in O.lfs.dir(dir) do if name ~= "." and name ~= ".." then names[#names + 1] = name end end end)
    for i = 1, #names do os.remove(dir .. "/" .. names[i]) end
end
local function libraryScoped(k) return k ~= OFF_KEY and not tostring(k):find("libraryId=", 1, true) end

-- the Library's lists to parked/<tag>/ (already written: moved; small and not written yet:
-- written there; a big one still being written: left out, fetched again later)
local function parkLists(tag)
    local st = listsStore()
    local n = 0
    -- a big list still being written in the background: that helper ends now (its file
    -- would land half-written in the wrong library), and the list is fetched again later
    local killed = false
    local park_alive = false -- a park helper would not die: its dest is left alone
    O.list_gen = O.list_gen + 1 -- lists being put together in steps stop here
    O._park_gen = (O._park_gen or 0) + 1 -- a clear-parked retry must not take these
    if O.list_writers and next(O.list_writers) ~= nil then
        local okU, util = pcall(require, "ffi/util")
        -- test 37: only the helpers writing lists; a delete's covers or a size count carry on
        -- test 48: nor the saved details' files (every library's; cut off here they were left half made)
        local spare = { covers = true, ["covers-lib"] = true, coversize = true, details = true, prune = true }
        local killed_pids = {}
        for pid, kind in pairs(O.list_writers) do
            if not spare[kind] then
                if okU and util.terminateSubProcess then pcall(util.terminateSubProcess, pid) end
                killed_pids[#killed_pids + 1] = { pid = pid, kind = kind }
                killed = true
            end
        end
        -- Revised again (Bear HIGH, park-kill race): wait for the
        -- killed writers to actually die before touching their
        -- files, re-terminating as we wait. The bounded wait
        -- expiring is NOT proof of death: a writer still alive
        -- keeps its list_writers entry and its flush-pending mark,
        -- so rename/remove below stay held off its files (the
        -- flush_held checks) and its reap settles the mark when
        -- it really ends. Only confirmed-dead writers are
        -- unregistered and only their pending marks cleared.
        if #killed_pids > 0 then
            local waited = 0
            while waited < 100 do
                local alive = false
                for _i, w in ipairs(killed_pids) do
                    if not w.dead then
                        local okD, done = false, false
                        if okU and util.isSubProcessDone then
                            okD, done = pcall(util.isSubProcessDone, w.pid)
                        end
                        if okD and done then w.dead = true else alive = true end
                    end
                end
                if not alive then break end
                if waited > 0 and waited % 20 == 0 and okU
                        and util.terminateSubProcess then
                    for _i, w in ipairs(killed_pids) do
                        if not w.dead then pcall(util.terminateSubProcess, w.pid) end
                    end
                end
                os.execute("sleep 0.05")
                waited = waited + 1
            end
            for _i, w in ipairs(killed_pids) do
                if w.dead then
                    if O.list_writers[w.pid] == w.kind then
                        O.list_writers[w.pid] = nil
                    end
                    if w.kind == "flush"
                            and type(Store._lg.flush_pending) == "table" then
                        for k, token in pairs(Store._lg.flush_pending) do
                            if type(token) == "table" and token.pid == w.pid then
                                Store._lg.flush_pending[k] = nil
                            end
                        end
                        lists_dirty = true
                    end
                else
                    if w.kind == "park" then park_alive = true end
                    if cfg.diagnostics then
                        logger.info(TAG, string.format(
                            "diag: set aside: %s helper %s would not end; its files are left alone and its mark kept until its reap",
                            tostring(w.kind), tostring(w.pid)))
                    end
                end
            end
        end
    end
    local dir = st and parkedDir(st, tag, true)
    if dir and not park_alive then emptyDir(dir) end
    local diag = cfg.diagnostics
    for k, v in pairs(page_cache) do
        if libraryScoped(k) then
            local path = at[k]
            local done, how = false, "dropped"
            local count = entryCount(v)
            if dir and count > 0 and not park_alive then
                local dest = parkName(dir, k)
                -- (test 29: a list on disk has a small entry, written here at once)
                local big = type(v.items) == "table" and #v.items > BIG_LIST
                local flush_held = type(Store._lg.flush_pending) == "table"
                    and Store._lg.flush_pending[k] ~= nil
                if path and written[k] == sig(v) and not (big and killed) and not flush_held
                        and O.lfs.attributes(path, "mode") == "file" then
                    done = os.rename(path, dest) and true or false
                    how = done and "moved" or "move failed"
                elseif not big then
                    done = writeList(st, k, v, dest) and true or false
                    how = done and "written" or "write failed"
                else
                    -- test 21: a big list not written yet (or its writer just ended): a
                    -- background helper writes it there, never while you wait
                    local okU, util = pcall(require, "ffi/util")
                    if okU and util.runInSubProcess then
                        local okF, pid = pcall(util.runInSubProcess, function()
                            collectgarbage("stop")
                            writeList(st, k, v, dest)
                        end)
                        if okF and pid then
                            O.list_writers = O.list_writers or {}
                            O.list_writers[pid] = "park"
                            local ticks = 0
                            local function reap()
                                ticks = ticks + 1
                                if ticks > 150 and not util.isSubProcessDone(pid) then
                                    pcall(util.terminateSubProcess, pid)
                                end
                                if util.isSubProcessDone(pid) then
                                    O.list_writers[pid] = nil
                                    if O.helperEnded then pcall(O.helperEnded) end
                                    if cfg.diagnostics then
                                        logger.info(TAG, "diag: set aside", k,
                                            Store._lg.verifyListFile(st, k, v, dest)
                                                and "parked and verified" or "park FAILED (fetched again later)")
                                    end
                                else UIManager:scheduleIn(2, reap) end
                            end
                            UIManager:scheduleIn(2, reap)
                            done, how = true, "writing in the background"
                        end
                    end
                end
            end
            local flush_held = type(Store._lg.flush_pending) == "table"
                and Store._lg.flush_pending[k] ~= nil
            if not flush_held and not park_alive then
                if path and O.lfs.attributes(path, "mode") == "file" then os.remove(path) end
                if path then os.remove(path .. ".old") end
                written[k], at[k] = nil, nil
            end
            page_cache[k] = nil
            if done then n = n + 1 end
            if diag then logger.info(TAG, "diag: set aside", k, "(" .. count .. " books):", how) end
        end
    end
    return n
end

-- parked/<tag>/ back into use (past the 4 hours without Offline Library: left behind)
local function unparkLists(tag)
    local st = listsStore()
    if not st then return 0 end
    local dir = parkedDir(st, tag, false)
    if O.lfs.attributes(dir, "mode") ~= "directory" then return 0 end
    local now, ttl, n = os.time(), LIST_TTL, 0
    local names = {}
    pcall(function() for name in O.lfs.dir(dir) do if name:match("%.lua$") then names[#names + 1] = name end end end)
    local diag = cfg.diagnostics
    -- revised (Bear HIGH): a list file a flush/park helper still
    -- holds is neither renamed over nor deleted here; it stays
    -- parked for the next switch back
    local preserved = {}
    local park_writing = false
    if O.list_writers then
        for _pid, kind in pairs(O.list_writers) do
            if kind == "park" then park_writing = true end
        end
    end
    for i = 1, #names do
        local from = dir .. "/" .. names[i]
        -- test 29: a list saved whole by an older test (MBs): not read here; back in the lists
        -- folder, a helper puts it on disk the new way
        if (O.lfs.attributes(from, "size") or 0) > LEGACY_MAX then
            local dest = st.dir .. "/" .. names[i]
            if park_writing or (type(Store._lg.flush_pending) == "table"
                    and next(Store._lg.flush_pending) ~= nil) then
                preserved[names[i]] = true
            elseif os.rename(from, dest) then
                to_convert[#to_convert + 1] = dest
                UIManager:scheduleIn(1, function() pcall(O.convertLists) end)
                n = n + 1
            end
            if diag then logger.info(TAG, "diag: bring back", names[i], "(saved whole before): put on disk the new way") end
        else
            local okO, f = pcall(st.LS.open, st.LS, from)
            local k, v = okO and f and f:readSetting("key"), okO and f and f:readSetting("data")
            local why
            if not okO or not f then why = "couldn't open: " .. tostring(f)
            elseif type(k) ~= "string" or type(v) ~= "table" or not (type(v.items) == "table" or isBig(v)) then
                why = "not a list (half-written?)"
            elseif isBig(v) and O.lfs.attributes(v.dir, "mode") ~= "directory" then why = "its books are gone"
            elseif entryCount(v) == 0 then why = "empty"
            elseif type(Store._lg.flush_pending) == "table"
                    and Store._lg.flush_pending[k] ~= nil then
                why = "a flush helper holds it"
                preserved[names[i]] = true
            elseif page_cache[k] ~= nil then why = "already in use"
            elseif (not O.keepLists() or (O.tempExpired and O.tempExpired(v)))
                    and not (type(v.t) == "number" and now - v.t < ttl) then
                -- test60 temp cache: no saved details, older than
                -- LIST_TTL: expired even while Offline Library is on
                why = "older than " .. math.floor(ttl / 3600) .. " h"
            end
            if not why then
                local path = listFile(st, k)
                if os.rename(from, path) then
                    written[k], at[k] = sig(v), path
                end
                page_cache[k] = v
                for id, p in pairs(isBig(v) and type(v.patches) == "table" and v.patches or {}) do Store.patches[id] = p end
                n = n + 1
            end
            if why and park_writing then preserved[names[i]] = true end
            if diag then
                logger.info(TAG, "diag: bring back", names[i], type(k) == "string" and ("= " .. k) or "",
                    type(v) == "table" and ("(" .. entryCount(v) .. " books)") or "",
                    why and ("left: " .. why) or "back")
            end
        end
    end
    if next(preserved) == nil then
        emptyDir(dir)
        pcall(O.lfs.rmdir, dir)
    else
        local left = {}
        pcall(function() for name in O.lfs.dir(dir) do
            if name ~= "." and name ~= ".." and not preserved[name] then
                left[#left + 1] = name
            end
        end end)
        for i = 1, #left do os.remove(dir .. "/" .. left[i]) end
    end
    return n
end

-- 2.2.18 (TK, Dec 12: The Stranger, from Books, showed no series / More by / Similar with
-- Bulk Books picked): a Book Page for a book from a library that isn't shown reads that
-- library's biggest set-aside list, only for its strips; nothing is kept here (the Book Page
-- holds it while it's open). Lists over 2 MB stay on disk (a 14,000-book library never loads
-- for one page). nil: none, too big, or unreadable.
local OTHER_MAX = 2 * 1024 * 1024
function O.otherLibraryBooks(id)
    local lib = tonumber(O.Libs and O.Libs.of and O.Libs.of(id))
    local st = listsStore()
    if not (lib and st) then return nil end
    local base = parkedBase(st)
    if O.lfs.attributes(base, "mode") ~= "directory" then return nil end
    local best, best_size, best_v = nil, 0, nil
    pcall(function()
        for name in O.lfs.dir(base) do
            local has = name == "all"
            if name ~= "." and name ~= ".." and not has then
                for part in name:gmatch("[^%-]+") do if tonumber(part) == lib then has = true end end
            end
            if has and O.lfs.attributes(base .. "/" .. name, "mode") == "directory" then
                for f in O.lfs.dir(base .. "/" .. name) do
                    if f:match("%.lua$") then
                        local p = base .. "/" .. name .. "/" .. f
                        local size = O.lfs.attributes(p, "size") or 0
                        -- test 29: a list on disk wins (its entry is small; read to see)
                        local okO, fh = pcall(st.LS.open, st.LS, p)
                        local v = size <= 400 * 1024 and okO and fh and fh:readSetting("data")
                        -- test60 temp cache: no saved details and older
                        -- than LIST_TTL: expired, not used for strips
                        if type(v) == "table" and O.tempExpired and O.tempExpired(v) then v = nil end
                        if isBig(v) then
                            local n = (tonumber(v.total) or 0) * 1000
                            if n > best_size then best, best_size, best_v = p, n, v end
                        elseif size > best_size and size <= OTHER_MAX and not isBig(best_v) then
                            best, best_size, best_v = p, size, nil
                        end
                    end
                end
            end
        end
    end)
    if not best then return nil end
    local v = best_v
    if not v then
        local okO, f = pcall(st.LS.open, st.LS, best)
        v = okO and f and f:readSetting("data")
    end
    -- test 29: a big one is on disk: its list (read a piece at a time) instead
    if isBig(v) and O.lfs.attributes(v.dir, "mode") == "directory" then
        if cfg.diagnostics then logger.info(TAG, "diag: book page: library", lib, "not shown: its set-aside list on disk,", v.total, "books") end
        return Store.view(v)
    end
    if type(v) ~= "table" or type(v.items) ~= "table" or #v.items == 0 then return nil end
    if O.tempExpired and O.tempExpired(v) then return nil end
    if cfg.diagnostics then logger.info(TAG, "diag: book page: library", lib, "not shown: its set-aside list for the strips,", #v.items, "books") end
    return v.items
end

-- Revised again (Bear HIGH, clear-parked silent no-op): a park or
-- flush helper anywhere used to make Clean Up / Delete leave the
-- set-aside lists behind with no retry and no word to the caller,
-- and the stale lists unparked later. Now the clear is deferred
-- and retried (every 10 s, up to about two minutes) until no such
-- helper is writing, it returns true only when the lists are
-- actually gone, and every deferral / give-up is logged.
-- (helpers hang off O: this file is at Lua's 200-local limit)
function O._parkWriterAlive()
    if O.list_writers then
        for _pid, kind in pairs(O.list_writers) do
            if kind == "park" or kind == "flush" then return kind end
        end
    end
    return nil
end
-- test62 (Bear HIGH): a retry is no longer dropped when a library
-- switch parks new lists meanwhile (that left the stale lists to
-- resurrect on the next switch). The first deferred attempt
-- snapshots the set-aside files it was asked to remove; retries
-- remove exactly those files, whenever the writer finishes, and
-- lists set aside after the request are left alone. A second
-- request while a retry waits replaces it with its own snapshot
-- (coalesced, never silently lost), and callers get false until
-- the snapshot is actually gone.
-- Bear test62 audit HIGH1: pathname alone is not identity. The
-- snapshot records each file's size/mtime/inode and the park
-- generation; at clear time the folders are re-enumerated. If no
-- new park happened (generation unchanged), files landed late by
-- the writer being waited on belong to the generation being
-- cleared and go too. If a new park happened, only snapshot files
-- whose identity is unchanged are removed; a fresh list re-parked
-- at the same path (different identity) is left alone and logged.
function O._parkedSnapshot(dirs, base, defer_hash)
    -- Bear revised6 HIGH: whole-file hashing was unbounded on the
    -- UI thread at snapshot AND at proven, and the wall tracer
    -- summed os.time() per file (1 s granularity, misleading).
    -- Revised7: hashing is a bounded, yielding job. One slice
    -- reads at most 64 KB (16 KB chunks), touches at most 32
    -- files, and stops after about 8 ms; slices run through
    -- UIManager:scheduleIn, so taps and redraws interleave.
    -- The whole file is still hashed (no cap, no sampled
    -- windows); only the per-slice UI block is bounded. Wall
    -- time is one perfNow interval around the whole snapshot
    -- hash phase and one around the whole clear, never a
    -- per-file os.time() sum. Race safety: a park increments
    -- the generation before touching parked files, so if the
    -- generation changes before a snapshot hash finishes, the
    -- unfinished identities are aborted as hash_err and can
    -- never false-prove a fresh file; finished hashes stand.
    local snap = { paths = {}, dirs = {}, base = base,
        gen = O._park_gen or 0, enum_err = false,
        hash_jobs = {}, hash_job_i = 1, hash_phase = "snapshot",
        hash_files = 0, hash_bytes = 0, hash_cpu = 0,
        hash_slices = 0, hash_max_slice_bytes = 0,
        hash_max_slice_ms = 0,
        hash_wall_start = O.perfNow and O.perfNow() or nil,
        proven_hash_files = 0, proven_hash_bytes = 0,
        proven_hash_cpu = 0, proven_hash_slices = 0,
        _hash_waiters = {}, _hash_gen = 0 }
    local function ident(path, queue_hash)
        local a = (O.lfs.symlinkattributes and O.lfs.symlinkattributes(path))
            or O.lfs.attributes(path)
        if type(a) ~= "table" then return nil end
        local id = { size = a.size, mtime = a.modification, ino = a.ino,
            mode = a.mode, target = a.target }
        if a.mode == "file" and a.size == 0 then
            id.hash, id.hash2 = 5381, 0 -- empty content is its own proof
        elseif a.mode == "file" and a.size and a.size > 0 and queue_hash then
            id.hash_pending = true
            snap.hash_jobs[#snap.hash_jobs + 1] = { path = path, id = id,
                phase = snap.hash_phase, fed = 0, h = 5381, h2 = 0 }
        end
        return id
    end
    snap.ident = ident
    -- Bear revised7 HIGH3: perfNow may be nil; os.clock CPU time
    -- still bounds a slice, so the time bound is never absent.
    local function nowMs()
        if O.perfNow then return O.perfNow() end
        return os.clock() * 1000
    end
    -- Bear revised7 HIGH1: waiters queue, never a single slot a
    -- second waiter overwrites; a throwing waiter is logged and
    -- retried (bounded), never swallowed silently.
    snap._onHashReady = function(cb)
        snap._hash_waiters[#snap._hash_waiters + 1] = { cb = cb, tries = 0 }
    end
    local function runWaiters()
        local waiters = snap._hash_waiters
        snap._hash_waiters = {}
        for _i, w in ipairs(waiters) do
            local function attempt()
                local okW, errW = pcall(w.cb)
                if okW then return end
                w.tries = w.tries + 1
                logger.warn(TAG, "clear-parked hash-ready waiter failed:",
                    tostring(errW), "try", w.tries)
                if w.tries < 3 then
                    local okS = pcall(UIManager.scheduleIn, UIManager, 1, attempt)
                    if not okS then
                        logger.warn(TAG,
                            "clear-parked hash-ready waiter retry could not be scheduled")
                    end
                end
            end
            attempt()
        end
    end
    local function finishPhase()
        local phase = snap.hash_phase
        if phase == "snapshot" then
            snap.hash_phase = "snapshot-done"
            snap.hash_wall_ms = (O.perfNow and snap.hash_wall_start)
                and math.floor(O.perfNow() - snap.hash_wall_start + 0.5) or -1
            if cfg.diagnostics then
                logger.info(TAG, string.format(
                    "tracer: clear-parked snapshot-hash done gen=%s hash_files=%d hash_bytes=%d hash_cpu_ms=%d hash_wall_ms=%d hash_slices=%d max_slice_bytes=%d max_slice_ms=%d",
                    tostring(snap.gen), snap.hash_files, snap.hash_bytes,
                    math.floor(snap.hash_cpu * 1000 + 0.5), snap.hash_wall_ms,
                    snap.hash_slices, snap.hash_max_slice_bytes,
                    snap.hash_max_slice_ms))
            end
        elseif phase == "proven" then
            snap.hash_phase = "done"
            snap.proven_hash_wall_ms = (O.perfNow and snap.proven_wall_start)
                and math.floor(O.perfNow() - snap.proven_wall_start + 0.5) or -1
            if cfg.diagnostics then
                logger.info(TAG, string.format(
                    "tracer: clear-parked proven-hash done proven_hash_files=%d proven_hash_bytes=%d proven_hash_cpu_ms=%d proven_hash_wall_ms=%d proven_hash_slices=%d max_slice_bytes=%d max_slice_ms=%d",
                    snap.proven_hash_files, snap.proven_hash_bytes,
                    math.floor(snap.proven_hash_cpu * 1000 + 0.5),
                    snap.proven_hash_wall_ms, snap.proven_hash_slices,
                    snap.hash_max_slice_bytes, snap.hash_max_slice_ms))
            end
        end
        runWaiters()
    end
    local function abortJobs(reason)
        for i = snap.hash_job_i, #snap.hash_jobs do
            local job = snap.hash_jobs[i]
            if job.fh then pcall(job.fh.close, job.fh) job.fh = nil end
            job.id.hash_pending = nil
            if job.id.hash == nil then job.id.hash_err = reason end
        end
        snap.hash_job_i = #snap.hash_jobs + 1
        finishPhase()
    end
    local slice
    -- Bear revised7 HIGH2: every slice carries the hash generation
    -- it was scheduled under; cancel/restart bumps it, so a stale
    -- queued slice can never fire finishPhase into a new phase or
    -- invoke a newly-queued waiter prematurely.
    slice = function(gen)
        if gen ~= snap._hash_gen then return end
        snap._hash_scheduled = false
        if snap.hash_cancelled then return end
        if snap.hash_phase == "snapshot"
                and (O._park_gen or 0) ~= snap.gen then
            return abortJobs("generation-changed")
        end
        if snap.hash_phase == "proven"
                and (O._park_gen or 0) ~= snap._proven_gen then
            return abortJobs("generation-changed")
        end
        local slice_start = nowMs()
        local cpu0 = os.clock()
        local slice_bytes, slice_files = 0, 0
        while snap.hash_job_i <= #snap.hash_jobs do
            local job = snap.hash_jobs[snap.hash_job_i]
            if not job.fh then
                slice_files = slice_files + 1
                job.fh = io.open(job.path, "rb")
                if not job.fh then
                    job.id.hash_pending = nil
                    job.id.hash_err = "open"
                    snap.hash_job_i = snap.hash_job_i + 1
                end
            end
            if job.fh then
                -- 4 KB chunks: the 8 ms check runs four times as
                -- often, so one chunk cannot overrun the bound far
                local chunk = job.fh:read(4096)
                if chunk then
                    job.fed = job.fed + #chunk
                    slice_bytes = slice_bytes + #chunk
                    if job.phase == "proven" then
                        snap.proven_hash_bytes = snap.proven_hash_bytes + #chunk
                    else
                        snap.hash_bytes = snap.hash_bytes + #chunk
                    end
                    -- byte-wise djb2 + sdbm (Bear revised6 MEDIUM:
                    -- 4-byte word packing weakened the hash);
                    -- unrolled four sequential bytes at a time
                    local h, h2, n = job.h, job.h2, #chunk
                    local i = 1
                    while i + 3 <= n do
                        local b1, b2, b3, b4 = chunk:byte(i, i + 3)
                        h = (h * 33 + b1) % 4294967296
                        h = (h * 33 + b2) % 4294967296
                        h = (h * 33 + b3) % 4294967296
                        h = (h * 33 + b4) % 4294967296
                        h2 = (b1 + h2 * 65599) % 4294967296
                        h2 = (b2 + h2 * 65599) % 4294967296
                        h2 = (b3 + h2 * 65599) % 4294967296
                        h2 = (b4 + h2 * 65599) % 4294967296
                        i = i + 4
                    end
                    while i <= n do
                        local b = chunk:byte(i)
                        h = (h * 33 + b) % 4294967296
                        h2 = (b + h2 * 65599) % 4294967296
                        i = i + 1
                    end
                    job.h, job.h2 = h, h2
                else
                    job.fh:close() job.fh = nil
                    job.id.hash_pending = nil
                    -- a short/racing read never sets a partial hash
                    if job.fed == job.id.size then
                        job.id.hash, job.id.hash2 = job.h, job.h2
                        if job.phase == "proven" then
                            snap.proven_hash_files = snap.proven_hash_files + 1
                        else
                            snap.hash_files = snap.hash_files + 1
                        end
                    else
                        job.id.hash_err = "short-read"
                    end
                    snap.hash_job_i = snap.hash_job_i + 1
                end
            end
            if slice_bytes >= 65536 or slice_files >= 32 then break end
            if nowMs() - slice_start >= 8 then break end
        end
        local cpu = os.clock() - cpu0
        if snap.hash_phase == "proven" then
            snap.proven_hash_cpu = snap.proven_hash_cpu + cpu
            snap.proven_hash_slices = snap.proven_hash_slices + 1
        else
            snap.hash_cpu = snap.hash_cpu + cpu
            snap.hash_slices = snap.hash_slices + 1
        end
        if slice_bytes > snap.hash_max_slice_bytes then
            snap.hash_max_slice_bytes = slice_bytes
        end
        do
            local ms = math.floor(nowMs() - slice_start + 0.5)
            if ms > snap.hash_max_slice_ms then snap.hash_max_slice_ms = ms end
        end
        if snap.hash_job_i > #snap.hash_jobs then
            finishPhase()
        else
            snap._hash_scheduled = true
            local gen = snap._hash_gen
            local okS = pcall(UIManager.scheduleIn, UIManager, 0.01,
                function() slice(gen) end)
            if not okS then
                snap._hash_scheduled = false
                abortJobs("schedule-failed")
            end
        end
    end
    snap._startHash = function()
        if snap.hash_cancelled or snap._hash_scheduled then return end
        if snap.hash_job_i > #snap.hash_jobs then return finishPhase() end
        -- first slice runs now, still bounded (64 KB / 32 files /
        -- about 8 ms), so the common small parked lists are fully
        -- hashed before any park can change the generation; only
        -- larger work yields through the UI timer
        slice(snap._hash_gen)
    end
    snap._cancelHash = function(reason)
        if snap.hash_phase ~= "snapshot" and snap.hash_phase ~= "proven" then
            return
        end
        snap.hash_cancelled = true
        snap._hash_gen = snap._hash_gen + 1 -- stale slices die
        snap._hash_scheduled = false
        for i = snap.hash_job_i, #snap.hash_jobs do
            local job = snap.hash_jobs[i]
            if job.fh then pcall(job.fh.close, job.fh) job.fh = nil end
            job.id.hash_pending = nil
            if job.id.hash == nil then job.id.hash_err = reason end
        end
        snap.hash_job_i = #snap.hash_jobs + 1
        snap.hash_phase = "cancelled"
    end
    snap._startProven = function()
        if snap.hash_phase == "done" or snap.hash_phase == "proven" then return end
        snap.hash_cancelled = false
        snap._hash_gen = snap._hash_gen + 1 -- stale slices die
        snap._hash_scheduled = false
        snap.hash_phase = "proven"
        snap._proven_gen = O._park_gen or 0
        snap.proven_wall_start = O.perfNow and O.perfNow() or nil
        snap.now_paths = {}
        snap.hash_jobs, snap.hash_job_i = {}, 1
        for path, was in pairs(snap.paths) do
            if not was.ident_err then
                local now = ident(path, false)
                snap.now_paths[path] = now
                if now and was.mode == "file" and was.size and was.size > 0
                        and was.hash ~= nil and now.mode == "file"
                        and now.size == was.size then
                    now.hash_pending = true
                    snap.hash_jobs[#snap.hash_jobs + 1] = { path = path,
                        id = now, phase = "proven", fed = 0,
                        h = 5381, h2 = 0 }
                end
            end
        end
        snap._startHash()
    end
    local function note(path)
        -- a failed identity is recorded as failed, never as an
        -- empty identity that later compares unequal and still
        -- reports gone (Bear revised audit HIGH)
        snap.paths[path] = ident(path, true) or { ident_err = true }
    end
    local function addDir(d, depth)
        depth = depth or 0
        for _i, old in ipairs(snap.dirs) do if old == d then return end end
        snap.dirs[#snap.dirs + 1] = d
        note(d) -- Bear revised2 HIGH: top-level dirs were never noted
        local smode = O.lfs.symlinkattributes
            and O.lfs.symlinkattributes(d, "mode") or O.lfs.attributes(d, "mode")
        if smode == "directory" and depth < 8 then
            local okE = pcall(function()
                for name in O.lfs.dir(d) do
                    if name ~= "." and name ~= ".." then
                        local path = d .. "/" .. name
                        local m = O.lfs.symlinkattributes
                            and O.lfs.symlinkattributes(path, "mode")
                            or O.lfs.attributes(path, "mode")
                        if m == "directory" then
                            -- snapshot recursion matches clear
                            -- recursion (depth 8), never follows links
                            addDir(path, depth + 1)
                        else
                            note(path)
                        end
                    end
                end
            end)
            if not okE then snap.enum_err = true end
        end
    end
    for _i, d in ipairs(dirs) do
        if O.lfs.attributes(d, "mode") == "directory" then
            addDir(d)
        elseif O.lfs.attributes(d, "mode") then
            note(d) -- a loose file passed as a "dir" is still snapshotted
        end
    end
    -- loose files directly under the base were never enumerated,
    -- so they survived a "gone" report (Bear revised audit HIGH)
    if base and O.lfs.attributes(base, "mode") == "directory" then
        local okE = pcall(function()
            for name in O.lfs.dir(base) do
                if name ~= "." and name ~= ".." then
                    local path = base .. "/" .. name
                    if O.lfs.attributes(path, "mode") == "directory" then
                        addDir(path)
                    else
                        note(path)
                    end
                end
            end
        end)
        if not okE then snap.enum_err = true end
    end
    -- test66: same-generation check BEFORE hashing starts, opt-in
    -- only (defer_hash): both real callers attempt the clear
    -- synchronously right after the snapshot, and with no
    -- park/flush writer alive no park can interleave in that
    -- synchronous stretch, so the clear lands same-generation and
    -- identity hashing is provably unneeded (the same-gen clear
    -- cancels it). With a writer alive the clear retries and a
    -- park may land meanwhile, so hashing starts now. Default
    -- (no defer_hash) hashes at snapshot exactly as before: a
    -- snapshot held across a generation change keeps its proof.
    snap.hash_deferred = defer_hash and not O._parkWriterAlive() or false
    if cfg.diagnostics then
        local n, ino_n, hash_n, err_n, empty_n, link_n = 0, 0, 0, 0, 0, 0
        local target_n, big_n, max_size, pending_bytes = 0, 0, 0, 0
        for _path, id in pairs(snap.paths) do
            n = n + 1
            if id.ident_err then err_n = err_n + 1
            else
                if id.ino ~= nil then ino_n = ino_n + 1 end
                if id.hash ~= nil then hash_n = hash_n + 1 end
                if id.hash_pending then pending_bytes = pending_bytes + (id.size or 0) end
                if id.mode == "file" and id.size == 0 then empty_n = empty_n + 1 end
                if id.mode == "link" then
                    link_n = link_n + 1
                    if id.target ~= nil then target_n = target_n + 1 end
                end
                if id.mode == "file" and id.size then
                    if id.size > 65536 then big_n = big_n + 1 end
                    if id.size > max_size then max_size = id.size end
                end
            end
        end
        logger.info(TAG, string.format(
            "tracer: clear-parked snapshot gen=%s paths=%d dirs=%d ino_present=%d hash_present=%d hash_pending_files=%d hash_pending_bytes=%d slice_max_bytes=65536 slice_max_ms=8 empty=%d links=%d link_target_present=%d files_over_64k=%d max_file_bytes=%d ident_err=%d enum_err=%s hash_deferred_same_gen=%s",
            tostring(snap.gen), n, #snap.dirs, ino_n, hash_n,
            (function() local c = 0
                for _p, id2 in pairs(snap.paths) do
                    if id2.hash_pending then c = c + 1 end
                end return c end)(),
            pending_bytes, empty_n, link_n, target_n,
            big_n, max_size, err_n, tostring(snap.enum_err),
            tostring(snap.hash_deferred)))
    end
    if not snap.hash_deferred then
        snap._startHash() -- first bounded slice now, rest yield
    end
    return snap
end
function O._clearParkedSnapshot(snap)
    if not snap._clear_wall_start and O.perfNow then
        snap._clear_wall_start = O.perfNow()
    end
    local same_gen = (O._park_gen or 0) == (snap.gen or 0)
    if same_gen then
        -- identity proof is not needed in the same generation;
        -- cancel any pending hash slices instead of blocking
        if snap._cancelHash then snap._cancelHash("cancelled-same-generation") end
    elseif snap.hash_phase == "snapshot" then
        snap._startHash()
        return false, "hash-pending"
    elseif snap.hash_phase == "snapshot-done" or snap.hash_phase == "cancelled" then
        snap._startProven()
        if snap.hash_phase ~= "done" then return false, "hash-pending" end
    elseif snap.hash_phase == "proven" then
        return false, "hash-pending"
    end
    local gone = not snap.enum_err
    local proven_memo = {}
    local empty_proven, link_proven, unproven_n = 0, 0, 0
    local function proven(path)
        if proven_memo[path] ~= nil then return proven_memo[path] end
        local was = snap.paths[path]
        local result = false
        if was ~= nil and not was.ident_err then
            local now = snap.now_paths and snap.now_paths[path]
                or (snap.ident and snap.ident(path, false) or nil)
            if now ~= nil and was.size == now.size and was.mode == now.mode then
                if was.mode == "directory" then
                    if was.ino ~= nil and now.ino ~= nil then
                        result = was.ino == now.ino
                    else
                        result = was.mtime == now.mtime
                    end
                elseif was.mode == "link" then
                    if was.target ~= nil and now.target ~= nil then
                        result = was.target == now.target
                    else
                        result = was.mtime == now.mtime
                    end
                    if result then link_proven = link_proven + 1 end
                elseif was.size == 0 then
                    result = now.hash ~= nil
                    if result then empty_proven = empty_proven + 1 end
                else
                    -- whole-file content hash is the proof, ino or
                    -- not; identical content is the same list
                    result = was.hash ~= nil and now.hash ~= nil
                        and not was.hash_err and not now.hash_err
                        and was.hash == now.hash
                        and was.hash2 == now.hash2
                end
            end
            if not result and cfg.diagnostics then
                unproven_n = unproven_n + 1
                if unproven_n <= 20 then
                    logger.info(TAG, string.format(
                        "tracer: clear-parked unproven path=%s was_ino=%s now_ino=%s was_hash=%s now_hash=%s was_hash_err=%s now_hash_err=%s was_target=%s now_target=%s was_size=%s now_size=%s mode=%s",
                        path, tostring(was.ino),
                        tostring(now and now.ino),
                        tostring(was.hash ~= nil),
                        tostring(now and now.hash ~= nil),
                        tostring(was.hash_err or "-"),
                        tostring(now and now.hash_err or "-"),
                        tostring(was.target ~= nil),
                        tostring(now and now.target ~= nil),
                        tostring(was.size),
                        tostring(now and now.size),
                        tostring(was.mode)))
                end
            end
        end
        proven_memo[path] = result
        return result
    end
    local function clearEntry(path, depth)
        depth = depth or 0
        local smode = O.lfs.symlinkattributes
            and O.lfs.symlinkattributes(path, "mode")
            or O.lfs.attributes(path, "mode")
        if not smode then return end
        if smode == "link" then
            if same_gen or proven(path) then
                os.remove(path)
                if O.lfs.symlinkattributes
                        and O.lfs.symlinkattributes(path, "mode") then gone = false end
            else gone = false end
            return
        end
        if smode == "directory" then
            if depth >= 8 then gone = false return end
            -- dir proof BEFORE deleting children (deletion changes
            -- dir mtime/size; Bear revised5 HIGH1)
            local dir_proven = same_gen or proven(path)
            local names = {}
            local okE = pcall(function()
                for name in O.lfs.dir(path) do
                    if name ~= "." and name ~= ".." then names[#names + 1] = name end
                end
            end)
            if not okE then gone = false end
            for _i, name in ipairs(names) do clearEntry(path .. "/" .. name, depth + 1) end
            if dir_proven then pcall(O.lfs.rmdir, path) end
            if O.lfs.attributes(path, "mode") then gone = false end
            return
        end
        local was = snap.paths[path]
        if was and was.ident_err then
            gone = false
            if cfg.diagnostics then
                logger.info(TAG, "diag: set-aside clear:", path,
                    "left alone (its identity could not be read at snapshot)")
            end
        elseif same_gen or proven(path) then
            os.remove(path)
            if O.lfs.attributes(path, "mode") then gone = false end
        else
            gone = false
            if cfg.diagnostics then
                logger.info(TAG, string.format(
                    "diag: set-aside clear: %s left alone (parked after the clear was asked, park gen %s -> %s)",
                    path, tostring(snap.gen), tostring(O._park_gen or 0)))
            end
        end
    end
    local dirs = {}
    for _i, d in ipairs(snap.dirs) do dirs[#dirs + 1] = d end
    if snap.base and same_gen
            and O.lfs.attributes(snap.base, "mode") == "directory" then
        local okE = pcall(function()
            for name in O.lfs.dir(snap.base) do
                if name ~= "." and name ~= ".." then
                    local path = snap.base .. "/" .. name
                    if O.lfs.attributes(path, "mode") == "directory" then
                        local seen = false
                        for _j, old in ipairs(dirs) do if old == path then seen = true end end
                        if not seen then dirs[#dirs + 1] = path end
                    else
                        clearEntry(path)
                    end
                end
            end
        end)
        if not okE then gone = false end
    elseif snap.base then
        for path in pairs(snap.paths) do
            if path:sub(1, #snap.base + 1) == snap.base .. "/"
                    and not path:sub(#snap.base + 2):find("/", 1, true) then
                clearEntry(path)
            end
        end
    end
    for _i, d in ipairs(dirs) do clearEntry(d) end
    if cfg.diagnostics then
        local clear_wall_ms = (O.perfNow and snap._clear_wall_start)
            and math.floor(O.perfNow() - snap._clear_wall_start + 0.5) or -1
        logger.info(TAG, string.format(
            "tracer: clear-parked done gen=%s -> %s same_gen=%s gone=%s dirs=%d hash_files=%d hash_bytes=%d hash_cpu_ms=%d hash_wall_ms=%d hash_slices=%d proven_hash_files=%d proven_hash_bytes=%d proven_hash_cpu_ms=%d proven_hash_wall_ms=%d proven_hash_slices=%d max_slice_bytes=%d max_slice_ms=%d clear_wall_ms=%d empty_proven=%d link_proven=%d unproven=%d hash_deferred_same_gen=%s",
            tostring(snap.gen), tostring(O._park_gen or 0),
            tostring(same_gen), tostring(gone), #dirs,
            snap.hash_files or 0, snap.hash_bytes or 0,
            math.floor((snap.hash_cpu or 0) * 1000 + 0.5),
            snap.hash_wall_ms or -1, snap.hash_slices or 0,
            snap.proven_hash_files or 0, snap.proven_hash_bytes or 0,
            math.floor((snap.proven_hash_cpu or 0) * 1000 + 0.5),
            snap.proven_hash_wall_ms or -1, snap.proven_hash_slices or 0,
            snap.hash_max_slice_bytes or 0, snap.hash_max_slice_ms or 0,
            clear_wall_ms, empty_proven, link_proven, unproven_n,
            tostring(snap.hash_deferred)))
    end
    return gone
end
function O._clearParkedRetry(key, fn, tries)
    O._clear_parked_retry = O._clear_parked_retry or {}
    local token = (O._clear_parked_retry[key] or 0) + 1
    O._clear_parked_retry[key] = token
    UIManager:scheduleIn(10, function()
        if O._clear_parked_retry[key] ~= token then return end
        O._clear_parked_retry[key] = nil
        fn(tries + 1)
    end)
end

-- test 35 (m102b): one library's set-aside lists (its folder is named by the library alone)
function O.clearParkedListsFor(lib, tries, snap)
    local st = listsStore()
    if not st or lib == nil then return false end
    local d = parkedDir(st, tostring(lib), false)
    snap = snap or O._parkedSnapshot({ d }, nil, true)
    local kind = O._parkWriterAlive()
    if kind then
        tries = tries or 0
        if cfg.diagnostics then
            logger.info(TAG, string.format(
                "diag: set-aside lists for %s not cleared yet: a %s helper is writing (try %d); retry scheduled",
                tostring(lib), kind, tries))
        end
        if tries < 12 then
            O._clearParkedRetry("lib:" .. tostring(lib),
                function(t) return O.clearParkedListsFor(lib, t, snap) end,
                tries)
        elseif cfg.diagnostics then
            logger.info(TAG, "diag: set-aside lists for", tostring(lib),
                "still not cleared after retries; left for the next Clean Up / Delete")
        end
        return false
    end
    local gone, why = O._clearParkedSnapshot(snap)
    if why == "hash-pending" then
        -- bounded hash slices are yielding through the UI timer;
        -- resume the clear when they finish, never block on them
        snap._onHashReady(function()
            return O.clearParkedListsFor(lib, tries, snap)
        end)
        return false
    end
    if gone and O._clear_parked_retry then
        O._clear_parked_retry["lib:" .. tostring(lib)] = nil
    end
    return gone
end

-- Clean Up Cache / Delete Offline Library: the set-aside lists go too
function O.clearParkedLists(tries, snap)
    local st = listsStore()
    if not st then return false end
    if not snap then
        local base = parkedBase(st)
        if O.lfs.attributes(base, "mode") ~= "directory" then return true end
        local dirs = {}
        pcall(function() for name in O.lfs.dir(base) do if name ~= "." and name ~= ".." then dirs[#dirs + 1] = base .. "/" .. name end end end)
        snap = O._parkedSnapshot(dirs, base, true)
    end
    local kind = O._parkWriterAlive()
    if kind then
        tries = tries or 0
        if cfg.diagnostics then
            logger.info(TAG, string.format(
                "diag: set-aside lists not cleared yet: a %s helper is writing (try %d); retry scheduled",
                kind, tries))
        end
        if tries < 12 then
            O._clearParkedRetry("all",
                function(t) return O.clearParkedLists(t, snap) end,
                tries)
        elseif cfg.diagnostics then
            logger.info(TAG, "diag: set-aside lists still not cleared after retries; left for the next Clean Up / Delete")
        end
        return false
    end
    local gone, why = O._clearParkedSnapshot(snap)
    if why == "hash-pending" then
        snap._onHashReady(function()
            return O.clearParkedLists(tries, snap)
        end)
        return false
    end
    if gone and O._clear_parked_retry then O._clear_parked_retry["all"] = nil end
    return gone
end

-- at start, without Offline Library: set-aside lists past the 4 hours go (by file date)
local function pruneParked()
    if O.keepLists() then return end
    local st = listsStore()
    if not st then return end
    local base = parkedBase(st)
    if O.lfs.attributes(base, "mode") ~= "directory" then return end
    local now, ttl = os.time(), LIST_TTL
    local dirs = {}
    pcall(function() for name in O.lfs.dir(base) do if name ~= "." and name ~= ".." then dirs[#dirs + 1] = base .. "/" .. name end end end)
    for i = 1, #dirs do
        local names, left = {}, 0
        pcall(function() for name in O.lfs.dir(dirs[i]) do if name ~= "." and name ~= ".." then names[#names + 1] = name end end end)
        for j = 1, #names do
            local p = dirs[i] .. "/" .. names[j]
            local m = O.lfs.attributes(p, "modification")
            if not m or now - m >= ttl then os.remove(p) else left = left + 1 end
        end
        if left == 0 then pcall(O.lfs.rmdir, dirs[i]) end
    end
end
pcall(pruneParked)

-- test60 scope proof: a saved list's libs tag is a claim, not proof. A
-- single-library save used to be tagged "all" (163 Books books claiming
-- every library while 14,975 details were saved), and the virtual switch
-- then served it for All Libraries. scopeCovers trusts a covering tag
-- only when the saved-details / library totals do not contradict it;
-- on a contradiction (or an unknown / non-covering tag) the list's own
-- book numbers are scanned once through Libs.of (memoised by entry,
-- library-map generation and details revision) and a conclusive scan
-- retags every entry sharing the folder to the proven libraries.
-- Unknown libs covers nothing on its own: the only fallback is the
-- legacy single-library list whose scope still matches FILTER_KEY and
-- whose size does not contradict the details/totals for that scope.
-- No new top-level locals here (200-local main-chunk limit): O.* only.
O._scope_state = { proof = setmetatable({}, { __mode = "k" }), details = nil }
function O._scopeParse(scope)
    if scope == nil or scope == "all" then return { all = true, sig = "all", set = {}, ids = {} } end
    if type(scope) == "number" then scope = { scope } end
    local ids, set = {}, {}
    if type(scope) == "table" then
        for _i, v in ipairs(scope) do
            local n = tonumber(v)
            if n and not set[n] then ids[#ids + 1], set[n] = n, true end
        end
    elseif type(scope) == "string" then
        if scope == "none" or scope == "" then return { none = true, sig = "none", set = {}, ids = {} } end
        for v in scope:gmatch("%d+") do
            local n = tonumber(v)
            if n and not set[n] then ids[#ids + 1], set[n] = n, true end
        end
    else
        return nil
    end
    if #ids == 0 then return { none = true, sig = "none", set = {}, ids = {} } end
    table.sort(ids)
    return { sig = table.concat(ids, ","), set = set, ids = ids }
end
function O._scopeNamed()
    local set, ids = {}, {}
    local ok, names = pcall(function() return O.Libs.names() end)
    if ok and type(names) == "table" then
        for id in pairs(names) do
            local n = tonumber(id)
            if n and not set[n] then ids[#ids + 1], set[n] = n, true end
        end
    end
    table.sort(ids)
    return set, ids
end
function O._scopeSetCovers(have, want)
    if not have or not want or want.none then return false end
    if have.all then return true end
    if want.all then
        local named, ids = O._scopeNamed()
        if #ids == 0 then return false end
        for _i, id in ipairs(ids) do if not have.set[id] then return false end end
        return true
    end
    for _i, id in ipairs(want.ids) do if not have.set[id] then return false end end
    return true
end
function O._scopeSetExact(have, want)
    if not have or not want or want.none or have.none then return false end
    if have.all and want.all then return true end
    if have.all or want.all then
        -- an explicit list of every named library is All as it stands;
        -- a new library in the names makes it stop matching by itself
        local named, ids = O._scopeNamed()
        if #ids == 0 then return false end
        local explicit = have.all and want or have
        if #explicit.ids ~= #ids then return false end
        for _i, id in ipairs(ids) do if not explicit.set[id] then return false end end
        return true
    end
    if #have.ids ~= #want.ids then return false end
    for _i, id in ipairs(want.ids) do if not have.set[id] then return false end end
    return true
end
function O._scopeProofSubset(proof, want)
    if not proof or want.all then return true end
    for _i, id in ipairs(proof.ids or {}) do if not want.set[id] then return false end end
    return true
end
-- a lower bound on how many books a complete list for want must hold:
-- saved details placed in those libraries, and BookOrbit's library
-- totals. Details in the unknown / no-library bucket (0) are not
-- placed in any library a scope names, and a complete All Libraries
-- list would not hold no-library books, so they cannot contradict a
-- claim: a seeded or legacy list whose books and details have no
-- library placement still serves on its tag. Details placed in a
-- real library do contradict a smaller claimed list (the 163-book
-- list claimed as all against 14,975 placed details), and such a
-- list gets scanned and never covers on its tag alone.
function O._scopeExpected(want)
    local st = O._scope_state
    local rev, gen = Offline.rev or 0, (O.Libs and O.Libs.gen) or 0
    local memo = st.details
    local saving = O.Genres and (O.Genres.running or O.Genres.listing)
    if not memo or ((memo.rev ~= rev or memo.gen ~= gen) and not saving) then
        local counts, total = {}, 0
        local ok, by_lib = pcall(Offline.countByLibrary)
        if ok and type(by_lib) == "table" then
            for lib, n in pairs(by_lib) do
                local lib_id = tonumber(lib) or 0
                counts[lib_id] = tonumber(n) or 0
                if lib_id ~= 0 then total = total + (tonumber(n) or 0) end
            end
        end
        memo = { rev = rev, gen = gen, counts = counts, total = total }
        st.details = memo
    end
    local expected = 0
    if want.all then
        expected = memo.total
    else
        for _i, id in ipairs(want.ids) do expected = expected + (memo.counts[id] or 0) end
    end
    local okT, totals = pcall(function()
        return O.Genres and O.Genres.libraryTotals and O.Genres.libraryTotals()
    end)
    if okT and type(totals) == "table" then
        local sum = 0
        if want.all then
            for _id, n in pairs(totals) do sum = sum + (tonumber(n) or 0) end
        else
            for _i, id in ipairs(want.ids) do sum = sum + (tonumber(totals[tostring(id)]) or 0) end
        end
        if sum > expected then expected = sum end
    end
    return expected
end
function O._proveScope(e)
    if type(e) ~= "table" then return nil end
    local st = O._scope_state
    local gen, rev = (O.Libs and O.Libs.gen) or 0, Offline.rev or 0
    local memo = st.proof[e]
    local saving = O.Genres and (O.Genres.running or O.Genres.listing)
    if memo and memo.gen == gen and (memo.rev == rev or saving)
            and memo.dir == e.dir and memo.total == e.total then
        memo.cached = true
        return memo
    end
    local proof_t0 = os.clock()
    local set, ids, unknown, n = {}, {}, 0, 0
    local function see(id)
        id = tonumber(id)
        if not id then return end
        n = n + 1
        local lib = O.Libs and O.Libs.of and O.Libs.of(id)
        lib = tonumber(lib)
        if lib then
            if not set[lib] then ids[#ids + 1], set[lib] = lib, true end
        else
            unknown = unknown + 1
        end
    end
    if isBig(e) and type(e.ids) == "string" then
        for id in e.ids:gmatch("%d+") do see(id) end
    elseif type(e.items) == "table" then
        for _i, rec in ipairs(e.items) do
            if type(rec) == "table" then see(rec.bookorbit_id) end
        end
    end
    table.sort(ids)
    local proof = { set = set, ids = ids, sig = #ids > 0 and table.concat(ids, ",") or "unknown",
        unknown = unknown, n = n, gen = gen, rev = rev, dir = e.dir, total = e.total,
        cost_ms = math.floor((os.clock() - proof_t0) * 1000 + 0.5), cached = false,
        conclusive = n > 0 and unknown == 0 and n >= (tonumber(e.total) or n) }
    st.proof[e] = proof
    if proof.conclusive then
        local named_set, named_ids = O._scopeNamed()
        local keep_all = e.libs == "all" and #named_ids > 0 and #ids == #named_ids
        if keep_all then
            for _i, id in ipairs(named_ids) do if not set[id] then keep_all = false break end end
        end
        if not keep_all and e.libs ~= proof.sig then
            local was_libs = e.libs
            local protected = false
            for k, v in pairs(page_cache) do
                if type(v) == "table" and ((isBig(e) and v.dir == e.dir) or v == e) then
                    v.libs = proof.sig
                    written[k] = nil -- sig() does not carry libs; force the rewrite
                    if Store._lg.protected_keys[k] then protected = true end
                    st.proof[v] = proof
                end
            end
            e.libs = proof.sig
            lists_dirty = true
            if protected then pcall(Store._lg.writeManifest, "scope retag") end
            if O.flushPageCacheSoon then pcall(O.flushPageCacheSoon) end
            if cfg.diagnostics then
                logger.info(TAG, string.format(
                    "diag: scope proof: saved list %d books claimed %s, its books are in %s; retagged",
                    entryCount(e), tostring(was_libs or "unknown"), proof.sig))
            end
        end
    end
    return proof
end
-- the proven libraries of a saved list, and whether the proof is
-- conclusive (every book's library known, list complete)
function O.provenScope(e)
    local proof = O._proveScope(e)
    if not proof then return nil, false end
    return proof.sig, proof.conclusive, proof
end
function O.scopeCovers(e, scope)
    if type(e) ~= "table" or entryCount(e) <= 0 then return false end
    if type(e.items) == "table" and #e.items < (tonumber(e.total) or 0) then return false end
    local want = O._scopeParse(scope)
    if not want or want.none then return false end
    local tag = type(e.libs) == "string" and e.libs ~= "" and O._scopeParse(e.libs) or nil
    local expected = O._scopeExpected(want)
    local contradicted = expected > entryCount(e)
    if tag and O._scopeSetCovers(tag, want) and not contradicted then return true end
    local proof = O._proveScope(e)
    if proof and proof.conclusive then
        return O._scopeSetCovers({ set = proof.set, ids = proof.ids }, want)
    end
    -- Bear test60 gap-check: an inconclusive scan must not serve a
    -- scope it cannot prove. Unknown-placement books could sit
    -- outside a picked subset, and a contradicted count means books
    -- are missing, so neither a covering tag nor a legacy untagged
    -- list stands on an inconclusive scan for a subset. All
    -- Libraries is the one case that cannot be the wrong scope in
    -- that way: an unknown book can only be in some library
    -- (included) or in none, and completeness is guarded by the
    -- count not being contradicted. A legacy untagged list still
    -- needs the saved filter to name All Libraries.
    if proof and want.all and not contradicted
            and proof.n >= (tonumber(e.total) or proof.n)
            and ((tag and O._scopeSetCovers(tag, want))
                or (not tag and O.kept and O.kept:readSetting(FILTER_KEY) == "all")) then
        return true
    end
    return false
end
function O.scopeMatches(e, scope)
    if type(e) ~= "table" or entryCount(e) <= 0 then return false end
    if type(e.items) == "table" and #e.items < (tonumber(e.total) or 0) then return false end
    local want = O._scopeParse(scope)
    if not want or want.none then return false end
    local tag = type(e.libs) == "string" and e.libs ~= "" and O._scopeParse(e.libs) or nil
    local expected = O._scopeExpected(want)
    local contradicted = expected > entryCount(e)
    if tag and O._scopeSetExact(tag, want) and not contradicted then return true end
    local proof = O._proveScope(e)
    if proof and proof.conclusive then
        return O._scopeSetExact({ set = proof.set, ids = proof.ids }, want)
    end
    -- inconclusive: exact only in the All Libraries case above
    if proof and want.all and not contradicted
            and proof.n >= (tonumber(e.total) or proof.n)
            and ((tag and O._scopeSetExact(tag, want))
                or (not tag and O.kept and O.kept:readSetting(FILTER_KEY) == "all")) then
        return true
    end
    return false
end
-- test61 revised (Bear CRITICAL): proven different scope, for the
-- shrink guard. Unlike scopeMatches, a tag claim proves nothing
-- here and an inconclusive scan proves nothing either: only a
-- conclusive scan of the list's own books, whose library set is
-- not exactly the wanted set, counts. All Libraries with no named
-- libraries known cannot be proven different from anything.
function O.scopeProvenDifferent(e, scope)
    if type(e) ~= "table" or entryCount(e) <= 0 then return false end
    if type(e.items) == "table" and #e.items < (tonumber(e.total) or 0) then return false end
    local want = O._scopeParse(scope)
    if not want or want.none then return false end
    local proof = O._proveScope(e)
    if not (proof and proof.conclusive) then return false end
    if want.all then
        local _named, ids = O._scopeNamed()
        if #ids == 0 then return false end
    end
    return not O._scopeSetExact({ set = proof.set, ids = proof.ids }, want)
end
-- Both lists conclusively prove their libraries from their own
-- books, the proven sets differ, the new list's proven set equals
-- the intended scope exactly, and its size is accounted for: not
-- smaller than the saved details / library totals for its proven
-- scope say a whole list must be, with that expected size known
-- (>0) or whole-fetch proof carried by the caller. Returns true
-- and the new list's proven scope signature, or false and why.
function O._shrinkProvenDifferent(old, info, intended, whole_proof)
    if not isBig(old) or type(info) ~= "table" or type(info.ids) ~= "string" then
        return false, "new list cannot prove its scope"
    end
    if intended == nil then return false, "no intended scope named" end
    local want = O._scopeParse(intended)
    if not want or want.none then
        return false, "no intended scope named"
    end
    local po = O._proveScope(old)
    if not (po and po.conclusive) then
        return false, "saved list scope inconclusive"
    end
    local pn = O._proveScope(info)
    if not (pn and pn.conclusive) then
        return false, "new list scope inconclusive"
    end
    if O._scopeSetExact({ set = po.set, ids = po.ids },
            { set = pn.set, ids = pn.ids }) then
        return false, "proven scope is the saved scope"
    end
    if not O._scopeSetExact({ set = pn.set, ids = pn.ids }, want) then
        return false, string.format(
            "proven scope %s is not the intended scope %s",
            pn.sig, tostring(intended))
    end
    local expected = O._scopeExpected({ set = pn.set, ids = pn.ids })
    if expected > (tonumber(info.total) or 0) then
        return false, string.format(
            "smaller than the %d books saved details/totals place in %s",
            expected, pn.sig)
    end
    if expected <= 0 and not whole_proof then
        return false, "expected size for " .. pn.sig
            .. " unknown and no whole-fetch proof"
    end
    return true, pn.sig
end
-- test62 (Bear HIGH, shrink_whole assertion): combine / subset /
-- shelves-from-saved used to assert shrink_whole=true on a tag or
-- a not-contradicted scope check. Whole now has to be accounted:
-- every source list conclusively proves its libraries from its own
-- books, the sources together cover the intended scope, each
-- source is at least the known expected size for its proven scope
-- (expected unknown proves nothing), and the built list's size is
-- exactly the accounted count from those sources. Anything less
-- returns false and a far-smaller replacement is refused by
-- putBig (the saved list stays; a later fetch can still land).
-- sources: list of entries; want: intended scope; accounted: the
-- exact number of books the sources contribute to the built list;
-- info_total: the built list's total.
function O._wholeFromSource(sources, want, accounted, info_total)
    if type(sources) ~= "table" or #sources == 0 then return false end
    if not accounted or not info_total or accounted ~= info_total then
        return false
    end
    local want_parsed = O._scopeParse(want)
    if not want_parsed or want_parsed.none then return false end
    local have = { set = {}, ids = {} }
    for _i, src in ipairs(sources) do
        if type(src) ~= "table" then return false end
        local proof = O._proveScope(src)
        if not (proof and proof.conclusive) then return false end
        local expected = O._scopeExpected({ set = proof.set, ids = proof.ids })
        if expected <= 0 or (tonumber(src.total) or 0) < expected then
            return false
        end
        for _j, id in ipairs(proof.ids) do
            if not have.set[id] then
                have.set[id] = true
                have.ids[#have.ids + 1] = id
            end
        end
    end
    return O._scopeSetCovers(have, want_parsed)
end

-- the loaded saved list that covers scope, newest first (the offline
-- list and the title list are the candidates; a wrong-scope list is
-- never chosen over a covering one, whatever its age)
function O.coveringList(scope)
    scope = scope == nil and filterNow() or scope
    local best, best_t = nil, -1
    for _i, key in ipairs({ OFF_KEY, "sort=title" }) do
        local e = page_cache[key]
        if type(e) == "table" and e ~= best and O.scopeCovers(e, scope) then
            local t = tonumber(e.full_t) or tonumber(e.t) or 0
            if not best or t > best_t then best, best_t = e, t end
        end
    end
    return best
end
-- Offline Library actually available for scope: turned on, details
-- saved, and a loaded list that covers the scope. This is the gate
-- for serving offline at any age with no TTL refresh on a shelf ask.
function O.offlineAvailable(scope)
    if not cfg.offline_library then return nil end
    local ok, n = pcall(Offline.count)
    if not ok or (tonumber(n) or 0) <= 0 then return nil end
    return O.coveringList(scope)
end
-- test60 temp cache: with no saved offline details at all, a saved
-- list is only a 4-hour temp cache and expires at serve time, Wi-Fi
-- off included. Saved details present: the list is offline content
-- and serves at any age (scope covering is checked separately).
function O.tempExpired(e)
    if type(e) ~= "table" then return true end
    local ok, n = pcall(Offline.count)
    if ok and (tonumber(n) or 0) > 0 then return false end
    return os.time() - (tonumber(e.t) or 0) >= LIST_TTL
end
-- temp freshness is clamped to LIST_TTL even if cache_ttl is larger
function O.tempTTL()
    return math.min(tonumber(cfg.cache_ttl) or LIST_TTL, LIST_TTL)
end

local function checkListsFilter()
    -- test 17 (TK): keyed on the libraries themselves, so Custom › Books and BookOrbit Tweaks'
    -- Books are the same and keep their lists
    local mode, list = O.libraryChoice()
    local now_f
    if mode == "all" then now_f = "all"
    elseif mode == "custom" then now_f = #list > 0 and table.concat(list, ",") or "none"
    else now_f = tweaksFilter() end
    local was = O.kept:readSetting(FILTER_KEY)
    if type(was) == "string" then
        -- test 16 wrote "orbitshelf:<mode>:<ids>"
        local m, ids = was:match("^orbitshelf:(%a+):(.*)$")
        if m == "all" then was = "all" elseif m == "custom" then was = ids ~= "" and ids or "none" end
    end
    -- test60: the virtual switch is gated on the saved list actually
    -- covering the new scope (proof may retag a mis-tagged list first).
    -- A Books-only list claimed as "all" no longer serves All Libraries:
    -- it falls through to park (under its proven scope) / unpark / build.
    local off_e, title_e = page_cache[O.OFF_KEY], page_cache["sort=title"]
    local function savedScope()
        local parts = {}
        for _i, key in ipairs({ O.OFF_KEY, "sort=title" }) do
            local e = page_cache[key]
            if type(e) == "table" and entryCount(e) > 0 then
                parts[#parts + 1] = key .. "=" .. tostring(e.libs or "unknown")
                    .. "(" .. entryCount(e) .. ")"
            end
        end
        return #parts > 0 and table.concat(parts, " ") or "none"
    end
    local saved_before = savedScope()
    local covering = O.coveringList(now_f)
    local covering_big = isBig(covering) and covering or nil
    local function diagScope(action)
        if cfg.diagnostics then
            -- Bear test60 gap-check: proof result and cost on every
            -- switch, for each candidate list (memoised scans say so)
            local proofs = {}
            for _i, key in ipairs({ O.OFF_KEY, "sort=title" }) do
                local e = page_cache[key]
                if type(e) == "table" and entryCount(e) > 0 then
                    local proof = O._proveScope(e)
                    proofs[#proofs + 1] = string.format(
                        "%s proof=%s sig=%s n=%d unknown=%d cost=%dms%s",
                        key, proof and (proof.conclusive and "conclusive" or "inconclusive") or "none",
                        proof and proof.sig or "unknown", proof and proof.n or 0,
                        proof and proof.unknown or 0, proof and proof.cost_ms or 0,
                        proof and proof.cached and " cached" or "")
                end
            end
            logger.info(TAG, string.format(
                "diag: scope switch %s->%s saved=%s covering=%s action=%s %s",
                tostring(was), now_f, saved_before, covering and "yes" or "no", action,
                #proofs > 0 and table.concat(proofs, " ") or "proof=none"))
        end
    end
    local function buildCurrent()
        if not O.buildCombination or O.lib_window then return end
        if mode == "custom" and #list >= 1 then
            local l = list
            UIManager:nextTick(function() pcall(O.buildCombination, l) end)
        elseif mode == "all" then
            UIManager:nextTick(function() pcall(O.buildCombination, "all") end)
        end
    end
    local function parkTagFor(fallback)
        local e = title_e
        if type(e) == "table" and entryCount(e) > 0 then
            local sig, conclusive, proof = O.provenScope(e)
            if conclusive and sig and sig ~= "unknown" then return sig end
            -- repair (fallback nil): the loaded list is known not to cover
            -- the current scope, so it is never parked under that scope
            if fallback == nil and proof and proof.sig ~= "unknown" then return proof.sig end
        end
        return fallback or "unknown"
    end
    local function parkAndUnpark(park_tag, action)
        for k in pairs(first_pages) do first_pages[k] = nil end -- the old Library's first pages
        local okP, put = pcall(parkLists, park_tag)
        if not okP then
            -- couldn't set them aside: they go, as before (never mixed with the new Library's)
            for k in pairs(page_cache) do if libraryScoped(k) then page_cache[k] = nil end end
        end
        local okU, back = pcall(unparkLists, now_f)
        -- test 35 (TK: "if i switch library, will it drop the other library from mem"): the old
        -- Library's pieces and spine list are let go at once (were kept until sleep, a book
        -- opening or the next spine shelf)
        pcall(Store.forget)
        -- test 50: and the path/id maps worked out from the old Library's lists
        onDeviceIdSetChanged()
        -- test 48: and what was worked out from its lists
        if O.clearFilterMemo then pcall(O.clearFilterMemo) end
        if O.clearGroupMemo then pcall(O.clearGroupMemo) end
        if O.BoOffline then pcall(O.BoOffline.forget) end
        lists_dirty = true
        if O.cfg and O.cfg.diagnostics then
            logger.info(TAG, "diag: library changed (" .. tostring(was) .. " -> " .. now_f .. "): "
                .. (okP and put or ("set-aside failed: " .. tostring(put))) .. " list(s) set aside under "
                .. tostring(park_tag) .. ", "
                .. (okU and back or ("bring-back failed: " .. tostring(back))) .. " brought back")
        end
        diagScope(action)
    end
    local memo_key = now_f .. "|" .. tostring(off_e and off_e.dir) .. ":" .. entryCount(off_e)
        .. "|" .. tostring(title_e and title_e.dir) .. ":" .. entryCount(title_e)
    if was == now_f then
        if O.kept:readSetting(FILTER_KEY) ~= now_f then O.kept:saveSetting(FILTER_KEY, now_f) end
        -- test60 repair: the scope did not change, but the loaded big list
        -- does not cover it (legacy mis-tagged "all" for a Books-only
        -- list): park the proven scope, unpark/build the current one.
        -- Once per loaded generation per session; a covering list
        -- landing (build/fetch) clears the condition by itself.
        if (isBig(off_e) or isBig(title_e)) and not covering_big then
            if O._scope_repair_key == memo_key then return end
            O._scope_repair_key = memo_key
            local tag = parkTagFor(nil)
            parkAndUnpark(tag, "repair: park proven " .. tag .. ", unpark/build " .. now_f)
            if not O.coveringList(now_f) then buildCurrent() end
            return
        end
        -- test 43: the Library didn't change but its shelves have no list (TK's Kobo after
        -- test 42: Books picked, its lists gone): made from a saved list, once a session
        if not O._split_tried then
            O._split_tried = true
            UIManager:scheduleIn(20, function() pcall(O.splitSaved, "a save made before test 44") end)
        end
        if not covering and not O._subset_tried and not O.lib_window
                and ((mode == "custom" and #list >= 1) or mode == "all") then
            O._subset_tried = true
            buildCurrent()
        end
        return
    end
    O._subset_tried = nil
    -- test60: virtual only when covering, and (temp cache) only while
    -- fresh when no offline library is available for the new scope
    if was ~= nil and cfg.offline_library and covering_big
            and (O.offlineAvailable(now_f)
                or os.time() - (tonumber(covering_big.t) or 0) < LIST_TTL) then
        for k in pairs(first_pages) do first_pages[k] = nil end
        if O.clearFilterMemo then pcall(O.clearFilterMemo) end
        if O.clearGroupMemo then pcall(O.clearGroupMemo) end
        onDeviceIdSetChanged()
        diagScope("virtual (saved list covers new scope)")
        O.kept:saveSetting(FILTER_KEY, now_f)
        return
    end
    if was ~= nil then
        O._scope_repair_key = memo_key
        parkAndUnpark(parkTagFor(was), covering_big
            and "park/unpark (covering list is temp-expired or offline is off)"
            or "park/unpark/build (saved list does not cover new scope)")
    end
    O.kept:saveSetting(FILTER_KEY, now_f)
    if was == nil then diagScope("first scope recorded") end
    -- test 40/41/43: a scope with no covering list yet is made from each
    -- library's set-aside list (on disk, a background helper, nothing
    -- downloaded); with the Library window open it waits for the close
    -- (menu picker-close trigger, All Libraries included in test60)
    if not O.coveringList(now_f) then buildCurrent() end
end
O.checkListsFilter = checkListsFilter
local combining = false
-- test 41: every shelf list in use, written again (What Counts As A Genre changed)
-- test53: What Counts rewrite as one background queue: small lists in
-- UIManager slices, big lists one merge at a time (helpers already chunk),
-- a newest-first-only list forced through its title pieces, and the saved
-- title list forced from disk when it isn't loaded. A newer pick increments
-- the generation: queued/sliced work stops and merge chunks cancel at their
-- next boundary. done(ok, why, gen) fires exactly once, when the queue is
-- done or cancelled -- "Updating" must not clear before that.
-- test56: a genre pick survives a restart. The pending pick is kept until a
-- rewrite for it finishes; boot resumes it (O.resumeGenreRewrite). A newer
-- pick overwrites it, so a cancelled rewrite never resumes the old source.
O._GENRE_PENDING_KEY = "orbitshelf_genre_rewrite_pending"
function O._genrePendingSet(source)
    pcall(function()
        local cur = O.kept:readSetting(O._GENRE_PENDING_KEY)
        local tries = type(cur) == "table" and cur.source == source and (tonumber(cur.tries) or 0) or 0
        O.kept:saveSetting(O._GENRE_PENDING_KEY, { source = source, at = os.time(), tries = tries })
        if O.kept.flush then O.kept:flush() end
    end)
end
function O._genrePendingClear(source)
    pcall(function()
        local cur = O.kept:readSetting(O._GENRE_PENDING_KEY)
        if type(cur) == "table" and cur.source == source then
            O.kept:delSetting(O._GENRE_PENDING_KEY)
            if O.kept.flush then O.kept:flush() end
        end
    end)
end
function O.rewriteLoadedLists(done)
    local pick_source = cfg.genre_source or "both"
    O._genrePendingSet(pick_source)
    O._genre_gen = (O._genre_gen or 0) + 1
    local gen = O._genre_gen
    local cands, seen_dir, seen_items = {}, {}, {}
    local function rank(_k) return 1 end -- test56: order by size below, not key
    for k, e in pairs(page_cache) do
        if isBig(e) and e.order ~= "r" and not seen_dir[e.dir] then
            seen_dir[e.dir] = true
            cands[#cands + 1] = { kind = "big", key = k, entry = e, rank = rank(k),
                label = tostring(k) .. " (" .. tostring(e.total) .. ")" }
        end
    end
    -- only recently_added loaded: same folder's title pieces are the list
    for k, e in pairs(page_cache) do
        if isBig(e) and e.order == "r" and not seen_dir[e.dir]
                and k == "sort=recently_added" then
            seen_dir[e.dir] = true
            local clone = {}
            for kk, vv in pairs(e) do clone[kk] = vv end
            clone.order = nil
            cands[#cands + 1] = { kind = "big", key = "sort=title", entry = clone,
                rank = 1, label = "sort=title from recently_added (" .. tostring(e.total) .. ")",
                opts = { entry = clone, install = true, from_recent = true } }
        end
    end
    -- saved title list on disk, not loaded (parked / not in page_cache);
    -- skipped when a title/offline big list is already queued (no disk scan
    -- on the menu tap in the common case)
    local have_title = false
    for _i, c in ipairs(cands) do if c.key == "sort=title" or c.key == O.OFF_KEY then have_title = true end end
    if not have_title then
        local st = listsStore()
        local dirs = st and listDirs(st) or {}
        if st then
            local pd = parkedDir(st, filterNow(), false)
            if O.lfs.attributes(pd, "mode") == "directory" then dirs[#dirs + 1] = pd end
        end
        for _i, dir in ipairs(dirs) do
            pcall(function()
                for name in O.lfs.dir(dir) do
                    if name:match("%.lua$") then
                        local path = dir .. "/" .. name
                        if (O.lfs.attributes(path, "size") or 0) <= LEGACY_MAX then
                            local okO, f = pcall(st.LS.open, st.LS, path)
                            local k = okO and f and f:readSetting("key")
                            local v = okO and f and f:readSetting("data")
                            if (k == "sort=title" or k == O.OFF_KEY) and isBig(v)
                                    and v.order ~= "r" and not seen_dir[v.dir]
                                    and O.lfs.attributes(v.dir, "mode") == "directory" then
                                seen_dir[v.dir] = true
                                cands[#cands + 1] = { kind = "big", key = k, entry = v,
                                    rank = 1, label = tostring(k) .. " saved (" .. tostring(v.total) .. ")",
                                    opts = { entry = v, install = true } }
                            end
                        end
                    end
                end
            end)
        end
    end
    for k, e in pairs(page_cache) do
        if type(e) == "table" and type(e.items) == "table" and #e.items > 0
                and not seen_items[e.items] then
            seen_items[e.items] = true
            cands[#cands + 1] = { kind = "small", key = k, entry = e, rank = 0,
                label = tostring(k) .. " small (" .. #e.items .. ")" }
        end
    end
    -- test56 scoped first: the library on screen (small total) rewrites
    -- before the whole 14,975 list, so its Genres shelf is right in seconds
    -- instead of after the full-list merge. Whole list still follows.
    for _i, c in ipairs(cands) do
        c.total_n = c.kind == "small" and #(c.entry.items or {})
            or tonumber(c.entry.total) or math.huge
    end
    table.sort(cands, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        if a.total_n ~= b.total_n then return a.total_n < b.total_n end
        return a.label < b.label
    end)
    local job = { gen = gen, at = 0, done_n = 0, failed = {}, step = nil, finished = false }
    local function finish(ok, why)
        if job.finished then return end
        job.finished = true
        if job.step then UIManager:unschedule(job.step) job.step = nil end
        if cfg.diagnostics then
            logger.info(TAG, string.format(
                "diag: genre rewrite gen %d %s: %d/%d list(s)%s", gen,
                ok and "done" or tostring(why or "failed"), job.done_n, #cands,
                #job.failed > 0 and ("; " .. table.concat(job.failed, "; ")) or ""))
        end
        if ok then
            -- HIGH18: the checkpoint clears only after the rewritten lists
            -- are verified on disk (flush landed, nothing pending/dirty)
            if O.flushPageCache then pcall(O.flushPageCache, false) end
            local function clear_when_durable(tries)
                local pending = Store._lg.flush_pending and next(Store._lg.flush_pending) ~= nil
                if not pending and not lists_dirty then
                    O._genrePendingClear(pick_source)
                elseif tries < 12 then
                    UIManager:scheduleIn(10, function() clear_when_durable(tries + 1) end)
                elseif cfg.diagnostics then
                    logger.info(TAG, "diag: genre rewrite done but flush not durable; checkpoint kept for boot resume")
                end
            end
            clear_when_durable(0)
        end
        if done then pcall(done, ok, why, gen) end
    end
    local function cancelled() return gen ~= O._genre_gen end
    local run_next
    local function run_small(c)
        local items, i = c.entry.items, 0
        local slice
        slice = function()
            job.step = nil
            if cancelled() then return finish(false, "cancelled") end
            local t0 = O.perfNow and O.perfNow() or 0
            local n = 0
            while i < #items do
                i = i + 1
                local rec = items[i]
                if type(rec) == "table" and rec.bookorbit_id then
                    local g = O.Genres and O.Genres.of and O.Genres.of(rec)
                    if g then
                        rec.genres = g
                    elseif cfg.offline_library and Offline.has(rec.bookorbit_id) then
                        pcall(Offline.fill, rec, true)
                    end
                end
                n = n + 1
                if n % 64 == 0 and O.perfNow and O.perfNow() - t0 >= 10 then break end
                if not O.perfNow and n >= 200 then break end
            end
            if i < #items then
                job.step = slice
                return UIManager:scheduleIn(0.01, slice)
            end
            c.entry.rev = (c.entry.rev or 0) + 1
            job.done_n = job.done_n + 1
            if O.clearGroupMemo then pcall(O.clearGroupMemo) end
            run_next()
        end
        job.step = slice
        UIManager:nextTick(slice)
    end
    local function run_big(c)
        if cancelled() then return finish(false, "cancelled") end
        local opts = {}
        for kk, vv in pairs(c.opts or {}) do opts[kk] = vv end
        opts.entry = opts.entry or c.entry
        opts.genre_gen = gen
        local okR, r, why = pcall(O.rewriteBigList, c.key, function(ok, w)
            if cancelled() then return finish(false, "cancelled") end
            if ok then job.done_n = job.done_n + 1
            else job.failed[#job.failed + 1] = c.label .. ": " .. tostring(w) end
            run_next()
        end, opts)
        if okR and r then return end
        if okR and why == "already rewriting" then
            -- the superseded rewrite is cancelling at its next chunk; wait for it
            local retry = function()
                job.step = nil
                if cancelled() then return finish(false, "cancelled") end
                run_big(c)
            end
            job.step = retry
            return UIManager:scheduleIn(1, retry)
        end
        job.failed[#job.failed + 1] = c.label .. ": " .. tostring(okR and why or r)
        run_next()
    end
    run_next = function()
        if job.finished then return end
        if cancelled() then return finish(false, "cancelled") end
        job.at = job.at + 1
        local c = cands[job.at]
        if not c then
            savePageCache()
            if O.clearGroupMemo then pcall(O.clearGroupMemo) end
            local bs = getBookshelf()
            if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
            return finish(#job.failed == 0,
                #job.failed > 0 and table.concat(job.failed, "; ") or nil)
        end
        if c.kind == "small" then run_small(c) else run_big(c) end
    end
    local labels = {}
    for _i, c in ipairs(cands) do labels[#labels + 1] = c.label end
    if cfg.diagnostics then
        logger.info(TAG, "diag: genre rewrite gen", gen, "queued", #cands,
            "list(s):", table.concat(labels, ", "))
    end
    local handle = { gen = gen, cancel = function()
        if gen == O._genre_gen then O._genre_gen = gen + 1 end
        finish(false, "cancelled")
    end }
    if #cands == 0 then
        UIManager:nextTick(function() finish(false, "no saved list") end)
    else
        UIManager:nextTick(run_next)
    end
    return #cands, #cands .. " list(s) queued: " .. table.concat(labels, ", "), handle
end

-- test56: boot resume for a genre pick a restart interrupted. Only when the
-- kept pick still matches the saved setting; retries while no list is
-- loaded yet, then gives up until the next pick/boot (pending stays kept).
O._genre_resume_tries = 0
function O.resumeGenreRewrite()
    local pend
    pcall(function() pend = O.kept:readSetting(O._GENRE_PENDING_KEY) end)
    if type(pend) ~= "table" or type(pend.source) ~= "string" then return false end
    if pend.source ~= (cfg.genre_source or "both") then
        O._genrePendingClear(pend.source) -- stale pick, setting moved on
        return false
    end
    if O._genre_rewrite_handle then return true end -- already running
    -- HIGH18 crash-loop guard: a pick that keeps crashing the rewrite stops
    -- resuming after 4 boots instead of re-triggering for ever
    if (tonumber(pend.tries) or 0) >= 4 then
        if cfg.diagnostics then
            logger.info(TAG, "diag: genre rewrite checkpoint dropped after", pend.tries, "boot tries (crash-loop guard)")
        end
        O._genrePendingClear(pend.source)
        return false
    end
    pcall(function()
        O.kept:saveSetting(O._GENRE_PENDING_KEY,
            { source = pend.source, at = pend.at, tries = (tonumber(pend.tries) or 0) + 1 })
        if O.kept.flush then O.kept:flush() end
    end)
    O._genre_resume_tries = O._genre_resume_tries + 1
    if cfg.diagnostics then
        logger.info(TAG, "diag: genre rewrite resuming kept pick", pend.source,
            "(try", O._genre_resume_tries, ")")
    end
    if O.Genres then O.Genres.updating = { source = pend.source, gen = nil, at = os.time() } end
    local _n, _w, handle = O.rewriteLoadedLists(function(ok, why, gen)
        if O.Genres and O.Genres.updating and O.Genres.updating.gen == gen then
            O.Genres.updating = nil
        end
        O._genre_rewrite_handle = nil
        if cfg.diagnostics then
            logger.info(TAG, "diag: genre rewrite resume", ok and "done" or tostring(why))
        end
        if not ok and why == "no saved list" and O._genre_resume_tries < 4 then
            UIManager:scheduleIn(30, function() pcall(O.resumeGenreRewrite) end)
        end
    end)
    if handle then
        O._genre_rewrite_handle = handle
        if O.Genres and O.Genres.updating then O.Genres.updating.gen = handle.gen end
    end
    return true
end

-- test 44 (TK's log Dec 19: building a library's shelves from the saved list ran the Kobo out
-- of memory, and since the shelves were still empty it tried again at every start: a loop).
-- A build from what's saved: not with less than BUILD_MIN_FREE_KB free; a mark saved before
-- it starts and cleared when it ends, so a build KOReader died in is never tried again from
-- that same saved list (Delete All or a new save gives a new one).
-- test 47 (TK's log Dec 20, 7:16 AM: Books + Bulk Books skipped three times at 111-114 MB):
-- the lists are written a piece at a time since test 46 (~30-40 MB), so 60 MB is enough
local BUILD_MIN_FREE_KB = 60 * 1024
local RUN_KEY, FAILED_KEY = "orbitshelf_build_running", "orbitshelf_build_failed"
local build_checked = false
local function buildAllowed(src_dir, what)
    if not build_checked then
        build_checked = true
        -- test 48: builds that ran out of memory the old way may be tried again, once
        if not O.kept:readSetting("orbitshelf_build_steps") then
            O.kept:saveSetting("orbitshelf_build_steps", true)
            O.kept:delSetting(FAILED_KEY)
            O.kept:delSetting(RUN_KEY)
        end
        local was = O.kept:readSetting(RUN_KEY)
        if type(was) == "table" and type(was.dir) == "string" then
            local failed = O.kept:readSetting(FAILED_KEY)
            failed = type(failed) == "table" and failed or {}
            failed[was.dir] = os.time()
            O.kept:saveSetting(FAILED_KEY, failed)
            O.kept:delSetting(RUN_KEY)
            logger.info(TAG, "diag: last start ended during '" .. tostring(was.what) .. "' (KOReader closed): not tried again from that saved list")
        end
    end
    local failed = O.kept:readSetting(FAILED_KEY)
    if type(failed) == "table" and failed[src_dir] then
        if cfg.diagnostics then logger.info(TAG, "diag: " .. what .. " skipped: the last try from this saved list didn't finish") end
        return false, "failed"
    end
    local free = O.Genres and O.Genres.memFreeKB and O.Genres.memFreeKB()
    if free and free < BUILD_MIN_FREE_KB then
        if cfg.diagnostics then logger.info(TAG, string.format("diag: %s skipped: only %.0f MB free (needs %.0f)", what, free / 1024, BUILD_MIN_FREE_KB / 1024)) end
        return false, "memory"
    end
    return true
end
local function buildStart(src_dir, what) O.kept:saveSetting(RUN_KEY, { dir = src_dir, what = what, t = os.time() }) end
local function buildEnd() O.kept:delSetting(RUN_KEY) end
O.buildAllowed = buildAllowed

-- test60: a build scope is a list of library numbers, or "all"
-- (every named library, tagged "all" so libraries added later are
-- picked up by the next save/refresh, not claimed by this list)
function O._buildScope(libs)
    if libs == "all" then
        local _set, ids = O._scopeNamed()
        return #ids > 0 and ids or nil, "all"
    end
    local parsed = O._scopeParse(libs)
    if not parsed or parsed.none then return nil end
    if parsed.all then return O._buildScope("all") end
    return parsed.ids, parsed.sig
end
function O._buildStill(tag)
    local mode, list = O.libraryChoice()
    if tag == "all" then return mode == "all" end
    return mode == "custom" and type(list) == "table" and table.concat(list, ",") == tag
end
function O.buildCombination(libs)
    if combining then return end
    -- test 45: never alongside the saved list being put in place
    if O._shelves_writing or O._splitting then return end
    local ids, tag = O._buildScope(libs)
    if not ids then return end
    -- test60: no blanket big-list refusal. A covering saved list is
    -- used as it is (virtual); a wrong-scope big list does not block
    -- building the picked scope from what is saved.
    if O.coveringList(tag) then return end
    local st = listsStore()
    if not st then return end
    local parts, rparts, have = {}, {}, 0
    for _i, lib in ipairs(ids) do
        local pdir = parkedDir(st, tostring(lib), false)
        local from = parkName(pdir, "sort=title")
        local okO, f = pcall(st.LS.open, st.LS, from)
        local v = okO and f and f:readSetting("data")
        -- test60: a set-aside part must really be that library alone
        -- (proof decides a mis-tagged part), never a wider/narrower list
        if isBig(v) and O.scopeMatches(v, lib)
                and O.lfs.attributes(v.dir, "mode") == "directory" then
            parts[#parts + 1] = v
            local rv = rEntryOf(v, parkName(pdir, PAIR_OF["sort=title"]))
            if rv and rparts then rparts[#rparts + 1] = rv else rparts = nil end
            have = have + (tonumber(v.total) or entryCount(v))
        else
            -- test 43: a library without its own list: taken from a saved list that has it
            -- (the several-libraries Offline Library list, or a set-aside combination); only
            -- when there's none is it fetched, as before
            if cfg.diagnostics then logger.info(TAG, "diag: combination: library " .. tostring(lib) .. " has no list of its own; from a saved list that has it") end
            return O.buildSubset(libs)
        end
    end
    -- test60: one library too, when no covering list is loaded (its
    -- set-aside list is put in place; unpark normally did this already)
    -- test 44: not with too little memory, never again after KOReader died doing it
    local mark = {}
    for _i, v in ipairs(parts) do mark[#mark + 1] = v.dir end
    mark = table.concat(mark, "|")
    local names = {}
    for _i, lib in ipairs(ids) do names[#names + 1] = (O.Libs.names()[tonumber(lib)] or tostring(lib)) end
    local label = tag == "all" and _("All Libraries") or table.concat(names, " + ")
    local allowed, no_why = buildAllowed(mark, "combination " .. tag)
    if not allowed then buildFailNote(label, no_why) return end -- test 47: say so
    buildStart(mark, "combination " .. tag)
    combining = true
    local msg
    -- test61 (Bear CRITICAL, Building modal trap): shown only when this
    -- merge actually starts (on_start), not while queued behind another
    local function showBuilding()
    pcall(function()
        msg = require("ui/widget/infomessage"):new{ text = T(_("Building %1… please wait"), label)
            .. "\n\n" .. T(_("%1 books from what's saved on the Kobo. Nothing is downloaded."), have) }
        -- test 45 (TK, Dec 19: "nothing closes, wait for it to finish"): no tap, double tap,
        -- swipe or key closes it; it goes when the build ends
        msg.dismissable = false
        msg.onTapClose = function() return true end
        msg.onAnyKeyPressed = function() return true end
        msg.onClose = function() return true end
        UIManager:show(msg)
    end)
    end
    local t0 = O.perfNow and O.perfNow()
    local sig_libs = tag
    mergeLists("combine", parts, rparts, { groups = groupsBuilder, tag = "sort=title", cover = O.coverPathForList, on_start = showBuilding }, function(info, why)
        combining = false
        buildEnd()
        if msg then UIManager:close(msg, "ui") msg = nil end
        local still = O._buildStill(sig_libs)
        local used = false
        local old_title = page_cache["sort=title"]
        if still and info and not O.scopeCovers(old_title, sig_libs) then
            info.t = os.time()
            -- test62: whole only on accounted proof (each part
            -- proven exact, expected-known, sizes add up exactly)
            local accounted = 0
            for _i, v in ipairs(parts) do accounted = accounted + (tonumber(v.total) or 0) end
            local put = putBig("sort=title", info, { lv = 2, full_t = 0, libs = sig_libs,
                shrink_whole = O._wholeFromSource(parts, sig_libs, accounted, info.total) or nil })
            used = isBig(put) and put.dir == info.dir
            if used then savePageCache() end
            local bs = getBookshelf()
            if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
        end
        if not used then dropMade({ info = info }) end
        if still and not info and why ~= "stopped" then buildFailNote(label, why) end
        if not still then buildForNow() end
        if cfg.diagnostics then
            logger.info(TAG, string.format("diag: combination %s: %s in %d ms (no download)", sig_libs,
                info and (tostring(info.total) .. " books") or "not made", t0 and math.floor(O.perfNow() - t0) or -1))
        end
    end)
end
-- test 43 (TK's log Dec 19, 8:33 AM): the shelves for these libraries made from a saved list that
-- has all of them (the Offline Library's several-libraries list first, then a set-aside list of
-- a combination that includes them), keeping only their books (each book's library is known
-- from Offline Library's books.txt). In a helper, with "Building <names>…"; nothing downloaded.
function O.buildSubset(libs)
    if combining then return end
    if O._shelves_writing or O._splitting then return end -- test 45: one build at a time
    local ids, tag = O._buildScope(libs)
    if not ids then return end
    -- test60: a wrong-scope big list does not block the build; a
    -- covering one makes it unnecessary
    if O.coveringList(tag) then return end
    local st = listsStore()
    if not st then return end
    local want, wanted = {}, {}
    for _i, l in ipairs(ids) do want[tonumber(l)] = true wanted[#wanted + 1] = tostring(l) end
    local function covers(tag)
        local has = {}
        for id in tostring(tag or ""):gmatch("%d+") do has[id] = true end
        for _i, l in ipairs(wanted) do if not has[l] then return false end end
        return true
    end
    local src, src_name, src_r
    local e = page_cache[OFF_KEY]
    if isBig(e) and O.scopeCovers(e, tag) and O.lfs.attributes(e.dir, "mode") == "directory" then src, src_name = e, "the Offline Library list" end
    if not src then
        local base = parkedBase(st)
        pcall(function()
            for d in O.lfs.dir(base) do
                if not src and d ~= "." and d ~= ".." and d:find("-", 1, true) and covers(d) then
                    local okO, f = pcall(st.LS.open, st.LS, parkName(base .. "/" .. d, "sort=title"))
                    local v = okO and f and f:readSetting("data")
                    if isBig(v) and O.scopeCovers(v, tag) and O.lfs.attributes(v.dir, "mode") == "directory" then
                        src, src_name = v, "the set-aside list " .. d
                        -- (test 48: its newest-first order too; Recent was missing after this)
                        src_r = parkName(base .. "/" .. d, PAIR_OF["sort=title"])
                    end
                end
            end
        end)
    end
    -- test 48: a list of every library saved as one (2.2.17, or an All Libraries save before the
    -- libraries' names were known): theirs are picked out of it by which library each book is in
    local from_all = false
    if not src then
        local d = parkedDir(st, "all", false)
        local okO, f = pcall(st.LS.open, st.LS, parkName(d, "sort=title"))
        local v = okO and f and O.lfs.attributes(d, "mode") == "directory" and f:readSetting("data")
        if isBig(v) and O.scopeCovers(v, tag) and O.lfs.attributes(v.dir, "mode") == "directory" then
            src, src_name, from_all = v, "the list of all libraries", true
            src_r = parkName(d, PAIR_OF["sort=title"])
        end
    end
    if not src then
        if cfg.diagnostics then logger.info(TAG, "diag: libraries " .. table.concat(wanted, ",") .. ": no saved list has them; fetched instead (needs Wi-Fi)") end
        return
    end
    -- test 44: not with too little memory, never again from a list KOReader died building from
    local names = {}
    for _i, lib in ipairs(ids) do names[#names + 1] = (O.Libs.names()[tonumber(lib)] or tostring(lib)) end
    local label = tag == "all" and _("All Libraries") or table.concat(names, " + ")
    local allowed, no_why = buildAllowed(src.dir, "libraries " .. tag .. " from " .. src_name)
    if not allowed then buildFailNote(label, no_why) return end
    buildStart(src.dir, "libraries " .. tag .. " from " .. src_name)
    combining = true
    local msg
    local function showBuilding()
    pcall(function()
        msg = require("ui/widget/infomessage"):new{ text = T(_("Building %1… please wait"), label)
            .. "\n\n" .. _("From what's saved on the Kobo. Nothing is downloaded.") }
        -- test 45 (TK, Dec 19: "nothing closes, wait for it to finish"): no tap, double tap,
        -- swipe or key closes it; it goes when the build ends
        msg.dismissable = false
        msg.onTapClose = function() return true end
        msg.onAnyKeyPressed = function() return true end
        msg.onClose = function() return true end
        UIManager:show(msg)
    end)
    end
    local t0 = O.perfNow and O.perfNow()
    local sig_libs = tag
    local Libs = O.Libs
    local rsrc = rEntryOf(src, src_r)
    mergeLists("subset", { src }, rsrc and { rsrc } or nil, { groups = groupsBuilder, tag = "sort=title", cover = O.coverPathForList,
        on_start = showBuilding,
        only = function(id) local lib = Libs.of(id) return lib ~= nil and want[lib] == true end }, function(info, why)
        combining = false
        buildEnd()
        if msg then UIManager:close(msg, "ui") msg = nil end
        local still = O._buildStill(sig_libs)
        local used = false
        local old_title = page_cache["sort=title"]
        if still and info and not O.scopeCovers(old_title, sig_libs) then
            info.t = os.time()
            -- test62: whole only on accounted proof: count the
            -- source books in the wanted libraries and require
            -- the built list to hold exactly that many
            local accounted = 0
            if type(src.ids) == "string" then
                for id in src.ids:gmatch("%d+") do
                    local lib = Libs.of(id)
                    if lib ~= nil and want[lib] == true then
                        accounted = accounted + 1
                    end
                end
            end
            local put = putBig("sort=title", info, { lv = 2, full_t = 0, libs = sig_libs,
                shrink_whole = O._wholeFromSource({ src }, sig_libs, accounted, info.total) or nil })
            used = isBig(put) and put.dir == info.dir
            if used then savePageCache() end
            local bs = getBookshelf()
            if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
        end
        if not used then dropMade({ info = info }) end
        -- test 47 (outside audits): this one said nothing when it failed
        if still and not info and why ~= "stopped" and not (from_all and why == "empty") then buildFailNote(label, why) end
        if not still then buildForNow() end
        if cfg.diagnostics then
            logger.info(TAG, string.format("diag: libraries %s made from %s: %s in %d ms (no download)", sig_libs, src_name,
                info and (tostring(info.total) .. " books") or "not made", t0 and math.floor(O.perfNow() - t0) or -1))
        end
    end)
end
-- test 43 (TK, Dec 19: "shouldnt it download as separate and combine, so when i choose solo it
-- will act like its downloaded since it is?"): a save of several libraries also gives each
-- library its own shelf lists (its books from the saved list), set aside ready, so picking one
-- library alone is instant with Wi-Fi off. The combined list is kept too (TK: keep it). One
-- library at a time, in a helper; nothing downloaded. Also run once for a save made before this.

-- test 44: a library's own lists (made in a helper: info), set aside under its number
function O.parkOwnLists(lib, info, from)
    local st = listsStore()
    if not (st and type(info) == "table") then return false end
    -- test59 HIGH10: verify-then-mark -- callers only mark the split done
    -- when every parked list reads back as written
    local vok, vwhy = Store.verifyInfo(info)
    if not vok then
        if cfg.diagnostics then
            logger.info(TAG, "diag: library", lib, "own list not parked: unverified generation (", tostring(vwhy), ")")
        end
        return false
    end
    info.t = info.t or os.time()
    local te, tr = Store.entries(info, { lv = 2 })
    local dir = parkedDir(st, tostring(lib), true)
    local ok = writeList(st, "sort=title", te, parkName(dir, "sort=title"))
        and Store._lg.verifyListFile(st, "sort=title", te, parkName(dir, "sort=title"))
    if ok and tr then
        ok = writeList(st, PAIR_OF["sort=title"], tr, parkName(dir, PAIR_OF["sort=title"]))
            and Store._lg.verifyListFile(st, PAIR_OF["sort=title"], tr, parkName(dir, PAIR_OF["sort=title"]))
    end
    if cfg.diagnostics then
        logger.info(TAG, "diag: library", lib, ok and "list written and verified:" or "list park FAILED:",
            info.total, "books (set aside, from " .. tostring(from) .. ")")
    end
    if ok then Store._lg.protected_dirs[info.dir] = os.time() end
    return ok and true or false
end

local splitting = false
-- test 45 (TK's log Dec 19: the split ran again at every start, 40 s once): a saved list is
-- split once; done is remembered by its folder (a new save has a new folder)
local SPLIT_KEY = "orbitshelf_split_done"
function O.markSplit(dir)
    if type(dir) == "string" then O.kept:saveSetting(SPLIT_KEY, dir) end
end
function O.splitSaved(why)
    if splitting then return end
    local e = page_cache[OFF_KEY]
    if isBig(e) and O.scopeCovers then pcall(O.scopeCovers, e, e.libs or (O.listFilterNow and O.listFilterNow())) end
    if not (isBig(e) and type(e.libs) == "string" and e.libs:find(",", 1, true)) then return end
    if O.kept:readSetting(SPLIT_KEY) == e.dir then return end
    if O.lfs.attributes(e.dir, "mode") ~= "directory" then return end
    local st = listsStore()
    if not st then return end
    local todo = {}
    for id in e.libs:gmatch("%d+") do
        local f = parkName(parkedDir(st, id, false), "sort=title")
        local okO, ls = pcall(st.LS.open, st.LS, f)
        local v = okO and ls and O.lfs.attributes(f, "mode") == "file" and ls:readSetting("data")
        if not (isBig(v) and O.lfs.attributes(v.dir, "mode") == "directory") then
            todo[#todo + 1] = tonumber(id)
        end
    end
    if #todo == 0 then O.markSplit(e.dir) return end
    if combining or O._shelves_writing then return end -- test 45: one build at a time
    if not buildAllowed(e.dir, "each library's lists from the saved list") then return end
    splitting = true
    O._splitting = true
    local Libs = O.Libs
    local t0 = O.perfNow and O.perfNow()
    local split_failed = false
    local function one(k)
        local lib = todo[k]
        if not lib then
            splitting = false
            O._splitting = nil
            buildEnd()
            if not split_failed then O.markSplit(e.dir) end -- HIGH10: only when every library verified
            if cfg.diagnostics then logger.info(TAG, string.format("diag: saved list split into each library's own lists (%s) in %d ms (%s)", e.libs, t0 and math.floor(O.perfNow() - t0) or -1, tostring(why))) end
            UIManager:scheduleIn(5, function() pcall(O.pruneLists) end)
            return
        end
        if k > 1 and not buildAllowed(e.dir, "library " .. lib .. "'s list from the saved list") then
            splitting = false
            O._splitting = nil
            buildEnd()
            return
        end
        buildStart(e.dir, "library " .. lib .. "'s list from the saved list")
        local re = rEntryOf(e)
        mergeLists("split", { e }, re and { re } or nil, { groups = groupsBuilder, tag = "sort=title", cover = O.coverPathForList,
            only = function(id) return Libs.of(id) == lib end }, function(info, why2)
            if info then
                info.t = e.t or os.time()
                if not O.parkOwnLists(lib, info, "the saved list") then split_failed = true end
            else
                if why2 ~= "empty" then split_failed = true end
                if cfg.diagnostics then
                    logger.info(TAG, "diag: library", lib, "own lists not made:", why2 == "empty" and "none of its books in the saved list" or tostring(why2 or "helper ended"))
                end
            end
            if why2 == "stopped" then
                splitting = false
                O._splitting = nil
                buildEnd()
                return
            end
            UIManager:nextTick(function() one(k + 1) end)
        end)
    end
    one(1)
end
O.OFF_KEY = OFF_KEY
-- test 40 (Board 75): the several-libraries saved list goes with Remove (the shelves' own lists
-- stay, so the shelves still show with Wi-Fi off; its folder goes at the next tidy if nothing
-- else uses it)
-- test 41: set-aside lists of a library combination that includes one of these libraries
function O.dropParkedWith(libs)
    local st = listsStore()
    if not st then return 0 end
    local gone_ids = {}
    for _i, l in ipairs(libs or {}) do gone_ids[tostring(l)] = true end
    local base = parkedBase(st)
    if O.lfs.attributes(base, "mode") ~= "directory" then return 0 end
    local doomed = {}
    for d in O.lfs.dir(base) do
        if d ~= "." and d ~= ".." and O.lfs.attributes(base .. "/" .. d, "mode") == "directory" then
            local parts, hit = 0, false
            for id in d:gmatch("[^%-]+") do
                parts = parts + 1
                if gone_ids[id] then hit = true end
            end
            -- test 42 (Board 117, TK's zip Dec 19: lists/parked/4 and its 19 MB views folder
            -- stayed after Bulk Books was removed): the library's own set-aside lists go too
            -- test 45: and a set-aside All Libraries list (it has that library's books)
            if hit or d == "all" then doomed[#doomed + 1] = base .. "/" .. d end
        end
    end
    local function wipe(d, depth)
        for name in O.lfs.dir(d) do
            if name ~= "." and name ~= ".." then
                local p = d .. "/" .. name
                if O.lfs.attributes(p, "mode") == "directory" then
                    if depth < 4 then wipe(p, depth + 1) end
                else
                    os.remove(p)
                end
            end
        end
        O.lfs.rmdir(d)
    end
    for _i, d in ipairs(doomed) do pcall(wipe, d, 0) end
    -- test 43 (TK, Dec 19): the combined shelves in use go too when one of their libraries is
    -- removed (they'd show books that are no longer saved)
    local cur = O.kept:readSetting(FILTER_KEY)
    -- test 45 (TK's log Dec 19, 2:36 PM: Books removed, then Books' list was made again from the
    -- two-library save that was left, and both showed 14,934 books from it): a saved list of
    -- several libraries that has a removed one goes as well
    local off = page_cache[OFF_KEY]
    if type(off) == "table" and type(off.libs) == "string" then
        local hit = false
        for id in off.libs:gmatch("%d+") do if gone_ids[id] then hit = true end end
        if hit then
            page_cache[OFF_KEY] = nil
            lists_dirty = true
            savePageCache()
            if cfg.diagnostics then logger.info(TAG, "diag: remove: the saved list of libraries " .. off.libs .. " dropped") end
        end
    end
    if type(cur) == "string" and (cur:find(",", 1, true) or cur == "all") then
        local hit = cur == "all"
        for id in cur:gmatch("%d+") do if gone_ids[id] then hit = true end end
        if hit then
            for k in pairs(page_cache) do if libraryScoped(k) then page_cache[k] = nil end end
            lists_dirty = true
            savePageCache()
            if cfg.diagnostics then logger.info(TAG, "diag: remove: the combined shelves in use (" .. cur .. ") dropped") end
        end
    end
    if cfg.diagnostics and #doomed > 0 then logger.info(TAG, "diag: remove: " .. #doomed .. " set-aside list folder(s) dropped") end
    return #doomed
end
function O.forgetOffList()
    if page_cache[OFF_KEY] == nil then return false end
    page_cache[OFF_KEY] = nil
    if O.manifestClear then pcall(O.manifestClear, OFF_KEY) end
    savePageCache()
    UIManager:scheduleIn(3, function() pcall(O.pruneLists) end)
    return true
end

-- test 39: several libraries saved offline: the saved list (by title) is the shelves' list
-- too. A save from test 39 on puts it in place when it's written (Genres); an older one gets
-- its newest-first order once, in a helper (shown by title meanwhile).
-- done(ok): called when it's in place (or there's nothing to do). Returns the view and
-- total to show now, or nil when it doesn't apply.
local shelves_writing = false
function O.shelvesFromSaved(key, done)
    local mode, list = O.libraryChoice()
    local function no() if done then done(false) end return nil end
    if mode ~= "custom" or type(list) ~= "table" or #list < 2 then return no() end
    local e = page_cache[OFF_KEY]
    local Gn = O.Genres
    if not (isBig(e) and Gn and Gn.libsSig
            and (e.libs == Gn.libsSig(list) or O.scopeMatches(e, list))) then return no() end
    if not isWifiOn() and O.tempExpired(e) then return no() end
    local t = page_cache["sort=title"]
    if isBig(t) and t.dir == e.dir and isBig(page_cache["sort=recently_added"]) then
        if done then done(true) end
        return nil
    end
    -- test 45: one build at a time (a combination or a split already running: the saved list is
    -- shown as it is meanwhile, and this is asked again shortly)
    if not shelves_writing and not combining and not O._splitting then
        shelves_writing = true
        O._shelves_writing = true
        local t0 = os.time()
        -- test 48: in steps; the parts' newest-first order isn't there, so a light pass makes it
        O.withRecent("shelves", e, function(info)
            shelves_writing = false
            O._shelves_writing = nil
            if info and page_cache[OFF_KEY] == e then
                info.t = e.t
                local old_title = page_cache["sort=title"]
                -- test62: whole only on accounted proof (the built
                -- list holds exactly the saved list's books, and
                -- that list is proven and expected-accounted)
                local ne = putBig("sort=title", info, { lv = e.lv,
                    libs = table.concat(list, ","), full_t = e.full_t,
                    shrink_whole = O._wholeFromSource({ e },
                        table.concat(list, ","), tonumber(e.total), info.total) or nil })
                if not (isBig(ne) and ne.dir == info.dir) then
                    -- test61: refused; the offline pointer must not move
                    -- to the old title list
                    if cfg.diagnostics then logger.info(TAG, "diag: shelves from saved list refused; pointers kept") end
                    if done then done(false) end
                    return
                end
                page_cache[OFF_KEY] = ne -- one list on disk for both
                savePageCache()
                UIManager:scheduleIn(5, function() pcall(O.pruneLists) end)
                if cfg.diagnostics then
                    logger.info(TAG, "diag: shelves for libraries", e.libs, "made from the saved list:", info.total,
                        "books in", os.time() - t0, "s (no download)")
                end
                local bs = getBookshelf()
                if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
                if done then done(true) end
            else
                if info then dropMade({ info = info }) end
                if done then done(false) end
            end
        end)
    elseif done then
        UIManager:scheduleIn(5, function() O.shelvesFromSaved(key, done) end)
    end
    return Store.view(e), e.total
end

local function rawFetchBoPage(api_params, force)
    local client, err = boApiClient()
    if not client then return {}, nil, err end
    checkListsFilter()

    local key_parts = {}
    for k, v in pairs(api_params or {}) do
        key_parts[#key_parts + 1] = tostring(k) .. "=" .. tostring(v)
    end
    table.sort(key_parts)
    local key = table.concat(key_parts, "&")
    local now = os.time()
    local entry = page_cache[key]
    local wifi = isWifiOn()
    -- test60 scope + cache: whole-library asks stand for the picked
    -- scope; offline available+covering serves at any age with no TTL
    -- refresh on a shelf ask, otherwise temp freshness is clamped to
    -- LIST_TTL and expires at serve time with Wi-Fi off
    local whole_key = key == "sort=title" or key == "sort=recently_added"
    local scope = whole_key and filterNow() or nil
    local offline_avail = whole_key and O.offlineAvailable(scope) or nil
    local temp_ttl = O.tempTTL()
    local function entryOk(e)
        if type(e) ~= "table" or entryCount(e) <= 0 then return false end
        if whole_key and not O.scopeCovers(e, scope) then return false end
        if not wifi and O.tempExpired(e) then return false end
        return true
    end
    -- test59: Wi-Fi off, no covering saved list, but details on disk:
    -- rebuild the list index in the background instead of empty shelves
    if not wifi and cfg.offline_library and whole_key
            and not O.coveringList(scope)
            and os.time() - (Store._lg.recover_asked_at or 0) > 300 then
        Store._lg.recover_asked_at = os.time()
        UIManager:scheduleIn(1, function()
            if O.recoverSavedList then pcall(O.recoverSavedList, "wifi off, no saved list") end
        end)
    end
    -- test51 virtual switch, test60 gated: only a saved list that
    -- covers the picked scope is served virtually; a wrong-scope list
    -- falls through to park/unpark/build (checkListsFilter) and fetch
    if cfg.offline_library and whole_key then
        local off = O.coveringList(scope)
        if isBig(off) and entryOk(off) then
            local age = now - math.max(off.t or 0, full_kept["sort=title"] or 0)
            -- refresh only on force/Sync/manual, or temp TTL when no
            -- offline library is available; never TTL on a shelf ask
            -- while offline available+covering, at any age
            if wifi and (force or (not offline_avail and age >= temp_ttl)) then
                if not (O.inFlight(refreshing, "sort=title", 900)
                        or O.inFlight(refreshing, "sort=recently_added", 900)) then
                    refreshInBackground("sort=title", { sort = "title" }, client)
                end
            end
            BoCovers.fetch()
            if key == "sort=recently_added" then local r = rEntryOf(off); if r then return Store.view(r), r.total end end
            return Store.view(off), off.total
        end
        -- a complete small covering list serves too (a wrong-scope big
        -- title entry must not hide it); Recently Added is derived
        if type(off) == "table" and type(off.items) == "table" and entryOk(off) then
            local list = sortLibrary(off.items, key)
            if list then
                local age = now - math.max(off.t or 0, full_kept["sort=title"] or 0)
                if wifi and (force or (not offline_avail and age >= temp_ttl))
                        and not (O.inFlight(refreshing, "sort=title", 900)
                            or O.inFlight(refreshing, "sort=recently_added", 900)) then
                    refreshInBackground("sort=title", { sort = "title" }, client)
                end
                BoCovers.fetch()
                return refreshCoverPaths(list), off.total
            end
        end
    end

    -- 2.2.18 test 29: a list on disk is shown from there (at any age with Wi-Fi off), and
    -- fetched again in the background when it's old or a refresh was asked for
    if isBig(entry) and entryOk(entry) then
        local age = now - math.max(entry.t or 0, full_kept[key] or 0)
        if wifi and (force or (not offline_avail and age >= temp_ttl)) then
            local pk = PAIR[key]
            if not (O.inFlight(refreshing, key, 900) or (pk and O.inFlight(refreshing, pk, 900))) then
                refreshInBackground(key, api_params, client)
            end
        end
        BoCovers.fetch()
        return Store.view(entry), entry.total
    end

    -- test 39 (TK's log Dec 17, 8:23 PM: Library 2,4 saved offline, and its shelves fetched 150
    -- pages again): several libraries saved offline: that saved list is the shelves' list
    if (key == "sort=title" or key == "sort=recently_added") and O.shelvesFromSaved then
        local okS, v, tot = pcall(O.shelvesFromSaved, key)
        if okS and v then
            BoCovers.fetch()
            return v, tot
        end
    end

    -- 2.2.12 (TK, WTS 114): the whole library newest first is the same list as by title, in
    -- another order: sorted here from the other saved list (while it's fresh) instead of
    -- fetched again (TK's log: both pulled within minutes, ~0.4 s and twice the memory)
    -- 2.2.14 (TK's log: Recent came first, then by title was fetched anyway): either way round
    local other_key = PAIR[key]
    local by_title = other_key and page_cache[other_key]
    if other_key and not force and type(by_title) == "table" and type(by_title.items) == "table"
            and #by_title.items > 0 and #by_title.items >= (tonumber(by_title.total) or 0)
            and entryOk(by_title) then
        local age = now - math.max(by_title.t or 0, full_kept["sort=title"] or 0)
        -- test 29 (TK's log Dec 13, 6:19 AM: Recent empty after a night asleep with Wi-Fi
        -- off, Authors / Series / Genres fine): with Wi-Fi off the saved list is used at any
        -- age, the same as every other saved list (it was only while under 4 hours old, and
        -- Recent has no list of its own to fall back to)
        if offline_avail or not wifi or age < temp_ttl then
            local list = sortLibrary(by_title.items, key)
            if list then
                if O.cfg and O.cfg.diagnostics then
                    logger.info(TAG, "diag:", key, "sorted from the saved library list:", #list, "books, no fetch")
                end
                BoCovers.fetch()
                return refreshCoverPaths(list), by_title.total or #list
            end
        end
    end

    if not force and type(entry) == "table" and type(entry.items) == "table" and entryOk(entry) then
        local age = now - math.max(entry.t or 0, full_kept[key] or 0)
        if offline_avail
                or (not wifi and age < LIST_TTL)
                or (wifi and age < temp_ttl) then
            local items = refreshCoverPaths(entry.items)
            BoCovers.fetch()
            return items, entry.total
        end
    end

    -- Wi-Fi off at any age only with saved offline details behind it;
    -- temp cache (no details) expired above at LIST_TTL
    if not wifi and type(entry) == "table" and type(entry.items) == "table" and entryOk(entry) then
        return refreshCoverPaths(entry.items), entry.total
    end

    -- old but usable: show it now, refresh it in the background
    local usable = not force and type(entry) == "table" and type(entry.items) == "table" and #entry.items > 0
        and (not whole_key or O.scopeCovers(entry, scope))
    -- 2.2.18: the other order is on its way: it fills this one too (no second fetch)
    local other_coming = other_key and O.inFlight(refreshing, other_key, 900)
    -- test 20: no list yet, but its first page was shown and the rest is on its way
    -- test59: the partial first page lives in its own namespace
    -- (first_pages, { items, total }) and never writes the saved slot; the
    -- shelf total is the server/saved total, never the 100 shown
    -- (test58: Recent collapsed 14,975 -> 100).
    local fp = not force and wifi and first_pages[key]
    if fp and (other_coming or O.inFlight(refreshing, key, 900)) then
        local fp_items = type(fp) == "table" and fp.items or fp
        local saved_total = entryOk(entry) and entryCount(entry) or 0
        local covering = whole_key and O.coveringList(scope) or nil
        if saved_total == 0 and isBig(covering) then saved_total = covering.total end
        if saved_total == 0 and type(by_title) == "table" and entryOk(by_title) then saved_total = entryCount(by_title) end
        BoCovers.fetch()
        return refreshCoverPaths(fp_items), math.max(saved_total, tonumber(fp.total) or #fp_items)
    end
    if usable and wifi and (other_coming or O.inFlight(refreshing, key, 900)
            or refreshInBackground(key, api_params, client)) then
        local items = refreshCoverPaths(entry.items)
        BoCovers.fetch()
        return items, entry.total
    end

    local books, seen, page_size = {}, {}, 100
    local total, sum = nil, 0
    local failed, cut = false, false
    -- test 20: the server takes one library at a time: every picked one in turn (test 39
    -- asked for the first only, and could save its books as the whole list)
    local mode_n, list_n = O.libraryChoice()
    local libs = mode_n == "custom" and type(list_n) == "table" and #list_n > 1
        and not (api_params and api_params.libraryId) and list_n or nil
    for li = 1, libs and #libs or 1 do
        local page, lib_total = 1, nil
        for i = 1, 20 do
            local q = {}
            for k, v in pairs(api_params or {}) do q[k] = v end
            q.page, q.size = page, page_size
            local qq = O.libQuery(q)
            if libs then qq.libraryId = libs[li] end
            local ok_body, body = pcall(function() return client:catalogBooks(qq) end)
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
            lib_total = tonumber(body.total) or tonumber(body.totalCount) or lib_total
            -- test 17 (TK: "opening bookshelf in bulk book takes a while", 5.4 s for 20 pages
            -- before the first 8 showed): a library with no list yet shows its first page now;
            -- the whole list comes in the background and the shelf redraws when it lands
            if page == 1 and (not force or (lib_total and lib_total > BIG_LIST)) and wifi and lib_total
                    and lib_total > page_size and #items >= page_size
                    and (O.inFlight(refreshing, key, 900) or (other_key and O.inFlight(refreshing, other_key, 900))
                        or refreshInBackground(key, api_params, client)) then
                if O.cfg and O.cfg.diagnostics then
                    logger.info(TAG, string.format(
                        "diag: %s partial first page shown (%d of %d, refreshing; saved total %d kept, saved slot untouched)",
                        key ~= "" and key or "(all)", #books, lib_total, entryCount(entry)))
                end
                first_pages[key] = { items = books, total = lib_total, at = os.time() }
                BoCovers.fetch()
                return books, lib_total
            end
            if lib_total and page * page_size >= lib_total then break end
            if #items < page_size then break end
            if i == 20 then cut = true end
            page = page + 1
        end
        if O.cfg and O.cfg.diagnostics and libs then
            logger.info(TAG, "diag: foreground fetch, library", tostring(libs[li]), "total", tostring(lib_total),
                "books so far", #books)
        end
        sum = sum + (lib_total or 0)
        total = lib_total
        if failed then break end
    end
    if libs then total = sum > 0 and sum or nil end

    if failed then
        -- test 36 (TK's log, Dec 17: BookOrbit couldn't be reached with Wi-Fi on and the shelf
        -- was just empty): a short note, at most once every 5 minutes
        if wifi and #books == 0 and os.time() - (O.unreachable_noted or 0) >= 300 then
            O.unreachable_noted = os.time()
            local saved = type(entry) == "table" and type(entry.items) == "table" and #entry.items > 0
            pcall(function()
                O.Genres.note(saved and _("Can't reach BookOrbit: showing saved books")
                    or _("Can't reach BookOrbit: check that it's running"), true)
            end)
        end
        -- never cache a failed fetch: keep the last good list, or show what came in
        if #books == 0 and type(entry) == "table" and type(entry.items) == "table" and #entry.items > 0
                and entryOk(entry) then
            return refreshCoverPaths(entry.items), entry.total, "catalog fetch failed"
        end
        return books, total or #books, "catalog fetch failed"
    end
    if #books == 0 then
        logger.info(TAG, "catalog returned no books for", key ~= "" and key or "(all)")
    end
    -- test 20: stopped at the page limit: show what came, never save a cut list over a full one
    if cut then
        logger.info(TAG, "list not saved: stopped at", #books, "of", tostring(total), "books for", key ~= "" and key or "(all)")
        BoCovers.fetch()
        return books, total or #books
    end
    -- test59: never install a partial or empty foreground fetch over a
    -- saved list (the cut/failed paths above already keep it; this is the
    -- same guard for a short "successful" reply)
    if total and #books < total then
        if cfg.diagnostics then
            logger.info(TAG, string.format(
                "diag: foreground fetch partial (%d of %d) for %s not installed; aborted-kept-saved: %d books",
                #books, total, key ~= "" and key or "(all)", entryCount(entry)))
        end
        BoCovers.fetch()
        return books, total
    end
    if #books == 0 and entryCount(entry) > 0 then
        if cfg.diagnostics then
            logger.info(TAG, "diag: foreground fetch empty for", key ~= "" and key or "(all)",
                "; aborted-kept-saved:", entryCount(entry), "books")
        end
        if entryOk(entry) and type(entry.items) == "table" then return refreshCoverPaths(entry.items), entry.total end
        if entryOk(entry) and isBig(entry) then return Store.view(entry), entry.total end
        return books, total or 0
    end
    page_cache[key] = { t = now, items = books, total = total or #books,
        libs = whole_key and (tonumber(api_params and api_params.libraryId)
            and tostring(tonumber(api_params.libraryId)) or scope) or nil }
    noteLibrary(key, books, total or #books)
    savePageCache()
    -- pull missing covers into the shared cache (Side Panel / BookOrbit folder)
    BoCovers.fetch()
    return books, total or #books
end

-- ---- Download / remove (Side Panel style) -----------------------------------------


-- 2.2.18 (TK, m76): the lists as shown. A Library of several libraries comes as every
-- library, then only its libraries' books are kept; with Offline Library on and Wi-Fi off,
-- only books with saved details or a cover on the Kobo (no plain cards). Kept per list while
-- nothing changes, so a page flip doesn't filter thousands of books again.
local filter_memo = {}
function O.clearFilterMemo() filter_memo = {} end
local function fetchBoPage(api_params, force)
    local items, total, err = rawFetchBoPage(api_params, force)
    if type(items) ~= "table" then return items, total, err end
    local mode, list = O.libraryChoice()
    local multi = mode == "custom" and #list >= 1
    local offline_only = cfg.offline_library and not isWifiOn()
    if not multi and not offline_only then return items, total, err end
    local kp = {}
    for k, v in pairs(api_params or {}) do kp[#kp + 1] = tostring(k) .. "=" .. tostring(v) end
    table.sort(kp)
    local mkey = table.concat(kp, "&")
    local rev = (O.Offline and O.Offline.rev or 0) .. ":" .. table.concat(list or {}, ",")
    local m = filter_memo[mkey]
    local view = Store.isView(items)
    local n_items = view and items:count() or #items
    if m and m.src == items and m.n == n_items and m.multi == multi and m.off == offline_only and m.rev == rev then
        return m.out, view and m.out:count() or #m.out, err
    end
    local set = {}
    for _i, v in ipairs(list or {}) do set[v] = true end
    -- not known yet which library these books are in: shown as they are while it's looked up
    if multi then
        local known = false
        for i = 1, math.min(n_items, 50) do
            local bid = view and items:idAt(i) or items[i].bookorbit_id
            if O.Libs.of(bid) then known = true break end
        end
        if not known then
            if O.Genres and O.Genres.refreshLibraryMap then pcall(O.Genres.refreshLibraryMap) end
            if not offline_only then return items, total, err end
            multi = false
        end
    end
    -- test 22 (TK: Offline Library on, only Books saved: Bulk Books empty with Wi-Fi off, but
    -- full with Offline Library off): saved details OR a cover on the Kobo. Only plain cards
    -- (nothing saved, no cover) stay hidden, so a library that isn't saved shows what it would
    -- without Offline Library. (test 29: by book number, so a list on disk isn't read for it)
    local function keepId(bid, cover)
        if multi and set[O.Libs.of(bid)] ~= true then return false end
        if offline_only then
            return O.Offline.has(bid) or cover ~= nil or BoCovers.path(bid) ~= nil
        end
        return true
    end
    local out
    if view then
        out = items:filter(function(bid) return keepId(bid) end)
    else
        out = {}
        for i = 1, #items do
            local rec = items[i]
            if keepId(rec.bookorbit_id, rec.cover_image_path) then out[#out + 1] = rec end
        end
    end
    filter_memo[mkey] = { src = items, n = n_items, multi = multi, off = offline_only, rev = rev, out = out }
    return out, view and out:count() or #out, err
end

local function rememberLocalDownload(book_id, path)
    if tonumber(book_id) then removed_ids[tonumber(book_id)] = nil end
    onDeviceIdSetChanged()
    O.rememberDownloadLink(book_id, path, "download")
    if not G_reader_settings or not book_id or not path then return end
    local mine = G_reader_settings:readSetting("simpleui_sidepanel_bo_local")
    if type(mine) ~= "table" then mine = {} end
    mine[tostring(book_id)] = path
    G_reader_settings:saveSetting("simpleui_sidepanel_bo_local", mine)
end

local function forgetLocalDownload(book_id)
    O.forgetDownloadLink(book_id)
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
            local rec = O.Lists and O.Lists.find(id) -- (test 29: lists on disk too)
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
                if opts.overwrite or lfs.attributes(dest, "mode") ~= "file" then -- test52 Re-download overwrites in place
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

-- test53: Re-download beside Remove in Manage Downloads > This Book (the
-- pill there calls this); Wi-Fi only, overwrites in place.
function O.redownloadBook(book, on_done)
    if not isWifiOn() then
        UIManager:show(require("ui/widget/infomessage"):new{ text = _("Re-download needs Wi-Fi on") })
        return false
    end
    downloadBookOrbitBook(book, on_done, { overwrite = true })
    return true
end
-- opts.confirm_only (Manage Downloads > This Book, where Re-download is its
-- own pill): Confirm / Cancel only. Everywhere else the central popup is
-- Re-download / Remove / Cancel (test52, kept).
local function removeFromDevice(book, on_done, opts)
    local path = devicePathOf(book)
    if not path then
        UIManager:show(require("ui/widget/infomessage"):new{ text = _("Not on this device") })
        return
    end
    local dialog
    local function doRemove()
        UIManager:close(dialog)
        deleteBookFiles(book, path)
        if on_done then pcall(on_done) end
        UIManager:show(require("ui/widget/infomessage"):new{ text = _("Removed from device"), timeout = 2 })
        local bs = getBookshelf()
        if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
    end
    local buttons
    if opts and (opts.confirm_only or opts.from_manage) then
        buttons = {
            {{ text = _("Confirm"), callback = doRemove }},
            {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }},
        }
    else
        buttons = {
            {{ text = _("Re-download"), enabled = isWifiOn() and true or false, callback = function()
                UIManager:close(dialog)
                O.redownloadBook(book, on_done)
            end }},
            {{ text = _("Remove"), callback = doRemove }},
            {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }},
        }
    end
    dialog = require("ui/widget/buttondialog"):new{
        title = T(_("Remove %1 from this device?\n\nIt stays in BookOrbit."), tostring(book.title or path)),
        buttons = buttons,
    }
    UIManager:show(dialog)
end

-- 1.3.24: Remove Finished Books (Tools > OrbitShelf > Downloads). BookOrbit books on
-- this Kobo that are finished (KOReader's own status, else BookOrbit's Read / Skimmed)
-- and not opened here for N days (KOReader's history; never opened counts as old).
-- Always asks first; the books stay in BookOrbit.
local function finishedOnDevice(days)
    -- (test 29: only the books on this Kobo, from every list's catalog; their records read)
    local by_id, on = {}, onDeviceByBookId(false)
    local hits = {}
    if O.Lists then
        O.Lists.lines(function(b, v, rec)
            if b.id and on[tostring(b.id)] ~= nil or (b.id and on[b.id] ~= nil) then
                if rec then by_id[b.id] = rec
                else hits[#hits + 1] = { view = v, pos = b.pos } end
            end
        end)
        local recs = O.Lists.records(hits)
        for i = 1, #recs do
            local id = tonumber(recs[i].bookorbit_id)
            if id then by_id[id] = recs[i] end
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

-- BookOrbit book id for a file on the device, or nil when it is not one of
-- theirs. test55: one file through the same batched resolver as History
-- (exact maps, then strict unique title/author; see LB.resolve above), so
-- single lookups and the History walk share rules and caches.
local function bookIdForPath(file)
    if type(file) ~= "string" or file == "" then return nil end
    local okR, resolved = pcall(LB.resolve, { file })
    if not okR then LB.batch = nil end -- never leave writes deferred
    return okR and type(resolved) == "table" and resolved[file] or nil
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
    -- test 49 (TK's log Dec 27: the button did nothing): each tap is logged, a refused page
    -- falls back to the file, and if that fails too it says so
    local function openFromMenu(rec, file, stats)
        if O.cfg.diagnostics then logger.info(TAG, "diag: bookpage: menu tap", tostring(rec and rec.bookorbit_id), tostring(file)) end
        local ok, shown = pcall(function()
            if rec and O.BookPage.show(rec) then return true end
            return O.HomeScreens and O.HomeScreens.openPage(file)
        end)
        if ok and shown then
            if stats and O.BookPage.openStats then O.BookPage.openStats("stats") end
            return
        end
        logger.warn(TAG, "Book Page didn't open:", tostring(file), "id", tostring(rec and rec.bookorbit_id), ok and "refused" or tostring(shown))
        UIManager:show(require("ui/widget/infomessage"):new{ text = _("Book Page couldn't open for this book.") })
    end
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
                        UIManager:nextTick(function() openFromMenu(nil, file) end)
                    end,
                },
                {
                    text = _("Reading Stats"),
                    sui_icon = "chart",
                    callback = function()
                        closeBookMenu()
                        UIManager:nextTick(function() openFromMenu(nil, file, true) end)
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
                    UIManager:nextTick(function() openFromMenu(rec, file) end)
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
    -- test 39 (TK, m108 A): a line X (was the Close pill)
    local xbtn = O.xButton(Screen:scaleBySize(40), function() if close then close() end end)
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
            local lx, lw = x + pad + Screen:scaleBySize(2), inner_w
            local ly = y + Screen:scaleBySize(2) + pad + head:getSize().h + Screen:scaleBySize(1)
            Sh.ramp(bb, lx, ly, lw, Screen:scaleBySize(3), SP)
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
    local saved = id and Offline.entry(id)
    local have = book and type(book.description) == "string" and book.description ~= "" and book.description
        or (id and desc_memo[tostring(id)]) or (saved and type(saved.d) == "string" and saved.d ~= "" and saved.d)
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

-- 2.2.18 test 29: the saved lists for the rest of OrbitShelf (lists in memory and lists on
-- disk alike), so nothing reads the whole library into memory to look one book up
local Lists = {}
O.Lists = Lists
Lists.isView = Store.isView
-- every list on disk once (title order; the newest-first entry shares its folder)
function Lists.views()
    local out, seen = {}, {}
    for _k, v in pairs(page_cache) do
        if isBig(v) and v.order ~= "r" and not seen[v.dir] then
            seen[v.dir] = true
            out[#out + 1] = Store.view(v)
        end
    end
    return out
end
-- a book's saved record (or nil)
function Lists.find(id)
    id = tonumber(id)
    if not id then return nil end
    for _k, v in pairs(page_cache) do
        if type(v) == "table" and type(v.items) == "table" then
            local items = v.items
            for i = 1, #items do
                local r = items[i]
                if type(r) == "table" and tonumber(r.bookorbit_id) == id then return r end
            end
        end
    end
    local vs = Lists.views()
    for i = 1, #vs do
        local r = vs[i]:find(id)
        if r then return r end
    end
    return nil
end
-- every saved book once: fn(rec) true stops. Lists on disk are read a piece at a time and
-- not kept: for a look across everything (a search with Wi-Fi off, Bulk Download's picker)
function Lists.each(fn)
    local seen, stop = {}, false
    for _k, v in pairs(page_cache) do
        if type(v) == "table" and type(v.items) == "table" then
            local items = v.items
            for i = 1, #items do
                local r = items[i]
                local id = type(r) == "table" and tonumber(r.bookorbit_id)
                if id and not seen[id] then
                    seen[id] = true
                    if fn(r) then return end
                end
            end
        end
    end
    local vs = Lists.views()
    for i = 1, #vs do
        vs[i]:each(function(r)
            local id = tonumber(r.bookorbit_id)
            if id and not seen[id] then
                seen[id] = true
                if fn(r) then stop = true return true end
            end
        end)
        if stop then return end
    end
end
-- the catalog line of every saved book once (see Store.parseCat), with the list it's in:
-- fn(book, view_or_nil, rec_or_nil) true stops. Books of lists in memory come as records.
function Lists.lines(fn)
    local seen = {}
    local vs = Lists.views()
    for i = 1, #vs do
        local stop = false
        vs[i]:lines(function(b)
            if b.id and not seen[b.id] then
                seen[b.id] = true
                if fn(b, vs[i], nil) then stop = true return true end
            end
        end)
        if stop then return end
    end
    for _k, v in pairs(page_cache) do
        if type(v) == "table" and type(v.items) == "table" then
            local items = v.items
            for j = 1, #items do
                local r = items[j]
                local id = type(r) == "table" and tonumber(r.bookorbit_id)
                if id and not seen[id] then
                    seen[id] = true
                    local b = { id = id, cv = r.bookorbit_cv, title = r.title, authors = r.authors or { r.author },
                        series = r.series, series_index = tonumber(r.series_index), added = r.added_time,
                        status = r.bookorbit_status, pct = r.bookorbit_pct, last = r.last_opened,
                        genres = r.genres or {}, lang = r.lang, saved = r.bookorbit_saved }
                    if fn(b, nil, r) then return end
                end
            end
        end
    end
end
-- records for catalog hits: { { view = , pos = } or { rec = } ... } in order
function Lists.records(hits)
    local out, by = {}, {}
    for i = 1, #hits do
        local h = hits[i]
        if h.view then
            by[h.view] = by[h.view] or { places = {}, at = {} }
            local b = by[h.view]
            b.places[#b.places + 1] = h.pos
            b.at[#b.at + 1] = i
        else
            out[i] = h.rec
        end
    end
    for v, b in pairs(by) do
        local by_place = select(2, v:records(b.places, true))
        for j = 1, #b.at do if by_place[j] then out[b.at[j]] = by_place[j] end end
    end
    local list = {}
    for i = 1, #hits do if out[i] then list[#list + 1] = out[i] end end
    return list
end
-- a group (series / authors / genres) from the lists on disk: its title -> records
function Lists.group(mode, name)
    local want = tostring(name or ""):lower()
    if want == "" then return nil end
    local vs = Lists.views()
    for i = 1, #vs do
        local gs = vs[i]:groups(mode)
        for j = 1, gs and #gs or 0 do
            if gs[j].title:lower() == want then return vs[i]:groupBooks(gs[j]) end
        end
    end
    return nil
end
-- everything let go (low memory)
function Lists.forget()
    -- test59 reclaim inventory: pieces/details-index/first-pages let go;
    -- saved-list pointers (page_cache, OFF_KEY, manifest) are kept, named here
    if cfg.diagnostics then
        local big_n, _small_n, inv = Store._lg.savedListInventory()
        local fp_n = 0
        for _k in pairs(first_pages) do fp_n = fp_n + 1 end
        logger.info(TAG, string.format(
            "diag: reclaim inventory: %d partial first-page(s) let go; %d saved-list pointer(s) kept (%s); manifest gen %d",
            fp_n, big_n, inv ~= "" and inv or "none", Store._lg.gen))
    end
    Store.forget()
    Offline.forget()
    -- test 50: the other resident maps in this file, all rebuilt on next use: first
    -- pages kept, whole-list checks, descriptions looked up, the filter memo, the
    -- cover index, and the path/id answers (they came from these lists)
    first_pages, full_kept, desc_memo = {}, {}, {}
    if O.clearFilterMemo then pcall(O.clearFilterMemo) end
    if BoCovers.forget then pcall(BoCovers.forget) end
    onDeviceIdSetChanged()
end
O.flushPageCache = flushPageCache
local flush_soon
function O.flushPageCacheSoon()
    if flush_soon then UIManager:unschedule(flush_soon) end
    flush_soon = function()
        flush_soon = nil
        if require("device").screen_saver_mode then
            -- HIGH7/18: asleep is a deferral with a retry, not a drop; the
            -- timer fires after wake and the dirty lists land then
            UIManager:scheduleIn(30, function() pcall(O.flushPageCacheSoon) end)
            return
        end
        flushPageCache(false)
    end
    UIManager:scheduleIn(5, flush_soon)
end
function O.cancelFlushSoon()
    if flush_soon then UIManager:unschedule(flush_soon) flush_soon = nil end
end
O.forgetDownloading = forgetDownloading
O.deleteBookFiles = deleteBookFiles
O.onDeviceIdSet = onDeviceIdSet
O.recordFromBo = recordFromBo

-- Reading Status… saved a status: every saved copy of that book takes it now, so
-- its cover changes without waiting for the next refresh. status false (2.0.1, Don't
-- Send for a book that had none): the status comes off again
-- test58 status fan-out: one place every learned BookOrbit status goes
-- through, so BookPage, Bookshelf and SimpleUI Continue Reading match
-- without a restart (TK Dec 30: Hold updated shelf on Sync, BookPage and
-- Continue stayed Reading until restart). Master on only: mirror the
-- sidecar (lossy: on_hold/abandoned -> abandoned, want/unread -> new) so
-- stock/SimpleUI paths agree, notify BookPage + SimpleUI currently slot.
-- Exact status stays in bookorbit_status/patches. No polling.
local SIDE_STATUS = { read = "complete", skimmed = "complete",
    reading = "reading", rereading = "reading",
    on_hold = "abandoned", abandoned = "abandoned",
    want_to_read = "new", unread = "new" }
-- test60: a status is not done with SimpleUI until its Continue Reading
-- slot has rebuilt while the SimpleUI home is the top window. Refreshing
-- a home buried under BookPage/a detail sheet can land before that home
-- is live again and leave the old status showing until a restart (TK's
-- test58/59 reports), so each applied status stays pending until a
-- refresh succeeds with home topmost. Pending entries are consumed by
-- the immediate attempt below, by a UIManager.show hook when a
-- full-screen home is shown again, or by one 2-second retry as a belt.
-- No polling: nothing runs while no status is pending.
-- Hung off O, not a new local: this file's main chunk is already at
-- Lua's 200-local limit, so even one more local would not parse.
O._statusLive = { pending = {}, hooked = false, scheduled = false } -- pending: book id -> { id, path, status }
function O._statusLive.count()
    local n = 0
    for _id in pairs(O._statusLive.pending) do n = n + 1 end
    return n
end
-- One refresh attempt for everything pending. BookInfoChanged goes out
-- BEFORE the refresh, so a listener that only marks itself dirty is
-- already dirty when the slot rebuilds. Returns the result, whether a
-- SimpleUI home was found in the window stack, whether it was the top
-- window, and how many statuses are still pending afterwards. Pending
-- is cleared only when the refresh succeeded AND home was topmost: the
-- slot rebuild covers every pending book, since each one's sidecar and
-- the shared signal were updated before it was recorded pending.
-- only_id (the immediate attempt): broadcast just that book, so a sync
-- applying many statuses does not re-broadcast every older pending one
-- each time; the show-hook and retry attempts broadcast them all.
-- test62 (TK test61; Bear audit: mechanism NOT proven -- the
-- fixing Wi-Fi cycle had no module-build line): the close consume
-- reported result=slot pending=0 at 10:57:59 and 11:02:32 while
-- Currently Reading stayed stale until Wi-Fi off forced a full
-- home rebuild. The slot refresh can report success without
-- rebuilding the card (it had already run while home was buried
-- at status time). So: no refresh at all while home is buried,
-- and on consume a full home rebuild (_refreshImmediate(false),
-- the Wi-Fi-off path) instead of the slot, with the slot only as
-- a fallback when the full rebuild is missing or fails. Every
-- status here can change Currently Reading eligibility (reading
-- in, everything else out), so the full rebuild is not gated on
-- the particular status. Home counts as topmost when only a
-- toast / parked menu / other non-full-screen window sits above
-- it; a full-screen window above it still buries it.
function O._statusLive.homeState()
    local stack = UIManager._window_stack or {}
    local top = stack[#stack] and stack[#stack].widget
    local home, home_at = nil, nil
    for i = #stack, 1, -1 do
        local w = stack[i] and stack[i].widget
        -- the SimpleUI home is the full-screen window named
        -- "homescreen" with the slot refresh; any other widget
        -- that happens to carry the method is not home
        if type(w) == "table" and w.covers_fullscreen
                and w.name == "homescreen"
                and type(w._refreshBookModSlot) == "function" then
            home, home_at = w, i
            break
        end
    end
    local effective = false
    if home then
        effective = true
        for i = home_at + 1, #stack do
            local w = stack[i] and stack[i].widget
            if type(w) == "table" and w.covers_fullscreen
                    and not w._parked then
                effective = false
                break
            end
        end
    end
    return home, effective, top
end
function O._statusLive.attempt(only_id)
    O._statusLive.attempt_seq = (O._statusLive.attempt_seq or 0) + 1
    O._statusLive.last_attempt_seq = O._statusLive.attempt_seq
    if next(O._statusLive.pending) == nil then return "no-pending", false, false, 0 end
    -- Bear test60 gap-check (status generation race): snapshot the
    -- pending entries this attempt covers. A status applied while
    -- the broadcast or the home refresh runs (a listener applying
    -- one, a newer generation for the same book) is not covered by
    -- this attempt and must stay pending, not be cleared with it.
    local covered = {}
    for pid, p in pairs(O._statusLive.pending) do covered[pid] = p end
    -- proof fields belong to this attempt only, never a stale one
    O._statusLive.last_covered, O._statusLive.last_eligible = nil, nil
    O._statusLive.last_invalidated, O._statusLive.last_dirty_before = nil, nil
    O._statusLive.last_dirty_after, O._statusLive.last_immediate_return = nil, nil
    O._statusLive.last_slot_return = nil
    local bits0 = {}
    for pid, p in pairs(covered) do bits0[#bits0 + 1] = tostring(pid) .. ":" .. tostring(p.status) end
    table.sort(bits0)
    O._statusLive.last_covered = table.concat(bits0, ",")
    local home, home_topmost = O._statusLive.homeState()
    if not home then return "not-found", false, false, O._statusLive.count() end
    if not home_topmost then
        -- buried: refresh nothing (a buried slot refresh marks
        -- the card clean without rebuilding it); pending stays
        -- for the close/show/retry consume
        return "buried", true, false, O._statusLive.count()
    end
    -- Bear test61 audit (HIGH): the Wi-Fi cycle that fixed the card
    -- had no module-build line, so a broadcast invalidation plus
    -- repaint fits the log as well as a full rebuild; the mechanism
    -- was not proven. So this consume does BOTH, in order, and logs
    -- proof: eligible book ids and their eligibility, SimpleUI's
    -- dirty/stale state before and after, which invalidation calls
    -- actually ran, and the slot/rebuild return. Invalidation is
    -- SimpleUI's own (the same calls Tweaks' refreshStats makes:
    -- stats-provider invalidate + screen-engine markAllStale, which
    -- drops the cached ctx/books state); no network event is faked,
    -- so nothing can turn Wi-Fi on or fetch. No polling.
    local function dirtyProbe()
        local bits = {}
        local function scan(tag, t)
            if type(t) ~= "table" then return end
            for k, v in pairs(t) do
                if type(k) == "string" and (k:find("dirty") or k:find("stale")
                        or k:find("need_refresh") or k == "_ctx_cache"
                        or k == "_cached_books_state") then
                    bits[#bits + 1] = tag .. "." .. k .. "="
                        .. (type(v) == "table" and "set" or tostring(v))
                end
            end
        end
        scan("home", home)
        scan("se", package.loaded["engines/sui_screen_engine"])
        table.sort(bits)
        return #bits > 0 and table.concat(bits, ",") or "none-visible"
    end
    local eligible_bits = {}
    for pid, p in pairs(covered) do
        local side = "-"
        if p.path and O.Library and O.Library.status then
            local okS, s = pcall(O.Library.status, p.path)
            if okS then side = tostring(s) end
        end
        eligible_bits[#eligible_bits + 1] = string.format("%d:%s/%s:%s", pid,
            tostring(p.status), side,
            (p.status == "reading" or p.status == "rereading")
                and "eligible" or "not-eligible")
    end
    table.sort(eligible_bits)
    O._statusLive.last_eligible = table.concat(eligible_bits, ",")
    O._statusLive.last_slot_return = nil -- Bear revised audit: no stale proof field
    O._statusLive.last_dirty_before = dirtyProbe()
    local invalidated = {}
    pcall(function()
        local SP = package.loaded["modules/module_stats_provider"]
        if type(SP) == "table" then
            if type(SP.invalidateBooks) == "function"
                    and pcall(SP.invalidateBooks) then
                invalidated[#invalidated + 1] = "invalidateBooks"
            end
            if type(SP.invalidateStatusCounts) == "function"
                    and pcall(SP.invalidateStatusCounts) then
                invalidated[#invalidated + 1] = "invalidateStatusCounts"
            end
        end
        local SE = package.loaded["engines/sui_screen_engine"]
        if type(SE) == "table" and type(SE.markAllStale) == "function"
                and pcall(SE.markAllStale) then
            invalidated[#invalidated + 1] = "markAllStale"
        end
    end)
    O._statusLive.last_invalidated = #invalidated > 0
        and table.concat(invalidated, ",") or "none-available"
    -- BookInfoChanged before the rebuild, so a listener that only
    -- marks itself dirty is already dirty when home rebuilds.
    -- only_id (the immediate attempt): broadcast just that book,
    -- so a sync applying many statuses does not re-broadcast
    -- every older pending one each time.
    for pid, p in pairs(covered) do
        if not only_id or pid == only_id then
            pcall(function()
                UIManager:broadcastEvent(require("ui/event"):new("BookInfoChanged", p.path))
            end)
        end
    end
    -- test62: the diag line names the covered books/statuses, so
    -- the next log proves what the rebuild was for
    local covered_bits = {}
    for pid, p in pairs(covered) do
        covered_bits[#covered_bits + 1] = tostring(pid) .. ":" .. tostring(p.status)
    end
    table.sort(covered_bits)
    O._statusLive.last_covered = table.concat(covered_bits, ",")
    -- Bear test62 audit HIGH3: the rebuild's return was discarded,
    -- so a false return still cleared pending (the result=slot
    -- false-success shape). A false return now falls back to the
    -- slot; the return value is logged either way. (SimpleUI's
    -- _refreshImmediate returns nothing on success in the source
    -- available here, so nil alone is not treated as failure.)
    local result
    local imm_ok, imm_ret = false, nil
    if type(home._refreshImmediate) == "function" then
        imm_ok, imm_ret = pcall(home._refreshImmediate, home, false)
    end
    O._statusLive.last_immediate_return = imm_ok and tostring(imm_ret) or "error"
    if imm_ok and imm_ret ~= false then
        result = "immediate"
    else
        local ok, refreshed = pcall(home._refreshBookModSlot, home, "currently")
        if ok and refreshed then
            result = "slot"
        else
            result = ok and "slot-false" or "error"
        end
    end
    O._statusLive.last_dirty_after = dirtyProbe()
    O._statusLive.last_slot_return = result
    if result == "immediate" or result == "slot" then
        for pid, p in pairs(covered) do
            if O._statusLive.pending[pid] == p then O._statusLive.pending[pid] = nil end
        end
    end
    return result, true, home_topmost, O._statusLive.count()
end
function O._statusLive.diag(reason, result, home_found, home_topmost, pending_n)
    if cfg.diagnostics then
        -- Bear revised4: a refusal diag runs no attempt, so proof
        -- fields from an earlier attempt must not print as this one
        local no_attempt = result == "refused-not-topmost"
            or result == "not-found" or result == "buried"
            or result == "no-pending"
        local imm = no_attempt and "-"
            or tostring(O._statusLive.last_immediate_return or "-")
        local slot = no_attempt and "-"
            or tostring(O._statusLive.last_slot_return or "-")
        -- test62: a refusal names what is on top, so it is never
        -- silent again (name / covers_fullscreen / _parked)
        local _home, _eff, top = O._statusLive.homeState()
        logger.info(TAG, string.format(
            "diag: status pending refresh: reason=%s home_found=%s home_topmost=%s result=%s pending=%d covered=%s eligible=%s invalidated=%s dirty_before=%s dirty_after=%s immediate_return=%s slot_return=%s top=%s top_fullscreen=%s top_parked=%s",
            reason, tostring(home_found), tostring(home_topmost), result, pending_n,
            no_attempt and "-" or tostring(O._statusLive.last_covered or "-"),
            no_attempt and "-" or tostring(O._statusLive.last_eligible or "-"),
            no_attempt and "-" or tostring(O._statusLive.last_invalidated or "-"),
            no_attempt and "-" or tostring(O._statusLive.last_dirty_before or "-"),
            no_attempt and "-" or tostring(O._statusLive.last_dirty_after or "-"),
            imm, slot,
            tostring(type(top) == "table" and top.name or "-"),
            tostring(type(top) == "table" and top.covers_fullscreen or false),
            tostring(type(top) == "table" and top._parked or false)))
    end
end
-- Coalesced consume: one scheduled attempt however many windows
-- close/show while pending (no flicker storm on dialog
-- open/close), a tick later once home is effectively topmost.
-- A refusal at either gate is logged with the top widget.
-- BookPage close calls this explicitly as well as the hooks.
function O._statusLive.consume(reason)
    if next(O._statusLive.pending) == nil then return end
    local _home, effective = O._statusLive.homeState()
    if not effective then
        O._statusLive.diag(reason, "refused-not-topmost",
            _home ~= nil, false, O._statusLive.count())
        return
    end
    if O._statusLive.scheduled then return end
    O._statusLive.scheduled = true
    local okT = pcall(UIManager.nextTick, UIManager, function()
        O._statusLive.scheduled = false
        if next(O._statusLive.pending) == nil then return end
        local _h2, eff2 = O._statusLive.homeState()
        if not eff2 then
            O._statusLive.diag(reason, "refused-not-topmost",
                _h2 ~= nil, false, O._statusLive.count())
            return
        end
        local ok, result, found, topmost, n = pcall(O._statusLive.attempt)
        if ok then O._statusLive.diag(reason, result, found, topmost, n) end
    end)
    if not okT then O._statusLive.scheduled = false end
end
-- Consume pending statuses when a full-screen SimpleUI home is shown
-- again, and on window close (closing the Book Page does not show
-- home again -- it was buried in the stack all along). Installed
-- once, on the first status application; the originals always run
-- first and everything added here is guarded, so the hooks can
-- never break a window opening or closing.
function O._statusLive.installHook()
    if O._statusLive.hooked then return end
    if not O._statusLive.show_hooked then
        local orig = UIManager.show
        if type(orig) == "function" then
            local wrapper = function(self, w, ...)
                local r = orig(self, w, ...)
                pcall(function()
                    if type(w) == "table" and w.covers_fullscreen
                            and w.name == "homescreen"
                            and type(w._refreshBookModSlot) == "function" then
                        O._statusLive.consume("show")
                    end
                end)
                return r
            end
            UIManager.show = wrapper
            if UIManager.show == wrapper then O._statusLive.show_hooked = true end
        end
    end
    if not O._statusLive.close_hooked then
        local orig_close = UIManager.close
        if type(orig_close) == "function" then
            local wrapper = function(self, w, ...)
                local r = orig_close(self, w, ...)
                pcall(function() O._statusLive.consume("close") end)
                return r
            end
            UIManager.close = wrapper
            if UIManager.close == wrapper then O._statusLive.close_hooked = true end
        end
    end
    O._statusLive.hooked = O._statusLive.show_hooked == true
        and O._statusLive.close_hooked == true
    if cfg.diagnostics and not O._statusLive.hooked then
        logger.info(TAG, string.format(
            "diag: status hook incomplete: show=%s close=%s; will retry on next status",
            tostring(O._statusLive.show_hooked == true),
            tostring(O._statusLive.close_hooked == true)))
    end
end
function O.statusChanged(id, status, source)
    id = tonumber(id)
    if not id then return end
    local path = liveBookPath(id)
    -- test60: the shared signal bumps on EVERY application, a repeat of
    -- the same status included, so anything watching it (SimpleUI's
    -- Continue Reading among them) can tell a fresh application from a
    -- stale read instead of comparing statuses and seeing no change
    local prev_signal = package.loaded.orbitshelf_status_signal
    local gen = (type(prev_signal) == "table" and tonumber(prev_signal.gen) or 0) + 1
    package.loaded.orbitshelf_status_signal = { gen = gen, path = path, id = id, status = status }
    -- Mirror to KOReader's own sidecar status, master on only. Queued
    -- statuses mirror too (test60: the cover changed at once, Continue
    -- Reading did not); Don't Send reverts through noteReadStatus with
    -- the previous status, so the mirror follows it back. A cleared
    -- status (false/nil, or "" from a refresh patch) mirrors the
    -- progress-derived status: complete at 100% (or already finished
    -- with no progress to go by), reading part-way through, else new.
    -- Library.status gives the sidecar status and percent_finished (a
    -- fraction), so the derivation is safe; progress wins over the old
    -- sidecar status, which may itself be the mirror being cleared.
    local mirrored = "skipped"
    local cleared = status == nil or status == false or status == ""
    local target = type(status) == "string" and SIDE_STATUS[status] or nil
    if O.boActive() and (target or cleared) then
        if not path then
            mirrored = "not-on-device"
        elseif not (O.Library and O.Library.setStatus) then
            mirrored = "no-library"
        else
            local cur, pct
            if O.Library.status then cur, pct = O.Library.status(path) end
            if cleared then
                pct = tonumber(pct)
                if pct and pct >= 1 then target = "complete"
                elseif pct and pct > 0 then target = "reading"
                elseif cur == "complete" then target = "complete"
                else target = "new" end
            end
            -- Even when the sidecar already holds this status, setStatus
            -- is still called: it now updates KOReader's book-info cache
            -- either way, and the sidecar being right while that cache
            -- is stale is the bug being fixed. No "same, skip" shortcut.
            local written = O.Library.setStatus(path, target)
            mirrored = (cleared and "cleared-" or "")
                .. (cur == target and "same-" or "")
                .. (written and "written" or "failed")
                .. "(" .. target .. ")"
        end
    end
    if O.BookPage then pcall(O.BookPage.changed, id) end
    -- test59: spine prep memo keys on patch COUNT, so updating an existing
    -- patch (or a patch with no saved list behind it) left shelf records
    -- stale for up to 10 min; a status change always dirties prep
    if O.prepSpineDirty then pcall(O.prepSpineDirty) end
    -- Record pending, make sure the hooks are in, then consume:
    -- coalesced on the next tick when home is effectively topmost
    -- (a bulk status run rebuilds home once, not per book), left
    -- pending untouched while home is buried. The close/show
    -- hooks and one 2-second retry are the belts for home coming
    -- back; a retry that finds nothing pending does nothing.
    O._statusLive.pending[id] = { id = id, path = path, status = status }
    O._statusLive.pending[id].gen = gen
    O._statusLive.installHook()
    local _home, home_topmost = O._statusLive.homeState()
    local home_found = _home ~= nil
    local simpleui
    if home_topmost then
        O._statusLive.consume("apply")
        simpleui = "scheduled"
    else
        simpleui = home_found and "buried" or "not-found"
    end
    -- other listeners hear about it at apply time, not only when
    -- home can be rebuilt (Bear audit: buried indefinitely left
    -- them stale); the consume broadcasts again before rebuilding
    if path then
        pcall(function()
            UIManager:broadcastEvent(require("ui/event"):new("BookInfoChanged", path))
        end)
    end
    local pending_n = O._statusLive.count()
    if pending_n > 0 and UIManager.scheduleIn and not O._statusLive.retry_scheduled then
        O._statusLive.retry_scheduled = true
        UIManager:scheduleIn(2, function()
            O._statusLive.retry_scheduled = nil
            local ok, result, found, topmost, n = pcall(O._statusLive.attempt)
            if ok then O._statusLive.diag("retry", result, found, topmost, n) end
        end)
    end
    if cfg.diagnostics then
        logger.info(TAG, string.format(
            "diag: status apply: id=%d status=%s source=%s master=%s sidecar=%s signal_gen=%d home_found=%s home_topmost=%s simpleui=%s pending=%d",
            id, tostring(status), tostring(source or "-"),
            O.boActive() and "on" or "off", mirrored, gen,
            tostring(home_found), tostring(home_topmost), simpleui, pending_n))
    end
end
function O.noteReadStatus(id, status, source)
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
    -- test 29: a list on disk isn't written for one status: the change is kept beside it
    -- (applied whenever its record is shown) until the list is fetched again
    local in_view = false
    for _i, v in ipairs(O.Lists.views()) do
        if v:has(id) then
            in_view = true
            local r = v:find(id)
            if r then title = title or r.title end
            break
        end
    end
    -- test59 (TK: status change with no offline library updated BookPage
    -- only): the patch is kept ALWAYS, not only when a saved view holds
    -- the book. With no offline list / a partial view the shelf rebuilds
    -- from whatever it has, and the patch (exact status, wins over the
    -- cached record in prepOne/view find/bocatalog scan) is what makes
    -- Bookshelf + SimpleUI eligibility match. A patch overlays a record,
    -- it never creates one, so a deleted/tombstoned book is not revived;
    -- purge and putBig still clear patches wholesale. Other patch fields
    -- (pct/last_opened from quickRefresh) are preserved.
    local patch = {}
    for k, v in pairs(Store.patches[id] or {}) do patch[k] = v end
    if patch.bookorbit_status ~= (status or false) then changed = true end
    patch.bookorbit_status = status or false
    Store.patches[id] = patch
    -- persist beside every big list on disk (deduped by folder), sig
    -- bumped like quickRefresh so the flush actually writes it; with no
    -- big list the patch is in-memory until the next fetch, which brings
    -- the server's status anyway
    local seen_dir = {}
    for _k, entry in pairs(page_cache) do
        if isBig(entry) and not seen_dir[entry.dir] then
            seen_dir[entry.dir] = true
            if type(entry.patches) ~= "table" then entry.patches = {} end
            entry.patches[id] = patch
            local n = 0
            for _id in pairs(entry.patches) do n = n + 1 end
            entry.sig = tostring(entry.sig):gsub("%+.*$", "")
                .. "+" .. n .. "." .. os.time()
        end
    end
    O.statusChanged(id, status, source or "picker")
    -- 2.2.17: noted in the book's history (by title, like the rest)
    if title and O.History then pcall(O.History.bookOrbitStatus, title, status) end
    -- test59: notify the shelf even when nothing local changed (no saved
    -- list, partial view, status already patched): sourceChanged is what
    -- makes Bookshelf re-ask and redraw with the patch applied
    if cfg.diagnostics then
        logger.info(TAG, string.format(
            "diag: status note: id=%d status=%s in_view=%s changed=%s patches=%d -> sourceChanged always",
            id, tostring(status), tostring(in_view), tostring(changed),
            (function() local n = 0 for _i in pairs(Store.patches) do n = n + 1 end return n end)()))
    end
    -- save only when something local actually moved: savePageCache drops
    -- in-memory lists older than LIST_TTL, which a no-op status note
    -- must not trigger
    if changed or in_view then savePageCache() end
    local bs = getBookshelf()
    if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
end
O.registerFileDialogButton = registerFileDialogButton
O.removeFromDevice = removeFromDevice
O.removeFinishedBooks = removeFinishedBooks
O.savePageCache = savePageCache
O.showNotOnDevice = showNotOnDevice
return O
