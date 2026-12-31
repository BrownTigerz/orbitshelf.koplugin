-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
local O = require("orbitshelf_core")
local Genres, SOURCE_ID, T, TAG, UIManager, _ = O.Genres, O.SOURCE_ID, O.T, O.TAG, O.UIManager, O._
local boApiClient, bookOrbitSignedIn, cfg, fetchBoPage, getBookshelf = O.boApiClient, O.bookOrbitSignedIn, O.cfg, O.fetchBoPage, O.getBookshelf
local isWifiOn, lfs, liveBookPath, logger, showNotOnDevice = O.isWifiOn, O.lfs, O.liveBookPath, O.logger, O.showNotOnDevice

-- ---- Grouping (Series / Authors / Genres) from the BookOrbit library -------------

local function modeParams(source)
    local mode = type(source) == "table" and source.mode or "library"
    if mode == "recently_added" then
        return { sort = "recently_added" }
    elseif mode == "recently_read" then
        return { sort = "recently_read" }
    elseif mode == "collection" and source.collection_id then
        return { collectionId = source.collection_id }
    elseif mode == "smart_scope" and source.smart_scope_id then
        return { smartScopeId = source.smart_scope_id, sort = "title" }
    elseif mode == "bo_library" and source.library_id then
        return { libraryId = source.library_id, sort = "title" }
    end
    -- library / series / authors / genres all page the full library once
    return { sort = "title" }
end

local function splitNames(s)
    if type(s) ~= "string" or s == "" then return {} end
    local out = {}
    for part in s:gmatch("[^\n,;|/]+") do
        local t = part:match("^%s*(.-)%s*$")
        if t and t ~= "" then out[#out + 1] = t end
    end
    return out
end

local function groupKeysFor(rec, mode)
    if mode == "series" then
        local s = rec.series or rec.series_name
        if type(s) == "string" and s ~= "" then return { s } end
        return {}
    elseif mode == "authors" then
        if type(rec.authors) == "table" then
            local out = {}
            for _i, a in ipairs(rec.authors) do
                if type(a) == "string" and a ~= "" then out[#out + 1] = a end
            end
            if #out > 0 then return out end
        end
        if type(rec.author) == "string" and rec.author ~= "" then return { rec.author } end
        return {}
    elseif mode == "genres" then
        local built = Genres.of(rec)
        if built and #built > 0 then return built end
        -- test 40 (Board 90: Tags Only and Genres Only both showed 757 pages): a saved book with
        -- nothing of that kind fell back to all its names; now it's in no genre folder
        local picking = (O.cfg.genre_source == "genres" or O.cfg.genre_source == "tags") and Genres.tagsKnown()
        if built and picking then return built end
        if type(rec.genres) == "table" then
            local out = {}
            for _i, g in ipairs(rec.genres) do
                if type(g) == "string" and g ~= "" then out[#out + 1] = g end
            end
            if picking then out = Genres.pick(out) end
            if #out > 0 or picking then return out end
        end
        local split = splitNames(rec.genres or rec.genre or "")
        return picking and Genres.pick(split) or split
    end
    return {}
end

-- Fetch mode skips Bookshelf's own sort, so the groups are put in order here with
-- Bookshelf's sort engine (surname, articles ignored, missing values last). The
-- plain comparator is only the fallback when that module cannot be loaded.
-- test67 (Bear authors groups CPU 1,269 ms): sortWith ran per
-- bucket and rebuilt Bookshelf's chained comparator every time --
-- thousands of buckets in Authors. The comparator for a priority
-- is built once and reused; order is exactly Bookshelf's, unchanged.
local cmp_cache = setmetatable({}, { __mode = "k" })
local cmp_miss = setmetatable({}, { __mode = "k" })
local cmp_at = setmetatable({}, { __mode = "k" })
local function sortWith(items, priority, fallback)
    local cmp = cmp_cache[priority]
    -- test67 revised (Bear supplement): the comparator captures
    -- Bookshelf's pinyin flag at build time, so a cached one also
    -- expires after 30 s; toggling pinyin is picked up on the next
    -- groups build, still once per priority, not per bucket.
    -- test68 (Bear): cache hit/miss/expire tracer, diagnostics
    -- only, once per state change per priority table identity is
    -- not tracked -- counts ride the groups step timing instead.
    if cmp and os.time() - (cmp_at[priority] or 0) >= 30 then
        cmp = nil
        if cfg.diagnostics then
            logger.info(TAG, string.format(
                "diag: comparator cache expired, rebuild (hits since build %d)",
                cmp_cache._hits or 0))
        end
        cmp_cache._hits, cmp_cache._hit_logged = 0, nil
    elseif cmp then
        cmp_cache._hits = (cmp_cache._hits or 0) + 1
        if cfg.diagnostics and not cmp_cache._hit_logged then
            cmp_cache._hit_logged = true
            logger.info(TAG, "diag: comparator cache hit")
        end
    end
    if cmp == nil then
        -- test67 revised (Bear): never cache failure for the session.
        -- If Bookshelf's engine loads after the first sort, a cached
        -- false kept fallback order forever. Cache success only; a
        -- miss retries after 30 s (not per bucket).
        local miss_at = cmp_miss[priority]
        if not miss_at or os.time() - miss_at >= 30 then
            cmp_miss[priority] = os.time()
            local okE, Engine = pcall(require, "lib/bookshelf_sort_engine")
            if okE and type(Engine) == "table" and type(Engine.chainedComparator) == "function" then
                local okC, built = pcall(Engine.chainedComparator, priority)
                if okC and type(built) == "function" then
                    cmp = built
                    cmp_cache[priority] = cmp
                    cmp_at[priority] = os.time()
                    cmp_miss[priority] = nil
                    cmp_cache._hits, cmp_cache._hit_logged = 0, nil
                    if cfg.diagnostics then logger.info(TAG, "diag: comparator cache built") end
                end
            end
        end
    end
    if cmp and pcall(table.sort, items, cmp) then return end
    table.sort(items, fallback)
end

-- Stock Bookshelf orders: Series cards by last opened, Authors by surname,
-- Genres by book count; inside a group, series order (Series), series then
-- number (Authors / Genres).
local GROUP_CARD_ORDER = {
    series  = { { key = "last_opened", reverse = true }, { key = "series_name", reverse = false } },
    authors = { { key = "author_surname", reverse = false }, { key = "series_name", reverse = false } },
    genres  = { { key = "book_count", reverse = true }, { key = "series_name", reverse = false } },
}
local GROUP_BOOK_ORDER = {
    series  = { { key = "series_index", reverse = false }, { key = "title", reverse = false } },
    authors = { { key = "series_name", reverse = false }, { key = "series_index", reverse = false },
                { key = "title", reverse = false } },
    genres  = { { key = "series_name", reverse = false }, { key = "series_index", reverse = false },
                { key = "title", reverse = false } },
}

-- Shelves of one list (a BookOrbit library, collection or smart scope) can show that
-- list's books as Series / Authors / Genres folders (shelf editor > Group By).
local SCOPED = { bo_library = true, collection = true, smart_scope = true }
local GROUP_BY = { series = true, authors = true, genres = true }

local function scopeTag(base)
    if not base then return "" end
    return "@" .. tostring(base.libraryId or base.collectionId or base.smartScopeId or "")
end

-- Build folder records for series/authors/genres from the (cached) library list, or
-- from one list's books when base (that list's BookOrbit query) is given.
-- with_books (Spines): each folder also carries its books, in the folder's order.
-- Bookshelf's spine shelf stands a record with `books` as a run of their spines
-- under the group's name, the way its own Series / Authors shelves do; without them
-- a folder stands face-out as one tile.
-- 2.2.18 (TK Dec 11: the Bookshelf froze on Authors with the 15,000-book library): the
-- groups took ~3 s to build and were built again each time a few covers came in. Now
-- they're kept while the book list is the same; only missing covers are looked at again.
local group_memo = {}
-- test 39: What Counts As A Genre changed: made again
function O.clearGroupMemo() for k in pairs(group_memo) do group_memo[k] = nil end end
local Store = O.Store

-- 2.2.18 test 29: the groups of a list on disk, from the file its helper wrote (already in
-- the shelf's order); a folder is made only for what's shown, and its books (Spines) read
-- from disk for that folder only
local GroupView = {}
GroupView.__index = GroupView
-- test53: no folder cap (was SPINE_FOLDERS=40 face-out rest, hiding boxsets). Every
-- folder in the window Bookshelf asks for carries ALL its members as light records
-- (shared refs, filepath on each); heavy/full prep stays page-window only.
local function folderOf(gv, i, whole)
    local g = gv.list[i]
    if not g then return nil end
    local id = gv.mode .. ":" .. g.title:lower() .. scopeTag(gv.base)
    local cover = g.cid and O.coverPathFor and O.coverPathFor(g.cid, g.ccv ~= "" and g.ccv or nil) or nil
    -- (test 35: a whole level asks for no covers: thousands of folders)
    if not cover and g.cid and O.BoCovers and not whole then O.BoCovers.want(g.cid, g.ccv) end
    local fo = {
        is_folder = true, title = g.title, label = g.title, display_title = g.title,
        name = g.title, series_name = g.title, last_opened = g.last, book_count = g.n,
        cover_image_path = cover, filepath = "bookorbit://nav/" .. id,
        bookorbit_group = gv.mode, bookorbit_group_key = g.title, source_kind = SOURCE_ID,
        -- test 42 (Board 118): a spine page asks for its folders' covers when it's drawn
        bookorbit_cid = g.cid, bookorbit_ccv = g.ccv,
    }
    if gv.with_books and not whole then
        -- light members from the list's spine list (refs, no piece reads); full records
        -- only as fallback when there is no light list for this folder's list
        local members
        local L = gv.v.dir and Store.light(gv.v.dir) or nil
        if L then
            members = {}
            for _j, pos in ipairs(Store.uncsv(g.places)) do
                local r = L.list[pos]
                if r then
                    if not r.filepath and r.bookorbit_id then r.filepath = "bookorbit://" .. r.bookorbit_id end
                    if r.source_kind == nil then r.source_kind = SOURCE_ID end
                    members[#members + 1] = r
                end
            end
        else
            members = gv.v:groupBooksKept(g)
            for j = 1, #members do
                if members[j].source_kind == nil then members[j].source_kind = SOURCE_ID end
                if not members[j].filepath and members[j].bookorbit_id then
                    members[j].filepath = "bookorbit://" .. members[j].bookorbit_id
                end
            end
        end
        fo.books = members
        fo.first_book = members[1]
    end
    return fo
end
function GroupView:count() return #self.list end
function GroupView:at(i) return folderOf(self, i) end
function GroupView:idAt() return nil end
function GroupView:slice(offset, limit)
    offset = math.max(0, tonumber(offset) or 0)
    limit = tonumber(limit) or 50
    local out = {}
    for i = offset + 1, math.min(offset + limit, #self.list) do out[#out + 1] = folderOf(self, i) end
    return out, #self.list
end
local function groupView(view, mode, base, with_books)
    local list = view:groups(mode)
    if not list then return nil end
    -- test53: key carries genre_source + Genres.rev (genres), so a stale group view
    -- is identifiable and never confused with one built after a What Counts pick
    local gkey = mode == "genres" and ((O.cfg and O.cfg.genre_source or "both")
        .. ":" .. tostring(Genres.rev or 0)) or ""
    return setmetatable({ is_view = true, is_groups = true, v = view, list = list, mode = mode, base = base,
        with_books = with_books, gkey = gkey }, GroupView)
end

local buildGroups
local function groupFolders(mode, base, with_books)
    local books = fetchBoPage(base or { sort = "title" }, false) or {}
    if Store.isView(books) then
        local gv = groupView(books, mode, base, with_books)
        if gv then return gv, gv:count() end
        return {}, 0
    end
    local mkey = mode .. scopeTag(base) .. (with_books and ":b" or "")
        .. (mode == "genres" and (":g=" .. (O.cfg and O.cfg.genre_source or "both")
            .. ":" .. tostring(Genres.rev or 0)) or "")
    local m = group_memo[mkey]
    -- Genres: books' genres keep coming in while genres or the Offline Library save; the
    -- groups are built again for that at most once a minute (each build ~3 s, big library)
    local grev = (mode == "genres" or (base and base.genres)) and (Genres.rev or 0) or 0
    local fresh = m and (m.grev == grev or os.time() - (m.t or 0) < 60)
    if m and m.books == books and m.n == #books and fresh then
        for i = 1, #m.folders do
            local fo = m.folders[i]
            if not fo.cover_image_path then
                local members = m.members[i]
                for j = 1, #members do
                    if members[j].cover_image_path then fo.cover_image_path = members[j].cover_image_path break end
                end
            end
        end
        return m.folders, #m.folders
    end
    local folders, members_of = buildGroups(mode, books, base, with_books)
    group_memo[mkey] = { books = books, n = #books, folders = folders, members = members_of,
        grev = (mode == "genres" or (base and base.genres)) and (Genres.rev or 0) or 0, t = os.time() }
    return folders, #folders
end

-- the groups of a list of records, in the shelf's order: folders, and each one's books
buildGroups = function(mode, books, base, with_books)
    local buckets, order = {}, {}
    for _i, rec in ipairs(books) do
        for _j, key in ipairs(groupKeysFor(rec, mode)) do
            local lk = key:lower()
            local b = buckets[lk]
            if not b then
                b = { title = key, books = {}, cover = nil }
                buckets[lk] = b
                order[#order + 1] = lk
            end
            b.books[#b.books + 1] = rec
            if not b.cover and rec.cover_image_path then b.cover = rec.cover_image_path end
        end
    end
    local folders = {}
    for _i, lk in ipairs(order) do
        local b = buckets[lk]
        local id = mode .. ":" .. lk .. scopeTag(base)
        local last
        for _j, rec in ipairs(b.books) do
            if rec.last_opened and (not last or rec.last_opened > last) then last = rec.last_opened end
        end
        folders[#folders + 1] = {
            _members = b.books,
            is_folder = true,
            title = b.title,
            label = b.title,
            display_title = b.title,
            -- the fields Bookshelf's own group cards carry, so its sort keys read them
            name = b.title,
            series_name = b.title,
            last_opened = last,
            book_count = #b.books,
            cover_image_path = b.cover,
            filepath = "bookorbit://nav/" .. id,
            bookorbit_group = mode,
            bookorbit_group_key = b.title,
            source_kind = SOURCE_ID,
        }
        if with_books then
            local members = {}
            for _j, rec in ipairs(b.books) do
                if rec.source_kind == nil then rec.source_kind = SOURCE_ID end
                if not rec.filepath and rec.bookorbit_id then
                    rec.filepath = "bookorbit://" .. rec.bookorbit_id
                end
                members[#members + 1] = rec
            end
            sortWith(members, GROUP_BOOK_ORDER[mode] or GROUP_BOOK_ORDER.series, function(x, y)
                local nx = tonumber(x.series_index) or tonumber(x.series_num) or 1e9
                local ny = tonumber(y.series_index) or tonumber(y.series_num) or 1e9
                if nx ~= ny then return nx < ny end
                return tostring(x.title or ""):lower() < tostring(y.title or ""):lower()
            end)
            folders[#folders].books = members
            folders[#folders].first_book = members[1]
        end
    end
    sortWith(folders, GROUP_CARD_ORDER[mode] or GROUP_CARD_ORDER.series, function(a, b)
        return (a.title or ""):lower() < (b.title or ""):lower()
    end)
    local members_of = {}
    for i = 1, #folders do
        members_of[i] = folders[i]._members
        folders[i]._members = nil
    end
    return folders, members_of
end
-- (test 29) for a helper writing a list on disk: folders, and each one's books in order
function O.buildGroups(mode, records)
    local folders = buildGroups(mode, records, nil, true)
    local members = {}
    for i = 1, #folders do
        members[i] = folders[i].books or {}
        folders[i].books = nil
    end
    return folders, members
end

local function booksInGroup(mode, key, base)
    local books = fetchBoPage(base or { sort = "title" }, false) or {}
    local want = (key or ""):lower()
    if Store.isView(books) then
        local gs = books:groups(mode) or {}
        for i = 1, #gs do
            if gs[i].title:lower() == want then return books:groupView(gs[i]) or {} end
        end
        -- test52: renamed in BookOrbit since the list was saved: loose match, then diag
        local loose = want:gsub("[^%w]", "")
        for i = 1, #gs do
            if gs[i].title:lower():gsub("[^%w]", "") == loose then return books:groupView(gs[i]) or {} end
        end
        if O.cfg and O.cfg.diagnostics then O.logger.info(O.TAG, "diag: group drill found nothing:", mode, key, "groups", #gs) end
        return {}
    end
    local out = {}
    for _i, rec in ipairs(books) do
        for _j, k in ipairs(groupKeysFor(rec, mode)) do
            if k:lower() == want then
                out[#out + 1] = rec
                break
            end
        end
    end
    sortWith(out, GROUP_BOOK_ORDER[mode] or GROUP_BOOK_ORDER.series, function(a, b)
        local na = tonumber(a.series_index) or tonumber(a.series_num) or 1e9
        local nb = tonumber(b.series_index) or tonumber(b.series_num) or 1e9
        if na ~= nb then return na < nb end
        return tostring(a.title or ""):lower() < tostring(b.title or ""):lower()
    end)
    return out
end

-- test56: the libraries the shelves are showing, as a set of numbers; nil: all of
-- them. OrbitShelf's Library choice first, BookOrbit Tweaks' Library Filter while
-- none is picked there (the same reading as the catalog search in
-- orbitshelf_bocatalog.lua). A saved-list search stands on the whole saved list,
-- so without this it answers from libraries the shelves are not showing.
local function libraryWant()
    local mode, ids
    if O.libraryChoice then mode, ids = O.libraryChoice() end
    if mode == "custom" and type(ids) == "table" and #ids > 0 then
        local want = {}
        for _i, v in ipairs(ids) do want[tonumber(v) or -1] = true end
        return want
    end
    if mode then return nil end -- "all", or a custom pick of none: every library
    if Genres.tweaksOn and not Genres.tweaksOn() then return nil end
    local t = G_reader_settings and G_reader_settings:readSetting("bookorbit_tweaks")
    local id = type(t) == "table" and tonumber(t.library_filter_id)
    return id and { [id] = true } or nil
end

local SEARCH_MAX = 500 -- test 29: hits read from a list on disk (more: search for more)
-- BookOrbit search (Shelf > Search BookOrbit): BookOrbit's own search with Wi-Fi on,
-- otherwise the saved library list (title, authors, series, genres)
local function searchBookOrbit(query)
    query = tostring(query or "")
    -- test53 (TK: search with Wi-Fi off must never turn Wi-Fi on): server search only
    -- when Wi-Fi is already on; off = saved-list search below, no connect call anywhere
    local wifi = isWifiOn()
    if O.cfg and O.cfg.diagnostics then
        O.logger.info(O.TAG, "diag: bookshelf search:", query, "wifi", wifi and "on (server, saved fallback)" or "off (saved list only, no connect)")
    end
    if wifi then
        local items = fetchBoPage({ q = query, sort = "title" }, false)
        if Store.isView(items) and items:count() > 0 then return items end
        if type(items) == "table" and not Store.isView(items) and #items > 0 then return items end
    end
    local needle = query:lower()
    local out = {}
    -- test56: only the picked libraries' books (nil want: all); a book whose
    -- library is not known yet is left out, as the shelf filter leaves it out
    local want = libraryWant()
    local function inLibrary(id)
        return not want or want[(O.Libs and O.Libs.of and O.Libs.of(id)) or -1] == true
    end
    local lib = Genres.library()
    if Store.isView(lib) then
        -- test 29: a list on disk is searched by its catalog lines; only the hits are read
        local places = {}
        lib:lines(function(b)
            if not inLibrary(b.id) then return false end
            local hay = { b.title or "", b.series or "" }
            for _j, a in ipairs(b.authors) do hay[#hay + 1] = a end
            for _j, g in ipairs(Genres.of and Genres.of({ bookorbit_id = b.id }) or b.genres) do hay[#hay + 1] = g end
            if table.concat(hay, "\n"):lower():find(needle, 1, true) then places[#places + 1] = b.pos end
            return #places >= SEARCH_MAX
        end)
        local hits = lib:records(places, true)
        if O.cfg and O.cfg.diagnostics then
            O.logger.info(O.TAG, "diag: bookshelf search saved-list hits:", #hits, "wifi", wifi and "on" or "off",
                "library", want and "picked" or "all")
        end
        return hits
    end
    for _i, rec in ipairs(lib or {}) do
        local hay = { rec.title or "", rec.series or "" }
        for _j, a in ipairs(type(rec.authors) == "table" and rec.authors or {}) do hay[#hay + 1] = a end
        for _j, g in ipairs(Genres.of and Genres.of(rec) or {}) do hay[#hay + 1] = g end
        if inLibrary(rec.bookorbit_id)
                and table.concat(hay, "\n"):lower():find(needle, 1, true) then
            if not rec.filepath and rec.bookorbit_id then rec.filepath = "bookorbit://" .. rec.bookorbit_id end
            if rec.source_kind == nil then rec.source_kind = SOURCE_ID end
            out[#out + 1] = rec
        end
    end
    if O.cfg and O.cfg.diagnostics then
        O.logger.info(O.TAG, "diag: bookshelf search saved-list hits:", #out, "wifi", wifi and "on" or "off",
            "library", want and "picked" or "all")
    end
    return out
end

local function slice(items, offset, limit)
    offset = math.max(0, tonumber(offset) or 0)
    limit = tonumber(limit) or 50
    local total = #items
    local out = {}
    for i = offset + 1, math.min(offset + limit, total) do
        out[#out + 1] = items[i]
    end
    return out, total
end

-- Collections: from BookOrbit when Wi-Fi is on, else the list saved from the last
-- time, plus whatever the Side Panel has saved.
local COLLS_KEY = "orbitshelf_tweaks_collections"

-- Bulk Download: the full list behind each shelf the source serves, so holding a
-- book can list the rest of that shelf. Only a reference is kept (no copying).
-- Show (shelf editor): All Books, On Device or Not On Device. Folders with their
-- books (Spines) keep only the matching ones and go when none are left.
local function onDeviceFilter(source, items)
    local show = type(source) == "table" and source.show or nil
    if (show ~= "on_device" and show ~= "not_on_device") or type(items) ~= "table" then return items end
    local set = O.onDeviceIdSet and O.onDeviceIdSet() or {}
    local want = show == "on_device"
    local function match(rec) return (set[tonumber(rec.bookorbit_id) or -1] == true) == want end
    local out = {}
    for i = 1, #items do
        local rec = items[i]
        if type(rec) == "table" and rec.is_folder then
            if type(rec.books) == "table" then
                local kept = {}
                for j, b in ipairs(rec.books) do
                    if type(b) == "table" and match(b) then kept[#kept + 1] = b end
                end
                if #kept > 0 then
                    local copy = {}
                    for k, v in pairs(rec) do copy[k] = v end
                    copy.books = kept
                    out[#out + 1] = copy
                end
            else
                out[#out + 1] = rec
            end
        elseif type(rec) == "table" and match(rec) then
            out[#out + 1] = rec
        end
    end
    return out
end

-- 2.2.18 test 29: a list on disk (or its groups) hands over only the page asked for; a spine
-- shelf's "whole level" is cut to VIEW_WHOLE (the pieces around it, not the whole library)
local VIEW_WHOLE = 2000
-- test 34 (TK's log, Dec 16: the 2000 books / folders handed to a spine shelf took Bookshelf 35 s
-- (Recent) and 43 s (Authors) to draw, and every page flip asked for the same whole level again):
-- a whole-level ask (offset 0, a limit of 10,000 or more) gets SPINE_WHOLE (Settings file key
-- spine_whole_limit); a normal page keeps VIEW_WHOLE as its ceiling
local WHOLE_ASK = 10000
local SPINE_WHOLE = 150
local function wholeCap()
    return math.max(20, tonumber(O.cfg and O.cfg.spine_whole_limit) or SPINE_WHOLE)
end
-- test 35 (TK, Dec 16: every spine page showed the same books): a spine shelf's whole level
-- is handed over whole, as light records (orbitshelf_store.lua "Spine shelves"); groups as
-- every folder with its books (the same light records, shared). nil: not possible here.
-- test53 (TK Dec 28/29: ALL boxsets, every spine tappable; Bear: caps removed, ceiling
-- stated, what yields named). Bookshelf's spine contract is whole-level (fetch offset 0,
-- limit 1000000; it pages internally, no paged-spine hook), so the level is handed over
-- whole as LIGHT records only (shared refs, filepath/source_kind on every one) and heavy
-- prep (covers/details/read-state) stays page-window only in prepSpine.
-- Memory ceilings, explicit:
--  * Series / Authors: NO cap. Every folder (boxset) with every member, reachable by
--    paging; entries are ~one per book, same order as the flat library.
--  * Genres: SPINE_GENRE_ENTRY_CEILING member entries carried as spines (a book stands
--    in many genres: 37,848 entries seen Dec 17 for ~15k books, so this ceiling is above
--    TK's current library and nothing yields today). Past it, whole folders stand
--    face-out (never split, no member cut): the folder stays tappable and opening it
--    shows every member. What yields is spine runs past the ceiling, not members.
--  * Flat: SPINE_FLAT_CEILING is a soft ceiling: past it every spine is still handed
--    over (cutting a flat shelf would hide books with no folder to reach them by);
--    what yields is heavy prep / face-out covers beyond the visible page window.
-- Crossing either ceiling is logged unconditionally (not diagnostics-gated).
local SPINE_GENRE_ENTRY_CEILING = 40000
local SPINE_FLAT_CEILING = 20000
local building_msg
-- test 40 (Board 84): once per shelf and size; a page flip asks for the same whole level again
-- and that re-lay is quick (no popup then)
local building_seen = {}
local function buildingPopup(name, n)
    local key = tostring(name) .. "#" .. tostring(n or 0)
    if building_seen[key] then return end
    building_seen[key] = true
    if building_msg or require("device").screen_saver_mode then return end
    pcall(function()
        building_msg = require("ui/widget/infomessage"):new{
            text = T(_("Building %1… please wait"), name),
        }
        building_msg.onTapClose = function() return true end
        UIManager:show(building_msg)
        UIManager:forceRePaint()
        -- the shelf is laid out in this same turn: the popup goes once it's drawn
        UIManager:nextTick(function()
            UIManager:nextTick(function()
                if building_msg then UIManager:close(building_msg, "ui") building_msg = nil end
            end)
        end)
    end)
end
-- test 42 (Board 109/113; TK's log Dec 19 with the Bookshelf dev's fix-658 branch: Recent as
-- spines, all 14,801 books, laid out in 0.5 s, was 261 s): a Bookshelf that lays spines out
-- fast gets no cap and no "Show All?" ask. The branch still says 6.9.0, so the first big spine
-- level is timed instead: under 1 ms a book is fast. Kept per Bookshelf file (its date), so a
-- Bookshelf update is timed again; in koreader/settings/patches/orbitshelf/.
local bs_fast -- nil: not timed yet; true / false
local bs_key, bs_store
local function bsStore()
    if bs_store ~= nil then return bs_store or nil end
    bs_store = false
    pcall(function()
        local BW = require("lib/bookshelf_widget")
        local src = debug.getinfo(BW._rebuild or BW.new, "S").source or ""
        local at = O.lfs.attributes((src:gsub("^@", "")), "modification")
        bs_key = tostring(at or "?")
        local dir = require("datastorage"):getSettingsDir() .. "/patches"
        if O.lfs.attributes(dir, "mode") ~= "directory" then O.lfs.mkdir(dir) end
        dir = dir .. "/orbitshelf"
        if O.lfs.attributes(dir, "mode") ~= "directory" then O.lfs.mkdir(dir) end
        bs_store = require("luasettings"):open(dir .. "/bookshelf_speed.lua")
        local saved = bs_store:readSetting("spines")
        if type(saved) == "table" and saved.key == bs_key then bs_fast = saved.fast end
    end)
    return bs_store or nil
end
local function bookshelfFast()
    if bs_fast == nil then bsStore() end
    return bs_fast == true
end
O.bookshelfFast = bookshelfFast
local spine_timing -- { t0, n, name, cut } for the level handed over last
local function nowMs()
    local ok, time = pcall(require, "ui/time")
    if ok and time and time.now then return time.to_ms(time.now()) end
    return math.floor(os.clock() * 1000)
end
-- called when Bookshelf builds the footer of a spine page (orbitshelf_footer.lua): the
-- level is laid out by then
function O.spineLaidOut()
    local st = spine_timing
    spine_timing = nil
    if not st or bs_fast ~= nil then return end
    local ms = nowMs() - st.t0
    local fast = ms < st.n
    bs_fast = fast
    local store = bsStore()
    if store then pcall(function() store:saveSetting("spines", { key = bs_key, fast = fast }) store:flush() end) end
    if O.cfg and O.cfg.diagnostics then
        O.logger.info(O.TAG, string.format("diag: Bookshelf spine speed: %d books laid out in %d ms -> %s",
            st.n, ms, fast and "fast" or "slow (building popup on big levels; no members cut)"))
    end
end
local function spineWhole(items, name)
    local t0 = O.perfNow and O.perfNow()
    local out, L
    if items.is_groups then
        L = Store.light(items.v.dir)
        if not L then return nil end
        local list = L.list
        out = {}
        local entries = 0
        if items.with_books then
            for i = 1, #items.list do entries = entries + (tonumber(items.list[i].n) or 0) end
        end
        if entries >= 1000 and not bookshelfFast() then buildingPopup(name, entries) end
        if bs_fast == nil and entries >= 1000 then
            spine_timing = { t0 = nowMs(), n = entries, name = name }
        end
        -- genres only: entry ceiling (see above); series/authors uncapped
        local ceiling = items.mode == "genres" and SPINE_GENRE_ENTRY_CEILING or math.huge
        local carried, face_out, face_members = 0, 0, 0
        for i = 1, #items.list do
            local fo = folderOf(items, i, true)
            if fo and items.with_books then
                local places = Store.uncsv(items.list[i].places)
                if carried + #places <= ceiling then
                    local books = {}
                    for j = 1, #places do
                        local r = list[places[j]]
                        if r then books[#books + 1] = r end
                    end
                    fo.books = books
                    fo.first_book = books[1]
                    carried = carried + #books
                else
                    -- past the ceiling: whole folder face-out, members intact on open
                    face_out = face_out + 1
                    face_members = face_members + #places
                end
            end
            out[#out + 1] = fo
        end
        if face_out > 0 then
            O.logger.info(O.TAG, string.format(
                "spine ceiling: %s genres level %d folders, %d entries over ceiling %d: %d folders face-out (%d members reachable by opening the folder, none cut), %d entries as spines",
                tostring(name), #out, entries, ceiling, face_out, face_members, carried))
        elseif O.cfg and O.cfg.diagnostics then
            O.logger.info(O.TAG, string.format(
                "diag: spine level: %s %s %d folders, %d entries, all members as spines (ceiling %s)",
                tostring(name), tostring(items.mode), #out, entries,
                ceiling == math.huge and "none" or tostring(ceiling)))
        end
    else
        out, L = Store.lightAll(items)
        if not out then return nil end
        local n = #out
        if n >= 1000 and not bookshelfFast() then buildingPopup(name, n) end
        if bs_fast == nil and n >= 1000 then spine_timing = { t0 = nowMs(), n = n, name = name } end
        if n > SPINE_FLAT_CEILING then
            O.logger.info(O.TAG, string.format(
                "spine ceiling: %s flat level %d spines over soft ceiling %d: all handed over, heavy prep/face-out covers yield beyond the visible page window, no books cut",
                tostring(name), n, SPINE_FLAT_CEILING))
        elseif O.cfg and O.cfg.diagnostics then
            O.logger.info(O.TAG, string.format(
                "diag: spine level: %s flat %d spines, all handed over (soft ceiling %d)",
                tostring(name), n, SPINE_FLAT_CEILING))
        end
    end
    -- filepath/source_kind on EVERY light record in the level (cheap field sets only),
    -- so a spine past any prep window still taps/downloads; prepSpine's heavy work
    -- (covers, details, read state, on-device real-path swap) is page-window scoped
    for i = 1, #L.list do
        local r = L.list[i]
        if type(r) == "table" and r.bookorbit_id then
            if not r.filepath then r.filepath = "bookorbit://" .. r.bookorbit_id end
            if r.source_kind == nil then r.source_kind = SOURCE_ID end
        end
    end
    if O.prepSpine then O.prepSpine(L.list) end
    if t0 and O.perf then O.perf("shelf: spine whole level (" .. #out .. ")", t0) end
    -- Bear test61 audit: spine whole-level was the slowest path
    -- (2743 ms, series fetch 2763 ms, prepared 2445 ms at 11:10:31)
    -- and series counts disagreed by source (spine 1049 vs critter
    -- shelf 1051). Name size, mode, source and time on one line so
    -- the next log reconciles them; the spine bound itself is
    -- deferred, no risky rewrite here.
    if O.cfg and O.cfg.diagnostics then
        O.logger.info(O.TAG, string.format(
            "diag: spine whole level: name=%s mode=%s level=%d records=%d source=%s in %d ms",
            tostring(name), tostring(items.mode or "flat"), #out,
            type(L.list) == "table" and #L.list or -1,
            items.is_groups and "spine-groups" or "flat-list",
            t0 and O.perfNow and math.floor(O.perfNow() - t0) or -1))
    end
    -- test 42 (Board 118): kept (weakly: Bookshelf holds it) so a spine page can ask for its
    -- covers and the next page's
    O._spine_level = setmetatable({ out = out }, { __mode = "v" })
    return out
end
local function keepView(source, drill, items, offset, limit)
    local show = type(source) == "table" and source.show or nil
    if (show == "on_device" or show == "not_on_device") and not items.is_groups then
        local set = O.onDeviceIdSet and O.onDeviceIdSet() or {}
        local want = show == "on_device"
        items = items:filter(function(id) return (set[tonumber(id) or -1] == true) == want end)
    end
    if O.Bulk then pcall(O.Bulk.remember, source, drill, items) end
    offset = math.max(0, tonumber(offset) or 0)
    limit = tonumber(limit) or 50
    local whole_ask = offset == 0 and limit >= WHOLE_ASK
    if whole_ask and not (O.cfg and O.cfg.spine_whole_limit) then
        local name = type(source) == "table" and (source.label or source.name or source.title) or nil
        -- test 40 (Board 84: "Building the shelf… please wait"): the shelf's own name
        if not name then
            pcall(function()
                local BW = package.loaded["lib/bookshelf_widget"]
                local bw = type(BW) == "table" and BW.live or nil
                if bw and type(bw._chipLabel) == "function" then
                    local l = bw:_chipLabel()
                    if type(l) == "string" and l ~= "" then name = l end
                end
            end)
        end
        if not name and items.is_groups then
            name = ({ series = _("Series"), authors = _("Authors"), genres = _("Genres") })[items.mode]
        end
        local ok, out = pcall(spineWhole, items, name or _("the shelf"))
        if ok and out then
            if O.cfg and O.cfg.diagnostics then
                O.logger.info(O.TAG, string.format("diag: whole-level answer: all %d (light records)", #out))
            end
            return out, #out
        end
        if not ok and O.cfg and O.cfg.diagnostics then
            O.logger.info(O.TAG, "diag: whole-level answer failed: " .. tostring(out))
        end
    end
    limit = math.min(limit, whole_ask and wholeCap() or VIEW_WHOLE)
    local out, total = items:slice(offset, limit)
    if whole_ask and O.cfg and O.cfg.diagnostics then
        local function tag(r) return type(r) == "table" and tostring(r.bookorbit_id or r.title or r.text or "?") or "?" end
        O.logger.info(O.TAG, string.format("diag: whole-level answer: %d of %s (cap %d), first=%s last=%s",
            #out, tostring(total), limit, tag(out[1]), tag(out[#out])))
    end
    -- test 20 (TK): the covers of the page on screen first, then the next page's
    if O.BoCovers and O.BoCovers.wantNow and not items.is_groups then
        local want = {}
        local n = math.min(limit, 16)
        for i = 1, math.min(#out, n) do
            local r = out[i]
            if type(r) == "table" and r.bookorbit_id and not r.cover_image_path then want[#want + 1] = r end
        end
        if #want > 0 then pcall(O.BoCovers.wantNow, want) end
    end
    return out, total
end

local function keep(source, drill, items, offset, limit)
    if Store.isView(items) then return keepView(source, drill, items, offset, limit) end
    items = onDeviceFilter(source, items)
    -- test53: a spine whole-level ask on an in-memory list: filepath/source_kind on
    -- every book and folder member (cheap sets only; heavy prep stays page-window),
    -- so no spine is dead past a prep window and no boxset member is hidden
    if (tonumber(offset) or 0) == 0 and (tonumber(limit) or 0) >= WHOLE_ASK and type(items) == "table" then
        local function ensure(r)
            if type(r) == "table" and r.bookorbit_id then
                if not r.filepath then r.filepath = "bookorbit://" .. r.bookorbit_id end
                if r.source_kind == nil then r.source_kind = SOURCE_ID end
            end
        end
        for i = 1, #items do
            ensure(items[i])
            local books = type(items[i]) == "table" and items[i].books
            if type(books) == "table" then for j = 1, #books do ensure(books[j]) end end
        end
        if O.cfg and O.cfg.diagnostics then
            O.logger.info(O.TAG, "diag: spine whole level (in-memory):", #items, "records, filepath ensured on all")
        end
    end
    if O.Bulk and type(items) == "table" then
        pcall(O.Bulk.remember, source, drill, items)
    end
    -- test 20 (TK): the covers of the page on screen first, then the next page's (a spine
    -- shelf asks for the whole level: its first 16)
    if type(items) == "table" and O.BoCovers and O.BoCovers.wantNow then
        local from = math.max(0, tonumber(offset) or 0)
        local n = math.min(tonumber(limit) or 50, 16)
        local want = {}
        for i = from + 1, math.min(from + n * 2, from + 32, #items) do
            local r = items[i]
            if type(r) == "table" and not r.is_folder and r.bookorbit_id and not r.cover_image_path then
                want[#want + 1] = r
            end
        end
        if #want > 0 then pcall(O.BoCovers.wantNow, want) end
    end
    return slice(items, offset, limit)
end

local function fetchBoCollections()
    local client = boApiClient()
    if not client then return nil end
    local ok, body = pcall(function() return client:catalogSection("collections") end)
    if not ok or type(body) ~= "table" then
        logger.warn(TAG, "collections fetch failed -", ok and "no usable reply" or tostring(body))
        return nil
    end
    local out = {}
    for _i, e in ipairs(body.items or body.collections or body.entries or {}) do
        local id = type(e) == "table" and tonumber(e.id) or nil
        if id then out[#out + 1] = { id = id, title = e.title or e.name or tostring(id) } end
    end
    if #out > 0 and G_reader_settings then O.kept:saveSetting(COLLS_KEY, out) end
    return out
end

local function listCollections()
    local out, seen = {}, {}
    local function add(list)
        for _i, c in ipairs(type(list) == "table" and list or {}) do
            local id = type(c) == "table" and tonumber(c.id) or nil
            if id and not seen[id] then
                seen[id] = true
                out[#out + 1] = { id = id, title = c.title or tostring(id) }
            end
        end
    end
    if isWifiOn() then add(fetchBoCollections()) end
    add(O.kept:readSetting(COLLS_KEY))
    local okP, side = pcall(function() return package.loaded["simpleui_sidepanel_bo"] end)
    if okP and type(side) == "table" and type(side.collections) == "function" then
        local okC, colls = pcall(side.collections)
        if okC then add(colls) end
    end
    table.sort(out, function(a, b) return tostring(a.title):lower() < tostring(b.title):lower() end)
    return out
end

-- Smart scopes (BookOrbit's saved filters): the same way as collections, from
-- BookOrbit when Wi-Fi is on, else the list saved from the last time
local SCOPES_KEY = "orbitshelf_smart_scopes"

-- one of BookOrbit's catalog sections (smart-scopes, libraries) as { id, title }:
-- from BookOrbit with Wi-Fi on, else the list saved from the last time
local function listSection(section, save_key)
    local out, seen = {}, {}
    local function add(list)
        for _i, c in ipairs(type(list) == "table" and list or {}) do
            local id = type(c) == "table" and tonumber(c.id) or nil
            if id and not seen[id] then
                seen[id] = true
                out[#out + 1] = { id = id, title = c.title or c.name or tostring(id) }
            end
        end
    end
    if isWifiOn() then
        local client = boApiClient()
        local ok, body = pcall(function() return client and client:catalogSection(section) end)
        if ok and type(body) == "table" then
            local got = {}
            for _i, e in ipairs(body.items or body.entries or {}) do
                local id = type(e) == "table" and tonumber(e.id) or nil
                if id then got[#got + 1] = { id = id, title = e.title or e.name or tostring(id) } end
            end
            if #got > 0 then
                if section == "libraries" then O.Libs.setNames(got) else O.kept:saveSetting(save_key, got) end
            end
            add(got)
        elseif not ok then
            logger.warn(TAG, section .. " fetch failed -", tostring(body))
        end
    end
    add(O.kept:readSetting(save_key))
    table.sort(out, function(a, b) return tostring(a.title):lower() < tostring(b.title):lower() end)
    return out
end

local function listSmartScopes() return listSection("smart-scopes", SCOPES_KEY) end
local function listLibraries() return listSection("libraries", "orbitshelf_libraries") end

-- ---- Shelf names ------------------------------------------------------------------------
-- A BookOrbit shelf is named after its list (Authors, Recently added, the collection's
-- name …) while its name is still an automatic one, and follows the list when it's
-- changed. A name you typed is never touched. (Before 1.2.19 a new shelf was just
-- "BookOrbit", whatever it showed.)
local MODE_NAMES = {
    library = _("Library"),
    recently_added = _("Recently added"),
    recently_read = _("Recently read"),
    series = _("Series"),
    authors = _("Authors"),
    genres = _("Genres"),
    collection = _("Collection"),
    smart_scope = _("Smart Scope"),
    bo_library = _("Library"),
    queue = _("Queue"),
    up_next = _("Up Next"),
}

local function autoName(src)
    src = type(src) == "table" and src or {}
    local m = src.mode or "library"
    if m == "collection" and src.collection_title then return src.collection_title end
    if m == "smart_scope" and src.smart_scope_title then return src.smart_scope_title end
    if m == "bo_library" and src.library_title then return src.library_title end
    return MODE_NAMES[m] or _("BookOrbit")
end

-- a shelf name may start with an icon glyph and a space (Bookshelf keeps icons there)
local function splitIcon(label)
    local icon, rest = tostring(label or ""):match("^([\226-\244][\128-\191]+) (.*)$")
    if icon then return icon, rest end
    return nil, tostring(label or "")
end

local function isAutoName(label, src)
    local text = select(2, splitIcon(label))
    if text == "" or text == "New shelf" or text == "New chip" or text == _("BookOrbit") then return true end
    local okI, I18n = pcall(require, "lib/bookshelf_i18n")
    if okI and type(I18n) == "table" and type(I18n.gettext) == "function" and text == I18n.gettext("New shelf") then
        return true
    end
    for _m, n in pairs(MODE_NAMES) do
        if text == n or text == "BookOrbit · " .. n then return true end
    end
    return src ~= nil and text == autoName(src)
end

-- run change(target) on target.source; rename the shelf if its name was automatic
local function renameWith(target, change)
    local auto = isAutoName(target.label, target.source)
    change(target)
    if auto then
        local icon = splitIcon(target.label)
        target.label = (icon and icon .. " " or "") .. autoName(target.source)
    end
end

-- picking one of these clears the others' ids, so a shelf has one list
local function clearPicks(src)
    src.collection_id, src.collection_title = nil, nil
    src.smart_scope_id, src.smart_scope_title = nil, nil
    src.library_id, src.library_title = nil, nil
end

local function pickLibraryRaw(target, c)
    target.source = target.source or {}
    clearPicks(target.source)
    target.source.kind = SOURCE_ID
    target.source.mode = "bo_library"
    target.source.library_id = c.id
    target.source.library_title = c.title
end
local function pickLibrary(target, c)
    renameWith(target, function(t) pickLibraryRaw(t, c) end)
end

local function pickSmartScopeRaw(target, c)
    target.source = target.source or {}
    target.source.kind = SOURCE_ID
    target.source.mode = "smart_scope"
    target.source.library_id, target.source.library_title = nil, nil
    target.source.collection_id, target.source.collection_title = nil, nil
    target.source.smart_scope_id = c.id
    target.source.smart_scope_title = c.title
end
local function pickSmartScope(target, c)
    renameWith(target, function(t) pickSmartScopeRaw(t, c) end)
end

local function pickCollectionRaw(target, c)
    target.source = target.source or {}
    target.source.kind = SOURCE_ID
    target.source.mode = "collection"
    target.source.collection_id = c.id
    target.source.collection_title = c.title
    target.source.smart_scope_id, target.source.smart_scope_title = nil, nil
    target.source.library_id, target.source.library_title = nil, nil
    -- the shelf keeps its own title
end
local function pickCollection(target, c)
    renameWith(target, function(t) pickCollectionRaw(t, c) end)
end

local function setPickMode(draft, mode, label)
    renameWith(draft, function(d)
        d.source = d.source or {}
        d.source.kind = SOURCE_ID
        d.source.mode = mode
        clearPicks(d.source)
    end)
end

-- 1.3.1: the Queue shelf: queued books in queue order (from the saved library list,
-- no network of its own). 2.0.1: downloads only; a status waiting to be sent shows
-- on the book's covers and in Tools › OrbitShelf › Downloads (TK: a book stayed on the
-- shelf after Remove Queue because its status was still waiting)
local function queueItems()
    local Q = O.Queue
    if not Q then return {} end
    Q.prune()
    local lib = fetchBoPage({ sort = "title" }, false) or {}
    -- test 29: each queued book looked up (a list on disk isn't read whole for this)
    local function find(id)
        if Store.isView(lib) then return lib:find(id) end
        for _i, r in ipairs(lib) do
            if type(r) == "table" and tonumber(r.bookorbit_id) == id then return r end
        end
        return nil
    end
    local out, seen = {}, {}
    local downloads = Q.entries()
    for _i, e in ipairs(downloads) do
        local r = not seen[e.id] and (find(e.id) or (O.Lists and O.Lists.find(e.id)))
        if r then out[#out + 1] = r seen[e.id] = true end
    end
    return out
end

-- 1.3.17: the Up Next shelf: for every series you've started, the book after the
-- furthest one you've read or are reading. Started = Read / Skimmed / Reading /
-- Rereading in BookOrbit (or waiting in the Queue), or KOReader's own status for a
-- book on this Kobo, or opened on this Kobo (its history). A series with a book
-- missing its number, or two books with the same number, is skipped (never guessed).
-- Most recently read series first. From the saved library list: no network.
local UPNEXT_DONE = { read = true, skimmed = true, reading = true, rereading = true }
local KO_DONE = { complete = true, reading = true }
local upnext_memo -- { lib = <list>, gen = <queue/device key>, t = os.time(), items = {} }

local function upNextItems()
    local lib = fetchBoPage({ sort = "title" }, false) or {}
    local Q = O.Queue
    local on_device = O.onDeviceIdSet and O.onDeviceIdSet() or {}
    -- what changes the answer without changing the list: the queue and the device
    local gen = tostring(Q and Q.count and Q.count() or 0)
    for id in pairs(on_device) do gen = gen .. "," .. tostring(id) end
    -- kept a few seconds only: one shelf draw asks more than once, and a status
    -- changed in place on the same list must show on the next look
    local RH0 = package.loaded["readhistory"]
    gen = gen .. ":" .. tostring(RH0 and type(RH0.hist) == "table" and #RH0.hist or 0)
    if upnext_memo and upnext_memo.lib == lib and upnext_memo.gen == gen
            and os.time() - upnext_memo.t < (Store.isView(lib) and 300 or 5) then
        return upnext_memo.items
    end
    -- books opened on this Kobo: newest first, so their place is a "last read" time
    local opened = {}
    local RH = package.loaded["readhistory"]
    if RH and type(RH.hist) == "table" and O.bookIdForPath then
        for i, h in ipairs(RH.hist) do
            local id = type(h) == "table" and h.file and tonumber(O.bookIdForPath(h.file))
            if id and not opened[id] then opened[id] = tonumber(h.time) or (os.time() - i) end
        end
    end
    local function koStatus(id)
        if not on_device[id] then return nil end
        local path = O.liveBookPath and O.liveBookPath(id)
        if not path then return nil end
        local st
        pcall(function()
            local DocSettings = require("docsettings")
            if DocSettings.hasSidecarFile and not DocSettings:hasSidecarFile(path) then return end
            local summary = DocSettings:open(path):readSetting("summary")
            st = type(summary) == "table" and summary.status or nil
        end)
        return st
    end
    -- series -> its books
    -- (test 29: a list on disk gives its catalog lines: number, series, status, last read and
    -- its place; only the books picked are read from disk, at the end)
    local by_series = {}
    if Store.isView(lib) then
        lib:lines(function(b)
            if b.series ~= "" and b.id then
                local key = b.series:lower()
                by_series[key] = by_series[key] or {}
                table.insert(by_series[key], { bookorbit_id = b.id, series = b.series, series_index = b.series_index,
                    bookorbit_status = b.status, last_read_time = b.last, _pos = b.pos })
            end
        end)
    else
        for _i, r in ipairs(lib) do
            local name = type(r) == "table" and type(r.series) == "string" and r.series ~= "" and r.series
            if name and tonumber(r.bookorbit_id) then
                local key = name:lower()
                by_series[key] = by_series[key] or {}
                table.insert(by_series[key], r)
            end
        end
    end
    local picks = {}
    for _key, books in pairs(by_series) do
        local ok, seen = true, {}
        for _i, r in ipairs(books) do
            local n = tonumber(r.series_index)
            if not n or seen[n] then ok = false break end
            seen[n] = true
        end
        if ok and #books > 1 then
            table.sort(books, function(a, b) return tonumber(a.series_index) < tonumber(b.series_index) end)
            local furthest, last_t = nil, 0
            for i, r in ipairs(books) do
                local id = tonumber(r.bookorbit_id)
                local bo = (Q and Q.statusOf and Q.statusOf(id)) or r.bookorbit_status
                local started = UPNEXT_DONE[bo or ""] or opened[id] ~= nil
                if not started then
                    local ks = koStatus(id)
                    started = ks ~= nil and KO_DONE[ks] or false
                end
                if started then
                    furthest = i
                    last_t = math.max(last_t, tonumber(r.last_read_time) or 0, opened[id] or 0)
                end
            end
            local nxt = furthest and books[furthest + 1]
            if nxt then
                local nid = tonumber(nxt.bookorbit_id)
                local nbo = (Q and Q.statusOf and Q.statusOf(nid)) or nxt.bookorbit_status
                -- already finished out of order: nothing to suggest for this series
                if not (nbo == "read" or nbo == "skimmed" or koStatus(nid) == "complete") then
                    picks[#picks + 1] = { r = nxt, t = last_t }
                end
            end
        end
    end
    table.sort(picks, function(a, b)
        if a.t ~= b.t then return a.t > b.t end
        return tostring(a.r.series) < tostring(b.r.series)
    end)
    local items = {}
    for i, p in ipairs(picks) do items[i] = p.r end
    if Store.isView(lib) then
        local places = {}
        for i = 1, #items do places[i] = items[i]._pos end
        items = lib:records(places, true)
    end
    -- (test 29: kept longer for a list on disk, it reads its catalog: until it or the queue,
    -- the device or the history changes)
    upnext_memo = { lib = lib, gen = gen, t = os.time(), items = items }
    return items
end

local buildSpec
buildSpec = function()
    return {
        api = 1,
        -- Spines for BookOrbit shelves (Bookshelf 6.4, or its feat-588 test branch; older
        -- Bookshelf ignores it). A spine shelf asks for the whole level at once: fetch
        -- returns what's saved, covers and details arrive in the background and
        -- sourceChanged lays it out again. Spine colour comes from cover_image_path,
        -- thickness from page_count (Offline Library, or looked-up details).
        spines = true,
        label = function() return _("BookOrbit") end,
        available = function()
            return cfg.use_bookorbit and O.boActive() and bookOrbitSignedIn()
        end,
        remote_prefix = "bookorbit://",
        -- fetch mode: server-style paging + folder drill for Series/Authors/Genres
        picker = true,

        pick = function(draft, done)
            local dialog
            local function choose(mode, label)
                return {{
                    text = label,
                    callback = function()
                        UIManager:close(dialog)
                        setPickMode(draft, mode, label)
                        done()
                    end,
                }}
            end
            local buttons = {
                choose("library", _("BookOrbit · Library")),
                choose("recently_added", _("BookOrbit · Recently added")),
                choose("recently_read", _("BookOrbit · Recently read")),
                choose("series", _("BookOrbit · Series")),
                choose("authors", _("BookOrbit · Authors")),
                choose("genres", _("BookOrbit · Genres")),
                choose("queue", _("BookOrbit · Queue")),
                choose("up_next", _("BookOrbit · Up Next")),
                {{
                    text = _("Cancel"),
                    callback = function()
                        UIManager:close(dialog)
                        done(false)
                    end,
                }},
            }
            for i, c in ipairs(listCollections()) do
                if i > 20 then break end
                table.insert(buttons, #buttons, {{
                    text = T(_("Collection: %1"), c.title),
                    callback = function()
                        UIManager:close(dialog)
                        pickCollection(draft, c)
                        done()
                    end,
                }})
            end
            for i, c in ipairs(listSmartScopes()) do
                if i > 20 then break end
                table.insert(buttons, #buttons, {{
                    text = T(_("Smart Scope: %1"), c.title),
                    callback = function()
                        UIManager:close(dialog)
                        pickSmartScope(draft, c)
                        done()
                    end,
                }})
            end
            for i, c in ipairs(listLibraries()) do
                if i > 40 then break end
                table.insert(buttons, #buttons, {{
                    text = T(_("Library: %1"), c.title),
                    callback = function()
                        UIManager:close(dialog)
                        pickLibrary(draft, c)
                        done()
                    end,
                }})
            end
            dialog = O.dialog{ colour = "blue",
                title = _("BookOrbit shelf"),
                buttons = buttons,
            }
            UIManager:show(dialog)
        end,

        -- fetch mode: folders for series/authors/genres, flat lists otherwise
        fetch = function(source, drill, offset, limit)
            pcall(O.checkHooks)
            if O.whatsNew then pcall(O.whatsNew) end
            local mode = type(source) == "table" and source.mode or "library"
            if mode == "collection" and not (type(source) == "table" and source.collection_id) then
                logger.warn(TAG, "collection shelf has no collection id; edit the shelf and pick the collection again")
                return {}, 0
            end
            if mode == "bo_library" and not (type(source) == "table" and source.library_id) then
                O.problem("nolib", "library shelf has no library id; edit the shelf and pick it again")
                return {}, 0
            end
            if mode == "smart_scope" and not (type(source) == "table" and source.smart_scope_id) then
                O.problem("noscope", "smart scope shelf has no smart scope id; edit the shelf and pick it again")
                return {}, 0
            end
            if drill and drill.group == "search" then
                return keep(source, drill, searchBookOrbit(drill.key), offset, limit)
            end
            -- a spine shelf asks for the whole level at once (offset 0, a huge limit)
            local whole = (tonumber(offset) or 0) == 0 and (tonumber(limit) or 0) >= 10000
            local group_by = SCOPED[mode] and type(source) == "table" and GROUP_BY[source.group_by or ""]
                and source.group_by or nil
            if drill and (drill.group == "series" or drill.group == "authors" or drill.group == "genres") then
                local items = booksInGroup(drill.group, drill.key, group_by and modeParams(source) or nil)
                return keep(source, drill, items, offset, limit)
            end
            if group_by then
                local folders = groupFolders(group_by, modeParams(source), whole)
                if group_by == "genres" then
                    Genres.listen()
                    Genres.offer()
                end
                return keep(source, drill, folders, offset, limit)
            end
            if mode == "series" or mode == "authors" or mode == "genres" then
                local folders = groupFolders(mode, nil, whole)
                if mode == "genres" then
                    -- after the list is in, so the count is right
                    Genres.listen()
                    Genres.offer()
                end
                return keep(source, drill, folders, offset, limit)
            end
            if mode == "queue" then
                return keep(source, drill, queueItems(), offset, limit)
            end
            if mode == "up_next" then
                return keep(source, drill, upNextItems(), offset, limit)
            end
            local items = fetchBoPage(modeParams(source), false) or {}
            return keep(source, drill, items, offset, limit)
        end,

        open_folder = function(folder)
            if O.cfg and O.cfg.diagnostics then O.logger.info(O.TAG, "diag: spine/folder tap:", tostring(folder and folder.title), tostring(folder and folder.bookorbit_group), tostring(folder and folder.bookorbit_group_key), "books", tostring(folder and folder.books and #folder.books)) end
            if type(folder) ~= "table" then return nil end
            -- test52: Bookshelf may copy the folder and drop custom fields; parse filepath
            local grp, key = folder.bookorbit_group, folder.bookorbit_group_key
            if not grp and type(folder.filepath) == "string" then
                grp, key = folder.filepath:match("^bookorbit://nav/([^:]+):(.+)@[^@]*$")
                if not grp then grp, key = folder.filepath:match("^bookorbit://nav/([^:]+):(.+)$") end
            end
            return {
                label = folder.title or folder.label,
                group = grp,
                key = key or folder.title,
            }
        end,

        owns = function(book)
            return book and (book.is_bookorbit or book.source_kind == SOURCE_ID
                or (type(book.filepath) == "string" and book.filepath:match("^bookorbit://"))) and true or false
        end,

        open = function(book, ctx)
            -- test62: Bookshelf is the origin the Book Page names
            if not (type(ctx) == "table" and ctx.back_title) then
                local c = { back_title = "Bookshelf" }
                if type(ctx) == "table" then for k, v in pairs(ctx) do c[k] = v end end
                ctx = c
            end
            if not book or book.is_folder then return false end
            -- test63 (TK Dec 30): Bookshelf tap options. Cover Opens
            -- Book Page wins over Buttons Only; if the Book Page
            -- cannot show, current behaviour stands. Buttons Only
            -- alone swallows the tap so the book does not open by
            -- accident; its buttons are Bookshelf's own and still work.
            if cfg.bs_cover_bookpage and O.BookPage then
                local okP, shown = pcall(O.BookPage.show, book, ctx)
                if okP and shown then return true end
            elseif cfg.bs_buttons_only then
                return true
            end
            -- test53: Bookshelf may copy a spine and drop custom fields; the id is
            -- in the remote filepath, restore it so live/download still work
            if not book.bookorbit_id and type(book.filepath) == "string" then
                book.bookorbit_id = tonumber(book.filepath:match("^bookorbit://(%d+)$"))
            end
            local path = book.filepath
            if type(path) == "string" and not path:match("^bookorbit://")
                    and lfs.attributes(path, "mode") == "file" then
                return path
            end
            local live = liveBookPath(book.bookorbit_id)
            if live then return live end
            showNotOnDevice(book, ctx)
            return true
        end,

        -- long-press on a book that is not on the device: the quick menu, or with
        -- Hold A Book Opens: Book Page (1.3.3), the Book Page
        info = function(book, ctx)
            -- test62: Bookshelf is the origin the Book Page names
            if not (type(ctx) == "table" and ctx.back_title) then
                local c = { back_title = "Bookshelf" }
                if type(ctx) == "table" then for k, v in pairs(ctx) do c[k] = v end end
                ctx = c
            end
            if not book or book.is_folder then return false end
            if not book.bookorbit_id and type(book.filepath) == "string" then
                book.bookorbit_id = tonumber(book.filepath:match("^bookorbit://(%d+)$"))
            end
            local live = liveBookPath(book.bookorbit_id)
            if live then
                if ctx and type(ctx.open) == "function" then ctx.open(live) end
                return true
            end
            if cfg.hold_opens == "page" and O.BookPage and O.BookPage.show(book, ctx) then return true end
            showNotOnDevice(book, ctx)
            return true
        end,

        refresh = function(source, drill, done)
            if drill and drill.group then
                fetchBoPage({ sort = "title" }, true)
            else
                fetchBoPage(modeParams(source), true)
            end
            if type(done) == "function" then done() end
            pcall(O.Genres.afterRefresh)
        end,

        editor_rows = function(draft)
            local names = MODE_NAMES
            return {
                {{
                    text = function(d)
                        local m = type(d.source) == "table" and d.source.mode or "library"
                        if m == "collection" and type(d.source) == "table" and d.source.collection_title then
                            return T(_("List: Collection · %1"), d.source.collection_title)
                        end
                        if m == "smart_scope" and type(d.source) == "table" and d.source.smart_scope_title then
                            return T(_("List: Smart Scope · %1"), d.source.smart_scope_title)
                        end
                        if m == "bo_library" and type(d.source) == "table" and d.source.library_title then
                            return T(_("List: Library · %1"), d.source.library_title)
                        end
                        return T(_("List: %1"), names[m] or m)
                    end,
                    callback = function(d, done_row)
                        local dialog
                        local function go(m, label)
                            return {{
                                text = label,
                                callback = function()
                                    UIManager:close(dialog)
                                    renameWith(d, function(t)
                                        t.source = t.source or {}
                                        t.source.mode = m
                                        if m ~= "collection" then t.source.collection_id = nil t.source.collection_title = nil end
                                        if m ~= "smart_scope" then t.source.smart_scope_id = nil t.source.smart_scope_title = nil end
                                        if m ~= "bo_library" then t.source.library_id = nil t.source.library_title = nil end
                                        if not SCOPED[m] then t.source.group_by = nil end
                                    end)
                                    done_row()
                                end,
                            }}
                        end
                        local buttons = {
                            go("library", _("Library")),
                            go("recently_added", _("Recently added")),
                            go("recently_read", _("Recently read")),
                            go("series", _("Series")),
                            go("authors", _("Authors")),
                            go("genres", _("Genres")),
                        }
                        for i, c in ipairs(listCollections()) do
                            if i > 20 then break end
                            buttons[#buttons + 1] = {{
                                text = T(_("Collection: %1"), c.title),
                                callback = function()
                                    UIManager:close(dialog)
                                    pickCollection(d, c)
                                    done_row()
                                end,
                            }}
                        end
                        for i, c in ipairs(listSmartScopes()) do
                            if i > 20 then break end
                            buttons[#buttons + 1] = {{
                                text = T(_("Smart Scope: %1"), c.title),
                                callback = function()
                                    UIManager:close(dialog)
                                    pickSmartScope(d, c)
                                    done_row()
                                end,
                            }}
                        end
                        for i, c in ipairs(listLibraries()) do
                            if i > 40 then break end
                            buttons[#buttons + 1] = {{
                                text = T(_("Library: %1"), c.title),
                                callback = function()
                                    UIManager:close(dialog)
                                    pickLibrary(d, c)
                                    done_row()
                                end,
                            }}
                        end
                        buttons[#buttons + 1] = {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }}
                        dialog = O.dialog{ colour = "blue",
                            title = _("BookOrbit list"),
                            buttons = buttons,
                        }
                        UIManager:show(dialog)
                    end,
                }},
                -- Group By: only for a library, collection or smart scope shelf (off = flat list)
                {{
                    text = function(d)
                        local src = type(d.source) == "table" and d.source or {}
                        if not SCOPED[src.mode or ""] then return _("Group By: for Library / Collection lists") end
                        local gb = { series = _("Series"), authors = _("Authors"), genres = _("Genres") }
                        return T(_("Group By: %1"), gb[src.group_by or ""] or _("None"))
                    end,
                    callback = function(d, done_row)
                        local src = type(d.source) == "table" and d.source or {}
                        if not SCOPED[src.mode or ""] then
                            O.Genres.note(_("Pick a Library or Collection under List"))
                            return
                        end
                        local dialog
                        local function opt(value, label)
                            return {{
                                text = label,
                                callback = function()
                                    UIManager:close(dialog)
                                    d.source.group_by = value
                                    done_row()
                                end,
                            }}
                        end
                        dialog = O.dialog{ colour = "blue",
                            title = _("Group this list's books by"),
                            buttons = {
                                opt(nil, _("None (one list, A to Z)")),
                                opt("series", _("Series")),
                                opt("authors", _("Authors")),
                                opt("genres", _("Genres")),
                                {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }},
                            },
                        }
                        UIManager:show(dialog)
                    end,
                }},
                -- Show: every book, only the ones on the device, or only the ones not on it
                {{
                    text = function(d)
                        local src = type(d.source) == "table" and d.source or {}
                        local names = { on_device = _("On Device"), not_on_device = _("Not On Device") }
                        return T(_("Show: %1"), names[src.show or ""] or _("All Books"))
                    end,
                    callback = function(d, done_row)
                        local dialog
                        local function opt(value, label)
                            return {{
                                text = label,
                                callback = function()
                                    UIManager:close(dialog)
                                    d.source = d.source or {}
                                    d.source.show = value
                                    done_row()
                                end,
                            }}
                        end
                        dialog = O.dialog{ colour = "blue",
                            title = _("Show on this shelf"),
                            buttons = {
                                opt(nil, _("All Books")),
                                opt("on_device", _("On Device")),
                                opt("not_on_device", _("Not On Device")),
                                {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }},
                            },
                        }
                        UIManager:show(dialog)
                    end,
                }},
            }
        end,

        new_shelf = function(draft)
            draft.source = draft.source or {}
            draft.source.kind = SOURCE_ID
            draft.source.mode = draft.source.mode or "library"
            -- named after its list while the name is still the automatic one
            if isAutoName(draft.label) then
                local icon = splitIcon(draft.label)
                draft.label = (icon and icon .. " " or "") .. autoName(draft.source)
            end
        end,
    }
end

-- ---- Auto-rewrite stock Series / Authors / Genres / Recent / Latest chips ---------
-- When on, those chips' source becomes BookOrbit with the matching mode.
-- Previous sources are saved and restored when the toggle is turned off.

local STOCK_REWRITE = {
    series  = { mode = "series",         label = "BookOrbit · Series" },
    authors = { mode = "authors",        label = "BookOrbit · Authors" },
    genres  = { mode = "genres",         label = "BookOrbit · Genres" },
    recent  = { mode = "recently_read",  label = "BookOrbit · Recently read" },
    latest  = { mode = "recently_added", label = "BookOrbit · Recently added" },
}
local ORIG_TABS_KEY = "orbitshelf_tweaks_orig_tabs"

local function applyAutoRewrite()
    local ok, TabModel = pcall(require, "lib/bookshelf_tab_model")
    if not ok or type(TabModel) ~= "table" then return end
    local okS, SStore = pcall(require, "lib/bookshelf_settings_store")
    if not okS or type(SStore) ~= "table" then return end

    local tabs = SStore.read(TabModel.STORAGE_KEY or "tabs")
    if type(tabs) ~= "table" then
        if type(TabModel.load) == "function" then
            tabs = TabModel.load()
        elseif type(TabModel.get) == "function" then
            tabs = TabModel.get()
        end
    end
    if type(tabs) ~= "table" then return end

    if cfg.auto_rewrite_stock and cfg.use_bookorbit and O.boActive() then
        -- Save originals once
        if not O.kept:readSetting(ORIG_TABS_KEY) then
            local orig = {}
            for i, tab in ipairs(tabs) do
                if type(tab) == "table" and tab.id and STOCK_REWRITE[tab.id] then
                    orig[tab.id] = {
                        source = tab.source and { kind = tab.source.kind, mode = tab.source.mode, id = tab.source.id } or nil,
                        label = tab.label,
                    }
                end
            end
            O.kept:saveSetting(ORIG_TABS_KEY, orig)
        end
        local changed = false
        for _i, tab in ipairs(tabs) do
            local map = tab and tab.id and STOCK_REWRITE[tab.id]
            if map then
                local sk = tab.source and tab.source.kind
                if sk ~= SOURCE_ID or (tab.source and tab.source.mode) ~= map.mode then
                    tab.source = { kind = SOURCE_ID, mode = map.mode }
                    changed = true
                end
            end
        end
        if changed then
            SStore.save(TabModel.STORAGE_KEY or "tabs", tabs)
            logger.info(TAG, "auto-rewrite: stock chips -> BookOrbit")
        end
    else
        local orig = O.kept:readSetting(ORIG_TABS_KEY)
        if type(orig) == "table" then
            local changed = false
            for _i, tab in ipairs(tabs) do
                local o = tab and tab.id and orig[tab.id]
                if o and tab.source and tab.source.kind == SOURCE_ID then
                    tab.source = o.source or { kind = tab.id }
                    changed = true
                end
            end
            if changed then
                Store.save(TabModel.STORAGE_KEY or "tabs", tabs)
                logger.info(TAG, "auto-rewrite: restored stock chip sources")
            end
            O.kept:delSetting(ORIG_TABS_KEY)
        end
    end
end

-- Bookshelf's source list (lib/bookshelf_sources) is a module, there for the whole
-- session; bs:registerSource only hands over to it. Bookshelf loads before OrbitShelf,
-- so at start-up the source goes straight in, without waiting for Bookshelf's window
-- (before 1.2.18: retried on the next tick, then after 1 and 3 seconds). Without that
-- module (an older Bookshelf) the running Bookshelf is asked, as before.
local function sourceRegistry()
    local ok, Sources = pcall(require, "lib/bookshelf_sources")
    if ok and type(Sources) == "table" and type(Sources.register) == "function"
            and (tonumber(Sources.API) or 0) >= 1 then
        return Sources
    end
end

local function unregisterSource()
    local Sources = sourceRegistry()
    if Sources and type(Sources.unregister) == "function" then
        pcall(Sources.unregister, SOURCE_ID)
        return
    end
    local bs = getBookshelf()
    if bs and type(bs.unregisterSource) == "function" then
        pcall(bs.unregisterSource, bs, SOURCE_ID)
    end
end

local function registerSource(ui)
    if not cfg.use_bookorbit or not O.boActive() then
        unregisterSource()
        pcall(applyAutoRewrite)
        return false
    end
    local Sources = sourceRegistry()
    local bs = not Sources and getBookshelf(ui)
    if not (Sources or (bs and bs.registerSource and (bs.SOURCE_API or 0) >= 1)) then
        return false
    end
    local spec = buildSpec()
    O.buildSourceSpec = buildSpec
    local ok, why
    if Sources then
        ok, why = Sources.register(SOURCE_ID, spec)
    else
        ok, why = bs:registerSource(SOURCE_ID, spec)
    end
    if not ok then
        O.problem("register:" .. tostring(why), "Bookshelf refused the BookOrbit source:", why)
        return false
    end
    O.spec = spec
    O.source_via = Sources and "Bookshelf's source list" or "Bookshelf"
    pcall(applyAutoRewrite)
    return true
end


-- shared with the other files
-- Bookshelf's search goes to BookOrbit instead of the device library (setting
-- search_bookorbit): the results open like a folder of the BookOrbit source, so the
-- breadcrumb shows the query and back returns to where you were.
local function hookSearch()
    local ok, BW = pcall(require, "lib/bookshelf_widget")
    if not ok or type(BW) ~= "table" or BW._orbitshelf_search then return end
    BW._orbitshelf_search = true
    O.remember(BW, "_searchAndDrill")
    local orig = BW._searchAndDrill
    if type(orig) ~= "function" then return end
    BW._searchAndDrill = function(self, query, ...)
        if not (cfg.search_bookorbit and cfg.use_bookorbit and O.boActive() and bookOrbitSignedIn())
                or type(self._drillInto) ~= "function" then
            return orig(self, query, ...)
        end
        -- test53: entry only; searchBookOrbit decides server vs saved list and never
        -- connects with Wi-Fi off
        if cfg.diagnostics then
            logger.info(TAG, "diag: bookshelf search entry:", tostring(query),
                "wifi", isWifiOn() and "on" or "off (saved list, no connect)")
        end
        self:_drillInto{
            kind = "source_nav",
            label = T(_("BookOrbit: %1"), tostring(query)),
            payload = { source_kind = SOURCE_ID, drill = { group = "search", key = query, label = query } },
        }
    end
end
O.hookSearch = hookSearch

-- ---- Return To shelf ----------------------------------------------------------------
-- Bookshelf opens on (and comes back from a book to) the shelf you were last on. With
-- Return To set, it always shows that shelf instead. Bookshelf:show is the one door:
-- opening it, closing a book, and its reader parking all come through it. A new shelf
-- widget reads Bookshelf's saved active_chip; one already there gets the shelf set and
-- a single full rebuild from its own refresh (no second rebuild).

local function shelfList()
    local ok, TabModel = pcall(require, "lib/bookshelf_tab_model")
    local out = {}
    if not (ok and type(TabModel) == "table" and type(TabModel.getActive) == "function") then return out end
    local okA, tabs = pcall(TabModel.getActive)
    for _i, t in ipairs(okA and type(tabs) == "table" and tabs or {}) do
        if type(t) == "table" and t.id ~= nil then
            local label = tostring(t.label or t.id):gsub("^%s+", "")
            out[#out + 1] = { id = t.id, label = label }
        end
    end
    return out
end

local function shelfLabel(id)
    for _i, t in ipairs(shelfList()) do
        if t.id == id then return t.label end
    end
end

local function liveShelfWidget()
    for _i, e in ipairs(UIManager._window_stack or {}) do
        local w = e.widget
        if type(w) == "table" and type(w._selectChip) == "function" and type(w.softRefresh) == "function" then
            return w
        end
    end
end

local function applyReturnShelf()
    local id = cfg.return_shelf
    if not id or not shelfLabel(id) then return end -- off, or that shelf was removed
    local okS, BS = pcall(require, "lib/bookshelf_settings_store")
    if okS and type(BS) == "table" and type(BS.save) == "function" then pcall(BS.save, "active_chip", id) end
    local w = liveShelfWidget()
    if not w or w.chip == id then return end
    if type(w._markOpdsNav) == "function" then pcall(w._markOpdsNav, w) end
    w._drilldown_path = {}
    w.chip = id
    if O.goToItem then O.goToItem(w, 1) else w._cursor = 1 end
    if type(w._syncPageFromCursor) == "function" then pcall(w._syncPageFromCursor, w) end
    -- softRefresh (from show) does one full rebuild for this
    w._metadata_dirty_force_full_refresh = true
    w._tree_fresh = nil
end

local function hookReturnShelf()
    local bs = getBookshelf()
    local cls = type(bs) == "table" and getmetatable(bs)
    if type(cls) ~= "table" or type(cls.show) ~= "function" then return false end
    if cls._orbitshelf_return then return true end
    cls._orbitshelf_return = true
    O.remember(cls, "show")
    local orig = cls.show
    cls.show = function(self, ...)
        if cfg.return_shelf then pcall(applyReturnShelf) end
        return orig(self, ...)
    end
    O.arm()
    return true
end

O.shelfList = shelfList
O.autoShelfName = autoName
O.shelfLabel = shelfLabel
O.hookReturnShelf = hookReturnShelf

O.applyAutoRewrite = applyAutoRewrite
O.registerSource = registerSource
O.buildSourceSpec = buildSpec -- (test 29: for the test harness)
O.unregisterSource = unregisterSource
return O
