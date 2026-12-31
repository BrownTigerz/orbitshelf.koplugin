-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
-- Offline Library In BookOrbit: with the server out of reach, BookOrbit's own book lists are
-- built from OrbitShelf's saved lists. Nothing runs and nothing is hooked while it's off.
local O = require("orbitshelf_core")
local cfg, logger, TAG = O.cfg, O.logger, O.TAG

local ALLOWED = { q = true, libraryId = true, seriesId = true, series = true, author = true,
    sort = true, order = true, page = true, size = true, offset = true, buckets = true,
    readStatus = true, collectionId = true, smartScopeId = true, _orbit_multi = true,
    on_device_filter = true, not_on_device_filter = true, excludeIds = true }
local SORTS = { title = true, author = true, series = true, recently_added = true, recently_read = true }

local function active()
    return cfg.bookorbit_offline == true and cfg.offline_library == true
        and O.boActive()
end

local function diag(...)
    if cfg.diagnostics then logger.info(TAG, "diag: bo offline:", ...) end
end
-- test55: search entry/delegation and hook install are logged whether or not
-- diagnostics is on, so a Wi-Fi-on search can always be traced in the log
local function sdiag(...)
    logger.info(TAG, "diag: bo offline:", ...)
end
-- test55: a name is flagged only once its wrapper is actually in place, so a
-- retry (boot, catalog arriving late, menu toggle) can still wrap whatever
-- was missing last time instead of being blocked by an early flag
local function isWrapped(obj, name)
    local w = type(obj) == "table" and obj._orbitshelf_wrapped
    return type(w) == "table" and w[name] == true
end
local function markWrapped(obj, name)
    if type(obj) ~= "table" then return end
    if type(obj._orbitshelf_wrapped) ~= "table" then obj._orbitshelf_wrapped = {} end
    obj._orbitshelf_wrapped[name] = true
end

-- test58 revised (TK Dec 30): Home header search hit-area debug. A tap at
-- 991,134 produced no boardRun at all while 931,88 produced kind=search, so
-- boardRun logging alone cannot say why a tap missed: log the tap itself
-- (header band, right side where the search/menu/connect icons sit) with
-- coordinates, screen size, top windows and board age, then whether a
-- boardRun followed during that same tap dispatch.
-- test59 (TK + Bear audit item 5): the debug becomes the fix. Final-log
-- evidence: a search-icon tap (x 85%, y 5.5%, Wi-Fi off) reached boardRun
-- as kind=connect with the Offline pill tile (495,44 158x57) far from the
-- tap, and delegated as an explicit connect; other header taps produced
-- NO boardRun yet restore-wifi-async still turned the radio on outside
-- boardRun. So: (a) kind=connect/reconnect with a fresh tap in the search
-- zone outside the pill tile reroutes to search (own offline prompt with
-- Wi-Fi off, BookOrbit search with it on), a genuine pill tap inside the
-- tile still connects with no prompt; (b) a swallowed search-zone tap on
-- the board (no boardRun, no window change) opens the same search; (c) a
-- radio guard blocks restore/turn-on while a search/header context is
-- fresh, unless an explicit connect token or the reader's own menu/own
-- OrbitShelf feature is asking. No Wi-Fi prompt is ever shown.
local home_hit = { seq = 0, boardrun_n = 0, board_at = nil, last_tap = nil,
    guard_at = nil, explicit_at = nil, consumed_seq = 0, open_search = nil,
    catalog = setmetatable({}, { __mode = "v" }) }
-- the Home header search icon: about x 80-92% of the screen, y under 10%
local function searchZoneTap(tap)
    if type(tap) ~= "table" or not tap.sw or not tap.sh then return false end
    local xp, yp = tap.x * 100 / tap.sw, tap.y * 100 / tap.sh
    return xp >= 80 and xp <= 92 and yp < 10
end
local function radioOffNow()
    return O.isWifiOn ~= nil and O.isWifiOn() == false
end
-- a search/header context is live: radio-on needs an explicit connect
local function armSearchGuard(why)
    home_hit.guard_at = os.time()
    sdiag("radio guard armed:", why, "(no radio-on outside explicit connect for 180s)")
end
local function guardArmed()
    return home_hit.guard_at ~= nil and os.time() - home_hit.guard_at >= 0
        and os.time() - home_hit.guard_at <= 180
end
local function explicitFresh()
    local at = home_hit.explicit_at
    local cat = home_hit.catalog[1]
    if type(cat) == "table" and type(cat._orbitshelf_explicit_connect_at) == "number" then
        at = math.max(at or 0, cat._orbitshelf_explicit_connect_at)
    end
    return at ~= nil and os.time() - at >= 0 and os.time() - at <= 600
end
-- test59 radio guard (Bear fix 5): wrap NetworkMgr's radio-on entries.
-- Blocked only while a search/header context is fresh AND the radio is
-- off AND no explicit connect token is live. The reader's own swipe-menu
-- Wi-Fi toggle (a menu on top) and OrbitShelf's own explicit turn-on
-- features (catch-up, save watch, queue, menu buttons) always pass.
local function installRadioGuard()
    local okN, NM = pcall(require, "ui/network/manager")
    if not okN or type(NM) ~= "table" or NM._orbitshelf_radio_guard then return end
    NM._orbitshelf_radio_guard = true
    local function ownCaller()
        for i = 2, 8 do
            local info = debug.getinfo(i, "S")
            if not info then break end
            local src = tostring(info.source or "")
            if src:find("orbitshelf_catchup", 1, true)
                    or src:find("orbitshelf_watch", 1, true)
                    or src:find("orbitshelf_queue", 1, true)
                    or src:find("orbitshelf_menu", 1, true) then
                return src
            end
        end
        return nil
    end
    local function menuOnTop()
        local okU, UIManager = pcall(require, "ui/uimanager")
        local stack = okU and type(UIManager) == "table"
            and type(UIManager._window_stack) == "table" and UIManager._window_stack or {}
        local w = stack[#stack] and stack[#stack].widget
        local name = type(w) == "table" and tostring(w.name or w.title or ""):lower() or ""
        return name:find("menu", 1, true) ~= nil
    end
    for _i, name in ipairs({ "restoreWifiAsync", "turnOnWifi",
            "turnOnWifiAndWaitForConnection" }) do
        local orig = NM[name]
        if type(orig) == "function" then
            NM[name] = function(self, ...)
                if radioOffNow() and guardArmed() and not explicitFresh()
                        and not ownCaller() and not menuOnTop() then
                    local lt = home_hit.last_tap
                    sdiag("radio guard BLOCKED", name,
                        ": search/header context, no explicit connect; tap",
                        lt and ("#" .. lt.seq .. " " .. lt.x .. "," .. lt.y) or "none",
                        "guard_age", tostring(os.time() - home_hit.guard_at) .. "s",
                        "-> Wi-Fi left off, callback not run")
                    return false
                end
                if guardArmed() and radioOffNow() then
                    sdiag("radio guard allowed", name,
                        explicitFresh() and "(explicit connect token)"
                            or "(reader menu / own feature)")
                end
                return orig(self, ...)
            end
        end
    end
    sdiag("radio guard installed: restoreWifiAsync/turnOnWifi guarded in search/header context")
end
local function homeHitBoardSeen(self)
    home_hit.board_at = os.time()
    if type(self) == "table" then home_hit.catalog[1] = self end
end
local function dimenStr(d)
    if type(d) ~= "table" then return "-" end
    return string.format("%s,%s %sx%s", tostring(d.x), tostring(d.y),
        tostring(d.w), tostring(d.h))
end
local function widgetStr(w)
    if type(w) ~= "table" then return tostring(w) end
    local name = w.name or w.title or w.id or w._name or "?"
    return tostring(name) .. " [" .. dimenStr(w.dimen) .. "]"
end
local function installHomeHitDiag()
    local okU, UIManager = pcall(require, "ui/uimanager")
    if not okU or type(UIManager) ~= "table" then return end
    if UIManager._orbitshelf_home_hit_diag then return end
    local orig_send = UIManager.sendEvent
    if type(orig_send) ~= "function" then
        sdiag("home hit diag not installed: UIManager has no sendEvent")
        return
    end
    UIManager._orbitshelf_home_hit_diag = true
    installRadioGuard()
    UIManager.sendEvent = function(self, event, ...)
        local ges = type(event) == "table" and event.handler == "onGesture"
            and type(event.args) == "table" and event.args[1] or nil
        local pos = type(ges) == "table" and ges.ges == "tap" and ges.pos or nil
        if type(pos) ~= "table" or type(pos.x) ~= "number" or type(pos.y) ~= "number" then
            return orig_send(self, event, ...)
        end
        local sw, sh
        local okD, Device = pcall(require, "device")
        if okD and type(Device) == "table" and type(Device.screen) == "table" then
            local okW, w = pcall(Device.screen.getWidth, Device.screen)
            local okH, h = pcall(Device.screen.getHeight, Device.screen)
            if okW then sw = tonumber(w) end
            if okH then sh = tonumber(h) end
        end
        -- header band only: top 15% of the screen, right 40% (search icon
        -- area); a tap lower/left of that is not a header-search candidate
        if sh and pos.y > sh * 0.15 then return orig_send(self, event, ...) end
        if sw and pos.x < sw * 0.60 then return orig_send(self, event, ...) end
        if not sh and pos.y > 220 then return orig_send(self, event, ...) end
        home_hit.seq = home_hit.seq + 1
        local seq = home_hit.seq
        local before = home_hit.boardrun_n
        home_hit.last_tap = { seq = seq, x = pos.x, y = pos.y, at = os.time(),
            sw = sw, sh = sh }
        -- test59: a search-zone tap with the radio off arms the guard
        -- before dispatch, so a swallowed tap's restore-wifi is blocked
        if searchZoneTap(home_hit.last_tap) and radioOffNow() then
            -- newest intent wins: a search tap supersedes an older
            -- explicit-connect token for radio-guard purposes
            home_hit.explicit_at = nil
            armSearchGuard("header search-zone tap #" .. seq)
        end
        local stack = type(self._window_stack) == "table" and self._window_stack or {}
        local depth_before = #stack
        local top_before = stack[#stack] and stack[#stack].widget or nil
        local tops = {}
        for i = math.max(1, #stack - 2), #stack do
            local e = stack[i]
            tops[#tops + 1] = widgetStr(type(e) == "table" and e.widget or e)
        end
        local cat = home_hit.catalog[1]
        local ctx = type(cat) == "table" and type(cat.current_context) == "table"
            and cat.current_context.kind or "-"
        sdiag(string.format(
            "home hit tap #%d: x=%d y=%d screen=%sx%s x_pct=%s y_pct=%s wifi=%s board_age=%s ctx=%s top=[%s]",
            seq, pos.x, pos.y, tostring(sw or "?"), tostring(sh or "?"),
            sw and string.format("%.1f", pos.x * 100 / sw) or "?",
            sh and string.format("%.1f", pos.y * 100 / sh) or "?",
            O.isWifiOn and (O.isWifiOn() and "on" or "off") or "unknown",
            home_hit.board_at and tostring(os.time() - home_hit.board_at) .. "s" or "never",
            tostring(ctx), table.concat(tops, " | ")))
        local function pack(...) return { n = select("#", ...), ... } end
        local res = pack(orig_send(self, event, ...))
        if home_hit.boardrun_n > before then
            sdiag("home hit tap #" .. seq .. ": boardRun followed kind="
                .. tostring(home_hit.last_boardrun_kind or "-"))
        else
            sdiag("home hit tap #" .. seq
                .. ": NO boardRun during tap -> missed header hit area or swallowed above boardRun")
            -- test59 swallowed-tap reroute: search zone, board context,
            -- and the tap changed no window (nothing else claimed it):
            -- open search ourselves instead of leaving a dead icon whose
            -- only effect was restore-wifi turning the radio on
            local stack_after = type(self._window_stack) == "table"
                and self._window_stack or {}
            local top_after = stack_after[#stack_after]
                and stack_after[#stack_after].widget or nil
            local board_ctx = ctx == "dashboard" or ctx == "board"
                or ctx == "home" or (ctx == "-" and home_hit.board_at ~= nil
                    and os.time() - home_hit.board_at <= 600)
            if searchZoneTap(home_hit.last_tap) and board_ctx
                    and #stack_after == depth_before and top_after == top_before
                    and type(home_hit.open_search) == "function" then
                home_hit.consumed_seq = seq
                sdiag("home hit tap #" .. seq
                    .. ": reroute swallowed search-zone tap -> search, no connect")
                local okR, errR = pcall(home_hit.open_search,
                    "swallowed header tap #" .. seq)
                if not okR then
                    logger.warn(TAG, "BookOrbit header search reroute failed:", errR)
                end
            elseif searchZoneTap(home_hit.last_tap) then
                sdiag("home hit tap #" .. seq
                    .. ": search-zone tap not rerouted (ctx=" .. tostring(ctx)
                    .. " window_changed="
                    .. tostring(#stack_after ~= depth_before or top_after ~= top_before)
                    .. " handler=" .. tostring(type(home_hit.open_search)) .. ")")
            end
        end
        return unpack(res, 1, res.n)
    end
    sdiag("home hit diag installed: header-band tap coords + boardRun verdict + search reroute, no Wi-Fi prompt")
end

local shown, shown_n = {}, 0 -- book id -> saved record, for the books on the lists built here (capped)
local function shownPut(id, rec)
    id = tonumber(id)
    if not id or not rec then return end
    if not shown[id] then
        shown_n = shown_n + 1
        if shown_n > 512 then shown, shown_n = {}, 1 end
    end
    shown[id] = rec
end
-- a cover file that's there under its exact version, even when the cover
-- listing was built before it landed (a fresh listing is trusted for misses)
local function exactCover(id, cv)
    id = tonumber(id)
    if not id then return nil end
    local path = string.format("%s/cache/bookorbit/%d_%s.jpg",
        require("datastorage"):getDataDir(), id, tostring(cv ~= nil and cv ~= "" and cv or "0"))
    return O.lfs.attributes(path, "mode") == "file" and path or nil
end

local function lower(s) return type(s) == "string" and s:lower() or "" end

-- test61 (TK test60 page 5: Author A-Z online and offline showed
-- different books, offline had no letter rail): the server sorts by
-- author sort name (surname first); the saved records carry no
-- sort_name/author_sort field (checked: catalog lines and details
-- hold display names only), so the offline key is derived surname
-- first from the display name. "Last, First" is already surname
-- first; suffixes (Jr, Sr, II...) and name particles (van, von, de...)
-- stay with the surname. Tie-break: full name, then title, then the
-- saved place, so one author's books run in title order like online.
local AUTHOR_SUFFIX = { jr = true, sr = true, ii = true, iii = true,
    iv = true, v = true, md = true, phd = true, esq = true }
local AUTHOR_PARTICLE = { van = true, von = true, de = true, der = true,
    den = true, ten = true, le = true, la = true, di = true, du = true,
    bin = true, al = true, st = true }
local function authorSortKey(name)
    name = type(name) == "string" and name or ""
    local clean = name:gsub("^%s+", ""):gsub("%s+$", "")
    -- test62 (TK test61 log: "(ed), harlan ellison", "a, michener
    -- james"): role markers in parentheses/brackets are not a
    -- surname, wherever they sit; strip them before anything else
    clean = clean:gsub("%s*%b()%s*", " "):gsub("%s*%b[]%s*", " ")
        :gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
        :gsub("^,%s*", ""):gsub("%s*,$", "")
    -- test63 (TK revised8 pics, Bear sort audit HIGH): saved author
    -- strings carry series/format contamination after a spaced dash
    -- ("Harry Harrison - Bill, The Galactic Hero 01",
    -- "Greg Cox - (ebook by Undead)" -> "Greg Cox -"). The name is
    -- the part before the dash; a trailing dash token is not a
    -- surname. Hyphenated names have no spaces and are untouched.
    clean = clean:gsub("%s+%-%s+.*$", ""):gsub("%s+%-$", "")
        :gsub("^%s+", ""):gsub("%s+$", "")
    if clean == "" then return "\255" end -- no author sorts last, never first
    -- comma form is usually surname first, but the saved data has
    -- inverted initials ("A, Michener James"), suffixes after the
    -- comma ("John Smith, Jr" / "Smith, John, Jr"), and numeric
    -- contamination; normalise those instead of returning as-is
    local left, right = clean:match("^([^,]+),%s*(.+)$")
    if left then
        left = left:gsub("^%s+", ""):gsub("%s+$", "")
        right = right:gsub("^%s+", ""):gsub("%s+$", "")
            :gsub("%s+%-%s+.*$", ""):gsub("%s+%-$", "")
        -- trailing suffix segment: "Smith, John, Jr"
        local rmain, rsuffix = right:match("^(.+),%s*([^,]+)$")
        if rmain and AUTHOR_SUFFIX[lower(rsuffix):gsub("[^%a]", "")] then
            right = rmain
        end
        if AUTHOR_SUFFIX[lower(right):gsub("[^%a]", "")] then
            -- "John Smith, Jr": surname is the left's last word
            return authorSortKey(left)
        end
        local left_words = {}
        for w in left:gmatch("%S+") do left_words[#left_words + 1] = w end
        local right_words = {}
        for w in right:gmatch("%S+") do right_words[#right_words + 1] = w end
        local left_key = lower(left):gsub("[^%a%d]", "")
        if (#left_words == 1 and (#left_key == 1 or left_key:match("^%d+$")))
                and #right_words >= 2 then
            -- inverted initial / numeric: "A, Michener James"
            -- sorts under Michener, given James A
            local given = {}
            for i = 2, #right_words do given[#given + 1] = right_words[i] end
            if #left_key == 1 then given[#given + 1] = left end
            return lower(right_words[1]) .. ", " .. lower(table.concat(given, " "))
        end
        if left == "" then return authorSortKey(right) end
        -- drop trailing series/volume numbers from the surname side
        while #left_words > 1 and left_words[#left_words]:match("^%d+$") do
            left_words[#left_words] = nil
        end
        return lower(table.concat(left_words, " ")) .. ", " .. lower(right)
    end
    local words = {}
    for w in clean:gmatch("%S+") do words[#words + 1] = w end
    -- leading/trailing series or volume numbers are not a name
    while #words > 1 and words[1]:match("^%d+$") do table.remove(words, 1) end
    while #words > 1 and words[#words]:match("^%d+$") do words[#words] = nil end
    while #words > 1 and not words[#words]:match("[%a%d]") do
        words[#words] = nil
    end
    while #words > 1 and AUTHOR_SUFFIX[lower(words[#words]):gsub("[^%a]", "")] do
        words[#words] = nil
    end
    -- a trailing single-letter initial is not a surname either
    while #words > 2 and words[#words]:gsub("[^%a]", ""):len() == 1 do
        words[#words] = nil
    end
    if #words == 0 then return "\255" end
    if #words == 1 then return lower(words[1]) end
    local surname = words[#words]
    local given_end = #words - 1
    if given_end >= 1 and AUTHOR_PARTICLE[lower(words[given_end]):gsub("[^%a]", "")]
            and #words > 2 then
        surname = words[given_end] .. " " .. surname
        given_end = given_end - 1
    end
    local given = {}
    for i = 1, given_end do given[#given + 1] = words[i] end
    return lower(surname) .. ", " .. lower(table.concat(given, " "))
end
O._authorSortKey = authorSortKey -- test env + diag proof

-- test63: one shared title key for the offline list, its buckets and
-- the letter rail, matching the server's title_sort shape as far as
-- the saved data allows: leading article dropped, punctuation
-- ignored, number runs compared naturally ("THE 1,500..." sorts and
-- buckets under #, "(1/15)..." under #, "1st to Die" under #).
local function titleSortKey(title)
    local t = lower(type(title) == "string" and title or "")
    t = t:gsub("^[^%a%d]+", "")
    t = t:gsub("^the%s+", ""):gsub("^a%s+", ""):gsub("^an%s+", "")
    t = t:gsub("(%d),(%d)", "%1%2") -- 1,500 is one number, not 1 and 500
    t = t:gsub("[^%a%d]+", " ")
    t = t:gsub("%d+", function(n)
        return string.rep("0", math.max(0, 12 - #n)) .. n
    end)
    return (t:gsub("^%s+", ""):gsub("%s+$", ""))
end
O._titleSortKey = titleSortKey
-- the bucket/gutter letter of a shared key: A-Z, else #
local function letterOfKey(key)
    local c = tostring(key or ""):sub(1, 1):upper()
    return c:match("^[A-Z]$") and c or "#"
end
O._letterOfKey = letterOfKey

-- one saved list, on disk or in memory. scan(fn) goes through it by its catalog lines, in title
-- order, with one table used again for every book (test 48, TK's log Dec 26: reading every
-- record for one page took KOReader from 190 to 229 MB, and it never came back): b.i its place in
-- the list, b.id, b.title, b.authors (joined by SEP), b.series, b.number, b.status, b.pct
local SEP = "\31"
local function source(key)
    -- test60: prefer the offline list only when it covers the active
    -- Library (nil active = all); a wrong-scope list is never the
    -- source, and a temp-cache list (no saved details) older than
    -- LIST_TTL is expired at serve time. Recently Added may be
    -- derived from a complete small title list; a big title list
    -- without its newest-first order does not pretend to be Recent.
    local scope = O.listFilterNow and O.listFilterNow() or "all"
    local Store = require("orbitshelf_store")
    local best, best_rank, best_t, best_derive = nil, -1, -1, false
    local seen = {}
    local function consider(e)
        if type(e) ~= "table" or seen[e] then return end
        seen[e] = true
        if O.scopeCovers and not O.scopeCovers(e, scope) then return end
        if O.tempExpired and O.tempExpired(e) then return end
        local rank, derive = 0, false
        if key == "sort=recently_added" then
            if Store.isBig(e) and e.order == "r" then rank = 2
            elseif type(e.items) == "table" and #e.items > 0
                    and #e.items >= (tonumber(e.total) or 0) then
                rank = 1
                -- the Recently Added entry itself is already in order;
                -- a title/offline small list is derived below
                derive = e ~= O.page_cache[key]
            else return end
        elseif Store.isBig(e) and e.order == "r" then
            return -- title order asked, newest-first list is not it
        else
            rank = 1
        end
        local t = tonumber(e.full_t) or tonumber(e.t) or 0
        if rank > best_rank or (rank == best_rank and t > best_t) then
            best, best_rank, best_t, best_derive = e, rank, t, derive
        end
    end
    if O.cfg.offline_library then consider(O.page_cache[O.OFF_KEY]) end
    consider(O.page_cache[key])
    if key == "sort=recently_added" then consider(O.page_cache["sort=title"]) end
    local e = best
    if type(e) ~= "table" then return nil end
    local exact = O.scopeMatches and O.scopeMatches(e, scope) or false
    if Store.isBig(e) then
        if O.lfs.attributes(e.dir, "mode") ~= "directory" then return nil end
        local v = Store.view(e)
        if not v then return nil end
        local newest = e.order == "r"
        return { t = e.t, n = v:count(), sig = e.dir .. tostring(e.sig), view = v, newest = newest,
            exact = exact, libs = e.libs, scope = scope,
            page = function(i) return v:at(i) end,
            scan = function(fn)
                local b, notes = {}, Store.patches or {}
                v:scan(function(pos, id, _cv, title, authors, series, number, _added, status, pct)
                    b.i = newest and v:pos(id) or pos
                    b.id, b.title, b.authors, b.series, b.number = id, title, authors, series, number
                    b.status, b.pct = status, pct
                    local p = notes[id]
                    if p then
                        if p.bookorbit_status ~= nil then b.status = p.bookorbit_status or "" end
                        if p.bookorbit_pct ~= nil then b.pct = p.bookorbit_pct or "" end
                    end
                    if b.i then fn(b) end
                end)
            end }
    end
    if type(e.items) ~= "table" or #e.items == 0 then return nil end
    -- a list still in memory that was never fetched whole isn't the library
    if #e.items < (tonumber(e.total) or 0) then return nil end
    local items = e.items
    local derived = false
    if key == "sort=recently_added" and best_derive then
        -- derive newest-first from the complete small title list,
        -- only when every book carries its added date
        local sorted, dated = {}, 0
        for i = 1, #items do
            sorted[i] = items[i]
            if tonumber(items[i].added_time) then dated = dated + 1 end
        end
        if dated < #items then return nil end
        table.sort(sorted, function(a, b)
            local ta, tb = tonumber(a.added_time), tonumber(b.added_time)
            if ta ~= tb then return ta > tb end
            return (tonumber(a.bookorbit_id) or 0) > (tonumber(b.bookorbit_id) or 0)
        end)
        items, derived = sorted, true
    end
    return { t = e.t, n = #items,
        sig = tostring(e.t) .. ":" .. #items .. (derived and ":recent-derived" or ""),
        newest = key == "sort=recently_added", exact = exact, libs = e.libs, scope = scope,
        page = function(i) return items[i] end,
        scan = function(fn)
            local b = {}
            for i = 1, #items do
                local r = items[i]
                b.i, b.id, b.title = i, tonumber(r.bookorbit_id), r.title or ""
                if type(r.authors) == "table" and #r.authors > 0 then
                    local names = {}
                    for _j, a in ipairs(r.authors) do
                        local n = type(a) == "table" and a.name or a
                        if type(n) == "string" and n ~= "" then names[#names + 1] = n end
                    end
                    b.authors = table.concat(names, SEP)
                elseif type(r.author) == "string" then
                    b.authors = r.author
                else
                    b.authors = ""
                end
                b.series, b.number = r.series or "", r.series_index
                b.status, b.pct = r.bookorbit_status or "", r.bookorbit_pct or ""
                if b.id then fn(b) end
            end
        end }
end

local function wantedName(value, title)
    if value == nil then return nil end
    if type(value) == "string" and not tonumber(value) then return lower(value) end
    return lower(title)
end

local function hasAuthor(b, name)
    return (SEP .. lower(b.authors) .. SEP):find(SEP .. name .. SEP, 1, true) ~= nil
end

-- where a book stands, as BookOrbit says it (one table used again)
local st_book = {}
local function stateOf(ListData, status, pct)
    st_book.readStatus = status ~= "" and status or nil
    local p = tonumber(pct)
    st_book.progressPercentage = p and p * 100 or nil
    return ListData.stateOf(st_book)
end

local function connected() return require("ui/network/manager"):isConnected() end
-- test54 invariant (TK Dec 29: BookOrbit search offline turned Wi-Fi on):
-- Wi-Fi radio off OR not connected => saved lists only, NEVER BookOrbit's
-- original search/load path (it asks to connect). Zero hits is an answer.
local function wifiOff()
    local on = O.isWifiOn and O.isWifiOn()
    return on == false or not connected()
end
-- test64b (0.2b, online/offline truth): a saved list may answer with
-- Wi-Fi on (test63, same order online and offline), but it must not
-- present as offline then. answered_here/device_books are BookOrbit's
-- offline-presentation markers (Offline pill/band, "on this device"),
-- so they ride only when Wi-Fi is really off/not connected; online the
-- list is a normal BookOrbit list (toolbar, real pill, original detail
-- page on tap) whose page happened to come from the saved lists.
-- Provenance stays in orbitshelf_saved; the prefetch guard below stops
-- BookOrbit fetching the next page from the server behind a saved page.
local function savedOpts(device_books, extra)
    local off = wifiOff()
    local o = { orbitshelf = true, orbitshelf_saved = true,
        list_offline = off or nil }
    if off then
        o.answered_here, o.device_books = true, device_books
    end
    if extra then for k, v in pairs(extra) do o[k] = v end end
    return o
end
-- the same truth on a list context BookOrbit already built (its own
-- offline list, or a saved answer from before Wi-Fi changed): sync the
-- offline markers to the real Wi-Fi state before a redraw/header, so
-- the pill never claims Offline on Wi-Fi (or online with Wi-Fi off).
local LIST_KIND = { books = true, reading = true, authors = true,
    series = true, search = true, shelves = true, section = true,
    authorpage = true, seriespage = true }
local function truthContext(ctx)
    if type(ctx) ~= "table" then return end
    if ctx.kind == "dashboard" or ctx.kind == "board" or ctx.kind == "home"
            or ctx.kind == "detail" then return end
    if not (LIST_KIND[ctx.kind] or ctx.orbitshelf or ctx.orbitshelf_saved
            or ctx.answered_here or ctx.list_offline) then return end
    local off = wifiOff()
    if (ctx.list_offline == true) ~= off then
        diag("list truth: list_offline", tostring(ctx.list_offline), "->",
            off and "true (Wi-Fi off)" or "nil (Wi-Fi on)", "kind", tostring(ctx.kind))
    end
    ctx.list_offline = off or nil
    if ctx.orbitshelf or ctx.orbitshelf_saved or ctx.answered_here then
        ctx.orbitshelf_saved = true
        ctx.answered_here = off or nil
        if off then ctx.device_books = ctx.device_books or ctx.total
        else ctx.device_books = nil end
    end
    if type(ctx.offline) == "boolean" then ctx.offline = off or nil end
end
-- a search or Device-filtered list: the entries the test55 invariant covers
local function searchParams(q)
    return type(q) == "table" and ((q.q ~= nil and q.q ~= "")
        or q.on_device_filter or q.not_on_device_filter) and true or false
end
local function searchDiag(entry, text, scope, decision)
    sdiag("search entry:", entry, tostring(text or ""), "scope", tostring(scope or "-"),
        "wifi", (O.isWifiOn and O.isWifiOn()) and "on" or "off",
        "connected", connected() and "yes" or "no",
        "active", active() and "yes" or "no", "->", decision or "saved list, no connect")
end

local function toItem(rec)
    local formats, seen = {}, {}
    for _i, f in ipairs(type(rec.files) == "table" and rec.files or {}) do
        if f.fmt and not seen[f.fmt] then
            seen[f.fmt] = true
            formats[#formats + 1] = f.fmt
        end
    end
    if #formats == 0 and rec.fmt then formats[1] = rec.fmt end
    local status = rec.bookorbit_status
    -- test 48: the saved cover by the version in its own name, so BookOrbit finds the file; none
    -- saved and Wi-Fi on: BookOrbit fetches it for the page you're looking at (TK Dec 25)
    local path = exactCover(rec.bookorbit_id, rec.bookorbit_cv)
        or O.coverPathFor(rec.bookorbit_id, rec.bookorbit_cv)
    local ask = not path and connected() and not (O.Offline and O.Offline.noCover(rec.bookorbit_id))
    -- test61: author names always present in offline items (the grid
    -- caption and the placeholder cover both read them); a record
    -- with only the single author field, or table-shaped authors,
    -- still yields plain names
    local authors = {}
    for _i, a in ipairs(type(rec.authors) == "table" and rec.authors or {}) do
        local n = type(a) == "table" and a.name or a
        if type(n) == "string" and n ~= "" then authors[#authors + 1] = n end
    end
    if #authors == 0 and type(rec.author) == "string" and rec.author ~= "" then
        authors[1] = rec.author
    end
    -- test61 placeholder covers (TK: "can we put placeholder covers
    -- for ones that don't have one"): no saved cover and none coming
    -- (server has none, or Wi-Fi off) is marked, so the cover hook
    -- draws the clean title+author placeholder instead of a blank
    -- quiet box. Reasons are counted for Diagnostics.
    local placeholder = nil
    if not path and not ask then
        placeholder = (O.Offline and O.Offline.noCover(rec.bookorbit_id))
            and "no-cover-on-server" or "not-saved-offline"
        O._placeholder_counts = O._placeholder_counts or {}
        O._placeholder_counts[placeholder] = (O._placeholder_counts[placeholder] or 0) + 1
    end
    return {
        id = tonumber(rec.bookorbit_id),
        title = rec.title,
        authors = authors,
        orbit_placeholder = placeholder,
        seriesName = rec.series ~= "" and rec.series or nil,
        seriesIndex = rec.series_index,
        readStatus = status ~= "" and status or nil,
        progressPercentage = rec.bookorbit_pct and rec.bookorbit_pct * 100 or nil,
        formats = #formats > 0 and formats or nil,
        updatedAt = path and path:match("_(%d+)%.jpg$") or rec.bookorbit_cv,
        -- BookOrbit's Recently Added month labels read this; without a real date they
        -- read updatedAt (our cover version) and crash
        addedAt = os.date("!%Y-%m-%dT%H:%M:%S", math.max(0, math.floor(tonumber(rec.added_time) or 0))),
        hasCover = path ~= nil or ask or false,
    }
end

-- ---- collections: who is in which, asked for while Wi-Fi is on -----------------------------

local COLLECTION_MAX = 3000 -- books over all collections (30 requests)
local coll, coll_busy, coll_busy_at, coll_gen = nil, false, 0, 0 -- { t, account, libraries = { { id, name } }, list, scopes = { { id, name, books } } }

local function collFile()
    return require("datastorage"):getSettingsDir() .. "/orbitshelf/bo_collections.lua"
end

local function account(client)
    local ok, key = pcall(function() return require("bookorbit_delivery").key(client) end)
    return ok and tostring(key) or ""
end

local function savedCollections(client)
    if not coll then
        local ok, data = pcall(function()
            return require("luasettings"):open(collFile()):readSetting("collections")
        end)
        coll = ok and type(data) == "table" and data or nil
    end
    if coll and coll.account == account(client) then return coll end
end

-- runs in BookOrbit's helper process. libraryId = "": every library, whatever is picked
local function fetchShelves(client, section, key)
    local body, err = client:catalogSection(section)
    if type(body) ~= "table" or type(body.items) ~= "table" then return nil, err or "bad response" end
    local list, count = {}, 0
    for _i, entry in ipairs(body.items) do
        local id = tonumber(entry.id)
        if id then
            local books, page, more = {}, 1, true
            while more and count < COLLECTION_MAX do
                local res, why = client:catalogBooks({ [key] = id, libraryId = "",
                    sort = "title", page = page, size = 100 })
                if type(res) ~= "table" or type(res.items) ~= "table" then return nil, why or "bad response" end
                for _j, book in ipairs(res.items) do
                    books[#books + 1] = tonumber(book.id)
                    count = count + 1
                end
                more = res.hasNext == true and #res.items > 0
                page = page + 1
            end
            list[#list + 1] = { id = id, name = entry.title, books = books }
        end
    end
    return list
end

local function fetchCollections(client)
    local list, err = fetchShelves(client, "collections", "collectionId")
    if not list then return nil, err end
    local scopes = fetchShelves(client, "smart-scopes", "smartScopeId")
    local libraries = {}
    local libs = client:catalogSection("libraries")
    for _i, entry in ipairs(type(libs) == "table" and libs.items or {}) do
        if tonumber(entry.id) then libraries[#libraries + 1] = { id = tonumber(entry.id), name = entry.title } end
    end
    return { list = list, libraries = libraries, scopes = scopes }
end

-- at most once an hour, only while Wi-Fi is already on
local function saveCollections()
    -- honest dedupe: a worker that never calls back must not wedge this for
    -- the rest of the session; say so, time it out, and let a retry run
    if coll_busy and os.time() - coll_busy_at > 180 then
        sdiag("collections save timed out after", os.time() - coll_busy_at, "s; allowing a retry")
        coll_busy = false
    end
    if coll_busy then
        diag("collections save deduped: already running for", os.time() - coll_busy_at, "s")
        return
    end
    if not active() or not require("ui/network/manager"):isConnected()
            or type(O.runWorker) ~= "function" then return end
    local client = O.boApiClient and O.boApiClient()
    if not client then return end
    local have = savedCollections(client)
    if have and have.scopes and os.time() - (have.t or 0) < 3600 then return end
    coll_busy, coll_busy_at = true, os.time()
    coll_gen = coll_gen + 1
    local gen = coll_gen
    O.runWorker(client, function() return fetchCollections(client) end, function(body)
        if gen ~= coll_gen then
            diag("collections save: stale worker result ignored")
            return
        end
        coll_busy = false
        if type(body) ~= "table" or type(body.list) ~= "table" then
            diag("collections not saved")
            return
        end
        local ok, err = pcall(function()
            coll = { t = os.time(), account = account(client), list = body.list, libraries = body.libraries,
                scopes = body.scopes }
            local file = require("luasettings"):open(collFile())
            file:saveSetting("collections", coll)
            file:flush()
        end)
        if ok then diag("collections saved:", #body.list, "smart scopes:", body.scopes and #body.scopes or "failed")
        else logger.warn(TAG, "BookOrbit offline collections failed:", err) end
    end)
end
O.saveBoCollections = saveCollections

local function membersOf(catalog, id, key)
    local data = savedCollections(catalog.client)
    for _i, c in ipairs(data and data[key] or {}) do
        if c.id == id then
            local set = {}
            for _j, book in ipairs(c.books or {}) do set[book] = true end
            return set, data.t
        end
    end
end

-- what was read lately, newest first, from the saved Home and this device's own reading:
-- id -> { n = place, status = }
local function recentBooks(catalog)
    local map, ids = {}, {}
    local ok, err = pcall(function()
        local cached = catalog:dashboardCache() or {}
        local list = cached.continueReading
        if type(catalog.deviceContinueReading) == "function" then
            list = catalog:deviceContinueReading(list, tonumber(cached.savedAt) or 0)
        end
        for n, book in ipairs(list or {}) do
            local id = tonumber(book.id)
            if id then
                map[id] = { n = n, status = book.readStatus }
                ids[#ids + 1] = id .. "=" .. tostring(book.readStatus)
            end
        end
    end)
    if not ok then diag("recent books not read:", tostring(err)) end
    return { map = map, sig = table.concat(ids, ",") }
end

-- what a list needs beyond the saved list itself
local function extraFor(catalog, q)
    local x = {}
    if q.sort == "recently_read" or q.readStatus then x.recent = recentBooks(catalog) end
    if q.on_device_filter or q.not_on_device_filter then
        -- test54: Device tab answered from the merged on-device set (state +
        -- sidepanel + manifest + saved + history-resolved), not BookOrbit's
        -- native map alone (Device showed 2, History 7)
        x.device = O.onDeviceIdSet and O.onDeviceIdSet() or {}
        -- order-independent signature: pairs() order must not change it
        local n, h, h2 = 0, 0, 0
        for id in pairs(x.device) do
            local v = tonumber(id) or 0
            n = n + 1
            h = (h + v) % 4294967296
            h2 = (h2 + (v % 1000003) * (v % 1000003)) % 4294967296
        end
        x.device_sig = n .. ":" .. h .. ":" .. h2
    end
    if q.collectionId then
        x.members, x.members_t = membersOf(catalog, tonumber(q.collectionId), "list")
    elseif q.smartScopeId then
        x.members, x.members_t = membersOf(catalog, tonumber(q.smartScopeId), "scopes")
    end
    return x
end

local last -- the last filtered list, so a page turn doesn't walk the library again

-- The libraries to show, as "1" or "1,4"; nil: all. OrbitShelf's Library choice first,
-- BookOrbit Tweaks' Library Filter while none is picked there
local function activeLibrary()
    local mode, ids
    if O.libraryChoice then mode, ids = O.libraryChoice() end
    if mode == "custom" and #ids > 0 then return table.concat(ids, ",") end
    if mode then return nil end
    local G = O.Genres
    if G and G.tweaksOn and not G.tweaksOn() then return nil end
    local t = G_reader_settings and G_reader_settings:readSetting("bookorbit_tweaks")
    local id = type(t) == "table" and tonumber(t.library_filter_id)
    return id and tostring(id) or nil
end

-- one library's books only (the saved list in use is already the picked Library's)
local function inLibrary(id, lib)
    if not lib then return true end
    local mine = tostring(O.Libs.of(id))
    for one in tostring(lib):gmatch("[^,]+") do if mine == one then return true end end
    return false
end

-- title, author or series holds the typed text
local function matches(b, needle)
    return lower(b.title):find(needle, 1, true) ~= nil or lower(b.series):find(needle, 1, true) ~= nil
        or lower(b.authors):find(needle, 1, true) ~= nil
end

-- the list as a whole: how many authors and series, and where each letter starts. Read once per
-- list and kept with OrbitShelf's notes, so Home and the A-Z strip don't walk the library
local COUNTS_KEY = "orbitshelf_bo_counts"
local counts -- revised (Bear HIGH): a small map by signature, not one slot
local counts_clock = 0 -- LRU stamps; seeded past any kept entry's stamp
-- Revised again (Bear HIGH): Delete All clears the in-memory map
-- too (its kept key already goes in the purge), so no stale
-- count serves from memory afterwards.
function O.clearCountsCache() counts = nil end
local function countsOf(src, lib)
    -- the library-map generation is part of the signature: a
    -- corrected book-to-library mapping must not serve counts
    -- worked out under the old mapping, kept copy included
    -- test62 (Bear HIGH): gen alone resets on restart and could
    -- collide with a different correction; the mapping's own
    -- signature rides along, so stale kept counts never serve
    local csig = src.sig .. "|" .. tostring(lib)
        .. "|g" .. tostring((O.Libs and O.Libs.gen) or 0)
        .. "|m" .. tostring(O.Libs and O.Libs.mappingSig
            and O.Libs.mappingSig() or "-")
    -- Alternating scopes (all / one library) used to evict the
    -- single slot every time, rescanning 15k books and re-saving
    -- the kept copy on each switch. Keep up to eight signatures
    -- in memory and in the kept setting (v2 map; a v1 single
    -- entry is still read).
    if type(counts) == "table" and counts[csig] then
        counts_clock = counts_clock + 1
        counts[csig].used = counts_clock
        return counts[csig]
    end
    local kept = O.kept:readSetting(COUNTS_KEY)
    if type(kept) == "table" and kept.v == 2 and type(kept.by_sig) == "table"
            and type(kept.by_sig[csig]) == "table" then
        -- merge into memory, never replace it wholesale: entries
        -- counted this session but not yet saved (no view) stay
        if type(counts) ~= "table" then counts = {} end
        for k, v in pairs(kept.by_sig) do
            if counts[k] == nil and type(v) == "table" then
                counts[k] = v
                if (tonumber(v.used) or 0) > counts_clock then
                    counts_clock = tonumber(v.used)
                end
            end
        end
        counts_clock = counts_clock + 1
        counts[csig].used = counts_clock
        return counts[csig]
    end
    if type(kept) == "table" and kept.sig == csig and kept.v == 1 then
        if type(counts) ~= "table" then counts = {} end
        if counts[csig] == nil then counts[csig] = kept end
        counts_clock = counts_clock + 1
        counts[csig].used = counts_clock
        return counts[csig]
    end
    local t0 = O.perfNow and O.perfNow()
    local ListData = require("bookorbit_list_data")
    local authors, series, na, ns, letters, seen, n = {}, {}, 0, 0, {}, {}, 0
    src.scan(function(b)
        if lib and not inLibrary(b.id, lib) then return end
        local letter = ListData.letterOf(b.title)
        if not seen[letter] then
            seen[letter] = true
            letters[#letters + 1] = { key = letter, index = n }
        end
        n = n + 1
        for a in b.authors:gmatch("[^\31]+") do
            a = a:lower()
            if not authors[a] then authors[a], na = true, na + 1 end
        end
        if b.series ~= "" then
            local s = b.series:lower()
            if not series[s] then series[s], ns = true, ns + 1 end
        end
    end)
    counts_clock = counts_clock + 1
    local entry = { v = 1, sig = csig, n = n, authors = na, series = ns,
        letters = letters, used = counts_clock }
    if type(counts) ~= "table" then counts = {} end
    counts[csig] = entry
    local kept_n = 0
    for _k in pairs(counts) do kept_n = kept_n + 1 end
    if kept_n > 8 then
        -- bound the map: drop entries for other list generations
        -- first, then the least recently used of this generation.
        -- Revised again (Bear HIGH): more than eight scopes in one
        -- generation no longer resets the map to one entry (the
        -- rescan thrash that caused), it evicts oldest-first.
        local prefix = src.sig .. "|"
        for k in pairs(counts) do
            if k:sub(1, #prefix) ~= prefix then counts[k] = nil end
        end
        kept_n = 0
        for _k in pairs(counts) do kept_n = kept_n + 1 end
        while kept_n > 8 do
            local oldest_k, oldest_used = nil, nil
            for k, v in pairs(counts) do
                if k ~= csig then
                    local used = type(v) == "table" and tonumber(v.used) or 0
                    if oldest_used == nil or used < oldest_used then
                        oldest_k, oldest_used = k, used
                    end
                end
            end
            if not oldest_k then break end
            counts[oldest_k] = nil
            kept_n = kept_n - 1
        end
    end
    if src.view then O.kept:saveSetting(COUNTS_KEY, { v = 2, by_sig = counts }) end
    if t0 and O.perf then O.perf("bo offline: library counted", t0) end
    return entry
end

local function select_places(src, q, sort, order, title, x)
    local lib = tonumber(q.libraryId) and tostring(tonumber(q.libraryId)) or activeLibrary()
    local needle = q.q and q.q ~= "" and lower(q.q) or nil
    local series = wantedName(q.series or q.seriesId, title)
    local author = wantedName(q.author, title)
    -- test63: title is keyed here, not taken in saved order, so the
    -- list, buckets and rail all read the one shared title key
    local presorted = (sort == "recently_added" and order == "desc")
    local status, members = q.readStatus ~= "" and q.readStatus or nil, (q.collectionId or q.smartScopeId) and x.members
    local device = (q.on_device_filter or q.not_on_device_filter) and x.device or nil
    -- excludeIds was allowed through but never applied: honour it (a list of
    -- ids, or a comma-separated string), and let it into the cache signature
    local exclude, exclude_sig
    if q.excludeIds ~= nil and q.excludeIds ~= "" then
        exclude, exclude_sig = {}, {}
        local function addExclude(v)
            local id = tonumber(v)
            if id and not exclude[id] then
                exclude[id] = true
                exclude_sig[#exclude_sig + 1] = id
            end
        end
        if type(q.excludeIds) == "table" then
            for k, v in pairs(q.excludeIds) do addExclude(v == true and k or v) end
        else
            for v in tostring(q.excludeIds):gmatch("[^,]+") do addExclude(v) end
        end
        table.sort(exclude_sig)
        exclude_sig = table.concat(exclude_sig, ",")
        if exclude_sig == "" then exclude, exclude_sig = nil, nil end
    end
    if presorted and not (lib or series or author or needle or status or members or device or exclude) then
        return nil, nil
    end

    local sig = table.concat({ tostring(src.sig), tostring(src.t), tostring(src.n), tostring(lib), tostring(series),
        tostring(author), tostring(needle), sort, order, tostring(status), tostring(q.collectionId), tostring(q.smartScopeId),
        tostring(x.members_t), x.recent and x.recent.sig or "",
        q.on_device_filter and "dev" or "", q.not_on_device_filter and "notdev" or "",
        x.device_sig or "", exclude_sig or "" }, "|")
    if last and last.sig == sig then return last end

    local ListData = require("bookorbit_list_data")
    local recent = x.recent and x.recent.map or {}
    local places, keys, letter_of = {}, nil, {}
    local malformed_authors = 0 -- test62: author keys still malformed
    if sort == "author" or sort == "series" or sort == "recently_read" or sort == "title" then keys = {} end
    src.scan(function(b)
        local here = recent[b.id]
        if inLibrary(b.id, lib) and not (exclude and exclude[b.id]) and (not members or members[b.id])
                and (not device or (q.on_device_filter and device[b.id])
                    or (q.not_on_device_filter and not device[b.id]))
                and (not status or stateOf(ListData, here and here.status or b.status, b.pct) == status)
                and (not needle or matches(b, needle)) and (not series or lower(b.series) == series)
                and (not author or hasAuthor(b, author)) then
            places[#places + 1] = b.i
            if sort == "recently_read" then
                keys[b.i] = here and here.n or 999999999
            elseif sort == "author" then
                local first = b.authors:match("^[^\31]*") or ""
                local akey = authorSortKey(first)
                -- test62: count keys that still look malformed
                -- (single-letter / numeric / marker surname), so
                -- the list-built line shows the size of the problem
                local surname_part = akey:match("^([^,]+)") or akey
                if #surname_part <= 1 or surname_part:match("^%d")
                        or surname_part:match("^%(") then
                    malformed_authors = malformed_authors + 1
                end
                keys[b.i] = akey .. "\1" .. lower(first)
                    .. "\1" .. lower(b.title)
                letter_of[b.i] = letterOfKey(akey)
            elseif sort == "series" then
                -- test63: no series goes last, not first; title breaks
                -- ties inside one series number; bucket from the
                -- series key itself, never the title
                local sname = lower(b.series or "")
                keys[b.i] = (sname == "" and "\255" or sname) .. "\1"
                    .. string.format("%012.3f", tonumber(b.number) or 0)
                    .. "\1" .. titleSortKey(b.title)
                letter_of[b.i] = letterOfKey(sname)
            elseif sort == "title" then
                local tkey = titleSortKey(b.title)
                keys[b.i] = tkey
                letter_of[b.i] = letterOfKey(tkey)
            end
        end
    end)
    table.sort(places, function(a, b)
        if keys and keys[a] ~= keys[b] then return keys[a] < keys[b] end
        return a < b
    end)
    local natural = (sort == "recently_added" or sort == "recently_read") and "desc" or "asc"
    if order ~= natural then
        local n = #places
        for i = 1, math.floor(n / 2) do places[i], places[n - i + 1] = places[n - i + 1], places[i] end
    end
    local buckets
    if sort == "title" or sort == "author" or sort == "series" then
        -- test61: author sort gets its letter rail too (surname letter);
        -- test63: series rail from the series key, contiguous by key
        local seen = {}
        buckets = {}
        for n = 1, #places do
            local letter = letter_of[places[n]]
            if not seen[letter] then
                seen[letter] = true
                buckets[#buckets + 1] = { key = letter, index = n - 1 }
            end
        end
    end
    last = { sig = sig, places = places, buckets = buckets,
        letter_of = letter_of,
        malformed_authors = malformed_authors }
    return last
end

-- { body, saved_at }, or nil when the saved lists can't answer this request
local function answer(q, size, title, x)
    -- test60: a Library switch is processed before answering from
    -- saved lists, so a wrong-scope list is parked/repaired first
    if O.checkListsFilter then pcall(O.checkListsFilter) end
    for k, v in pairs(q) do
        if v and v ~= "" and not ALLOWED[k] then
            -- never silently drop a filter and answer a broader list than
            -- asked: diag it and answer nothing (the Wi-Fi-off search path
            -- shows its empty answer; with Wi-Fi on the caller falls through
            -- to BookOrbit, which understands the filter)
            sdiag("skipped, filter not supported by saved lists:", k,
                "wifiOff", wifiOff() and "yes" or "no", "-> no saved answer")
            return nil
        end
    end
    local sort = q.sort or "title"
    -- a collection's own order isn't saved: by title
    local grouped = q.collectionId or q.smartScopeId
    if grouped and not SORTS[sort] then sort = "title" end
    if grouped and not x.members then
        diag("skipped, collection or smart scope not saved yet:", tostring(grouped))
        return nil
    end
    if not SORTS[sort] then
        if q.q or q.on_device_filter or q.not_on_device_filter then
            diag("sort not supported, saved search by title instead:", sort)
            sort = "title"
        else
            diag("skipped, sort not supported:", sort)
            return nil
        end
    end
    local order = q.order or ((sort == "recently_added" or sort == "recently_read") and "desc" or "asc")
    local src
    if sort == "recently_added" then src = source("sort=recently_added") end
    local own_order = src ~= nil
    src = src or source("sort=title")
    -- newest first needs its own list
    if not src or (sort == "recently_added" and not own_order) then
        diag("skipped, no saved list for sort:", sort)
        return nil
    end

    local sel, letters = select_places(src, q, sort, order, title, x)
    local total = sel and #sel.places or src.n
    -- nothing in Reading or in a collection is an answer too: BookOrbit's loader would ask for Wi-Fi
    if total == 0 and not (q.readStatus or grouped or q.q or q.excludeIds
            or q.on_device_filter or q.not_on_device_filter) then
        diag("skipped, no saved book matches; library:", tostring(q.libraryId), "series:", tostring(q.series or q.seriesId),
            "author:", tostring(q.author))
        return nil
    end

    local whole = q.series ~= nil or q.seriesId ~= nil or q.author ~= nil
    size = whole and total or math.max(1, math.floor(tonumber(size) or 20))
    local page = math.max(1, math.floor(tonumber(q.page) or 1))
    local offset = tonumber(q.offset)
    local start = offset and math.max(0, math.floor(offset)) or (page - 1) * size
    local items = {}
    for n = start + 1, math.min(total, start + size) do
        local rec = src.page(sel and sel.places[n] or n)
        if rec and rec.bookorbit_id then
            shownPut(rec.bookorbit_id, rec)
            local item = toItem(rec)
            -- test63: the shared-key letter rides on the item, so the
            -- gutter/rail read the same letter as the buckets
            if sel and sel.letter_of then item.orbit_letter = sel.letter_of[sel.places[n]] end
            items[#items + 1] = item
        end
    end
    diag("list built:", #items, "of", total, "sort:", sort, order,
        "list saved", math.floor((os.time() - (tonumber(src.t) or 0)) / 60), "min ago",
        "version", tostring(O.VERSION or "?"),
        sort == "author" and ("author-key sample: "
            .. authorSortKey(items[1] and items[1].authors
                and items[1].authors[1] or "")
            .. " buckets " .. tostring(sel and sel.buckets and #sel.buckets or 0)
            .. " malformed-author-keys " .. tostring(sel and sel.malformed_authors or 0)) or "",
        "scope", tostring(src.scope or "-"), "saved-total", tostring(src.n),
        "shown-with-cover", tostring((function() local n=0
            for _i, it in ipairs(items) do if it.hasCover then n=n+1 end end
            return n end)()),
        O._placeholder_counts and ("placeholders no-cover-on-server="
            .. tostring(O._placeholder_counts["no-cover-on-server"] or 0)
            .. " not-saved-offline="
            .. tostring(O._placeholder_counts["not-saved-offline"] or 0)) or "")
    return { saved_at = src.t, body = {
        items = items, total = total, page = page, size = size,
        offset = offset and start or nil,
        buckets = sel and sel.buckets or letters,
        hasNext = start + size < total, hasPrevious = start > 0,
    } }
end

-- ---- the Authors and Series pages ---------------------------------------------------------

local lastGroups -- the last grouped list, so a page turn doesn't walk the library again

-- every author or series in the saved list: names, counts and places only. g.at: the books'
-- places; for a series g.no: their numbers; g.st: the state of those that aren't unread
local function groupsOf(src, section, sort, needle, filter)
    local sig = table.concat({ tostring(src.sig), tostring(src.t), tostring(src.n), section, sort, needle, filter or "" }, "|")
    if lastGroups and lastGroups.sig == sig then return lastGroups.list end
    local ListData = require("bookorbit_list_data")
    local by, list = {}, {}
    local is_series = section == "series"
    src.scan(function(b)
        if not inLibrary(b.id, activeLibrary()) then return end
        local text = is_series and b.series or b.authors
        if text == "" then return end
        local state = stateOf(ListData, b.status, b.pct)
        local first = is_series and b.authors:match("^[^\31]*") or nil
        for name in text:gmatch("[^\31]+") do
            local key = name:lower()
            local g = by[key]
            if not g and (needle == "" or key:find(needle, 1, true)) then
                -- test61: authors group/sort by surname like the server;
                -- series keep their own name order
                local skey = is_series and key or authorSortKey(name)
                g = { name = name, key = skey,
                    letter = letterOfKey(skey),
                    at = {}, finished = 0, reading = 0 }
                by[key] = g
                list[#list + 1] = g
            end
            if g then
                g.at[#g.at + 1] = b.i
                if is_series then
                    g.no = g.no or {}
                    g.no[b.i] = tonumber(b.number) or 0
                    if first ~= "" then
                        g.who = g.who or {}
                        local known = false
                        for i = 1, #g.who do if g.who[i] == first then known = true break end end
                        if not known then g.who[#g.who + 1] = first end
                    end
                end
                if state ~= "unread" then
                    g.st = g.st or {}
                    g.st[b.i] = state
                    if state == "finished" then g.finished = g.finished + 1
                    elseif state == "reading" then g.reading = g.reading + 1 end
                end
            end
        end
    end)
    by = nil -- luacheck: ignore
    if filter and filter ~= "" then
        local kept = {}
        for _i, g in ipairs(list) do if (g[filter] or 0) > 0 then kept[#kept + 1] = g end end
        list = kept
    end
    table.sort(list, function(a, b)
        if sort == "books" and #a.at ~= #b.at then return #a.at > #b.at end
        if sort == "name_desc" then a, b = b, a end
        -- by letter first, so the letter rail's places run together
        if sort ~= "books" and a.letter ~= b.letter then return a.letter < b.letter end
        return a.key < b.key
    end)
    if is_series then
        for _i, g in ipairs(list) do
            table.sort(g.at, function(a, b)
                if g.no[a] ~= g.no[b] then return g.no[a] < g.no[b] end
                return a < b
            end)
        end
    end
    lastGroups = { sig = sig, list = list }
    return list
end

-- one row, the shape BookOrbit's server sends. books: the rows' covers, from previewsOf
local function previewsOf(src, list, from, to)
    local places = {}
    for n = from, to do
        local g = list[n]
        for k = 1, math.min(3, #g.at) do places[#places + 1] = g.at[k] end
    end
    if src.view then return src.view:lightAt(places) end
    local out = {}
    for _i, i in ipairs(places) do out[i] = src.page(i) end
    return out
end
local function toEntry(books, section, g)
    local previews, states = {}, {}
    for k = 1, math.min(3, #g.at) do
        local rec = books[g.at[k]]
        if rec and rec.bookorbit_id then previews[#previews + 1] = toItem(rec) end
    end
    if section == "series" then
        for k = 1, #g.at do states[k] = g.st and g.st[g.at[k]] or "unread" end
    end
    return { id = g.name, title = g.name, section = section, letter = g.letter, count = #g.at,
        finishedCount = g.finished, readingCount = g.reading, previewBooks = previews,
        authorNames = section == "series" and (g.who or {}) or nil,
        memberStates = section == "series" and states or nil }
end

local SECTION_SORTS = { name = true, name_desc = true, books = true }
local function answerSection(section, sort, q, size, page, offset, filter)
    if O.checkListsFilter then pcall(O.checkListsFilter) end
    local src = source("sort=title")
    if not src then
        diag("skipped, no saved list for", section)
        return nil
    end
    local list = groupsOf(src, section, sort, lower(q), filter)
    if #list == 0 and not (filter and filter ~= "") and lower(q) == "" then return nil end
    local start = offset and math.max(0, math.floor(offset)) or (math.max(1, page) - 1) * size
    local entries, buckets, seen = {}, {}, {}
    local stop = math.min(#list, start + size)
    local covers = previewsOf(src, list, start + 1, stop)
    for n = start + 1, stop do entries[#entries + 1] = toEntry(covers, section, list[n]) end
    if sort ~= "books" then
        for n = 1, #list do
            local letter = list[n].letter
            if not seen[letter] then
                seen[letter] = true
                buckets[#buckets + 1] = { key = letter, index = n - 1 }
            end
        end
    end
    diag("section built:", section, #entries, "of", #list, "sort:", sort, filter or "")
    return { entries = entries, total = #list, start = start, saved_at = src.t,
        buckets = sort ~= "books" and buckets or nil }
end

-- false when the saved lists can't show it: BookOrbit's own loading runs then
local function showSection(catalog, section, opts)
    local sort = opts.sort or "name"
    if not SECTION_SORTS[sort] then
        sdiag("section skipped, sort not supported by saved lists:", tostring(sort))
        return false
    end
    if opts.filter and opts.filter ~= "reading" and opts.filter ~= "finished" then
        sdiag("section skipped, filter not supported by saved lists:", tostring(opts.filter))
        return false
    end
    local size = math.max(1, math.min(100, catalog:listCapacity(section, catalog:listView(section), { sort = sort })))
    local page = math.max(1, math.floor(tonumber(opts.page) or 1))
    local res = answerSection(section, sort, opts.q, size, page, tonumber(opts.offset), opts.filter)
    if not res then return false end
    if opts.offset then page = math.floor(res.start / size) + 1 end
    local has_next = res.start + #res.entries < res.total
    if type(catalog.showOfflineSection) == "function" then
        -- BookOrbit after 3.13.0 draws it itself from the server's shape
        catalog:showSectionPage(section, { items = res.entries, total = res.total, page = page, size = size,
            offset = opts.offset and res.start or nil, hasNext = has_next, hasPrevious = res.start > 0,
            buckets = res.buckets, query = opts.q, sort = opts.sort, filter = opts.filter }, opts,
            savedOpts(res.total))
        return true
    end
    local rows = {}
    for i, e in ipairs(res.entries) do
        rows[i] = { text = e.title, mandatory = tostring(e.count), kind = "books",
            params = catalog:paramsForEntry(section, e) }
    end
    local title = catalog:titleForSection(section)
    catalog:switchTo(title, rows, {
        kind = "section", section = section, title = title, subtitle = "", paged = true,
        page = page, offset = opts.offset and res.start or nil, page_size = size, total = res.total,
        has_next = has_next, has_previous = res.start > 0, q = opts.q, sort = opts.sort, filter = opts.filter,
        entries = res.entries, buckets = res.buckets,
        list_offline = wifiOff() or nil, list_saved_at = res.saved_at or 0,
        orbitshelf = true, orbitshelf_saved = true,
    }, not opts.replace)
    return true
end

-- ---- Search -------------------------------------------------------------------------------

local function showSearch(catalog, text, opts)
    local src = source("sort=title")
    if not src then return false end
    local needle = lower(text)
    local function top(section)
        local list, out = groupsOf(src, section, "name", needle), {}
        local n = math.min(12, #list)
        local covers = previewsOf(src, list, 1, n)
        for i = 1, n do out[i] = toEntry(covers, section, list[i]) end
        return out
    end
    local authors, series = top("authors"), top("series")
    lastGroups = nil -- (a search's groups aren't a page to go through)
    local at, total = {}, 0
    src.scan(function(b)
        if inLibrary(b.id, activeLibrary()) and matches(b, needle) then
            total = total + 1
            if #at < 48 then at[#at + 1] = b.i end
        end
    end)
    local books, rows = {}, {}
    for _i, i in ipairs(at) do
        local rec = src.page(i)
        if rec then
            shownPut(rec.bookorbit_id, rec)
            local b = toItem(rec)
            books[#books + 1] = b
            rows[#rows + 1] = { kind = "book", book_id = b.id, book = b, text = b.title }
        end
    end
    local results = { authors = authors, series = series, books = books, books_total = total }
    diag("search built (saved list, no connect):", #books, "of", total, "books,", #authors, "authors,", #series, "series",
        "connected", connected() and "yes" or "no")
    if type(catalog.showOfflineSearch) == "function" then
        catalog:showSearchPage(text, results, opts, savedOpts(countsOf(src, activeLibrary()).n))
        return true
    end
    catalog:recordRecentSearch(text)
    catalog:switchTo(require("ffi/util").template(O._("Search: %1"), text), rows, {
        kind = "search", title = O._("Search"), query = text, scope = opts.scope or "all", page = 1,
        results = results, books = books, list_offline = wifiOff() or nil, list_saved_at = src.t or 0,
        orbitshelf = true, orbitshelf_saved = true,
    }, not opts.replace)
    return true
end

-- the Shelves page from the saved collections and lists, in the shape BookOrbit 2.6.1 draws
local function showShelves(catalog, opts)
    local data, src = savedCollections(catalog.client), source("sort=title")
    if not data or not src then return false end
    local ListData = require("bookorbit_list_data")
    local shelves, by_book, by_library = {}, {}, {}
    local function shelf(section, id, name)
        return { id = id, title = name, section = section, count = 0, finishedCount = 0,
            readingCount = 0, previewBooks = {} }
    end
    local collections, libraries, scopes = {}, {}, {}
    for _i, group in ipairs({ { "collections", data.list, collections }, { "smart-scopes", data.scopes, scopes } }) do
        for _j, c in ipairs(group[2] or {}) do
            local entry = shelf(group[1], c.id, c.name)
            table.insert(group[3], entry)
            for _k, id in ipairs(c.books or {}) do
                by_book[id] = by_book[id] or {}
                table.insert(by_book[id], entry)
            end
        end
    end
    for _i, l in ipairs(data.libraries or {}) do
        local entry = shelf("libraries", l.id, l.name)
        libraries[#libraries + 1] = entry
        by_library[l.id] = entry
    end
    src.scan(function(b)
        local own = inLibrary(b.id, activeLibrary()) and by_library[tonumber(O.Libs.of(b.id))] or nil
        if not inLibrary(b.id, activeLibrary()) then return end
        local mine = by_book[b.id]
        if not (own or mine) then return end
        local state = stateOf(ListData, b.status, b.pct)
        local item
        local function count(entry)
            entry.count = entry.count + 1
            if state == "finished" then entry.finishedCount = entry.finishedCount + 1
            elseif state == "reading" then entry.readingCount = entry.readingCount + 1 end
            if #entry.previewBooks < 4 then
                if not item then
                    local rec = src.page(b.i)
                    if not rec then return end
                    shownPut(b.id, rec)
                    item = toItem(rec)
                end
                entry.previewBooks[#entry.previewBooks + 1] = item
            end
        end
        for _j, entry in ipairs(mine or {}) do count(entry) end
        if own then count(own) end
    end)
    local function kept(list)
        local out = {}
        for _i, entry in ipairs(list) do
            if entry.count > 0 or entry.section ~= "libraries" then out[#out + 1] = entry end
        end
        return out
    end
    shelves.collections, shelves.libraries, shelves["smart-scopes"] = kept(collections), kept(libraries), kept(scopes)
    if type(catalog.showOfflineShelves) == "function" then
        diag("collections shown:", #shelves.collections, "of", #data.list)
        catalog:showShelvesPage(shelves, opts, savedOpts(countsOf(src, activeLibrary()).n))
        return true
    end
    local rows = {}
    for _i, section in ipairs({ "libraries", "collections", "smart-scopes" }) do
        for _j, entry in ipairs(shelves[section]) do
            rows[#rows + 1] = { text = entry.title, kind = "books",
                params = catalog:paramsForEntry(section, entry), entry = entry }
        end
    end
    local title = O._("Shelves")
    diag("collections shown:", #shelves.collections, "of", #data.list)
    catalog:switchTo(title, rows, { kind = "section", section = "shelves", title = title,
        shelves = shelves, page = 1, list_offline = wifiOff() or nil, list_saved_at = data.t or 0,
        orbitshelf = true, orbitshelf_saved = true }, not opts.replace)
    return true
end

local function tryAnswer(q, size, title, x)
    local ok, res = pcall(answer, q, size, title, x)
    if not ok then
        logger.warn(TAG, "BookOrbit offline list failed:", res)
        return nil
    end
    return res
end

-- the lists held between pages let go (sleep, low memory, a Library change, BookOrbit closing)
local home_memo
local save_coll_timer, check_list_timer
O.BoOffline = { forget = function()
    last, lastGroups, counts, home_memo = nil, nil, nil, nil
    -- test58: kept counts pointed at the deleted list (14975 in state.lua
    -- after delete-all); forget must drop the kept copy too, not just memory
    if O.kept and O.kept.delSetting then pcall(O.kept.delSetting, O.kept, COUNTS_KEY) end
    shown, shown_n = {}, 0
    if not coll_busy then coll = nil end -- read back from its file when asked
end, onSuspend = function()
    -- a collections save waiting a few seconds happens now, not into sleep
    if save_coll_timer then
        require("ui/uimanager"):unschedule(save_coll_timer) save_coll_timer = nil
        pcall(saveCollections)
    end
    if check_list_timer then require("ui/uimanager"):unschedule(check_list_timer) check_list_timer = nil end
end }

-- test 48 (TK, Dec 25 8:00 AM: "nothing turns on wifi"): Wi-Fi off, a book that isn't on the
-- Kobo: OrbitShelf's Book Page (or its book popup on hold), from the saved lists, else from what
-- BookOrbit's page says of it. false: nothing known
local function openSaved(catalog, book_id, book, hold)
    local id = tonumber(book_id)
    if not id then return false end
    local rec = shown[id] or (O.Lists and O.Lists.find(id))
    if not rec and type(book) == "table" and tonumber(book.id) == id then
        local copy = {}
        for k, v in pairs(book) do copy[k] = v end
        rec = O.recordFromBo(copy)
    end
    if not rec then
        -- a book of BookOrbit's Home
        local home = type(catalog.dashboardCache) == "function" and catalog:dashboardCache() or {}
        local list = type(catalog.dashboardBooks) == "function" and catalog.dashboardBooks(home) or {}
        for i = 1, #list do
            if tonumber(list[i].id) == id then return openSaved(catalog, id, list[i], hold) end
        end
        return false
    end
    -- test53: a copy carrying the offline detail (description/genres/files), so the
    -- saved Book Page shows them whether or not the book is on this device; the
    -- shared list record is not mutated (no description retained in list caches)
    local full = {}
    for k, v in pairs(rec) do full[k] = v end
    full.bookorbit_id = id
    -- saved details first (Offline Library): description, genres, pages, publisher, fmt
    if O.Offline and O.Offline.fill then pcall(O.Offline.fill, full) end
    if type(book) == "table" and tonumber(book.id) == id then
        if not full.description then full.description = book.description or book.summary end
        if not full.genres and type(book.genres) == "table" then
            local g = {}
            for _i, x in ipairs(book.genres) do
                if type(x) == "string" then g[#g + 1] = x
                elseif type(x) == "table" and x.name then g[#g + 1] = x.name end
            end
            if #g > 0 then full.genres = g end
        end
        if not full.files and O.filesOf then full.files = O.filesOf(book) end
    end
    if not full.files and full.fmt then
        full.files = { { fmt = tostring(full.fmt):lower(), role = "primary", size = full.fsize } }
    end
    local live = O.liveBookPath and O.liveBookPath(id) or nil
    if live then full.filepath, full.downloaded = live, true
    elseif not full.filepath then full.filepath = "bookorbit://" .. id end
    diag("saved book page:", id, live and "on device (live path)" or "not on device",
        full.description and "with description" or "no saved description",
        full.genres and (#full.genres .. " genres") or "no genres",
        full.files and (#full.files .. " files") or "no files")
    -- tap: the Book Page; hold: what Hold A Book Opens says
    if O.BookPage and (not hold or cfg.hold_opens == "page") then
        O.BookPage.show(full, { back_title = "BookOrbit" }) -- falls back to the sheet itself if it fails
    else
        O.showNotOnDevice(full, { back_title = "BookOrbit" })
    end
    return true
end
-- test53: BookOrbit's catalog map is not the whole truth (a book downloaded outside
-- it read as not on device: Silent Patient). Fall back to OrbitShelf's liveBookPath.
-- Second return: where the answer came from, for diag.
local function onKobo(catalog, book_id)
    local path = catalog.on_device and catalog.on_device[book_id]
    if type(path) == "string" and path ~= "" then return path, "catalog map" end
    local ok, p2 = pcall(function()
        return type(catalog.onDeviceBookPath) == "function" and catalog:onDeviceBookPath({ id = book_id })
    end)
    if ok and type(p2) == "string" and p2 ~= "" then return p2, "catalog onDeviceBookPath" end
    local live = O.liveBookPath and O.liveBookPath(tonumber(book_id)) or nil
    if type(live) == "string" and live ~= "" then return live, "liveBookPath" end
    return nil, "none"
end

-- BookOrbit after 3.13.0 (not released yet: checked at 692ebcd) browses the books on the Kobo
-- by itself with Wi-Fi off, in functions of their own: OrbitShelf's saved lists answer first,
-- its own answer is left for what they can't
local function hookNew(Catalog)
    local books, section, shelves, search = Catalog.showOfflineBooks, Catalog.showOfflineSection,
        Catalog.showOfflineShelves, Catalog.showOfflineSearch
    if type(books) == "function" and not isWrapped(Catalog, "showOfflineBooks") then
    function Catalog:showOfflineBooks(params, title, push)
        local searching = searchParams(params)
        if searching then
            searchDiag("showOfflineBooks", params.q, params.libraryId or params.scope,
                wifiOff() and "saved list, no connect" or "BookOrbit original (Wi-Fi on)")
        end
        -- test55: a Wi-Fi-off search/Device list is answered here whether or
        -- not the offline feature reads as active; never BookOrbit's original
        if (active() or (searching and wifiOff())) and not (params and params.ids) then
            local q = {}
            for k, v in pairs(params or {}) do q[k] = v end
            local ok, done = pcall(function()
                if not q.sort then
                    local sort, order = self:listDefaultSort()
                    q.sort, q.order = sort, q.order or order
                end
                q.order = self:effectiveOrder(q)
                local ask = {}
                for k, v in pairs(q) do ask[k] = v end
                local kind = self:listKind({ kind = "books", params = q })
                local size = math.min(100, self:listCapacity(kind, self:listView(kind), q))
                local res = tryAnswer(ask, size, title, extraFor(self, ask))
                if not res then
                    -- test55 invariant: offline search/Device never falls
                    -- through to BookOrbit's connect path; empty is shown
                    if wifiOff() and searching then
                        sdiag("search/device showOfflineBooks: saved lists empty answer, Wi-Fi left off")
                        self:showBookPage({ items = {}, total = 0, page = 1, size = size,
                            hasNext = false, hasPrevious = false }, q, title or "", push ~= false,
                            savedOpts(0))
                        return true
                    end
                    return false
                end
                self:showBookPage(res.body, q, title or "", push ~= false,
                    savedOpts(res.body.total, { not_on_device_filter = false, complete = true }))
                return true
            end)
            if ok and done then return end
            if not ok then logger.warn(TAG, "BookOrbit offline list failed:", done) end
        end
        if searching and wifiOff() then
            sdiag("search/device showOfflineBooks: not answered here, Wi-Fi left off, original not called")
            O.Genres.note(O._("Search needs the saved lists. Turn Wi-Fi on, wait a minute, then try again."), true)
            return
        end
        return books(self, params, title, push)
    end
    markWrapped(Catalog, "showOfflineBooks")
    sdiag("hook installed: showOfflineBooks")
    elseif type(books) ~= "function" then
        sdiag("hook not installed: BookOrbit has no showOfflineBooks")
    end
    -- search_entry: Wi-Fi off, this entry is answered here even when the
    -- feature doesn't read as active, and the original is never called
    local function wrap(name, orig, show, search_entry)
        if isWrapped(Catalog, name) then return end
        if type(orig) ~= "function" then sdiag("hook not installed: BookOrbit has no", name) return end
        Catalog[name] = function(self, a, b)
            local searching = search_entry and search_entry(a, b)
            if searching then
                searchDiag(name, type(b) == "table" and b.q or a,
                    type(b) == "table" and (b.scope or b.libraryId) or nil,
                    wifiOff() and "saved list, no connect" or "BookOrbit original (Wi-Fi on)")
            end
            if active() or (searching and wifiOff()) then
                local ok, done = pcall(show, self, a, b)
                if ok and done then return end
                if not ok then logger.warn(TAG, "BookOrbit offline", name, "failed:", done) end
                if searching and wifiOff() then
                    sdiag(name, ": saved lists could not answer; Wi-Fi left off, original not called")
                    O.Genres.note(O._("Search needs the saved lists. Turn Wi-Fi on, wait a minute, then try again."), true)
                    return
                end
            end
            return orig(self, a, b)
        end
        markWrapped(Catalog, name)
        sdiag("hook installed:", name)
    end
    wrap("showOfflineSection", section, function(self, name, opts)
        if name ~= "authors" and name ~= "series" then return false end
        local okS = showSection(self, name, opts or {})
        if not okS and wifiOff() and opts and opts.q and opts.q ~= "" then
            sdiag("section search: saved lists empty answer, Wi-Fi left off")
            if type(self.showSectionPage) == "function" then
                self:showSectionPage(name, { items = {}, total = 0, page = 1,
                    size = 50, hasNext = false, hasPrevious = false, query = opts.q },
                    opts, savedOpts(0))
            end
            return true
        end
        return okS
    end, function(_section, opts) return type(opts) == "table" and opts.q ~= nil and opts.q ~= "" end)
    wrap("showOfflineShelves", shelves, function(self, opts) return showShelves(self, opts or {}) end)
    wrap("showOfflineSearch", search, function(self, text, opts)
        local okS = showSearch(self, tostring(text or ""), opts or {})
        if not okS and wifiOff() then
            sdiag("search showOfflineSearch: saved lists could not answer; Wi-Fi left off")
            O.Genres.note(O._("Search needs the saved lists. Turn Wi-Fi on, wait a minute, then try again."), true)
            return true
        end
        return okS
    end, function() return true end)
    -- its header says "on this device" for a list it answered: these are the saved ones
    local header = Catalog.listHeader
    if type(header) == "function" and not isWrapped(Catalog, "listHeader") then
        function Catalog:listHeader(kind, context)
            truthContext(context)
            local h = header(self, kind, context)
            -- test64b: online, BookOrbit's own subtitle stands (count and
            -- sort); "saved offline" only when Wi-Fi is really off
            if wifiOff() and type(h) == "table" and type(context) == "table" and context.orbitshelf and not h.select and h.sub then
                local n = context.total
                if kind == "search" then
                    local r = context.results or {}
                    n = #(r.authors or {}) + #(r.series or {}) + (r.books_total or 0)
                end
                -- test63: keep the sort name in the subtitle
                local sort_name = type(context.params) == "table" and context.params.sort
                local sort_label = ({ author = O._("Author A-Z"), title = O._("Title A-Z"),
                    series = O._("Series Order"), recently_added = O._("Recently Added"),
                    recently_read = O._("Recently Read") })[sort_name]
                h.sub = n and (sort_label
                    and O.T(O._("%1 books · %2 · saved offline"), n, sort_label)
                    or O.T(O._("%1 · saved offline"), n)) or O._("Saved offline")
                h.sub_short = nil
            end
            return h
        end
        markWrapped(Catalog, "listHeader")
    end
end

-- test55 search invariant (TK Dec 29: BookOrbit search offline turned Wi-Fi
-- on): Wi-Fi radio off OR not connected => saved-list search at every entry,
-- zero-hit empty, NEVER BookOrbit's original -- regardless of whether the
-- offline feature reads as active and regardless of any connect flag a
-- reload/refresh set. Scoped search (icon inside a book list, Books chip)
-- bypassed listSearch and fell through to runConnected/Wi-Fi on, so the
-- earliest entries are hooked here, and prompt entries open OrbitShelf's
-- own prompt instead of BookOrbit's (whose submit path may connect).
-- test56: Home search never reached promptSearch -- boardRun kind=search
-- connected via askOrAnswer/connectNow/runConnected before the prompt, and
-- with no q yet runConnected read as not-a-search and delegated. So the
-- board entry itself is hooked first (kind=search + Wi-Fi off goes straight
-- to OrbitShelf's own prompt/saved search), and askOrAnswer/connectNow/
-- runConnected behind it block only a search context (a no-q search job
-- included), never a plain board/Home job: boardContext alone delegates to
-- BookOrbit's own native offline handling, as does a non-search
-- refresh/reload/listReload with Wi-Fi off. Connecting is only ever the
-- explicit Offline pill (kind=connect/reconnect, or sync): that sets a
-- one-chain token the connect path may spend, and nothing else may.
-- Returns the core entries this BookOrbit doesn't have yet, for retry diag.
-- test61 placeholder covers: BookOrbit's own titled fake cover
-- (title + author) instead of the blank quiet box when no cover is
-- coming. Only the marked offline items (orbit_placeholder) and a
-- coverless book with Wi-Fi off are redirected; a cover still
-- loading online keeps BookOrbit's quiet placeholder. The widget is
-- BookOrbit's, built per cell and freed by its owner as before --
-- nothing shared is held or freed here, so no blitbuffer risk.
local function installPlaceholderHook()
    local ok, CW = pcall(require, "bookorbit_catalog_widgets")
    if not ok or type(CW) ~= "table" or type(CW.buildCoverWidget) ~= "function"
            or CW._orbitshelf_placeholder then return end
    CW._orbitshelf_placeholder = true
    local orig = CW.buildCoverWidget
    CW.buildCoverWidget = function(book, width, height, path, state, opts)
        if not path and type(book) == "table"
                and (book.orbit_placeholder or wifiOff()) then
            local o = {}
            for k, v in pairs(type(opts) == "table" and opts or {}) do o[k] = v end
            o.quiet_placeholder, o.always_quiet = nil, nil
            local okW, w = pcall(orig, book, width, height, nil, "failed", o)
            if okW and w then return w end
        end
        return orig(book, width, height, path, state, opts)
    end
    sdiag("hook installed: placeholder covers (title+author, no blank covers offline)")
end

local function installSearchHooks(Catalog)
    installHomeHitDiag()
    installRadioGuard()
    installPlaceholderHook()
    local missing = {}
    local function offlineSearch(self, entry, text, scope, opts)
        if O.checkListsFilter then pcall(O.checkListsFilter) end
        armSearchGuard(entry .. " saved-list search")
        local q = tostring(text or ""):match("^%s*(.-)%s*$")
        searchDiag(entry, q, scope)
        if q == "" then
            O.Genres.note(O._("Type something to search the saved lists."), true)
            return true
        end
        local o = {}
        if type(opts) == "table" then for k, v in pairs(opts) do o[k] = v end end
        if scope and not o.scope then o.scope = scope end
        local ok, shownIt = pcall(showSearch, self, q, o)
        if ok and shownIt then return true end
        if not ok then logger.warn(TAG, "BookOrbit offline search failed:", shownIt) end
        sdiag("search", entry, ": saved lists could not answer; Wi-Fi left off, original not called")
        O.Genres.note(O._("Search needs the saved lists. Turn Wi-Fi on, wait a minute, then try again."), true)
        return true
    end
    local function extract(...)
        local text, scope, opts
        for i = 1, select("#", ...) do
            local a = select(i, ...)
            if type(a) == "string" and a ~= "" and not text then text = a
            elseif type(a) == "table" then
                opts = opts or a
                text = text or a.q or a.query or a.text or a.search
                scope = scope or a.scope or a.libraryId or a.seriesId or a.author
            end
        end
        return text, scope, opts
    end
    -- test56 board/connect context. Signatures here are BookOrbit 2.7.0's
    -- boardRun(action, tile) with action.kind, promptSearch({}), and the
    -- askOrAnswer/connectNow/runConnected chain behind them; the extractors
    -- stay tolerant of argument shape so a renamed field still reads.
    local function radioOff()
        return O.isWifiOn ~= nil and O.isWifiOn() == false
    end
    local function wifiState()
        local on = O.isWifiOn and O.isWifiOn()
        return on == true and "on" or on == false and "off" or "unknown"
    end
    local KNOWN_KIND = { search = true, connect = true, reconnect = true, sync = true,
        wifi = true, link = true, books = true, shelf = true, book = true, detail = true,
        menu = true, page = true, shuffle = true, lookup = true, light = true, night = true,
        frontlight = true, rotate = true, noop = true }
    local function kindOf(...)
        for i = 1, select("#", ...) do
            local a = select(i, ...)
            if type(a) == "string" and KNOWN_KIND[a] then return a end
            if type(a) == "table" then
                local k = a.kind or a.type or a.action_kind
                    or (type(a.action) == "table" and a.action.kind)
                    or (type(a.action) == "string" and a.action)
                if type(k) == "string" and k ~= "" then return k end
            end
        end
        return nil
    end
    local function ctxOf(self)
        return type(self) == "table" and type(self.current_context) == "table"
            and self.current_context or {}
    end
    local function fresh(at, span)
        return type(at) == "number" and os.time() - at >= 0 and os.time() - at <= span
    end
    -- the explicit Offline pill / sync tap: one connect chain may spend it
    -- (connectNow/askAgain pass it through, runConnected consumes it)
    local function explicitConnect(self, ...)
        local kind = kindOf(...)
        if kind == "connect" or kind == "reconnect" or kind == "sync" then return true end
        for i = 1, select("#", ...) do
            local a = select(i, ...)
            if type(a) == "table" and (a.explicit_connect or a.user_connect) then return true end
        end
        return type(self) == "table" and fresh(self._orbitshelf_explicit_connect_at, 600)
    end
    local function searchIntent(...)
        if kindOf(...) == "search" then return true end
        for i = 1, select("#", ...) do
            local a = select(i, ...)
            if type(a) == "table" then
                if a.link == "search" or a.reason == "search" or a.intent == "search"
                        or a.purpose == "search" or searchParams(a)
                        or searchParams(a.params) then return true end
            end
        end
        return false
    end
    local function searchContext(self, ...)
        if searchIntent(...) then return true end
        local ctx = ctxOf(self)
        if ctx.kind == "search" or (ctx.query and ctx.query ~= "") or searchParams(ctx.params) then
            return true
        end
        return type(self) == "table" and fresh(self._orbitshelf_search_context_at, 180)
    end
    local function boardContext(self)
        local kind = ctxOf(self).kind
        if kind == "dashboard" or kind == "board" or kind == "home" then return true end
        return kind == nil and type(self) == "table"
            and fresh(self._orbitshelf_board_at, 60)
    end
    -- a connect flag riding on a search job is BookOrbit asking, not
    -- the reader: strip it wherever it sits so nothing downstream revives it
    local function stripConnect(self, ...)
        local stripped = false
        if type(self) == "table" and self._orbitshelf_connect then
            self._orbitshelf_connect, stripped = nil, true
        end
        for i = 1, select("#", ...) do
            local a = select(i, ...)
            if type(a) == "table" then
                for _j, t in ipairs({ a, a.opts, a.params, a.action }) do
                    if type(t) == "table" and t.connect then t.connect, stripped = nil, true end
                end
            end
        end
        if stripped then sdiag("connect flag stripped (not an explicit connect tap)") end
        return stripped
    end
    -- OrbitShelf's own offline prompt, via the wrapped promptSearch below;
    -- BookOrbit's original prompt is never called while Wi-Fi is off, so an
    -- unwrapped/missing promptSearch is a note and a retry, not a delegate
    local function openOwnPrompt(self, entry, opts)
        self._orbitshelf_search_offline = true
        self._orbitshelf_search_context_at = os.time()
        armSearchGuard(entry .. " own offline prompt")
        if isWrapped(Catalog, "promptSearch") and type(self.promptSearch) == "function" then
            sdiag(entry, ": own offline prompt directly, original board/connect path not called")
            self:promptSearch(type(opts) == "table" and opts or {})
            return true
        end
        sdiag(entry, ": promptSearch not wrapped yet; Wi-Fi left off, original not called")
        O.Genres.note(O._("Search needs the saved lists. Turn Wi-Fi on, wait a minute, then try again."), true)
        return true
    end
    -- test59: the swallowed header tap (sendEvent layer, above) reroutes
    -- here: own offline prompt with Wi-Fi off, BookOrbit's search prompt
    -- with it on; never a connect either way
    home_hit.open_search = function(entry)
        local self = home_hit.catalog[1] or Catalog
        if wifiOff() then
            return openOwnPrompt(self, entry, {})
        end
        sdiag(entry, ": BookOrbit search prompt (Wi-Fi on), no connect")
        if type(self.promptSearch) == "function" then
            return self:promptSearch({})
        end
        sdiag(entry, ": no promptSearch; Wi-Fi left as it is")
        return true
    end
    -- typed search text only, from a q/query field: a board action's label
    -- or a connect dialog's message text is not a query
    local function qTextOf(...)
        for i = 1, select("#", ...) do
            local a = select(i, ...)
            if type(a) == "table" then
                local q = a.q or a.query or (type(a.params) == "table"
                    and (a.params.q or a.params.query))
                if type(q) == "string" and q ~= "" then return q end
            end
        end
        return nil
    end
    -- the saved answer for a connect-asking search entry: typed text
    -- searches the saved lists, a search with no text yet opens the own
    -- prompt (plain board jobs never reach here; they delegate)
    local function savedAnswer(self, entry, ...)
        local _text, scope, opts = extract(...)
        local text = qTextOf(...)
        if text then
            offlineSearch(self, entry, text, scope, opts)
        elseif searchContext(self, ...) then
            openOwnPrompt(self, entry, opts)
        else
            sdiag(entry, ": search context gone, Wi-Fi left off, original not called")
        end
        return true
    end
    local function entryDiag(entry, self, kind, decision, ...)
        sdiag(entry, "entry: kind", tostring(kind or "-"),
            "wifi", wifiState(), "connected", connected() and "yes" or "no",
            "wifiOff", wifiOff() and "yes" or "no",
            "ctx", tostring(ctxOf(self).kind or "-"),
            "search_ctx", searchContext(self, ...) and "yes" or "no",
            "board_ctx", boardContext(self) and "yes" or "no",
            "explicit_connect", explicitConnect(self, ...) and "yes" or "no",
            "->", decision)
    end
    for _i, name in ipairs({ "runSearch", "listSearch" }) do
        local orig = Catalog[name]
        if isWrapped(Catalog, name) then
            -- already wrapped on an earlier install; leave it
        elseif type(orig) == "function" then
            Catalog[name] = function(self, ...)
                local text, scope, opts = extract(...)
                -- runSearch(params, q, scope): q is the 2nd string-ish arg
                local a1, a2, a3 = ...
                if name == "runSearch" and type(a2) == "string" then
                    text, scope = a2, a3 or scope
                    if type(a1) == "table" then opts = a1 end
                end
                if wifiOff() then
                    offlineSearch(self, name, text, scope, opts)
                    return
                end
                searchDiag(name, text, scope, "BookOrbit original (Wi-Fi on)")
                return orig(self, ...)
            end
            markWrapped(Catalog, name)
            sdiag("search hook installed:", name, "(saved-list when Wi-Fi off, never original)")
        else
            missing[#missing + 1] = name
            sdiag("search hook not installed: BookOrbit has no", name)
        end
    end
    -- scoped lists: loadBooks/loadSection with q or Device filter, any
    -- BookOrbit shape (new showOffline* builds still call these scoped)
    local orig_load = Catalog.loadBooks
    if isWrapped(Catalog, "loadBooks") then
        -- already wrapped
    elseif type(orig_load) == "function" then
        Catalog.loadBooks = function(self, params, title, push, opts)
            local searching = searchParams(params)
            if searching then
                searchDiag("loadBooks", params.q, params.libraryId or params.scope,
                    wifiOff() and "saved list, no connect" or "BookOrbit original (Wi-Fi on)")
            end
            if searching and wifiOff() then
                local q = {}
                for k, v in pairs(params or {}) do q[k] = v end
                local size = 50
                pcall(function()
                    if not q.sort then q.sort, q.order = self:listDefaultSort() end
                    q.order = self:effectiveOrder(q)
                    local kind = self:listKind({ kind = "books", params = q })
                    size = math.min(100, self:listCapacity(kind, self:listView(kind), q))
                end)
                local res = tryAnswer(q, size, title, extraFor(self, q))
                local body = res and res.body or { items = {}, total = 0, page = 1,
                    size = size, hasNext = false, hasPrevious = false }
                if not res then sdiag("search/device loadBooks: saved empty, Wi-Fi left off") end
                local okS, shownIt = pcall(function()
                    return self:showBookPage(body, q, title or "", push ~= false,
                        savedOpts(body.total, { complete = true }))
                end)
                if not okS then
                    logger.warn(TAG, "BookOrbit offline search page failed:", shownIt)
                    O.Genres.note(O._("Search needs the saved lists. Turn Wi-Fi on, wait a minute, then try again."), true)
                end
                return shownIt
            end
            return orig_load(self, params, title, push, opts)
        end
        markWrapped(Catalog, "loadBooks")
        sdiag("search hook installed: loadBooks q/device (saved when Wi-Fi off, never original)")
    else
        missing[#missing + 1] = "loadBooks"
        sdiag("search hook not installed: BookOrbit has no loadBooks")
    end
    local orig_section = Catalog.loadSection
    if isWrapped(Catalog, "loadSection") then
        -- already wrapped
    elseif type(orig_section) == "function" then
        Catalog.loadSection = function(self, section, opts)
            local o = opts or {}
            if o.q and o.q ~= "" then
                searchDiag("loadSection", o.q, section,
                    wifiOff() and "saved list, no connect" or "BookOrbit original (Wi-Fi on)")
                if wifiOff() then
                    if section == "authors" or section == "series" then
                        local ok, shownIt = pcall(showSection, self, section, o)
                        if ok and shownIt then return end
                        if not ok then logger.warn(TAG, "BookOrbit offline section search failed:", shownIt) end
                    end
                    sdiag("section search loadSection: saved empty, Wi-Fi left off, original not called")
                    return
                end
            end
            return orig_section(self, section, opts)
        end
        markWrapped(Catalog, "loadSection")
        sdiag("search hook installed: loadSection q (saved when Wi-Fi off, never original)")
    else
        missing[#missing + 1] = "loadSection"
        sdiag("search hook not installed: BookOrbit has no loadSection")
    end
    -- prompt entries carry no text yet, and BookOrbit's own prompt may ask to
    -- connect before runSearch is ever reached: Wi-Fi off, OrbitShelf opens
    -- its own prompt and hands the text to the saved-list search above.
    -- BookOrbit's prompt is never called while Wi-Fi is off.
    for _i, name in ipairs({ "promptSearch", "onSearchButtonTap" }) do
        local orig = Catalog[name]
        if isWrapped(Catalog, name) then
            -- already wrapped
        elseif type(orig) == "function" then
            Catalog[name] = function(self, ...)
                local text, scope, opts = extract(...)
                if not wifiOff() then
                    searchDiag(name, text, scope, "BookOrbit original (Wi-Fi on)")
                    return orig(self, ...)
                end
                self._orbitshelf_search_offline = true
                searchDiag(name, text, scope, "own offline prompt, no connect")
                if text and text ~= "" then
                    offlineSearch(self, name, text, scope, opts)
                    return
                end
                local okP, errP = pcall(function()
                    local InputDialog = require("ui/widget/inputdialog")
                    local UIManager = require("ui/uimanager")
                    local input
                    input = InputDialog:new{
                        title = O._("Search"),
                        input = "",
                        input_hint = O._("Title, Author Or Series"),
                        buttons = {{
                            { text = O._("Cancel"), id = "close",
                                callback = function() UIManager:close(input) end },
                            { text = O._("Search"), is_enter_default = true, callback = function()
                                local typed = input:getInputText()
                                UIManager:close(input)
                                offlineSearch(self, name .. " (own prompt)", typed, scope, opts)
                            end },
                        }},
                    }
                    UIManager:show(input)
                    if input.onShowKeyboard then input:onShowKeyboard() end
                end)
                if not okP then
                    logger.warn(TAG, "BookOrbit offline search prompt failed:", errP)
                    sdiag(name, ": own prompt failed; Wi-Fi left off, original not called")
                    O.Genres.note(O._("Search needs the saved lists. Turn Wi-Fi on, wait a minute, then try again."), true)
                end
            end
            markWrapped(Catalog, name)
            sdiag("search hook installed:", name, "(own offline prompt when Wi-Fi off, never original)")
        else
            missing[#missing + 1] = name
            sdiag("search hook not installed: BookOrbit has no", name)
        end
    end
    -- test58 (TK cause): BookOrbit's own status save (detail Mark as…) never
    -- told OrbitShelf; hook it so BookPage/shelf/SimpleUI match at once
    if type(Catalog.applyReadStatus) == "function" and not isWrapped(Catalog, "applyReadStatus") then
        local orig_apply = Catalog.applyReadStatus
        Catalog.applyReadStatus = function(self, detail, status, ...)
            local res = orig_apply(self, detail, status, ...)
            -- applyReadStatus is async (runConnected/fetch); detail.readStatus
            -- updates on success, so note on a short tick if it took
            local id = type(detail) == "table" and tonumber(detail.id)
            if id then
                require("ui/uimanager"):scheduleIn(2, function()
                    if detail.readStatus == status and O.noteReadStatus then
                        sdiag("applyReadStatus saved: id", id, "status", tostring(status))
                        pcall(O.noteReadStatus, id, status)
                    end
                end)
            end
            return res
        end
        markWrapped(Catalog, "applyReadStatus")
        sdiag("status hook installed: applyReadStatus")
    end
    -- test56 Home entry: the board header search is boardRun kind=search,
    -- and in 2.7.0 it connects (askOrAnswer/connectNow/runConnected) before
    -- promptSearch({}) is ever reached. Hook the board itself: every kind
    -- is diagged, kind=search with Wi-Fi off goes straight to OrbitShelf's
    -- own prompt/saved search and the original is never called, and only
    -- an explicit connect/reconnect/sync tap may connect.
    local board_run = Catalog.boardRun
    if isWrapped(Catalog, "boardRun") then
        -- already wrapped
    elseif type(board_run) == "function" then
        Catalog.boardRun = function(self, action, tile, ...)
            local kind = kindOf(action, ...)
            local link_search = kind == "link" and type(action) == "table"
                and action.link == "search"
            self._orbitshelf_board_at = os.time()
            homeHitBoardSeen(self)
            home_hit.boardrun_n = home_hit.boardrun_n + 1
            home_hit.last_boardrun_kind = kind
            -- hit-area debug: what the tap that reached here actually hit
            -- (whitelisted scalars only, never a table dump)
            local lt = home_hit.last_tap
            sdiag(string.format(
                "home hit boardRun: kind=%s link=%s label=%s tile=%s tile_dimen=%s after_tap=%s",
                tostring(kind or "-"),
                tostring(type(action) == "table" and action.link or "-"),
                tostring(type(action) == "table" and (action.label or action.title) or "-"),
                widgetStr(tile), dimenStr(type(tile) == "table" and tile.dimen or nil),
                lt and ("#" .. lt.seq .. " " .. lt.x .. "," .. lt.y
                    .. " " .. tostring(os.time() - lt.at) .. "s ago") or "none"))
            if kind == "search" or link_search then
                self._orbitshelf_explicit_connect_at = nil
                if lt then home_hit.consumed_seq = lt.seq end
                if wifiOff() then home_hit.explicit_at = nil end
                if wifiOff() then
                    entryDiag("boardRun", self, kind,
                        "own offline prompt/saved search, original not called", action, ...)
                    stripConnect(self, action, ...)
                    local _text, scope, opts = extract(action, ...)
                    local text = qTextOf(action, ...)
                    if text then
                        self._orbitshelf_search_context_at = os.time()
                        offlineSearch(self, "boardRun", text, scope, opts)
                        return true
                    end
                    local params = type(action) == "table"
                        and (action.params or action.opts) or opts
                    return openOwnPrompt(self, "boardRun", params)
                end
                self._orbitshelf_search_context_at = nil
                entryDiag("boardRun", self, kind,
                    "BookOrbit original (Wi-Fi on)", action, ...)
                return board_run(self, action, tile, ...)
            end
            if kind == "connect" or kind == "reconnect" then
                -- test59 reroute: a fresh tap in the header search zone
                -- that lands OUTSIDE the pill tile is the search icon
                -- misclassified as connect (stale/broad hit area), not
                -- the reader tapping Offline. Search, never connect.
                -- A genuine pill tap inside tile_dimen delegates below.
                local tap = home_hit.last_tap
                local d = type(tile) == "table" and tile.dimen or nil
                local inside = type(d) == "table"
                    and type(d.x) == "number" and type(d.y) == "number"
                    and type(d.w) == "number" and type(d.h) == "number"
                    and tap ~= nil and tap.x >= d.x and tap.x < d.x + d.w
                    and tap.y >= d.y and tap.y < d.y + d.h
                if tap and tap.seq > home_hit.consumed_seq
                        and os.time() - tap.at >= 0 and os.time() - tap.at <= 2
                        and searchZoneTap(tap) and not inside then
                    home_hit.consumed_seq = tap.seq
                    self._orbitshelf_explicit_connect_at = nil
                    home_hit.explicit_at = nil
                    sdiag(string.format(
                        "home hit reroute: kind=%s tap #%d %d,%d (%.1f%%,%.1f%%) outside tile_dimen=%s wifi=%s -> search, original connect not called",
                        tostring(kind), tap.seq, tap.x, tap.y,
                        tap.x * 100 / tap.sw, tap.y * 100 / tap.sh,
                        dimenStr(d), wifiState()))
                    if wifiOff() then
                        stripConnect(self, action, ...)
                        return openOwnPrompt(self, "boardRun reroute", {})
                    end
                    self._orbitshelf_search_context_at = nil
                    if type(self.promptSearch) == "function" then
                        return self:promptSearch({})
                    end
                    return board_run(self, { kind = "search", link = "search" },
                        tile, ...)
                end
                if tap and searchZoneTap(tap) and inside then
                    sdiag("home hit: search-zone tap inside pill tile_dimen="
                        .. dimenStr(d) .. " -> genuine pill tap, connects")
                end
            end
            if kind == "connect" or kind == "reconnect" or kind == "shuffle" then
                -- TK Dec 30: no Wi-Fi prompt. Home search is not a toggle;
                -- swipe down and press Search for offline search. Explicit
                -- connect/reconnect/shuffle taps delegate as BookOrbit made them.
                self._orbitshelf_explicit_connect_at = os.time()
                home_hit.explicit_at = os.time()
                self._orbitshelf_search_context_at = nil
                entryDiag("boardRun", self, kind,
                    "explicit tap -> BookOrbit original, no prompt", action, ...)
                return board_run(self, action, tile, ...)
            end
            if kind == "sync" then
                -- the reader tapped sync themselves: let this one chain
                -- through askOrAnswer/connectNow/runConnected, said in the log
                self._orbitshelf_explicit_connect_at = os.time()
                home_hit.explicit_at = os.time()
                self._orbitshelf_search_context_at = nil
                entryDiag("boardRun", self, kind,
                    "explicit connect tap -> BookOrbit original", action, ...)
                return board_run(self, action, tile, ...)
            end
            if kind == "detail" then
                -- test65 (TK Dec 30): the Continue Reading cover tap
                -- (Cover Opens Book Page on) reaches here as
                -- kind=detail, and nothing intercepted it, so Wi-Fi
                -- off it opened BookOrbit's detail page (a cached
                -- detail delegates there in loadBookDetail too)
                -- instead of OrbitShelf's Book Page. Offline, with
                -- the option on, it opens the saved Book Page, the
                -- same rule as a list tap; online, or with the
                -- option off, BookOrbit's own detail page stands.
                local book_id = type(action) == "table" and (action.book_id
                    or action.bookId
                    or (type(action.book) == "table" and action.book.id)) or nil
                if cfg.bs_cover_bookpage and O.boActive() and wifiOff() and book_id then
                    local book = type(action.book) == "table" and action.book or nil
                    if not book and type(action.list) == "table"
                            and type(action.list.books) == "table" then
                        for _i, b in ipairs(action.list.books) do
                            if type(b) == "table" and tonumber(b.id) == tonumber(book_id) then
                                book = b break
                            end
                        end
                    end
                    local okO, done = pcall(openSaved, self, book_id, book)
                    if okO and done then
                        self._orbitshelf_explicit_connect_at = nil
                        home_hit.explicit_at = nil
                        self._orbitshelf_search_context_at = nil
                        entryDiag("boardRun", self, kind,
                            "Wi-Fi off, Cover Opens Book Page -> saved Book Page",
                            action, ...)
                        return true
                    end
                    diag("dashboard detail", tostring(book_id),
                        "could not open saved Book Page:",
                        okO and "not in the saved lists" or tostring(done),
                        "-> BookOrbit original detail page")
                end
                self._orbitshelf_explicit_connect_at = nil
                home_hit.explicit_at = nil
                self._orbitshelf_search_context_at = nil
                entryDiag("boardRun", self, kind,
                    wifiOff() and "BookOrbit original detail page (Cover Opens Book Page off)"
                        or "online -> BookOrbit original detail page", action, ...)
                return board_run(self, action, tile, ...)
            end
            -- any other board tap ends a stale explicit-connect chain; a
            -- kind=wifi tap is the reader's own toggle and delegates as-is
            self._orbitshelf_explicit_connect_at = kind == "wifi" and os.time() or nil
            home_hit.explicit_at = kind == "wifi" and os.time() or nil
            entryDiag("boardRun", self, kind,
                kind == "wifi" and "explicit Wi-Fi toggle -> BookOrbit original"
                    or "BookOrbit original", action, ...)
            return board_run(self, action, tile, ...)
        end
        markWrapped(Catalog, "boardRun")
        sdiag("search hook installed: boardRun (kind=search own prompt when Wi-Fi off, never original; connect only explicit)")
    else
        missing[#missing + 1] = "boardRun"
        sdiag("search hook not installed: BookOrbit has no boardRun")
    end
    -- test56 second layer, if this BookOrbit has them: the connect-asking
    -- entries behind boardRun. Radio off in a search context only is
    -- answered from the saved lists with the connect flag stripped, never
    -- the original; a plain board/Home context (boardContext alone) and an
    -- explicit connect tap delegate to BookOrbit's native handling.
    for _i, name in ipairs({ "askOrAnswer", "connectNow" }) do
        local orig = Catalog[name]
        if isWrapped(Catalog, name) then
            -- already wrapped
        elseif type(orig) == "function" then
            Catalog[name] = function(self, ...)
                local kind = kindOf(...)
                -- test59: kind=connect alone is not proof of an explicit
                -- tap while the search/header guard is armed (the header
                -- misclassification carries that kind); a genuine pill
                -- chain arrives with the boardRun token already live.
                -- Without it, fall through to the saved-search answer.
                if explicitConnect(self, ...)
                        and (explicitFresh() or not guardArmed()) then
                    -- keep the chain spendable by the runConnected behind
                    -- askAgain; do not consume the token here
                    if kind == "connect" or kind == "reconnect" or kind == "sync" then
                        self._orbitshelf_explicit_connect_at = os.time()
                        home_hit.explicit_at = os.time()
                    end
                    entryDiag(name, self, kind,
                        "explicit connect -> BookOrbit original", ...)
                    return orig(self, ...)
                end
                if radioOff() and searchContext(self, ...) then
                    entryDiag(name, self, kind,
                        "saved search answer, Wi-Fi left off, original not called", ...)
                    stripConnect(self, ...)
                    return savedAnswer(self, name, ...)
                end
                entryDiag(name, self, kind, radioOff()
                    and "BookOrbit original (radio off, not search; board/native offline)"
                    or "BookOrbit original (radio on)", ...)
                return orig(self, ...)
            end
            markWrapped(Catalog, name)
            sdiag("search hook installed:", name,
                "(saved answer when radio off in search context only; board delegates, connect only explicit)")
        else
            sdiag("search hook not installed: BookOrbit has no", name)
        end
    end
    -- refresh/reload/listReload of a search list is a connect path too:
    -- Wi-Fi off it re-answers from the saved lists, never BookOrbit's
    -- original. A non-search refresh/reload/listReload with Wi-Fi off
    -- delegates to the original instead, so BookOrbit's native offline
    -- handling runs. Fetching the library list stays saved-only.
    for _i, name in ipairs({ "refresh", "reload", "listReload", "listFetchLibraries" }) do
        local orig = Catalog[name]
        if isWrapped(Catalog, name) then
            -- already wrapped
        elseif type(orig) == "function" then
            Catalog[name] = function(self, ...)
                if not wifiOff() then
                    sdiag(name, "entry: Wi-Fi on -> BookOrbit original")
                    if name == "listReload" then
                        local opts = ...
                        self._orbitshelf_connect = type(opts) == "table" and opts.connect or nil
                        local okR, errR = pcall(orig, self, ...)
                        self._orbitshelf_connect = nil
                        if not okR then error(errR, 0) end
                        return errR
                    end
                    return orig(self, ...)
                end
                if name == "listFetchLibraries" then
                    local libs = {}
                    local okL, data = pcall(savedCollections, self.client)
                    if okL and type(data) == "table" then
                        for _j, l in ipairs(data.libraries or {}) do
                            libs[#libs + 1] = { id = l.id, name = l.name, title = l.name }
                        end
                    end
                    sdiag(name, "entry: Wi-Fi off ->", #libs, "saved libraries, original not called")
                    for i = 1, select("#", ...) do
                        local a = select(i, ...)
                        if type(a) == "function" then pcall(a, libs) end
                    end
                    return libs
                end
                local _text, scope, opts = extract(...)
                local ctx = type(self.current_context) == "table" and self.current_context or {}
                local params = type(ctx.params) == "table" and ctx.params or {}
                local qtext = ctx.query or ctx.q or params.q
                    or (type(opts) == "table" and (opts.q or opts.query))
                local search_params = searchParams(params) and params
                    or searchParams(opts) and opts or nil
                if qtext and qtext ~= "" then
                    sdiag(name, "entry: Wi-Fi off, search list -> saved list, original not called")
                    offlineSearch(self, name, qtext, scope or ctx.scope or params.scope, opts or params)
                elseif search_params then
                    if isWrapped(Catalog, "loadBooks") then
                        sdiag(name, "entry: Wi-Fi off, search/device list -> wrapped loadBooks, original not called")
                        self:loadBooks(search_params, ctx.title, false)
                    else
                        sdiag(name, "entry: Wi-Fi off, search/device list, loadBooks not wrapped -> saved page stands, original not called")
                    end
                elseif ctx.kind == "search" then
                    sdiag(name, "entry: Wi-Fi off, search list with no query -> saved page stands, original not called")
                else
                    sdiag(name, "entry: Wi-Fi off, not a search list -> BookOrbit original (native offline)")
                    return orig(self, ...)
                end
            end
            markWrapped(Catalog, name)
            sdiag("search hook installed:", name, name == "listFetchLibraries"
                and "(saved libraries when Wi-Fi off, never original)"
                or "(search saved when Wi-Fi off; non-search delegates to original/native offline)")
        else
            sdiag("search hook not installed: BookOrbit has no", name)
        end
    end
    -- a generic connected runner, if this BookOrbit has one. test56: a
    -- no-q job in a search context is the Home search before its prompt --
    -- while Wi-Fi is off it never delegates, because delegating is what
    -- turned Wi-Fi on. A plain board/Home job (boardContext alone), an
    -- explicit connect chain (Offline pill/sync token, spent here), and
    -- any other non-search job delegate to BookOrbit's native offline
    -- handling, said in the log.
    local run_connected = Catalog.runConnected
    if type(run_connected) == "function" and not isWrapped(Catalog, "runConnected") then
        Catalog.runConnected = function(self, ...)
            local _text, scope, opts = extract(...)
            local ctx = ctxOf(self)
            local params = type(ctx.params) == "table" and ctx.params or {}
            local qtext = ctx.query or ctx.q or params.q
                or (type(opts) == "table" and (opts.q or opts.query))
            local searching = (qtext and qtext ~= "") or searchParams(params)
                or searchContext(self, ...)
            -- test59: as in askOrAnswer, a bare kind=connect does not
            -- outrank an armed search/header guard without the token
            local explicit = explicitConnect(self, ...)
                and (explicitFresh() or not guardArmed())
            if wifiOff() and not explicit and searching then
                entryDiag("runConnected", self, kindOf(...),
                    "saved search/prompt, Wi-Fi left off, original not called", ...)
                stripConnect(self, ...)
                if qtext and qtext ~= "" then
                    offlineSearch(self, "runConnected", qtext,
                        scope or ctx.scope or params.scope, opts or params)
                elseif searchParams(params) and isWrapped(Catalog, "loadBooks") then
                    self:loadBooks(params, ctx.title, false)
                elseif searching then
                    openOwnPrompt(self, "runConnected", opts)
                end
                return true
            end
            if wifiOff() and explicit then
                -- chain spent for explicitConnect; home_hit.explicit_at
                -- stays until expiry/new search tap so the radio guard
                -- still lets this chain's restore/turn-on through
                self._orbitshelf_explicit_connect_at = nil
                entryDiag("runConnected", self, kindOf(...),
                    "explicit connect -> BookOrbit original", ...)
            else
                entryDiag("runConnected", self, kindOf(...), wifiOff()
                    and "BookOrbit original (Wi-Fi off, not search; board/native offline)"
                    or "BookOrbit original (Wi-Fi on)", ...)
            end
            return run_connected(self, ...)
        end
        markWrapped(Catalog, "runConnected")
        sdiag("search hook installed: runConnected (search saved when Wi-Fi off, never original; board delegates, connect only explicit)")
    elseif type(run_connected) ~= "function" then
        sdiag("search hook not installed: BookOrbit has no runConnected")
    end
    Catalog._orbitshelf_search_hooked = #missing == 0 or nil
    -- env/device-diag markers: which of the test56 layers actually wrapped
    Catalog._orbitshelf_board_run_wrapped = isWrapped(Catalog, "boardRun") or nil
    Catalog._orbitshelf_ask_or_answer_wrapped = isWrapped(Catalog, "askOrAnswer") or nil
    Catalog._orbitshelf_connect_now_wrapped = isWrapped(Catalog, "connectNow") or nil
    Catalog._orbitshelf_run_connected_wrapped = isWrapped(Catalog, "runConnected") or nil
    return missing
end
O._BoCatalog = { installSearchHooks = installSearchHooks, wifiOff = wifiOff,
    isWrapped = isWrapped, test56_board_search = true,
    home_hit = home_hit, searchZoneTap = searchZoneTap,
    installRadioGuard = installRadioGuard, guardArmed = guardArmed,
    savedOpts = savedOpts, truthContext = truthContext,
    armSearchGuard = armSearchGuard } -- exposed for env/device diag

-- test55 install points: module load (bottom of this file, possibly before
-- BookOrbit's catalog exists), the menu toggle, and boot via hookBoLibrary.
-- Whichever runs first may find the catalog or some entries missing, so a
-- failed/partial install retries and every later call re-checks for
-- entries that weren't there before (flags mark only actual wraps).
-- test56: the retry is neither cfg-gated nor capped at a few tries -- the
-- Home boardRun layer must land however late BookOrbit's catalog arrives
-- and whatever the offline toggle read at boot. Backoff caps at 5 minutes
-- and the retry stops on its own once every core entry is wrapped.
-- a require that fails inside the loader leaves a sentinel in
-- package.loaded and every later require fails with "previous error", even
-- once BookOrbit has loaded: clear the sentinel and try once more
local function requireRetry(name)
    local ok, mod = pcall(require, name)
    if not ok and type(package.loaded[name]) == "userdata" then
        package.loaded[name] = nil
        sdiag("hook install: cleared failed require of", name, "and retrying")
        ok, mod = pcall(require, name)
        if not ok and type(package.loaded[name]) == "userdata" then package.loaded[name] = nil end
    end
    return ok, mod
end
local hook_retries, hook_retry_scheduled = 0, false
local function scheduleHookRetry(why)
    if hook_retry_scheduled then return end
    local okU, UIManager = pcall(require, "ui/uimanager")
    if not okU or type(UIManager) ~= "table" or type(UIManager.scheduleIn) ~= "function" then return end
    hook_retries = hook_retries + 1
    hook_retry_scheduled = true
    local delay = ({ 1, 3, 10, 30, 60, 120, 300 })[hook_retries] or 300
    sdiag("hook install incomplete (", why, "); retry", hook_retries, "in", delay, "s")
    UIManager:scheduleIn(delay, function()
        hook_retry_scheduled = false
        sdiag("hook install retry", hook_retries, ": boot/catalog install points again")
        local okLib = O.hookBoLibrary and O.hookBoLibrary()
        if not okLib and O.hookBoCatalog then O.hookBoCatalog() end
    end)
end
if O._BoCatalog then O._BoCatalog.scheduleHookRetry = scheduleHookRetry end

local function hook()
    local ok, Catalog = requireRetry("bookorbit_catalog")
    if not ok or type(Catalog) ~= "table" then
        sdiag("hook install: BookOrbit catalog not there yet")
        scheduleHookRetry("no catalog")
        return false
    end
    local loadBooks, savedPage = Catalog.loadBooks, Catalog.listSavedPage
    local new = type(Catalog.showOfflineBooks) == "function"
    sdiag("hook install: catalog found,", new and "new BookOrbit (showOffline*)" or "old BookOrbit (loadBooks/listSearch)",
        "active", active() and "yes" or "no", "wifiOff", wifiOff() and "yes" or "no")
    local missing = installSearchHooks(Catalog) -- before any unsupported-version return
    -- test63: gutter letter = shared-key letter when OrbitShelf
    -- answered the list (author surname / title key / series key);
    -- BookOrbit's own grouping stands for its own lists
    do
        local okL, ListData = pcall(require, "bookorbit_list_data")
        if okL and type(ListData) == "table" and type(ListData.groupOf) == "function"
                and not ListData._orbitshelf_group then
            ListData._orbitshelf_group = true
            local orig_group = ListData.groupOf
            ListData.groupOf = function(book, ...)
                if type(book) == "table" and book.orbit_letter then
                    return book.orbit_letter
                end
                return orig_group(book, ...)
            end
            sdiag("hook installed: list groupOf (shared-key gutter letter)")
        end
    end
    if #missing > 0 then scheduleHookRetry("missing " .. table.concat(missing, ",")) end
    if new then hookNew(Catalog)
    elseif type(loadBooks) ~= "function" or type(savedPage) ~= "function" then
        logger.warn(TAG, "BookOrbit offline: this BookOrbit version isn't supported (search hooks still installed)")
        sdiag("hook install: unsupported BookOrbit shape; search hooks installed, offline lists not")
        scheduleHookRetry("unsupported shape")
        return false
    end

    if new and type(Catalog.loadBooks) == "function" and not isWrapped(Catalog, "loadBooksSaved") then
    -- test63 (TK Dec 30 cache rule + revised8 sort pics): with the
    -- Offline Library saved, a BookOrbit book list is answered from
    -- the saved lists even with Wi-Fi on, so online and offline
    -- order/buckets/gutter match by construction. The list updates
    -- on Wi-Fi/Sync by the Offline Library update setting. An
    -- explicit connect/refresh, a search, or a list the saved data
    -- cannot answer still goes to BookOrbit/the server as before.
    local inner_load_new = Catalog.loadBooks
    function Catalog:loadBooks(params, title, push, opts)
        self._orbitshelf_title = title
        if active() and not (opts and opts.connect) and not self._orbitshelf_connect
                and not (params and params.ids) and not searchParams(params) then
            local q = {}
            for k, v in pairs(params or {}) do q[k] = v end
            local okS, size = pcall(function()
                if not q.sort then
                    local sort, order = self:listDefaultSort()
                    q.sort, q.order = sort, q.order or order
                end
                q.order = self:effectiveOrder(q)
                local kind = self:listKind({ kind = "books", params = q })
                return math.min(100, self:listCapacity(kind, self:listView(kind), q))
            end)
            if not okS then diag("skipped, BookOrbit list setup failed:", tostring(size)) end
            local res = okS and tryAnswer(q, size, title, extraFor(self, q))
            if res then
                -- Bear test63 audit HIGH: a saved answer on Wi-Fi
                -- shadows the server; say so every time, with the
                -- saved list's age, so stale data is never silent
                sdiag("loadBooks entry: saved lists answer (Wi-Fi", wifiOff() and "off" or "on",
                    ") sort", tostring(q.sort), "total", tostring(res.body.total),
                    "saved-list age min", tostring(math.floor((os.time() - (tonumber(res.saved_at) or os.time())) / 60)),
                    wifiOff() and "" or "SHADOWS server until update/Sync")
                return self:showBookPage(res.body, q, title or "", push ~= false,
                    savedOpts(res.body.total, { not_on_device_filter = false, complete = true }))
            end
            sdiag("loadBooks entry: saved lists cannot answer -> BookOrbit original")
        end
        return inner_load_new(self, params, title, push, opts)
    end
    markWrapped(Catalog, "loadBooksSaved")
    sdiag("hook installed: loadBooks (saved lists answer, explicit connect delegates)")
    end

    if not new then
    -- Wi-Fi off: show the list without asking to connect (the band's tap still
    -- does). This layer sits over the search wrapper above: a search/Device
    -- list delegates only to that wrapped path, never to the original.
    local inner_load = Catalog.loadBooks
    if type(inner_load) == "function" and not isWrapped(Catalog, "loadBooksOffline") then
    function Catalog:loadBooks(params, title, push, opts)
        self._orbitshelf_title = title
        if searchParams(params) and wifiOff() then
            sdiag("loadBooks entry: search/device, Wi-Fi off -> wrapped search path")
            return inner_load(self, params, title, push, opts)
        end
        if active() and not (opts and opts.connect) and wifiOff() then
            local q = {}
            for k, v in pairs(params or {}) do q[k] = v end
            local okS, size = pcall(function()
                if not q.sort then
                    q.sort, q.order = self:listDefaultSort()
                end
                q.order = self:effectiveOrder(q)
                local kind = self:listKind({ kind = "books", params = q })
                return math.min(100, self:listCapacity(kind, self:listView(kind), q, { offline = true }))
            end)
            if not okS then diag("skipped, BookOrbit list setup failed:", tostring(size)) end
            local res = okS and tryAnswer(q, size, title, extraFor(self, q))
            if res then
                return self:showBookPage(res.body, q, title or "", push ~= false,
                    { offline_saved_at = res.saved_at or 0 })
            end
        end
        return inner_load(self, params, title, push, opts)
    end
    markWrapped(Catalog, "loadBooksOffline")
    sdiag("hook installed: loadBooks (old BookOrbit offline lists over wrapped search path)")
    end

    -- Wi-Fi off: the Authors and Series pages from the saved list; the band's
    -- tap still connects. A section search delegates to the wrapped path.
    local inner_section = Catalog.loadSection
    if type(inner_section) == "function" and not isWrapped(Catalog, "loadSectionOffline") then
        function Catalog:loadSection(section, opts)
            local o = opts or {}
            if o.q and o.q ~= "" and wifiOff() then
                sdiag("loadSection entry: section search, Wi-Fi off -> wrapped search path")
                return inner_section(self, section, opts)
            end
            if (section == "authors" or section == "series") and active() and not self._orbitshelf_connect
                    and not o.dashboard_source_index and wifiOff() then
                local ok, shownIt = pcall(showSection, self, section, o)
                if ok and shownIt then return end
                if not ok then logger.warn(TAG, "BookOrbit offline section failed:", shownIt) end
            end
            return inner_section(self, section, opts)
        end
        markWrapped(Catalog, "loadSectionOffline")
        sdiag("hook installed: loadSection (old BookOrbit offline sections over wrapped search path)")
    elseif type(inner_section) ~= "function" then
        sdiag("section hook not installed: BookOrbit has no loadSection")
    end
    -- listReload is wrapped in installSearchHooks (search saved Wi-Fi off;
    -- non-search delegates to BookOrbit's original/native offline)
    -- Wi-Fi on, server not answering: BookOrbit's own saved page first, then
    -- ours. Wi-Fi off, a search/Device query is ours or empty, never original.
    if type(savedPage) == "function" and not isWrapped(Catalog, "listSavedPage") then
    function Catalog:listSavedPage(query, err)
        if searchParams(query) and wifiOff() then
            searchDiag("listSavedPage", query.q, query.libraryId or query.scope)
            return tryAnswer(query, query.size, self._orbitshelf_title, extraFor(self, query))
                or { saved_at = 0, body = { items = {}, total = 0, page = 1,
                    size = tonumber(query.size) or 50, hasNext = false, hasPrevious = false } }
        end
        local saved = savedPage(self, query, err)
        if saved or type(err) == "number" or not active() then return saved end
        return tryAnswer(query, query.size, self._orbitshelf_title, extraFor(self, query))
    end
    markWrapped(Catalog, "listSavedPage")
    sdiag("hook installed: listSavedPage")
    end

    end -- (3.13.0 and before)

    -- search hooks installed above (installSearchHooks, earliest entry)

    -- a book not on the device, tapped or held in an offline list: OrbitShelf's Book Page
    -- or book sheet instead of "not on this device"
    local listRun = Catalog.listRun
    if type(listRun) == "function" and not isWrapped(Catalog, "listRun") then
        function Catalog:listRun(action, region, hold)
            local context = self.current_context or {}
            local book = action and action.book
            -- test64b (0.2b): only offline does a tap/hold in a saved
            -- list open OrbitShelf's Book Page/sheet. Online it falls
            -- through to BookOrbit's original listRun, which opens its
            -- own detail page. (Cover Opens Book Page is Bookshelf's
            -- tap option in orbitshelf_source.lua, not this path.)
            local ours = active() and (context.list_offline or context.orbitshelf
                    or context.orbitshelf_saved) and book
                and (hold or action.kind == "open-book")
                and not self:isBulkSelectionActive()
            if ours and wifiOff() then
                -- test53: on-device too (Stranger: tap offline gave no Book Page).
                -- Offline tap/hold = saved Book Page/sheet with description.
                local path, where = onKobo(self, book.id)
                local okO, done = pcall(openSaved, self, book.id, book, hold)
                if okO and done then
                    diag("opened", tostring(book.id), hold and "(hold)" or "(tap)",
                        path and ("on device via " .. where) or "not on device")
                    return
                end
                diag("could not open", tostring(book.id), okO and "not in the saved lists" or tostring(done),
                    path and ("on device via " .. where) or "not on device")
            elseif ours then
                diag("online", hold and "(hold)" or "(tap)", tostring(book.id),
                    "-> BookOrbit original detail page")
            end
            return listRun(self, action, region, hold)
        end
        markWrapped(Catalog, "listRun")
    elseif type(listRun) ~= "function" then
        sdiag("tap hook not installed: BookOrbit has no listRun")
    end

    -- test64b: every list redraw re-reads the real Wi-Fi state into the
    -- context first, so the Offline pill/band and toolbar follow Wi-Fi
    -- even on a saved-answer list or after Wi-Fi changes while it is open
    for _i, name in ipairs({ "updateListPage", "updateItems" }) do
        local orig = Catalog[name]
        if type(orig) == "function" and not isWrapped(Catalog, name .. "Truth") then
            Catalog[name] = function(self, ...)
                truthContext(self.current_context)
                return orig(self, ...)
            end
            markWrapped(Catalog, name .. "Truth")
            sdiag("hook installed:", name, "(list offline truth follows Wi-Fi)")
        end
    end
    -- a saved-answer page's next page is answered from the saved lists
    -- on demand (loadBooks), never prefetched from the server behind it
    local prefetch = Catalog.prefetchNextPage
    if type(prefetch) == "function" and not isWrapped(Catalog, "prefetchNextPage") then
        function Catalog:prefetchNextPage(...)
            local ctx = self.current_context
            if type(ctx) == "table" and ctx.orbitshelf_saved then
                diag("prefetch skipped: saved-answer list")
                return
            end
            return prefetch(self, ...)
        end
        markWrapped(Catalog, "prefetchNextPage")
        sdiag("hook installed: prefetchNextPage (no server prefetch behind a saved page)")
    end

    -- Wi-Fi off: opening BookOrbit shows the saved Home without asking to connect
    local shouldRefresh = Catalog.shouldRefreshDashboardOnOpen
    -- (the next BookOrbit never asks for Wi-Fi to browse)
    if not new and type(shouldRefresh) == "function" and not isWrapped(Catalog, "shouldRefreshDashboardOnOpen") then
        function Catalog:shouldRefreshDashboardOnOpen()
            if active() and not require("ui/network/manager"):isConnected() then
                local ok, saved = pcall(self.dashboardCache, self)
                if ok and saved then
                    self.prefer_cached_dashboard = true
                    diag("saved Home shown, Wi-Fi left off")
                    return false
                end
                diag("no saved Home, BookOrbit asks to connect")
            end
            return shouldRefresh(self)
        end
        markWrapped(Catalog, "shouldRefreshDashboardOnOpen")
    elseif not new and type(shouldRefresh) ~= "function" then
        sdiag("Home hook not installed: BookOrbit has no shouldRefreshDashboardOnOpen")
    end

    -- know which books are on this device before Home is first drawn, or it says Download
    -- instead of Resume (late with Wi-Fi on, never with it off) and has no finish forecast
    local initial = Catalog.initialDashboardContext
    if type(initial) == "function" and not isWrapped(Catalog, "initialDashboardContext") then
        function Catalog:initialDashboardContext(...)
            homeHitBoardSeen(self)
            if active() then
                local ok, err = pcall(function()
                    require("bookorbit_state_manager").onDeviceMaps()
                    self:refreshOnDevice()
                end)
                if not ok then diag("on-device books not read:", tostring(err)) end
            end
            return initial(self, ...)
        end
        markWrapped(Catalog, "initialDashboardContext")
    elseif type(initial) ~= "function" then
        sdiag("Home hook not installed: BookOrbit has no initialDashboardContext")
    end

    -- Wi-Fi off: Shelves (collections) from the saved ones, and never a Wi-Fi ask
    local loadShelves = Catalog.loadShelves
    if not new and type(loadShelves) == "function" and not isWrapped(Catalog, "loadShelves") then
        function Catalog:loadShelves(opts)
            local o = opts or {}
            if active() and not (o.connect or self._orbitshelf_connect or o.dashboard_source_index)
                    and not require("ui/network/manager"):isConnected() then
                local ok, done = pcall(showShelves, self, o)
                if not (ok and done) then
                    if not ok then logger.warn(TAG, "BookOrbit offline shelves failed:", done) end
                    require("ui/uimanager"):show(require("ui/widget/infomessage"):new{
                        text = O._("Collections aren't saved yet. Turn Wi-Fi on, wait a minute, then try again.") })
                end
                return
            end
            return loadShelves(self, opts)
        end
        markWrapped(Catalog, "loadShelves")
    elseif not new and type(loadShelves) ~= "function" then
        sdiag("shelves hook not installed: BookOrbit has no loadShelves")
    end

    for _i, name in ipairs({ "refreshDashboardOnOpen", "loadDashboardRoot" }) do
        local orig = Catalog[name]
        if type(orig) == "function" and not isWrapped(Catalog, name) then
            Catalog[name] = function(self, ...)
                homeHitBoardSeen(self)
                local ctx = type(self.current_context) == "table" and self.current_context or {}
                if wifiOff() and ((ctx.query and ctx.query ~= "") or searchParams(ctx.params)) then
                    sdiag(name, "entry: Wi-Fi off, search list -> skipped, original not called")
                    return
                end
                local r = orig(self, ...)
                if save_coll_timer then require("ui/uimanager"):unschedule(save_coll_timer) end
                save_coll_timer = function() save_coll_timer = nil saveCollections() end
                require("ui/uimanager"):scheduleIn(5, save_coll_timer)
                return r
            end
            markWrapped(Catalog, name)
            sdiag("hook installed:", name)
        elseif type(orig) ~= "function" then
            sdiag("hook not installed: BookOrbit has no", name)
        end
    end

    -- "saved just now" for hours: KOReader reads BookOrbit's UTC times as local ones, so
    -- anything younger than the time-zone offset looked new. Shift "now" by the same error.
    local okB, BoardData = pcall(require, "bookorbit_board_data")
    local okD, datetime = pcall(require, "datetime")
    if not new and okB and okD and type(BoardData.relativeDay) == "function" and datetime.stringISO8601ToSeconds
            and not isWrapped(BoardData, "relativeDay") then
        local relativeDay = BoardData.relativeDay
        BoardData.relativeDay = function(iso, now)
            if type(iso) == "string" and iso:match("Z$") then
                local ok, shifted = pcall(function()
                    local utc = os.date("!*t")
                    utc.isdst = nil
                    local offset = os.time() - os.time(utc)
                    local y, m, d, h, mi, s = iso:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
                    local right = os.time({ year = y, month = m, day = d, hour = h, min = mi, sec = s }) + offset
                    return (now or os.time()) + datetime.stringISO8601ToSeconds(iso) - right
                end)
                if ok then now = shifted end
            end
            return relativeDay(iso, now)
        end
        markWrapped(BoardData, "relativeDay")
    end

    -- Wi-Fi off: tapping a book that is on this device opens its Book Page (online taps
    -- stay as BookOrbit has them). A page BookOrbit never fetched is made from what's here.
    local onSelect = Catalog.onMenuSelect
    if type(onSelect) == "function" and not isWrapped(Catalog, "onMenuSelect") then
        function Catalog:onMenuSelect(item)
            if active() and item and (item.kind == "dashboard-book" or item.kind == "book")
                    and not require("ui/network/manager"):isConnected() then
                self._orbitshelf_tapped = item.book
                -- test67 (TK fail, Bear ruling): item.resume is the
                -- Continue Reading resume/open-book tap. With Open
                -- Book Only From Buttons off, pressing anywhere there
                -- opens the book to read, so resume is not stripped;
                -- buttons-only on keeps the strip, and kind=book list
                -- taps (no resume) keep Book Page/detail as before.
                -- Cover kind=detail is untouched. Offline only: this
                -- wrapper already runs Wi-Fi off only.
                if item.resume and cfg.bs_buttons_only then
                    local copy = {}
                    for k, v in pairs(item) do copy[k] = v end
                    copy.resume = false
                    item = copy
                end
            end
            return onSelect(self, item)
        end
        markWrapped(Catalog, "onMenuSelect")
    end
    local loadDetail = Catalog.loadBookDetail
    if type(loadDetail) == "function" and not isWrapped(Catalog, "loadBookDetail") then
        function Catalog:loadBookDetail(book_id, opts)
            local o = opts or {}
            if active() and not connected() then
                -- test53: offline + no cached detail = saved Book Page with saved
                -- description, REGARDLESS of on-device (was: on-device delegated to
                -- BookOrbit's own page -> "Connect to see description", Stranger).
                -- A cached detail keeps BookOrbit's own page.
                local cached
                if type(self.cachedBookDetail) == "function" then
                    local okC, c = pcall(self.cachedBookDetail, self, book_id)
                    cached = okC and c or nil
                end
                local path, where = onKobo(self, book_id)
                if not cached then
                    local tapped = self._orbitshelf_tapped
                    if not (type(tapped) == "table" and tonumber(tapped.id) == tonumber(book_id)) then
                        tapped = shown[tonumber(book_id)] and toItem(shown[tonumber(book_id)]) or tapped
                    end
                    local okO, opened = pcall(openSaved, self, book_id, tapped)
                    if okO and opened then
                        diag("book", tostring(book_id), "offline, detail uncached:",
                            path and ("on device via " .. where) or "not on device",
                            "-> saved Book Page")
                        return
                    end
                    if not okO then logger.warn(TAG, "BookOrbit offline book failed:", opened) end
                    diag("book", tostring(book_id), "offline, detail uncached, nothing saved about it:",
                        path and ("on device via " .. where) or "not on device")
                    if not new and not path then
                        O.Genres.note(O._("Not saved offline. Turn Wi-Fi on to open it."), true)
                        return
                    end
                    -- on-device with nothing saved: fall through to the synthetic
                    -- page below (old BookOrbit) / BookOrbit's own (new)
                else
                    diag("book", tostring(book_id), "offline, cached detail -> BookOrbit page",
                        path and ("on device via " .. where) or "not on device")
                    return loadDetail(self, book_id, opts)
                end
                if new then return loadDetail(self, book_id, opts) end
                local ok, done = pcall(function()
                    if not path then return false end
                    local book = self._orbitshelf_tapped
                    if not (book and book.id == book_id) then
                        book = shown[book_id] and toItem(shown[book_id])
                    end
                    if not book then return false end
                    local file_id
                    for id, pth in pairs(self.on_device_files or {}) do
                        if pth == path then file_id = id break end
                    end
                    local authors = {}
                    for _i, a in ipairs(book.authors or {}) do
                        authors[#authors + 1] = type(a) == "table" and a.name or a
                    end
                    self:showBookDetail({ id = book_id, title = book.title, authors = authors,
                        seriesName = book.seriesName, seriesIndex = book.seriesIndex,
                        description = book.description or book.summary,
                        genres = book.genres, tags = book.tags,
                        readStatus = book.readStatus, progressPercentage = book.progressPercentage,
                        files = { { id = file_id, role = "primary",
                            format = (path:match("%.([^./]+)$") or ""):lower() } } },
                        { stale = true, push = o.push, list = o.list })
                    return true
                end)
                if ok and done then return end
                if not ok then logger.warn(TAG, "BookOrbit offline book page failed:", done) end
            end
            return loadDetail(self, book_id, opts)
        end
        markWrapped(Catalog, "loadBookDetail")
    elseif type(loadDetail) ~= "function" then
        sdiag("book page hook not installed: BookOrbit has no loadBookDetail")
    end

    sdiag("hooks:", new and "new BookOrbit (showOffline*)" or "old BookOrbit (loadBooks/listSearch)",
        "showOfflineSearch", type(Catalog.showOfflineSearch) == "function" and "yes" or "no",
        "listSearch", type(Catalog.listSearch) == "function" and "yes" or "no",
        "loadBookDetail", type(Catalog.loadBookDetail) == "function" and "yes" or "no",
        "listRun", type(Catalog.listRun) == "function" and "yes" or "no")
    Catalog._orbitshelf_offline = true
    return true
end
O.hookBoCatalog = hook
if O._BoCatalog then O._BoCatalog.hook = hook end

-- ---- the picked library, with Wi-Fi on ----------------------------------------------------
-- OrbitShelf's Library choice in BookOrbit: its book lists, its Authors and Series and the
-- Home counts. Needs no BookOrbit Tweaks. The server takes one library for a book list and
-- none for the other two, so those are worked out from the picked libraries' books.

local MAX_BOOKS = 3000 -- 30 requests; more than this keeps the server's own answer

local function picked()
    if not (O.boActive() and O.libraryChoice) then return nil end
    local mode, ids = O.libraryChoice()
    if mode == "custom" and #ids > 0 then return ids end
end

-- every book of the picked libraries; false: too many; nil and why: a request failed
local function pickedBooks(client, ids)
    local books = {}
    for _i, id in ipairs(ids) do
        local page = 1
        repeat
            local body, err, errbody = client:catalogBooks({ libraryId = id, sort = "title",
                page = page, size = 100 })
            if type(body) ~= "table" or type(body.items) ~= "table" then
                return nil, err or "bad response", errbody
            end
            if #books + (tonumber(body.total) or 0) - (page - 1) * 100 > MAX_BOOKS then return false end
            for _j, book in ipairs(body.items) do books[#books + 1] = book end
            page = page + 1
        until not body.hasNext or #body.items == 0
    end
    return books
end

local function serverGroups(books, section, needle)
    local ListData = require("bookorbit_list_data")
    local by, list = {}, {}
    for _i, book in ipairs(books) do
        local names = {}
        if section == "series" then
            if tonumber(book.seriesId) and type(book.seriesName) == "string" then names[1] = book.seriesName end
        else
            for _j, a in ipairs(type(book.authors) == "table" and book.authors or {}) do
                if type(a) == "string" and a ~= "" then names[#names + 1] = a end
            end
        end
        for _j, name in ipairs(names) do
            local key = section == "series" and tonumber(book.seriesId) or name
            local g = by[key]
            if not g and (needle == "" or lower(name):find(needle, 1, true)) then
                local skey = section == "series" and lower(name) or authorSortKey(name)
                g = { name = name, key = key, lower = skey, letter = ListData.letterOf(skey),
                    members = {}, finished = 0, reading = 0, who = {}, seen = {} }
                by[key] = g
                list[#list + 1] = g
            end
            if g then
                local state = ListData.stateOf(book)
                g.members[#g.members + 1] = { book = book, state = state }
                if state == "finished" then g.finished = g.finished + 1
                elseif state == "reading" then g.reading = g.reading + 1 end
                local first = section == "series" and type(book.authors) == "table" and book.authors[1]
                if type(first) == "string" and not g.seen[first] then
                    g.seen[first] = true
                    g.who[#g.who + 1] = first
                end
            end
        end
    end
    return list
end

local function serverEntry(g, section)
    local series = section == "series"
    if series then
        table.sort(g.members, function(a, b)
            return (tonumber(a.book.seriesIndex) or 0) < (tonumber(b.book.seriesIndex) or 0)
        end)
    end
    local previews, states = {}, {}
    for k, member in ipairs(g.members) do
        if k <= 3 then previews[k] = member.book end
        states[k] = member.state
    end
    return { id = series and ("series:" .. g.key) or g.name, seriesId = series and g.key or nil,
        title = g.name, section = section, letter = g.letter, count = #g.members,
        finishedCount = g.finished, readingCount = g.reading, previewBooks = previews,
        authorNames = series and g.who or nil, memberStates = series and states or nil }
end

-- one page of Authors or Series, the shape the server sends
local function serverSection(list, section, query)
    local sort, filter = query.sort or "name", query.filter or ""
    if filter ~= "" then
        local kept = {}
        for _i, g in ipairs(list) do
            if g[filter] > 0 then kept[#kept + 1] = g end
        end
        list = kept
    end
    table.sort(list, function(a, b)
        if sort == "books" then
            if #a.members ~= #b.members then return #a.members > #b.members end
            return a.lower < b.lower
        end
        if sort == "name_desc" then a, b = b, a end
        if a.letter ~= b.letter then return a.letter < b.letter end
        return a.lower < b.lower
    end)
    local size = math.max(1, tonumber(query.size) or 60)
    local start = tonumber(query.offset) or ((tonumber(query.page) or 1) - 1) * size
    local items, buckets, seen = {}, {}, {}
    for n = start + 1, math.min(#list, start + size) do
        items[#items + 1] = serverEntry(list[n], section)
    end
    if sort ~= "books" then
        for n, g in ipairs(list) do
            if not seen[g.letter] then
                seen[g.letter] = true
                buckets[#buckets + 1] = { key = g.letter, index = n - 1 }
            end
        end
    end
    return { items = items, total = #list, size = size, page = math.floor(start / size) + 1,
        offset = query.offset and start or nil, hasNext = start + #items < #list,
        hasPrevious = start > 0, buckets = sort ~= "books" and buckets or nil,
        query = query.q, sort = query.sort, filter = query.filter }
end

-- the picked libraries as one list: the server takes one library at a time (test 20)
local MERGE_MAX = 3000 -- books read from one library for one page

local function sortKey(book, sort)
    if sort == "author" then
        local a = type(book.authors) == "table" and book.authors[1] or nil
        return authorSortKey(type(a) == "table" and a.name or a)
            .. "\1" .. lower(book.title)
    end
    if sort == "series" then
        return lower(book.seriesName) .. "\1" .. string.format("%012.3f", tonumber(book.seriesIndex) or 0)
    end
    if sort == "recently_added" then return tostring(book.addedAt or "") end
    if sort == "recently_read" then return tostring(book.lastReadAt or "") end
    return lower(book.title)
end

-- the A-Z strip of the joined list: each letter starts after every library's earlier books
local function mergedBuckets(lists, desc)
    local keys, seen = {}, {}
    for _i, l in ipairs(lists) do
        if type(l.buckets) ~= "table" then return nil end
        for _j, b in ipairs(l.buckets) do
            if not seen[b.key] then
                seen[b.key] = true
                keys[#keys + 1] = b.key
            end
        end
    end
    table.sort(keys, function(a, b) if desc then return a > b end return a < b end)
    local out = {}
    for _i, key in ipairs(keys) do
        local index = 0
        for _j, l in ipairs(lists) do
            local at = l.total
            for _k, b in ipairs(l.buckets) do
                if (desc and b.key <= key) or (not desc and b.key >= key) then
                    at = b.index
                    break
                end
            end
            index = index + at
        end
        out[#out + 1] = { key = key, index = index }
    end
    return out
end

-- one page of the joined list; false: too deep to read from the server
local function mergedPage(client, books_, ids, params)
    local sort = params.sort or "title"
    local order = params.order or ((sort == "recently_added" or sort == "recently_read") and "desc" or "asc")
    local desc = order == "desc"
    local size = math.max(1, math.floor(tonumber(params.size) or 20))
    local offset = tonumber(params.offset) or (math.max(1, tonumber(params.page) or 1) - 1) * size
    local need = offset + size
    if need > MERGE_MAX then return false end
    local lists, total, requests = {}, 0, 0
    for _i, id in ipairs(ids) do
        local l = { items = {} }
        for page = 1, math.ceil(MERGE_MAX / 100) do
            local q = {}
            for k, v in pairs(params) do q[k] = v end
            q.libraryId, q.page, q.size, q.offset = id, page, 100, nil
            local body, err, errbody = books_(client, q)
            requests = requests + 1
            if type(body) ~= "table" or type(body.items) ~= "table" then return nil, err, errbody end
            for _j, book in ipairs(body.items) do l.items[#l.items + 1] = book end
            l.total = tonumber(body.total) or l.total
            l.buckets = l.buckets or body.buckets
            if #l.items >= need or #body.items == 0 or not body.hasNext then break end
        end
        l.total = l.total or #l.items
        total = total + l.total
        lists[#lists + 1] = l
    end
    local at, keys, items = {}, {}, {}
    for i = 1, #lists do at[i] = 1 end
    for n = 1, math.min(need, total) do
        local best, best_key
        for i, l in ipairs(lists) do
            local book = l.items[at[i]]
            if book then
                keys[book] = keys[book] or sortKey(book, sort)
                local key = keys[book]
                if not best or (desc and key > best_key) or (not desc and key < best_key) then
                    best, best_key = i, key
                end
            end
        end
        if not best then break end
        if n > offset then items[#items + 1] = lists[best].items[at[best]] end
        at[best] = at[best] + 1
    end
    local counts = {}
    for i, l in ipairs(lists) do counts[i] = tostring(ids[i]) .. ":" .. tostring(l.total) end
    diag("merged list:", table.concat(counts, " "), "total", total, "shown", #items, "offset", offset,
        "sort", sort, order, "requests", requests)
    return {
        items = items, total = total, page = math.floor(offset / size) + 1, size = size,
        offset = params.offset and offset or nil,
        buckets = params.buckets and mergedBuckets(lists, desc) or nil,
        hasNext = offset + size < total, hasPrevious = offset > 0,
    }
end

-- test 48 (Board 172, made to happen on a PC): BookOrbit keeps the newest 600 covers in the folder
-- both use and deletes the rest, the first time it saves one itself: with a library saved
-- offline that is most of its covers. Its clean-up stands down while anything is saved;
-- OrbitShelf's Clean Up Cache does the job (old versions, half files), and only Delete Offline
-- lets covers go. On whether or not Offline Library In BookOrbit is.
local function savedOffline()
    local f = O.dataDir() .. "/details/ids.txt"
    return (O.lfs.attributes(f, "size") or 0) > 8 or (O.Offline and O.Offline.count() or 0) > 0
end
function O.hookBoCovers(Catalog)
    local prune = Catalog.pruneThumbnailCache
    if type(prune) == "function" and not isWrapped(Catalog, "pruneThumbnailCache") then
        function Catalog:pruneThumbnailCache(...)
            local okS, saved = pcall(savedOffline)
            if not okS or saved then
                self.thumbnail_cache_pruned, self.thumbnail_prune_state = true, nil
                self.thumbnail_cache_files = 0
                if not O._prune_said then O._prune_said = true diag("BookOrbit's cover clean-up skipped: covers are saved offline") end
                return
            end
            return prune(self, ...)
        end
        markWrapped(Catalog, "pruneThumbnailCache")
        Catalog._orbitshelf_covers = true
    elseif type(prune) ~= "function" then
        logger.warn(TAG, "BookOrbit's cover clean-up not found: saved covers may go")
    end
    -- a cover saved here shows in BookOrbit under whatever version it asks for, unless the asked one
    -- is newer (the next BookOrbit names covers by when the cover changed, not the book: every
    -- saved one would have been fetched again)
    local entryOf = Catalog.thumbnailEntry
    if type(entryOf) == "function" and not isWrapped(Catalog, "thumbnailEntry") then
        function Catalog:thumbnailEntry(book)
            local e = entryOf(self, book)
            if e and not e.exists and type(book) == "table" and not book.author_photo then
                -- not "looked for once": a cover that lands later (the save,
                -- a fetch for this page) shows on the next ask for this entry.
                -- The version BookOrbit asks for is passed on, and the exact
                -- file is checked before a miss is believed.
                local want = type(e.path) == "string" and e.path:match("_(%d+)%.jpg$") or nil
                local p = exactCover(book.id, want)
                if not p then
                    local okP, got = pcall(O.coverPathFor, tonumber(book.id), want)
                    p = okP and got or nil
                end
                local have = p and p:match("_(%d+)%.jpg$")
                if have and want and #have == #want and have >= want and O.lfs.attributes(p, "mode") == "file" then
                    e.path, e.exists = p, true
                elseif have and not want and O.lfs.attributes(p, "mode") == "file" then
                    e.path, e.exists = p, true
                end
            end
            return e
        end
        markWrapped(Catalog, "thumbnailEntry")
    end
end

-- test 48 (TK Dec 26, photos: Books + Bulk Books picked, Home still said 157 books and 68 authors
-- with Wi-Fi off; Dec 25: the count only changed after reopening): Home's Library, Authors and
-- Series counts, Recently added and the cover strips come from the saved lists of the picked
-- Library while Wi-Fi is off, or while the saved Home is another Library's. What you read, the
-- streak and the week stay as BookOrbit last sent them
function O.hookBoHome(Catalog)
    local cacheOf = Catalog.dashboardCache
    if isWrapped(Catalog, "dashboardCache") or type(cacheOf) ~= "function" then return end
    function Catalog:dashboardCache()
        local cached = cacheOf(self)
        if type(cached) ~= "table" or not O.boActive() then return cached end
        local okH, home = pcall(function()
            local lib = activeLibrary() or "all"
            local off = not connected()
            if not (off and cfg.offline_library) and not (cached._orbit_library and cached._orbit_library ~= lib) then return cached end
            local src = source("sort=title")
            if not src then return cached end
            local newest = source("sort=recently_added")
            local sig = tostring(cached) .. "|" .. tostring(cached.generatedAt) .. "|" .. tostring(cached.savedAt) .. "|" .. src.sig .. "|" .. lib .. tostring(off)
            if home_memo and home_memo.sig == sig then return home_memo.home end
            local n = countsOf(src, lib ~= "all" and lib or nil)
            local copy = {}
            for k, v in pairs(cached) do copy[k] = v end
            copy.totalBooks, copy._orbit_total, copy._orbit_library = n.n or src.n, nil, lib
            copy.browseCounts = {}
            for k, v in pairs(type(cached.browseCounts) == "table" and cached.browseCounts or {}) do copy.browseCounts[k] = v end
            copy.browseCounts.authors, copy.browseCounts.series = n.authors, n.series
            if newest then
                copy.boardShelves = {}
                for k, v in pairs(type(cached.boardShelves) == "table" and cached.boardShelves or {}) do copy.boardShelves[k] = v end
                local list = {}
                for i = 1, newest.n do
                    if #list >= 12 then break end
                    local rec = newest.page(i)
                    if rec and rec.bookorbit_id and inLibrary(rec.bookorbit_id, lib ~= "all" and lib or nil) then
                        shownPut(rec.bookorbit_id, rec)
                        list[#list + 1] = toItem(rec)
                    end
                end
                copy.boardShelves["recently-added"] = list
            end
            home_memo = { sig = sig, home = copy }
            diag("Home from the saved lists: Library", lib, n.n, "books,", n.authors, "authors,", n.series, "series")
            return copy
        end)
        if not okH then logger.warn(TAG, "BookOrbit Home from the saved lists failed:", home) return cached end
        return home
    end
    markWrapped(Catalog, "dashboardCache")
    Catalog._orbitshelf_home = true
end

local function hookLibrary()
    local ok, Api = requireRetry("bookorbit_api")
    if not ok or type(Api) ~= "table" or type(Api.catalogBooks) ~= "function" then
        sdiag("hook install (boot): BookOrbit api not there yet")
        scheduleHookRetry("no api")
        return false
    end
    local books_, section_, home_ = Api.catalogBooks, Api.catalogSection, Api.catalogDashboard

    if not isWrapped(Api, "catalogBooks") then
    function Api:catalogBooks(params)
        -- API-level search entry: Wi-Fi off, saved answer or empty, never the
        -- server call (which is where a connect ask would come from)
        if searchParams(params) and wifiOff() then
            searchDiag("catalogBooks", params.q, params.libraryId or params.scope)
            local saved = tryAnswer(params, params.size, nil, extraFor({ client = self }, params))
            if saved then return saved.body end
            sdiag("search/device catalogBooks: saved empty, Wi-Fi left off")
            return { items = {}, total = 0, page = tonumber(params.page) or 1,
                size = tonumber(params.size) or 50, hasNext = false, hasPrevious = false }
        end
        local multi = params and params._orbit_multi
        if multi then
            local clean = {}
            for k, v in pairs(params) do if k ~= "_orbit_multi" then clean[k] = v end end
            params = clean
            local many = picked()
            if many and #many > 1 then
                if params.libraryId or params.ids or params.collectionId or params.smartScopeId
                        or not SORTS[params.sort or "title"] then
                    diag("merged list skipped; libraryId:", tostring(params.libraryId), "sort:", tostring(params.sort))
                else
                    local body, err, errbody = mergedPage(self, books_, many, params)
                    if body ~= false then return body, err, errbody end
                    -- deep in a very big list: from the saved lists
                    local saved = tryAnswer(params, params.size, nil, {})
                    if saved then
                        diag("merged list: page from the saved list")
                        return saved.body
                    end
                    diag("merged list: no saved list for this page, the server's own answer")
                end
            end
        end
        local ids = picked()
        if ids and #ids == 1 and (params == nil or params.libraryId == nil) then
            local q = {}
            for k, v in pairs(params or {}) do q[k] = v end
            q.libraryId = ids[1]
            params = q
        end
        return books_(self, params)
    end
    markWrapped(Api, "catalogBooks")
    Api._orbitshelf_library = true
    sdiag("hook installed: catalogBooks")
    end

    if type(section_) == "function" and not isWrapped(Api, "catalogSection") then
        function Api:catalogSection(section, params)
            local ids = picked()
            local query = params or {}
            if query.q and query.q ~= "" and wifiOff() then
                searchDiag("catalogSection", query.q, section)
                sdiag("section search catalogSection: saved empty, Wi-Fi left off, original not called")
                return { items = {}, total = 0, size = tonumber(query.size) or 60,
                    page = tonumber(query.page) or 1, offset = query.offset,
                    hasNext = false, hasPrevious = false, query = query.q,
                    sort = query.sort, filter = query.filter }
            end
            local sort, filter = query.sort or "name", query.filter or ""
            if not ids or (section ~= "authors" and section ~= "series")
                    or (sort ~= "name" and sort ~= "name_desc" and sort ~= "books")
                    or (filter ~= "" and filter ~= "reading" and filter ~= "finished") then
                return section_(self, section, params)
            end
            local books, err, errbody = pickedBooks(self, ids)
            if books == false then return section_(self, section, params) end
            if not books then return nil, err, errbody end
            return serverSection(serverGroups(books, section, lower(query.q)), section, query)
        end
        markWrapped(Api, "catalogSection")
        sdiag("hook installed: catalogSection")
    elseif type(section_) ~= "function" then
        sdiag("hook not installed: BookOrbit api has no catalogSection")
    end

    if type(home_) == "function" and not isWrapped(Api, "catalogDashboard") then
        function Api:catalogDashboard()
            local body, err, errbody = home_(self)
            local ids = picked()
            if not ids or type(body) ~= "table" then return body, err, errbody end
            local okCount, why = pcall(function()
                -- the Library count matches the picked libraries (test 20: two or more too)
                local sum, per = 0, {}
                for _i, id in ipairs(ids) do
                    local one = books_(self, { libraryId = id, page = 1, size = 1 })
                    local n = type(one) == "table" and tonumber(one.total)
                    if not n then sum = nil break end
                    sum, per[#per + 1] = sum + n, tostring(id) .. ":" .. n
                end
                diag("Home: server totalBooks", tostring(body.totalBooks), "picked", table.concat(per, " "),
                    "sum", tostring(sum))
                if sum then body.totalBooks, body._orbit_total = sum, sum end
                local books = pickedBooks(self, ids)
                if books and type(body.browseCounts) == "table" then
                    body.browseCounts.authors = #serverGroups(books, "authors", "")
                    body.browseCounts.series = #serverGroups(books, "series", "")
                end
            end)
            if not okCount then logger.warn(TAG, "BookOrbit Home counts failed:", why) end
            return body, err, errbody
        end
        markWrapped(Api, "catalogDashboard")
        sdiag("hook installed: catalogDashboard")
    elseif type(home_) ~= "function" then
        sdiag("hook not installed: BookOrbit api has no catalogDashboard")
    end
    local okC, Catalog = requireRetry("bookorbit_catalog")
    if okC and type(Catalog) == "table" then
        -- boot install point: the catalog is here now, so (re)try the offline
        -- and search hooks too, not just covers/Home. test56: not cfg-gated --
        -- the board/search layers must be wrapped whenever BookOrbit is here
        -- (the offline-list layers inside still check active() themselves)
        sdiag("hook install: boot (hookBoLibrary)")
        hook()
        O.hookBoCovers(Catalog)
        O.hookBoHome(Catalog)
        local decorate, keep = Catalog.listDecorateBookQuery, Catalog.cacheDashboard
        if type(decorate) == "function" and not isWrapped(Catalog, "listDecorateBookQuery") then
            -- marks BookOrbit's own book lists; OrbitShelf's fetches ask per library themselves
            function Catalog:listDecorateBookQuery(query)
                query = decorate(self, query) or query
                local ids = picked()
                query._orbit_multi = ids and #ids > 1 or nil
                return query
            end
            markWrapped(Catalog, "listDecorateBookQuery")
        elseif type(decorate) ~= "function" then
            sdiag("merged list off: this BookOrbit has no listDecorateBookQuery")
        end
        if type(keep) == "function" and not isWrapped(Catalog, "cacheDashboard") then
            function Catalog:cacheDashboard(body)
                if type(body) == "table" then
                    local total, server_at = body.totalBooks, body.generatedAt
                    if body._orbit_total then body.totalBooks = body._orbit_total end
                    -- Home's "saved ... ago" reads generatedAt, the server's own clock for its
                    -- figures: say when this device saved it, like the lists do
                    body._orbit_library = activeLibrary() or "all" -- test 48: which Library it counts
                    if cfg.bookorbit_offline and type(Catalog.showOfflineBooks) ~= "function" then body.generatedAt = os.date("!%Y-%m-%dT%H:%M:%SZ") end
                    diag("Home saved: totalBooks", tostring(total), "->", tostring(body.totalBooks),
                        "server generatedAt", tostring(server_at), "saved as", tostring(body.generatedAt))
                end
                -- test 48 (TK, 167): BookOrbit says another number than the saved list: that is
                -- brought up to date too (a few pages)
                local src = O.checkLibraryList and source("sort=title")
                if src and src.exact and type(body) == "table" and tonumber(body.totalBooks) and tonumber(body.totalBooks) ~= src.n then
                    if check_list_timer then require("ui/uimanager"):unschedule(check_list_timer) end
                    check_list_timer = function() check_list_timer = nil O.checkLibraryList() end
                    require("ui/uimanager"):scheduleIn(3, check_list_timer)
                end
                return keep(self, body)
            end
            markWrapped(Catalog, "cacheDashboard")
        elseif type(keep) ~= "function" then
            sdiag("Home time not set: this BookOrbit has no cacheDashboard")
        end
        return true
    end
    sdiag("hook install (boot): BookOrbit catalog not there yet")
    scheduleHookRetry("no catalog at boot")
    return false
end
O.hookBoLibrary = hookLibrary

-- install point: module load (boot and the menu toggle re-try via
-- hookLibrary/hook). test56: not cfg-gated; a missing catalog or core
-- entry retries with backoff until wrapped (scheduleHookRetry above)
sdiag("hook install: module load")
hook()
