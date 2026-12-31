-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
-- Reading Stats (2.1.0; Reading Sky 2.1.1-2.1.2; 2.1.8 redesign + book-close cache): one
-- book's reading on this Kobo, from KOReader's own statistics
-- (koreader/settings/statistics.sqlite3, opened read-only).
--
-- Two views, both reached from the Book Page (Books > Book Page: Reading Stats):
--   * the Description box's other side (Stats › or a swipe): TIME / DAYS / LEFT, each
--     with a small chart, as much as fits the box
--   * the stats page (tap it): the same block, the trail (where you are in the book,
--     how hard each stretch went in minutes a page, a numbered dot where each day
--     ended, the critter where you are now and the days ahead to the summit) and
--     When you read (one strip per reading day across the sun's day)
--
-- 2.1.8: the numbers that don't change with the clock are kept per book in
-- cache/bookorbit/orbitshelf_stats.lua, saved when a book closes (only while Reading
-- Stats is on). The Book Page uses them straight away and reads statistics.sqlite3
-- again only when it changed for that book. Clean Up Cache clears the file.
--
-- Times follow KOReader's own rule (each page's time capped at the Statistics
-- plugin's max, 120 s by default), so they match its Book statistics.
-- 2.2.12 (TK): hold a card on the stats pages to edit the cards: off for now
local HOLD_EDIT = false
local O = require("orbitshelf_core")
local T, _, UIManager = O.T, O._, O.UIManager

local Stats = {}
O.Stats = Stats

local mem = {}    -- book id -> data (false: no stats), while the Book Page is open
local shown       -- the stats page while it's up
local on_closed   -- the Book Page's "redraw if something changed" callback

-- test 50: the small things worked out from a book's data (its chapters, which chapter
-- you're in, the hero blocks' counts, Moments), kept per book and data version so a
-- redraw doesn't rescan every page and sitting. Only those small tables are kept --
-- never the data itself, its page times or its sittings -- and only for the last few
-- books (COMPUTED_MAX), oldest out first. A new derive() is a new version, so fresh
-- numbers never read a stale entry; each entry also checks the few fields it was
-- worked out from before it's used again.
local COMPUTED_MAX = 4
local computed, computed_order, data_v = {}, {}, 0
local function computedClear() computed, computed_order = {}, {} end
local function computedEntry(d)
    if type(d) ~= "table" then return nil end
    local book = d.md5 or d.title or d.fact_title or "?"
    local ver = d._v or table.concat({ d.secs or 0, d.last or 0, d.total or 0, d.page_now or 0, d.fetched or 0 }, ":")
    local key = tostring(book) .. "|" .. tostring(ver)
    local e = computed[key]
    if e then
        for i = 1, #computed_order do
            if computed_order[i] == key then table.remove(computed_order, i) break end
        end
    else
        e = { key = key }
        computed[key] = e
    end
    computed_order[#computed_order + 1] = key
    while #computed_order > COMPUTED_MAX do computed[table.remove(computed_order, 1)] = nil end
    return e
end

local FACTS_V = 7 -- 2.2.18 test 27: 7 (how far each sitting got; a short last sitting at the end); test 26: 6 (Return Patterns); 2.2.18 test 25: 5 (per-page time of day, reads' progress and prints); the saved record's layout; another number = worked out again (2.1.11: 2; 2.1.20: 3, every copy of the book; 2.2.18: 4, done_t, title, Came Back To without the ends)
local STORE_MAX = 300 -- 2.2.17 (TK): 60 before; one small file each now, so more cost nothing

local function W(name) return require("ui/widget/" .. name) end
-- 2.2.3 (TK): BookOrbit's side is loading (taps on it again only say so)
local loading_bo = false
local function stillLoading()
    if not loading_bo then return false end
    UIManager:show(W("infomessage"):new{ text = _("Still loading BookOrbit's stats…"), timeout = 2 })
    return true
end

-- ---- Words for numbers -------------------------------------------------------------

local function dur(secs)
    secs = math.floor((tonumber(secs) or 0) + 0.5)
    if secs < 60 then return _("under 1 m") end
    local m = math.floor(secs / 60 + 0.5)
    if m < 60 then return T(_("%1 m"), m) end
    local h, r = math.floor(m / 60), m % 60
    if r == 0 or h >= 10 then return T(_("%1 h"), h + (r >= 30 and h >= 10 and 1 or 0)) end
    return T(_("%1 h %2 m"), h, r)
end

-- short: "3h 50m"
local function durS(secs)
    local m = math.floor((tonumber(secs) or 0) / 60 + 0.5)
    if m < 60 then return T(_("%1m"), m) end
    local h, r = math.floor(m / 60), m % 60
    if r == 0 or h >= 10 then return T(_("%1h"), h + ((h >= 10 and r >= 30) and 1 or 0)) end
    return T(_("%1h %2m"), h, r)
end

local function day(t)
    t = tonumber(t)
    if not t then return "" end
    return O.i18n.date("%b ", t) .. tonumber(os.date("%d", t)) .. (os.date("%Y", t) ~= os.date("%Y") and os.date(", %Y", t) or "")
end

local function hour12(h)
    h = h % 24
    if O.i18n.clock24() then return T(_("%1h"), h) end
    if h == 0 then return _("12 AM") end
    if h == 12 then return _("noon") end
    return h < 12 and T(_("%1 AM"), h) or T(_("%1 PM"), h - 12)
end

local function dayKey(t) return os.date("%Y-%m-%d", t) end

local function midnight(t)
    local d = os.date("*t", t)
    return os.time{ year = d.year, month = d.month, day = d.day, hour = 0, min = 0, sec = 0 }
end

-- whole days from a to b (both midnights; +1 h for daylight saving)
local function daysBetween(a, b) return math.floor((b - a + 3600) / 86400) end

local function mpp(v) return string.format("%.1f", v) end

-- 2.1.10: amounts in the book's unit: pages (This Kobo) or percent (BookOrbit)
local function pct1(v) return (v < 10 and v ~= math.floor(v)) and string.format("%.1f", v) or tostring(math.floor(v + 0.5)) end
local function amount(d, v)
    if d.unit == "pct" then return pct1(v) .. "%" end
    if d.unit == "min" then return durS(v * 60) end -- 2.1.28: All Time from BookOrbit (minutes a day)
    v = math.floor(v + 0.5)
    return v == 1 and _("1 page") or T(_("%1 pages"), v)
end
local function paceWords(d)
    if d.unit == "pct" then return T(_("%1% an hour"), pct1(d.pph)) end
    return T(_("%1 pages an hour"), math.floor(d.pph + 0.5))
end

Stats.dur, Stats.day = dur, day

-- ---- KOReader's statistics -----------------------------------------------------------

local function statSettings()
    local s = G_reader_settings and G_reader_settings:readSetting("statistics")
    s = type(s) == "table" and s or {}
    return math.max(1, tonumber(s.max_sec) or 120)
end

local function dbPath()
    return require("datastorage"):getSettingsDir() .. "/statistics.sqlite3"
end

local function openDb()
    local path = dbPath()
    if O.lfs.attributes(path, "mode") ~= "file" then return nil end
    local ok, SQ3 = pcall(require, "lua-ljsqlite3/init")
    if not ok then return nil end
    local okc, conn = pcall(SQ3.open, path, "ro")
    if not okc or not conn then return nil end
    pcall(conn.set_busy_timeout, conn, 1000)
    return conn
end

-- column-major rows, or nil
local function query(conn, sql, params)
    local stmt = conn:prepare(sql)
    if params and #params > 0 then stmt:bind(unpack(params)) end
    local res = stmt:resultset("i")
    stmt:close()
    return res
end

local function n(v) return tonumber(v) or 0 end

local function fileMd5(path)
    local md5
    pcall(function()
        local DocSettings = require("docsettings")
        if DocSettings.hasSidecarFile and not DocSettings:hasSidecarFile(path) then return end
        md5 = DocSettings:open(path):readSetting("partial_md5_checksum")
    end)
    if type(md5) ~= "string" or md5 == "" then
        local ok, m = pcall(function() return require("util").partialMD5(path) end)
        md5 = ok and m or nil
    end
    return type(md5) == "string" and md5 ~= "" and md5 or nil
end

-- the statistics' rows for this book: by the file's fingerprint when it's on the
-- device, and (2.1.20) by title and the author's last name too, so a removed book keeps
-- its stats and a book downloaded again (a new file, so a new fingerprint and a new
-- row in KOReader's statistics: TK's Mountains Echoed had 4) counts all its copies
local function bookRows(conn, rec, md5)
    local res = { {}, {}, {} }
    local seen = {}
    local function add(id, h, nn)
        id = tonumber(id)
        if not id or seen[id] then return end
        seen[id] = true
        res[1][#res[1] + 1], res[2][#res[2] + 1], res[3][#res[3] + 1] = id, h, nn
    end
    local title, who = rec.title or rec.display_title, nil
    if md5 then
        local got = query(conn, "SELECT id, highlights, notes, title, authors FROM book WHERE md5 = ?;", { md5 })
        if got then
            for i = 1, #got[1] do add(got[1][i], got[2][i], got[3][i]) end
            -- at book close there's only the file: its title and author from the statistics
            if type(title) ~= "string" or title == "" then title, who = got[4] and got[4][1], got[5] and got[5][1] end
            -- 2.2.18 (TK's audit: Verity's first draw had no title): the statistics' own
            res.title, res.author = got[4] and got[4][1], got[5] and got[5][1]
        end
    end
    if type(title) == "string" and title ~= "" then
        local got = query(conn, "SELECT id, highlights, notes, authors FROM book WHERE lower(title) = lower(?);", { title })
        if got then
            who = who or rec.author
            if (type(who) ~= "string" or who == "") and type(rec.authors) == "table" then who = rec.authors[1] end
            -- KOReader keeps several authors on separate lines: the first
            if type(who) == "string" then who = who:match("^[^\n]*") end
            local last = type(who) == "string" and who:match("(%S+)%s*$")
            last = last and last:lower()
            for i = 1, #got[1] do
                local a = type(got[4][i]) == "string" and got[4][i]:lower() or ""
                -- an older copy's highlights are its own file's: only the one on the device counts them
                if not last or a == "" or a:find(last, 1, true) then add(got[1][i], #res[1] == 0 and got[2][i] or 0, #res[1] == 0 and got[3][i] or 0) end
            end
        end
    end
    if #res[1] == 0 then return nil end
    return res
end

-- ---- Working it out ------------------------------------------------------------------

-- The facts: everything that doesn't change with the clock, so it can be saved at
-- book close. ev: list of { t, d, page, total } oldest first.
function Stats.gather(ev, max_sec)
    if #ev == 0 then return nil end
    max_sec = max_sec or 120
    -- the book's page count now (the newest event's), pages scaled to it
    local total = 0
    for i = #ev, 1, -1 do if ev[i][4] > 0 then total = ev[i][4] break end end
    if total <= 0 then return nil end
    local function norm(e)
        local tp = e[4] > 0 and e[4] or total
        return math.max(1, math.min(total, math.floor(e[3] * total / tp + 0.5)))
    end
    -- 2.1.11: your reads of this book. A new read starts when, after reaching 90%,
    -- you go well back in the book after a week or more away; everything else here
    -- is about the newest read.
    -- 2.2.18 (TK, test 25): also a new read when a book you'd got to the end of is opened
    -- again near the start (its first 10%) an hour or more later; a "read" of under 10 pages
    -- is only a look, and goes back into the one before it.
    local reads, cur, last_t = {}, nil, nil
    -- each read keeps how far it had got by each day (the re-read chart) and its time in 100
    -- stretches of the book, with the time of day most read in each (its Read Print)
    local NB = math.min(100, total)
    local function part(t)
        local h = tonumber(os.date("%H", t)) or 12
        return (h >= 5 and h <= 11) and 1 or (h >= 12 and h <= 16) and 2 or (h >= 17 and h <= 20) and 3 or 4
    end
    for _i, e in ipairs(ev) do
        local p = norm(e)
        -- (read to the end: reading got there, 5 of every 7 pages; a jump to the end doesn't count)
        if not cur or (cur.hi >= 0.9 * total and p < cur.hi - 0.3 * total and e[1] - last_t > 7 * 86400)
                or (cur.front >= 0.9 * total and p <= 0.1 * total and e[1] - last_t > 3600) then
            cur = { start = e[1], last = e[1], hi = 0, secs = 0, seen = {}, n = 0, prog = {}, bk = {}, bt = {}, front = 0 }
            reads[#reads + 1] = cur
        end
        cur.last, cur.secs = e[1] + e[2], cur.secs + math.min(e[2], max_sec)
        last_t = e[1] + e[2]
        if p > cur.hi then cur.hi = p end
        if not cur.done_t and p >= 0.97 * total then cur.done_t = e[1] end
        if not cur.seen[p] then cur.seen[p], cur.n = true, cur.n + 1 end
        if p > cur.front then
            local c = 0
            for q = math.max(1, p - 6), p do if cur.seen[q] then c = c + 1 end end
            if c >= math.min(5, p) then cur.front = p end
        end
        local dk = midnight(e[1])
        local last = cur.prog[#cur.prog]
        local c = math.min(e[2], max_sec)
        if last and last.t == dk then last.p, last.s = math.max(last.p, p), last.s + c
        else cur.prog[#cur.prog + 1] = { t = dk, p = p, s = (last and last.s or 0) + c } end
        local b = math.max(1, math.min(NB, math.ceil(p / total * NB)))
        cur.bk[b] = (cur.bk[b] or 0) + c
        local pt = part(e[1])
        cur.bt[b] = cur.bt[b] or { 0, 0, 0, 0 }
        cur.bt[b][pt] = cur.bt[b][pt] + c
    end
    -- a look (under 10 pages) is folded into the read before it
    local merged = {}
    for _i, r in ipairs(reads) do
        local prev = merged[#merged]
        if prev and r.n < 10 then
            prev.last, prev.secs = math.max(prev.last, r.last), prev.secs + r.secs
        else
            merged[#merged + 1] = r
        end
    end
    reads = merged
    for _i, r in ipairs(reads) do
        r.hi = r.hi / total
        -- running furthest page by day, and the time of day each stretch was read most
        local top = 0
        for _j, pr in ipairs(r.prog) do top = math.max(top, pr.p) pr.p = top pr.s = math.floor(pr.s + 0.5) end
        local bt = {}
        for b, v in pairs(r.bt) do
            local best, bi = -1, 2
            for k = 1, 4 do if v[k] > best then best, bi = v[k], k end end
            bt[b] = bi
        end
        r.bt, r.seen, r.front = bt, nil, nil
        for b, v in pairs(r.bk) do r.bk[b] = math.floor(v + 0.5) end
        r.nb = NB
    end
    if #reads > 1 then
        local from_t, kept = reads[#reads].start, {}
        for _i, e in ipairs(ev) do if e[1] >= from_t then kept[#kept + 1] = e end end
        ev = kept
    end
    -- time per page, capped like KOReader's
    local page_secs, raw = {}, {}
    for _i, e in ipairs(ev) do
        local p = norm(e)
        raw[p] = (raw[p] or 0) + e[2]
    end
    local secs, pages = 0, 0
    for p, s in pairs(raw) do
        local c = math.min(s, max_sec)
        page_secs[p] = c
        secs, pages = secs + c, pages + 1
    end
    if secs < 60 or pages == 0 then return nil end
    -- a page's capped time is shared out over its events (for days, hours and sittings)
    local function weight(e, p) return raw[p] > 0 and e[2] * page_secs[p] / raw[p] or 0 end

    local f = { v = FACTS_V, total = total, secs = secs, pages = pages, first = ev[1][1], last = ev[#ev][1],
        days = {}, sessions = {}, hours = {}, reads = reads, page_secs = {},
        done_t = nil } -- 2.2.18: set below, from the sittings
    -- each page's time, whole seconds (the page-turner, chapters)
    for p, s in pairs(page_secs) do f.page_secs[p] = math.floor(s + 0.5) end
    -- 2.1.11: pages you came back to: how many sittings touched each page
    do
        local touched, sess_i, lt = {}, 0, nil
        for _i, e in ipairs(ev) do
            if not lt or e[1] - lt > 600 then sess_i = sess_i + 1 end
            lt = e[1] + e[2]
            local p = norm(e)
            touched[p] = touched[p] or {}
            touched[p][sess_i] = true
        end
        local list = {}
        for p, s in pairs(touched) do
            local c = 0
            for _k in pairs(s) do c = c + 1 end
            -- 2.2.18 (TK's audit): not the first or last 1% (every reopen from the start touches p. 1)
            local edge = math.max(1, math.floor(total * 0.01))
            if c >= 2 and p > edge and p <= total - edge then list[#list + 1] = { p = p, visits = c, secs = page_secs[p] or 0 } end
        end
        table.sort(list, function(a, b) return a.visits > b.visits or (a.visits == b.visits and a.secs > b.secs) end)
        f.returned = {}
        for i = 1, math.min(8, #list) do f.returned[i] = list[i] end
    end
    for h = 1, 24 do f.hours[h] = 0 end
    -- the furthest page reached by reading: a page counts once 5 of the 7 pages up to
    -- it were read (a run), so a jump that only looks at a page or two (a link to the
    -- end, an X-Ray entry) doesn't move it; starting mid-book works too
    local reached, frontier = {}, 0
    local function inRun(p)
        local c = 0
        for q = math.max(1, p - 6), p do if reached[q] then c = c + 1 end end
        return c >= math.min(5, p)
    end
    local by_key, day_pages = {}, {}
    local hi_seen = 0 -- 2.2.18 test 27: the highest page read so far (before each sitting)
    local tod_w = {}
    -- 2.2.18 (TK, m86, Return Patterns): a page counts as a return in a sitting when you'd
    -- already read past it before that sitting and read there again: 30 s on it, or it and
    -- the next page; each sitting counts once. Restarts: where a sitting after an hour or
    -- more away began.
    local ret_pages, ret_sits, restarts = {}, {}, {}
    local function ret_close(se)
        local hit = false
        for pg, t in pairs(se.back or {}) do
            if t >= 30 or (se.back[pg + 1] or 0) > 0 then
                ret_pages[pg] = (ret_pages[pg] or 0) + 1
                hit = true
            end
        end
        se.back = nil
        ret_sits[#ret_sits + 1] = { hit = hit, gap = se.gap, start = se.start }
        -- only a restart behind where you'd got to (picking up where you stopped isn't one)
        if se.gap and se.gap >= 3600 and se.p0 and se.p0 + 2 < (se.f0 or 0) and (se.secs or 0) >= 60 then
            restarts[se.p0] = (restarts[se.p0] or 0) + 1
        end
    end
    local sess, sess_pages
    for _i, e in ipairs(ev) do
        local p = norm(e)
        local w = weight(e, p)
        local k = dayKey(e[1])
        local dd = by_key[k]
        if not dd then
            dd = { t = midnight(e[1]), secs = 0, pages = 0, reached = 0 }
            by_key[k] = dd
            day_pages[k] = {}
            f.days[#f.days + 1] = dd
        end
        dd.secs = dd.secs + w
        if not day_pages[k][p] then day_pages[k][p] = true dd.pages = dd.pages + 1 end
        local h = tonumber(os.date("%H", e[1])) or 0
        f.hours[h + 1] = f.hours[h + 1] + w
        -- 2.2.18 (test 25, Read Print): the time of day each page was read most
        local pt = (h >= 5 and h <= 11) and 1 or (h >= 12 and h <= 16) and 2 or (h >= 17 and h <= 20) and 3 or 4
        tod_w[p] = tod_w[p] or { 0, 0, 0, 0 }
        tod_w[p][pt] = tod_w[p][pt] + w
        reached[p] = true
        local f_prev = frontier
        if p > frontier and inRun(p) then frontier = p end
        dd.reached = frontier / total
        -- a new sitting after 10 minutes without a page turn
        if not sess or e[1] - sess.stop > 600 then
            if sess then ret_close(sess) end
            sess = { start = e[1], stop = e[1] + e[2], secs = 0, pages = 0, pos = frontier / total,
                f0 = f_prev, gap = sess and (e[1] - sess.stop) or nil, p0 = p, hi0 = hi_seen }
            sess_pages = {}
            f.sessions[#f.sessions + 1] = sess
        end
        if p > hi_seen then hi_seen = p end
        -- 2.2.18 (Return Patterns): time on pages you'd already read past before this sitting
        if p + 2 < (sess.f0 or 0) then
            sess.back = sess.back or {}
            sess.back[p] = (sess.back[p] or 0) + w
        end
        sess.stop = math.max(sess.stop, e[1] + e[2])
        sess.secs = sess.secs + w
        if not sess_pages[p] then sess_pages[p] = true sess.pages = sess.pages + 1 end
        sess.pos = frontier / total
        sess.maxp = math.max(sess.maxp or 0, p)
    end
    if sess then ret_close(sess) end
    -- the passages: returned pages next to each other (2 apart at most) as one, in sittings
    do
        local list = {}
        for pg in pairs(ret_pages) do list[#list + 1] = pg end
        table.sort(list)
        local passages, cur_p = {}, nil
        for _i, pg in ipairs(list) do
            if cur_p and pg - cur_p.b <= 2 then cur_p.b = pg cur_p.n = math.max(cur_p.n, ret_pages[pg]) cur_p.pages = cur_p.pages + 1
            else cur_p = { a = pg, b = pg, n = ret_pages[pg], pages = 1 } passages[#passages + 1] = cur_p end
        end
        table.sort(passages, function(x, y) return x.n > y.n or (x.n == y.n and x.pages > y.pages) end)
        local q = { 0, 0, 0, 0 }
        for pg, cnt in pairs(ret_pages) do
            local k = math.max(1, math.min(4, math.ceil(pg / total * 4)))
            q[k] = q[k] + cnt
        end
        local rs, rn = nil, 1
        for pg, cnt in pairs(restarts) do if cnt > rn or (cnt == rn and rs and pg < rs) then rs, rn = pg, cnt end end
        local sits, away = {}, 0
        for i = 1, math.min(80, #ret_sits) do
            sits[i] = ret_sits[i].hit
            if ret_sits[i].hit and ret_sits[i].gap then away = math.max(away, ret_sits[i].gap) end
        end
        if #list > 0 then
            local top = {}
            for i = 1, math.min(8, #passages) do top[i] = { a = passages[i].a, b = passages[i].b, n = passages[i].n } end
            f.returns = { passages = top, n_passages = #passages, pages = #list, quarters = q,
                restart = rs and rn >= 2 and { p = rs, n = rn } or nil, sits = sits, away = away }
        end
    end
    -- sittings under a minute are page flicks, not reading
    local kept = {}
    for _i, s in ipairs(f.sessions) do if s.secs >= 60 then kept[#kept + 1] = s end end
    f.sessions = kept
    f.reached = frontier / total
    -- 2.2.18 (TK's audit): finished = the end of the last real sitting (3+ pages, a minute or
    -- more) that got into the last 10% of the book. A reopen of a page or two later, or a
    -- jump to the end mid-book (Verity, Dec 5), doesn't count.
    -- 2.2.18 test 27 (TK): a short last sitting (a page or two) counts too when it reaches the
    -- very end and gets past where you'd read before it (a reopen of a finished book doesn't)
    f.done_t = nil
    local tail = math.max(total - 2, 0.98 * total)
    for i = #f.sessions, 1, -1 do
        local se = f.sessions[i]
        local mp = se.maxp or 0
        if (se.pages >= 3 and mp >= 0.9 * total) or (mp >= tail and mp > (se.hi0 or 0)) then f.done_t = se.stop break end
    end
    -- how far each sitting got (a share of the book), for a book marked Finished before its
    -- end (Stats.markedDone)
    for _i, se in ipairs(f.sessions) do
        se.top = se.maxp and math.floor(se.maxp / total * 1000 + 0.5) / 1000 or nil
        se.maxp, se.hi0 = nil, nil
    end
    f.page_tod = {}
    for pg, v in pairs(tod_w) do
        local best, bi = -1, 2
        for k = 1, 4 do if v[k] > best then best, bi = v[k], k end end
        f.page_tod[pg] = bi
    end

    -- the trail: minutes a page through the part read here, in stretches of about 2%
    -- of the book (6 pages at least), lightly smoothed. A stretch with under 3 pages
    -- read is a gap (drawn straight across).
    local list = {}
    for p in pairs(page_secs) do list[#list + 1] = p end
    table.sort(list)
    local lo = list[math.max(1, math.ceil(#list * 0.02))]
    local hi = math.max(frontier, lo)
    if hi <= lo then hi = list[#list] end
    local span = hi - lo + 1
    local nb = math.max(1, math.min(30, math.ceil(span / math.max(6, math.ceil(total * 0.02)))))
    local bs, bp = {}, {}
    for i = 1, nb do bs[i], bp[i] = 0, 0 end
    for _i, p in ipairs(list) do
        if p >= lo and p <= hi then
            local i = math.min(nb, math.floor((p - lo) * nb / span) + 1)
            bs[i], bp[i] = bs[i] + page_secs[p], bp[i] + 1
        end
    end
    local val = {}
    for i = 1, nb do val[i] = bp[i] >= 3 and bs[i] / bp[i] / 60 or false end
    local trail = {}
    for i = 1, nb do
        if val[i] then
            local s, wsum = val[i] * 2, 2
            if i > 1 and val[i - 1] then s, wsum = s + val[i - 1], wsum + 1 end
            if i < nb and val[i + 1] then s, wsum = s + val[i + 1], wsum + 1 end
            trail[i] = s / wsum
        else
            trail[i] = false
        end
    end
    f.trail = { lo = (lo - 1) / total, hi = hi / total, b = trail }
    return f
end

-- ---- BookOrbit's side (2.1.10) -------------------------------------------------------
-- BookOrbit's sessions for this book (every device and listening): start, end, length,
-- where it ended (0-100) and how far it moved. No pages, so the book counts in percent:
-- "total" is 100 and a "page" is 1%.

-- "2026-11-19T21:30:00.000Z" (or +hh:mm) to a time
local function isoTime(s)
    if type(s) ~= "string" then return nil end
    local y, mo, d, h, mi, se, rest = s:match("^(%d+)%-(%d+)%-(%d+)[T ](%d+):(%d+):(%d+)(.*)$")
    if not y then return nil end
    local t = os.time{ year = tonumber(y), month = tonumber(mo), day = tonumber(d), hour = tonumber(h),
        min = tonumber(mi), sec = tonumber(se), isdst = false }
    -- the fields are UTC (or the given offset): move them by this device's own offset then
    local here = os.time(os.date("*t", t)) - os.time(os.date("!*t", t))
    local zone = 0
    local sign, zh, zm = rest:match("([%+%-])(%d%d):?(%d%d)$")
    if sign then zone = (sign == "-" and -1 or 1) * (tonumber(zh) * 3600 + tonumber(zm) * 60) end
    return t + here - zone
end

function Stats.boFacts(items)
    if type(items) ~= "table" then return nil end
    local list = {}
    for _i, it in ipairs(items) do
        if type(it) == "table" then
            local s0, s1 = isoTime(it.startedAt), isoTime(it.endedAt)
            local secs = tonumber(it.durationSeconds) or ((s0 and s1) and s1 - s0) or 0
            if s0 and secs >= 60 then
                local dev = type(it.device) == "table" and (it.device.name or it.device.model) or nil
                local SRC = { ios = _("iPhone"), android = _("Android"), web = _("web reader"), watchos = _("Apple Watch"),
                    koreader = _("KOReader"), kobo = _("Kobo"), manual = _("added by hand") }
                if type(dev) ~= "string" and type(it.source) == "string" then dev = SRC[it.source] or it.source end
                -- 2.2.11 (row 87): a friendly name, never BookOrbit's raw code ("Kobo_monza", "palma2_pro_c")
                if type(dev) == "string" and O.deviceLabel then dev = O.deviceLabel(dev) end
                list[#list + 1] = { start = s0, stop = s1 or (s0 + secs), secs = secs, endp = tonumber(it.endProgress),
                    delta = tonumber(it.progressDelta), kind = it.sessionType or "read",
                    source = type(dev) == "string" and dev or nil }
            end
        end
    end
    if #list == 0 then return nil end
    table.sort(list, function(a, b) return a.start < b.start end)
    local f = { v = FACTS_V, unit = "pct", total = 100, secs = 0, pages = 0, first = list[1].start,
        last = list[#list].stop, days = {}, sessions = {}, hours = {}, sources = {} }
    for h = 1, 24 do f.hours[h] = 0 end
    local by_key, reached, seen_src, lo = {}, 0, {}, nil
    for _i, s in ipairs(list) do
        local delta = math.max(0, s.delta or 0)
        if s.endp and s.endp > reached then reached = s.endp end
        if s.endp then lo = math.min(lo or 100, s.endp - delta) end
        f.secs, f.pages = f.secs + s.secs, f.pages + delta
        local k = dayKey(s.start)
        local dd = by_key[k]
        if not dd then
            dd = { t = midnight(s.start), secs = 0, pages = 0, reached = 0 }
            by_key[k] = dd
            f.days[#f.days + 1] = dd
        end
        dd.secs, dd.pages, dd.reached = dd.secs + s.secs, dd.pages + delta, reached / 100
        if not f.done_t and s.endp and s.endp >= 97 then f.done_t = s.stop end -- 2.2.18: when it reached the end
        local hr = tonumber(os.date("%H", s.start)) or 0
        f.hours[hr + 1] = f.hours[hr + 1] + s.secs
        f.sessions[#f.sessions + 1] = { start = s.start, stop = s.stop, secs = s.secs, pages = delta,
            pos = reached / 100, kind = s.kind, source = s.source }
        if s.source and not seen_src[s.source] then seen_src[s.source] = true f.sources[#f.sources + 1] = s.source end
    end
    f.pages = math.max(1, f.pages)
    f.reached = reached / 100
    -- the trail: minutes per 1% in stretches of 2%, each sitting's time spread over
    -- the part it moved through
    lo = math.max(0, math.min(lo or 0, reached))
    local span = math.max(1, reached - lo)
    local nb = math.max(1, math.min(30, math.ceil(span / 2)))
    local bs, bc = {}, {}
    for i = 1, nb do bs[i], bc[i] = 0, 0 end
    for _i, s in ipairs(list) do
        local delta = math.max(0, s.delta or 0)
        if s.endp and delta >= 0.2 then
            local a, b = s.endp - delta, s.endp
            for i = 1, nb do
                local x0, x1 = lo + (i - 1) * span / nb, lo + i * span / nb
                local ov = math.min(b, x1) - math.max(a, x0)
                if ov > 0 then bs[i], bc[i] = bs[i] + s.secs * ov / delta, bc[i] + ov end
            end
        end
    end
    local val = {}
    for i = 1, nb do val[i] = bc[i] >= 0.5 and bs[i] / 60 / bc[i] or false end
    local trail = {}
    for i = 1, nb do
        if val[i] then
            local s, wsum = val[i] * 2, 2
            if i > 1 and val[i - 1] then s, wsum = s + val[i - 1], wsum + 1 end
            if i < nb and val[i + 1] then s, wsum = s + val[i + 1], wsum + 1 end
            trail[i] = s / wsum
        else
            trail[i] = false
        end
    end
    f.trail = { lo = lo / 100, hi = reached / 100, b = trail }
    return f
end

-- what the facts say today. opts: now, pct (KOReader's own place in the book, 0-1),
-- finished, finished_t
function Stats.derive(f, opts)
    opts = opts or {}
    local now = opts.now or os.time()
    local today = midnight(now)
    -- 2.2.18 (TK's audit: No Exit "finished Nov 14, 77 days, 16/77", really Sep 12 in 14
    -- days): a finished book is read up to its finish. Days and sittings after it (a page
    -- or two on reopening) don't count; the time stays whole.
    local fin_pct = (tonumber(opts.pct) or f.reached or 0) >= 0.995
    if (opts.finished or fin_pct) and (opts.finished_t or f.done_t) then
        local stop = midnight(opts.finished_t or f.done_t) + 86400
        local days, sess = {}, {}
        for _i, dd in ipairs(f.days or {}) do if dd.t < stop then days[#days + 1] = dd end end
        for _i, se in ipairs(f.sessions or {}) do if se.start < stop then sess[#sess + 1] = se end end
        if #days > 0 and #days < #f.days or #sess < #(f.sessions or {}) then
            local g = {}
            for k, v in pairs(f) do g[k] = v end
            g.days, g.sessions = #days > 0 and days or f.days, sess
            g.last = math.min(f.last or stop, stop - 1)
            f = g
        end
    end
    local d = { total = f.total, secs = f.secs, pages = f.pages, first = f.first, last = f.last,
        day_list = f.days, sessions = f.sessions, hours = f.hours, trail = f.trail, now = now,
        highlights = f.highlights or 0, notes = f.notes or 0, usual_pph = f.usual_pph,
        rank_faster = f.rank_faster, rank_n = f.rank_n, unit = f.unit, sources = f.sources, fetched = f.fetched,
        reads = f.reads, page_secs = f.page_secs, page_tod = f.page_tod, returned = f.returned, returns = f.returns, longer_than = f.longer_than, others_n = f.others_n,
        fact_title = f.title, fact_author = f.author,
        -- test 42: listened (BookOrbit) beside read
        listen_secs = (f.listen_secs or 0) > 0 and f.listen_secs or nil, listen_pct = f.listen_pct,
        listen_days = f.listen_days, other_secs = f.other_secs }
    d.days = {}
    for _i, dd in ipairs(f.days) do d.days[dayKey(dd.t)] = dd end
    -- 2.1.9: today with this book, and when you last read it
    d.today = d.days[dayKey(today + 3600)]
    d.last_read_days = daysBetween(midnight(f.last), today)
    local longest, longest_read
    for _i, s in ipairs(f.sessions) do
        if not longest or s.secs > longest.secs then longest = s end
        if s.kind ~= "listen" and (not longest_read or s.secs > longest_read.secs) then longest_read = s end
    end
    d.longest = longest
    d.longest_read = longest_read -- test 43: moments about pages use reading only
    d.days_read = #f.days
    d.spp = f.secs / f.pages
    d.pph = 3600 / d.spp
    d.pct = tonumber(opts.pct) or f.reached or 0
    if d.pct > 1 then d.pct = 1 end
    -- test 43 (TK Dec 19: 'if i listened further, then thats the new mark'; KOReader syncs to it):
    -- the mark is the furthest of your place and your listening; "read" is this Kobo's own reach
    d.read_pct = f.kobo_reached or f.reached or d.pct
    if f.listen_pct and f.listen_pct > d.pct then d.pct = math.min(1, f.listen_pct) end
    d.finished = opts.finished or d.pct >= 0.995
    d.page_now = math.max(1, math.floor(d.pct * f.total + 0.5))
    local last_day = midnight(d.finished and (opts.finished_t or f.done_t or f.last) or now)
    d.days_since = math.max(1, #f.days, daysBetween(midnight(f.first), last_day) + 1)
    -- the last two weeks (or since you started, if sooner): your pace and how much a day
    local window = math.min(14, daysBetween(midnight(f.first), today) + 1)
    local from = today - (window - 1) * 86400
    local recent_secs, recent_pages, daily = 0, 0, {}
    local listen_recent = 0
    for i = 0, window - 1 do daily[i + 1] = 0 end
    for _i, dd in ipairs(f.days) do
        if dd.t >= from - 3600 then
            -- test 42: pace from reading only; listening counts in the time a day
            recent_secs, recent_pages = recent_secs + dd.secs - (dd.lsecs or 0), recent_pages + dd.pages - (dd.lpages or 0)
            listen_recent = listen_recent + (dd.lsecs or 0)
            local i = daysBetween(from, dd.t) + 1
            if daily[i] then daily[i] = daily[i] + dd.secs end
        end
    end
    local spp = (recent_pages >= (f.unit == "pct" and 3 or 15) and recent_secs > 0) and recent_secs / recent_pages or d.spp
    -- test 45 (TK, Dec 19: LEFT said 49m for 42 pages at 34 an hour): time left is at the pace
    -- the PACE tile shows (this book's reading); the last two weeks' pace counted pages you
    -- listened to as read and ran fast
    if d.spp and d.spp > 0 then spp = d.spp end
    d.spp_now = spp
    if not d.finished then
        d.pages_left = math.max(0, f.total - d.page_now)
        d.left_secs = d.pages_left * spp
        if recent_secs + listen_recent >= 300 then
            local per_day = (recent_secs + listen_recent) / window
            d.per_day = per_day
            d.days_left = math.max(1, math.ceil(d.left_secs / per_day))
            d.finish_t = today + d.days_left * 86400
            -- a range from your quicker and slower days (at least 4 days to go on)
            if window >= 4 then
                table.sort(daily, function(a, b) return a > b end)
                local half = math.floor(window / 2)
                local fast, slow = 0, 0
                for i = 1, half do fast = fast + daily[i] end
                for i = window - half + 1, window do slow = slow + daily[i] end
                fast, slow = fast / half, slow / half
                if fast > 0 then d.finish_lo = today + math.max(1, math.ceil(d.left_secs / fast)) * 86400 end
                -- 2.1.20 (TK saw Nov 29 – Sep 2 with 111 pages left): a few 1-page days made the
                -- slow end months away; it now stops at twice the estimate
                if slow > 0 then
                    d.finish_hi = today + math.min(2 * d.days_left, math.max(1, math.ceil(d.left_secs / slow))) * 86400
                end
                if d.finish_lo and d.finish_hi and d.finish_hi - d.finish_lo < 86400 then d.finish_lo, d.finish_hi = nil, nil end
            end
            -- the days ahead along the trail
            local step = per_day / spp / f.total
            d.ahead = {}
            for k = 1, d.days_left do
                d.ahead[k] = { pct = math.min(1, d.pct + k * step), t = today + k * 86400 }
            end
            d.ahead[#d.ahead].pct = 1
        end
    else
        d.finish_t = opts.finished_t or f.done_t or f.last
        d.took_days = daysBetween(midnight(f.first), midnight(d.finish_t)) + 1
    end
    -- when you read it (the biggest share: morning 5-11, afternoon 12-16, evening 17-20, night 21-4)
    local parts = {
        { "morning", { 5, 6, 7, 8, 9, 10, 11 } }, { "afternoon", { 12, 13, 14, 15, 16 } },
        { "evening", { 17, 18, 19, 20 } }, { "night", { 21, 22, 23, 0, 1, 2, 3, 4 } },
    }
    local best, best_s, peak = nil, -1, nil
    for _i, part in ipairs(parts) do
        local s, top = 0, nil
        for _j, h in ipairs(part[2]) do
            s = s + f.hours[h + 1]
            if not top or f.hours[h + 1] > f.hours[top + 1] then top = h end
        end
        if s > best_s then best, best_s, peak = part[1], s, top end
    end
    d.when, d.when_share, d.peak = best, best_s / f.secs, peak
    -- the longest break between two sittings (12 hours or more)
    for i = 1, #f.sessions - 1 do
        local gap = f.sessions[i + 1].start - f.sessions[i].stop
        if gap >= 12 * 3600 and (not d.brk or gap > d.brk.secs) then d.brk = { secs = gap, pos = f.sessions[i].pos } end
    end
    -- the hardest and easiest stretches of the trail
    local tr = f.trail
    if tr and #tr.b >= 3 then
        local hard, easy
        for i, v in ipairs(tr.b) do
            if v then
                if not hard or v > tr.b[hard] then hard = i end
                if not easy or v < tr.b[easy] then easy = i end
            end
        end
        if hard and easy and tr.b[hard] - tr.b[easy] >= 0.05 then d.hard, d.easy = hard, easy end
    end
    -- this week in one line (step 12): only with a few days to go on
    if d.days_read >= 2 and not d.finished then
        local wk_from = today - 6 * 86400
        local count, top = 0, nil
        for _i, dd in ipairs(f.days) do
            if dd.t >= wk_from - 3600 then
                count = count + 1
                if not top or dd.secs > top.secs then top = dd end
            end
        end
        local span = math.min(7, daysBetween(midnight(f.first), today) + 1)
        if count >= 2 then
            local a = count >= span and (span == 7 and _("Read every day this week.") or _("Read every day so far."))
                or T(_("Read %1 of the last %2 days."), count, span)
            d.summary = a .. " " .. T(_("%1 did the most (%2)."), O.i18n.date("%A", top.t), durS(top.secs))
        elseif count == 0 then
            d.summary = T(_("Last read %1."), day(f.last))
        end
    end
    data_v = data_v + 1
    d._v = data_v -- test 50: this data's version, for the computed cache above
    return d
end

-- the facts for one book, from the database
local function gatherFromDb(conn, rec, md5)
    local books = bookRows(conn, rec, md5)
    if not books then return nil end
    local ids, marks, hl, notes = {}, {}, 0, 0
    for i = 1, #books[1] do
        ids[#ids + 1] = tonumber(books[1][i])
        marks[#marks + 1] = "?"
        hl, notes = hl + n(books[2][i]), notes + n(books[3][i])
    end
    local mk = table.concat(marks, ",")
    local res = query(conn, "SELECT start_time, duration, page, total_pages FROM page_stat_data WHERE id_book IN ("
        .. mk .. ") ORDER BY start_time;", ids)
    if not res then return nil end
    local ev = {}
    for i = 1, #res[1] do ev[i] = { n(res[1][i]), n(res[2][i]), n(res[3][i]), n(res[4][i]) } end
    local f = Stats.gather(ev, statSettings())
    if not f then return nil end
    f.highlights, f.notes, f.ids = hl, notes, ids
    f.title = type(books.title) == "string" and books.title ~= "" and books.title or rec.title
    f.author = type(books.author) == "string" and books.author:match("^[^\n]*") or nil
    f.last_row = ev[#ev][1]
    -- your usual pace (KOReader's own totals for your other books), and how this book
    -- compares with your last ten
    local u = query(conn, "SELECT total_read_time, total_read_pages FROM book WHERE total_read_pages >= 20 AND id NOT IN ("
        .. mk .. ") ORDER BY last_open DESC;", ids)
    if u then
        local ut, up, faster, count = 0, 0, 0, 0
        local pph = f.pages * 3600 / f.secs
        for i = 1, #u[1] do
            local bt, bp = n(u[1][i]), n(u[2][i])
            if bt > 0 then
                ut, up = ut + bt, up + bp
                if count < 10 then
                    count = count + 1
                    if pph > bp * 3600 / bt then faster = faster + 1 end
                end
            end
        end
        if ut > 0 and up > 0 then f.usual_pph = up * 3600 / ut end
        if count >= 3 then f.rank_faster, f.rank_n = faster, count end
    end
    -- 2.1.11: longer than how many of your last ten other books
    local lp = query(conn, "SELECT pages FROM book WHERE pages > 0 AND id NOT IN (" .. mk .. ") ORDER BY last_open DESC LIMIT 10;", ids)
    if lp and #lp[1] >= 3 then
        local c = 0
        for i = 1, #lp[1] do if f.total > n(lp[1][i]) then c = c + 1 end end
        f.longer_than, f.others_n = c, #lp[1]
    end
    return f
end

-- ---- The saved facts (book-close cache) -----------------------------------------------

-- 2.2.17 (TK, Reddit): one small file per book (and per All Time / year / chapters entry)
-- in settings/orbitshelf/stats/, so closing a book writes that book's file only, not every
-- book's facts at once. The old single file (cache/bookorbit/orbitshelf_stats.lua) is split
-- into it once. Same calls as before: readSetting, saveSetting, delSetting, flush.
local store -- the split store, opened on first use (false: can't)

function Stats.storeFile()
    local ok, DataStorage = pcall(require, "datastorage")
    local dir = ok and DataStorage:getDataDir() or "."
    return dir .. "/cache/bookorbit/orbitshelf_stats.lua"
end

local Split = {}
Split.__index = Split

local function fileName(key) return (tostring(key):gsub("[^%w%-_]", "_")) .. ".lua" end

function Split:path(key) return self.dir .. "/" .. fileName(key) end

function Split:readSetting(key)
    if key == nil then return nil end
    local v = self.cache[key]
    if v == nil then
        local okO, st = pcall(self.LS.open, self.LS, self:path(key))
        v = okO and st and st:readSetting("data") or false
        self.cache[key] = v
    end
    return v or nil
end

function Split:saveSetting(key, v)
    if key == nil then return end
    self.cache[key], self.dirty[key] = v, true
end

function Split:delSetting(key)
    self.cache[key], self.dirty[key] = false, nil
    os.remove(self:path(key))
    os.remove(self:path(key) .. ".old")
end

function Split:flush()
    if next(self.dirty) == nil then return end
    local t0 = O.perfNow and O.perfNow()
    for key in pairs(self.dirty) do
        local v = self.cache[key]
        if v then
            local okO, st = pcall(self.LS.open, self.LS, self:path(key))
            if okO and st then
                st:saveSetting("data", v)
                pcall(st.flush, st)
            end
        else
            -- saved as nothing: gone
            os.remove(self:path(key))
            os.remove(self:path(key) .. ".old")
        end
    end
    self.dirty = {}
    if O.perf then O.perf("save: reading stats", t0) end
end

-- the saved books' entries, oldest first (by when their file was written)
function Split:bookFiles()
    local out = {}
    pcall(function()
        for name in O.lfs.dir(self.dir) do
            if (name:match("^md5_") or name:match("^bo_") or name:match("^orbit_")) and name:match("%.lua$") then
                local p = self.dir .. "/" .. name
                out[#out + 1] = { p, O.lfs.attributes(p, "modification") or 0 }
            end
        end
    end)
    table.sort(out, function(a, b) return a[2] < b[2] end)
    return out
end

local function openStore()
    if store == nil then
        local okL, LuaSettings = pcall(require, "luasettings")
        store = false
        if okL then
            local okD, dir = pcall(O.dataSubDir, "stats")
            if okD and dir then
                store = setmetatable({ dir = dir, LS = LuaSettings, cache = {}, dirty = {} }, Split)
                -- once: split the old single file into the folder
                local old = Stats.storeFile()
                if O.lfs.attributes(old, "mode") == "file" then
                    pcall(function()
                        local okO, st = pcall(LuaSettings.open, LuaSettings, old)
                        if okO and st and type(st.data) == "table" then
                            for k, v in pairs(st.data) do store:saveSetting(k, v) end
                            store:flush()
                        end
                    end)
                    os.remove(old)
                    os.remove(old .. ".old")
                    if O.cfg.diagnostics then O.logger.info(O.TAG, "diag: Reading Stats' saved facts moved to settings/orbitshelf/stats") end
                end
            end
        end
    end
    return store or nil
end

local function dbMtime() return O.lfs.attributes(dbPath(), "modification") end

-- 2.2.18 (TK, Dec 12): each finished read kept for good in stats/finished.lua (when it
-- started and finished, the time and pages), by title so every copy of a book shares it.
-- The finish date then holds even if KOReader's statistics lose the book (a reset, a
-- deleted copy), and a reopen never moves it. A few lines a book; never pruned.
local fin_store
local function finStore()
    if fin_store == nil then
        fin_store = false
        local st = openStore()
        local okL, LuaSettings = pcall(require, "luasettings")
        if st and okL then
            local okO, f = pcall(LuaSettings.open, LuaSettings, st.dir .. "/finished.lua")
            if okO and f then fin_store = f end
        end
    end
    return fin_store or nil
end
local function finKey(f, rec)
    local t = (type(f) == "table" and f.title) or (type(rec) == "table" and (rec.title or rec.display_title))
    return type(t) == "string" and t ~= "" and ("t:" .. t:lower()) or nil
end
-- the book's finished reads, oldest first ({ s = start, d = finished, secs, pages }), after
-- adding what these facts know; nil when none
function Stats.finishRecord(f, rec)
    local key = finKey(f, rec)
    local fs = key and finStore()
    if not fs then return nil end
    local list = fs:readSetting(key)
    list = type(list) == "table" and list or {}
    local changed = false
    for i, r in ipairs(type(f) == "table" and f.reads or {}) do
        local done = (i == #f.reads) and f.done_t or r.done_t
        if done and r.start then
            local k = dayKey(r.start)
            local hit
            for _j, e in ipairs(list) do if e.k == k then hit = e end end
            if not hit then
                list[#list + 1] = { k = k, s = r.start, d = done, secs = math.floor(r.secs or 0),
                    pages = f.unit ~= "pct" and i == #f.reads and f.pages or nil }
                changed = true
            elseif not hit.d or done < hit.d then
                hit.d, changed = done, true -- the earlier finish wins (a reopen never moves it)
            end
        end
    end
    if changed then
        table.sort(list, function(a, b) return (a.s or 0) < (b.s or 0) end)
        fs:saveSetting(key, list)
        pcall(fs.flush, fs)
    end
    return #list > 0 and list or nil
end

local function saveFacts(key, f, mtime)
    local st = openStore()
    if not st or not key then return end
    f.saved, f.db_mtime = os.time(), mtime
    st:saveSetting(key, f)
    st:flush()
    -- kept small: the oldest go past STORE_MAX books
    local files = st:bookFiles()
    for i = 1, #files - STORE_MAX do
        os.remove(files[i][1])
        os.remove(files[i][1] .. ".old")
        -- 2.2.17: and that book's chapters
        local md5 = files[i][1]:match("/md5_([%w]+)%.lua$")
        if md5 then
            os.remove(st:path("toc:" .. md5))
            os.remove(st:path("toc:" .. md5) .. ".old")
        end
    end
    if #files > STORE_MAX then st.cache = {} end
end

-- the facts for a book: the saved ones while statistics.sqlite3 hasn't changed for it,
-- else from the database (and saved). force: always from the database.
local function factsFor(rec, md5, key, force)
    local st = openStore()
    local saved = (not force and st and key) and st:readSetting(key) or nil
    if type(saved) ~= "table" or saved.v ~= FACTS_V then saved = nil end
    local mtime = dbMtime()
    if saved and mtime and saved.db_mtime == mtime then return saved, "saved" end
    local conn = openDb()
    if not conn then return saved, "saved (no database)" end
    local f, how
    local ok, err = pcall(function()
        -- the database changed, maybe not for this book: one small look before the whole read
        if saved and type(saved.ids) == "table" and #saved.ids > 0 then
            local marks = {}
            for i = 1, #saved.ids do marks[i] = "?" end
            local r = query(conn, "SELECT max(start_time) FROM page_stat_data WHERE id_book IN ("
                .. table.concat(marks, ",") .. ");", saved.ids)
            if r and n(r[1][1]) == n(saved.last_row) then f, how = saved, "saved (checked)" return end
        end
        f, how = gatherFromDb(conn, rec, md5), "database"
    end)
    pcall(conn.close, conn)
    if not ok then O.logger.warn(O.TAG, "Reading Stats:", tostring(err)) return nil end
    if f then pcall(saveFacts, key, f, mtime) end
    return f, how
end

local function keyFor(rec, md5)
    if md5 then return "md5:" .. md5 end
    local id = tonumber(rec and rec.bookorbit_id)
    return id and ("bo:" .. id) or nil
end

-- 2.2.18 test 27 (TK): a book you marked Finished (OrbitShelf's book history keeps when, since
-- 2.2.17) finished at the end of its last real sitting before you marked it, even when that
-- never got into the last 10% (notes, acknowledgements or a preview after the story). Only when
-- the reading rule found no finish before the mark. Returns the time, or nil
function Stats.markedDone(f, rec)
    if not (O.History and O.History.marks) or type(f) ~= "table" or f.unit == "pct" then return nil end
    local okM, marks = pcall(O.History.marks, (rec and (rec.title or rec.display_title)) or f.title)
    if not (okM and type(marks) == "table" and #marks > 0) then return nil end
    local tm = marks[#marks] + 600
    if f.done_t and f.done_t <= tm then return nil end
    local rd = f.reads and f.reads[#f.reads]
    local from = rd and rd.start or 0
    for i = #(f.sessions or {}), 1, -1 do
        local se = f.sessions[i]
        if se.stop <= tm and se.start >= from - 1 and (se.pages or 0) >= 3 and (se.top or 0) >= 0.5 then return se.stop end
    end
    return nil
end

-- everything for one book, or nil (no statistics for it on this Kobo)
function Stats.forBook(rec, path, pct, finished, finished_t)
    local id = tonumber(rec and rec.bookorbit_id) or (rec and rec.title) or "?"
    if mem[id] ~= nil then return mem[id] or nil end
    local md5 = path and fileMd5(path)
    local f, how = factsFor(rec or {}, md5, keyFor(rec, md5))
    -- 2.2.18 (TK's audit): finished = when reading got to the end (or, test 27, your last
    -- sitting before you marked it Finished), else the kept record, else the sidecar's date
    -- (which moves whenever the book is opened again)
    if f and finished then
        local okD, mk = pcall(Stats.markedDone, f, rec)
        if okD and mk then f.done_t = mk end
        local okR, kept = pcall(Stats.finishRecord, f, rec)
        local last = okR and type(kept) == "table" and kept[#kept] or nil
        finished_t = f.done_t or (last and last.d) or finished_t
    end
    -- test 42 (Board 95): BookOrbit's listening and other devices merged in
    if f and Stats.mergeIn then f = Stats.mergeIn(f, rec) end
    local d = f and Stats.derive(f, { pct = pct, finished = finished, finished_t = finished_t }) or nil
    if d then
        d.opts = { pct = pct, finished = finished, finished_t = finished_t }
        local okE, ex = pcall(Stats.extras, d, path)
        d.extras = okE and ex or {}
        d.md5, d.path = md5, path
        d.title = rec and (rec.title or rec.display_title) or f.title -- 2.1.23: X-Ray / ReadMastery notes are kept by title
    end
    if O.cfg and O.cfg.diagnostics then O.logger.info(O.TAG, "Reading Stats for", tostring(id), "from", tostring(how)) end
    mem[id] = d or false
    return d
end

-- a book closed (reader's CloseDocument, a tick later so KOReader's statistics are
-- written first): its facts worked out and saved for the Book Page
function Stats.saveOnClose(path, toc, toc_total)
    if not (O.cfg and O.cfg.bookpage_stats) or type(path) ~= "string" then return end
    local md5 = fileMd5(path)
    if not md5 then return end
    -- 2.1.11: the book's chapters (top level), with the page count they were taken at
    if type(toc) == "table" and #toc > 0 and tonumber(toc_total) then
        local st = openStore()
        if st then st:saveSetting("toc:" .. md5, { total = tonumber(toc_total), list = toc, saved = os.time() }) st:flush() end
    end
    local f, how = factsFor({}, md5, keyFor(nil, md5))
    if O.cfg.diagnostics then O.logger.info(O.TAG, "Reading Stats saved at close:", f and how or "no stats") end
    -- 2.1.26: Glimpse's list of the book's pictures, looked up now (once per book) so the
    -- stats page can show them later without opening the book
    if O.Glimpse and O.Glimpse.installed and O.Glimpse.installed() and not O.Glimpse.scan(path, true) then
        UIManager:scheduleIn(2, function() pcall(O.Glimpse.scan, path) end)
    end
end

-- 2.1.9: the book's highlights, notes and bookmarks from its sidecar (KOReader's
-- annotations: a highlight has pos0, a page bookmark doesn't), or nil
local function annotations(path)
    if type(path) ~= "string" then return nil end
    local got
    pcall(function()
        local DocSettings = require("docsettings")
        if DocSettings.hasSidecarFile and not DocSettings:hasSidecarFile(path) then return end
        local list = DocSettings:open(path):readSetting("annotations")
        if type(list) ~= "table" then return end
        local hl, notes, marks, hl_pages = 0, 0, 0, {}
        for _i, a in ipairs(list) do
            if type(a) == "table" then
                if a.pos0 then
                    hl = hl + 1
                    if tonumber(a.pageno) then hl_pages[#hl_pages + 1] = tonumber(a.pageno) end
                    if type(a.note) == "string" and a.note ~= "" then notes = notes + 1 end
                else
                    marks = marks + 1
                end
            end
        end
        got = { highlights = hl, notes = notes, bookmarks = marks, hl_pages = hl_pages }
    end)
    return got
end

-- a plugin's folder is there and it isn't turned off in KOReader's Plugin management
local function pluginOn(name)
    local off = G_reader_settings and G_reader_settings:readSetting("plugins_disabled")
    if type(off) == "table" and off[name] then return false end
    local dirs = { "plugins" }
    local ok, DataStorage = pcall(require, "datastorage")
    if ok then dirs[2] = DataStorage:getDataDir() .. "/plugins" end
    for _i, dir in ipairs(dirs) do
        if O.lfs.attributes(dir .. "/" .. name .. ".koplugin", "mode") == "directory" then return true end
    end
    return false
end

-- what sits beside the title: highlights / bookmarks (when there are any) and X-Ray /
-- Glimpse (when installed). 2.1.9: shown only, for placement; each opens its own
-- window later.
function Stats.extras(d, path)
    local ann = annotations(path)
    d.hl_pages = ann and ann.hl_pages or nil
    local hl = ann and ann.highlights or d.highlights or 0
    local notes = ann and ann.notes or d.notes or 0
    local out = {}
    if hl > 0 then
        out[#out + 1] = { id = "highlights", label = (hl == 1 and _("1 highlight") or T(_("%1 highlights"), hl))
            .. (notes > 0 and (" · " .. (notes == 1 and _("1 note") or T(_("%1 notes"), notes))) or "") }
    end
    if ann and ann.bookmarks > 0 then
        out[#out + 1] = { id = "bookmarks", label = ann.bookmarks == 1 and _("1 bookmark") or T(_("%1 bookmarks"), ann.bookmarks) }
    end
    -- 2.1.25 (TK): X-Ray and Glimpse only when they have something saved for this book
    -- (X-Ray's or KOAssistant's X-Ray, Glimpse's list of the book's pictures)
    if O.XRay and O.XRay.load and type(path) == "string" then
        local okX, data, src = pcall(O.XRay.load, path, d.pct)
        if okX and type(data) == "table" then
            -- 2.1.26 (TK): KOAssistant's X-Ray (X-Ray not installed) gets the same chip, named
            out[#out + 1] = { id = "xray", label = src == "koassistant" and _("X-Ray · KOAssistant") or _("X-Ray") }
        end
    end
    -- 2.1.37 (TK: the chip said "no maps, family trees or pictures"): only when Glimpse
    -- has pictures to show for this book after its own filter, so a tap opens them
    if pluginOn("glimpse") and Stats.glimpseSaved(path) and Stats.glimpseHas(path, d.pct) then
        out[#out + 1] = { id = "glimpse", label = _("Glimpse") }
    end
    return out
end

-- 2.1.37: pictures Glimpse would show (its filter, hidden / added, up to your chapter or locked)
function Stats.glimpseHas(path, pct)
    if not (O.Glimpse and O.Glimpse.pictures) then return true end
    local ok, pics = pcall(O.Glimpse.pictures, path, { pct = pct })
    return ok and type(pics) == "table" and type(pics.list) == "table" and #pics.list > 0
end

-- 2.1.25: whether Glimpse has gone through this book and found pictures (its saved scan
-- in the book's settings folder; it's only made once the book's been opened in Glimpse)
function Stats.glimpseSaved(path)
    if type(path) ~= "string" then return false end
    -- 2.1.26: Glimpse's own save or OrbitShelf's look through the book (made at book close)
    if O.Glimpse and O.Glimpse.saved then return O.Glimpse.saved(path, true) end
    local ok, dir = pcall(function() return require("docsettings"):getSidecarDir(path) end)
    if not (ok and dir) then return false end
    local f = io.open(dir .. "/glimpse.scan.lua", "r")
    if not f then return false end
    local txt = f:read("*a") or ""
    f:close()
    return txt:find("spine_index", 1, true) ~= nil
end

-- 2.2.17: Test Mode put the files back: read them again (nothing waiting is written)
function Stats.forget()
    if Stats._hero_cover then pcall(function() Stats._hero_cover:free() end) Stats._hero_cover = nil end -- test52
    store = nil
    mem = {}
    computedClear()
end

-- Clean Up Cache. 0.2d: returns how many saved-stats files and
-- bytes actually went, so the Clean Up message can report the
-- clearing instead of claiming the cache was already clean while
-- this store was emptied (it is cleared even with Offline Library
-- on; the numbers are worked out again when needed).
function Stats.clearStore()
    store = nil
    mem = {}
    computedClear()
    local files, bytes = 0, 0
    local function gone(path)
        local sz = O.lfs.attributes(path, "size") or 0
        if os.remove(path) then files, bytes = files + 1, bytes + sz end
    end
    pcall(gone, Stats.storeFile())
    -- 2.2.17: the per-entry files in settings/orbitshelf/stats
    pcall(function()
        local dir = O.dataDir() .. "/stats"
        for name in O.lfs.dir(dir) do
            if name ~= "." and name ~= ".." then gone(dir .. "/" .. name) end
        end
    end)
    return files, bytes
end

function Stats.reset() mem = {} computedClear() end

-- ---- Drawing --------------------------------------------------------------------------

local Screen = require("device").screen
local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local C = Blitbuffer.Color8
local INK, MID, SOFT, PALE, PAPER = Blitbuffer.COLOR_BLACK, C(0x77), C(0xAA), C(0xDD), Blitbuffer.COLOR_WHITE
-- 2.1.20 (TK: grey text is hard to read, night mode most of all): small text near black
local SUB = C(0x33)
local NIGHT = C(0xEE)

local function px(v) return Screen:scaleBySize(v) end
local function face(size) return Font:getFace("cfont", size) end
local function text(s, size, bold, color, max_w)
    local w = W("textwidget"):new{ text = s, face = face(size), bold = bold, fgcolor = color or INK, max_width = max_w }
    -- 2.2.11: Translation Diagnostics notes a translated line that didn't fit (CUT)
    if max_w and O.i18n and O.i18n.diagOn() then pcall(function() if w:isTruncated() then O.i18n.noteCut(s) end end) end
    return w
end

-- 2.2.18 (TK, m85 / m86b): Look › Tile Icons: a small icon from KOReader's own symbols font
-- (fonts/nerdfonts/symbols.ttf, as Bookshelf draws its cloud) in place of a tile's colour dash.
-- Off by default; a font without the icon keeps the dash
local GLYPH = { note = 0xEA86, clock = 0xE84F, calcheck = 0xE7EE, speed = 0xEBC4, today = 0xE7F5, range = 0xED77, flag = 0xE93B,
    chart = 0xE827, star = 0xEBCD, history = 0xE9D9, xray = 0xE715, sun = 0xECA7, print = 0xE23F, dna = 0xE272,
    trophy = 0xEC37, run = 0xEB6D, book = 0xE7BD, books = 0xE7BA, fast = 0xE851 }
local function utf8c(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64) end
    return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
end
local icon_cache, icon_n = {}, 0
-- test 47 (outside audits: a colour cdata's text is its address, so the cache grew at every
-- Stats open and could hand back an icon in the wrong colour): keyed by the colour's values,
-- and emptied past 64 icons
local function colourKey(c)
    -- test 49: a colour cdata compared with nil crashes KOReader, so ask its type instead
    if type(c) == "nil" then return "" end
    if type(c) ~= "cdata" then return tostring(c) end
    local okR, k = pcall(function()
        if c.r ~= nil then return string.format("%d,%d,%d", tonumber(c.r) or 0, tonumber(c.g) or 0, tonumber(c.b) or 0) end
        return tostring(tonumber(c.a) or 0)
    end)
    return okR and k or tostring(c)
end
local function icon(name, size, colour, always)
    if not ((always or O.cfg.tile_icons) and name and GLYPH[name]) then return nil end
    -- a raw colour or a { v = colour } table (test 47: either works)
    local cv = type(colour) == "table" and colour.v or colour
    colour = type(cv) ~= "nil" and { v = cv } or nil
    local k = name .. ":" .. size .. ":" .. colourKey(cv)
    if icon_cache[k] == nil then
        icon_n = icon_n + 1
        if icon_n > 64 then icon_cache, icon_n = {}, 1 end
        local ok, w = pcall(function()
            local fc = Font:getFace("symbols", size)
            if not fc then return false end
            return W("textwidget"):new{ text = utf8c(GLYPH[name]), face = fc, fgcolor = colour and colour.v or INK }
        end)
        icon_cache[k] = ok and w or false
    end
    return icon_cache[k] or nil
end
Stats.icon = icon

-- Colours: on a colour screen with colour on, a few accents (the shapes only; words
-- stay black and grey). Night mode inverts the screen, so the colours are flipped
-- first and land as meant. Otherwise every accent is its grey.
local function rgb(r, g, b, night)
    if night then r, g, b = 255 - r, 255 - g, 255 - b end
    return { v = Blitbuffer.ColorRGB32(r, g, b, 0xFF), rgb = true }
end
local function grey(c) return { v = c } end

local function palette()
    local colour = Screen.isColorEnabled and Screen:isColorEnabled() and Blitbuffer.ColorRGB32 ~= nil
    local night = Screen.night_mode == true
    local P = { colour = colour, night = night, ink = grey(INK), mid = grey(MID), soft = grey(SOFT),
        pale = grey(PALE), paper = grey(PAPER), sky_night = grey(NIGHT) }
    if not colour then
        P.tile, P.tile_hero, P.cell = grey(NIGHT), grey(NIGHT), grey(PALE)
        P.red, P.green = grey(INK), grey(MID)
        P.gold, P.gold_soft, P.blue, P.top = grey(INK), grey(SOFT), grey(INK), grey(INK)
        P.ground, P.ground_ahead, P.track = grey(SOFT), grey(PALE), grey(PALE)
        P.sky_day, P.bar_day, P.bar_night = grey(PAPER), grey(INK), grey(MID)
        P.purple = grey(MID)
        return P
    end
    -- as seen: night mode (dark page) / day mode (white page)
    P.gold = rgb(240, 170, 30, night)
    P.gold_soft = night and rgb(110, 85, 35, true) or rgb(245, 215, 150, false)
    P.blue = rgb(80, 150, 230, night)
    P.top = rgb(230, 70, 60, night)
    P.red = P.top
    P.green = rgb(60, 185, 110, night)
    -- 2.1.15: another Colour Theme than Vibrant: its blue, green, gold and red here too
    if O.Theme and not O.Theme.isDefault() then
        local c = O.Theme.colours()
        P.blue = rgb(c.blue[1], c.blue[2], c.blue[3], night)
        P.green = rgb(c.green[1], c.green[2], c.green[3], night)
        P.gold = rgb(c.gold[1], c.gold[2], c.gold[3], night)
        P.top = rgb(c.red[1], c.red[2], c.red[3], night)
        P.red = P.top
    end
    -- 2.1.11: the tiles
    P.tile = night and rgb(30, 33, 44, true) or rgb(238, 242, 248, false)
    P.tile_hero = night and rgb(40, 36, 30, true) or rgb(250, 243, 228, false)
    P.cell = night and rgb(44, 48, 60, true) or rgb(225, 230, 238, false)
    P.ground = night and rgb(55, 85, 125, true) or rgb(170, 200, 232, false)
    P.ground_ahead = night and rgb(26, 32, 44, true) or rgb(228, 233, 241, false)
    P.track = night and rgb(70, 70, 70, true) or rgb(215, 215, 215, false)
    P.sky_day = night and rgb(34, 36, 44, true) or rgb(236, 243, 251, false)
    P.sky_night = night and rgb(12, 14, 24, true) or rgb(196, 206, 228, false)
    P.bar_day = P.gold
    P.bar_night = night and rgb(250, 250, 250, true) or rgb(40, 60, 110, false)
    P.purple = rgb(165, 95, 225, night) -- 2.2.18 (Read Print): night
    return P
end

-- fill a rectangle with a palette colour (RGB on a colour buffer, else paintRect)
local function fill(bb, x, y, w, h, k)
    if w <= 0 or h <= 0 or type(k) == "nil" then return end
    -- test 47 (outside audits; test 45's crash was this): a raw colour works as well as a
    -- { v = colour } table
    if type(k) ~= "table" then bb:paintRect(x, y, w, h, k) return end
    if k.rgb and bb.paintRectRGB32 then bb:paintRectRGB32(x, y, w, h, k.v) else bb:paintRect(x, y, w, h, k.v) end
end

local function disc(bb, cx, cy, r, k)
    for dy = -r, r do
        local dx = math.floor(math.sqrt(r * r - dy * dy) + 0.5)
        fill(bb, cx - dx, cy + dy, 2 * dx + 1, 1, k)
    end
end

-- a line of squares from one point to another (t: thickness)
local function line(bb, x0, y0, x1, y1, t, k)
    local len = math.max(math.abs(x1 - x0), math.abs(y1 - y0))
    local steps = math.max(1, math.floor(len))
    for i = 0, steps do
        local f = i / steps
        fill(bb, math.floor(x0 + (x1 - x0) * f - t / 2), math.floor(y0 + (y1 - y0) * f - t / 2), t, t, k)
    end
end

local function dashed(bb, x0, y0, x1, y1, t, k, on, off)
    local len = math.sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2)
    if len < 1 then return end
    local pos = 0
    while pos < len do
        local e = math.min(len, pos + on)
        line(bb, x0 + (x1 - x0) * pos / len, y0 + (y1 - y0) * pos / len,
            x0 + (x1 - x0) * e / len, y0 + (y1 - y0) * e / len, t, k)
        pos = pos + on + off
    end
end

-- a widget that draws itself: draw(bb, x, y, w, h)
local Canvas = W("widget"):extend{ width = 0, height = 0 }
function Canvas:getSize() return Geom:new{ w = self.width, h = self.height } end
function Canvas:paintTo(bb, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.width, h = self.height }
    self.draw(bb, x, y, self.width, self.height)
end
local function canvas(w, h, draw) return Canvas:new{ width = w, height = h, draw = draw } end
-- a fixed-size box with its content at the top left
local function boxed(child, w, h)
    return canvas(w, h, function(bb, x, y) child:paintTo(bb, x, y) end)
end

-- SimpleUI's critter (the one picked there), or nil without SimpleUI
local function critter(mood, max_w, max_h)
    if type(O.critterSprite) ~= "function" then return nil end
    local ok, sp = pcall(O.critterSprite, mood, max_w, max_h)
    return ok and sp or nil
end

-- ---- TIME / DAYS / LEFT -------------------------------------------------------------------

-- the little chart under each column
local function barsChart(d, w, h, P)
    local list = d.day_list
    local from = math.max(1, #list - 9)
    local top
    for i = from, #list do if not top or list[i].secs > list[top].secs then top = i end end
    local lab = top and text(O.i18n.date("%a ", list[top].t) .. durS(list[top].secs), 11, true, INK) or nil
    local lab_h = lab and lab:getSize().h + px(2) or 0
    return canvas(w, h, function(bb, x, y)
        local count = #list - from + 1
        local slot = w / 10
        local bw = math.max(px(3), math.floor(slot * 0.78))
        local gh = h - lab_h
        local max_s = top and list[top].secs or 1
        for i = from, #list do
            local bx = x + math.floor((i - from + 10 - count) * slot)
            local bh = math.max(px(2), math.floor(list[i].secs / max_s * gh))
            fill(bb, bx, y + h - bh, bw, bh, i == top and P.top or (P.colour and P.blue or P.soft))
            if i == top and lab then
                local lx = math.max(x, math.min(x + w - lab:getSize().w, bx + math.floor(bw / 2 - lab:getSize().w / 2)))
                lab:paintTo(bb, lx, y + h - bh - lab_h)
            end
        end
    end)
end

local function dotsChart(d, w, h, P)
    local lab = text(_("filled: a day you read"), 11, false, SUB, w)
    return canvas(w, h, function(bb, x, y)
        local count = math.min(14, d.days_since)
        local today = midnight(d.finished and d.finish_t or d.now)
        local slot = w / math.max(count, 7)
        local r = math.max(px(3), math.min(px(7), math.floor(slot * 0.32)))
        local cy = y + math.floor((h - lab:getSize().h) / 2)
        for i = 1, count do
            local t = today - (count - i) * 86400
            local cx = x + math.floor((i - 0.5) * slot)
            if d.days[dayKey(t + 3600)] then
                disc(bb, cx, cy, r, P.gold)
            else
                disc(bb, cx, cy, r, P.soft)
                disc(bb, cx, cy, math.max(1, r - px(2)), P.paper)
            end
        end
        lab:paintTo(bb, x, y + h - lab:getSize().h)
    end)
end

local function progressChart(d, w, h, P)
    local lab = text(d.finished and _("finished") or (math.floor(d.pct * 100) .. "%"), 11, false, SUB)
    return canvas(w, h, function(bb, x, y)
        local bh = px(10)
        local by = y + math.floor((h - lab:getSize().h) / 2 - bh / 2)
        local fw = math.floor(w * (d.finished and 1 or d.pct))
        if P.colour then fill(bb, x, by, w, bh, P.track) else bb:paintRoundedRect(x, by, w, bh, PALE, math.floor(bh / 2)) end
        if fw > 0 then
            if P.colour then fill(bb, x, by, fw, bh, P.gold)
            else bb:paintRoundedRect(x, by, math.max(fw, bh), bh, INK, math.floor(bh / 2)) end
        end
        lab:paintTo(bb, x, y + h - lab:getSize().h)
    end)
end

-- the three columns. big: the number's size; chart_h: 0 = no charts
local function columns(d, w, big, chart_h, P)
    local gap = px(16)
    local cw = math.floor((w - 2 * gap) / 3)
    local per_day = d.days_read > 0 and d.secs / d.days_read or 0
    local cols = {
        { _("TIME"), durS(d.secs), T(_("%1 a reading day"), durS(per_day)), barsChart },
        { _("DAYS"), T(_("%1 of %2"), d.days_read, d.days_since),
          T(d.days_read >= d.days_since and _("every day since %1") or _("since %1"), day(d.first)), dotsChart },
    }
    if d.finished then
        cols[3] = { _("DONE"), day(d.finish_t), d.took_days == 1 and _("in 1 day") or T(_("in %1 days"), d.took_days), progressChart }
    else
        cols[3] = { _("LEFT"), durS(d.left_secs),
            T(_("%1 to go"), amount(d, d.pages_left)), progressChart }
    end
    local row = W("horizontalgroup"):new{ align = "top" }
    for i, c in ipairs(cols) do
        if i > 1 then row[#row + 1] = W("horizontalspan"):new{ width = gap } end
        local head = text(c[1], 12, true, INK, cw)
        local g = W("verticalgroup"):new{ align = "left", head,
            canvas(cw, px(4), function(bb, x, y) fill(bb, x, y + px(1), cw, px(2), P.blue) end),
            text(c[2], big, true, INK, cw), text(c[3], 12, false, SUB, cw) }
        if chart_h > 0 then
            g[#g + 1] = W("verticalspan"):new{ width = px(6) }
            g[#g + 1] = c[4](d, cw, chart_h, P)
        end
        row[#row + 1] = g
    end
    return row
end

-- the grey line under the columns
local function paceLine(d)
    local bits = {}
    -- 2.1.9: today with this book, or when you last read it
    if d.today and not d.finished then
        bits[#bits + 1] = T(_("Today %1, %2"), durS(d.today.secs),
            amount(d, d.today.pages))
    elseif not d.finished and d.last_read_days >= 1 then
        bits[#bits + 1] = d.last_read_days == 1 and T(_("Last read yesterday (%1)"), day(d.last))
            or T(_("Last read %1 days ago (%2)"), d.last_read_days, day(d.last))
    end
    local p = paceWords(d)
    if d.rank_faster and d.rank_n then
        if d.rank_faster * 2 >= d.rank_n then p = p .. ", " .. T(_("faster than %1 of your last %2"), d.rank_faster, d.rank_n)
        else p = p .. ", " .. T(_("slower than %1 of your last %2"), d.rank_n - d.rank_faster, d.rank_n) end
    end
    bits[#bits + 1] = p
    local s = #d.sessions == 1 and _("1 sitting") or T(_("%1 sittings"), #d.sessions)
    if d.longest and #d.sessions > 1 then
        s = s .. ", " .. T(_("about %1 each, longest %2"), durS(d.secs / #d.sessions), durS(d.longest.secs))
    end
    bits[#bits + 1] = s
    local last = d.sessions[#d.sessions]
    if last and last.pages > 0 and not d.finished then
        bits[#bits + 1] = T(_("%1 last time"), amount(d, last.pages))
    end
    return table.concat(bits, "  ·  ")
end

-- "A night book · 78% after 9 PM" (when one part of the day has most of it)
local WHEN = {
    morning = { _("A morning book"), _("%1% 5 AM to noon") },
    afternoon = { _("An afternoon book"), _("%1% noon to 5 PM") },
    evening = { _("An evening book"), _("%1% 5 to 9 PM") },
    night = { _("A night book"), _("%1% after 9 PM") },
}
local function whenLine(d)
    local wl = d.when and WHEN[d.when]
    if not wl or d.when_share < 0.5 then return nil end
    return wl[1] .. "  ·  " .. T(wl[2], math.floor(d.when_share * 100 + 0.5))
end

-- ---- The Description box's other side ---------------------------------------------------

-- as much as fits `lines` lines of `line_h` (the Description box's own size)
function Stats.panel(d, w, lines, line_h)
    local P = palette()
    local room = lines * line_h
    local hint = text(_("Tap for all your stats ›"), 13, true, INK)
    local function hintRow()
        return canvas(w, hint:getSize().h, function(bb, x, y) hint:paintTo(bb, x + w - hint:getSize().w, y) end)
    end
    local wl = whenLine(d)
    local tries = {
        { 24, px(46), true, true }, { 22, px(40), false, true }, { 22, px(34), false, false },
        { 20, 0, false, false }, { 18, 0, false, false, true },
    }
    local g
    for _i, t in ipairs(tries) do
        g = W("verticalgroup"):new{ align = "left" }
        if t[3] and d.summary then
            g[#g + 1] = text(d.summary, 14, true, INK, w)
            g[#g + 1] = W("verticalspan"):new{ width = px(6) }
        end
        g[#g + 1] = columns(d, w, t[1], t[2], P)
        if t[4] then
            g[#g + 1] = W("verticalspan"):new{ width = px(6) }
            g[#g + 1] = text(wl or paceWords(d), 12, false, SUB, w)
        end
        if not t[5] then
            g[#g + 1] = W("verticalspan"):new{ width = px(4) }
            g[#g + 1] = hintRow()
        end
        if g:getSize().h <= room then break end
    end
    if g:getSize().h > room then
        -- a very small box: one line, and the tap
        g = W("verticalgroup"):new{ align = "left",
            text(T(_("%1 read  ·  %2 of %3 days  ·  %4 left"), durS(d.secs), d.days_read, d.days_since,
                d.finished and _("none") or durS(d.left_secs)), 14, true, INK, w) }
        if room >= 2 * line_h then g[#g + 1] = hintRow() end
    end
    return boxed(g, w, room)
end

-- ---- The stats page (2.1.11): one screen of tiles, each opening its own card -------------

-- a rounded rectangle filled with a palette colour (RGB too): rows inset at the corners
local function roundFill(bb, x, y, w, h, r, k)
    if w <= 0 or h <= 0 then return end
    r = math.min(r, math.floor(h / 2), math.floor(w / 2))
    for dy = 0, r - 1 do
        local inset = r - math.floor(math.sqrt(r * r - (r - dy - 0.5) ^ 2) + 0.5)
        fill(bb, x + inset, y + dy, w - 2 * inset, 1, k)
        fill(bb, x + inset, y + h - 1 - dy, w - 2 * inset, 1, k)
    end
    fill(bb, x, y + r, w, h - 2 * r, k)
end

-- a caption that wraps (2 lines at most)
-- 2.2.11 (row 87): words that wrap instead of being cut (narrow screens, long words)
-- test 42 (m100j3): listened = striped (diagonal lines on a light ground), as the ring has it
-- test 46 (TK, Dec 19: "some its pink some its hollow with line"; m131 approved): listening
-- has one look everywhere: an outline with a music note (♪) in it where there's room; the
-- outline in the text colour (the time of day's colour where the ring knows it)
local function listenColour(P)
    return { v = INK }
end
local function hatch(bb, x, y, w, h, k)
    if w <= 0 or h <= 0 then return end
    local lw = (w >= px(6) and h >= px(6)) and px(2) or 1
    local kv = (type(k) == "table" and k.v) or k or INK
    if w <= 2 * lw or h <= 2 * lw then bb:paintRect(x, y, w, h, kv) return end
    -- test 47 (TK, m134 approved: "maybe for audio add like stripes"): the outline, light
    -- diagonal stripes inside, and the ♪ in the middle with the stripes kept off it
    local sz = h >= px(30) and 14 or (h >= px(16) and 10 or nil)
    local n = sz and icon and icon("note", sz, { v = kv }, true)
    if n and not (n:getSize().w + px(6) <= w and n:getSize().h <= h) then n = nil end
    local nx0, ny0, nx1, ny1 = -1, -1, -1, -1
    if n then
        nx0 = x + math.floor((w - n:getSize().w) / 2) - px(2)
        ny0 = y + math.floor((h - n:getSize().h) / 2)
        nx1, ny1 = nx0 + n:getSize().w + px(4), ny0 + n:getSize().h
    end
    local st = math.max(3, px(6))
    for yy = y + lw, y + h - lw - 1 do
        local off = (yy - y) % st
        for xx = x + lw + (st - off) % st, x + w - lw - 1, st do
            if not (xx >= nx0 and xx < nx1 and yy >= ny0 and yy < ny1) then bb:paintRect(xx, yy, 1, 1, kv) end
        end
    end
    bb:paintRect(x, y, w, lw, kv)
    bb:paintRect(x, y + h - lw, w, lw, kv)
    bb:paintRect(x, y, lw, h, kv)
    bb:paintRect(x + w - lw, y, lw, h, kv)
    if n then n:paintTo(bb, nx0 + px(2), ny0) end
end
Stats.hatch = hatch

local function wrap(s, size, color, w, align)
    return W("textboxwidget"):new{ text = s, face = face(size), width = w, fgcolor = color or SUB, alignment = align or "left" }
end

local function caption(s, w, lines)
    local probe = W("textboxwidget"):new{ text = "A\nA", face = face(12), width = w }
    return W("textboxwidget"):new{ text = s, face = face(12), width = w, fgcolor = SUB,
        height = (lines or 2) * math.floor(probe:getSize().h / 2),
        height_adjust = true, height_overflow_show_ellipsis = true }
end

local function dayShort(t) return O.i18n.date("%b ", t) .. tonumber(os.date("%d", t)) end

-- 2.1.13: the drawing helpers, for the rings (orbitshelf_rings.lua)
Stats._kit = { px = px, text = text, fill = fill, disc = disc, roundFill = roundFill, canvas = canvas,
    dayKey = dayKey, midnight = midnight, daysBetween = daysBetween, durS = durS, dayShort = dayShort, amount = amount,
    chgWords = function(a, b) return Stats.chgWords(a, b) end, -- 2.2.18
    chapterState = function(chs, d) return Stats.chapterState and Stats.chapterState(chs, d) end, -- test 43
    rgb = rgb, grey = grey, C = C, INK = INK, MID = MID, SUB = SUB, SOFT = SOFT, PAPER = PAPER, PALE = PALE, -- test 42: PALE
    openStore = openStore, openDb = openDb, query = query, fileMd5 = fileMd5, dbMtime = dbMtime, maxSec = statSettings,
    icon = icon, glyph = function(name, size, colour) return icon(name, size, colour, true) end, -- 2.2.18 test 26
    palette = palette, critter = critter, day = day, hour12 = hour12, line = line, wrap = wrap,
    tapPos = function() return Stats._tap_pos end } -- 2.1.28: All Time, and taps inside Your Year
local function rings()
    local ok, R = pcall(require, "orbitshelf_rings")
    if not ok then O.logger.warn(O.TAG, "Reading Stats rings:", tostring(R)) end
    return ok and R or nil
end

-- ---- What the page needs besides the numbers (looked up once per opening) -------------

-- test 50: a chapter's printed number, from its title ("Chapter 12", "12. The Return",
-- "CHAPTER XII", "Chapter Twelve"), or nil. Returns the number and how to label it
-- (roman numerals stay roman). A bare leading number needs its punctuation, so a
-- title like "3 Days Later" or a year isn't taken for a chapter number.
local WORD_NUM = { zero = 0, one = 1, two = 2, three = 3, four = 4, five = 5, six = 6, seven = 7,
    eight = 8, nine = 9, ten = 10, eleven = 11, twelve = 12, thirteen = 13, fourteen = 14,
    fifteen = 15, sixteen = 16, seventeen = 17, eighteen = 18, nineteen = 19, twenty = 20,
    thirty = 30, forty = 40, fifty = 50, sixty = 60, seventy = 70, eighty = 80, ninety = 90 }
local function romanValue(s)
    local vals = { i = 1, v = 5, x = 10, l = 50, c = 100, d = 500, m = 1000 }
    local total, prev = 0, 0
    for i = #s, 1, -1 do
        local v = vals[s:sub(i, i)]
        if not v then return nil end
        if v < prev then total = total - v else total, prev = total + v, v end
    end
    if total < 1 or total > 500 then return nil end
    -- only a properly written numeral ("iiii" or "vx" in a title isn't one)
    local out, rest = "", total
    for _i, p in ipairs({ { 1000, "m" }, { 900, "cm" }, { 500, "d" }, { 400, "cd" }, { 100, "c" },
            { 90, "xc" }, { 50, "l" }, { 40, "xl" }, { 10, "x" }, { 9, "ix" }, { 5, "v" },
            { 4, "iv" }, { 1, "i" } }) do
        while rest >= p[1] do out, rest = out .. p[2], rest - p[1] end
    end
    return out == s and total or nil
end
local function printedNumber(title)
    local low = tostring(title or ""):lower()
    local tok = low:match("^%s*chapter%s+([%w%-]+)") or low:match("^%s*chapitre%s+([%w%-]+)")
        or low:match("^%s*capitulo%s+([%w%-]+)") or low:match("^%s*kapitel%s+([%w%-]+)")
        or low:match("^%s*chap%.%s*([%w%-]+)") or low:match("^%s*ch%.%s*([%w%-]+)")
    if tok then
        if tok:match("^%d+$") then
            local v = tonumber(tok)
            if v and v <= 999 then return v, tostring(v) end
            return nil
        end
        if WORD_NUM[tok] then return WORD_NUM[tok], tostring(WORD_NUM[tok]) end
        local a, b = tok:match("^([%a]+)%-([%a]+)$")
        if a and b and WORD_NUM[a] and WORD_NUM[b] and WORD_NUM[a] >= 20 and WORD_NUM[b] < 10 then
            local v = WORD_NUM[a] + WORD_NUM[b]
            return v, tostring(v)
        end
        local rv = romanValue(tok)
        if rv then return rv, tok:upper() end
        return nil
    end
    local lead = low:match("^%s*(%d+)%s*[%.%):%-]") or low:match("^%s*(%d+)%s*$")
    if lead then
        local v = tonumber(lead)
        if v and v <= 999 then return v, tostring(v) end
        return nil
    end
    local rlead = low:match("^%s*([ivxlcdm]+)%s*[%.%):%-]")
    if rlead then
        local rv = romanValue(rlead)
        if rv then return rv, rlead:upper() end
    end
    return nil
end
-- test 50: front and back matter in the table of contents, which isn't a chapter.
-- "drop": never a chapter, wherever it sits. "edge": front/back matter only at the
-- book's edges (a Preface before Chapter 1, Notes after the last chapter); the same
-- word in the middle of the book is left alone. Prologue and Epilogue are the story.
local MATTER_DROP = { cover = true, ["front cover"] = true, ["back cover"] = true, title = true,
    ["title page"] = true, ["half title"] = true, copyright = true, ["copyright page"] = true,
    contents = true, ["table of contents"] = true, ["contents page"] = true, illustrations = true,
    ["list of illustrations"] = true, ["list of figures"] = true, ["list of tables"] = true,
    ["list of maps"] = true, ["also by"] = true, ["about the author"] = true,
    ["about the authors"] = true, excerpt = true, excerpts = true, preview = true,
    ["sneak peek"] = true, praise = true }
local MATTER_EDGE = { dedication = true, epigraph = true, foreword = true, preface = true,
    introduction = true, intro = true, acknowledgements = true, acknowledgments = true,
    afterword = true, appendix = true, appendices = true, notes = true, endnotes = true,
    bibliography = true, references = true, index = true, glossary = true,
    ["author s note"] = true, ["authors note"] = true, ["translator s note"] = true,
    ["reading group guide"] = true, ["discussion questions"] = true, chronology = true,
    ["dramatis personae"] = true, ["cast of characters"] = true }
local function matterKind(title)
    local s = tostring(title or ""):lower():gsub("[^%w]+", " "):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
    if MATTER_DROP[s] or s:match("^also by ") or s:match("^praise for ") or s:match("^about the author") then
        return "drop"
    end
    if MATTER_EDGE[s] or s:match("^appendix ") or s:match("^introduction to ") then return "edge" end
    return nil
end
local function isPartTitle(title)
    local tl = tostring(title or ""):lower()
    return tl:match("^%s*part%s") or tl:match("^%s*book%s+%w+%s*$")
        or tl:match("^%s*partie%s") or tl:match("^%s*parte%s") or nil
end

-- the chapters (saved at book close), scaled to the book's page count now, with your
-- time and pages in each; nil when none were saved. test 50: same-page entries are
-- deduped (a part's heading and its first chapter on one page both stay), front and
-- back matter is left out, and each chapter keeps its printed number when its title
-- has one. The result is kept in the computed cache, so redraws don't rescan.
local function chapters(d)
    if not d.md5 or type(d.page_secs) ~= "table" then return nil end
    local st = openStore()
    local rec = st and st:readSetting("toc:" .. d.md5)
    if type(rec) ~= "table" or type(rec.list) ~= "table" or #rec.list < 2 then return nil end
    local stamp = table.concat({ rec.saved or 0, rec.total or 0, #rec.list, d.total or 0,
        d.page_now or 0, d.secs or 0 }, ":")
    local ce = computedEntry(d)
    if ce and ce.chapters_stamp == stamp then
        d.chapter_now = ce.chapter_now
        return ce.chapters or nil
    end
    local scale = d.total / math.max(1, tonumber(rec.total) or d.total)
    local raw = {}
    for i, c in ipairs(rec.list) do
        local title = tostring(c.title or ""):gsub("^%s+", ""):gsub("%s+$", "")
        if title ~= "" then
            local a = math.max(1, math.min(d.total, math.floor((tonumber(c.page) or 1) * scale + 0.5)))
            local part = isPartTitle(title) and true or nil
            local printed, label
            if not part then printed, label = printedNumber(title) end
            raw[#raw + 1] = { title = title, a = a, part = part, printed = printed, label = label,
                matter = (not part and not printed) and matterKind(title) or nil, ord = i }
        end
    end
    table.sort(raw, function(x, y)
        if x.a ~= y.a then return x.a < y.a end
        if (x.part or false) ~= (y.part or false) then return x.part and true or false end
        return x.ord < y.ord
    end)
    local first_real, last_real
    for i, c in ipairs(raw) do
        if not c.matter and not c.part then first_real = first_real or i last_real = i end
    end
    local kept = {}
    for i, c in ipairs(raw) do
        if c.matter ~= "drop" and not (c.matter == "edge" and (not first_real or i < first_real or i > last_real)) then
            kept[#kept + 1] = c
        end
    end
    -- one chapter (and at most one part heading) a page: the printed, fuller entry wins
    local function score(c)
        return (c.printed and 4 or 0) + math.min(#c.title, 60) / 100 + (c.matter and -2 or 0)
    end
    local chs, i = {}, 1
    while i <= #kept do
        local j, best_ch, best_part = i, nil, nil
        while j <= #kept and kept[j].a == kept[i].a do
            local c = kept[j]
            if c.part then
                if not best_part or score(c) > score(best_part) then best_part = c end
            elseif not best_ch or score(c) > score(best_ch) then best_ch = c end
            j = j + 1
        end
        if best_part then chs[#chs + 1] = best_part end
        if best_ch then chs[#chs + 1] = best_ch end
        i = j
    end
    local has_chapter = false
    for _i, c in ipairs(chs) do if not c.part then has_chapter = true break end end
    if not has_chapter then
        if ce then ce.chapters, ce.chapters_stamp, ce.chapter_now = false, stamp, nil end
        return nil
    end
    d.chapter_now = nil
    for k, c in ipairs(chs) do
        c.matter, c.ord = nil, nil
        c.b = k < #chs and math.max(c.a, chs[k + 1].a - 1) or d.total
        c.secs, c.pages = 0, 0
        for pg = c.a, c.b do
            local s = d.page_secs[pg]
            if s then c.secs, c.pages = c.secs + s, c.pages + 1 end
        end
        if (d.page_now or 0) >= c.a and (d.page_now or 0) <= c.b then
            if not c.part then d.chapter_now = k elseif not d.chapter_now then d.chapter_now = k end
        end
    end
    if ce then ce.chapters, ce.chapters_stamp, ce.chapter_now = chs, stamp, d.chapter_now end
    return chs
end
-- test 43: which chapter you're in, worked out for this d (the kept chapter list was made for an
-- earlier one: TK's tile said "In 1 of 13 · -90 pages left"), the chapters numbered without the
-- parts, and the listened time in each (from where each listening session started and ended).
-- test 50: num is the printed number when the title has one (label: how to write it,
-- roman stays roman), seq is the plain count for cadence ("every 5th"), and the whole
-- state is kept in the computed cache so redraws don't rescan the sittings.
local function chapterState(chs, d)
    if type(chs) ~= "table" or type(d) ~= "table" then return nil end
    local sess = d.sessions or {}
    local stamp = table.concat({ d.page_now or 0, d.total or 0, d.secs or 0, #sess,
        sess[#sess] and sess[#sess].stop or 0 }, ":")
    local ce = computedEntry(d)
    if ce and ce.cs and ce.cs_chs == chs and ce.cs_stamp == stamp then return ce.cs end
    local cur, num, label, seq, cn = nil, {}, {}, {}, 0
    for i, c in ipairs(chs) do
        if not c.part then
            cn = cn + 1
            seq[i] = cn
            local printed, lab = c.printed, c.label
            if printed == nil then printed, lab = printedNumber(c.title) end
            num[i] = printed or cn
            label[i] = lab or tostring(num[i])
        end
        if (d.page_now or 0) >= c.a and (d.page_now or 0) <= c.b then cur = i end
        c.lsecs = 0
    end
    while cur and chs[cur].part and chs[cur + 1] do cur = cur + 1 end
    for _i, se in ipairs(sess) do
        if se.kind == "listen" and se.pos and se.from_p then
            local a, b = se.from_p * d.total, se.pos * d.total
            local span = math.max(1, b - a)
            for _j, c in ipairs(chs) do
                local ov = math.min(b, c.b + 1) - math.max(a, c.a)
                if ov > 0 then c.lsecs = c.lsecs + se.secs * ov / span end
            end
        end
    end
    local cs = { cur = cur, num = num, label = label, seq = seq, n = cn }
    if ce then ce.cs, ce.cs_chs, ce.cs_stamp = cs, chs, stamp end
    return cs
end
Stats.chapterState = chapterState

-- the words you looked up in this book (KOReader's Vocabulary Builder), or nil
local function words(title)
    if type(title) ~= "string" or title == "" then return nil end
    local path = require("datastorage"):getSettingsDir() .. "/vocabulary_builder.sqlite3"
    if O.lfs.attributes(path, "mode") ~= "file" then return nil end
    local ok, SQ3 = pcall(require, "lua-ljsqlite3/init")
    if not ok then return nil end
    local okc, conn = pcall(SQ3.open, path, "ro")
    if not okc or not conn then return nil end
    local got
    pcall(function()
        local res = query(conn, "SELECT v.word FROM vocabulary v JOIN title t ON v.title_id = t.id "
            .. "WHERE lower(t.name) = lower(?) ORDER BY v.create_time DESC;", { title })
        if res and #res[1] > 0 then
            got = { count = #res[1], latest = tostring(res[1][1]), list = {} }
            -- 2.2.5: the newest few, for the Words card
            for i = 1, math.min(6, #res[1]) do got.list[i] = tostring(res[1][i]) end
        end
    end)
    pcall(conn.close, conn)
    return got
end

-- X-Ray's people and places for this book (its xray_cache.lua in the book's sidecar
-- folder, read as plain data), with your reading time on the pages each is mentioned
-- on, up to your page only. nil without X-Ray or its file.
local function xray(d)
    if type(d.path) ~= "string" or not pluginOn("xray") then return nil end
    local data
    pcall(function()
        local dir = require("docsettings"):getSidecarDir(d.path)
        local file = dir .. "/xray_cache.lua"
        if O.lfs.attributes(file, "mode") ~= "file" then return end
        local chunk = loadfile(file)
        if not chunk then return end
        setfenv(chunk, {})
        local ok, v = pcall(chunk)
        if ok and type(v) == "table" then data = v end
    end)
    if not data then return nil end
    local ps = d.page_secs or {}
    local function walk(list)
        local out, met = {}, 0
        for _i, e in ipairs(type(list) == "table" and list or {}) do
            if type(e) == "table" and type(e.name) == "string" then
                local seen, secs, any, pages = {}, 0, false, {}
                for _j, m in ipairs(type(e.mentions) == "table" and e.mentions or {}) do
                    local pg = type(m) == "table" and tonumber(m.page)
                    if pg and pg <= d.page_now then
                        any = true
                        if not seen[pg] then seen[pg] = true secs = secs + (ps[pg] or 0) pages[#pages + 1] = pg end
                    end
                end
                if any then met = met + 1 end
                -- 2.2.5: the pages too (spoiler-free: only up to your page), for Who Shows Up Where
                table.sort(pages)
                if secs > 0 then out[#out + 1] = { name = e.name, secs = secs, pages = pages } end
            end
        end
        table.sort(out, function(a, b) return a.secs > b.secs end)
        return out, met
    end
    local people, met_p = walk(data.characters)
    local hist, met_h = walk(data.historical_figures)
    for _i, h in ipairs(hist) do people[#people + 1] = h end
    table.sort(people, function(a, b) return a.secs > b.secs end)
    local places, met_l = walk(data.locations)
    local total_p = (type(data.characters) == "table" and #data.characters or 0)
    return { people = people, places = places, met_people = met_p + met_h, met_places = met_l, known = total_p }
end

-- ---- Moments and habits, worked out from the numbers ------------------------------------

-- 2.2.18 (TK, m88): pages an hour in 10 equal parts of the book (up to your page), from the
-- time on each page. Returns { pts = { { i, a, b, pph } }, avg }, or nil (Kobo only)
function Stats.pace10(d)
    if d._pace10 ~= nil then return d._pace10 or nil end
    d._pace10 = false
    local ps = d.page_secs
    if d.unit == "pct" or type(ps) ~= "table" or (d.total or 0) < 50 then return nil end
    local upto = d.finished and d.total or (d.page_now or d.total)
    local pts, ts, tn = {}, 0, 0
    for i = 1, 10 do
        local a, b = math.floor((i - 1) * d.total / 10) + 1, math.floor(i * d.total / 10)
        if a > upto then break end
        local sx, np = 0, 0
        for pg = a, math.min(b, upto) do
            local v = ps[pg]
            if v and v > 0 then sx, np = sx + v, np + 1 end
        end
        if np >= 3 and sx >= 120 then
            pts[#pts + 1] = { i = i, a = a, b = b, pph = np * 3600 / sx }
            ts, tn = ts + sx, tn + np
        end
    end
    if #pts < 5 or ts <= 0 then return nil end
    local slow, fast = pts[1], pts[1]
    for i = 2, #pts do
        if pts[i].pph < slow.pph then slow = pts[i] end
        if pts[i].pph > fast.pph then fast = pts[i] end
    end
    d._pace10 = { pts = pts, avg = d.pph or (tn * 3600 / ts), slow = slow, fast = fast }
    return d._pace10
end

-- 2.2.18 (TK, m88 / m89a): the read in a line, from the pace in 10 parts and the last day
function Stats.readLine(d)
    local pz = Stats.pace10(d)
    if not pz then return nil end
    local function part(lo, hi)
        local sm, cnt = 0, 0
        for _i, pt in ipairs(pz.pts) do if pt.i >= lo and pt.i <= hi then sm, cnt = sm + pt.pph, cnt + 1 end end
        return cnt > 0 and sm / cnt or nil
    end
    local a, m, e = part(1, 3), part(4, 7), part(8, 10)
    if not (a and m) then return nil end
    local function cmp(x, y) return x > y * 1.1 and 1 or (x < y * 0.9 and -1 or 0) end
    local s1 = ({ [1] = _("Started quickly"), [0] = _("Started steadily"), [-1] = _("Started slowly") })[cmp(a, pz.avg)]
    local s2 = ({ [1] = _("sped up through the middle"), [0] = _("kept the pace through the middle"),
        [-1] = _("slowed through the middle") })[cmp(m, a)]
    if not (d.finished and e) then return T(_("%1, %2 so far."), s1, s2) end
    local s3 = ({ [1] = _("sped up toward the end"), [0] = _("kept the pace to the end"), [-1] = _("slowed toward the end") })[cmp(e, m)]
    local last = d.day_list and d.day_list[#d.day_list]
    if last and (last.pages or 0) > 0 then
        return T(_("%1, %2, %3, and read %4 on the final day."), s1, s2, s3, amount(d, last.pages))
    end
    return T(_("%1, %2, %3."), s1, s2, s3)
end

local function moments(d, extra)
    -- test 50: kept in the computed cache (the page-turner scan alone is 20 pages at
    -- a time over the whole book); the stamp covers what beside d it reads
    local ce = computedEntry(d)
    local stamp = table.concat({ d.total or 0, d.secs or 0, d.page_now or 0,
        type(d.hl_pages) == "table" and #d.hl_pages or 0,
        extra and type(extra.chapters) == "table" and #extra.chapters or 0,
        extra and extra.words and extra.words.count or 0,
        extra and extra.words and extra.words.latest or "",
        extra and extra.xray and extra.xray.met_people or 0,
        extra and extra.xray and extra.xray.met_places or 0,
        extra and extra.xray and extra.xray.known or 0 }, ":")
    if ce and ce.moments and ce.moments_stamp == stamp
            and ce.moments_chs == (extra and extra.chapters or nil) then
        return ce.moments
    end
    local out = {}
    local ps = d.page_secs
    if type(ps) == "table" and d.total >= 40 then
        -- the page-turner: the quickest 20 pages in a row read here
        local best_a, best_s
        for a = 1, d.total - 19 do
            local s = 0
            for pg = a, a + 19 do
                local v = ps[pg]
                if not v then s = nil break end
                s = s + v
            end
            if s and (not best_s or s < best_s) then best_a, best_s = a, s end
        end
        if best_a then out[#out + 1] = { "turner", _("The page-turner"), T(_("Pages %1–%2 flew by in %3"), best_a, best_a + 19, durS(best_s)) } end
    end
    -- test 43 (TK's audit, Dec 19: '21.1247013 pages in one go', listening counted as pages): only
    -- moments that stand out, from reading; listening gets its own line
    local lg = d.longest_read
    if lg and lg.secs >= 1800 then
        out[#out + 1] = { "sitting", _("Couldn't put it down"), T(_("%1 in one go, %2"), d.unit == "pct" and
            (pct1(lg.pages) .. "%") or T(_("%1 pages"), math.floor((lg.pages or 0) + 0.5)), durS(lg.secs)) .. ", "
            .. O.i18n.date("%A", lg.start) }
    end
    local rec_day, sum_p, n_p = nil, 0, 0
    for _i, dd in ipairs(d.day_list) do
        local rp = (dd.pages or 0) - (dd.lpages or 0)
        if rp > 0 then sum_p, n_p = sum_p + rp, n_p + 1 end
        if rp > 0 and (not rec_day or rp > rec_day.rp) then rec_day = { t = dd.t, rp = rp } end
    end
    if rec_day and n_p > 2 and rec_day.rp >= 1.5 * sum_p / n_p then
        out[#out + 1] = { "record", _("Record day"), T(_("%1 on %2"), amount(d, math.floor(rec_day.rp + 0.5)), O.i18n.date("%A, ", rec_day.t) .. day(rec_day.t)) }
    end
    if d.listen_secs and d.listen_secs >= 600 then
        local a, b
        for _i, se in ipairs(d.sessions or {}) do
            if se.kind == "listen" and se.pos then
                a = math.min(a or 1, se.from_p or se.pos)
                b = math.max(b or 0, se.pos)
            end
        end
        if a and b then
            out[#out + 1] = { "listen", _("Listened"), T(_("Listened %1–%2 in %3"), math.floor(a * 100 + 0.5) .. "%",
                math.floor(b * 100 + 0.5) .. "%", durS(d.listen_secs)) }
        end
    end
    for _i, dd in ipairs(d.day_list) do
        -- test 43: reading only (a listening day isn't when the book clicked on the page)
        if dd.secs - (dd.lsecs or 0) >= 1800 then out[#out + 1] = { "clicked", _("When it clicked"), T(_("%1: your first half hour with it"), day(dd.t)) } break end
    end
    if d.brk then
        out[#out + 1] = { "comeback", _("The comeback"), T(_("Back after %1 away, at %2"), d.brk.secs >= 2 * 86400 and T(_("%1 days"), math.floor(d.brk.secs / 86400 + 0.5)) or durS(d.brk.secs), math.floor(d.brk.pos * 100 + 0.5) .. "%") }
    end
    if d.hard then
        local nb = #d.trail.b
        local a = d.trail.lo + (d.trail.hi - d.trail.lo) * (d.hard - 1) / nb
        out[#out + 1] = { "slog", _("The slog"), T(d.unit == "pct" and _("Around %1: %2 min per 1%, your slowest") or _("Around %1: %2 min a page, your slowest"),
            math.floor(a * 100 + 0.5) .. "%", mpp(d.trail.b[d.hard])) }
    end
    if extra and extra.words then
        out[#out + 1] = { "words", _("Words you looked up"), T(_("%1 in this book, latest: %2"), extra.words.count, extra.words.latest) }
    end
    if extra and extra.chapters and type(d.hl_pages) == "table" and #d.hl_pages > 0 then
        local per, top = {}, nil
        for _i, pg in ipairs(d.hl_pages) do
            for i, c in ipairs(extra.chapters) do
                if pg >= c.a and pg <= c.b then per[i] = (per[i] or 0) + 1 break end
            end
        end
        for i, c in pairs(per) do if not top or c > per[top] then top = i end end
        if top and per[top] >= 2 then
            out[#out + 1] = { "hotspot", _("Highlight hotspot"), T(_("%1: %2 of your %3 highlights"), extra.chapters[top].title, per[top], #d.hl_pages) }
        end
    end
    -- 2.1.23 (TK): the story (X-Ray) and rewards (ReadMastery), when there are any
    if O.XRay and d.unit ~= "pct" then
        local ok, more = pcall(O.XRay.moments, d, extra)
        if ok and type(more) == "table" then
            -- on the tile, one of each mixed in after the first two of yours
            -- test 43 (TK's audit): not on the tile (they say little about your reading); the
            -- Moments card still lists them
            out.more = more
        elseif not ok then
            O.logger.warn(O.TAG, "Reading Stats x-ray / rewards:", tostring(more))
        end
    end
    if ce then ce.moments, ce.moments_stamp, ce.moments_chs = out, stamp, extra and extra.chapters or nil end
    return out
end

local function habits(d)
    local h = {}
    local dips, mids, dives = 0, 0, 0
    for _i, s in ipairs(d.sessions) do
        if s.secs < 600 then dips = dips + 1 elseif s.secs < 1800 then mids = mids + 1 else dives = dives + 1 end
    end
    h.dips, h.mids, h.dives = dips, mids, dives
    local parts = { { "morning", 5, 11 }, { "afternoon", 12, 16 }, { "evening", 17, 20 }, { "night", 21, 28 } }
    for _i, pt in ipairs(parts) do
        local s, pgs = 0, 0
        for _j, se in ipairs(d.sessions) do
            local hh = tonumber(os.date("%H", se.start))
            if hh < 5 then hh = hh + 24 end
            if hh >= pt[2] and hh <= pt[3] then s, pgs = s + se.secs, pgs + se.pages end
        end
        if s >= 600 then
            local v = pgs * 3600 / s
            if not h.best or v > h.best[2] then h.best = { pt[1], v } end
            if not h.worst or v < h.worst[2] then h.worst = { pt[1], v } end
        end
    end
    local we, wd = 0, 0
    for _i, dd in ipairs(d.day_list) do
        local w = tonumber(os.date("%w", dd.t))
        if w == 0 or w == 6 then we = we + dd.secs else wd = wd + dd.secs end
    end
    h.weekend, h.weekday = we, wd
    local late = 0
    for _i, s in ipairs(d.sessions) do
        local hh = tonumber(os.date("%H", s.start))
        if hh >= 23 or hh < 4 then late = late + 1 end
    end
    h.late = late
    -- 2.2.18 (TK, m88 / m89a): the 3 hours you read most (by time), the weekday, the usual sitting
    local hrs = d.hours or {}
    local bh, bs = nil, 0
    for h0 = 0, 23 do
        local sx = (hrs[h0 + 1] or 0) + (hrs[(h0 + 1) % 24 + 1] or 0) + (hrs[(h0 + 2) % 24 + 1] or 0)
        if sx > bs then bh, bs = h0, sx end
    end
    if bh and bs >= 600 then h.most = bh end
    local wds = { 0, 0, 0, 0, 0, 0, 0 }
    for _i, dd in ipairs(d.day_list) do
        local w = tonumber(os.date("%w", dd.t)) + 1
        wds[w] = wds[w] + dd.secs
    end
    local bw = 1
    for w = 2, 7 do if wds[w] > wds[bw] then bw = w end end
    if wds[bw] > 0 and #d.day_list >= 3 then h.wd, h.wds = bw, wds end
    local lens = {}
    for _i, se in ipairs(d.sessions) do if se.secs >= 60 then lens[#lens + 1] = se.secs end end
    table.sort(lens)
    if #lens > 0 then h.sit = lens[math.floor((#lens + 1) / 2)] end
    return h
end
-- 2.2.18: "1–4 PM" (or "13–16h")
local function hourRange(h0)
    local h1 = (h0 + 3) % 24
    if O.i18n.clock24() then return T(_("%1–%2h"), h0, h1) end
    local function h12(hh) hh = hh % 12 return hh == 0 and 12 or hh end
    if (h0 < 12) == (h1 < 12) and h1 > h0 then
        return T(h0 < 12 and _("%1–%2 AM") or _("%1–%2 PM"), h12(h0), h12(h1))
    end
    return hour12(h0) .. "–" .. hour12(h1)
end
local WD_PLURAL = { _("Sundays"), _("Mondays"), _("Tuesdays"), _("Wednesdays"), _("Thursdays"), _("Fridays"), _("Saturdays") }

-- this week (Mon-Sun) and the same days last week, in the book's unit. 2.2.18 (TK's audit:
-- "0 pages ▼100%" on every finished book): a book finished before this week shows the week
-- it was finished, against the week before (7th value: true)
local function weekNumbers(d)
    local today = midnight(d.now)
    local wd = (tonumber(os.date("%w", today)) + 6) % 7
    local mon = today - wd * 86400
    local fin_week = false
    if d.finished and d.finish_t and midnight(d.finish_t) < mon then
        local ft = midnight(d.finish_t)
        mon = ft - ((tonumber(os.date("%w", ft)) + 6) % 7) * 86400
        fin_week = true
    end
    local this, last, ts, ls = {}, {}, 0, 0
    local lsecs = 0
    this.listen = {}
    for i = 0, 6 do
        local a = d.days[dayKey(mon + i * 86400 + 3600)]
        local b = d.days[dayKey(mon - (7 - i) * 86400 + 3600)]
        -- test 43 (TK's audit: '110 pages' counted listening): pages read; listening apart
        this[i + 1] = a and math.max(0, a.pages - (a.lpages or 0)) or 0
        last[i + 1] = b and math.max(0, b.pages - (b.lpages or 0)) or 0
        this.listen[i + 1] = a and a.lpages or 0
        lsecs = lsecs + (a and a.lsecs or 0)
        ts, ls = ts + this[i + 1], ls + last[i + 1]
    end
    return this, last, ts, ls, mon, today, fin_week, lsecs
end

-- 2.2.18 (TK's audit: ▲419%): the change on the week before; past 200% as "5×"
local function chgWords(ts, ls)
    if not ls or ls <= 0 then return nil, nil end
    local chg = math.floor((ts - ls) / ls * 100 + 0.5)
    if chg > 200 then return chg, "▲ " .. math.floor(ts / ls + 0.5) .. "×" end
    return chg, (chg >= 0 and "▲ " or "▼ ") .. math.abs(chg) .. "%"
end
Stats.chgWords = chgWords

-- ---- Small charts shared by tiles and cards ------------------------------------------------

-- the month: a cell a day, the amount read in it, greener (darker) for more
local function drawMonth(bb, x, y, w, h, d, P, big, at, hits)
    local mt = os.date("*t", at or (d.finished and d.finish_t or d.now))
    local first = os.time{ year = mt.year, month = mt.month, day = 1, hour = 12 }
    local ndays = os.date("*t", os.time{ year = mt.year, month = mt.month + 1, day = 0, hour = 12 }).day
    local lead = (tonumber(os.date("%w", first)) + 6) % 7
    local rows = math.ceil((lead + ndays) / 7)
    local head = 0
    if big then
        local wk = { _("Mon"), _("Tue"), _("Wed"), _("Thu"), _("Fri"), _("Sat"), _("Sun") }
        local mg0 = px(4)
        local cw0 = math.floor((w - 6 * mg0) / 7)
        for i = 1, 7 do
            local l = text(wk[i], 11, true, SUB)
            l:paintTo(bb, x + (i - 1) * (cw0 + mg0) + math.floor((cw0 - l:getSize().w) / 2), y)
            head = l:getSize().h + px(4)
        end
    end
    local mg = big and px(4) or px(3)
    local cw = math.floor((w - 6 * mg) / 7)
    local ch = math.floor((h - head - (rows - 1) * mg) / rows)
    local max_p = 0
    for k = 1, ndays do
        local dd = d.days[dayKey(os.time{ year = mt.year, month = mt.month, day = k, hour = 12 })]
        if dd and dd.pages > max_p then max_p = dd.pages end
    end
    local best_k = max_p > 0 and max_p or nil
    max_p = math.max(max_p, 0.001)
    local today_key = dayKey(d.now)
    local fin_key = (not d.finished and d.finish_t) and dayKey(d.finish_t + 3600) or nil
    for k = 1, ndays do
        local slot = lead + k - 1
        local cx = x + (slot % 7) * (cw + mg)
        local cy = y + head + math.floor(slot / 7) * (ch + mg)
        local key = dayKey(os.time{ year = mt.year, month = mt.month, day = k, hour = 12 })
        local dd = d.days[key]
        if hits then hits[#hits + 1] = { x = cx, y = cy, w = cw, h = ch, t = os.time{ year = mt.year,
            month = mt.month, day = k, hour = 12 } } end
        if dd and dd.pages > 0 then
            local a = 0.3 + 0.7 * dd.pages / max_p
            local col
            if P.colour then
                col = P.night and rgb(math.floor(60 * a), math.floor(185 * a), math.floor(110 * a), true)
                    or rgb(math.floor(255 - 195 * a), math.floor(255 - 70 * a), math.floor(255 - 145 * a), false)
            else
                col = grey(({ C(0xAA), C(0x77), C(0x44), C(0x00) })[math.max(1, math.min(4, math.ceil(dd.pages / max_p * 4)))])
            end
            roundFill(bb, cx, cy, cw, ch, px(5), col)
            local dark = not P.colour and dd.pages / max_p > 0.5
            if big then text(tostring(k), 9, true, dark and PAPER or INK):paintTo(bb, cx + px(4), cy + px(2)) end
            local nt = text(d.unit == "pct" and (pct1(dd.pages) .. "%")
                or (d.unit == "min" and (dd.pages >= 60 and T(_("%1h %2m"), math.floor(dd.pages / 60), math.floor(dd.pages % 60 + 0.5))
                    or (math.floor(dd.pages + 0.5) .. "m")))
                or tostring(dd.pages), big and 14 or 11, true, dark and PAPER or INK)
            nt:paintTo(bb, cx + math.floor((cw - nt:getSize().w) / 2), cy + ch - nt:getSize().h - (big and px(2) or math.floor((ch - nt:getSize().h) / 2)))
        else
            roundFill(bb, cx, cy, cw, ch, px(5), P.cell)
            local nt = text(tostring(k), 9, false, SUB)
            nt:paintTo(bb, cx + (big and px(4) or math.floor((cw - nt:getSize().w) / 2)), cy + (big and px(2) or math.floor((ch - nt:getSize().h) / 2)))
        end
        if key == today_key then bb:paintBorder(cx, cy, cw, ch, px(2), INK, px(5)) end
        -- 2.1.26 (TK): a star on the month's best day, like the ring
        if big and best_k and dd and dd.pages == best_k then
            local st = text("★", 14, true, (P.colour or dd.pages / max_p <= 0.5) and INK or PAPER)
            st:paintTo(bb, cx + cw - st:getSize().w - px(4), cy + px(1))
        end
        if key == fin_key then
            bb:paintRect(cx + cw - px(14), cy + px(4), px(2), ch - px(8), INK)
            for i = 0, px(7) do fill(bb, cx + cw - px(12), cy + px(4) + i, px(7) - i, 1, P.red) end
        end
    end
end

-- this week's bars (green: beat the same day last week) and last week's red ticks
local function drawWeek(bb, x, y, w, h, d, P, labels)
    local this, last = weekNumbers(d)
    local vmax = 0.001
    for i = 1, 7 do vmax = math.max(vmax, this[i] + (this.listen and this.listen[i] or 0), last[i]) end
    local lab_h = 0
    local wk = { _("Mon"), _("Tue"), _("Wed"), _("Thu"), _("Fri"), _("Sat"), _("Sun") }
    if labels then lab_h = text("M", 10, false, SUB):getSize().h + px(2) end
    local gh = h - lab_h
    local slot = w / 7
    local bw = math.floor(slot * 0.55)
    for i = 1, 7 do
        local bx = x + math.floor((i - 1) * slot + (slot - bw) / 2)
        local bh = math.floor(this[i] / vmax * (gh - px(16)))
        -- test 42/43: the listened part on top of the read bar, striped (pink)
        local lp = this.listen and this.listen[i] or 0
        if lp > 0 then
            local lh = math.max(px(3), math.floor(lp / vmax * (gh - px(16))))
            local ly = y + gh - bh - lh
            fill(bb, bx, ly, bw, lh, P.tile or grey(PAPER))
            hatch(bb, bx, ly, bw, lh, listenColour(P))
            bb:paintBorder(bx, ly, bw, lh, 1, listenColour(P).v)
        end
        if bh > 0 then
            roundFill(bb, bx, y + gh - bh, bw, bh, px(3), this[i] >= last[i] and P.green or P.blue)
            if labels then
                local n1 = text(d.unit == "pct" and pct1(this[i]) or tostring(this[i]), 10, true, INK)
                n1:paintTo(bb, bx + math.floor((bw - n1:getSize().w) / 2), y + gh - bh - n1:getSize().h)
            end
        end
        if last[i] > 0 then fill(bb, bx - px(2), y + gh - math.floor(last[i] / vmax * (gh - px(16))), bw + px(4), px(3), P.red) end
        if labels then
            local l = text(wk[i], 10, false, SUB)
            l:paintTo(bb, bx + math.floor((bw - l:getSize().w) / 2), y + gh + px(2))
        end
    end
    bb:paintRect(x, y + gh, w, 1, MID)
end

-- ---- Read Print (2.2.18, TK m83 / m84a) ---------------------------------------------------
-- A read as a strip across the book, x0..x1 (the whole book): on this Kobo a hairline a page
-- (or a few, when they're thinner than 2 px), as tall as the time on it, in the colour of
-- the time of day it was read most (morning, afternoon, evening, night); BookOrbit's side a
-- rounded block a sitting (it has no pages). Pages not read: only the dotted line. A notch
-- under it where you were away a week or more. rd: an earlier read (its 100 stretches).
local function todColour(P, k)
    if not P.colour then return P.ink end
    return ({ P.gold, P.green, P.blue, P.purple })[k] or P.green
end
-- test 53 (TK): the chapter blocks keep their time-of-day colours and key, but the
-- colour of a block is its time-of-day mix (read and listened pages together, the
-- hatch still marks the listened part), blended smoothly into its neighbours --
-- no hard segment jumps inside a block or from one block to the next, and not a
-- rainbow by position. The key dots stay the four pure times of day.
local TOD_RGB = { { 240, 170, 30 }, { 60, 185, 110 }, { 80, 150, 230 }, { 165, 95, 225 } }
local function todMix(P, cnt)
    if not P.colour or type(cnt) ~= "table" then return nil end
    local base = TOD_RGB
    if O.Theme and not O.Theme.isDefault() then
        local c = O.Theme.colours()
        base = { c.gold, c.green, c.blue, TOD_RGB[4] }
    end
    local r, g, b, n = 0, 0, 0, 0
    for k = 1, 4 do
        local w = (tonumber(cnt[k]) or 0) + (tonumber(cnt[4 + k]) or 0)
        if w > 0 and type(base[k]) == "table" then
            r, g, b, n = r + base[k][1] * w, g + base[k][2] * w, b + base[k][3] * w, n + w
        end
    end
    if n <= 0 then return nil end
    return { r / n, g / n, b / n }
end
local function todBlend(P, a, b, t)
    return rgb(math.floor(a[1] + (b[1] - a[1]) * t + 0.5),
        math.floor(a[2] + (b[2] - a[2]) * t + 0.5),
        math.floor(a[3] + (b[3] - a[3]) * t + 0.5), P.night)
end
local function drawPrint(bb, x0, x1, ymid, hh, d, P, rd)
    local w = x1 - x0
    if w <= px(20) then return end
    for xx = x0, x1, px(6) do fill(bb, xx, ymid, px(2), px(2), P.track) end
    if d.unit == "pct" and not rd then
        local top = 1
        for _i, se in ipairs(d.sessions or {}) do top = math.max(top, se.secs or 0) end
        for _i, se in ipairs(d.sessions or {}) do
            local b = math.max(0, math.min(1, se.pos or 0))
            local a = math.max(0, b - (se.pages or 0) / 100)
            local sx, ex = x0 + math.floor(w * a), x0 + math.floor(w * b)
            if ex - sx >= px(3) then
                local hgt = math.max(px(6), math.floor(hh * math.sqrt((se.secs or 0) / top)))
                local h0 = tonumber(os.date("%H", se.start)) or 12
                local pt = (h0 >= 5 and h0 <= 11) and 1 or (h0 >= 12 and h0 <= 16) and 2 or (h0 >= 17 and h0 <= 20) and 3 or 4
                roundFill(bb, sx + px(1), ymid - math.floor(hgt / 2), ex - sx - px(2), hgt, px(4), todColour(P, pt))
            end
        end
        return
    end
    local np = rd and (rd.nb or 100) or (d.total or 0)
    if np <= 0 then return end
    local secs = rd and rd.bk or d.page_secs or {}
    local tods = rd and rd.bt or d.page_tod or {}
    -- pages a line: one, or a few when a page would be under 2 px
    local per = math.max(1, math.ceil(px(2) * np / w))
    local vals, cap = {}, {}
    for i = 1, np, per do
        local v, t, tv = 0, nil, 0
        for j = i, math.min(np, i + per - 1) do
            local sj = tonumber(secs[j]) or 0
            v = v + sj
            if sj > tv then tv, t = sj, tods[j] end
        end
        if v > 0 then vals[#vals + 1] = { i, v / per, t } cap[#cap + 1] = v / per end
    end
    if #cap == 0 then return end
    table.sort(cap)
    local top = math.max(1, cap[math.max(1, math.floor(#cap * 0.95))])
    local lw = math.max(1, math.floor(w * per / np * 0.7))
    for _i, v in ipairs(vals) do
        local hgt = math.max(px(3), math.floor(hh * math.min(1, v[2] / top) ^ 0.7))
        fill(bb, x0 + math.floor(w * (v[1] - 1) / np), ymid - math.floor(hgt / 2), lw, hgt, todColour(P, v[3]))
    end
    -- away a week or more: a notch under the strip where you picked it up again
    if not rd then
        local days = d.day_list or {}
        for i = 2, #days do
            if days[i].t - days[i - 1].t >= 7 * 86400 then
                local nx = x0 + math.floor(w * math.max(0, math.min(1, days[i - 1].reached or 0)))
                local ny = ymid + math.floor(hh / 2) + px(3)
                for r = 0, px(5) do fill(bb, nx - r, ny + r, 2 * r + 1, 1, P.mid) end
            end
        end
    end
end
Stats.drawPrint = drawPrint

-- ---- The dashboard --------------------------------------------------------------------------

-- the tiles, filling iw x room; returns the widget and the list of { canvas, card }
-- 2.2.9 (TK, mockup m23): the stats page's own rows can be moved and switched off in Edit
-- Cards (Book Stats). The book's line stays first. cfg.stats_rows = { order = {...}, off = {...} }.
local STAT_ROWS = {
    { id = "hero", name = _("The book and where you are"), help = _("title, progress line, finish date"), k = "gold", locked = true },
    -- 2.2.18 (TK, m83c): on a re-read, this read against the one before, day by day
    { id = "compare", name = _("This Read vs Your Last"), help = _("re-reads: both reads, day by day"), k = "green" },
    { id = "nums", name = _("Time · Days · Pace · Left"), help = _("four small tiles"), k = "blue" },
    { id = "month", name = _("Day by Day · This Week"), help = _("the month ring and this week's bars"), k = "green" },
    { id = "mid", name = _("Moments · Chapters"), help = _("what stood out, chapter by chapter"), k = "red" },
    { id = "small", name = _("Return Patterns · X-Ray · Habits"), help = _("three small tiles"), k = "purple" },
}
function Stats.rowList()
    local sv = type(O.cfg.stats_rows) == "table" and O.cfg.stats_rows or {}
    local order = type(sv.order) == "table" and sv.order or {}
    local off = type(sv.off) == "table" and sv.off or {}
    local by, out, seen = {}, {}, {}
    for i = 1, #STAT_ROWS do by[STAT_ROWS[i].id] = STAT_ROWS[i] end
    local function add(r)
        if seen[r.id] then return end
        seen[r.id] = true
        out[#out + 1] = { id = r.id, name = r.name, help = r.help, k = r.k, locked = r.locked, on = r.locked or not off[r.id] }
    end
    add(STAT_ROWS[1])
    for i = 1, #order do if by[order[i]] then add(by[order[i]]) end end
    for i = 1, #STAT_ROWS do add(STAT_ROWS[i]) end
    return out
end
local function saveRows(list)
    local order, off = {}, {}
    for i = 1, #list do
        order[#order + 1] = list[i].id
        if not list[i].on then off[list[i].id] = true end
    end
    O.cfg.stats_rows = { order = order, off = off }
    pcall(O.saveConfig)
end
function Stats.rowMove(id, by)
    local list = Stats.rowList()
    local i
    for k = 1, #list do if list[k].id == id then i = k end end
    if not i or list[i].locked then return false end
    local j = i
    repeat j = j + by until j < 1 or j > #list or list[j].on
    if j < 2 or j > #list then return false end
    list[i], list[j] = list[j], list[i]
    saveRows(list)
    return true
end
function Stats.rowSet(id, on)
    local list = Stats.rowList()
    for k = 1, #list do if list[k].id == id and not list[k].locked then list[k].on = on and true or false end end
    saveRows(list)
end

-- test 50: what the hero's chapter blocks are filled from -- per chapter, how many of
-- its pages were read in each time of day (1-4) and listened to in each (5-8), and
-- the read/listened seconds by time of day for the line in words. Worked out once
-- per book and data version and kept in the computed cache: the tile's draw runs on
-- every repaint, and this used to rescan every page and sitting each time. Only the
-- counts are kept, never the per-page map they were counted from.
local function heroCounts(d, hchs)
    local sess = d.sessions or {}
    local stamp = table.concat({ d.total or 0, d.secs or 0, #sess,
        sess[#sess] and sess[#sess].stop or 0 }, ":")
    local ce = computedEntry(d)
    if ce and ce.hero and ce.hero_chs == hchs and ce.hero_stamp == stamp then return ce.hero end
    local secs, tods = d.page_secs or {}, d.page_tod or {}
    local ltod, lsec, rsec = {}, { 0, 0, 0, 0 }, { 0, 0, 0, 0 }
    local function todOf(t0)
        local h0 = tonumber(os.date("%H", t0 or 0)) or 12
        return (h0 >= 5 and h0 <= 11) and 1 or (h0 >= 12 and h0 <= 16) and 2 or (h0 >= 17 and h0 <= 20) and 3 or 4
    end
    for _i, se in ipairs(sess) do
        if se.kind == "listen" and se.pos then
            local k = todOf(se.start)
            lsec[k] = lsec[k] + (se.secs or 0)
            local p0 = math.max(1, math.floor(math.max(0, se.from_p or se.pos) * d.total + 0.5))
            local p1 = math.min(d.total, math.floor(math.min(1, se.pos) * d.total + 0.5))
            for pg = p0, p1 do ltod[pg] = k end
        end
    end
    for pg, sv in pairs(secs) do
        local k = tonumber(tods[pg])
        if k and k >= 1 and k <= 4 then rsec[k] = rsec[k] + (tonumber(sv) or 0) end
    end
    local list, cnt, npg = {}, {}, 0
    for i, c in ipairs(hchs) do
        if not c.part then
            list[#list + 1] = i
            npg = npg + math.max(1, (c.b or c.a) - c.a + 1)
            local a, b = c.a, math.max(c.a, c.b or c.a)
            local n = { 0, 0, 0, 0, 0, 0, 0, 0 }
            for pg = a, b do
                if (tonumber(secs[pg]) or 0) > 0 then
                    local k = tonumber(tods[pg]) or 2
                    n[k] = n[k] + 1
                elseif ltod[pg] then
                    n[4 + ltod[pg]] = n[4 + ltod[pg]] + 1
                end
            end
            cnt[i] = n
        end
    end
    local hero = { list = list, cnt = cnt, npg = npg, rsec = rsec, lsec = lsec }
    if ce then ce.hero, ce.hero_chs, ce.hero_stamp = hero, hchs, stamp end
    return hero
end

local function dashboard(d, rec, iw, room, P, extra)
    local g = px(8)
    local tp = px(12)
    local R = px(16)
    local taps = {}
    -- 2.2.18 (m85): each tile's icon (Look › Tile Icons), by what it opens
    local CARD_IC = { book = "clock", days = "calcheck", pace = "speed", month = d.finished and "range" or "today",
        week = "chart", reads = "history", moments = "star", chapters = "book", back = "history", returns = "history",
        xray = "xray", habits = "sun", compare = "run" }
    local function tile(w, h, title, accent, card, draw, bg, ic)
        local l = title and text(title, 10, true, SUB) or nil
        local icw = l and icon(ic or (type(card) == "string" and CARD_IC[card]) or nil, 14, accent or P.blue)
        local c = canvas(w, h, function(bb, x, y)
            roundFill(bb, x, y, w, h, R, bg or P.tile)
            local top = y + tp
            if l then
                if icw then icw:paintTo(bb, x + tp, top + math.floor((l:getSize().h - icw:getSize().h) / 2) - px(1))
                else roundFill(bb, x + tp, top + px(3), px(14), px(6), px(3), accent or P.blue) end
                l:paintTo(bb, x + tp + px(20), top - px(1))
                top = top + l:getSize().h + px(4)
            end
            draw(bb, x + tp, top, w - 2 * tp, y + h - tp - top)
        end)
        if card then taps[#taps + 1] = { c, card } end
        return c
    end
    local VG, VS, HG, HS = W("verticalgroup"), W("verticalspan"), W("horizontalgroup"), W("horizontalspan")
    local function row(list, h, count)
        -- tiles side by side: list of { weight, builder(w, h) } (count slots, some may be
        -- missing); missing ones leave their room to the rest
        local present = {}
        for i = 1, count or #list do if list[i] then present[#present + 1] = list[i] end end
        local wsum = 0
        for _i, it in ipairs(present) do wsum = wsum + it[1] end
        local hg = HG:new{ align = "top" }
        local left = iw - (#present - 1) * g
        local used = 0
        for i, it in ipairs(present) do
            local w = i == #present and (left - used) or math.floor(left * it[1] / wsum)
            used = used + w
            if i > 1 then hg[#hg + 1] = HS:new{ width = g } end
            hg[#hg + 1] = it[2](w, h)
        end
        return hg
    end

    -- the sizes (test 53, TK: back to the test 49 rule): fixed hero height, chips
    -- add their row, and when the screen is short every row shrinks together by
    -- one factor, hero included. The test 50 computed hero floor (and test 52's
    -- extra px(12)) made the hero pill too big and squeezed the rest; a cut
    -- DONE AROUND is fixed in the right column below, never by growing the hero.
    -- test 43: hero +30 for the chapter ticks and the key under the Read Print
    local H = { hero = px(162), nums = px(74), month = px(196), mid = px(146), small = px(92) }
    -- test 45 (m127): the chapter blocks' hero: the big number, the blocks, their numbers, a line
    -- in words and the key
    local hc = extra and extra.chapters
    local hc_n = 0
    if type(hc) == "table" then for _i, c in ipairs(hc) do if not c.part then hc_n = hc_n + 1 end end end
    local blocks_on = type(hc) == "table" and hc_n >= 2 and d.unit ~= "pct" and (d.total or 0) > 0
    if blocks_on then H.hero = px(158) end
    -- 2.2.18 (m83c): the re-read chart, only when this is a re-read (Kobo's side: BookOrbit has no reads)
    local re_read = d.unit ~= "pct" and d.reads and #d.reads > 1 and d.reads[#d.reads].prog and d.reads[#d.reads - 1].prog
    H.compare = re_read and px(250) or 0
    -- 2.1.14: the chips under the title (highlights, bookmarks, X-Ray, Glimpse), each opening its window
    local chips = {}
    local CHIP_RGB = { highlights = { 255, 180, 0 }, bookmarks = { 45, 135, 255 }, xray = { 165, 95, 245 }, glimpse = { 0, 195, 205 } }
    for _i, e in ipairs(d.extras or {}) do
        local c = CHIP_RGB[e.id] or CHIP_RGB.bookmarks
        if O.Theme and not O.Theme.isDefault() then
            c = O.Theme.rgb(({ highlights = "gold", bookmarks = "blue", xray = "purple", glimpse = "teal" })[e.id] or "blue")
        end
        chips[#chips + 1] = { id = e.id, t = text(e.label, 11, true, INK),
            k = P.colour and rgb(c[1], c[2], c[3], P.night) or grey(INK) }
    end
    local chip_h = #chips > 0 and (chips[1].t:getSize().h + px(10)) or 0
    if #chips > 0 then H.hero = H.hero + chip_h + px(6) end
    -- 2.2.11 (row 87): the small tiles and the hero as tall as their words need (this device's
    -- fonts can run taller: the small line fell out of TIME / DAYS / PACE / LEFT on a Palma)
    local lab_h = text("X", 10, true, SUB):getSize().h + px(4)
    local need = {
        -- (TIME's read / listened bar adds a little)
        -- test 43 (TK's audit: '1h 22m read · 1h 53…' cut): room for two small lines
        nums = 2 * tp + lab_h + text("0", 22, true, INK):getSize().h + 2 * text("x", 10, false, SUB):getSize().h,
        small = 2 * tp + lab_h + text("X", 13, true, INK):getSize().h + 2 * text("x", 10, false, SUB):getSize().h + px(4),
    }
    if d.listen_secs then need.nums = need.nums + px(9) end
    for k, v in pairs(need) do if H[k] < v then H[k] = v end end
    -- 2.2.9: only the rows that are on count (and they come in their own order, below)
    local rows_cfg = Stats.rowList()
    if not re_read then for i = 1, #rows_cfg do if rows_cfg[i].id == "compare" then rows_cfg[i].on = false end end end
    local function total()
        local tot, cnt = 0, 0
        for i = 1, #rows_cfg do if rows_cfg[i].on then tot = tot + H[rows_cfg[i].id] cnt = cnt + 1 end end
        return tot + math.max(0, cnt - 1) * g
    end
    if total() > room then
        -- test 49: all rows shrink together by one factor, hero included
        local non = 0
        for i = 1, #rows_cfg do if rows_cfg[i].on then non = non + 1 end end
        local gaps = math.max(0, non - 1) * g
        local body, room_body = total() - gaps, room - gaps
        if body > 0 and room_body < body then
            local k = math.max(0, room_body) / body
            for key, v in pairs(H) do H[key] = math.floor(v * k) end
        end
        -- 2.2.11: never below what the words need; the month ring gives up the room
        for key, v in pairs(need) do
            if H[key] < v then H.month = math.max(px(120), H.month - (v - H[key])) H[key] = v end
        end
    end
    local built = {}

    local col = VG:new{ align = "left" }
    local function gap() col[#col + 1] = VS:new{ width = g } end

    -- the hero: the book, and the journey with the critter
    local who = rec.author
    if (type(who) ~= "string" or who == "") and type(rec.authors) == "table" then who = rec.authors[1] end
    if type(who) ~= "string" or who == "" then who = d.fact_author end -- 2.2.18: the statistics' own
    local rd = d.reads and d.reads[#d.reads]
    local st = rd and rd.start or d.first
    local bits = {}
    if type(who) == "string" and who ~= "" then bits[#bits + 1] = who end
    if d.finished then bits[#bits + 1] = T(_("finished %1, %2 days"), day(d.finish_t), d.took_days)
    else bits[#bits + 1] = T(_("started %1, day %2"), day(st), daysBetween(midnight(st), midnight(d.now)) + 1) end
    if d.reads and #d.reads > 1 then bits[#bits + 1] = T(_("read #%1"), #d.reads) end
    -- 2.2.18 (TK, m85a / m89a): the book's cover at the left of the top card
    local cov_h = H.hero - 2 * tp
    local cov_w = math.floor(cov_h * 2 / 3)
    local cover
    -- the last one drawn is let go first (the page draws again on every swipe and tap)
    if Stats._hero_cover then pcall(Stats._hero_cover.free, Stats._hero_cover) Stats._hero_cover = nil end
    if O.BookPage and O.BookPage.coverWidget and cov_w >= px(40) then
        local okC, cw0 = pcall(O.BookPage.coverWidget, rec, cov_w, cov_h, false, true)
        if okC and cw0 then cover = cw0 Stats._hero_cover = cw0 else cov_w = 0 end
    else cov_w = 0 end
    local cov_off = cover and (cov_w + px(14)) or 0
    local ttl = text(tostring(rec.display_title or rec.title or d.fact_title or ""), 20, true, INK, iw - 2 * tp - cov_off)
    local sub = text(table.concat(bits, "   ·   "), 12, false, SUB, iw - 2 * tp - cov_off)
    local pct_t = text(math.floor(d.pct * 100 + 0.5) .. "%", 13, true, INK)
    local range_t = (d.finish_lo and d.finish_hi) and text(dayShort(d.finish_lo) .. " – " .. dayShort(d.finish_hi), 10, false, SUB) or nil
    local hero_blocks = {} -- test 45: where the chapter blocks were drawn (a tap opens Chapters)
    col[#col + 1] = tile(iw, H.hero, nil, nil, "book", function(bb, x, y, w, h)
        if cover then
            local okP = pcall(cover.paintTo, cover, bb, x, y + math.floor((h - cover:getSize().h) / 2))
            if not okP then cov_off = 0 end
            x, w = x + cov_off, w - cov_off
        end
        ttl:paintTo(bb, x, y - px(2))
        sub:paintTo(bb, x, y + ttl:getSize().h - px(2))
        local cx, cy = x, y + ttl:getSize().h + sub:getSize().h + px(4)
        local rb = O.Sheet and O.Sheet.rainbow and O.Sheet.rainbow(P) or false
        -- 2.1.36: Pill Colours off: plain edges
        if rb and O.Sheet.pillsColoured and not O.Sheet.pillsColoured(P) then rb = false end
        for _i, c in ipairs(chips) do
            local cw = c.t:getSize().w + px(30)
            if cx + cw > x + w then c.dimen = nil break end
            -- 2.1.19: the colour itself (c.k is { v = colour }); handing KOReader the table crashed it
            -- 2.1.24 (TK): the colour edge only with Popup Style Rainbow, else black (white at night)
            local solid = rb and O.Sheet.solid and O.Sheet.solid(P) or nil -- 2.1.34: Solid's colour
            bb:paintBorder(cx, cy, cw, chip_h, px(2), rb and (solid or c.k).v or INK, math.floor(chip_h / 2))
            disc(bb, cx + px(11), cy + math.floor(chip_h / 2), px(4), c.k)
            c.t:paintTo(bb, cx + px(20), cy + math.floor((chip_h - c.t:getSize().h) / 2))
            c.dimen = Geom:new{ x = cx, y = cy, w = cw, h = chip_h }
            cx = cx + cw + px(8)
        end
        -- test 43 (TK, m116 / m120): the Read Print with chapter ticks, your place as a gold line with
        -- its page and chapter, the listened parts striped under it, a key under that, and "done
        -- around" as its own block on the right (the flag and the critter are gone: nothing overlaps)
        local okH, errH = pcall(function()
            -- test 45 (TK, m124c-e / m125 / m127 approved Dec 19): chapter blocks. One block per
            -- chapter, as wide as the chapter, filled as far as you've got; the reading in it in
            -- its times of day (morning, afternoon, evening, night, in that order), listening in
            -- the time you listened with a music note on it; your chapter outlined; one line in
            -- words under it. A book without chapters keeps the Read Print below.
            local hchs = extra and extra.chapters
            local hcs = hchs and d.unit ~= "pct" and (d.total or 0) > 0 and chapterState(hchs, d)
            if hcs and hcs.n and hcs.n >= 2 then
                local bl = d.finished and text(_("FINISHED"), 9, true, SUB) or (d.finish_t and text(_("DONE AROUND"), 9, true, SUB)) or nil
                local bd = (d.finished or d.finish_t) and text(dayShort(d.finish_t), 18, true, INK) or nil
                -- test 47 (TK, m134 approved): the key goes in the right column above "done
                -- around", one per line, so the blocks have the whole width
                local TODN = { _("morning"), _("afternoon"), _("evening"), _("night") }
                local keys = {}
                for k = 1, 4 do keys[#keys + 1] = { t = text(TODN[k], 9, false, SUB), k = todColour(P, k) } end
                if d.listen_secs then keys[#keys + 1] = { t = text("♪ " .. _("listened"), 9, false, SUB), listen = true } end
                local key_w = 0
                for _i, kk in ipairs(keys) do key_w = math.max(key_w, kk.t:getSize().w + px(14)) end
                local bw_ = math.max(bl and bl:getSize().w or 0, bd and bd:getSize().w or 0, range_t and range_t:getSize().w or 0, key_w)
                -- test 50: the right column is inset from the tile's right edge, and the
                -- blocks keep clear of the whole column, inset included
                local rin = px(6)
                local rx = x + w - rin
                local x0 = x
                local x1 = x + w - (bw_ > 0 and (bw_ + px(18) + rin) or 0)
                local top0 = cy + (#chips > 0 and (chip_h + px(6)) or 0)
                -- the big number and where you are
                local big = text(math.floor(d.pct * 100 + 0.5) .. "%", 20, true, INK)
                local where = {}
                if not d.finished then
                    if hcs.cur and hchs[hcs.cur] then
                        where[#where + 1] = T(_("chapter %1 of %2"),
                            (hcs.label and hcs.label[hcs.cur]) or hcs.num[hcs.cur] or hcs.cur, hcs.n)
                    end
                    where[#where + 1] = T(_("p. %1"), d.page_now)
                    if d.listen_secs and d.listen_pct and d.listen_pct > 0 then
                        where[#where + 1] = T(_("read %1%, listened to %2%"), math.floor((d.read_pct or d.pct) * 100 + 0.5),
                            math.floor(d.listen_pct * 100 + 0.5))
                    end
                else
                    where[#where + 1] = T(_("%1 chapters"), hcs.n)
                end
                local wt = text(table.concat(where, " · "), 11, false, SUB, math.max(px(40), x1 - x0 - big:getSize().w - px(10)))
                big:paintTo(bb, x0, top0)
                wt:paintTo(bb, x0 + big:getSize().w + px(10), top0 + big:getSize().h - wt:getSize().h - px(2))
                -- test 50: every line of the right stack is guarded against painting
                -- past the tile's bottom (y + h is the tile's inner bottom edge). The
                -- hero is sized for the whole stack and never shrunk, so this is the
                -- safety net; a legend line that doesn't fit is dropped, never the
                -- DONE AROUND stack under it, whose room is reserved first.
                -- test 53 (TK): DONE AROUND must not cut, without growing the hero.
                -- Priority when room is short: the date first, then its label, the
                -- range dropped first; the key's leading tightens before anything
                -- is dropped, and key lines go only after the label. The date is
                -- clamped inside the tile, never guarded out of it.
                local show_label = bl ~= nil
                local show_range = range_t ~= nil
                local avail_h = (y + h) - top0
                local key_n = #keys
                local function donePart()
                    if not bd then return 0 end
                    return px(4) + (show_label and bl:getSize().h or 0) + bd:getSize().h
                        + (show_range and range_t:getSize().h or 0)
                end
                local function keysPart(lead_cap)
                    local t = 0
                    for i = 1, key_n do t = t + math.min(keys[i].t:getSize().h, lead_cap) end
                    return t
                end
                local lead_cap = math.huge
                if keysPart(lead_cap) + donePart() > avail_h and show_range then show_range = false end
                if keysPart(lead_cap) + donePart() > avail_h and key_n > 0 then
                    local natural = keysPart(lead_cap) / key_n
                    lead_cap = math.max(math.floor(natural * 0.72),
                        math.floor((avail_h - donePart()) / key_n))
                end
                if keysPart(lead_cap) + donePart() > avail_h and show_label then show_label = false end
                while key_n > 0 and keysPart(lead_cap) + donePart() > avail_h do key_n = key_n - 1 end
                local byy = top0
                for i = 1, key_n do
                    local kk = keys[i]
                    local th = kk.t:getSize().h
                    kk.t:paintTo(bb, rx - kk.t:getSize().w - px(14), byy)
                    if kk.listen then hatch(bb, rx - px(11), byy + math.floor(th / 2) - px(4), px(11), px(8), { v = SUB })
                    else disc(bb, rx - px(5), byy + math.floor(th / 2), px(4), kk.k) end
                    byy = byy + math.min(th, lead_cap)
                end
                if bd then
                    byy = byy + px(4)
                    -- the whole remaining stack stays inside the tile, date included
                    local stack = (show_label and bl:getSize().h or 0) + bd:getSize().h
                        + (show_range and range_t:getSize().h or 0)
                    byy = math.max(top0, math.min(byy, y + h - stack))
                    if show_label then
                        bl:paintTo(bb, rx - bl:getSize().w, byy)
                        byy = byy + bl:getSize().h
                    end
                    bd:paintTo(bb, rx - bd:getSize().w, byy)
                    byy = byy + bd:getSize().h
                    if show_range and byy + range_t:getSize().h <= y + h then
                        range_t:paintTo(bb, rx - range_t:getSize().w, byy)
                    end
                end
                -- what each page was: read (its time of day) or listened (the time you
                -- listened) -- counted once per data version, not on every repaint
                local counted = heroCounts(d, hchs)
                local list, npg, rsec, lsec = counted.list, counted.npg, counted.rsec, counted.lsec
                -- the blocks (test 53, TK): one block per chapter, as wide as its
                -- pages, no chapter numbers (the "chapter X of Y" line and your
                -- chapter's outline say where you are). Up to about 24 chapters in
                -- one row; above that two rows, split where half the pages are, in
                -- the same px(24) band the one row had (each row thinner), so the
                -- hero stays slimmer and the rows below keep their room.
                local gap_b = px(3)
                local minw = px(4)
                local band_h = px(24)
                local by = top0 + big:getSize().h + px(6)
                local rows = { { 1, #list } }
                if #list > 24 then
                    local acc, split = 0, #list - 1
                    for kk, i in ipairs(list) do
                        local c = hchs[i]
                        acc = acc + math.max(1, math.max(c.a, c.b or c.a) - c.a + 1)
                        if acc >= npg / 2 then split = kk break end
                    end
                    split = math.max(1, math.min(split, #list - 1))
                    rows = { { 1, split }, { split + 1, #list } }
                end
                local row_gap = #rows > 1 and px(3) or 0
                local bh = math.floor((band_h - row_gap * (#rows - 1)) / #rows)
                local mixes = {}
                for kk, i in ipairs(list) do mixes[kk] = todMix(P, counted.cnt[i]) end
                for r, rg in ipairs(rows) do
                    local row_pages = 0
                    for kk = rg[1], rg[2] do
                        local c = hchs[list[kk]]
                        row_pages = row_pages + math.max(1, math.max(c.a, c.b or c.a) - c.a + 1)
                    end
                    -- many chapters: gaps and the minimum width give way first, so
                    -- the row never paints into the right column
                    local count_r = rg[2] - rg[1] + 1
                    local minw_r = math.max(1, math.min(minw, math.floor((x1 - x0) / math.max(1, count_r * 2))))
                    local gap_r = count_r > 1 and math.max(1, math.min(gap_b,
                        math.floor(((x1 - x0) - count_r * minw_r) / (count_r - 1)))) or 0
                    local avail = (x1 - x0) - gap_r * (rg[2] - rg[1])
                    local bx, ry = x0, by + (r - 1) * (bh + row_gap)
                    for kk = rg[1], rg[2] do
                        local i = list[kk]
                        local c = hchs[i]
                        local a, b = c.a, math.max(c.a, c.b or c.a)
                        local span = b - a + 1
                        local pw = math.max(minw_r, math.floor(avail * span / math.max(1, row_pages)))
                        if kk == rg[2] then pw = math.max(1, x1 - bx) end
                        roundFill(bb, bx, ry, pw, bh, math.min(px(5), math.floor(bh / 2)), P.track)
                        local cnt = counted.cnt[i] or { 0, 0, 0, 0, 0, 0, 0, 0 }
                        local read_n, lis_n = 0, 0
                        for k = 1, 4 do read_n, lis_n = read_n + cnt[k], lis_n + cnt[4 + k] end
                        local fill_w = math.min(pw, math.floor(pw * (read_n + lis_n) / span + 0.5))
                        if fill_w > 0 and mixes[kk] then
                            -- smooth time-of-day transition: this chapter's mix at
                            -- its middle, easing to the midpoint with each filled
                            -- neighbour at the shared edge (within the row only)
                            local prev_m = kk > rg[1] and mixes[kk - 1] or nil
                            local next_m = kk < rg[2] and mixes[kk + 1] or nil
                            local own = mixes[kk]
                            local step = math.max(1, px(2))
                            for fx = 0, fill_w - 1, step do
                                local t = (fx + step / 2) / math.max(1, pw)
                                local col
                                if t < 0.5 and prev_m then
                                    local mid = { (prev_m[1] + own[1]) / 2, (prev_m[2] + own[2]) / 2, (prev_m[3] + own[3]) / 2 }
                                    col = todBlend(P, mid, own, t * 2)
                                elseif t >= 0.5 and next_m then
                                    local mid = { (own[1] + next_m[1]) / 2, (own[2] + next_m[2]) / 2, (own[3] + next_m[3]) / 2 }
                                    col = todBlend(P, own, mid, (t - 0.5) * 2)
                                else
                                    col = todBlend(P, own, own, 0)
                                end
                                fill(bb, bx + fx, ry, math.min(step, fill_w - fx), bh, col)
                            end
                        elseif fill_w > 0 then
                            fill(bb, bx, ry, fill_w, bh, todColour(P, 2))
                        end
                        if lis_n > 0 and fill_w > 0 then
                            local lis_w = math.min(fill_w, math.max(px(3),
                                math.floor(fill_w * lis_n / math.max(1, read_n + lis_n) + 0.5)))
                            hatch(bb, bx + fill_w - lis_w, ry, lis_w, bh, { v = INK })
                        end
                        if i == hcs.cur and not d.finished then
                            bb:paintBorder(bx - px(2), ry - px(2), pw + px(4), bh + px(4), px(2), INK,
                                math.min(px(5), math.floor(bh / 2) + px(2)))
                        end
                        bx = bx + pw + gap_r
                    end
                end
                -- one line in words: when you read it and when you listened
                local TODP = { _("mornings"), _("afternoons"), _("evenings"), _("nights") }
                local function most(t)
                    local best, bv = nil, 0
                    for k = 1, 4 do if t[k] > bv then best, bv = k, t[k] end end
                    return best
                end
                local rk, lk2 = most(rsec), most(lsec)
                local say = {}
                if rk then say[#say + 1] = T(_("Read mostly %1"), TODP[rk]) end
                if lk2 then say[#say + 1] = T(_("listened %1"), TODP[lk2]) end
                say[#say + 1] = _("tap for chapters ›")
                local st_ = text(table.concat(say, " · "), 11, false, INK, x1 - x0)
                local sy0 = by + band_h + px(6)
                if sy0 + st_:getSize().h <= y + h then st_:paintTo(bb, x0, sy0) end
                -- the blocks open the Chapters card
                hero_blocks.dimen = Geom:new{ x = x0, y = by - px(2), w = x1 - x0, h = band_h + px(8) }
                return
            end
            local leg_h = text("x", 9, false, SUB):getSize().h
            local ph = px(30)
            local band = d.listen_secs and px(9) or 0
            -- test 53 (TK): no chapter numbers on the ticks either, so no number row
            local by = y + h - leg_h - px(4) - px(8) - band
            local ymid = by - math.floor(ph / 2)
            local top_y = ymid - math.floor(ph / 2)
            -- the block on the right
            local bl = d.finished and text(_("FINISHED"), 9, true, SUB) or (d.finish_t and text(_("DONE AROUND"), 9, true, SUB)) or nil
            local bd = (d.finished or d.finish_t) and text(dayShort(d.finished and d.finish_t or d.finish_t), 18, true, INK) or nil
            local bw_ = math.max(bl and bl:getSize().w or 0, bd and bd:getSize().w or 0, range_t and range_t:getSize().w or 0)
            -- test 50: inset from the right edge, as in the blocks hero, and every
            -- line guarded against the tile's bottom (and the key under it). The
            -- stack's top is clamped up when it is taller than the print beside it,
            -- instead of running out of the tile from a bottom-anchored start.
            local rin = px(6)
            local rx = x + w - rin
            local x0 = x
            local x1 = x + w - (bw_ > 0 and (bw_ + px(18) + rin) or 0)
            if bl then
                -- test 53: same priority as the blocks hero -- date, then label,
                -- range dropped first; the date is clamped in, never cut
                local show_label, show_range = true, range_t ~= nil
                local stack_floor = y + ttl:getSize().h + sub:getSize().h
                    + (#chips > 0 and (chip_h + px(6)) or 0)
                local limit = y + h - leg_h - px(2)
                local function stack_h()
                    return (show_label and bl:getSize().h or 0) + (bd and bd:getSize().h or 0)
                        + (show_range and range_t:getSize().h or 0)
                end
                if stack_floor + stack_h() > limit and show_range then show_range = false end
                if stack_floor + stack_h() > limit and show_label then show_label = false end
                local byy = math.max(stack_floor, math.min(top_y - px(4), limit - stack_h()))
                if show_label then
                    bl:paintTo(bb, rx - bl:getSize().w, byy)
                    byy = byy + bl:getSize().h
                end
                if bd then
                    bd:paintTo(bb, rx - bd:getSize().w, math.min(byy, limit - bd:getSize().h
                        - (show_range and range_t:getSize().h or 0)))
                    byy = byy + bd:getSize().h
                end
                if show_range and byy + range_t:getSize().h <= limit then
                    range_t:paintTo(bb, rx - range_t:getSize().w, byy)
                end
            end
            local okP = pcall(drawPrint, bb, x0, x1, ymid, ph, d, P)
            if not okP then roundFill(bb, x0, ymid - px(4), x1 - x0, px(8), px(4), P.track) end
            local ly = ymid + math.floor(ph / 2) + px(2)
            if d.listen_secs then
                local lk = listenColour(P)
                for _i, se in ipairs(d.sessions or {}) do
                    if se.kind == "listen" and se.pos then
                        local a0 = math.max(0, math.min(1, se.from_p or se.pos))
                        local a1 = math.max(a0, math.min(1, se.pos))
                        local sx0 = x0 + math.floor((x1 - x0) * a0)
                        local sw0 = math.max(px(4), math.floor((x1 - x0) * (a1 - a0)))
                        hatch(bb, sx0, ly, sw0, px(7), lk)
                        bb:paintBorder(sx0, ly, sw0, px(7), 1, lk.v)
                    end
                end
            end
            -- chapter ticks (parts not counted); test 53 (TK): ticks only, no numbers
            local ty = ly + band
            local chs = extra and extra.chapters
            local cs = chs and chapterState(chs, d)
            if cs and d.total > 0 then
                for i, c in ipairs(chs) do
                    local k = (cs.seq and cs.seq[i]) or cs.num[i]
                    if k then
                        local tx = x0 + math.floor((x1 - x0) * (c.a - 1) / d.total)
                        local done_c = c.a <= d.page_now
                        fill(bb, tx, ty, px(2), px(6), done_c and grey(INK) or grey(MID))
                    end
                end
            end
            -- your place
            local xn = x0 + math.floor((x1 - x0) * (d.finished and 1 or d.pct))
            if not d.finished then
                for yy = top_y - px(4), ty + px(6), px(6) do fill(bb, xn - px(1), yy, px(3), px(3), P.gold) end
                local lines = { pct_t }
                local where = {}
                where[#where + 1] = T(_("p. %1"), d.page_now)
                if cs and cs.cur and chs[cs.cur] then
                    where[#where + 1] = T(_("ch. %1"), (cs.label and cs.label[cs.cur]) or cs.num[cs.cur] or cs.cur)
                end
                lines[#lines + 1] = text(table.concat(where, " · "), 9, false, SUB, x1 - x0)
                if d.listen_secs and d.listen_pct and d.listen_pct > 0 then
                    lines[#lines + 1] = text(T(_("read %1% · listened %2%"), math.floor((d.read_pct or d.pct) * 100 + 0.5),
                        math.floor(d.listen_pct * 100 + 0.5)), 9, false, SUB, x1 - x0)
                end
                local lw, lh = 0, 0
                for _i, l in ipairs(lines) do lw, lh = math.max(lw, l:getSize().w), lh + l:getSize().h end
                local floor_y = y + ttl:getSize().h + sub:getSize().h + (#chips > 0 and (chip_h + px(6)) or 0)
                local py = math.max(top_y - px(6) - lh, floor_y)
                -- right of the line, or left of it when it would run into "done around"
                local lx = xn + px(8)
                if lx + lw > x1 then lx = xn - px(8) - lw end
                lx = math.max(x0, math.min(lx, x1 - lw))
                for _i, l in ipairs(lines) do
                    if py + l:getSize().h <= y + h then l:paintTo(bb, lx, py) end
                    py = py + l:getSize().h
                end
            end
            -- the key
            local kx, ky = x0, y + h - leg_h
            local function kt(s0, k)
                -- test 50: checked whole (dot and words) against the inset right
                -- edge before anything is painted
                local t0 = text(s0, 9, false, SUB)
                if kx + (k and px(11) or 0) + t0:getSize().w > rx then return false end
                if k then disc(bb, kx + px(4), ky + math.floor(leg_h / 2), px(4), k) kx = kx + px(11) end
                t0:paintTo(bb, kx, ky)
                kx = kx + t0:getSize().w + px(10)
                return true
            end
            if P.colour then
                local TODN = { _("morning"), _("afternoon"), _("evening"), _("night") }
                for k = 1, 4 do kt(TODN[k], todColour(P, k)) end
            end
            if d.listen_secs then kt(_("♪ outline + stripes: listened"), nil) end
            if not d.finished then kt(_("gold line: you're here"), nil) end
            if cs then kt(_("ticks: chapters"), nil) end
        end)
        if not okH then O.logger.warn(O.TAG, "Reading Stats hero:", tostring(errH)) end
    end, P.tile_hero)
    local hero_w = col[#col]
    col[#col] = nil
    built.hero = hero_w
    -- test 45: tap the chapter blocks: the Chapters card
    table.insert(taps, 1, { hero_blocks, "chapters" }) -- before the hero's own tap
    for i, c in ipairs(chips) do
        table.insert(taps, i, { c, function()
            if O.BookMore and O.BookMore.chip then O.BookMore.chip(c.id, rec, d, extra) end
        end })
    end

    -- 2.2.18 (m83c): on a re-read, the time and pace tiles say how this read compares
    local vs_time, vs_pace
    if re_read then
        local cur, prev = d.reads[#d.reads], d.reads[#d.reads - 1]
        local k = d.finished and #cur.prog or (daysBetween(midnight(cur.start), midnight(d.now)) + 1)
        local then_s = 0
        for _i, pr in ipairs(prev.prog or {}) do
            if daysBetween(midnight(prev.start), pr.t) + 1 <= k then then_s = pr.s or then_s end
        end
        vs_time = T(_("last read: %1 by day %2"), durS(then_s), k)
        local prev_pph = (prev.secs or 0) > 0 and (prev.n or 0) * 3600 / prev.secs or nil
        if prev_pph and d.pph then
            local dp = math.floor(d.pph - prev_pph + 0.5)
            vs_pace = dp > 0 and T(_("%1 faster than last read"), dp) or dp < 0 and T(_("%1 slower than last read"), -dp)
                or _("same as last read")
        end
    end
    -- 2.2.18 (TK, m89a): DAYS says the longest run of reading days in a row and the longest break
    local run_n, brk_n = 0, 0
    do
        local run, prev = 0, nil
        for _i, dd in ipairs(d.day_list or {}) do
            local off = prev and (daysBetween(midnight(prev), midnight(dd.t)) - 1) or 0
            run = (prev and off == 0) and run + 1 or 1
            if off > brk_n then brk_n = off end
            if run > run_n then run_n = run end
            prev = dd.t
        end
    end
    -- four numbers
    local nums = {
        -- 2.2.18 (TK, m89a): "≈ 42m a reading day" (was "a day": it meant reading days)
        -- test 42 (m100j3): read · listened when BookOrbit has listening for it
        d.listen_secs and { _("TIME"), durS(d.secs + d.listen_secs), T(_("%1 read · %2 listened"), durS(d.secs), durS(d.listen_secs)), P.blue, "book" }
            or { _("TIME"), durS(d.secs), vs_time or T(_("≈ %1 a reading day"), durS(d.secs / math.max(1, d.days_read))), P.blue, "book" },
        -- 2.1.25 (TK): DAYS opens the calendar (the month tile has the ring)
        { _("DAYS"), T(_("%1/%2"), d.days_read, d.days_since),
            (d.listen_days or 0) > 0 and (d.listen_days == 1 and T(_("run %1 · 1 listening day"), run_n)
                or T(_("run %1 · %2 listening days"), run_n, d.listen_days))
            or (run_n > 0 and T(_("run %1 · break %2"), run_n, brk_n) or _("days read")), P.green, "days" },
        { _("PACE"), d.unit == "pct" and (pct1(d.pph) .. "%") or tostring(math.floor(d.pph + 0.5)),
          vs_pace or (d.unit == "pct" and _("an hour · this book")
              -- test 45 (TK, m127): your usual beside it, so this page and All Time agree
              or (d.usual_pph and d.usual_pph > 0 and T(_("pages an hour reading · your usual: %1"), math.floor(d.usual_pph + 0.5)))
              or _("pages an hour · this book")), P.red, "pace" },
        -- 2.2.18 (TK, m82a): STARTED (the header already says when it was finished)
        d.finished and { _("STARTED"), dayShort((d.reads and d.reads[#d.reads] and d.reads[#d.reads].start) or d.first),
            T(_("day 1 of %1"), d.took_days), P.gold, "book", "today" }
            or { _("LEFT"), durS(d.left_secs or 0), T(_("%1 to go"), amount(d, d.pages_left or 0)), P.gold, "book", "flag" },
    }
    local nlist = {}
    for _i, nm in ipairs(nums) do
        nlist[#nlist + 1] = { 1, function(w, h)
            local big = text(nm[2], 22, true, INK, w - 2 * tp)
            -- test 43: the small words wrap to two lines (cut with … past that)
            local sm = W("textboxwidget"):new{ text = nm[3], face = face(10), fgcolor = SUB, width = w - 2 * tp,
                height = 2 * text("x", 10, false, SUB):getSize().h, height_overflow_show_ellipsis = true }
            local split = nm[1] == _("TIME") and d.listen_secs and d.secs > 0
            return tile(w, h, nm[1], nm[4], nm[5], function(bb, x, y, ww)
                big:paintTo(bb, x, y - px(2))
                local sy = y + big:getSize().h - px(4)
                if split then
                    -- m116: solid = read, striped = listened
                    local tw = ww - px(4)
                    local rw = math.floor(tw * d.secs / (d.secs + d.listen_secs))
                    roundFill(bb, x, sy, math.max(px(2), rw), px(6), px(3), P.blue)
                    local lk = listenColour(P)
                    hatch(bb, x + rw, sy, tw - rw, px(6), lk)
                    bb:paintBorder(x + rw, sy, tw - rw, px(6), 1, lk.v)
                    sy = sy + px(9)
                end
                sm:paintTo(bb, x, sy)
            end, nil, nm[6])
        end }
    end
    built.nums = function() return row(nlist, H.nums) end

    -- Day By Day (this read) | this week (+ your reads)
    local month_b = { 50, -- test 47 (m134): half and half, lined up with the row below
        function(w, h)
        -- 2.2.18 (TK, m84a): a finished book's tile is the whole read
        -- 2.2.18 (TK, m89a): the dates went into the tile, under the best day
        -- test 42 (m100j3): Day By Day, the whole of this read (was this month)
        local cap = d.finished and _("THE WHOLE READ") or _("DAY BY DAY · THIS READ")
        return tile(w, h, cap,
            P.green, "month", function(bb, x, y, ww, hh)
                -- 2.1.13: the small ring (the grid if the rings can't load)
                local RG = rings()
                local ok, err = false, "rings didn't load"
                if RG then ok, err = pcall(RG.monthTile, bb, x, y, ww, hh, d, P, extra) end
                if not ok then
                    -- 2.1.20: say why in crash.log (TK's Kobo showed the grid, not the ring)
                    O.logger.warn(O.TAG, "Reading Stats month tile:", tostring(err))
                    drawMonth(bb, x, y, ww, hh, d, P, false)
                end
            end)
    end }
    local multi = d.reads and #d.reads > 1
    -- 2.2.18 (TK, m84a): THE FINISH, for a finished book (in place of its finishing week, which
    -- its card still shows): the last sitting, the last 10% by day against your usual day
    -- (dotted), and whether you sprinted or slowed down at the end
    local function finishTile(w, h)
        local se = d.sessions and d.sessions[#d.sessions]
        -- the days from the one reading crossed 90% to the finish (7 at most)
        local days, list = {}, d.day_list or {}
        local i0
        for i, dd in ipairs(list) do if (dd.reached or 0) >= 0.9 then i0 = i break end end
        for i = i0 or (#list + 1), #list do days[#days + 1] = list[i] end
        while #days > 7 do table.remove(days, 1) end
        local fs, fp = 0, 0
        for _i, dd in ipairs(days) do fs, fp = fs + dd.secs, fp + dd.pages end
        local usual = d.pages / math.max(1, d.days_read)
        local ratio = (fs > 0 and d.pph and d.pph > 0) and ((fp * 3600 / fs) / d.pph) or 1
        local clock = O.i18n.clock24() and os.date("%H:%M", se and se.start or d.finish_t)
            or (os.date("%I:%M %p", se and se.start or d.finish_t):gsub("^0", ""))
        local big = text(dayShort(d.finish_t) .. ", " .. clock, 15, true, INK, w - 2 * tp)
        local l2 = se and text(T(_("last sitting: %1 · %2"), amount(d, se.pages or 0), durS(se.secs or 0)), 10, false, SUB, w - 2 * tp) or nil
        local verdict = ratio >= 1.3 and T(_("a sprint: %1× your pace"), (string.format("%.1f", ratio):gsub("%.0$", "")))
            or ratio <= 0.75 and _("a slow finish") or _("your usual pace to the end")
        local l3 = text(verdict, 10, true, ratio >= 1.3 and P.green or (ratio <= 0.75 and P.red or INK), w - 2 * tp)
        local key = text(_("the last 10% by day · dotted: your usual day"), 9, false, SUB, w - 2 * tp)
        local function drawFinish(bb, x, y, ww, hh)
            big:paintTo(bb, x, y - px(2))
            local yy = y + big:getSize().h
            if l2 then l2:paintTo(bb, x, yy) yy = yy + l2:getSize().h end
            local bottom = y + hh - key:getSize().h - l3:getSize().h - px(4)
            local ch = bottom - yy - px(6)
            if ch > px(16) and #days > 0 then
                local vmax = usual
                for _i, dd in ipairs(days) do vmax = math.max(vmax, dd.pages) end
                local slot = math.floor(ww / math.max(4, #days))
                local bw = math.max(px(6), math.floor(slot * 0.6))
                local base = yy + px(4) + ch
                for i, dd in ipairs(days) do
                    local bh = math.max(px(2), math.floor(ch * dd.pages / vmax))
                    roundFill(bb, x + (i - 1) * slot + math.floor((slot - bw) / 2), base - bh, bw, bh, px(3),
                        i == #days and P.gold or P.green)
                end
                local uy = base - math.floor(ch * usual / vmax)
                for xx = x, x + ww, px(8) do fill(bb, xx, uy, px(4), px(2), P.mid) end
                fill(bb, x, base, ww, 1, P.mid)
            end
            l3:paintTo(bb, x, y + hh - key:getSize().h - l3:getSize().h - px(2))
            key:paintTo(bb, x, y + hh - key:getSize().h)
        end
        return tile(w, h, _("THE FINISH"), P.red, "week", function(bb, x, y, ww, hh)
            local okD, errD = pcall(drawFinish, bb, x, y, ww, hh)
            if not okD then O.logger.warn(O.TAG, "Reading Stats finish tile:", tostring(errD)) end
        end, nil, "flag")
    end
    local right_b = { 50, function(w, h)
        if d.finished and d.unit ~= "pct" and not multi then
            local okF, tf = pcall(finishTile, w, h)
            if okF and tf then return tf end
            if not okF then O.logger.warn(O.TAG, "Reading Stats finish tile:", tostring(tf)) end
        end
        local ts, ls = select(3, weekNumbers(d))
        local fin_week = select(7, weekNumbers(d))
        local chg, chg_s = chgWords(ts, ls)
        local wbig = text(amount(d, ts), 16, true, INK)
        local wchg = chg and text(chg_s, 11, true, P.colour and (P.night and PAPER or INK) or PAPER) or nil
        local wh = multi and (math.floor((h - g) / 2) + px(8)) or h
        -- 2.2.18 (TK's audit): the red ticks said what they are
        local wkey = text(fin_week and _("red: the week before") or _("red: last week"), 9, false, SUB)
        -- 2.2.18 (ChatGPT review, TK): the comparison said in words
        local wvs_s = (ls or 0) > 0 and (fin_week and T(_("vs %1 the week before"), amount(d, ls))
            or T(_("vs %1 last week"), amount(d, ls))) or nil
        -- test 42 (m100j3): this week's listening beside it (the bars are striped for it)
        local wl = select(8, weekNumbers(d)) or 0
        if wl >= 60 then wvs_s = T(_("+ %1 listened"), durS(wl)) .. (wvs_s and ("  ·  " .. wvs_s) or "") end
        local wvs = wvs_s and text(wvs_s, 10, false, SUB, w - 2 * tp) or nil
        -- test 43 (TK's pick): a key for all three marks
        if wl >= 60 then wkey = text(fin_week and _("bar: read · ♪ stripes: listened · red: the week before") or _("bar: read · ♪ stripes: listened · red: last week"), 9, false, SUB) end
        local week = tile(w, wh, fin_week and _("FINISHING WEEK") or _("THIS WEEK"), P.blue, "week", function(bb, x, y, ww, hh)
            wbig:paintTo(bb, x, y - px(2))
            if wchg then
                roundFill(bb, x + ww - wchg:getSize().w - px(12), y, wchg:getSize().w + px(12), wchg:getSize().h + px(2), px(8),
                    chg >= 0 and P.green or P.red)
                wchg:paintTo(bb, x + ww - wchg:getSize().w - px(6), y + px(1))
            end
            local gy = y + wbig:getSize().h + px(2)
            if wvs and hh - (gy - y) - wvs:getSize().h > px(40) then
                wvs:paintTo(bb, x, gy - px(4))
                gy = gy + wvs:getSize().h - px(2)
            end
            local kh = wkey:getSize().h
            drawWeek(bb, x, gy, ww, y + hh - gy - kh - px(2), d, P, false)
            wkey:paintTo(bb, x + ww - wkey:getSize().w, y + hh - kh)
        end)
        if not multi then return week end
        local reads = d.reads
        local rt = text(T(_("Read %1 times"), #reads), 14, true, INK)
        local r1 = reads[1]
        local rs = text(T(_("1st: %1, %2 days"), O.i18n.date("%b %Y", r1.start),
            daysBetween(midnight(r1.start), midnight(r1.done_t or r1.last)) + 1), 10, false, SUB, w - 2 * tp)
        local rtile = tile(w, h - wh - g, _("YOUR READS"), P.gold, "reads", function(bb, x, y, ww, hh)
            rt:paintTo(bb, x, y - px(2))
            rs:paintTo(bb, x, y + rt:getSize().h - px(2))
            local bx = x
            local bw = math.floor((ww - (#reads - 1) * px(6)) / #reads)
            for i, r in ipairs(reads) do
                local nowr = i == #reads and not d.finished
                local yy = y + hh - px(8)
                roundFill(bb, bx, yy, bw, px(8), px(4), P.track)
                roundFill(bb, bx, yy, math.max(px(8), math.floor(bw * (nowr and d.pct or r.hi))), px(8), px(4),
                    r.done_t and P.green or (nowr and P.gold or P.red))
                bx = bx + bw + px(6)
            end
        end)
        return VG:new{ align = "left", week, VS:new{ width = g }, rtile }
    end }
    built.month = function() return row({ month_b, right_b }, H.month) end

    -- moments | chapters
    local mom = moments(d, extra)
    local mdots = { turner = P.green, sitting = P.red, record = P.blue, clicked = P.gold, comeback = P.blue, slog = P.red, words = P.green, hotspot = P.gold,
        xmet = P.blue, xlook = P.red, xtime = P.green, xplace = P.blue, reward = P.gold, glimpse = P.teal or P.blue,
        listen = listenColour(P) }
    -- 2.2.18 (TK, m89a): led by the read in a line (in quotes, up to 2 lines)
    local okL, rline = pcall(Stats.readLine, d)
    if not okL then O.logger.warn(O.TAG, "Reading Stats read line:", tostring(rline)) rline = nil end
    local mom_b = (#mom > 0 or rline) and { 1, function(w, h)
        local lw = rline and W("textboxwidget"):new{ text = "“" .. rline .. "”", face = face(11), width = w - 2 * tp,
            fgcolor = INK, height = 2 * math.floor(W("textboxwidget"):new{ text = "A\nA", face = face(11), width = w }:getSize().h / 2),
            height_adjust = true, height_overflow_show_ellipsis = true } or nil
        return tile(w, h, _("MOMENTS"), P.red, "moments", function(bb, x, y, ww, hh)
            if lw then
                lw:paintTo(bb, x, y - px(2))
                local used = lw:getSize().h + px(2)
                y, hh = y + used, hh - used
            end
            local nrows = math.max(0, math.min(#mom, math.floor(hh / px(18))))
            local lh = math.floor(hh / math.max(1, nrows))
            for i = 1, nrows do
                local m = mom[i]
                local ly = y + (i - 1) * lh
                -- test 46 (m131): listening is a ♪, not a dot
                local mn = m[1] == "listen" and icon("note", 10, { v = INK }, true)
                if mn then mn:paintTo(bb, x + px(5) - math.floor(mn:getSize().w / 2), ly + math.floor((lh - mn:getSize().h) / 2))
                else disc(bb, x + px(5), ly + math.floor(lh / 2), px(4), mdots[m[1]] or P.blue) end
                local t1 = text(m[3], 11, i == 1 and not lw, INK, ww - px(16))
                t1:paintTo(bb, x + px(16), ly + math.floor((lh - t1:getSize().h) / 2))
            end
        end)
    end } or nil
    local chs = extra and extra.chapters
    local ch_b = chs and { 1, function(w, h)
        local top_c, maxs = nil, 0
        for i, c in ipairs(chs) do if c.secs > maxs then maxs, top_c = c.secs, i end end
        maxs = math.max(maxs, 1)
        -- test 43 (TK, Dec 19): leads with where you are and the time left in the chapter
        local cs = chapterState(chs, d) or { num = {}, n = #chs }
        local cur = cs.cur or 1
        for _i, c in ipairs(chs) do if (c.secs + (c.lsecs or 0)) > maxs then maxs = c.secs + (c.lsecs or 0) end end
        local left_p = math.max(0, chs[cur].b - d.page_now)
        -- test 45 (m127): with the chapter blocks in the hero, this tile is words: your chapter
        -- (and its part), what's left of it, and the way to every chapter
        local blocks_on = d.unit ~= "pct" and #chs >= 2
        local part_t
        for i = cur, 1, -1 do if chs[i].part then part_t = chs[i].title break end end
        local head_s = d.finished and T(_("Longest: %1, %2"), top_c and chs[top_c].title or "", top_c and durS(chs[top_c].secs) or "")
            or (blocks_on and (T(_("Chapter %1 of %2"), (cs.label and cs.label[cur]) or cs.num[cur] or cur, cs.n) .. (part_t and (" · " .. part_t) or ""))
            or T(_("Now in %1 · %2 of %3"), chs[cur].title, (cs.label and cs.label[cur]) or cs.num[cur] or cur, cs.n))
        local chl = text(head_s, 12, true, INK, w - 2 * tp)
        local chn = text(d.finished and T(_("%1 chapters"), cs.n)
            or T(_("about %1 left in this chapter (%2)"), durS(left_p * (d.spp_now or d.spp)), amount(d, left_p)),
            10, false, SUB, w - 2 * tp)
        local more_t = blocks_on and text(_("tap for every chapter ›"), 10, false, INK, w - 2 * tp) or nil
        return tile(w, h, _("CHAPTERS"), P.blue, "chapters", function(bb, x, y, ww, hh)
            chl:paintTo(bb, x, y - px(2))
            chn:paintTo(bb, x, y + chl:getSize().h - px(2))
            if more_t then
                more_t:paintTo(bb, x, y + chl:getSize().h + chn:getSize().h + px(4))
                return
            end
            local gy = y + chl:getSize().h + chn:getSize().h + px(4)
            local gh = y + hh - gy
            -- the chapters without the parts' headings; listened time striped on top
            local list = {}
            for i, c in ipairs(chs) do if not c.part then list[#list + 1] = i end end
            local slot = ww / math.max(1, #list)
            local bw = math.max(1, math.floor(slot * 0.7))
            local lk = listenColour(P)
            for k, i in ipairs(list) do
                local c = chs[i]
                local bx = x + math.floor((k - 1) * slot + (slot - bw) / 2)
                local hmax = gh - px(14)
                local bh = math.floor(c.secs / maxs * hmax)
                local lh = math.floor((c.lsecs or 0) / maxs * hmax)
                if bh + lh < px(3) then bh = px(3) end
                roundFill(bb, bx, gy + gh - px(12) - bh, bw, bh, px(3), i == top_c and P.red or (c.secs > 0 and P.blue or P.track))
                if lh > 0 then
                    local ly = gy + gh - px(12) - bh - lh
                    fill(bb, bx, ly, bw, lh, P.tile)
                    hatch(bb, bx, ly, bw, lh, lk)
                    bb:paintBorder(bx, ly, bw, lh, 1, lk.v)
                end
                local n_lab = #list <= 15 or k % 5 == 0 or i == cur
                if n_lab then
                    local nt = text(tostring(k), 9, i == cur, i == cur and INK or SUB)
                    nt:paintTo(bb, bx + math.floor((bw - nt:getSize().w) / 2), gy + gh - px(11))
                end
                if i == cur and not d.finished then disc(bb, bx + math.floor(bw / 2), gy + gh - px(12) - bh - lh - px(6), px(3), P.gold) end
            end
        end)
    end } or nil
    if mom_b or ch_b then
        built.mid = function() return row({ mom_b, ch_b }, H.mid, 2) end
    end

    -- the small ones: return patterns (came back to on BookOrbit's side) | X-Ray | habits
    -- 2.2.18 (TK, m86a): RETURN PATTERNS: the passage you went back to in the most sittings
    local rp = d.unit ~= "pct" and d.returns and d.returns.passages and d.returns.passages[1]
    local r1 = not rp and d.unit == "pct" and d.returned and d.returned[1]
    local back_b = rp and { 1, function(w, h)
        return tile(w, h, _("RETURN PATTERNS"), P.gold, "returns", function(bb, x, y, ww)
            local t1 = text(rp.a == rp.b and T(_("p. %1"), rp.a) or T(_("pp. %1–%2"), rp.a, rp.b), 16, true, INK, ww)
            t1:paintTo(bb, x, y - px(2))
            text(rp.n == 1 and _("went back once") or T(_("went back in %1 sittings"), rp.n), 10, false, SUB, ww):paintTo(bb, x, y + t1:getSize().h)
        end)
    end } or r1 and { 1, function(w, h)
        return tile(w, h, _("CAME BACK TO"), P.gold, "back", function(bb, x, y, ww)
            local t1 = text(T(_("p. %1"), r1.p), 16, true, INK)
            t1:paintTo(bb, x, y - px(2))
            -- 2.2.18 (TK, m82a): the visits in words (were up to 8 red dots, unexplained)
            local more = { T(_("%1 visits"), r1.visits) }
            for i = 2, math.min(3, #d.returned) do more[#more + 1] = T(_("p. %1"), d.returned[i].p) end
            text(table.concat(more, " · "), 10, false, SUB, ww):paintTo(bb, x, y + t1:getSize().h)
        end)
    end } or nil
    local xr = extra and extra.xray
    local xr_b = xr and { 1, function(w, h)
        local p1 = xr.people[1]
        return tile(w, h, _("X-RAY"), P.blue, "xray", function(bb, x, y, ww)
            if p1 then
                text(T(_("Most with %1"), p1.name), 13, true, INK, ww):paintTo(bb, x, y - px(2))
                local cols = { P.red, P.blue, P.green }
                for i = 1, math.min(3, #xr.people) do
                    local pp = xr.people[i]
                    local yy = y + px(22) + (i - 1) * px(11)
                    local bw = math.floor((ww - px(70)) * pp.secs / p1.secs)
                    roundFill(bb, x, yy, math.max(px(4), bw), px(7), px(3), cols[i])
                    text(pp.name, 9, false, SUB):paintTo(bb, x + bw + px(4), yy - px(5))
                end
            else
                -- 2.1.23: no time on anyone's pages yet: who you've met, from X-Ray's lists
                local sm = O.XRay and select(2, pcall(O.XRay.summary, d, extra))
                local np = type(sm) == "table" and #sm.people or (xr.met_people > 0 and xr.met_people or xr.known)
                -- 2.2.18 (TK's audit): never "0 people met"; (ChatGPT review) no characters at all said so
                local none = np == 0 and (xr.known or 0) == 0 and #(xr.people or {}) == 0
                local tt = W("textboxwidget"):new{ text = np > 0 and T(_("%1 people met"), np)
                    or (none and _("No X-Ray characters for this book") or _("No one met yet")),
                    face = face(13), bold = true, width = ww, fgcolor = INK }
                tt:paintTo(bb, x, y - px(2))
                if none then return end
                local xline = type(sm) == "table" and #sm.places > 0 and T(_("%1 places · tap for X-Ray"), #sm.places) or _("tap for X-Ray")
                text(xline, 9, false, SUB, ww):paintTo(bb, x, y + px(22))
            end
        end)
    end } or nil
    local hb = habits(d)
    local hab_b = { 1, function(w, h)
        -- 2.2.18 (TK's audit): whole sentences, so each language can say it its own way
        -- test 43 (TK, Dec 19): this book's habits, said as this book's (All Time has yours)
        local READER = { morning = _("This book: mornings"), afternoon = _("This book: afternoons"),
            evening = _("This book: evenings"), night = _("This book: nights") }
        local first = READER[d.when] or _("Habits")
        local l2 = T(_("%1 quick dips · %2 longer"), hb.dips, hb.mids + hb.dives)
        local l3 = hb.weekend > hb.weekday and _("mostly weekends") or _("mostly weekdays")
        if hb.late > 0 then l3 = l3 .. " · " .. (hb.late == 1 and _("1 late night") or T(_("%1 late nights"), hb.late)) end
        -- 2.2.18 (TK, m89a): "most 1–4 PM · Fridays" first
        if hb.most then
            l3 = l2
            l2 = hb.wd and T(_("most %1 · %2"), hourRange(hb.most), WD_PLURAL[hb.wd]) or T(_("most %1"), hourRange(hb.most))
        end
        -- test 42 (m100j3): when this book's listening differs, say when you listen
        if d.listen_secs and d.listen_secs >= 600 then
            local lp = { 0, 0, 0, 0 }
            for _i, se in ipairs(d.sessions or {}) do
                if se.kind == "listen" then
                    local hh = tonumber(os.date("%H", se.start)) or 12
                    local k = (hh >= 5 and hh <= 11) and 1 or (hh >= 12 and hh <= 16) and 2 or (hh >= 17 and hh <= 20) and 3 or 4
                    lp[k] = lp[k] + se.secs
                end
            end
            local bk = 1
            for k = 2, 4 do if lp[k] > lp[bk] then bk = k end end
            local LW = { _("listens mornings"), _("listens afternoons"), _("listens evenings"), _("listens at night") }
            l3 = LW[bk]
        end
        return tile(w, h, _("HABITS"), P.green, "habits", function(bb, x, y, ww)
            text(first, 13, true, INK, ww):paintTo(bb, x, y - px(2))
            text(l2, 10, false, SUB, ww):paintTo(bb, x, y + px(20))
            text(l3, 10, false, SUB, ww):paintTo(bb, x, y + px(34))
        end)
    end }
    built.small = function() return row({ back_b, xr_b, hab_b }, H.small, 3) end
    -- 2.2.18 (TK, m83c): this read against the one before: pages up the side, the day of the
    -- read along the bottom (each read's real start under it), the earlier read dotted, how
    -- far ahead or behind you are today; under it both reads' Read Prints
    if re_read then built.compare = function()
        local cur, prev = d.reads[#d.reads], d.reads[#d.reads - 1]
        local function pts(r)
            local out = {}
            for _i, pr in ipairs(r.prog or {}) do out[#out + 1] = { daysBetween(midnight(r.start), pr.t) + 1, pr.p } end
            return out
        end
        local a, b = pts(prev), pts(cur)
        local today_k = d.finished and (b[#b] and b[#b][1] or 1) or (daysBetween(midnight(cur.start), midnight(d.now)) + 1)
        local maxd = math.max(7, a[#a] and a[#a][1] or 1, today_k)
        local function at(list, k) -- pages by day k (the last day at or before it)
            local v = 0
            for _i, q in ipairs(list) do if q[1] <= k then v = q[2] end end
            return v
        end
        local now_p, then_p = at(b, today_k), at(a, today_k)
        local diff = now_p - then_p
        local l_ahead = text(diff >= 0 and T(_("%1 ahead"), amount(d, diff)) or T(_("%1 behind"), amount(d, -diff)), 11, true, diff >= 0 and P.green or P.red)
        local yl = { text(T(_("p. %1"), d.total), 9, false, SUB), text(_("p. 0"), 9, false, SUB) }
        local s1 = text(T(_("last read: from %1"), O.i18n.date("%b %d, %Y", prev.start)), 9, false, SUB)
        local s2 = text(T(_("this read: from %1"), O.i18n.date("%b %d, %Y", cur.start)), 9, true, P.green)
        local lp = text(_("last"), 9, false, SUB)
        local ln = text(_("now"), 9, true, INK)
        local function drawCompare(bb, x, y, ww, hh)
            local strip_h = px(20)
            local strips = 2 * strip_h + px(10)
            local lm = math.max(yl[1]:getSize().w, yl[2]:getSize().w) + px(8)
            local cx0, cx1 = x + lm, x + ww - px(8)
            local cy0 = y + px(4)
            local cy1 = y + hh - strips - s1:getSize().h - px(16)
            if cy1 - cy0 < px(40) then return end
            local function X(k) return cx0 + math.floor((cx1 - cx0) * (k - 1) / math.max(1, maxd - 1)) end
            local function Y(pg) return cy1 - math.floor((cy1 - cy0) * pg / math.max(1, d.total)) end
            fill(bb, cx0, cy1, cx1 - cx0, 1, P.mid)
            for xx = cx0, cx1, px(10) do fill(bb, xx, cy0, px(4), 1, P.track) end
            yl[1]:paintTo(bb, x, cy0 - math.floor(yl[1]:getSize().h / 2))
            yl[2]:paintTo(bb, x, cy1 - math.floor(yl[2]:getSize().h / 2))
            -- the last read, dotted; this one, solid
            local px0, py0 = X(1), Y(0)
            for _i, q in ipairs(a) do
                local nx, ny = X(q[1]), Y(q[2])
                dashed(bb, px0, py0, nx, py0, px(2), P.mid, px(5), px(5))
                dashed(bb, nx, py0, nx, ny, px(2), P.mid, px(5), px(5))
                px0, py0 = nx, ny
            end
            px0, py0 = X(1), Y(0)
            for _i, q in ipairs(b) do
                local nx, ny = X(q[1]), Y(q[2])
                line(bb, px0, py0, nx, py0, px(4), P.green)
                line(bb, nx, py0, nx, ny, px(4), P.green)
                px0, py0 = nx, ny
            end
            -- today: the gap between the two, and how many pages
            local tx = X(today_k)
            dashed(bb, tx, Y(now_p), tx, Y(then_p), px(2), P.gold, px(4), px(4))
            disc(bb, tx, Y(now_p), px(7), P.paper)
            disc(bb, tx, Y(now_p), px(5), P.green)
            local lx = math.min(tx + px(12), cx1 - l_ahead:getSize().w)
            l_ahead:paintTo(bb, lx, math.floor((Y(now_p) + Y(then_p)) / 2) - math.floor(l_ahead:getSize().h / 2))
            -- day numbers, then each read's start
            local d1, dn = text(_("Day 1"), 9, false, SUB), text(T(_("Day %1"), maxd), 9, false, SUB)
            d1:paintTo(bb, cx0, cy1 + px(3))
            dn:paintTo(bb, cx1 - dn:getSize().w, cy1 + px(3))
            local sy = cy1 + px(3) + d1:getSize().h
            s1:paintTo(bb, cx0, sy)
            s2:paintTo(bb, math.min(cx1 - s2:getSize().w, cx0 + s1:getSize().w + px(24)), sy)
            -- both reads' Read Prints
            local py1 = y + hh - strips + px(4) + math.floor(strip_h / 2)
            lp:paintTo(bb, x, py1 - math.floor(lp:getSize().h / 2))
            pcall(drawPrint, bb, cx0, cx1, py1, strip_h, d, P, prev)
            local py2 = py1 + strip_h + px(6)
            ln:paintTo(bb, x, py2 - math.floor(ln:getSize().h / 2))
            pcall(drawPrint, bb, cx0, cx1, py2, strip_h, d, P, cur)
            if not d.finished then
                local mx = cx0 + math.floor((cx1 - cx0) * d.pct)
                for yy = py2 - math.floor(strip_h / 2), py2 + math.floor(strip_h / 2), px(5) do fill(bb, mx - px(1), yy, px(3), px(2), P.gold) end
            end
        end
        return tile(iw, H.compare, _("THIS READ VS THE LAST ONE"), P.green, "reads", function(bb, x, y, ww, hh)
            local okD, errD = pcall(drawCompare, bb, x, y, ww, hh)
            if not okD then O.logger.warn(O.TAG, "Reading Stats re-read chart:", tostring(errD)) end
        end)
    end end
    -- the rows, in their order (2.2.9)
    for i = 1, #rows_cfg do
        local rc = rows_cfg[i]
        local b = rc.on and built[rc.id]
        if b then
            if #col > 0 then gap() end
            col[#col + 1] = type(b) == "function" and b() or b
        end
    end
    return col, taps
end

-- ---- The big cards (a tile tapped) ---------------------------------------------------------

local CARD_TITLE = {
    book = _("This read"), month = _("Day by Day"), week = _("Weekly pace"), pace = _("Reading pace"),
    reads = _("Your reads"), moments = _("Moments"), chapters = _("Chapters"), back = _("Pages you came back to"), returns = _("Return Patterns"),
    xray = _("X-Ray"), habits = _("Habits"), year = _("Your Year"), days = _("Days you read"),
}

-- 2.1.25 (TK): the DAYS tile's card: the calendar a month at a time (greener: more read),
-- with a pill for each month of this read. off: 0 = this month, -1 = the one before, ...
local function daysCard(d, cw, P, off, go)
    local VG, VS, HG, HS = W("verticalgroup"), W("verticalspan"), W("horizontalgroup"), W("horizontalspan")
    local g = VG:new{ align = "left" }
    local taps = {}
    local endt = d.finished and d.finish_t or d.now
    local et = os.date("*t", endt)
    local rd = d.reads and d.reads[#d.reads]
    local st = os.date("*t", (rd and rd.start) or d.first or endt)
    local back = math.max(0, (et.year - st.year) * 12 + et.month - st.month)
    off = math.max(-back, math.min(0, tonumber(off) or 0))
    local at = os.time{ year = et.year, month = et.month + off, day = 15, hour = 12 }
    local mt = os.date("*t", at)
    local amt, days_m, best = 0, 0, nil
    for k = 1, #d.day_list do local dd = d.day_list[k]
        local t2 = os.date("*t", dd.t)
        if t2.month == mt.month and t2.year == mt.year and dd.pages > 0 then
            amt, days_m = amt + dd.pages, days_m + 1
            if not best or dd.pages > best.pages then best = dd end
        end
    end
    g[#g + 1] = text(O.i18n.date("%B %Y", at), 22, true, INK, cw)
    g[#g + 1] = text((days_m == 1 and T(_("1 day read  ·  %1"), amount(d, amt)) or T(_("%1 days read  ·  %2"), days_m, amount(d, amt))) .. "  ·  "
        .. T(_("%1 of %2 days since you started"), d.days_read, d.days_since), 13, false, SUB, cw)
    g[#g + 1] = VS:new{ width = px(12) }
    -- 2.1.26 (TK): tap a day for that day's popup
    local hits = {}
    local cal = canvas(cw, px(380), function(bb, x, y, w, h)
        for k in pairs(hits) do hits[k] = nil end
        drawMonth(bb, x, y, w, h, d, P, true, at, hits)
    end)
    g[#g + 1] = cal
    taps[#taps + 1] = { cal, function()
        local pos = Stats._tap_pos
        if not pos then return end
        local _l1 = hits
        for _l1_n = 1, #_l1 do local c = _l1[_l1_n]
            if pos.x >= c.x and pos.x < c.x + c.w and pos.y >= c.y and pos.y < c.y + c.h then
                if c.t <= d.now + 43200 then Stats.showDay(d, c.t) end
                return
            end
        end
    end }
    g[#g + 1] = VS:new{ width = px(6) }
    local each = d.unit == "pct" and _("% read each day")
        or (d.unit == "min" and _("minutes read each day") or _("pages read each day"))
    local key = { each, _("greener: more"), _("outlined: today") }
    if d.finish_t and not d.finished and os.date("%Y%m", d.finish_t) == os.date("%Y%m", at) then
        key[#key + 1] = _("flag: likely finish")
    end
    if best then key[#key + 1] = T(_("★ best day %1 (%2)"), dayShort(best.t), amount(d, best.pages)) end
    g[#g + 1] = caption(table.concat(key, " · "), cw)
    if back > 0 then
        g[#g + 1] = VS:new{ width = px(12) }
        local row = HG:new{ align = "center" }
        local used = 0
        for o = math.max(-back, -5), 0 do
            local label = O.i18n.date("%b", os.time{ year = et.year, month = et.month + o, day = 15, hour = 12 })
            local on = o == off
            local fg = INK
            local pills = P.colour and O.Sheet and O.Sheet.pillsColoured and O.Sheet.pillsColoured(P) or false -- 2.1.36
            if on then fg = pills and (P.night and PAPER or INK) or PAPER end
            local t = text(label, 14, true, fg)
            local pw, ph = t:getSize().w + px(30), t:getSize().h + px(12)
            local pc = canvas(pw, ph, function(bb, x, y)
                if on then roundFill(bb, x, y, pw, ph, math.floor(ph / 2), pills and (O.Sheet.solid(P) or P.blue) or P.ink)
                else bb:paintBorder(x, y, pw, ph, px(2), INK, math.floor(ph / 2)) end
                t:paintTo(bb, x + px(15), y + px(6))
            end)
            if used > 0 then row[#row + 1] = HS:new{ width = px(10) } used = used + px(10) end
            row[#row + 1] = pc
            used = used + pw
            if not on then taps[#taps + 1] = { pc, function() go(o) end } end
        end
        g[#g + 1] = HG:new{ align = "center", HS:new{ width = math.max(0, math.floor((cw - used) / 2)) }, row }
    end
    return g, taps
end

-- 2.1.26: a small section heading inside a card: a colour mark and the words
local function secHead(label, k, cw)
    local t = text(label, 11, true, SUB, cw - px(30))
    return canvas(cw, t:getSize().h, function(bb, x, y)
        roundFill(bb, x, y + math.floor(t:getSize().h / 2) - px(3), px(18), px(6), px(3), k)
        t:paintTo(bb, x + px(26), y)
    end)
end

local function bigCard(id, d, rec, cw, P, extra, taps)
    local VG, VS, HG, HS = W("verticalgroup"), W("verticalspan"), W("horizontalgroup"), W("horizontalspan")
    local g = VG:new{ align = "left" }
    local function add(w) g[#g + 1] = w end
    local function sp(v) add(VS:new{ width = px(v) }) end
    local function trio(list)
        local gap3 = px(16)
        local c3 = math.floor((cw - (#list - 1) * gap3) / #list)
        local r = HG:new{ align = "top" }
        for i, c in ipairs(list) do
            if i > 1 then r[#r + 1] = HS:new{ width = gap3 } end
            r[#r + 1] = VG:new{ align = "left", text(c[1], 12, true, INK, c3),
                canvas(c3, px(5), function(bb, bx, byy) fill(bb, bx, byy + px(1), c3, px(3), c[4] or P.blue) end),
                text(c[2], 22, true, INK, c3), text(c[3], 12, false, SUB, c3) }
        end
        return r
    end
    if id == "book" then
        local who = rec.author
        if (type(who) ~= "string" or who == "") and type(rec.authors) == "table" then who = rec.authors[1] end
        add(text(tostring(rec.display_title or rec.title or ""), 22, true, INK, cw))
        if type(who) == "string" and who ~= "" then add(text(who, 15, false, SUB, cw)) end
        -- 2.1.25 (TK): no chips here: they sit on the stats page's book tile already
        if d.summary then sp(10) add(text(d.summary, 15, true, INK, cw)) end
        local rd = d.reads and d.reads[#d.reads]
        local st = rd and rd.start or d.first
        sp(6)
        add(text((d.finished and T(_("Started %1  ·  Finished %2 (%3 days)"), day(st), day(d.finish_t), d.took_days)
            or T(_("Started %1  ·  reading now, day %2"), day(st), daysBetween(midnight(st), midnight(d.now)) + 1))
            .. ((d.reads and #d.reads > 1) and ("  ·  " .. T(_("read #%1"), #d.reads)) or ""), 14, true, INK, cw))
        sp(12)
        add(columns(d, cw, 26, px(46), P))
        sp(12)
        local fin = d.finished and T(_("Finished %1"), day(d.finish_t))
            or (d.finish_t and (T(_("Done around %1"), day(d.finish_t)) .. ((d.finish_lo and d.finish_hi) and
            ("  ·  " .. dayShort(d.finish_lo) .. " – " .. dayShort(d.finish_hi)) or "")) or "")
        if fin ~= "" then add(text(fin, 15, true, INK, cw)) sp(6) end
        sp(4)
        add(caption(paceLine(d), cw))
        local wl = whenLine(d)
        if wl then sp(4) add(text(wl, 13, false, SUB, cw)) end
        sp(6)
        local facts = {}
        if d.unit == "pct" then
            if d.sources and #d.sources > 0 then facts[1] = T(_("From %1"), table.concat(d.sources, ", ")) end
            if d.fetched then facts[#facts + 1] = T(_("as of %1"), dayShort(d.fetched) .. os.date(" %I:%M %p", d.fetched):gsub(" 0", " ")) end
        else
            facts[1] = T(_("%1 pages on this device"), d.pages)
        end
        add(wrap(table.concat(facts, "  ·  "), 12, SUB, cw))
        -- 2.1.26 (TK, like BookOrbit's web Reading Log): records and where you read it
        sp(14)
        add(secHead(_("RECORDS"), P.gold, cw))
        sp(6)
        local best_day
        local _l2 = d.day_list or {}
        for _l2_n = 1, #_l2 do local dd = _l2[_l2_n]
            if (dd.secs or 0) > 0 and (not best_day or dd.secs > best_day.secs) then best_day = dd end
        end
        local run, best_run, prev = 0, 0, nil
        local _lr1 = d.day_list or {}
        for _lr1_n = 1, #_lr1 do local dd = _lr1[_lr1_n]
            if (dd.secs or 0) > 0 then
                local k = midnight(dd.t)
                run = (prev and daysBetween(prev, k) == 1) and run + 1 or 1
                best_run = math.max(best_run, run)
                prev = k
            end
        end
        local hrs = (d.secs or 0) / 3600
        local pace = hrs > 0.05 and (d.unit == "pct" and (T(_("%1%/h"), math.floor(d.pct * 1000 / hrs + 0.5) / 10))
            or T(_("%1 pages/h"), math.floor(d.pages / hrs + 0.5))) or "–"
        local recs = {
            { _("LONGEST SITTING"), d.longest and durS(d.longest.secs) or "–",
                d.longest and dayShort(d.longest.start) or "", P.blue },
            { _("BEST DAY"), best_day and durS(best_day.secs) or "–", best_day and dayShort(best_day.t) or "",
                P.green },
            { _("LONGEST STREAK"), best_run == 1 and _("1 day") or T(_("%1 days"), best_run), "", P.red },
            { _("PACE"), pace, "", P.gold },
        }
        local rg = px(8)
        local rw = math.floor((cw - 3 * rg) / 4)
        local rt = {}
        for i, r in ipairs(recs) do rt[i] = { text(r[1], 9, true, SUB, rw - px(16)), text(r[2], 17, true, INK,
            rw - px(16)), text(r[3], 10, false, SUB, rw - px(16)) } end
        local rh = rt[1][1]:getSize().h + rt[1][2]:getSize().h + rt[1][3]:getSize().h + px(18)
        add(canvas(cw, rh, function(bb, x, y)
            for i, r in ipairs(recs) do
                local bx = x + (i - 1) * (rw + rg)
                roundFill(bb, bx, y, rw, rh, px(10), P.tile)
                roundFill(bb, bx + px(8), y + px(8), px(14), px(5), px(2), r[4])
                local ty = y + px(16)
                for j = 1, 3 do rt[i][j]:paintTo(bb, bx + px(8), ty) ty = ty + rt[i][j]:getSize().h end
            end
        end))
        if d.unit == "pct" then
            local by, order, total = {}, {}, 0
            local _l3 = d.sessions or {}
            for _l3_n = 1, #_l3 do local se = _l3[_l3_n]
                local k = se.source or _("BookOrbit")
                if not by[k] then by[k] = 0 order[#order + 1] = k end
                by[k] = by[k] + (se.secs or 0)
                total = total + (se.secs or 0)
            end
            if total > 0 and #order > 0 then
                table.sort(order, function(a, b) return by[a] > by[b] end)
                sp(12)
                add(secHead(_("WHERE YOU READ IT"), P.blue, cw))
                sp(6)
                local cols = { P.blue, P.green, P.gold, P.red }
                add(canvas(cw, px(12), function(bb, x, y, w)
                    local bx = x
                    for i, k in ipairs(order) do
                        local sw2 = i == #order and (x + w - bx) or math.floor(w * by[k] / total)
                        if sw2 > 0 then fill(bb, bx, y, sw2, px(12), cols[(i - 1) % #cols + 1]) end
                        bx = bx + sw2
                    end
                end))
                sp(4)
                local bits = {}
                local _l4 = order
                for _l4_n = 1, #_l4 do
                    local k = _l4[_l4_n]
                    bits[#bits + 1] = k .. " " .. math.floor(by[k] * 100 / total + 0.5) .. "%"
                end
                add(text(table.concat(bits, "  ·  "), 12, true, INK, cw))
            end
        end
    elseif id == "month" then
        local mt = os.date("*t", d.finished and d.finish_t or d.now)
        local amt, days_m, best = 0, 0, nil
        for _i, dd in ipairs(d.day_list) do
            local t2 = os.date("*t", dd.t)
            if t2.month == mt.month and t2.year == mt.year then
                amt, days_m = amt + dd.pages, days_m + 1
                if not best or dd.pages > best.pages then best = dd end
            end
        end
        add(text(T(_("%1 over %2 days"), amount(d, amt), days_m), 26, true, INK, cw))
        add(text(T(_("%1 of %2 days read since you started"), d.days_read, d.days_since), 13, false, SUB, cw))
        sp(12)
        add(canvas(cw, px(300), function(bb, x, y, w, h) drawMonth(bb, x, y, w, h, d, P, true) end))
        sp(6)
        local key = { d.unit == "pct" and _("% read each day") or _("pages read each day"), _("greener: more"), _("outlined: today") }
        if d.finish_t and not d.finished then key[#key + 1] = _("flag: likely finish") end
        if best then key[#key + 1] = T(_("best day %1 (%2)"), dayShort(best.t), amount(d, best.pages)) end
        add(caption(table.concat(key, " · "), cw))
    elseif id == "week" then
        local ts, ls, mon = select(3, weekNumbers(d))
        local fin_week = select(7, weekNumbers(d))
        local chg = ls > 0 and math.floor((ts - ls) / ls * 100 + 0.5) or nil
        add(text(fin_week and T(_("%1 the week you finished"), amount(d, ts)) or T(_("%1 this week"), amount(d, ts)), 26, true, INK, cw))
        local up_s = chg and chg > 200 and T(_("%1× the week before (%2)"), math.floor(ts / ls + 0.5), amount(d, ls))
        add(text(up_s or (chg and (chg >= 0 and T(_("up %1% on last week (%2)"), chg, amount(d, ls)) or T(_("down %1% on last week (%2)"), -chg, amount(d, ls)))
            or _("nothing last week")), 13, false, SUB, cw))
        sp(14)
        add(canvas(cw, px(130), function(bb, x, y, w, h) drawWeek(bb, x, y, w, h, d, P, true) end))
        sp(4)
        add(caption(_("Bars: this week (green: beat the same day last week) · red tick: last week"), cw, 1))
        sp(14)
        add(text(_("The last five weeks"), 14, true, INK))
        sp(6)
        local weeks, vmax = {}, 0.001
        for k = 4, 0, -1 do
            -- test 46 (TK's screenshot: "110.490906331"): pages read only, whole, the
            -- listening as time under the week
            local s, lsec = 0, 0
            for i = 0, 6 do
                local a = d.days[dayKey(mon - k * 7 * 86400 + i * 86400 + 3600)]
                if a then
                    s = s + math.max(0, (a.pages or 0) - (a.lpages or 0))
                    lsec = lsec + (a.lsecs or 0)
                end
            end
            if d.unit ~= "pct" then s = math.floor(s + 0.5) end
            weeks[#weeks + 1] = { s = s, t = mon - k * 7 * 86400, l = lsec }
            vmax = math.max(vmax, s)
        end
        add(canvas(cw, px(96), function(bb, x, y, w, h)
            local gh = h - px(34)
            local slot = w / #weeks
            local bw = math.floor(slot * 0.55)
            for i, wv in ipairs(weeks) do
                local bx = x + math.floor((i - 1) * slot + (slot - bw) / 2)
                local bh = math.floor(wv.s / vmax * (gh - px(14)))
                if wv.s > 0 then roundFill(bb, bx, y + gh - bh, bw, bh, px(3), i == #weeks and P.gold or P.blue) end
                local nt = text(wv.s > 0 and (d.unit == "pct" and pct1(wv.s) or tostring(wv.s)) or "–", 10, true, INK)
                nt:paintTo(bb, bx + math.floor((bw - nt:getSize().w) / 2), y + gh - bh - nt:getSize().h)
                local l = text(dayShort(wv.t), 10, false, SUB)
                l:paintTo(bb, bx + math.floor((bw - l:getSize().w) / 2), y + gh + px(3))
                if (wv.l or 0) >= 60 then
                    local lt2 = text("♪ " .. durS(wv.l), 9, false, SUB)
                    lt2:paintTo(bb, bx + math.floor((bw - lt2:getSize().w) / 2), y + gh + px(3) + l:getSize().h)
                end
            end
            bb:paintRect(x, y + gh, w, 1, MID)
        end))
    elseif id == "pace" then
        add(text(paceWords(d), 26, true, INK, cw))
        local vs = {}
        if d.usual_pph and d.unit ~= "pct" then
            vs[#vs + 1] = (d.pph >= d.usual_pph * 1.05 and _("faster than your usual") or (d.pph <= d.usual_pph * 0.95 and
                _("slower than your usual") or _("about your usual"))) .. " (" .. math.floor(d.usual_pph + 0.5) .. ")"
        end
        if d.rank_faster and d.rank_n then
            vs[#vs + 1] = d.rank_faster * 2 >= d.rank_n and T(_("faster than %1 of your last %2"), d.rank_faster, d.rank_n)
                or T(_("slower than %1 of your last %2"), d.rank_n - d.rank_faster, d.rank_n)
        end
        if #vs > 0 then add(text(table.concat(vs, "  ·  "), 13, false, SUB, cw)) end
        sp(14)
        add(text(_("Each reading day"), 14, true, INK))
        sp(6)
        local list = d.day_list
        local from = math.max(1, #list - 13)
        local vals, vmax = {}, 0.001
        for i = from, #list do
            local v = list[i].secs > 0 and list[i].pages * 3600 / list[i].secs or 0
            vals[#vals + 1] = { v = v, t = list[i].t }
            vmax = math.max(vmax, v)
        end
        if d.usual_pph and d.unit ~= "pct" then vmax = math.max(vmax, d.usual_pph) end
        vmax = vmax * 1.15
        add(canvas(cw, px(130), function(bb, x, y, w, h)
            local gh = h - px(18)
            local slot = w / math.max(#vals, 7)
            local bw = math.floor(slot * 0.6)
            local function Y(v) return y + gh - math.floor(v / vmax * (gh - px(16))) end
            local hi
            for i, v in ipairs(vals) do if not hi or v.v > vals[hi].v then hi = i end end
            for i, v in ipairs(vals) do
                local bx = x + math.floor((i - 1) * slot + (slot - bw) / 2)
                roundFill(bb, bx, Y(v.v), bw, y + gh - Y(v.v), px(3), i == hi and P.red or P.blue)
                local l = text(O.i18n.usub(O.i18n.date("%a", v.t), 2), 10, false, SUB)
                l:paintTo(bb, bx + math.floor((bw - l:getSize().w) / 2), y + gh + px(3))
            end
            bb:paintRect(x, y + gh, w, 1, MID)
            dashed(bb, x, Y(d.pph), x + w, Y(d.pph), px(2), P.gold, px(10), px(6))
            local at = text(T(_("this book %1"), d.unit == "pct" and pct1(d.pph) or math.floor(d.pph + 0.5)), 11, true, INK)
            at:paintTo(bb, x + w - at:getSize().w, Y(d.pph) - at:getSize().h - px(2))
            if d.usual_pph and d.unit ~= "pct" then
                dashed(bb, x, Y(d.usual_pph), x + w, Y(d.usual_pph), 1, P.mid, px(4), px(4))
                text(T(_("your usual %1"), math.floor(d.usual_pph + 0.5)), 11, false, SUB):paintTo(bb, x, Y(d.usual_pph) - px(20))
            end
        end))
        sp(14)
        local per_sit = d.pages / math.max(1, #d.sessions)
        add(trio({
            { d.unit == "pct" and _("1%") or _("A PAGE"), T(_("%1 min"), mpp(d.spp / 60)), _("on average"), P.blue },
            { _("A SITTING"), durS(d.secs / math.max(1, #d.sessions)), T(_("longest %1"), durS(d.longest and d.longest.secs or 0)), P.green },
            { _("A SITTING"), amount(d, per_sit), T(_("%1 sittings"), #d.sessions), P.red },
        }))
        if d.hard and d.easy then
            sp(12)
            local nb = #d.trail.b
            local function pr(i)
                local a = d.trail.lo + (d.trail.hi - d.trail.lo) * (i - 1) / nb
                local b = d.trail.lo + (d.trail.hi - d.trail.lo) * i / nb
                return math.floor(a * 100 + 0.5) .. "–" .. math.floor(b * 100 + 0.5) .. "%"
            end
            add(caption(T(d.unit == "pct" and _("Slowest going %1 of the book (%2 min per 1%), quickest %3 (%4).")
                or _("Slowest going %1 of the book (%2 min a page), quickest %3 (%4)."), pr(d.hard), mpp(d.trail.b[d.hard]),
                pr(d.easy), mpp(d.trail.b[d.easy])), cw))
        end
    elseif id == "reads" then
        local reads = d.reads or {}
        add(text(#reads == 1 and _("Your first read") or T(_("Read %1 times"), #reads), 26, true, INK, cw))
        if #reads > 1 then
            local prev = reads[#reads - 1]
            add(text(T(_("First started %1 · %2 days between the last two"), day(reads[1].start),
                daysBetween(midnight(prev.done_t or prev.last), midnight(reads[#reads].start))), 13, false, SUB, cw))
        end
        sp(12)
        local ords = { _("1st read"), _("2nd read"), _("3rd read") }
        for i, r in ipairs(reads) do
            local nowr = i == #reads and not d.finished
            local fin = r.done_t
            local days = daysBetween(midnight(r.start), midnight(fin or (nowr and d.now or r.last))) + 1
            add(text(ords[i] or T(_("Read %1"), i), 15, true, INK))
            add(text(nowr and T(_("%1 – now · day %2 · %3 so far"), day(r.start), days, math.floor(d.pct * 100 + 0.5) .. "%")
                or (T(_("%1 – %2 · %3 days · %4"), day(r.start), day(fin or r.last), days, durS(r.secs))
                .. (fin and "" or ("  ·  " .. T(_("stopped at %1"), math.floor(r.hi * 100 + 0.5) .. "%")))), 13, false, INK, cw))
            add(canvas(cw, px(16), function(bb, x, y, w)
                roundFill(bb, x, y + px(4), w, px(8), px(4), P.track)
                roundFill(bb, x, y + px(4), math.max(px(8), math.floor(w * (nowr and d.pct or r.hi))), px(8), px(4),
                    fin and P.green or (nowr and P.gold or P.red))
            end))
            sp(8)
        end
        add(caption(_("Green: finished · gold: this read · red: stopped. The other tiles are about this read."), cw, 1))
    elseif id == "moments" then
        local all = moments(d, extra)
        local mdots = { turner = P.green, sitting = P.red, record = P.blue, clicked = P.gold, comeback = P.blue, slog = P.red, words = P.green, hotspot = P.gold,
            xmet = P.blue, xlook = P.red, xtime = P.green, xplace = P.blue, reward = P.gold, glimpse = P.teal or P.blue }
        -- 2.1.23: your reading, then the story (X-Ray), then rewards (ReadMastery)
        local mom = {}
        for _i, m in ipairs(all) do if not m.group then mom[#mom + 1] = m end end
        local groups = { { nil, mom } }
        local story, rewards = {}, {}
        for _i, m in ipairs(all.more or {}) do
            if m.group == "story" then story[#story + 1] = m else rewards[#rewards + 1] = m end
        end
        if #story > 0 or #rewards > 0 then groups[1][1] = _("YOUR READING") end
        if #story > 0 then groups[#groups + 1] = { _("IN THE STORY · X-RAY"), story } end
        if #rewards > 0 then groups[#groups + 1] = { _("REWARDS · READMASTERY"), rewards } end
        local rewards_n = all.more and all.more.rewards_n or 0
        mom = {}
        for gi, gr in ipairs(groups) do
            if gr[1] then mom[#mom + 1] = { head = gr[1], first = gi == 1 } end
            for _i, m in ipairs(gr[2]) do mom[#mom + 1] = m end
        end
        for _i, m in ipairs(mom) do
          if m.head then
            if not m.first then sp(8) end
            add(text(m.head, 11, true, SUB))
            sp(4)
          else
            local t1 = text(m[2], 12, true, SUB)
            local t2 = text(m[3], 15, true, INK, cw - px(16))
            local hh = t1:getSize().h + t2:getSize().h + px(10)
            add(canvas(cw, hh, function(bb, x, y)
                roundFill(bb, x, y + px(4), px(6), hh - px(12), px(3), mdots[m[1]] or P.blue)
                t1:paintTo(bb, x + px(16), y + px(2))
                t2:paintTo(bb, x + px(16), y + t1:getSize().h + px(2))
            end))
          end
        end
        -- 2.1.26 (TK): every ReadMastery reward from this book, and ReadMastery itself
        if rewards_n > 0 and O.XRay and O.XRay.showRewards then
            sp(10)
            local lab = text(T(_("All %1 rewards  ›"), rewards_n), 14, true,
                P.colour and (P.night and PAPER or INK) or PAPER)
            local bw, bh = lab:getSize().w + px(30), lab:getSize().h + px(14)
            local b = canvas(bw, bh, function(bb, x, y)
                roundFill(bb, x, y, bw, bh, math.floor(bh / 2), P.colour and P.gold or P.ink)
                lab:paintTo(bb, x + px(15), y + px(7))
            end)
            add(b)
            if taps then taps[#taps + 1] = { b, function() O.XRay.showRewards(d) end } end
        end
    elseif id == "chapters" then
        local chs = extra and extra.chapters or {}
        local top_c, maxs = nil, 0
        for i, c in ipairs(chs) do if c.secs > maxs then maxs, top_c = c.secs, i end end
        maxs = math.max(maxs, 1)
        local cs = chapterState(chs, d) or { num = {}, n = #chs }
        local cur = cs.cur or 1
        for _i, c in ipairs(chs) do if (c.secs + (c.lsecs or 0)) > maxs then maxs = c.secs + (c.lsecs or 0) end end
        if top_c then
            add(text(T(_("Longest: %1"), chs[top_c].title), 24, true, INK, cw))
            add(text(T(_("%1 over %2 pages · %3 min a page"), durS(chs[top_c].secs), chs[top_c].b - chs[top_c].a + 1,
                mpp(chs[top_c].secs / math.max(1, chs[top_c].pages) / 60)), 13, false, SUB, cw))
        end
        if chs[cur] and not d.finished then
            sp(8)
            local left_p = chs[cur].b - d.page_now
            add(text(T(_("Now in %1 (%2 of %3) · %4 pages, about %5 left"), chs[cur].title, (cs.label and cs.label[cur]) or cs.num[cur] or cur, cs.n, math.max(0, left_p),
                durS(left_p * (d.spp_now or d.spp))), 14, true, INK, cw))
        end
        sp(12)
        -- 2.1.23: who leads each chapter (X-Ray's mentions), beside its time
        local leads = {}
        local sm_ch = O.XRay and select(2, pcall(O.XRay.summary, d, extra))
        if type(sm_ch) == "table" then leads = O.XRay.leads(sm_ch) end
        local rowh = px(22)
        local show_n = math.min(#chs, 30)
        local first_i = math.max(1, math.min(cur - 10, #chs - show_n + 1))
        local lab_w = math.floor(cw * 0.36)
        add(canvas(cw, show_n * rowh, function(bb, x, y, w)
            for k = 0, show_n - 1 do
                local i = first_i + k
                local c = chs[i]
                local ry = y + k * rowh
                text(c.title, 11, i == cur or c.part, (c.secs > 0 or (c.lsecs or 0) > 0 or c.part) and INK or SUB, lab_w - px(8)):paintTo(bb, x, ry + px(2))
                local bw = math.floor((w - lab_w - px(80)) * c.secs / maxs)
                local lw = math.floor((w - lab_w - px(80)) * (c.lsecs or 0) / maxs)
                local heading = c.part and c.secs < 60 and (c.lsecs or 0) < 60 -- a part's heading: no bar
                if heading then
                    fill(bb, x + lab_w, ry + math.floor(rowh / 2), w - lab_w - px(20), 1, P.track or grey(MID))
                elseif (c.lsecs or 0) >= 60 then
                    -- test 43 (TK Dec 19: 'for chapters, shouldnt it show listed to?')
                    local lk = listenColour(P)
                    if bw > 0 then roundFill(bb, x + lab_w, ry + px(4), bw, rowh - px(9), px(3), i == top_c and P.red or P.blue) end
                    local lx = x + lab_w + bw
                    hatch(bb, lx, ry + px(4), math.max(px(3), lw), rowh - px(9), lk)
                    bb:paintBorder(lx, ry + px(4), math.max(px(3), lw), rowh - px(9), 1, lk.v)
                    local said = c.secs >= 60 and T(_("%1 · %2 listened"), durS(c.secs), durS(c.lsecs)) or T(_("%1 listened"), durS(c.lsecs))
                    text(said, 10, false, INK, w - lab_w - bw - lw - px(10)):paintTo(bb, lx + math.max(px(3), lw) + px(6), ry + px(3))
                elseif c.secs > 0 then
                    roundFill(bb, x + lab_w, ry + px(4), math.max(px(3), bw), rowh - px(9), px(3), i == top_c and P.red or P.blue)
                    local lead = leads[i]
                    text(durS(c.secs) .. (lead and ("  ·  " .. lead.name) or ""), 10, i == top_c, INK, w - lab_w - bw - px(10))
                        :paintTo(bb, x + lab_w + bw + px(6), ry + px(3))
                else
                    text(c.a > d.page_now and _("ahead") or _("not read here"), 10, false, SUB):paintTo(bb, x + lab_w, ry + px(3))
                end
                if i == cur and not d.finished then disc(bb, x + w - px(8), ry + math.floor(rowh / 2), px(5), P.gold) end
            end
        end))
        sp(6)
        add(caption(next(leads) and _("Your time in each chapter, and who comes up most in it (X-Ray) · ♪ outline: listened · gold dot: where you are.")
            or _("Your time in each chapter · ♪ outline: listened · gold dot: where you are. Chapters are saved when you close the book."), cw))
    elseif id == "returns" then
        -- 2.2.18 (TK, m86a): Return Patterns, from KOReader's statistics (no new tracking)
        local rt = d.returns or {}
        local p1 = rt.passages and rt.passages[1]
        local function pages(pp) return pp.a == pp.b and T(_("p. %1"), pp.a) or T(_("pp. %1–%2"), pp.a, pp.b) end
        local function sits(k) return k == 1 and _("1 sitting") or T(_("%1 sittings"), k) end
        add(caption(_("Where you went back to in this book. A return counts when you'd read past a page, came back in a later sitting and read there (30 seconds, or 2 pages). It shows where your attention went, not why."), cw, 4))
        sp(10)
        -- test 43 (TK's pick, Dec 19): the two headlines side by side
        do
            local half = math.floor((cw - px(16)) / 2)
            local l1 = text(_("MOST REVISITED"), 11, true, SUB, half)
            local v1 = p1 and text(pages(p1), 22, true, INK, half) or nil
            local s1 = p1 and text(sits(p1.n), 12, false, SUB, half) or nil
            local l2 = text(_("PAGES READ AGAIN"), 11, true, SUB, half)
            local v2 = text(rt.n_passages == 1 and T(_("%1 in 1 passage"), rt.pages or 0) or T(_("%1 in %2 passages"), rt.pages or 0, rt.n_passages or 0), 18, true, INK, half)
            local hh = l1:getSize().h + (v1 and v1:getSize().h or v2:getSize().h) + (s1 and s1:getSize().h or 0) + px(4)
            add(canvas(cw, hh, function(bb, x, y)
                l1:paintTo(bb, x, y)
                if v1 then v1:paintTo(bb, x, y + l1:getSize().h) s1:paintTo(bb, x, y + l1:getSize().h + v1:getSize().h) end
                l2:paintTo(bb, x + half + px(16), y)
                v2:paintTo(bb, x + half + px(16), y + l2:getSize().h)
            end))
            sp(8)
        end
        if rt.restart then
            sp(8)
            add(text(_("MOST COMMON RESTART"), 11, true, SUB))
            add(text(T(_("p. %1 after a break · %2 times"), rt.restart.p, rt.restart.n), 16, true, INK, cw))
        end
        if rt.passages and #rt.passages > 1 then
            sp(10)
            add(text(_("PASSAGES YOU WENT BACK TO"), 11, true, SUB))
            for i = 1, math.min(6, #rt.passages) do
                add(text(pages(rt.passages[i]) .. "  ·  " .. sits(rt.passages[i].n), 13, i == 1, INK, cw))
            end
        end
        local q = rt.quarters
        if q then
            local qmax, qi = 0, 1
            for k = 1, 4 do if q[k] > qmax then qmax, qi = q[k], k end end
            sp(10)
            add(text(_("WHICH PART OF THE BOOK"), 11, true, SUB))
            local QN = { _("first quarter"), _("second quarter"), _("third quarter"), _("last quarter") }
            local rowh = px(22)
            add(canvas(cw, 4 * rowh, function(bb, x, y, w)
                for k = 1, 4 do
                    local ry = y + (k - 1) * rowh
                    text(QN[k], 12, k == qi, INK, px(150)):paintTo(bb, x, ry + px(2))
                    local bw = qmax > 0 and math.floor((w - px(260)) * q[k] / qmax) or 0
                    roundFill(bb, x + px(160), ry + px(5), math.max(px(3), bw), rowh - px(10), px(3), k == qi and P.gold or P.blue)
                    text(q[k] == 1 and _("1 page re-read") or T(_("%1 pages re-read"), q[k]), 11, false, SUB):paintTo(bb, x + px(168) + bw, ry + px(3))
                end
            end))
        end
        if rt.sits and #rt.sits > 0 then
            sp(10)
            add(text(T(_("YOUR %1 SITTINGS"), #rt.sits), 11, true, SUB))
            local ns = #rt.sits
            local per = math.max(1, math.min(ns, 40))
            local rows_n = math.ceil(ns / per)
            local cell = math.floor(cw / per)
            add(canvas(cw, rows_n * (math.min(cell, px(16)) + px(4)), function(bb, x, y)
                local sz = math.min(cell - px(2), px(14))
                for i = 1, ns do
                    local cx2 = x + ((i - 1) % per) * cell
                    local cy2 = y + math.floor((i - 1) / per) * (sz + px(6))
                    roundFill(bb, cx2, cy2, sz, sz, px(3), rt.sits[i] and P.gold or P.track)
                end
            end))
            add(caption((rt.away or 0) >= 86400 and T(_("gold: a sitting with a return · longest away before one: %1"),
                math.floor(rt.away / 86400 + 0.5) == 1 and _("1 day") or T(_("%1 days"), math.floor(rt.away / 86400 + 0.5)))
                or _("gold: a sitting with a return"), cw, 2))
        end
    elseif id == "back" then
        local list = d.returned or {}
        -- 2.1.23: who's on each page (X-Ray)
        local sm_back = O.XRay and select(2, pcall(O.XRay.summary, d, extra))
        if type(sm_back) ~= "table" then sm_back = nil end
        local r1 = list[1]
        if r1 then
            add(text(T(_("Page %1, %2 times"), r1.p, r1.visits), 26, true, INK, cw))
            add(text(T(_("%1 there in all · %2 of the book"), durS(r1.secs), math.floor(r1.p / d.total * 100 + 0.5) .. "%"), 13, false, SUB, cw))
        end
        sp(14)
        local rowh = px(30)
        local maxv = r1 and math.min(r1.visits, 10) or 1
        add(canvas(cw, #list * rowh, function(bb, x, y, w)
            for i, r in ipairs(list) do
                local ry = y + (i - 1) * rowh
                text(T(_("p. %1"), r.p), 14, true, INK):paintTo(bb, x, ry + px(3))
                local x0 = x + px(90)
                for k = 1, math.min(r.visits, 10) do disc(bb, x0 + (k - 1) * px(20) + px(7), ry + math.floor(rowh / 2), px(7), i == 1 and P.red or P.gold) end
                local who = sm_back and O.XRay.onPage(sm_back, r.p) or {}
                local note = T(_("%1 times · %2"), r.visits, durS(r.secs)) .. (#who > 0 and ("  ·  " .. table.concat(who, ", ", 1, math.min(2, #who))) or "")
                text(note, 12, false, SUB, w - px(150) - (x0 - x) - maxv * px(20) - px(16)):paintTo(bb, x0 + maxv * px(20) + px(12), ry + px(5))
                local bw = px(140)
                local tx = x + w - bw
                bb:paintRect(tx, ry + math.floor(rowh / 2), bw, 1, MID)
                disc(bb, tx + math.floor(bw * r.p / d.total), ry + math.floor(rowh / 2), px(4), P.ink)
            end
        end))
        sp(6)
        add(caption(_("A dot for each sitting that came back to the page · right: where it is in the book"), cw))
    elseif id == "xray" then
        local xr = extra and extra.xray or { people = {}, places = {}, met_people = 0, met_places = 0, known = 0 }
        local p1 = xr.people[1]
        add(text(p1 and T(_("Most with %1: %2"), p1.name, durS(p1.secs)) or _("Who you spent time with"), 24, true, INK, cw))
        add(text(T(_("You've met %1 people and %2 places so far (up to your page)"), xr.met_people, xr.met_places), 13, false, SUB, cw))
        sp(12)
        local ppl = {}
        for i = 1, math.min(8, #xr.people) do ppl[i] = xr.people[i] end
        local cols = { P.red, P.blue, P.green, P.gold }
        local rowh = px(24)
        add(canvas(cw, #ppl * rowh, function(bb, x, y, w)
            for i, pp in ipairs(ppl) do
                local ry = y + (i - 1) * rowh
                text(pp.name, 13, i == 1, INK, px(150)):paintTo(bb, x, ry + px(2))
                local bw = math.floor((w - px(240)) * pp.secs / p1.secs)
                roundFill(bb, x + px(160), ry + px(5), math.max(px(3), bw), rowh - px(10), px(3), cols[(i - 1) % 4 + 1])
                text(durS(pp.secs), 11, true, INK):paintTo(bb, x + px(166) + bw, ry + px(3))
            end
        end))
        if #xr.places > 0 then
            sp(10)
            local pl = {}
            for i = 1, math.min(4, #xr.places) do pl[i] = xr.places[i].name .. " " .. durS(xr.places[i].secs) end
            add(text(T(_("Where the book took you: %1"), table.concat(pl, " · ")), 13, true, INK, cw))
        end
        sp(6)
        add(caption(p1 and _("Your reading time on the pages each one is mentioned on, from X-Ray's lists, up to your page.")
            or _("X-Ray hasn't found mentions yet: open a character's mentions in X-Ray and they show up here."), cw))
    elseif id == "habits" then
        local hb = habits(d)
        local tot = math.max(1, #d.sessions)
        add(text(_("Quick dips or deep dives"), 15, true, INK))
        sp(6)
        add(canvas(cw, px(46), function(bb, x, y, w)
            local segs = { { hb.dips, P.blue, _("under 10m") }, { hb.mids, P.green, _("10–30m") }, { hb.dives, P.red, _("30m+") } }
            local xx = x
            for _i, sg in ipairs(segs) do
                local sw2 = math.floor(w * sg[1] / tot)
                if sw2 > 0 then
                    fill(bb, xx, y, sw2, px(18), sg[2])
                    xx = xx + sw2
                end
            end
            -- 2.1.25 (TK: cut off): the counts as a key under the bar, one after another,
            -- not under each piece (a thin last piece ran its words off the edge)
            local lx = x
            for k = 1, #segs do local sg = segs[k]
                if sg[1] > 0 then
                    local t = text(T(_("%1 %2"), sg[1], sg[3]), 11, true, INK)
                    disc(bb, lx + px(5), y + px(22) + math.floor(t:getSize().h / 2), px(5), sg[2])
                    t:paintTo(bb, lx + px(14), y + px(22))
                    lx = lx + px(14) + t:getSize().w + px(18)
                end
            end
        end))
        sp(10)
        if hb.best and hb.worst and hb.best[1] ~= hb.worst[1] and d.unit ~= "pct" then
            add(text(T(_("Quickest in the %1: %2 pages an hour (%3 in the %4)"), hb.best[1], math.floor(hb.best[2] + 0.5),
                math.floor(hb.worst[2] + 0.5), hb.worst[1]), 14, true, INK, cw))
            sp(6)
        end
        add(text(T(_("Weekdays %1 · weekends %2"), durS(hb.weekday), durS(hb.weekend)) .. "  ·  "
            .. (hb.weekend > hb.weekday and _("a weekend book") or _("a weekday book")), 14, true, INK, cw))
        sp(6)
        add(text(hb.late == 0 and _("Never past 11 PM") or (hb.late == 1 and _("Read past 11 PM once") or T(_("Read past 11 PM %1 times"), hb.late)), 14, true, INK, cw))
        if d.when then
            sp(6)
            add(text(T(_("Mostly in the %1, around %2"), d.when, hour12(d.peak)), 14, true, INK, cw))
        end
        -- 2.2.18 (TK, m88): the day in 24 hours, the 3 hours you read most, the weekday, the usual sitting
        local hrs = d.hours or {}
        local hmax = 0
        for k = 1, 24 do hmax = math.max(hmax, hrs[k] or 0) end
        if hmax > 0 then
            sp(12)
            add(text(_("YOUR DAY, HOUR BY HOUR"), 11, true, SUB))
            sp(4)
            add(canvas(cw, px(58), function(bb, x, y, w)
                local slot = w / 24
                for k = 0, 23 do
                    local v = hrs[k + 1] or 0
                    local bh2 = v > 0 and math.max(px(3), math.floor(px(36) * v / hmax)) or px(2)
                    local inside = hb.most and ((k - hb.most) % 24) < 3
                    fill(bb, x + math.floor(k * slot) + 1, y + px(38) - bh2, math.max(1, math.floor(slot) - 2), bh2,
                        v > 0 and (inside and P.gold or P.green) or P.track)
                end
                for _i, k in ipairs({ 0, 6, 12, 18 }) do
                    text(hour12(k), 9, false, SUB):paintTo(bb, x + math.floor(k * slot), y + px(42))
                end
            end))
        end
        if hb.most then sp(6) add(text(T(_("Most active: %1"), hourRange(hb.most)), 14, true, INK, cw)) end
        if hb.wd then sp(6) add(text(T(_("Favourite day: %1"), WD_PLURAL[hb.wd]), 14, true, INK, cw)) end
        if hb.sit then sp(6) add(text(T(_("Typical sitting: %1"), durS(hb.sit)), 14, true, INK, cw)) end
        sp(10)
        add(caption(_("A sitting ends after 10 minutes without a page turn. Quick dips are under 10 minutes. Most active: the 3 hours with the most reading time; gold in the strip."), cw, 3))
        if d.longer_than and d.others_n then
            sp(10)
            add(text(T(_("Longer than %1 of your last %2 books"), d.longer_than, d.others_n), 13, false, SUB, cw))
        end
    end
    return g
end

local ctx -- the page's book (2.1.10): { rec, kobo = this Kobo's data, on_back, close_all }

Stats.pluginOn = pluginOn
-- 2.2.5: for a book's newer Stats cards (orbitshelf_bookcards.lua)
Stats._annotations = annotations
-- 2.1.23: a book's numbers and chapters for the X-Ray popup opened from More or a chip
function Stats.xrayFor(rec, path, pct)
    -- where you are: what the book's own settings say (so nothing past it shows)
    if not pct and type(path) == "string" then
        pcall(function()
            local DS = require("docsettings")
            if DS.hasSidecarFile and not DS:hasSidecarFile(path) then return end
            pct = tonumber(DS:open(path):readSetting("percent_finished"))
        end)
    end
    if not pct and rec and tonumber(rec.bookorbit_pct) then pct = tonumber(rec.bookorbit_pct) end
    local d = Stats.forBook(rec, path, pct)
    if not d then return nil end
    local ex = { chapters = (select(2, pcall(chapters, d))) }
    if type(ex.chapters) ~= "table" then ex.chapters = nil end
    return d, ex
end

local card_shown -- 2.1.20: a tile's card, a popup over the page
local function closeCard(refresh)
    if not card_shown then return end
    local c = card_shown
    card_shown = nil
    UIManager:close(c, refresh ~= false and (O.flash and O.flash("stats_change") or "full") or nil, refresh ~= false and c.frame_dimen or nil)
end
-- test 45 (Board 140, TK's log: KOReader 146 → 277 MB after Stats): a few seconds after the
-- stats page closes (and isn't back), what was built for it is let go and the memory handed
-- back to the Kobo; once, not repeating; skipped while a save or a delete runs
local after_close_fn
local function afterClose()
    if after_close_fn then UIManager:unschedule(after_close_fn) end
    after_close_fn = function()
        after_close_fn = nil
        if shown or card_shown then return end
        if (O.Genres and O.Genres.running) or O.offline_deleting or O._shelves_writing or O._splitting then return end
        pcall(Stats.forget)
        if O.trimMemory then pcall(O.trimMemory, "stats closed") end
    end
    UIManager:scheduleIn(4, after_close_fn)
end

local function closePage(refresh)
    closeCard(false)
    if not shown then return end
    local p = shown
    shown, ctx = nil, nil
    afterClose()
    UIManager:close(p, refresh ~= false and (O.flash and O.flash("stats") or "full") or nil)
    local cb = on_closed
    on_closed = nil
    if cb and refresh ~= false then cb() end
end

function Stats.isShown() return shown ~= nil end
function Stats.close(refresh) closePage(refresh) end
-- 2.1.14: a book opening (a highlight, X-Ray) closes the page
function Stats.closeForBook() if shown then closePage(false) end end

-- ---- This Kobo | BookOrbit (2.1.10) -----------------------------------------------------

local render -- below

local function canBookOrbit(rec)
    if O.boActive and not O.boActive() then return false end
    return tonumber(rec and rec.bookorbit_id) ~= nil and type(O.boApiClient) == "function"
        and type(O.Collections) == "table" and type(O.Collections.get) == "function"
end

local function orbitKey(rec) return "orbit:" .. tonumber(rec.bookorbit_id) end

-- 2.2.1 (TK): Books › Reading Stats Source: only this device, only BookOrbit, or Both (as
-- before: a switch to go back and forth). Only what's picked shows.
local function mode()
    -- 2.2.7 (TK): Use BookOrbit off (or no BookOrbit): this device only, no switch
    if O.boActive and not O.boActive() then return "device" end
    -- test 42 (Board 95, TK Dec 18: one Stats page): Reading Stats Source and the switch are
    -- gone; this device's reading with BookOrbit's listening (and other devices) merged in
    return "merged"
end
Stats.mode = mode

local function orbitSaved(rec)
    if O.boActive and not O.boActive() then return nil end
    local st = openStore()
    local f = st and st:readSetting(orbitKey(rec))
    -- 2.2.18: BookOrbit's saved facts from 2.2.17 (v3) still count (Save All Stats For Offline
    -- keeps working offline); only the Kobo's own are worked out again
    return (type(f) == "table" and (f.v == FACTS_V or (f.v or 0) >= 3) and f.unit == "pct") and f or nil
end
Stats._orbitSaved = orbitSaved

-- test 42 (Board 95, m100j3): this device's facts with BookOrbit's sessions that aren't this
-- device's own: listening (audiobook, read-aloud) and reading on other devices. A BookOrbit
-- session that overlaps one of this device's sittings (give or take 2 min) is this device's
-- own sent up, and is left out, so nothing counts twice. Listening adds to the days, the
-- week and the ring (striped), never to the pace. A copy: the saved facts aren't changed.
local LISTEN_KINDS = { listen = true, listening = true, tts = true, audio = true, audiobook = true }
local function ownSource(src)
    if type(src) ~= "string" then return false end
    local l = src:lower()
    if l == "koreader" or l == "kobo" then return true end
    local dn = O.deviceName and O.deviceName()
    return type(dn) == "string" and l == dn:lower()
end
function Stats.mergeFacts(f, fo)
    if type(f) ~= "table" or type(fo) ~= "table" or f.unit == "pct" or type(fo.sessions) ~= "table" then return f end
    local total = tonumber(f.total) or 0
    if total <= 0 then return f end
    local wins = {}
    for _i, se in ipairs(f.sessions or {}) do wins[#wins + 1] = { se.start - 120, se.stop + 120 } end
    local function overlaps(a, b)
        for i = 1, #wins do if a < wins[i][2] and b > wins[i][1] then return true end end
        return false
    end
    local add = {}
    for _i, s in ipairs(fo.sessions) do
        local kind = type(s.kind) == "string" and s.kind:lower() or "read"
        local listen = LISTEN_KINDS[kind] or false
        if s.start and s.stop and (s.secs or 0) >= 60 and not overlaps(s.start, s.stop)
                and (listen or not ownSource(s.source)) then
            add[#add + 1] = { s = s, listen = listen }
        end
    end
    if #add == 0 then return f end
    local g = {}
    for k, v in pairs(f) do g[k] = v end
    local by = {}
    g.days = {}
    for _i, dd in ipairs(f.days or {}) do
        local c = {}
        for k, v in pairs(dd) do c[k] = v end
        g.days[#g.days + 1] = c
        by[dayKey(dd.t)] = c
    end
    g.sessions = {}
    for _i, se in ipairs(f.sessions or {}) do g.sessions[#g.sessions + 1] = se end
    g.hours = {}
    for h = 1, 24 do g.hours[h] = (f.hours and f.hours[h]) or 0 end
    g.listen_secs, g.other_secs, g.listen_pct, g.listen_days = 0, 0, 0, 0
    local ldays = {}
    for _i, a in ipairs(add) do
        local s = a.s
        local pages = math.max(0, (tonumber(s.pages) or 0) * total / 100)
        local k = dayKey(s.start)
        local dd = by[k]
        if not dd then
            dd = { t = midnight(s.start), secs = 0, pages = 0, reached = 0 }
            by[k] = dd
            g.days[#g.days + 1] = dd
        end
        dd.secs, dd.pages = dd.secs + s.secs, dd.pages + pages
        if a.listen then
            dd.lsecs, dd.lpages = (dd.lsecs or 0) + s.secs, (dd.lpages or 0) + pages
            g.listen_secs = g.listen_secs + s.secs
            if s.pos and s.pos > g.listen_pct then g.listen_pct = s.pos end
            if not ldays[k] then ldays[k] = true g.listen_days = g.listen_days + 1 end
        else
            -- read on another device: counts as reading (pace too)
            g.other_secs = g.other_secs + s.secs
            g.secs, g.pages = (g.secs or 0) + s.secs, (g.pages or 0) + pages
        end
        local hr = tonumber(os.date("%H", s.start)) or 0
        g.hours[hr + 1] = g.hours[hr + 1] + s.secs
        g.sessions[#g.sessions + 1] = { start = s.start, stop = s.stop, secs = s.secs, pages = pages,
            pos = s.pos, kind = a.listen and "listen" or "read", source = s.source, bo = true,
            from_p = s.pos and math.max(0, s.pos - (tonumber(s.pages) or 0) / 100) or nil }
        if s.start < (g.first or s.start) then g.first = s.start end
        if s.stop > (g.last or 0) then g.last = s.stop end
    end
    table.sort(g.days, function(x, y) return x.t < y.t end)
    table.sort(g.sessions, function(x, y) return x.start < y.start end)
    g.merged_at = fo.fetched
    g.kobo_reached = f.reached -- test 43: how far reading on this Kobo got (the merged % can be further)
    return g
end
-- the saved BookOrbit facts for this book merged in (nothing when BookOrbit's off or not saved)
function Stats.mergeIn(f, rec)
    if mode() ~= "merged" or not canBookOrbit(rec) then return f end
    local fo = orbitSaved(rec)
    if not fo then return f end
    local ok, g = pcall(Stats.mergeFacts, f, fo)
    if not ok then O.logger.warn(O.TAG, "Reading Stats merge:", tostring(g)) return f end
    if g ~= f and O.cfg and O.cfg.diagnostics then
        O.logger.info(O.TAG, string.format("diag: stats merged: +%ds listened (%d days), +%ds read elsewhere",
            g.listen_secs or 0, g.listen_days or 0, g.other_secs or 0))
    end
    return g
end

local function orbitData(f)
    local d = Stats.derive(f, { pct = f.reached, finished = ctx and ctx.kobo and ctx.kobo.finished or nil })
    d.extras = {} -- highlights, bookmarks, X-Ray and Glimpse are this Kobo's
    return d
end

-- every session for the book (100 a page, at most 10 pages), then the facts, saved
local function fetchOrbit(rec, done, label)
    local id = tonumber(rec.bookorbit_id)
    local client = O.boApiClient()
    if not client then return done(nil, "BookOrbit isn't signed in") end
    local items, page = {}, 1
    local function one()
        local started = O.Collections.get(client, label or _("Loading BookOrbit's sessions…"),
            "/books/" .. id .. "/sessions?page=" .. page .. "&pageSize=100&sortBy=startedAt&sortDir=asc", function(body, err)
                if type(body) ~= "table" or type(body.items) ~= "table" then return done(nil, err) end
                for _i, it in ipairs(body.items) do items[#items + 1] = it end
                local total = tonumber(body.total) or #items
                if #items < total and #body.items > 0 and page < 10 then page = page + 1 return one() end
                local f = Stats.boFacts(items)
                if f then
                    f.fetched = os.time()
                    pcall(saveFacts, orbitKey(rec), f, nil)
                end
                if O.cfg and O.cfg.diagnostics then
                    O.logger.info(O.TAG, "BookOrbit stats: book", id, #items, "sessions",
                        f and ("-> saved for offline (" .. tostring(type(f.days) == "table" and #f.days or "?") .. " days)") or "-> nothing to show")
                end
                done(f, f == nil and _("no reading sessions for this book") or nil)
            end)
        if not started then done(nil, "BookOrbit isn't installed") end
    end
    one()
end

-- 2.2.12 (TK, WTS 114): the same, quietly in a background worker (no message, the screen
-- isn't held up), for a saved copy that's being refreshed. done(facts or nil); nil when it
-- can't run (no Wi-Fi, no key, failed): the saved copy stays.
local ORBIT_FRESH = 3600 -- a saved book's BookOrbit stats are looked up again after an hour
local refreshing_orbit = {}
local function fetchOrbitQuiet(rec, done)
    local id = tonumber(rec and rec.bookorbit_id)
    local client = id and O.boApiClient and O.boApiClient()
    local key = client and O.Collections and O.Collections.quietKey and O.Collections.quietKey(client)
    if not (key and type(O.runWorker) == "function" and type(O.isWifiOn) == "function" and O.isWifiOn())
            or refreshing_orbit[id] then
        return done(nil)
    end
    refreshing_orbit[id] = true
    local t0 = os.time()
    O.runWorker(client, function()
        local items = {}
        for page = 1, 10 do
            local body = client:requestBlocking("GET", "/books/" .. id .. "/sessions?page=" .. page
                .. "&pageSize=100&sortBy=startedAt&sortDir=asc", nil, { ["Authorization"] = "Bearer " .. key })
            if type(body) ~= "table" or type(body.items) ~= "table" then return nil end
            for k = 1, #body.items do items[#items + 1] = body.items[k] end
            if #body.items == 0 or #items >= (tonumber(body.total) or #items) then break end
        end
        return { f = Stats.boFacts(items), n = #items }
    end, function(res)
        refreshing_orbit[id] = nil
        local f = type(res) == "table" and res.f or nil
        if f then
            f.fetched = os.time()
            pcall(saveFacts, orbitKey(rec), f, nil)
        end
        if O.cfg and O.cfg.diagnostics then
            O.logger.info(O.TAG, "BookOrbit stats: book", id, "refreshed in the background:",
                type(res) == "table" and (tostring(res.n) .. " sessions") or "failed", "in", os.time() - t0, "s")
        end
        done(f)
    end, 60)
end

-- a saved copy: shown at once; looked up again in the background when it's over an hour old,
-- and the page drawn again only if something changed (still this book, BookOrbit's side)
local function orbitThenRefresh(rec, f)
    local d0 = orbitData(f)
    render(d0, "bookorbit")
    if os.time() - (tonumber(f.fetched) or 0) <= ORBIT_FRESH then return end
    fetchOrbitQuiet(rec, function(f2)
        -- only if the page still shows that (not another book, side, card or All Time)
        if not (f2 and ctx and ctx.shown_d == d0 and not card_shown) then return end
        local same = (tonumber(f2.secs) or -1) == (tonumber(f.secs) or -2)
            and #(type(f2.days) == "table" and f2.days or {}) == #(type(f.days) == "table" and f.days or {})
            and tonumber(f2.reached) == tonumber(f.reached)
        if not same then render(orbitData(f2), "bookorbit") end
    end)
end

-- 2.1.33 (TK): Settings › BookOrbit Account › Save All Stats For Offline. Only by hand:
-- every book you've read in BookOrbit (its sessions) and your years, fetched now with
-- Wi-Fi on and saved, so the stats open offline without being looked at first.
-- done(books_saved, years_saved, err)
function Stats.saveAllOffline(done)
    done = done or function() end
    if not (type(O.isWifiOn) == "function" and O.isWifiOn()) then return done(nil, nil, _("Turn Wi-Fi on first.")) end
    if type(O.boApiClient) ~= "function" or not O.boApiClient() then return done(nil, nil, _("BookOrbit isn't signed in.")) end
    local okG, books = pcall(function() return O.Genres and O.Genres.library() end)
    local recs = {}
    -- 2.2.18 test 29: a list on disk: the books you've read picked by its catalog, only those read
    if okG and O.Store and O.Store.isView(books) then
        local places = {}
        local READ = { read = true, skimmed = true, reading = true, rereading = true, on_hold = true, abandoned = true }
        books:lines(function(b)
            if b.last or (b.pct or 0) > 0 or READ[tostring(b.status or ""):lower()] then places[#places + 1] = b.pos end
        end)
        books = books:records(places, true)
    end
    for _i, r in ipairs(okG and type(books) == "table" and books or {}) do
        if type(r) == "table" and canBookOrbit(r) and (r.last_read_time or (tonumber(r.bookorbit_pct) or 0) > 0
                or ({ read = true, skimmed = true, reading = true, rereading = true, on_hold = true,
                    abandoned = true })[tostring(r.bookorbit_status or ""):lower()]) then
            recs[#recs + 1] = r
        end
    end
    local saved, years, i = 0, 0, 0
    local R = rings()
    local function nextYear(y, left)
        if not (R and R.fetchYear) or left == 0 then return done(saved, years) end
        local ok = pcall(R.fetchYear, y, function(Y, err)
            if err == "cancelled" then return done(saved, years, err) end
            if Y and ((Y.total or 0) > 0 or #(Y.books or {}) > 0) then
                years = years + 1
                return nextYear(y - 1, left - 1)
            end
            done(saved, years)
        end, T(_("Saving your years for offline… %1"), y))
        if not ok then done(saved, years) end
    end
    local function nextBook()
        i = i + 1
        if i > #recs then return nextYear(tonumber(os.date("%Y")), 6) end
        fetchOrbit(recs[i], function(f, err)
            if f then saved = saved + 1 end
            if err == "cancelled" then return done(saved, years, err) end
            nextBook()
        end, T(_("Saving stats for offline… %1 of %2"), i, #recs))
    end
    nextBook()
end

-- 2.2.8 (TK, rows 96 / m22f): the books just downloaded with Bulk Download's tick: their
-- BookOrbit stats saved for offline (the same as Save All Stats For Offline, these books only).
-- done(saved)
function Stats.saveOfflineFor(recs, done)
    done = done or function() end
    if not (type(O.isWifiOn) == "function" and O.isWifiOn()) then return done(0) end
    if type(O.boApiClient) ~= "function" or not O.boApiClient() then return done(0) end
    local saved, i = 0, 0
    local function nextBook()
        i = i + 1
        if i > #recs then return done(saved) end
        if not canBookOrbit(recs[i]) then return nextBook() end
        fetchOrbit(recs[i], function(f, err)
            if f then saved = saved + 1 end
            if err == "cancelled" then return done(saved) end
            nextBook()
        end, T(_("Saving stats for offline… %1 of %2"), i, #recs))
    end
    nextBook()
end

-- the switch: This Kobo, or BookOrbit (fetched now; the last fetch if that fails)
local function pick(src)
    if not ctx then return end
    ctx.wake = nil -- 2.1.30: picked by hand
    if src == "kobo" then
        -- 2.1.17: a book that was never read on this Kobo has only BookOrbit's side
        if not ctx.kobo then
            UIManager:show(W("infomessage"):new{ text = T(_("No reading on %1 for this book yet: only BookOrbit's."), O.deviceName()), timeout = 3 })
            return
        end
        O.cfg.stats_source = "kobo"
        pcall(O.saveConfig)
        return render(ctx.kobo, "kobo")
    end
    if stillLoading() then return end
    -- 2.2.12 (WTS 114): a saved copy shows at once (refreshed in the background if old)
    local saved_f = orbitSaved(ctx.rec)
    if saved_f then
        O.cfg.stats_source = "bookorbit"
        pcall(O.saveConfig)
        return orbitThenRefresh(ctx.rec, saved_f)
    end
    loading_bo = true
    fetchOrbit(ctx.rec, function(f, err)
        loading_bo = false
        if not ctx then return end
        f = f or orbitSaved(ctx.rec)
        if not f then
            UIManager:show(W("infomessage"):new{ text = T(_("Couldn't load BookOrbit's reading sessions for this book:\n%1"),
                tostring(err or "?")), timeout = 4 })
            return
        end
        O.cfg.stats_source = "bookorbit"
        pcall(O.saveConfig)
        render(orbitData(f), "bookorbit")
    end)
end

-- 2.1.13: Your Year (all books) on this side: This Kobo from its statistics, BookOrbit
-- from the server (saved; fetched again after 30 minutes with Wi-Fi on)
function Stats.openYear(d, src, y, ysrc)
    local R = rings()
    if not (ctx and R) then return end
    -- 2.2.1 (TK): with Both, Your Year keeps its own side (picked on the year's page)
    if not ysrc then
        local m = mode()
        ysrc = (m == "device" and "kobo") or (m == "bookorbit" and "bookorbit")
            or ((O.cfg.year_source == "kobo" or O.cfg.year_source == "bookorbit") and O.cfg.year_source) or src
    end
    local function show(Y, err)
        if not ctx then return end
        if not Y then
            UIManager:show(W("infomessage"):new{ text = ysrc == "bookorbit"
                and T(_("Couldn't load your year from BookOrbit:\n%1"), tostring(err or "?"))
                or T(_("No reading in %1 on %2."), y, O.deviceName()), timeout = 4 })
            return
        end
        ctx.year = Y
        render(d, src, "year")
    end
    local ok, err = pcall(R.loadYear, ysrc == "bookorbit" and "bookorbit" or "kobo", y, show)
    if not ok then O.logger.warn(O.TAG, "Your Year:", tostring(err)) end
end

-- 2.1.28 (TK): All Time (all your reading) on this side; the side picked last time
local function allBookOrbit()
    if O.boActive and not O.boActive() then return false end
    if type(O.boApiClient) ~= "function" or type(O.Collections) ~= "table"
        or type(O.Collections.get) ~= "function" then return false end
    local R = rings()
    if R and R.yearSaved("bookorbit", tonumber(os.date("%Y"))) then return true end
    return type(O.isWifiOn) == "function" and O.isWifiOn() and O.boApiClient() ~= nil
end

function Stats.showAll(src)
    if not ctx then return end
    local okA, AT = pcall(require, "orbitshelf_alltime")
    if not okA then O.logger.warn(O.TAG, "All Time:", tostring(AT)) return end
    -- test 42 (Board 95): this device's, with BookOrbit's listening merged in (BookOrbit's own
    -- only when this device has no reading at all)
    if mode() == "device" or not src then src = "kobo" end
    ctx.all = ctx.all or {}
    local function go(A, err)
        if not ctx then return end
        if not A and src == "kobo" and mode() == "merged" and not ctx.all_tried_bo and allBookOrbit() then
            ctx.all_tried_bo = true
            return Stats.showAll("bookorbit")
        end
        if not A then
            UIManager:show(W("infomessage"):new{ text = src == "bookorbit"
                and T(_("Couldn't load your reading from BookOrbit:\n%1"), tostring(err or "?"))
                or T(_("No reading on %1 yet."), O.deviceName()), timeout = 4 })
            if not shown then ctx = nil end
            return
        end
        -- test 42 (m100k): this year's listening from BookOrbit's saved year (no network here)
        -- test 43 (TK's audit: All Time showed no listening): also every book's saved BookOrbit
        -- sessions (orbit:<id>, saved when its Stats opened or by Save All Stats For Offline),
        -- read once per opening; the larger of the two counts
        if src == "kobo" and mode() == "merged" and A.listen == nil then
            local year_s, year_n, book_s, book_n = 0, 0, 0, 0
            local orbit_ids = {}
            pcall(function()
                local R = rings()
                local Y = R and R.yearSaved and R.yearSaved("bookorbit", tonumber(os.date("%Y")))
                if type(Y) == "table" then
                    year_s = tonumber(Y.audio) or 0
                    for _i, b in ipairs(Y.books or {}) do if b.audio then year_n = year_n + 1 end end
                end
            end)
            pcall(function()
                local st = openStore()
                if not (st and st.bookFiles) then return end
                local files = st:bookFiles()
                for k = math.max(1, #files - 499), #files do
                    local id = files[k][1]:match("orbit_(%d+)%.lua$")
                    local f = id and st:readSetting("orbit:" .. id)
                    -- test 45 (m127, DNA's Length): the finished books' BookOrbit ids, by title
                    if type(f) == "table" and type(f.title) == "string" then
                        orbit_ids[(f.title:lower():gsub("%s*[:%(].*$", ""):gsub("^%s+", ""))] = tonumber(id)
                    end
                    if type(f) == "table" and type(f.sessions) == "table" then
                        local ls = 0
                        for _i, se in ipairs(f.sessions) do
                            local kind = type(se.kind) == "string" and se.kind:lower() or ""
                            if LISTEN_KINDS[kind] then
                                ls = ls + (tonumber(se.secs) or 0)
                                -- test 45 (m126): listening by month (the Months card's music note)
                                local t0 = tonumber(se.start) or tonumber(se.t)
                                if t0 and (tonumber(se.secs) or 0) > 0 then
                                    A.listen_months = A.listen_months or {}
                                    local mk = os.date("%Y-%m", t0)
                                    A.listen_months[mk] = (A.listen_months[mk] or 0) + tonumber(se.secs)
                                    -- test 46 (m133): by week too (Your Weeks), the week starting Sunday
                                    local tt = os.date("*t", t0)
                                    local wk = os.date("%Y-%m-%d", os.time{ year = tt.year, month = tt.month, day = tt.day - (tt.wday - 1), hour = 12 })
                                    A.listen_weeks = A.listen_weeks or {}
                                    A.listen_weeks[wk] = (A.listen_weeks[wk] or 0) + tonumber(se.secs)
                                end
                            end
                        end
                        if ls >= 60 then
                            book_s, book_n = book_s + ls, book_n + 1
                            -- by title too, for All Your Books' listened line
                            local okL, r = pcall(function() return O.Lists and O.Lists.find and O.Lists.find(tonumber(id)) end)
                            local ttl = okL and type(r) == "table" and (r.title or r.display_title)
                            if type(ttl) == "string" then
                                A.listen_by = A.listen_by or {}
                                A.listen_by[(ttl:lower():gsub("%s*[:%(].*$", ""):gsub("^%s+", ""))] = ls
                            end
                        end
                    end
                end
            end)
            -- the printed page count (BookOrbit's) of each finished book, a handful of lookups
            pcall(function()
                if not (O.Lists and O.Lists.find) then return end
                A.printed_by = {}
                for _i, fz in ipairs(A.finished or {}) do
                    local b = A.books and A.books[fz.book]
                    local key = b and type(b.title) == "string" and (b.title:lower():gsub("%s*[:%(].*$", ""):gsub("^%s+", ""))
                    local oid = key and orbit_ids[key]
                    if oid and not A.printed_by[key] then
                        local r = O.Lists.find(oid)
                        local pg = type(r) == "table" and (tonumber(r.pages) or tonumber(r.page_count))
                        if pg and pg > 0 then A.printed_by[key] = pg end
                    end
                end
            end)
            if math.max(year_s, book_s) >= 60 then
                A.listen = math.max(year_s, book_s)
                A.listen_books = book_s >= year_s and book_n or year_n
            else
                A.listen = false
            end
        end
        ctx.all[src] = A
        ctx.view = "all"
        render(nil, src)
    end
    if ctx.all[src] then return go(ctx.all[src]) end
    if src == "bookorbit" then
        if stillLoading() then return end
        loading_bo = true
        return AT.load(src, function(A, err) loading_bo = false go(A, err) end)
    end
    AT.load(src, go)
end

-- 2.1.28 (TK): Stats again from All Time (the book's numbers, the side picked last time)
local function backToStats()
    if not ctx then return end
    if not ctx.has_stats then
        UIManager:show(W("infomessage"):new{
            text = _("No reading stats for this book yet (on this device or saved from BookOrbit)."), timeout = 3 })
        return
    end
    O.stats_after_wake = ctx.wake -- 2.1.30: still Device first until a side is picked
    Stats.show(ctx.rec, ctx.kobo, ctx.on_back, ctx.close_all, { more = ctx.more, has_stats = ctx.has_stats })
end

-- the stats page over the Book Page (on_back: the Book Page's redraw if it changed
-- underneath; close_all: the Book Page's own close), on the side picked last time (BookOrbit: the
-- saved fetch, fetched again when it's over 30 minutes old and Wi-Fi is on)
-- 2.1.17: can the stats page open for this book without this Kobo's numbers (BookOrbit's,
-- saved for the book or fetched now)?
function Stats.hasBookOrbit(rec)
    if not canBookOrbit(rec) then return false end
    if orbitSaved(rec) then return true end
    return type(O.isWifiOn) == "function" and O.isWifiOn() and O.boApiClient() ~= nil
end

function Stats.show(rec, d, on_back, close_all, opts)
    opts = opts or {}
    ctx = { rec = rec, kobo = d, on_back = on_back, close_all = close_all, more = opts.more, on_book = opts.on_book,
        view = opts.view or "stats",
        has_stats = opts.has_stats ~= false and (d ~= nil or canBookOrbit(rec)), wake = O.stats_after_wake }
    O.stats_after_wake = nil
    -- 2.1.28 (TK): All Time from the Book Page's Book | Stats | All Time
    if ctx.view == "all" then return Stats.showAll(opts.src) end
    -- 2.2.12 (TK, plan row 76): a gesture can ask for one side: this device's or BookOrbit's
    if opts.src == "kobo" then
        if not d then
            ctx = nil
            UIManager:show(W("infomessage"):new{ text = T(_("No reading on %1 for this book yet."), O.deviceName()), timeout = 3 })
            return
        end
        return render(d, "kobo")
    elseif opts.src == "bookorbit" then
        if not canBookOrbit(rec) then
            ctx = nil
            UIManager:show(W("infomessage"):new{ text = _("BookOrbit has no stats for this book."), timeout = 3 })
            return
        end
        -- 2.2.14 (TK): this device's side stays (the switch shows, and which side is on)
        if d and mode() == "both" then
            local f = orbitSaved(rec)
            if f then return orbitThenRefresh(rec, f) end
            return fetchOrbit(rec, function(f2)
                if not ctx then return end
                if f2 then render(orbitData(f2), "bookorbit") else render(d, "kobo") end
            end)
        end
        ctx.kobo, d = nil, nil
    end
    -- 2.2.1: only this device's stats
    if mode() == "device" then
        if not d then
            ctx = nil
            UIManager:show(W("infomessage"):new{ text = T(_("No reading on %1 for this book yet."), O.deviceName()), timeout = 3 })
            return
        end
        return render(d, "kobo")
    end
    -- 2.1.17 (TK): not read on this Kobo (not downloaded): BookOrbit's side, saved per book
    -- for offline (orbit:<id>, fetched again after 30 minutes with Wi-Fi on)
    if not d then
        if not canBookOrbit(rec) then return end
        local f = orbitSaved(rec)
        local wifi = type(O.isWifiOn) == "function" and O.isWifiOn()
        -- 2.2.12 (WTS 114): saved: shown at once, refreshed in the background if old
        if f then return orbitThenRefresh(rec, f) end
        if not wifi and not f then
            ctx = nil
            UIManager:show(W("infomessage"):new{ text = _("No stats saved for this book yet. Turn Wi-Fi on to get BookOrbit's."), timeout = 4 })
            return
        end
        return fetchOrbit(rec, function(f2, err)
            if not ctx then return end
            f2 = f2 or f
            if f2 then return render(orbitData(f2), "bookorbit") end
            ctx = nil
            UIManager:show(W("infomessage"):new{ text = T(_("Couldn't load BookOrbit's reading sessions for this book:\n%1"),
                tostring(err or "?")), timeout = 4 })
        end)
    end
    render(d, "kobo")
    -- test 42 (Board 95): BookOrbit's sessions (listening, other devices) looked up quietly when
    -- the saved copy is over an hour old or missing, with Wi-Fi on; the page is drawn again with
    -- them merged in only if something changed
    if canBookOrbit(rec) and d.path then
        local f0 = orbitSaved(rec)
        if f0 and os.time() - (tonumber(f0.fetched) or 0) <= ORBIT_FRESH then return end
        local d0 = d
        fetchOrbitQuiet(rec, function(f2)
            if not (f2 and ctx and ctx.shown_d == d0 and not card_shown) then return end
            local same = f0 and (tonumber(f2.secs) or -1) == (tonumber(f0.secs) or -2)
                and #(type(f2.sessions) == "table" and f2.sessions or {}) == #(type(f0.sessions) == "table" and f0.sessions or {})
            if same then return end
            mem[tonumber(rec.bookorbit_id) or rec.title or "?"] = nil
            local o = d0.opts or {}
            local okN, d2 = pcall(Stats.forBook, rec, d0.path, o.pct, o.finished, o.finished_t)
            if okN and d2 then ctx.kobo = d2 render(d2, "kobo") end
        end)
    end
end

-- what this Kobo knows besides the numbers: chapters, words looked up, X-Ray (once per opening)
local function extraFor(d, src, rec)
    if src ~= "kobo" or not d or d.alltime then return nil end
    if not ctx.extra then
        ctx.extra = {}
        local okC, chs = pcall(chapters, d)
        ctx.extra.chapters = okC and chs or nil
        local okW, ws = pcall(words, rec.title or rec.display_title)
        ctx.extra.words = okW and ws or nil
        local okX, xr = pcall(xray, d)
        ctx.extra.xray = okX and xr or nil
    end
    return ctx.extra
end

-- 2.1.28 (TK): All Time's tiles, and where each one goes
local function allDashboard(A, src, iw, room, P, page)
    local AT = require("orbitshelf_alltime")
    local R = rings()
    local pd
    local nav = {}
    local function sub(filter, N)
        if not filter then return { books = A.books, finished = A.finished, total = A.total, src = A.src, listen_by = A.listen_by } end
        local Y = { books = {}, finished = {}, total = 0, src = A.src, listen_by = A.listen_by }
        for i = 1, #A.books do
            local fin = N.fin[i] ~= nil
            local b = A.books[i]
            local reading = not fin and (b.secs or 0) >= 1800
                and (b.last or b.to or b.from or 0) >= os.time() - 30 * 86400
            if (filter == "finished" and fin) or (filter == "reading" and reading) then
                Y.books[#Y.books + 1] = b
                Y.total = Y.total + (b.secs or 0)
                if fin then Y.finished[#Y.finished + 1] = { book = #Y.books, t = N.fin[i] } end
            end
        end
        return Y
    end
    local N
    function nav.year() Stats.openYear(pd, src, tonumber(os.date("%Y"))) end
    -- 2.1.35 (TK): Time opens the calendar in time (each day's minutes), Days in pages
    local pd_time
    function nav.days(kind)
        if kind ~= "time" or pd.unit == "min" then return render(pd, src, "days") end
        if not pd_time then
            pd_time = {}
            for k, v in pairs(pd) do pd_time[k] = v end
            local days, list = {}, {}
            for k, dd in pairs(pd.days) do
                days[k] = { pages = math.floor((dd.secs or 0) / 60 + 0.5), secs = dd.secs, t = dd.t }
                list[#list + 1] = days[k]
            end
            table.sort(list, function(a, c) return a.t < c.t end)
            pd_time.days, pd_time.day_list, pd_time.unit = days, list, "min"
        end
        render(pd_time, src, "days")
    end
    -- 2.1.30 (TK): a book tapped on the hero's line or in Books: its popup
    function nav.popup(i)
        if R then R.bookPopup({ books = A.books, finished = A.finished, total = A.total, src = A.src }, i, nil) end
    end
    function nav.books(filter)
        if not R then return end
        local Y = sub(filter, N)
        local title = filter == "finished" and _("Books finished")
            or (filter == "reading" and _("Reading now") or _("All your books"))
        R.bookList(Y, function(i) R.bookPopup(Y, i, nil) end, title)
    end
    function nav.moments(list)
        local rows = {}
        for i = 1, #list do rows[i] = { list[i][2], nil, "gold" } end
        AT.listSheet(_("Moments"), rows)
    end
    -- 2.1.29 (TK): an author's or a genre's books, each opening its popup
    local function booksOf(list, title)
        if not R then return end
        local Y = { books = {}, finished = {}, total = 0, src = A.src }
        for k = 1, #list do
            local i = list[k]
            local b = A.books[i]
            if b then
                Y.books[#Y.books + 1] = b
                Y.total = Y.total + (b.secs or 0)
                if N.fin[i] then Y.finished[#Y.finished + 1] = { book = #Y.books, t = N.fin[i] } end
            end
        end
        R.bookList(Y, function(bi) R.bookPopup(Y, bi, nil) end, title)
    end
    local function nb(n2) return n2 == 1 and _("1 book") or T(_("%1 books"), n2) end
    function nav.authors(au)
        local rows = {}
        for i = 1, math.min(16, #au) do
            local a = au[i]
            rows[i] = { a.name, ((a.secs or 0) >= 60 and (durS(a.secs) .. " · ") or "") .. nb(a.n), "gold",
                function() booksOf(a.books, a.name) end }
        end
        AT.listSheet(_("Authors"), rows, _("tap an author for their books"))
    end
    function nav.genres(gl)
        local rows = {}
        for i = 1, math.min(16, #gl) do
            local g2 = gl[i]
            rows[i] = { g2.name, T(_("%1 · %2 finished"), nb(g2.n), g2.fin), "purple",
                function() booksOf(g2.books, g2.name) end }
        end
        AT.listSheet(_("Genres"), rows, _("from BookOrbit · tap a genre for its books"))
    end
    function nav.habits(h)
        local rows = {}
        for i = 1, #h.list do rows[i] = { h.list[i].name,
            math.floor(h.list[i].secs / h.total * 100 + 0.5) .. "% · " .. durS(h.list[i].secs), "green" } end
        AT.listSheet(_("Habits"), rows)
    end
    -- 2.2.2 (TK): a newer card's own big card (over the page, like the others)
    function nav.card(id, title)
        ctx.at_big = { A = A, N = N, nav = nav, title = title }
        render(pd, src, "at:" .. id)
    end
    nav.sub = function(filter) return sub(filter, N) end
    -- test 42 (m100k): a card's tab changed: the page again
    function nav.refresh() if ctx then render(nil, src) end end
    local col, taps, info
    col, taps, N, info = AT.dashboard(A, iw, room, P, nav, page)
    pd = AT.pseudo(A, N)
    return col, taps, info
end

local showCard -- below
render = function(d, src, card)
    -- 2.1.20 (TK): a tile's card is a popup sized to fit, over the page (✕ closes just it)
    if card then return showCard(d, src, card) end
    closeCard(false)
    ctx.shown_d = d -- 2.2.12: what the page shows (a background refresh checks it's still that)
    local rec, close_all = ctx.rec, ctx.close_all
    local Device = require("device")
    local GestureRange = require("ui/gesturerange")
    local P = palette()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local pad = px(14)
    local iw = sw - 2 * pad
    local VG, VS, HG, HS = W("verticalgroup"), W("verticalspan"), W("horizontalgroup"), W("horizontalspan")
    local widget = W("container/inputcontainer"):new{ dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }, covers_fullscreen = true,
        orbitshelf_perf = "stats page" } -- 2.1.15: diagnostics times its first draw
    local all = ctx.view == "all"
    local A = all and ctx.all and ctx.all[src] or nil
    local extra = (not all) and extraFor(d, src, rec) or nil
    local function goBack() closePage() end
    -- 2.1.28 (TK): the top bar is the Book Page's: ‹ OrbitShelf · Book | Stats | All Time · More ▾ · ✕
    -- (More ▾ only on Stats: All Time isn't about one book)
    local top_taps = {}
    local top
    do
        local function closeAll() closePage(false) if close_all then close_all() end end
        local bh = px(40)
        -- 2.2.17: ‹ the book, from inside it; 2.2.18 (TK, m82a): over a Book Page, ‹ that book
        -- (back to its page; Close goes to the shelf)
        local over_page = not ctx.on_book and not (O.inBook and O.inBook())
        -- 2.2.18 (TK, m81): Close, a pill (was ✕)
        -- test 39 (TK, m108 A): a line X (was the Close pill)
        local xpw = px(44)
        local xb = canvas(xpw, bh, function(bb, x0, y0)
            local art = px(24)
            O.drawIcon("x", function(a, b, w, h) bb:paintRect(a, b, w, h, INK) end,
                x0 + math.floor((xpw - art) / 2), y0 + math.floor((bh - art) / 2), art, math.max(2, px(3)))
        end)
        local on_k = all and 3 or 2
        -- 2.1.36 (TK): Look › Pill Colours: off, the picked one is black with white words
        local PILLS = P.colour and O.Sheet and O.Sheet.pillsColoured and O.Sheet.pillsColoured(P) or false
        local ON = PILLS and (P.night and PAPER or INK) or PAPER
        -- 2.2.11: each third as wide as its longest word needs (a translation can be longer), smaller
        -- words if that would crowd the top row
        local labs, widest
        local SIZES = { 14, 12, 11 }
        for si = 1, #SIZES do
            local fsz = SIZES[si]
            labs = { text(_("Book"), fsz, true, INK), text(_("Stats"), fsz, true,
                on_k == 2 and ON or (ctx.has_stats and INK or SOFT)),
                text(_("All Time"), fsz, true, on_k == 3 and ON or INK) }
            widest = 0
            for k = 1, 3 do widest = math.max(widest, labs[k]:getSize().w) end
            if 3 * (widest + px(28)) <= px(330) then break end
        end
        local third = math.max(px(90), widest + px(28))
        local seg_w3, seg_h3 = 3 * third, px(34)
        local seg3 = canvas(seg_w3, seg_h3, function(bb, x0, y0)
            roundFill(bb, x0, y0, seg_w3, seg_h3, math.floor(seg_h3 / 2), P.colour and P.cell or grey(NIGHT))
            roundFill(bb, x0 + (on_k - 1) * third + px(3), y0 + px(3),
                third - px(6) + (on_k == 3 and (seg_w3 - 3 * third) or 0),
                seg_h3 - px(6), math.floor(seg_h3 / 2) - px(3),
                PILLS and (O.Sheet.solid(P) or P.blue) or P.ink)
            for k = 1, 3 do
                local t = labs[k]
                t:paintTo(bb, x0 + math.floor(third * (k - 0.5) - t:getSize().w / 2),
                    y0 + math.floor((seg_h3 - t:getSize().h) / 2))
            end
        end)
        local more
        if not all and ctx.more then
            local mt = text(_("More ▾"), 13, true, INK)
            local mw, mh = mt:getSize().w + px(30), px(34)
            more = canvas(mw, mh, function(bb, x0, y0)
                bb:paintBorder(x0, y0, mw, mh, px(2), P.colour and P.gold.v or INK, math.floor(mh / 2))
                mt:paintTo(bb, x0 + px(15), y0 + math.floor((mh - mt:getSize().h) / 2))
            end)
        end
        -- 2.2.18 (TK: "And the Mountains…" pushed Close off the screen): the back button gets
        -- only the room the rest of the row leaves, shortened with … to fit; Close stays put
        local room = math.max(px(60), iw - seg_w3 - (more and (more:getSize().w + px(8)) or 0) - xb:getSize().w - px(28))
        -- (a book's title, not a translation: not noted as a cut line by Translation Diagnostics)
        local bt = W("textwidget"):new{ text = O.backLabel(over_page and rec and (rec.display_title or rec.title or (d and d.fact_title)) or nil),
            face = face(15), bold = true, fgcolor = INK, max_width = room }
        local back = canvas(bt:getSize().w + px(12), bh, function(bb, x0, y0)
            bt:paintTo(bb, x0 + px(2), y0 + math.floor((bh - bt:getSize().h) / 2))
        end)
        local right_w = (more and (more:getSize().w + px(8)) or 0) + xb:getSize().w
        local mid_l = math.max(0, math.floor((iw - seg_w3) / 2) - back:getSize().w)
        top = HG:new{ align = "center", back, HS:new{ width = mid_l }, seg3,
            HS:new{ width = math.max(0, iw - back:getSize().w - mid_l - seg_w3 - right_w) } }
        if more then top[#top + 1] = more top[#top + 1] = HS:new{ width = px(8) } end
        top[#top + 1] = xb
        top_taps[#top_taps + 1] = { back, over_page and goBack or closeAll }
        top_taps[#top_taps + 1] = { xb, closeAll }
        if more then top_taps[#top_taps + 1] = { more, function() ctx.more() end } end
        top_taps[#top_taps + 1] = { seg3, function()
            local pos = Stats._tap_pos
            local sx = seg3.dimen and seg3.dimen.x
            local k = (pos and sx) and math.floor((pos.x - sx) / third) + 1 or on_k
            -- 2.2.14 (TK): opened by a gesture (no Book Page under it): Book opens it
            if k <= 1 and ctx.on_book then local ob = ctx.on_book closePage(false) ob()
            elseif k <= 1 then goBack()
            elseif k == 2 and all then backToStats()
            elseif k >= 3 and not all then Stats.showAll() end
        end }
    end
    -- This Kobo | BookOrbit, under the top bar (the tiles only)
    local switch, seg_w
    -- 2.1.31 (TK): a book with no reading on this device has only BookOrbit's side: no switch
    if mode() == "both" and ((all and allBookOrbit()) or (not all and canBookOrbit(rec) and ctx.kobo ~= nil)) then
        local l1 = text(O.deviceName(), 13, true, src == "kobo" and PAPER or INK) -- 2.2.1 (TK): its name
        local l2 = text(_("BookOrbit"), 13, true, src == "bookorbit" and PAPER or INK)
        seg_w = math.max(l1:getSize().w, l2:getSize().w) + px(28)
        local seg_h = l1:getSize().h + px(10)
        local r = math.floor(seg_h / 2)
        switch = canvas(2 * seg_w, seg_h, function(bb, sx, sy)
            bb:paintRoundedRect(sx, sy, 2 * seg_w, seg_h, PAPER, r)
            bb:paintRoundedRect(sx + (src == "kobo" and 0 or seg_w), sy, seg_w, seg_h, INK, r)
            bb:paintBorder(sx, sy, 2 * seg_w, seg_h, px(1), INK, r)
            l1:paintTo(bb, sx + math.floor((seg_w - l1:getSize().w) / 2), sy + px(5))
            l2:paintTo(bb, sx + seg_w + math.floor((seg_w - l2:getSize().w) / 2), sy + px(5))
        end)
    end

    local col = VG:new{ align = "left", top, VS:new{ width = px(4) },
        W("linewidget"):new{ dimen = Geom:new{ w = iw, h = px(1) }, background = INK }, VS:new{ width = px(8) } }
    if switch then
        col[#col + 1] = HG:new{ align = "center", HS:new{ width = math.floor((iw - switch:getSize().w) / 2) }, switch }
        col[#col + 1] = VS:new{ width = px(8) }
    end
    local taps, at_info
    do
        -- the foot: where BookOrbit's numbers came from, or the tap hint
        local foot
        if all then
            local bits = {}
            if src == "bookorbit" and A.fetched and A.fetched > 0 then
                bits[1] = T(_("from BookOrbit · as of %1"), dayShort(A.fetched) .. os.date(" %I:%M %p",
                    A.fetched):gsub(" 0", " "))
            end
            bits[#bits + 1] = _("swipe a card for more")
            foot = wrap(table.concat(bits, "  ·  "), 11, SUB, iw, "center")
        elseif d.unit == "pct" then
            local bits = {}
            if d.sources and #d.sources > 0 then bits[1] = T(_("From %1"), table.concat(d.sources, ", ")) end
            if d.fetched then bits[#bits + 1] = T(_("as of %1"), dayShort(d.fetched) .. os.date(" %I:%M %p", d.fetched):gsub(" 0", " ")) end
            bits[#bits + 1] = _("tap a tile for more")
            -- 2.2.11 (row 87): wraps instead of being cut
            foot = wrap(table.concat(bits, "  ·  "), 11, SUB, iw, "center")
        else
            foot = text(_("Tap a tile for more"), 11, false, SUB, iw)
        end
        local room = sh - 2 * pad - col:getSize().h - foot:getSize().h - px(8)
        local dash
        if all then
            dash, taps, at_info = allDashboard(A, src, iw, room, P, ctx.at_page)
            -- 2.2.1: more pages of cards: 1 / 3 in the foot, swipe for the others
            if at_info and at_info.pages > 1 then
                ctx.at_page = at_info.page
                -- 2.2.12 (TK): holding a card no longer edits the cards (for now)
                foot = text(T(_("%1 / %2 · swipe for more"), at_info.page, at_info.pages), 11, false, SUB, iw)
            end
        else
            -- test 42 (TK, m100j3): Stats is one page, no swiping: the newer cards' pages after it
            -- (2.2.5) aren't shown, so a swipe left does nothing here
            dash, taps = dashboard(d, rec, iw, room, P, extra)
        end
        for k = 1, #top_taps do table.insert(taps, k, top_taps[k]) end
        col[#col + 1] = dash
        col[#col + 1] = VS:new{ width = px(8) }
        col[#col + 1] = HG:new{ align = "center", HS:new{ width = math.floor((iw - foot:getSize().w) / 2) }, foot }
    end
    -- 2.1.17: col was measured above (the room left) before the tiles / card went in;
    -- KOReader's VerticalGroup keeps that layout, so painting the new rows crashed
    -- (verticalgroup.lua:51, TK's Kobo): measured again now
    if col.resetLayout then col:resetLayout() else col._size, col._offsets = nil, nil end
    widget[1] = W("container/framecontainer"):new{ dimen = Geom:new{ w = sw, h = sh }, width = sw, height = sh,
        background = PAPER, bordersize = 0, padding = pad, margin = 0, col }
    widget.key_events = { Close = { { Device.input and Device.input.group and Device.input.group.Back or "Back" } } }
    function widget:onClose()
        goBack()
        return true
    end
    -- swipe right: back to the Book Page; down: KOReader's top menu (2.1.23)
    widget.ges_events = { Swipe = { GestureRange:new{ ges = "swipe", range = widget.dimen } },
        TapTile = { GestureRange:new{ ges = "tap", range = widget.dimen } } }
    -- 2.2.1 (TK): hold an All Time card: Edit Cards with it picked up. 2.2.5: on a book's
    -- stats page, its own Edit Cards (the card held, or the stats page itself)
    -- 2.2.12 (TK, Nov 27): off for now; Edit Cards stays in Settings › Books (All Time Cards,
    -- Book Stats Cards). In-place editing is planned instead (WTS 113).
    if HOLD_EDIT and ((all and at_info) or (not all and d)) then
        widget.ges_events.HoldCard = { GestureRange:new{ ges = "hold", range = widget.dimen } }
        function widget:onHoldCard(_arg, ges)
            local pos = ges and ges.pos
            if not pos then return false end
            if O.cfg.diagnostics then O.logger.info(O.TAG, "diag: stats: hold at", pos.x, pos.y, all and "all time" or "book") end
            local cards = all and at_info.cards or {}
            local chosen
            for k = 1, #cards do
                local c = cards[k]
                local dm = c.w.dimen
                if dm and dm.x and dm.y and pos.x >= dm.x and pos.x < dm.x + dm.w and pos.y >= dm.y and pos.y < dm.y + dm.h then chosen = c.id end
            end
            if all then
                if not chosen then return false end
                require("orbitshelf_alltime").cardMenu(chosen, function() if ctx then render(nil, src) end end)
                return true
            end
            local okB, BK = pcall(require, "orbitshelf_bookcards")
            if not (okB and BK.editCards) then return false end
            BK.editCards(function() if ctx then d._bkm = nil render(d, src) end end, chosen or "page")
            return true
        end
    end
    if switch then
        widget.ges_events.TapSwitch = { GestureRange:new{ ges = "tap", range = function() return switch.dimen or Geom:new{ w = 0, h = 0 } end } }
        function widget:onTapSwitch(_arg, ges)
            local gx = ges and ges.pos and ges.pos.x or 0
            local want = (switch.dimen and gx >= switch.dimen.x + seg_w) and "bookorbit" or "kobo"
            if all then
                if want ~= src then
                    ctx.wake = nil
                    O.cfg.stats_source = want
                    pcall(O.saveConfig)
                    Stats.showAll(want)
                end
                return true
            end
            if want == "bookorbit" or want ~= src then pick(want) end
            return true
        end
    end
    -- a tile tapped: its card
    function widget:onTapTile(_arg, ges)
        local pos = ges and ges.pos
        if not pos then return false end
        Stats._tap_pos = pos
        for _i, tp in ipairs(taps) do
            local dm = tp[1].dimen
            if dm and dm.x and dm.y and pos.x >= dm.x and pos.x < dm.x + dm.w and pos.y >= dm.y and pos.y < dm.y + dm.h then
                -- a tile: its card; on a card (2.1.13), its own buttons
                if type(tp[2]) == "function" then tp[2]() else render(d, src, tp[2]) end
                return true
            end
        end
        return false
    end
    function widget:onSwipe(_arg, ges)
        local dir = ges and ges.direction
        -- test 42 (m100k): a swipe on one of All Time's cards shows its next / last view
        if all and at_info and at_info.groups and (dir == "west" or dir == "east") and ges.pos then
            local AT = require("orbitshelf_alltime")
            for _i, gi in ipairs(at_info.groups) do
                local dm = gi.w.dimen
                if dm and dm.x and ges.pos.x >= dm.x and ges.pos.x < dm.x + dm.w and ges.pos.y >= dm.y and ges.pos.y < dm.y + dm.h then
                    local cur = AT._tab[gi.id] or 1
                    local nxt = dir == "west" and cur + 1 or cur - 1
                    if nxt < 1 then nxt = gi.n elseif nxt > gi.n then nxt = 1 end
                    AT._tab[gi.id] = nxt
                    render(nil, src)
                    return true
                end
            end
        end
        -- 2.2.1: All Time's other pages of cards
        if all and at_info and at_info.pages > 1 then
            if dir == "west" and at_info.page < at_info.pages then
                ctx.at_page = at_info.page + 1
                render(nil, src)
                return true
            elseif dir == "east" and at_info.page > 1 then
                ctx.at_page = at_info.page - 1
                render(nil, src)
                return true
            end
        end
        if dir == "east" then
            goBack()
            return true
        end
        -- 2.1.23 (TK): down brings KOReader's top menu (it used to close both pages)
        if dir == "south" then
            if not (O.showTopMenu and O.showTopMenu()) then closePage(false) if close_all then close_all() end end
            return true
        end
        return false
    end
    -- 2.1.17: opening flashes as Look › Screen Flashes › Stats Page says; a tile, a card,
    -- the switch or a month as Stats Page Changes says (both full by default, as before)
    local changing = shown ~= nil
    if shown then UIManager:close(shown) end
    shown, on_closed = widget, ctx.on_back
    -- a colour screen shows colour properly only with a dithered refresh
    -- test 45 (TK's screenshots Dec 19: the Book page showed through Stats): Book / Stats / All
    -- Time is a new page in the same window: it flashes once (flashui) even when the flash
    -- setting is "ui"; opening and closing keep the setting
    local mode = O.flash and O.flash(changing and "stats_change" or "stats") or "full"
    if mode == "ui" and (changing or ctx.on_book) then mode = "flashui" end
    UIManager:show(widget, mode, nil, nil, nil, P.colour or nil)
end

-- ---- A tile's card (2.1.20, TK): a popup sized to fit, over the stats page ----------------
-- ✕, back, a swipe down or a tap outside closes just the card; Your Year's back goes to
-- the month. Tiles' own buttons (months, Your Year) work as before.
showCard = function(d, src, card)
    if not (ctx and shown) then return end
    -- 2.1.23 (TK): X-Ray's card is the X-Ray popup (everything X-Ray fetched, up to your page)
    if card == "xray" and O.XRay and src == "kobo" then
        local ok, err = pcall(O.XRay.show, ctx.rec, d.path, d, extraFor(d, src, ctx.rec))
        if ok then return end
        O.logger.warn(O.TAG, "X-Ray popup:", tostring(err))
    end
    local rec = ctx.rec
    local Device = require("device")
    local GestureRange = require("ui/gesturerange")
    local P = palette()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local margin, pad, border = px(12), px(14), px(2)
    local fw = sw - 2 * margin
    local iw = fw - 2 * pad - 2 * border
    local VG, VS, HG, HS = W("verticalgroup"), W("verticalspan"), W("horizontalgroup"), W("horizontalspan")
    local widget = W("container/inputcontainer"):new{ dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh },
        orbitshelf_perf = "stats card" }
    local function btn(s, cb, size, edge)
        return W("button"):new{ text = s, bordersize = edge and px(2) or 0, radius = edge and px(17) or nil,
            padding = edge and px(4) or px(6), text_font_size = size or 18, callback = cb, show_parent = widget }
    end
    local extra = extraFor(d, src, rec)
    local function goBack()
        if card == "year" and not d.alltime then render(d, src, "month") else ctx.month_off = nil closeCard() end
    end
    -- test 39 (TK, m108 A): a line X (was the Close pill)
    local x = O.xButton(px(40), function() ctx.month_off = nil closeCard() end)
    local back = (card == "year" and not d.alltime) and btn(_("‹ Month"), goBack) or nil
    local back_w = back and back:getSize().w or x:getSize().w
    local at_id = type(card) == "string" and card:match("^at:(.+)$") or nil
    local bk_id = type(card) == "string" and card:match("^bk:(.+)$") or nil
    local ttl = text(CARD_TITLE[card] or (at_id and ctx.at_big and ctx.at_big.title) or (bk_id and ctx.bk_big and ctx.bk_big.title) or "", 18, true, INK,
        iw - back_w - x:getSize().w - px(16))
    local mid_gap = math.max(0, math.floor((iw - ttl:getSize().w) / 2) - back_w)
    local top = HG:new{ align = "center", back or HS:new{ width = back_w }, HS:new{ width = mid_gap }, ttl,
        HS:new{ width = math.max(0, iw - back_w - x:getSize().w - mid_gap - ttl:getSize().w) }, x }
    local body, taps = nil, {}
    local R = (card == "month" or card == "year") and rings() or nil
    if R and card == "month" then
        -- 2.2.8: the room the page has, so Your Year › stays inside a coloured edge
        local mroom = sh - 2 * margin - 2 * pad - 2 * border - top:getSize().h - px(13)
        local ok, b, t = pcall(R.monthCard, d, rec, iw, P, extra, {
            off = ctx.month_off,
            go = function(off) ctx.month_off = off render(d, src, "month") end,
            year = function() Stats.openYear(d, src, tonumber(os.date("%Y", d.now))) end,
        }, mroom)
        if ok then body, taps = b, t or {} else O.logger.warn(O.TAG, "Reading Stats month:", tostring(b)) end
    elseif R and card == "year" and ctx.year then
        -- 2.2.7: the room the page has, so the ring fits it (it ran over on a Libra Colour)
        local yroom = sh - 2 * margin - 2 * pad - 2 * border - top:getSize().h - px(13)
        local ok, b, t = pcall(R.yearCard, ctx.year, d, rec, iw, P, {
            go = function(y) Stats.openYear(d, src, y, ctx.year.src == "bookorbit" and "bookorbit" or "kobo") end,
            -- 2.2.1 (TK): with Both, the year's own side: tap its name to change it (kept)
            side = ctx.year.src == "bookorbit" and "BookOrbit" or O.deviceName(),
            flip = (mode() == "both" and allBookOrbit()) and function()
                local other = ctx.year.src == "bookorbit" and "kobo" or "bookorbit"
                O.cfg.year_source = other
                pcall(O.saveConfig)
                Stats.openYear(d, src, ctx.year.year, other)
            end or nil,
            -- 2.1.28 (TK): ‹ 2025 · 2026 · All Time
            all = function()
                if ctx.view == "all" then closeCard() else closeCard(false) Stats.showAll(src) end
            end,
        }, yroom)
        if ok then body, taps = b, t or {} else O.logger.warn(O.TAG, "Reading Stats year:", tostring(b)) end
    end
    if card == "days" then
        local off = ctx.cal_keep and ctx.cal_off or 0
        ctx.cal_keep, ctx.cal_off = nil, off
        local function go(o) ctx.cal_off, ctx.cal_keep = o, true render(d, src, "days") end
        local ok, b, t = pcall(daysCard, d, iw, P, off, go)
        if ok then body, taps = b, t or {} else O.logger.warn(O.TAG, "Reading Stats calendar:", tostring(b)) end
    end
    if bk_id then
        local okB, BK = pcall(require, "orbitshelf_bookcards")
        local big = ctx.bk_big
        local room = sh - 2 * margin - 2 * pad - 2 * border - top:getSize().h - px(13)
        local ok, b, t = false, nil, nil
        if okB and big and BK.bigCard then ok, b, t = pcall(BK.bigCard, bk_id, big.d, big.extra, big.rec, iw, P, big.nav, room) end
        if ok and b then body, taps = b, t or {}
        else
            if not ok then O.logger.warn(O.TAG, "Book card", bk_id, tostring(b)) end
            body = text(_("Nothing to show here yet."), 15, false, SUB, iw)
        end
    end
    if at_id then
        local AT = require("orbitshelf_alltime")
        local big = ctx.at_big
        local ok, b, t = false, nil, nil
        -- 2.2.3: the room the card has (what doesn't fit is left off)
        local room = sh - 2 * margin - 2 * pad - 2 * border - top:getSize().h - px(13)
        if big and AT.bigCard then ok, b, t = pcall(AT.bigCard, at_id, big.A, big.N, iw, P, big.nav, room) end
        if ok and b then body, taps = b, t or {}
        else
            if not ok then O.logger.warn(O.TAG, "All Time card", at_id, tostring(b)) end
            body = text(_("Nothing to show here yet."), 15, false, SUB, iw)
        end
    end
    if not body then
        local ctaps = {}
        body = bigCard(card == "year" and "month" or card, d, rec, iw, P, extra, ctaps)
        local _l5 = ctaps
        for _l5_n = 1, #_l5 do local t = _l5[_l5_n] taps[#taps + 1] = t end
    end
    local head_h = top:getSize().h + px(13)
    local max_body = sh - 2 * margin - 2 * pad - 2 * border - head_h
    local col = VG:new{ align = "left", top, VS:new{ width = px(4) },
        W("linewidget"):new{ dimen = Geom:new{ w = iw, h = px(1) }, background = INK }, VS:new{ width = px(8) },
        boxed(body, iw, math.min(body:getSize().h, max_body)) }
    local frame = W("container/framecontainer"):new{ background = PAPER, bordersize = border, color = INK,
        radius = px(18), padding = pad, margin = 0, col }
    -- 2.1.23 (TK): Look › Popup Style: Rainbow draws the edge in the 8 colours
    local SP = O.Sheet and O.Sheet.palette and O.Sheet.palette()
    if SP and O.Sheet.rainbow(SP) then
        local inner = frame
        local isz = inner:getSize()
        frame = canvas(isz.w, isz.h, function(bb, fx0, fy0)
            inner:paintTo(bb, fx0, fy0)
            O.Sheet.edge(bb, fx0, fy0, isz.w, isz.h, px(2), px(18), SP) -- 2.1.30: thinner
        end)
        -- 2.1.24: taps still reach ✕ and ‹ Month inside (the drawn edge took them before)
        function frame.handleEvent(_s, ev) return inner:handleEvent(ev) end
    end
    local fs = frame:getSize()
    local fx, fy = math.floor((sw - fs.w) / 2), math.floor((sh - fs.h) / 2)
    widget.frame_dimen = Geom:new{ x = fx, y = fy, w = fs.w, h = fs.h }
    widget[1] = W("container/centercontainer"):new{ dimen = Geom:new{ w = sw, h = sh }, frame }
    widget.key_events = { Close = { { Device.input and Device.input.group and Device.input.group.Back or "Back" } } }
    function widget:onClose()
        goBack()
        return true
    end
    widget.ges_events = { Swipe = { GestureRange:new{ ges = "swipe", range = widget.dimen } },
        TapCard = { GestureRange:new{ ges = "tap", range = widget.dimen } } }
    function widget:onTapCard(_arg, ges)
        local pos = ges and ges.pos
        if not pos then return false end
        Stats._tap_pos = pos
        local fd = widget.frame_dimen
        if pos.x < fd.x or pos.x >= fd.x + fd.w or pos.y < fd.y or pos.y >= fd.y + fd.h then
            ctx.month_off = nil
            closeCard()
            return true
        end
        for _i, tp in ipairs(taps) do
            local dm = tp[1].dimen
            if dm and pos.x >= dm.x and pos.x < dm.x + dm.w and pos.y >= dm.y and pos.y < dm.y + dm.h then
                if type(tp[2]) == "function" then tp[2]() else render(d, src, tp[2]) end
                return true
            end
        end
        return false
    end
    function widget:onSwipe(_arg, ges)
        local dir = ges and ges.direction
        if dir == "east" then goBack() return true end
        if dir == "south" then ctx.month_off = nil closeCard() return true end
        return false
    end
    -- another card (a month, Your Year): the old one's spot is redrawn with the page
    local old = card_shown
    card_shown = widget
    if old then UIManager:close(old, nil) end
    local region = widget.frame_dimen
    if old and old.frame_dimen then
        local o = old.frame_dimen
        local x0, y0 = math.min(o.x, region.x), math.min(o.y, region.y)
        region = Geom:new{ x = x0, y = y0, w = math.max(o.x + o.w, region.x + region.w) - x0,
            h = math.max(o.y + o.h, region.y + region.h) - y0 }
    end
    UIManager:show(widget, O.flash and O.flash("stats_change") or "full", region, nil, nil, P.colour or nil)
end

-- 2.1.26 (TK): a tapped day: this book's sittings that day (from KOReader's statistics),
-- the other books you read, highlights and ReadMastery rewards that day; ‹ › to the day
-- before / after; KOReader's own day view and Reading Insights
local function clock(t) return (os.date("%I:%M %p", t):gsub("^0", "")) end

local function booksOn(t0, t1)
    local out = {}
    local conn = openDb()
    if not conn then return out end
    pcall(function()
        local r = query(conn, "SELECT b.title, SUM(p.duration), COUNT(DISTINCT p.page) FROM page_stat_data p "
            .. "JOIN book b ON b.id = p.id_book WHERE p.start_time >= ? AND p.start_time < ? "
            .. "GROUP BY b.title ORDER BY 2 DESC", { t0, t1 }) -- copies of a book downloaded again: one
        if r and r[1] then
            for i = 1, #r[1] do
                local title = tostring(r[1][i] or "")
                if n(r[2][i]) >= 60 then out[#out + 1] = { title = title, secs = n(r[2][i]), pages = n(r[3][i]) } end
            end
        end
    end)
    pcall(conn.close, conn)
    return out
end

local function koreaderDayView(t0)
    local ok = pcall(function()
        local FM = package.loaded["apps/filemanager/filemanager"]
        local RUI = package.loaded["apps/reader/readerui"]
        local ui = (RUI and RUI.instance) or (FM and FM.instance)
        local rs = ui and ui.statistics
        local CV = rs and require("calendarview")
        if not (rs and CV and CV.showCalendarDayView) then error("no statistics") end
        local CDV
        for i = 1, 60 do
            local name, v = debug.getupvalue(CV.showCalendarDayView, i)
            if not name then break end
            if name == "CalendarDayView" then CDV = v break end
        end
        if not CDV then error("no day view") end
        local st = rs.settings or {}
        local dt = os.date("*t", t0)
        UIManager:show(CDV:new{
            day_ts = os.time{ year = dt.year, month = dt.month, day = dt.day,
                hour = st.calendar_day_start_hour or 0, min = st.calendar_day_start_minute or 0 },
            reader_statistics = rs, color = rs.color,
            min_month = os.date("%Y-%m", (rs.getFirstTimestamp and rs:getFirstTimestamp()) or t0),
        })
    end)
    if not ok then
        UIManager:show(require("ui/widget/infomessage"):new{
            text = _("KOReader's day view isn't available here."), timeout = 3 })
    end
end

function Stats.showDay(d, t)
    local widget
    local function spec(day_t)
        local t0 = midnight(day_t)
        local t1 = t0 + 86400
        local sits, secs, pages = {}, 0, 0
        local _lr2 = d.sessions or {}
        for _lr2_n = 1, #_lr2 do local se = _lr2[_lr2_n]
            if se.start >= t0 and se.start < t1 then
                sits[#sits + 1] = se
                secs, pages = secs + (se.secs or 0), pages + (se.pages or 0)
            end
        end
        -- the streak that day: days in a row with reading, up to it
        local streak = 0
        if d.days[dayKey(t0 + 43200)] and d.days[dayKey(t0 + 43200)].pages > 0 then
            local k = t0
            while d.days[dayKey(k + 43200)] and d.days[dayKey(k + 43200)].pages > 0 do
                streak = streak + 1
                k = k - 86400
            end
        end
        -- 2.1.27 (TK): what you read that day, every book, with its pages and time
        local books = booksOn(t0, t1)
        local mine
        for bi = 1, #books do if books[bi].title == d.title then mine = books[bi] end end
        if not mine and secs > 0 then
            mine = { title = d.title or _("This book"), secs = secs, pages = pages, pct = d.unit == "pct" }
            table.insert(books, 1, mine)
        end
        local all_secs, all_pages = 0, 0
        for bi = 1, #books do
            local b = books[bi]
            all_secs = all_secs + b.secs
            if not b.pct then all_pages = all_pages + b.pages end
        end
        local items = { { kind = "counts", list = {
            { n = durS(all_secs), text = _("Read"), colour = "blue" },
            { n = #books, text = #books == 1 and _("Book") or _("Books"), colour = "teal" },
            { n = all_pages, text = _("Pages"), colour = "green" },
            { n = streak, text = streak == 1 and _("Day in a row") or _("Days in a row"), colour = "purple" } } } }
        local sections = { { colour = "blue", plain = true, items = items } }
        if #books > 0 then
            local rows = {}
            for bi = 1, #books do
                local b = books[bi]
                local amt = b.pct and (math.floor(b.pages * 10 + 0.5) / 10 .. "%")
                    or (b.pages == 1 and _("1 page") or T(_("%1 pages"), b.pages))
                rows[#rows + 1] = { arrow = false, bold = b == mine, colour = b == mine and "blue" or "teal",
                    text = b.title, note = amt .. "  ·  " .. durS(b.secs) }
            end
            sections[#sections + 1] = { title = _("What you read"), colour = "teal", plain = true,
                items = { { kind = "list", list = rows } } }
        end
        if #sits > 0 then
            local timeline = { kind = "custom", build = function(w, P)
                local h = px(58)
                local labs = { { 6, _("6 AM") }, { 12, _("12 PM") }, { 18, _("6 PM") }, { 24, _("12 AM") } }
                local lt = {}
                for i, l in ipairs(labs) do lt[i] = text(l[2], 10, false, SUB) end
                return canvas(w, h, function(bb, x, y)
                    local bh = px(22)
                    O.Sheet.roundFill(bb, x, y, w, bh, px(11), P.colour and P.track or { v = PAPER })
                    if not P.colour then bb:paintBorder(x, y, w, bh, px(1), INK, px(11)) end
                    local _l6 = sits
                    for _l6_n = 1, #_l6 do local se = _l6[_l6_n]
                        local a = math.max(6, (se.start - t0) / 3600)
                        local b2 = math.min(24, math.max(a + 0.2, (se.start + se.secs - t0) / 3600))
                        local sx = x + math.floor(w * (a - 6) / 18)
                        local ex = x + math.floor(w * (b2 - 6) / 18)
                        O.Sheet.roundFill(bb, sx, y, math.max(px(8), ex - sx), bh, px(11),
                            P.colour and P.hue("blue") or { v = INK })
                    end
                    for i, l in ipairs(labs) do
                        local lx = x + math.floor(w * (l[1] - 6) / 18)
                        lt[i]:paintTo(bb, math.min(lx, x + w - lt[i]:getSize().w), y + bh + px(6))
                    end
                end)
            end }
            local rows = {}
            local _lr3 = sits
            for _lr3_n = 1, #_lr3 do local se = _lr3[_lr3_n]
                local note
                if d.unit ~= "pct" and d.total and se.pos then
                    local p1 = math.floor(se.pos * d.total + 0.5)
                    local p0 = math.max(1, p1 - math.floor(se.pages + 0.5) + 1)
                    note = p0 < p1 and T(_("p. %1–%2"), p0, p1) or T(_("p. %1"), p1)
                elseif se.pos then
                    note = T(_("to %1%"), math.floor(se.pos * 100 + 0.5))
                end
                rows[#rows + 1] = { text = clock(se.start) .. "  ·  " .. durS(se.secs), note = note,
                    colour = "blue", arrow = false }
            end
            sections[#sections + 1] = { title = T(_("Sittings · %1"), d.title or _("this book")),
                colour = "blue", plain = true,
                items = { timeline, { kind = "list", list = rows } } }
        end
        local also = {}
        local hl = 0
        pcall(function()
            if type(d.path) ~= "string" then return end
            local list = require("docsettings"):open(d.path):readSetting("annotations")
            local want = os.date("%Y-%m-%d", t0 + 43200)
            local _l8 = type(list) == "table" and list or {}
            for _l8_n = 1, #_l8 do local a = _l8[_l8_n]
                local dt = type(a) == "table" and a.pos0 and a.datetime
                    and tostring(a.datetime):match("^(%d+%-%d+%-%d+)")
                if dt == want then hl = hl + 1 end
            end
        end)
        if hl > 0 then also[#also + 1] = { arrow = false,
            text = hl == 1 and _("1 highlight") or T(_("%1 highlights"), hl), colour = "gold" } end
        if O.XRay and O.XRay.rewards then
            local okR, rw = pcall(O.XRay.rewards, d)
            local _l9 = okR and rw or {}
            for _l9_n = 1, #_l9 do local r = _l9[_l9_n]
                if r.t and r.t >= t0 and r.t < t1 then also[#also + 1] = { arrow = false,
                    text = r.name .. (r.tier and (" · " .. r.tier) or ""), note = _("ReadMastery"),
                        colour = "purple" } end
            end
        end
        if #also > 0 then sections[#sections + 1] = { title = _("Also that day"), colour = "gold", plain = true,
            items = { { kind = "list", list = also } } } end
        if #books == 0 and #also == 0 then
            sections[#sections + 1] = { colour = "gold", plain = true, items = { { kind = "text", size = 13,
                text = _("No reading that day.") } } }
        end
        local pills = {
            { text = "‹ " .. O.i18n.date("%b ", t0 - 43200) .. tonumber(os.date("%d", t0 - 43200)), keep = true,
                callback = function() widget:rebuild(spec(t0 - 43200)) end },
        }
        if t1 <= d.now then
            pills[#pills + 1] = { text = O.i18n.date("%b ", t1 + 43200) .. tonumber(os.date("%d",
                t1 + 43200)) .. " ›", keep = true, callback = function() widget:rebuild(spec(t1 + 43200)) end }
        end
        pills[#pills + 1] = { text = _("Day View"), colour = "blue", callback = function() koreaderDayView(t0) end }
        sections[#sections + 1] = { colour = "teal", plain = true, items = { { kind = "pills", list = pills } } }
        return { title = O.i18n.date("%A, %B ", t0 + 43200) .. tonumber(os.date("%d", t0 + 43200)),
            subtitle = _("from KOReader's statistics"),
                cancel = false, sections = sections }
    end
    widget = O.Sheet.show(spec(t))
    return widget
end


return Stats
