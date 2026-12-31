-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
local O = require("orbitshelf_core")
local T, TAG, UIManager, _, cfg, getBookshelf = O.T, O.TAG, O.UIManager, O._, O.cfg, O.getBookshelf
local lfs, logger = O.lfs, O.logger

-- ---- Close-only menu (true left / right / bottom via StartMenu) -------------------
-- Close control stays on the chosen side even when the footer critter owns the
-- centre strip: the hamburger / Close sits in the footer's side band, and the
-- start-menu panel hangs off left or right via side_override.

local function closeBookshelf()
    local bs = getBookshelf()
    if bs and type(bs.close) == "function" then
        pcall(bs.close, bs)
        return
    end
    pcall(function()
        local FM = package.loaded["apps/filemanager/filemanager"]
        local fm = type(FM) == "table" and FM.instance
        if fm and fm.bookshelf and type(fm.bookshelf.onClose) == "function" then
            fm.bookshelf:onClose()
        end
    end)
    pcall(function()
        local ReaderUI = package.loaded["apps/reader/readerui"]
        local r = type(ReaderUI) == "table" and ReaderUI.instance
        if r and r.bookshelf and type(r.bookshelf.onClose) == "function" then
            r.bookshelf:onClose()
        end
    end)
end

local function closeMenuSide()
    local side = cfg.close_menu_side or "bottom"
    if side == "left" or side == "right" then return side end
    return nil -- "bottom" (the saved value for Bookshelf's Side): no override
end

local function isCloseEntry(entry)
    return type(entry) == "table" and (
        entry.id == "orbitshelf_close"
        or entry.internal == "close"
        or (type(entry.label) == "string" and entry.label:find("Close Bookshelf", 1, true))
    )
end

-- Flat close: with Close Only on, the footer hamburger is painted as a close X
-- (same slot, same stroke weight as Bookshelf's own start-menu X) and a tap
-- closes the shelf directly. Anything else that would open the start menu
-- (gesture action, keyboard focus on the footer button) closes the shelf too.
local function closeShelfFrom(bw)
    -- 2.1.5: with a book held open behind the shelf (Instant book close), Bookshelf
    -- shows "Closing book…" and repaints before the book closes; a full refresh
    -- asked for here flashed the shelf at that moment, before anything closed. The
    -- home / file browser that comes after the book refreshes the screen itself, so
    -- no full refresh from here then. With no book held it's still asked for: it
    -- lands on the screen that replaces the shelf and clears the shelf's ghost.
    local held = false
    pcall(function()
        local Park = package.loaded["lib/bookshelf_reader_park"]
        held = type(Park) == "table" and type(Park.isParked) == "function" and Park.isParked() == true
    end)
    local done = false
    if type(bw) == "table" and type(bw.onClose) == "function" then
        done = pcall(bw.onClose, bw)
    end
    if not done then closeBookshelf() end
    -- test 34 (TK: every flash light, like Bulk Books): the same soft flash the sheets use; was a
    -- whole-screen full refresh (7 in the Dec 15-16 log)
    -- test 47 (TK, Dec 19: "Flash, better for ghost"): one full flash when the shelf closes
    -- (the whole screen changes), the same as Close Only and the seamless open
    if not held then pcall(function() UIManager:setDirty("all", "full") end) end
end

local function buildCloseXIcon(bw, focused, frame_width)
    local Device = require("device")
    local Screen = Device.screen
    local Geom = require("ui/geometry")
    local Widget = require("ui/widget/widget")
    local Color = require("lib/bookshelf_color")
    local art = Screen:scaleBySize(32)
    frame_width = frame_width or art
    local ink = bw:_chromeInk()
    local XWidget = Widget:extend{}
    function XWidget:getSize() return Geom:new{ w = art, h = art } end
    function XWidget:paintTo(bb, x, y)
        self.dimen = Geom:new{ x = x, y = y, w = art, h = art }
        -- test 39 (TK, m108 A): a line X like Bookshelf's own icons (was a thin stepped one)
        O.drawIcon("x", function(px_, py_, pw, ph) Color.paintRect(bb, px_, py_, pw, ph, ink) end,
            x, y, art, math.max(2, math.floor(art * 1.9 / 24 + 0.5)))
    end
    local btn = bw:_wrapAsFooterButton(XWidget:new{}, frame_width, focused, function()
        closeShelfFrom(bw)
        return true
    end)
    bw._burger_dimen = btn.dimen
    return btn
end

-- 2.1.5: a book opened from Bookshelf with its Cover opening effect opens
-- "seamlessly": the book arrives with a light refresh, and Bookshelf asks for one
-- full refresh to clear the shelf from the screen. It asks while the book is still
-- loading (its onReaderReady), and a repaint during the load can use it up while
-- only the shelf is on screen (TK's log: the flash drew the shelf and the hidden
-- "Opening file" box, then the book came with a light refresh), so the cover stayed
-- as a ghost on the page. Here Bookshelf's early one is dropped and the full refresh
-- is asked for once the book is on screen. One flash, after the book is there.
local seamless_shelf -- the shelf that's opening a book, until KOReader shows it
local function hookSeamlessOpen(BW)
    if BW._orbitshelf_seamless_open then return end
    if type(BW._launchReader) ~= "function" then
        O.remember(BW, "_launchReader") -- reports it missing
        return
    end
    BW._orbitshelf_seamless_open = true
    O.remember(BW, "_launchReader")
    local orig_launch = BW._launchReader
    -- (a left-over one is harmless: it only counts while Bookshelf's own flag is set)
    BW._launchReader = function(self, ...)
        seamless_shelf = self
        return orig_launch(self, ...)
    end
    local okR, ReaderUI = pcall(require, "apps/reader/readerui")
    if not okR or type(ReaderUI) ~= "table" or type(ReaderUI.doShowReader) ~= "function"
            or ReaderUI._orbitshelf_seamless_open then
        return
    end
    ReaderUI._orbitshelf_seamless_open = true
    local orig_show = ReaderUI.doShowReader
    ReaderUI.doShowReader = function(self, file, provider, seamless, ...)
        local bw = seamless_shelf
        seamless_shelf = nil
        local mine = false
        if seamless and type(bw) == "table" and bw._seamless_open_full_pending then
            bw._seamless_open_full_pending = nil
            mine = true
        end
        local res = orig_show(self, file, provider, seamless, ...)
        -- the book is in the window stack now (not if it couldn't open, or if a
        -- password prompt is still waiting: nothing to do then)
        if mine and type(ReaderUI.instance) == "table" then
            pcall(function() UIManager:setDirty("all", "full") end)
        end
        return res
    end
end

local function hookFlatClose(BW)
    if BW._orbitshelf_flat_close then return end
    BW._orbitshelf_flat_close = true

    if type(BW._buildStartMenuIcon) == "function" then
        O.remember(BW, "_buildStartMenuIcon")
        local orig_icon = BW._buildStartMenuIcon
        BW._buildStartMenuIcon = function(self, focused, frame_width, ...)
            if cfg.close_only_menu then
                local ok, btn = pcall(buildCloseXIcon, self, focused, frame_width)
                if ok and btn then return btn end
                logger.warn(TAG, "close X build failed, using stock hamburger:", btn)
            end
            return orig_icon(self, focused, frame_width, ...)
        end
    end

    if type(BW._openStartMenu) == "function" then
        O.remember(BW, "_openStartMenu")
        local orig_open = BW._openStartMenu
        BW._openStartMenu = function(self, force, ...)
            if cfg.close_only_menu and (force or self:_startMenuPosition() ~= "off") then
                closeShelfFrom(self)
                return
            end
            return orig_open(self, force, ...)
        end
    end
end

local function hookCloseOnlyMenu()
    local ok, StartMenu = pcall(require, "lib/bookshelf_start_menu")
    if not ok or type(StartMenu) ~= "table" then return end
    if not StartMenu._orbitshelf_close_hooked then
        StartMenu._orbitshelf_close_hooked = true

        -- Hamburger menu → only "Close Bookshelf"
        if type(StartMenu._loadItems) == "function" then
            O.remember(StartMenu, "_loadItems")
            local orig_load = StartMenu._loadItems
            StartMenu._loadItems = function(self, ...)
                if not cfg.close_only_menu then
                    return orig_load(self, ...)
                end
                return {
                    {
                        id = "orbitshelf_close",
                        type = "action",
                        label = _("Close Bookshelf"),
                        internal = "close", -- stock path also closes the shelf
                    },
                }
            end
        end

        -- Tap Close → dismiss menu, then close Bookshelf (always)
        if type(StartMenu._activate) == "function" then
            O.remember(StartMenu, "_activate")
            local orig_act = StartMenu._activate
            StartMenu._activate = function(self, entry, ...)
                if cfg.close_only_menu and isCloseEntry(entry) then
                    local bw = self.bw
                    if type(self._close) == "function" then
                        pcall(self._close, self)
                    else
                        pcall(UIManager.close, UIManager, self)
                    end
                    UIManager:nextTick(function()
                        if bw and type(bw.onClose) == "function" then
                            pcall(function() bw:onClose() end)
                            pcall(function() UIManager:setDirty("all", "full") end)
                        else
                            closeBookshelf()
                        end
                    end)
                    return
                end
                return orig_act(self, entry, ...)
            end
        end

        -- Panel hangs left / right when Close Control says so
        if type(StartMenu.open) == "function" then
            O.remember(StartMenu, "open")
            local orig_open = StartMenu.open
            StartMenu.open = function(bw, bottom_inset, burger_dimen, context, burger_art, anchor_top, side_override, ...)
                if cfg.close_only_menu then
                    local side = closeMenuSide()
                    if side then side_override = side end
                end
                return orig_open(bw, bottom_inset, burger_dimen, context, burger_art, anchor_top, side_override, ...)
            end
        end
    end

    -- Hamburger on the same side as Close Control (left/right)
    local okW, BW = pcall(require, "lib/bookshelf_widget")
    if okW and type(BW) == "table" then
        hookFlatClose(BW)
        hookSeamlessOpen(BW)
    end
    if okW and type(BW) == "table" and type(BW._startMenuPosition) == "function"
            and not BW._orbitshelf_close_side then
        BW._orbitshelf_close_side = true
        O.remember(BW, "_startMenuPosition")
        local orig_pos = BW._startMenuPosition
        BW._startMenuPosition = function(self, ...)
            if cfg.close_only_menu then
                local side = closeMenuSide()
                if side then return side end
            end
            return orig_pos(self, ...)
        end
    end
end

-- ---- Footer critter (replaces bottom page nav) ------------------------------------
-- Same sprite/bubble path as Quick Shelf / SimpleUI. Says page, book count,
-- and which shelf you're on. Swipe still pages the shelf; tap the critter for
-- another remark; left/right edges of the strip still step pages.

-- SimpleUI 3.2 renamed its module files (modules/module_x -> modules/sui_module_x,
-- modules/critter/x -> modules/critter/sui_x, module_stats_provider ->
-- infra/stats/sui_stats_provider). Every lookup tries the new name, then the old,
-- so this works with SimpleUI 3.1 and 3.2.
local function suiNew(name)
    if type(name) ~= "string" then return nil end
    if name == "modules/module_stats_provider" then return "infra/stats/sui_stats_provider" end
    local dir, base = name:match("^(modules/[%w_]+)/([%w_]+)$")
    if dir and not base:find("^sui_") then return dir .. "/sui_" .. base end
    base = name:match("^modules/([%w_]+)$")
    if base and not base:find("^sui_") then return "modules/sui_" .. base end
    return nil
end
local function suiLoaded(name)
    local n = suiNew(name)
    return (n and package.loaded[n]) or package.loaded[name]
end
local function suiRequire(name)   -- like pcall(require, name)
    local n = suiNew(name)
    if n then
        if package.loaded[n] ~= nil then return true, package.loaded[n] end
        local ok, mod = pcall(require, n)
        if ok then return ok, mod end
    end
    return pcall(require, name)
end

local function sui(name)
    local m = suiLoaded(name)
    if m ~= nil then return m end
    local ok, mod = suiRequire(name)
    return ok and mod or nil
end

local BASE_MOOD = {
    reading = "neutral", proud = "cheer", hungry = "curious", cozy = "sleepy",
    dreamy = "sleepy", sipping = "happy", festive = "happy", spooky = "surprised",
}

local function critterId(Assets)
    local tw = G_reader_settings and G_reader_settings:readSetting("simpleui_mod")
    local mix = type(tw) == "table" and type(tw.critter_mix) == "table" and tw.critter_mix or nil
    if mix and #mix >= 2 then
        local turn = type(Assets.tw_turn) == "number" and Assets.tw_turn or (tonumber(os.date("%j")) or 0)
        return mix[(turn % #mix) + 1]
    end
    local CS = sui("modules/critter/settings")
    if type(CS) == "table" and type(CS.pick) == "function" then
        local ok, id = pcall(CS.pick)
        if ok and id ~= nil then return id end
    end
    local Store = sui("infra/sui_store")
    if type(Store) == "table" and type(Store.get) == "function" then
        local ok, id = pcall(Store.get, Store, "simpleui_hs_critter_pick")
        if ok then return id end
    end
end

local _footer_remark_i = 0
local _session_seed = os.time() % 9973
local _recent, RECENT_MAX = {}, 10
local _pick_cache = nil -- { key = ..., line = ... }: one pick per page / tap / shelf
local function resetPick() _pick_cache = nil end

-- UTF-8 safe clip with an ellipsis.
local function clip(s, n)
    s = tostring(s or "")
    local count, i, len = 0, 1, #s
    while i <= len do
        count = count + 1
        if count > n then
            return (s:sub(1, i - 1):gsub("%s+$", "")) .. "…"
        end
        local c = s:byte(i)
        i = i + (c >= 240 and 4 or c >= 224 and 3 or c >= 192 and 2 or 1)
    end
    return s
end

local function quoted(t) return "“" .. clip(t, 22) .. "”" end

local function strHash(s)
    local h = 0
    for i = 1, #s do h = (h * 31 + s:byte(i)) % 100003 end
    return h
end

-- Where the shelf is right now, read from the fields Bookshelf really keeps:
-- page (set by _syncPageFromCursor), _total_pages, _total_items, _cursor,
-- _viewSize(), _chipLabel() and _page_items.
local function shelfFacts(bw)
    local f = { page = 1, pages = 1, books = 0, first = 1, last = 1, shelf = "", items = {} }
    pcall(function()
        f.pages = math.max(1, tonumber(bw._total_pages) or 1)
        -- test 40 (TK: "in 133 books, i had 2 pages but kept saying 1/1"): a spine shelf's
        -- pages hold different numbers of books; Bookshelf's page map knows the real count
        local spine = type(bw._isSpineMode) == "function" and bw:_isSpineMode()
        if spine and type(bw._spineTotalPages) == "function" then
            local okT, n = pcall(bw._spineTotalPages, bw)
            if okT and tonumber(n) then f.pages = math.max(1, n) else f.approx = true end
            f.spine = true
        end
        f.books = math.max(tonumber(bw._spine_books_total) or 0, tonumber(bw._total_items) or 0)
        local view = 0
        if type(bw._viewSize) == "function" then view = tonumber(bw:_viewSize()) or 0 end
        local cursor = tonumber(bw._cursor) or 1
        f.first = cursor
        local last = view > 0 and (cursor + view - 1) or cursor
        -- test 42 (TK's screenshot Dec 18, 9:05 PM: 'Books 10-91 of 1024' on Series as spines):
        -- a spine page holds its own number of books; the cover view's count doesn't apply
        if f.spine then
            last = cursor
            if not f.approx and type(bw._spineCursorForPage) == "function" and type(bw._spinePageIndexForCursor) == "function" then
                pcall(function()
                    local pg = bw:_spinePageIndexForCursor(cursor)
                    local nxt = pg and bw:_spineCursorForPage(pg + 1)
                    if tonumber(nxt) and nxt > cursor then last = nxt - 1 end
                end)
            end
        end
        if f.books > 0 and last > f.books then last = f.books end
        f.last = math.max(last, f.first)
        local page = tonumber(bw.page)
        if f.spine and type(bw._spinePageIndexForCursor) == "function" then
            local okI, n = pcall(bw._spinePageIndexForCursor, bw, cursor)
            if okI and tonumber(n) then page = n end
        end
        if not page and view > 0 then page = math.ceil(f.last / view) end
        f.page = math.max(1, math.min(page or 1, f.pages))
        if type(bw._chipLabel) == "function" then
            f.shelf = tostring(bw:_chipLabel() or "")
        end
        if type(bw._page_items) == "table" then f.items = bw._page_items end
    end)
    if f.shelf == "" then f.shelf = _("this shelf") end
    f.total_pages = f.pages -- the nav-state code below still reads this name
    return f
end

local function pageInfo(f)
    -- test 42: a big spine shelf without Bookshelf's page map only knows where it starts
    if f.approx then return T(_("From book %1 of %2 · %3"), f.first, f.books, clip(f.shelf, 16)) end
    return string.format(_("Page %d of %d · %s"), f.page, f.pages, clip(f.shelf, 16))
end

-- ---- Kind 1: where you are -------------------------------------------------------

local function pageLines(f)
    local L = {}
    local function add(mood, text, sub) L[#L + 1] = { mood = mood, text = text, sub = sub } end
    if f.approx then
        add("curious", T(_("From book %1 of %2."), f.first, f.books), clip(f.shelf, 20))
        add("happy", T(_("Browsing %1."), clip(f.shelf, 20)), pageInfo(f))
        return L
    end
    add("curious", string.format(_("Page %d of %d."), f.page, f.pages), f.books > 0
        and string.format(_("%d books on %s"), f.books, clip(f.shelf, 16)) or nil)
    add("reading", string.format(_("You're on page %d."), f.page))
    add("happy", T(_("Browsing %1."), clip(f.shelf, 20)), string.format(_("Page %d / %d"), f.page, f.pages))
    if f.books > 0 and f.last > f.first then
        add("neutral", string.format(_("Books %d–%d of %d."), f.first, f.last, f.books),
            string.format(_("Page %d · %s"), f.page, clip(f.shelf, 16)))
    end
    if f.page <= 1 then add("curious", _("Page 1. The very beginning."), pageInfo(f)) end
    if f.page >= f.pages and f.pages > 1 then add("party", string.format(_("Page %d. That's the last one!"), f.page), pageInfo(f)) end
    return L
end

-- ---- Kind 2: witty ---------------------------------------------------------------

local function wittyLines(f)
    local p, pages, n = f.page, f.pages, f.books
    local shelf = clip(f.shelf, 18)
    local L = {}
    local function add(mood, text) L[#L + 1] = { mood = mood, text = text } end
    if not f.approx then add("playful", string.format(_("Page %d. The books are behaving."), p)) end
    add("playful", _("I judge books by their covers. Sorry."))
    add("neutral", _("Browsing is just reading's warm-up."))
    add("happy", _("Another page, another maybe."))
    add("curious", T(_("%1 sends its regards."), shelf))
    add("playful", _("Tap me again. I have opinions."))
    add("neutral", _("Somebody has to keep the spines in line."))
    if not f.approx then add("curious", string.format(_("Page %d of %d. Still counting."), p, pages)) end
    add("happy", _("No dust here. I checked."))
    add("playful", _("You can't read them all tonight. Try anyway."))
    add("cheer", _("Every one of these started as someone's idea."))
    add("curious", _("That cover is doing a lot of work."))
    add("playful", _("Shelves don't judge. I do, a little."))
    add("reading", _("Pick one. The others will understand."))
    add("neutral", T(_("%1 again? Loyal."), shelf))
    if p == 1 then add("curious", _("Page one. Where every good pile starts.")) end
    if not f.approx and pages > 1 and p >= pages then add("party", _("Last page. The shelf ran out before the books did.")) end
    if not f.approx and pages >= 10 then add("surprised", string.format(_("%d pages of shelf. Brave."), pages)) end
    if n > 0 and n <= 3 then add("cozy", _("Tiny shelf. Very curated.")) end
    if n == 0 then add("sad", _("Empty shelf. So much potential.")) end
    if n >= 100 then add("playful", string.format(_("%d books. Bold of you to keep browsing."), n)) end
    local h = tonumber(os.date("%H")) or 12
    if h < 5 then add("sleepy", _("Browsing at this hour? Respect."))
    elseif h < 11 then add("happy", _("Morning browse. Tea first?"))
    elseif h >= 21 then add("dreamy", _("One more chapter, you said.")) end
    return L
end

-- ---- Kind 3: picks from what's on this shelf page --------------------------------

local function bookInfo(it)
    if type(it) ~= "table" or it.is_folder then return nil end
    local title = it.display_title or it.title
    if type(title) ~= "string" or title == "" then return nil end
    local author = it.author
    if (not author or author == "") and type(it.authors) == "table" then author = it.authors[1] end
    if type(author) ~= "string" or author == "" then author = nil end
    local pct = tonumber(it.percent_finished or it.book_pct)
    local st = it.status or it.read_status
    local state
    if st == "finished" or st == "complete" then state = "finished"
    elseif st == "on_hold" or st == "abandoned" then state = "hold"
    elseif st == "reading" or (pct and pct > 0 and pct < 1) then state = "reading"
    else state = "unread" end
    local series = type(it.series_name) == "string" and it.series_name ~= "" and it.series_name or nil
    return {
        title = title, author = author, pct = pct, state = state,
        series = series, series_num = it.series_num and tostring(it.series_num) or nil,
    }
end

local function recommendLines(f)
    local L = {}
    local function add(mood, text) L[#L + 1] = { mood = mood, text = text } end
    local books = {}
    for _i, it in ipairs(f.items or {}) do
        local b = bookInfo(it)
        if b then books[#books + 1] = b end
    end
    if #books == 0 then return L end

    local by_author, finished = {}, 0
    for _i, b in ipairs(books) do
        local t = quoted(b.title)
        if b.state == "reading" and b.pct then
            local pc = math.floor(b.pct * 100 + 0.5)
            if pc >= 80 then
                add("cheer", string.format(_("%s is %d%% done. One more push?"), t, pc))
            else
                add("reading", string.format(_("Back to %s? You're %d%% in."), t, pc))
            end
        elseif b.state == "hold" then
            add("sad", string.format(_("%s is on hold. It misses you."), t))
        elseif b.state == "unread" then
            if b.series and b.series_num and b.series_num ~= "1" and b.series_num ~= "0" then
                add("curious", string.format(_("%s #%s is still unread."), clip(b.series, 18), b.series_num))
            elseif b.series then
                add("hungry", string.format(_("Start the %s series?"), clip(b.series, 18)))
            elseif b.author then
                add("curious", string.format(_("%s by %s. Still unread."), t, clip(b.author, 20)))
            else
                add("curious", string.format(_("Still unread: %s."), t))
            end
            if b.author then
                by_author[b.author] = by_author[b.author] or {}
                table.insert(by_author[b.author], b.title)
            end
        else
            finished = finished + 1
        end
    end
    for author, titles in pairs(by_author) do
        if #titles >= 2 then
            add("playful", string.format(_("Two by %s: %s or %s?"), clip(author, 20), quoted(titles[1]), quoted(titles[2])))
        end
    end
    if #books >= 3 and finished == #books then
        add("proud", _("All read on this page. Impressive."))
    end
    return L
end

-- ---- Kind 4: shelf sayings (written for Bookshelf, no real person's words) --------

local SAYINGS = {
    "A shelf is a promise you keep making.",
    "Every book is a door with a spine.",
    "Unread books are just future evenings.",
    "Somewhere on this shelf is your next favourite.",
    "A good book leaves the light on for you.",
    "Read slowly. The ending isn't going anywhere.",
    "Books don't mind waiting. They're good at it.",
    "One more chapter is how every night begins.",
    "A full shelf is a quiet kind of wealth.",
    "Dog-ears are just love with a crease.",
    "The best bookmark is a good excuse.",
    "Every cover hides a weather system.",
    "A page is a small room with a big window.",
    "Borrowed books always know the way home.",
    "Rainy day, tall stack. That's the plan.",
    "Some books are meals. Some are snacks. Both count.",
    "It's fine to quit a book. Shelves forgive.",
    "A shelf remembers everything you meant to read.",
    "Spines in a row, stories in a crowd.",
    "Your to-read pile is optimism, stacked.",
    "The first line is a handshake.",
    "Every library starts with one more book.",
    "Quiet rooms are where books talk loudest.",
    "Stories keep. Take your time.",
    "Browse like you have all afternoon.",
    "Reading is time travel with better seats.",
    "A bookmark is a pause button made of paper.",
    "Don't rush the ending. It's earned.",
    "The right book finds you on the right page.",
    "Coffee cools. Good chapters stay warm.",
    "Browsing is choosing in slow motion.",
    "Every story started as someone's quiet hour.",
    "Small screen, big world.",
    "Future you will thank you for this pile.",
    "Comfort is a book you've already read twice.",
    "The shelf is full. The evening is free.",
}

-- Optional: add your own to koreader/settings/orbitshelf/quotes.txt (2.2.17; before:
-- settings/orbitshelf-quotes.txt, moved over once), one per
-- line, as `quote` or `quote | author`. Re-read when the file changes.
local _user_quotes = { mtime = nil, list = {} }
local function userQuotes()
    local ok, DataStorage = pcall(require, "datastorage")
    if not ok or type(DataStorage) ~= "table" or type(DataStorage.getSettingsDir) ~= "function" then
        return _user_quotes.list
    end
    local path = O.dataFile("quotes.txt", DataStorage:getSettingsDir() .. "/orbitshelf-quotes.txt")
    local attr = lfs.attributes(path)
    local mtime = attr and attr.modification or false
    if mtime == _user_quotes.mtime then return _user_quotes.list end
    _user_quotes.mtime = mtime
    _user_quotes.list = {}
    if not attr then return _user_quotes.list end
    pcall(function()
        for line in io.lines(path) do
            line = line:gsub("^%s+", ""):gsub("%s+$", "")
            if line ~= "" and line:sub(1, 1) ~= "#" then
                local text, author = line:match("^(.-)%s*|%s*(.+)$")
                table.insert(_user_quotes.list, { text = text or line, author = author })
            end
        end
    end)
    return _user_quotes.list
end

local function quoteLines(f)
    local L = {}
    for _i, s in ipairs(SAYINGS) do
        L[#L + 1] = { mood = (#L % 3 == 0) and "dreamy" or "reading", text = "“" .. s .. "”" }
    end
    for _i, q in ipairs(userQuotes()) do
        L[#L + 1] = {
            mood = "reading", text = "“" .. q.text .. "”",
            sub = q.author and ("— " .. clip(q.author, 18) .. (f.approx and "" or (" · " .. string.format(_("p. %d/%d"), f.page, f.pages)))) or nil,
        }
    end
    return L
end

-- ---- Pick one line ----------------------------------------------------------------

local function recentHas(text)
    for _i, t in ipairs(_recent) do if t == text then return true end end
    return false
end

local function remember(text)
    table.insert(_recent, text)
    while #_recent > RECENT_MAX do table.remove(_recent, 1) end
end

local KIND_POOLS = {
    page = pageLines, witty = wittyLines, recs = recommendLines, quotes = quoteLines,
}

local function enabledKinds()
    local order = {}
    if cfg.critter_say_page then order[#order + 1] = "page" end
    if cfg.critter_say_witty then order[#order + 1] = "witty" end
    if cfg.critter_say_recs then order[#order + 1] = "recs" end
    if cfg.critter_say_quotes then order[#order + 1] = "quotes" end
    if #order == 0 then order[1] = "page" end
    return order
end

-- One line per (page, tap, shelf) so a repaint doesn't change what it says; every
-- tap or page turn moves to the next kind (page → witty → picks → sayings) and
-- steps over anything said in the last few lines.
local function pickFooterLine(bw)
    local f = shelfFacts(bw)
    local order = enabledKinds()
    local key = table.concat({
        f.page, f.pages, f.books, f.shelf, _footer_remark_i, table.concat(order, ","),
    }, "|")
    if _pick_cache and _pick_cache.key == key then return _pick_cache.line end

    local shelf_h = strHash(f.shelf)
    local start = (_footer_remark_i + f.page + shelf_h + _session_seed) % #order
    local chosen, chosen_kind
    for k = 0, #order - 1 do
        local kind = order[((start + k) % #order) + 1]
        local pool = KIND_POOLS[kind](f)
        if #pool > 0 then
            local base = (_session_seed + f.page * 31 + _footer_remark_i * 17 + shelf_h + #pool * 7) % #pool
            for j = 0, #pool - 1 do
                local cand = pool[((base + j) % #pool) + 1]
                if not recentHas(cand.text) then chosen = cand break end
            end
            chosen = chosen or pool[base + 1]
            chosen_kind = kind
            break
        end
    end
    chosen = chosen or { mood = "happy", text = string.format(_("Page %d of %d."), f.page, f.pages) }
    chosen_kind = chosen_kind or "page"
    local line = { mood = chosen.mood, text = chosen.text, sub = chosen.sub or pageInfo(f) }
    remember(line.text)
    _pick_cache = { key = key, line = line }
    package.loaded["orbitshelf_critter_last"] = {
        kind = chosen_kind, text = line.text, sub = line.sub, mood = line.mood,
        page = f.page, pages = f.pages, books = f.books, shelf = f.shelf,
        on_page = #(f.items or {}),
    }
    return line
end

-- The critter strip: the message and its detail written straight onto the footer bar
-- (the bar's own ink, centred in the visible bar), and the critter at the right end,
-- sized to the bar. h is the footer row's height; the visible bar is its top part, the
-- rest is tap area below it (Bookshelf's 12 dp).
-- width / height of a critter image, read once per file (nil when it can't be read)
local critter_aspects = {}
local function critterAspect(path)
    local a = critter_aspects[path]
    if a ~= nil then return a or nil end
    local ok, bb = pcall(function() return require("ui/renderimage"):renderImageFile(path, false) end)
    if ok and bb then
        local w, h = bb:getWidth(), bb:getHeight()
        pcall(bb.free, bb)
        a = (h > 0) and (w / h) or false
    else
        a = false
    end
    critter_aspects[path] = a
    return a or nil
end

-- 2.1.8: the same critter for Reading Stats (the trail's camp and its nap), at most
-- max_w x max_h, in a mood (falls back like the footer's). nil without SimpleUI.
function O.critterSprite(mood, max_w, max_h)
    local Sprite = sui("modules/critter/sprite")
    local Assets = sui("modules/critter/assets")
    if not (type(Sprite) == "table" and type(Assets) == "table" and type(Assets.get) == "function") then return nil end
    local want = critterId(Assets)
    local entry = Assets.get(want)
    if type(entry) == "table" and want and entry.id ~= want and type(Assets.list) == "function" then
        for _i, e in ipairs(Assets.list()) do
            if e.id == want then entry = e break end
        end
    end
    local path = entry and (Assets.imagePath(entry, mood)
        or (BASE_MOOD[mood] and Assets.imagePath(entry, BASE_MOOD[mood]))
        or Assets.imagePath(entry, "happy"))
    if not path then return nil end
    local aspect = critterAspect(path)
    local box_w = aspect and math.min(max_w, math.max(1, math.floor(max_h * aspect + 0.5))) or max_w
    local sp = Sprite:new{ path = path, max_w = box_w, max_h = max_h }
    if sp.dimen and sp.dimen.w > 0 then return sp end
    return nil
end

local function buildFooterCritter(bw, max_w, h)
    local Screen = require("device").screen
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local HorizontalSpan = require("ui/widget/horizontalspan")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local VerticalSpan = require("ui/widget/verticalspan")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local LeftContainer = require("ui/widget/container/leftcontainer")
    local TextWidget = require("ui/widget/textwidget")
    local Blitbuffer = require("ffi/blitbuffer")
    local Font = require("ui/font")
    local Geom = require("ui/geometry")
    local line = pickFooterLine(bw)
    local mood = line.mood or "happy"
    local message, detail = line.text, line.sub

    local cap_h = h - Screen:scaleBySize(12)
    local pad = Screen:scaleBySize(3)
    local inner_h = math.max(Screen:scaleBySize(16), cap_h - 2 * pad)

    -- the critter, when SimpleUI's modules are there
    local sprite
    pcall(function()
        local Sprite = sui("modules/critter/sprite")
        local Assets = sui("modules/critter/assets")
        if not (type(Sprite) == "table" and type(Assets) == "table" and type(Assets.get) == "function") then return end
        local want = critterId(Assets)
        local entry = Assets.get(want)
        if type(entry) == "table" and want and entry.id ~= want and type(Assets.list) == "function" then
            for _i, e in ipairs(Assets.list()) do
                if e.id == want then entry = e break end
            end
        end
        local path = entry and (Assets.imagePath(entry, mood)
            or (BASE_MOOD[mood] and Assets.imagePath(entry, BASE_MOOD[mood]))
            or Assets.imagePath(entry, "happy"))
        if not path then return end
        -- SimpleUI scales a big critter image to exactly the box it is given, so the
        -- box keeps the image's own shape (a wide box stretched the critter)
        -- 1.3.12: the critter takes the bar's whole height (the text keeps its padding),
        -- a little bigger and easier to see (TK)
        local crit_h = math.max(inner_h, cap_h - Screen:scaleBySize(1))
        local box_w = math.floor(max_w * 0.26)
        local aspect = critterAspect(path)
        if aspect then box_w = math.min(box_w, math.max(1, math.floor(crit_h * aspect + 0.5))) end
        -- shadow: SimpleUI 3.0.3's ground shadow, like the home screen critter (older builds ignore it)
        local sp = Sprite:new{ path = path, max_w = box_w, max_h = crit_h, shadow = true }
        if sp.dimen and sp.dimen.w > 0 then sprite = sp end
    end)

    local gap = Screen:scaleBySize(6)
    local text_w = max_w - (sprite and (sprite.dimen.w + gap) or 0) - pad
    if text_w < Screen:scaleBySize(40) then
        sprite = nil
        text_w = max_w - pad
    end

    -- the bar's ink, so it reads on a dark or a light bar
    local ink = Blitbuffer.COLOR_BLACK
    pcall(function() if bw and type(bw._chromeInk) == "function" then ink = bw:_chromeInk() or ink end end)
    -- the detail a little softer than the message, but still easy to read: light
    -- grey on a dark bar, dark grey on a light one (it was the other way round,
    -- dark on dark, and faded out)
    local detail_ink = ink
    pcall(function()
        local a = ink.getColor8 and ink:getColor8().a or 0
        detail_ink = Blitbuffer.gray(a >= 128 and 0.15 or 0.75)
    end)

    -- the biggest type that fits the bar: message over detail
    local text_block
    for size = 15, 8, -1 do
        local msg = TextWidget:new{ text = message or "", face = Font:getFace("xx_smallinfofont", size),
                                    bold = true, fgcolor = ink, max_width = text_w }
        local det = detail and detail ~= "" and TextWidget:new{ text = detail,
                                    face = Font:getFace("xx_smallinfofont", math.max(7, size - 3)),
                                    fgcolor = detail_ink, max_width = text_w } or nil
        local total = msg:getSize().h + (det and det:getSize().h or 0)
        if total <= inner_h or size == 8 then
            local vg = VerticalGroup:new{ align = "left", msg }
            if det then vg[#vg + 1] = det end
            text_block = vg
            break
        end
        msg:free()
        if det then det:free() end
    end

    local row = HorizontalGroup:new{ align = "center" }
    row[#row + 1] = LeftContainer:new{ dimen = Geom:new{ w = text_w, h = inner_h }, text_block }
    if sprite then
        row[#row + 1] = HorizontalSpan:new{ width = gap }
        row[#row + 1] = sprite
    end
    -- centred in the visible bar; the tap area below it is left as space
    local strip = VerticalGroup:new{ align = "left" }
    strip[#strip + 1] = CenterContainer:new{ dimen = Geom:new{ w = max_w, h = cap_h }, row }
    if h > cap_h then strip[#strip + 1] = VerticalSpan:new{ width = h - cap_h } end
    return strip, line
end

-- test 39 (TK, m109): Go to page, from holding the critter. A grid shelf: shortcuts to
-- pages (all of them up to 12, else first, last and evenly between, the current one
-- marked), ‹ › a page, and Type A Page… (Bookshelf's own box: a page, a letter or text).
-- A spine shelf counts books, not pages: Bookshelf's own box straight away.
function O.goToPage(bw)
    if type(bw) ~= "table" then return end
    local spine = type(bw._isSpineMode) == "function" and bw:_isSpineMode()
    if spine or not O.Sheet then
        if type(bw._openPageJump) == "function" then bw:_openPageJump() end
        return
    end
    local f = shelfFacts(bw)
    local pages, cur = f.pages, f.page
    local function jump(n)
        n = math.max(1, math.min(pages, n))
        local view = type(bw._viewSize) == "function" and bw:_viewSize() or 1
        O.goToItem(bw, math.max(1, (n - 1) * view + 1))
        if type(bw._clampCursor) == "function" then bw:_clampCursor() end
        if type(bw._syncPageFromCursor) == "function" then bw:_syncPageFromCursor() end
        if type(bw._swapShelvesInPlace) == "function" then bw:_swapShelvesInPlace()
        elseif type(bw._rebuild) == "function" then bw:_rebuild() end
    end
    local list, seen = {}, {}
    local function add(n) if n >= 1 and n <= pages and not seen[n] then seen[n] = true list[#list + 1] = n end end
    if pages <= 12 then
        for n = 1, pages do add(n) end
    else
        for i = 0, 10 do add(1 + math.floor(i * (pages - 1) / 10 + 0.5)) end
        add(cur)
        table.sort(list)
    end
    local dlg
    local chips = {}
    for _i, n in ipairs(list) do
        chips[#chips + 1] = { text = tostring(n), fill = n == cur, keep = true,
            callback = function() UIManager:close(dlg) jump(n) end }
    end
    local rows = {}
    for i = 1, #chips, 6 do
        local r = {}
        for j = i, math.min(i + 5, #chips) do r[#r + 1] = chips[j] end
        rows[#rows + 1] = { kind = "pills", list = r }
    end
    rows[#rows + 1] = { kind = "pills", list = {
        { text = "‹", keep = true, enabled = cur > 1, callback = function() UIManager:close(dlg) jump(cur - 1) end },
        { text = "›", keep = true, enabled = cur < pages, callback = function() UIManager:close(dlg) jump(cur + 1) end },
        { text = _("Type A Page…"), keep = true, callback = function()
            UIManager:close(dlg)
            if type(bw._openPageJump) == "function" then bw:_openPageJump() end
        end },
    } }
    dlg = O.Sheet.show({ title = _("Go To Page"), subtitle = T(_("Page %1 of %2 · %3"), cur, pages, f.shelf),
        sections = { { colour = "blue", plain = true, items = rows } } })
end

-- the footer row drawn again in place (a new remark, the page picker opening or closing)
local function refreshFooter(bw)
    if not (bw and bw._overlap_group and type(bw._buildFooterRow) == "function") then return end
    local Screen = require("device").screen
    local d = bw._layout_dims or bw._dims
    local idx = d and d.footer_overlap_idx
    if not (d and d.content_w and idx) then
        -- test 41 (TK's log Dec 18, 4:26 PM: the picker opened and closed unseen): Bookshelf
        -- 6.9 has no footer slot to swap, so the shelf is rebuilt, and that needs its own redraw
        if type(bw._rebuild) == "function" then
            bw:_rebuild()
            UIManager:setDirty(bw, "ui")
        end
        return
    end
    local footer_h = d.FOOTER_H or Screen:scaleBySize(36)
    local new_row = bw:_buildFooterRow(d.content_w, bw._total_pages or 1, footer_h)
    local BottomContainer = require("ui/widget/container/bottomcontainer")
    local Geom = require("ui/geometry")
    local margin = d.FOOTER_BOTTOM_MARGIN or 0
    bw._overlap_group[idx] = BottomContainer:new{
        dimen = Geom:new{ w = bw.width, h = (bw.height or Screen:getHeight()) - margin },
        new_row,
    }
    UIManager:setDirty(bw, "ui")
end

-- test 48: to a book, as Bookshelf goes there: 7.0 keeps how far into a big folder a page starts,
-- so every jump goes through its _goToItem; before it, the cursor and the pages walked are set
local function goToItem(bw, cursor, place)
    if type(bw._goToItem) == "function" then
        if pcall(bw._goToItem, bw, cursor, place) and bw._cursor == cursor then return end
    end
    bw._cursor = cursor
    bw._spine_hist = {}
end
O.goToItem = goToItem

-- a page, the way Bookshelf's own Go To Page goes there (a spine shelf by its page map)
local function jumpTo(bw, n, by_book)
    local f = shelfFacts(bw)
    local from = f.page
    if by_book then
        -- a big spine shelf: straight to that book (its page starts there)
        n = math.max(1, math.min(math.max(1, f.books), math.floor(n)))
        from = f.first
        goToItem(bw, n)
    end
    n = by_book and n or math.max(1, math.min(f.pages, math.floor(n)))
    if not by_book then
        if f.spine and type(bw._spineCursorForPage) == "function" then
            local okC, cur, place = pcall(bw._spineCursorForPage, bw, n)
            if okC and cur then goToItem(bw, cur, type(place) == "table" and place or nil) end
        else
            local view = type(bw._viewSize) == "function" and bw:_viewSize() or 1
            goToItem(bw, math.max(1, (n - 1) * view + 1))
            if type(bw._clampCursor) == "function" then bw:_clampCursor() end
        end
    end
    if type(bw._clearDpadFocus) == "function" then pcall(bw._clearDpadFocus, bw) end
    bw._tap_selected_fp = nil
    if type(bw._syncPageFromCursor) == "function" then bw:_syncPageFromCursor() end
    bw._wipe_dir = n >= from and 1 or -1
    if type(bw._swapShelvesInPlace) == "function" then bw:_swapShelvesInPlace()
    elseif type(bw._rebuild) == "function" then bw:_rebuild() end
end

local PICKER_IDLE_S = 5
local MAP_MAX = 300 -- spine shelves up to this many books get Bookshelf's page map (it's slow past it)
-- test 42 (TK Dec 19: "Didnt bookshelf branch fix the footer page accuracy?"): a Bookshelf timed
-- as fast (orbitshelf_source.lua, the fix-658 branch) builds its page map quickly, so every
-- spine shelf gets it there; 6.9.0 keeps the 300 limit
local function mapMax()
    if O.bookshelfFast and O.bookshelfFast() then return math.huge end
    return MAP_MAX
end
-- the page map built, timed in the log
local function buildMap(bw, why)
    local t0 = O.perfNow and O.perfNow()
    local ok = pcall(bw._spinePageFirsts, bw, true)
    if cfg.diagnostics and t0 then
        logger.info(TAG, string.format("diag: spine page map (%s): %s in %d ms, %s pages", why, ok and "built" or "failed",
            O.perfNow() - t0, tostring(ok and bw:_spineTotalPages() or "?")))
    end
end
local function closePicker(bw)
    local pk = bw and bw._os_picker
    if not pk then return end
    if pk.idle then UIManager:unschedule(pk.idle) end
    bw._os_picker = nil
    refreshFooter(bw)
end
local function pickerTouched(bw)
    local pk = bw._os_picker
    if not pk then return end
    if pk.idle then UIManager:unschedule(pk.idle) end
    pk.idle = function()
        if bw._os_picker == pk then closePicker(bw) end
    end
    UIManager:scheduleIn(PICKER_IDLE_S, pk.idle)
end
-- test 40 (TK, m111 approved Dec 18): tap the critter: the footer turns into the page picker
local function openPicker(bw)
    if not bw then return end
    -- test 45 (TK, Dec 19: "remove number option and leave slider as only option")
    bw._os_picker = { mode = "slider" }
    local f = shelfFacts(bw)
    -- a spine shelf with no page map yet: "loading…", built a moment later (never at every draw).
    -- test 41 (TK's log Dec 18, 8:05 PM: the map for Series, 1,022 folders, took 5.5 s): only a
    -- small shelf gets its map; a big one is picked by book number (spines by book number, m111)
    if f.spine and type(bw._spineTotalPages) == "function" and not bw:_spineTotalPages() and f.books > mapMax() then
        bw._os_picker.by_book = true
    elseif f.spine and type(bw._spineTotalPages) == "function" and not bw:_spineTotalPages() then
        bw._os_picker.loading = true
        UIManager:scheduleIn(0.2, function()
            local pk = bw._os_picker
            if not pk then return end
            buildMap(bw, "picker")
            pk.loading = nil
            refreshFooter(bw)
            pickerTouched(bw)
        end)
    end
    refreshFooter(bw)
    pickerTouched(bw)
end
O.openPagePicker = openPicker

local function buildPicker(bw, strip_w, h)
    local Screen = require("device").screen
    local InputContainer = require("ui/widget/container/inputcontainer")
    local Geom = require("ui/geometry")
    local GestureRange = require("ui/gesturerange")
    local TextWidget = require("ui/widget/textwidget")
    local Font = require("ui/font")
    local Blitbuffer = require("ffi/blitbuffer")
    local Color = require("lib/bookshelf_color")
    local pk = bw._os_picker
    local f = shelfFacts(bw)
    local pages, cur = f.pages, f.page
    if pk.by_book then pages, cur = math.max(1, f.books), f.first end
    local ink = Blitbuffer.COLOR_BLACK
    pcall(function() if type(bw._chromeInk) == "function" then ink = bw:_chromeInk() or ink end end)
    local dark_ink = true
    pcall(function() dark_ink = (ink.getColor8 and ink:getColor8().a or 0) < 128 end)
    local paper = dark_ink and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK
    local soft = Blitbuffer.gray(dark_ink and 0.35 or 0.6)
    local s = function(v) return Screen:scaleBySize(v) end
    -- test 42 (TK's screenshots Dec 18, 9:01-9:03 PM: the picker sat over Bookshelf's own Home
    -- and X, two X's side by side): it fills only the middle of the footer and has no X of its
    -- own (tap the dot or the current page, or wait 5 s); the line is pulled in by the dot's size
    local chev_w, knob_r = s(44), s(20)
    local track_x0 = chev_w + s(8) + knob_r
    local track_w = math.max(s(40), strip_w - 2 * chev_w - s(16) - 2 * knob_r)
    local function rect(bb, x, y, w, hh, c) Color.paintRect(bb, x, y, w, hh, c) end
    local function disc(bb, cx, cy, r, c)
        for i = -r, r do
            local half = math.floor(math.sqrt(math.max(0, r * r - i * i)) + 0.5)
            rect(bb, cx - half, cy + i, 2 * half + 1, 1, c)
        end
    end
    local function label(t, size, bold, c, mw)
        return TextWidget:new{ text = t, face = Font:getFace("xx_smallinfofont", size), bold = bold, fgcolor = c, max_width = mw }
    end
    -- numbers: first, two either side, last
    local nums = {}
    if pk.mode == "numbers" then
        local seen = {}
        local function add(n) if n >= 1 and n <= pages and not seen[n] then seen[n] = true nums[#nums + 1] = n end end
        add(1)
        for n = cur - 2, cur + 2 do add(n) end
        add(pages)
        table.sort(nums)
    end
    local P = InputContainer:extend{}
    function P:getSize() return Geom:new{ w = strip_w, h = h } end
    local paintPicker
    function P:paintTo(bb, x, y)
        self.dimen = Geom:new{ x = x, y = y, w = strip_w, h = h }
        -- test 41: a drawing error is logged once, not lost
        local okD, err = pcall(paintPicker, self, bb, x, y)
        if not okD and not pk.paint_err then
            pk.paint_err = true
            logger.warn(TAG, "page picker: drawing failed:", err)
        end
    end
    paintPicker = function(self, bb, x, y)
        -- test 46 (TK, m133 approved: "need to move up a lil"): on the same centre line as
        -- Home and X (the strip's middle sat ~6 px below theirs)
        local cy = y + math.floor(h / 2) - s(6)
        -- test 45 (TK, m128): one page: just "page 1 of 1", no line, ticks or arrows
        if pages <= 1 and not pk.loading then
            local t = label(_("page 1 of 1"), 14, false, ink)
            t:paintTo(bb, x + math.floor((strip_w - t:getSize().w) / 2), cy - math.floor(t:getSize().h / 2))
            self.knob_x = nil
            return
        end
        local lt = label("‹", 22, true, cur > 1 and ink or soft)
        lt:paintTo(bb, x + math.floor((chev_w - lt:getSize().w) / 2), cy - math.floor(lt:getSize().h / 2))
        local gt = label("›", 22, true, cur < pages and ink or soft)
        gt:paintTo(bb, x + strip_w - chev_w + math.floor((chev_w - gt:getSize().w) / 2), cy - math.floor(gt:getSize().h / 2))
        local tx = x + track_x0
        if pk.loading then
            local t = label(_("loading…"), 13, false, ink)
            t:paintTo(bb, tx + math.floor((track_w - t:getSize().w) / 2), cy - math.floor(t:getSize().h / 2))
            return
        end
        if pk.mode == "numbers" then
            local items = {}
            for i, n in ipairs(nums) do
                if i > 1 and n - nums[i - 1] > 1 then items[#items + 1] = false end
                items[#items + 1] = n
            end
            local cell = math.min(s(52), math.floor(track_w / math.max(1, #items)))
            local total = cell * #items
            local px0 = tx + math.floor((track_w - total) / 2)
            self.cells = {}
            for i, n in ipairs(items) do
                local cx = px0 + (i - 1) * cell + math.floor(cell / 2)
                if n == false then
                    local t = label("…", 14, false, soft)
                    t:paintTo(bb, cx - math.floor(t:getSize().w / 2), cy - math.floor(t:getSize().h / 2))
                else
                    local on = n == cur
                    if on then disc(bb, cx, cy, math.floor(math.min(cell, s(44)) / 2) - 1, ink) end
                    local t = label(tostring(n), 14, on, on and paper or ink, cell)
                    t:paintTo(bb, cx - math.floor(t:getSize().w / 2), cy - math.floor(t:getSize().h / 2))
                    self.cells[#self.cells + 1] = { x0 = px0 + (i - 1) * cell - x, x1 = px0 + i * cell - x, n = n }
                end
            end
            return
        end
        -- the slider: a line, ticks at quarters, the dot with its page number
        -- test 45 (TK, m128): in OrbitShelf's colours, as the hold-Home pills (Look › Popup
        -- Style): Rainbow: the line filled to your page in the colour cycle, the dot edged in
        -- the colour where it sits; Solid: its colour; Standard (and grey screens): plain
        local show = self.drag or cur
        local frac = pages > 1 and (show - 1) / (pages - 1) or 0
        local lw = s(4)
        local PAL, style = nil, "standard"
        pcall(function()
            PAL = O.Sheet.palette()
            style = O.Sheet.style(PAL) or "standard"
        end)
        local Sheet = O.Sheet
        local filled = math.floor(track_w * frac)
        rect(bb, tx, cy - math.floor(lw / 2), track_w, lw, soft)
        local edge_k -- { v, rgb } for the dot's edge, or nil for ink
        if PAL and style == "rainbow" and Sheet then
            -- test 48 (m135): blended, red at the first page to pink at the last
            Sheet.ramp(bb, tx, cy - math.floor(lw / 2), filled, lw, PAL, track_w)
            edge_k = Sheet.rampHue(PAL, frac)
        elseif PAL and style == "solid" and Sheet then
            edge_k = Sheet.solid(PAL)
            if edge_k then Sheet.fill(bb, tx, cy - math.floor(lw / 2), filled, lw, edge_k) end
        end
        if not edge_k then rect(bb, tx, cy - math.floor(lw / 2), filled, lw, ink) end
        for q = 0, 4 do rect(bb, tx + math.floor(track_w * q / 4) - 1, cy - s(7), 2, s(14), soft) end
        local r = knob_r
        local kx = tx + filled
        self.knob_x = kx - x
        -- the dot (as m128): its middle in the footer's ink, the page number on it in the
        -- footer's paper, edged in the colour (Standard: the paper colour, a plain ring)
        if edge_k and Sheet then
            Sheet.roundFill(bb, kx - r, cy - r, 2 * r + 1, 2 * r + 1, r, edge_k)
        else
            disc(bb, kx, cy, r, paper)
        end
        disc(bb, kx, cy, r - s(4), ink)
        local t = label(tostring(show), show >= 10000 and 8 or (show >= 1000 and 10 or 13), true, paper, 2 * r - s(6))
        t:paintTo(bb, kx - math.floor(t:getSize().w / 2), cy - math.floor(t:getSize().h / 2))
    end
    local w = P:new{}
    w.dimen = Geom:new{ w = strip_w, h = h }
    local function zone(pos)
        local d = w.dimen
        if not (pos and d and d.x) then return nil end
        local rx = pos.x - d.x
        if rx < chev_w then return "prev" end
        if rx >= strip_w - chev_w then return "next" end
        return "track", rx
    end
    local function pageAt(rx)
        if pages <= 1 then return 1 end
        local frac = math.max(0, math.min(1, (rx - track_x0) / track_w))
        return 1 + math.floor(frac * (pages - 1) + 0.5)
    end
    local function go(n)
        n = math.max(1, math.min(pages, n))
        if n ~= cur then jumpTo(bw, n, pk.by_book) end
        pickerTouched(bw)
    end
    function w:onPickTap(_arg, ges)
        local z, rx = zone(ges and ges.pos)
        if pk.loading then pickerTouched(bw)
        elseif z == "prev" then go(cur - 1)
        elseif z == "next" then go(cur + 1)
        elseif z == "track" then
            if pk.mode == "numbers" then
                for _i, c in ipairs(self.cells or {}) do
                    if rx >= c.x0 and rx < c.x1 then
                        -- the current page again: done
                        if c.n == cur then closePicker(bw) else go(c.n) end
                        return true
                    end
                end
                pickerTouched(bw)
            elseif self.knob_x and math.abs(rx - self.knob_x) <= knob_r then
                closePicker(bw) -- a tap on the dot: done
            else
                go(pageAt(rx))
            end
        end
        return true
    end
    function w:onPickHold(_arg, ges)
        local z = zone(ges and ges.pos)
        if pk.loading then return true end
        if z == "prev" then go(cur - 10) elseif z == "next" then go(cur + 10)
        elseif z == "track" then
            -- test 41: hold the line: Bookshelf's own box (a page, a letter or text)
            closePicker(bw)
            UIManager:nextTick(function()
                pcall(function()
                    if type(bw._openPageJump) == "function" then bw:_openPageJump() else O.goToPage(bw) end
                end)
            end)
        end
        return true
    end
    -- drag the dot: only the dot moves while dragging; the shelf turns on release
    function w:onPickPan(_arg, ges)
        if pk.mode ~= "slider" or pk.loading then return true end
        local z, rx = zone(ges and ges.pos)
        if z == "track" then
            local n = pageAt(rx)
            if n ~= self.drag then
                self.drag = n
                local d = self.dimen
                -- test 46 (TK, Dec 19: "when i tap the slider color change behind it"): "fast"
                -- shows the footer's grey and colours as black and white; "ui" keeps them
                UIManager:setDirty(bw, function() return "ui", d end)
            end
            if pk.idle then UIManager:unschedule(pk.idle) end
        end
        return true
    end
    function w:onPickRelease()
        if self.drag then
            local n = self.drag
            self.drag = nil
            go(n)
        end
        return true
    end
    w.ges_events = {
        PickTap = { GestureRange:new{ ges = "tap", range = function() return w.dimen end } },
        PickHold = { GestureRange:new{ ges = "hold", range = function() return w.dimen end } },
        PickPan = { GestureRange:new{ ges = "pan", range = function() return w.dimen end } },
        PickRelease = { GestureRange:new{ ges = "pan_release", range = function() return w.dimen end } },
        PickSwipe = { GestureRange:new{ ges = "swipe", range = function() return w.dimen end } },
    }
    function w:onPickSwipe() return self:onPickRelease() end
    return w
end

local function hookFooterCritter()
    local ok, BW = pcall(require, "lib/bookshelf_widget")
    if not ok or type(BW) ~= "table" then return end
    if BW._orbitshelf_footer_critter then return end
    BW._orbitshelf_footer_critter = true

    O.remember(BW, "_buildPaginationFooter")

    local orig = BW._buildPaginationFooter
    if type(orig) ~= "function" then return end

    BW._buildPaginationFooter = function(self, content_w, label_h, total_pages, ...)
        -- test 42 (Board 118): a spine page asks for its covers (and the next page's) after it's
        -- drawn; once per page, Wi-Fi on only
        if O.spinePageCovers and type(self._isSpineMode) == "function" then
            local bw = self
            local okS, spine = pcall(self._isSpineMode, self)
            if okS and spine then
                if O.spineLaidOut then pcall(O.spineLaidOut) end
                UIManager:nextTick(function() pcall(O.spinePageCovers, bw) end)
            end
        end
        if not cfg.footer_critter then
            return orig(self, content_w, label_h, total_pages, ...)
        end

        local Screen = require("device").screen
        local CenterContainer = require("ui/widget/container/centercontainer")
        local InputContainer = require("ui/widget/container/inputcontainer")
        local Geom = require("ui/geometry")
        local GestureRange = require("ui/gesturerange")
        local HorizontalGroup = require("ui/widget/horizontalgroup")

        local h = label_h or Screen:scaleBySize(36)
        local strip_w = math.floor((content_w or Screen:getWidth()) * 0.90)
        local edge_w = math.floor(strip_w * 0.12)
        local mid_w = strip_w - 2 * edge_w

        if self._os_picker then
            local okP, picker = pcall(buildPicker, self, mid_w, h)
            if okP and picker then
                self._footer_nav_state = { back = true, fwd = true }
                if cfg.diagnostics then
                    logger.info(TAG, "diag: page picker shown (" .. tostring(self._os_picker.mode)
                        .. (self._os_picker.by_book and ", by book number" or "") .. ")")
                end
                return CenterContainer:new{ dimen = Geom:new{ w = content_w, h = h }, picker }
            end
            logger.warn(TAG, "page picker: couldn't build:", picker)
            self._os_picker = nil
        end

        local critter = buildFooterCritter(self, mid_w, h)

        -- test 40 (Board 81): a small spine shelf whose page map isn't built yet showed the
        -- estimate (1/1 with 2 pages): built once after the layout, then the line drawn again
        pcall(function()
            if type(self._isSpineMode) ~= "function" or not self:_isSpineMode() then return end
            if self:_spineTotalPages() then return end
            local n = math.max(tonumber(self._spine_books_total) or 0, tonumber(self._total_items) or 0)
            local key = tostring(self.chip) .. "#" .. tostring(n)
            if n > mapMax() or self._os_map_asked == key then return end
            self._os_map_asked = key
            local bw = self
            UIManager:scheduleIn(0.6, function()
                if bw._os_map_asked ~= key or bw._os_picker then return end
                buildMap(bw, "after layout")
                if bw:_spineTotalPages() then
                    resetPick()
                    refreshFooter(bw)
                end
            end)
        end)

        -- Invisible edge buttons: still page with left/right taps
        local function step(dir)
            return function()
                if type(self._footerStep) == "function" then
                    pcall(self._footerStep, self, dir)
                elseif type(self.onNextPage) == "function" and dir > 0 then
                    pcall(self.onNextPage, self)
                elseif type(self.onPrevPage) == "function" and dir < 0 then
                    pcall(self.onPrevPage, self)
                end
            end
        end

        local function edgeBtn(w, on_tap)
            local Btn = InputContainer:extend{}
            function Btn:onTap()
                if on_tap then on_tap() end
                return true
            end
            local b = Btn:new{ dimen = Geom:new{ w = w, h = h } }
            b.ges_events = {
                Tap = { GestureRange:new{ ges = "tap", range = b.dimen } },
            }
            return b
        end

        local Mid = InputContainer:extend{}
        -- test 39 (TK, m109) / test 40 (m111): hold the critter: Type A Page (Bookshelf's own
        -- box: a page, a letter or text); tap it: the page picker in the footer
        -- test 41 (TK Dec 18, 4:26 PM): hold the critter opens the picker too (Bookshelf's own
        -- box: hold the picker's line)
        function Mid:onHold()
            pcall(openPicker, self.host)
            return true
        end
        function Mid:onTap()
            _footer_remark_i = _footer_remark_i + 1
            local bw = self.host
            pcall(openPicker, bw)
            return true
        end

        local mid = Mid:new{
            dimen = Geom:new{ w = mid_w, h = h },
            CenterContainer:new{
                dimen = Geom:new{ w = mid_w, h = h },
                critter,
            },
        }
        mid.host = self
        mid.ges_events = {
            Tap = { GestureRange:new{ ges = "tap", range = mid.dimen } },
            Hold = { GestureRange:new{ ges = "hold", range = mid.dimen } },
        }

        local row = HorizontalGroup:new{ align = "center" }
        row[#row + 1] = edgeBtn(edge_w, step(-1))
        row[#row + 1] = mid
        row[#row + 1] = edgeBtn(edge_w, step(1))

        -- Keep nav state so key/D-pad paths still know back/fwd
        local page = 1
        local pages = tonumber(total_pages) or 1
        pcall(function()
            local f = shelfFacts(self)
            page, pages = f.page, f.total_pages
        end)
        self._footer_nav_state = { back = page > 1, fwd = page < pages }

        return CenterContainer:new{
            dimen = Geom:new{ w = content_w, h = h },
            row,
        }
    end
end


-- ---- Home button (1.2.25) ---------------------------------------------------------
-- A house in the footer corner opposite the close X / hamburger: back to page 1 of
-- this shelf, or of the shelf picked under Home Goes To. Inside a folder or group it
-- comes back out to the shelf. Already there: nothing happens (no redraw).

local function homeSide(bw)
    local pos = "left"
    if type(bw._startMenuPosition) == "function" then
        local ok, p = pcall(bw._startMenuPosition, bw)
        if ok and p then pos = p end
    end
    -- opposite the close X / hamburger; with it off, the right corner
    if pos == "right" then return "left" end
    return "right"
end

local function goHome(bw)
    if type(bw) ~= "table" then return end
    local target = cfg.home_target
    -- test 39 (TK, m109): page 1 of this shelf first; already there, your Home shelf
    -- (7.0: page 2 and on of a big first folder still counts as book 1: _spineSkip tells)
    local function skip()
        if type(bw._spineSkip) ~= "function" then return 0 end
        local okS, n = pcall(bw._spineSkip, bw)
        return okS and tonumber(n) or 0
    end
    local at_top = (tonumber(bw._cursor) or 1) <= 1 and skip() == 0
        and not (type(bw._drilldown_path) == "table" and #bw._drilldown_path > 0)
    if target and target ~= bw.chip and at_top then
        local ok, TabModel = pcall(require, "lib/bookshelf_tab_model")
        if ok and type(TabModel.getById) == "function" and TabModel.getById(target)
                and type(bw._setActiveChip) == "function" then
            bw:_setActiveChip(target)
            return
        end
        -- that shelf is gone: this shelf's page 1 instead
    end
    -- test 40 (TK: "inside a series or author folder, pressing home should bring me out to
    -- that page"): one level out, to the page the folder sits on
    -- test 41 (TK's log Dec 18, 8:06-8:07 PM: Home did leave the folder, but nothing was drawn
    -- until the top menu opened): a moment after the tap, then a redraw of the whole shelf
    if type(bw._drilldown_path) == "table" and #bw._drilldown_path > 0 then
        UIManager:nextTick(function()
            if not (type(bw._drilldown_path) == "table" and #bw._drilldown_path > 0) then return end
            local okB = pcall(function()
                if type(bw._drillBackTo) == "function" then
                    bw:_drillBackTo(#bw._drilldown_path - 1)
                elseif type(bw._selectChip) == "function" then
                    bw:_selectChip(bw.chip)
                end
            end)
            UIManager:setDirty(bw, "ui")
            if O.cfg.diagnostics then
                O.logger.info(O.TAG, "diag: Home: out of a folder" .. (okB and "" or " (failed)"))
            end
        end)
        return
    end
    if (tonumber(bw._cursor) or 1) > 1 or skip() > 0 then
        if type(bw._clearDpadFocus) == "function" then pcall(bw._clearDpadFocus, bw) end
        bw._tap_selected_fp = nil
        O.goToItem(bw, 1)
        if type(bw._syncPageFromCursor) == "function" then bw:_syncPageFromCursor() end
        if type(bw._swapShelvesInPlace) == "function" then
            bw:_swapShelvesInPlace()
        elseif type(bw._rebuild) == "function" then
            bw:_rebuild()
        end
    end
end

local function buildHomeIcon(bw, frame_width)
    local Screen = require("device").screen
    local Geom = require("ui/geometry")
    local Widget = require("ui/widget/widget")
    local Color = require("lib/bookshelf_color")
    local art = Screen:scaleBySize(32)
    frame_width = frame_width or art
    local ink = bw:_chromeInk()
    local HomeWidget = Widget:extend{}
    -- test 39 (m109): a dot under the house when Home goes to another shelf
    local away = cfg.home_target and cfg.home_target ~= bw.chip
    function HomeWidget:getSize() return Geom:new{ w = art, h = art } end
    function HomeWidget:paintTo(bb, x, y)
        self.dimen = Geom:new{ x = x, y = y, w = art, h = art }
        local function paint(px_, py_, pw, ph) Color.paintRect(bb, px_, py_, pw, ph, ink) end
        -- test 39 (TK, m108 A): a line house like Bookshelf's own icons
        O.drawIcon("home", paint, x, y - math.floor(art * 0.06), art, math.max(2, math.floor(art * 1.9 / 24 + 0.5)))
        if away then
            local d = math.max(3, math.floor(art / 8))
            for i = 0, d - 1 do
                local dy = i - (d - 1) / 2
                local half = math.sqrt(math.max(0, (d / 2) ^ 2 - dy * dy))
                local w = math.max(1, math.floor(2 * half + 0.5))
                paint(x + math.floor(art / 2 - w / 2 + 0.5), y + art - d + i, w, 1)
            end
        end
    end
    local btn = bw:_wrapAsFooterButton(HomeWidget:new{}, frame_width, false, function()
        local ok, err = pcall(goHome, bw)
        if not ok then logger.warn(TAG, "Home button:", err) end
        return true
    end)
    -- test 39 (TK, m109): hold Home: OrbitShelf Settings. test 40 (TK, m112): a small quick
    -- menu above the button: OrbitShelf / Bookshelf / Library…
    pcall(function()
        local GestureRange = require("ui/gesturerange")
        btn.ges_events = btn.ges_events or {}
        btn.ges_events.Hold = { GestureRange:new{ ges = "hold", range = btn.dimen } }
        function btn:onHold()
            local d = self.dimen
            UIManager:nextTick(function() pcall(O.homeQuickMenu, bw, d) end)
            return true
        end
    end)
    return btn
end

-- test 40 (TK, m112 approved Dec 18): hold Home: a small floating menu just above the button.
-- Settings › Footer › Hold Home Menu: Pills (one row, the default) or List (three rows).
-- test 41 (TK, m114 approved Dec 18, 5:53 PM): drawn in OrbitShelf's own colours, like its
-- other windows (the Sheet's card, edge and colour dots; night mode flips it with the rest);
-- every choice the same weight (no filled first pill).
function O.homeQuickMenu(bw, anchor)
    local Screen = require("device").screen
    local InputContainer = require("ui/widget/container/inputcontainer")
    local Geom = require("ui/geometry")
    local GestureRange = require("ui/gesturerange")
    local TextWidget = require("ui/widget/textwidget")
    local Font = require("ui/font")
    local Blitbuffer = require("ffi/blitbuffer")
    local Sheet = O.Sheet
    local P = Sheet.palette()
    local INK, PAPER = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
    local SUB = Blitbuffer.Color8(0x55)
    local s = function(v) return Screen:scaleBySize(v) end
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local list = cfg.home_menu == "list"
    local menu
    local function close() if menu then UIManager:close(menu, "ui") menu = nil end end
    local lib_hint
    pcall(function()
        local mode, ids = O.libraryChoice()
        if mode == "custom" and type(ids) == "table" and #ids > 0 then
            local names = {}
            for _i, id in ipairs(ids) do names[#names + 1] = O.Libs.names()[tonumber(id)] or tostring(id) end
            lib_hint = table.concat(names, " + ")
        else
            lib_hint = _("All Libraries")
        end
    end)
    local choices = {
        { _("OrbitShelf"), _("everything OrbitShelf"), "blue", function()
            if O.showSettingsMenu then O.showSettingsMenu() end
        end },
        { _("Bookshelf"), _("shelves, look, gestures"), "gold", function()
            local okE, Exec = pcall(require, "lib/bookshelf_action_exec")
            if okE and type(Exec.dispatch) == "function" then Exec.dispatch({ internal = "settings" }, bw) end
        end },
        { _("Library…"), lib_hint, "green", function()
            if O.libraryPicker then O.libraryPicker(nil) end
        end },
    }
    local pad, dot = s(14), s(12)
    local box_w, box_h
    local rows = {}
    if list then
        box_w = math.min(sw - s(24), s(340))
        local y = s(6)
        for i, c in ipairs(choices) do
            local t = TextWidget:new{ text = c[1], face = Font:getFace("cfont", 21), bold = true, fgcolor = INK, max_width = box_w - 2 * pad - s(60) }
            local sub = c[2] and TextWidget:new{ text = c[2], face = Font:getFace("cfont", 14), fgcolor = SUB, max_width = box_w - 2 * pad - s(60) }
            local arrow = TextWidget:new{ text = "›", face = Font:getFace("cfont", 24), fgcolor = SUB }
            local rh = t:getSize().h + (sub and sub:getSize().h or 0) + 2 * s(12)
            rows[i] = { t = t, sub = sub, arrow = arrow, y = y, h = rh, x = 0, w = box_w, fn = c[4], hue = c[3] }
            y = y + rh
        end
        box_h = y + s(6)
    else
        local x, ph = pad, 0
        for i, c in ipairs(choices) do
            local t = TextWidget:new{ text = c[1], face = Font:getFace("cfont", 18), bold = true, fgcolor = INK }
            local pw = t:getSize().w + dot + 2 * s(18) + s(10)
            ph = math.max(ph, t:getSize().h + 2 * s(11))
            rows[i] = { t = t, x = x, w = pw, fn = c[4], hue = c[3], pill = true }
            x = x + pw + s(12)
        end
        box_w = x - s(12) + pad
        box_h = ph + 2 * pad
        for _i, r in ipairs(rows) do r.y, r.h = pad, ph end
    end
    -- just above the Home button, on its side of the screen
    local ax = anchor and anchor.x or (sw - box_w)
    local ay = anchor and anchor.y or (sh - s(60))
    local bx = math.max(s(8), math.min(sw - box_w - s(8), ax))
    local by = math.max(s(8), ay - box_h - s(10))
    local radius = s(22)
    local function dotAt(bb, cx, cy, hue)
        Sheet.roundFill(bb, cx - math.floor(dot / 2), cy - math.floor(dot / 2), dot, dot, math.floor(dot / 2), P.hue(hue))
    end
    local Menu = InputContainer:extend{ modal = true }
    function Menu:getSize() return Geom:new{ w = sw, h = sh } end
    function Menu:paintTo(bb, _x, _y)
        -- the card the way the Sheet draws its windows: paper, with its edge
        bb:paintRoundedRect(bx, by, box_w, box_h, PAPER, radius)
        Sheet.edge(bb, bx, by, box_w, box_h, s(3), radius, P)
        for i, r in ipairs(rows) do
            if r.pill then
                bb:paintBorder(bx + r.x, by + r.y, r.w, r.h, s(2), INK, math.floor(r.h / 2))
                local cy = by + r.y + math.floor(r.h / 2)
                dotAt(bb, bx + r.x + s(18) + math.floor(dot / 2), cy, r.hue)
                r.t:paintTo(bb, bx + r.x + s(18) + dot + s(10), cy - math.floor(r.t:getSize().h / 2))
            else
                if i > 1 then bb:paintRect(bx + pad, by + r.y, box_w - 2 * pad, 1, Blitbuffer.Color8(0xBB)) end
                local tx = bx + pad + dot + s(16)
                dotAt(bb, bx + pad + math.floor(dot / 2) + s(2), by + r.y + s(12) + math.floor(r.t:getSize().h / 2), r.hue)
                r.t:paintTo(bb, tx, by + r.y + s(12))
                if r.sub then r.sub:paintTo(bb, tx, by + r.y + s(12) + r.t:getSize().h) end
                r.arrow:paintTo(bb, bx + box_w - pad - r.arrow:getSize().w, by + r.y + math.floor((r.h - r.arrow:getSize().h) / 2))
            end
        end
    end
    function Menu:onQuickTap(_arg, ges)
        local p = ges and ges.pos
        if p then
            for _i, r in ipairs(rows) do
                if p.x >= bx + r.x and p.x < bx + r.x + r.w and p.y >= by + r.y and p.y < by + r.y + r.h then
                    close()
                    UIManager:nextTick(function() pcall(r.fn) end)
                    return true
                end
            end
        end
        close()
        return true
    end
    function Menu:onClose() close() return true end
    function Menu:onCloseWidget()
        for _i, r in ipairs(rows) do
            if r.t then r.t:free() end
            if r.sub then r.sub:free() end
            if r.arrow then r.arrow:free() end
        end
        menu = nil
    end
    menu = Menu:new{ dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh } }
    menu.ges_events = { QuickTap = { GestureRange:new{ ges = "tap", range = menu.dimen } } }
    menu.key_events = { Close = { { "Back" } } }
    UIManager:show(menu, function() return "ui", Geom:new{ x = bx, y = by, w = box_w, h = box_h } end)
end

local function hookHomeButton()
    local okW, BW = pcall(require, "lib/bookshelf_widget")
    if not okW or type(BW) ~= "table" or BW._orbitshelf_home then return end
    if type(BW._buildFooterRow) ~= "function" then
        O.remember(BW, "_buildFooterRow") -- reports it missing
        return
    end
    BW._orbitshelf_home = true
    O.remember(BW, "_buildFooterRow")
    local orig = BW._buildFooterRow
    BW._buildFooterRow = function(self, content_w, total_pages, footer_h, ...)
        local row = orig(self, content_w, total_pages, footer_h, ...)
        if not cfg.home_button or type(row) ~= "table" then return row end
        pcall(function()
            -- not while selecting (that corner is the bucket), not with the bar hidden
            if self._selection and self._selection:isActive() then return end
            if #row == 0 then return end
            -- Bookshelf's full-screen grid button already owns that corner
            local okS, BS = pcall(require, "lib/bookshelf_settings_store")
            if okS and type(BS.microFullscreenButton) == "function" and BS.microFullscreenButton() then return end
            local Geom = require("ui/geometry")
            local LeftContainer = require("ui/widget/container/leftcontainer")
            local RightContainer = require("ui/widget/container/rightcontainer")
            local h = (row.dimen and row.dimen.h) or footer_h
            local side_w = math.floor((self.width - math.floor(content_w * 0.75)) / 2)
            local icon = buildHomeIcon(self, side_w)
            local Container = homeSide(self) == "right" and RightContainer or LeftContainer
            row[#row + 1] = Container:new{
                dimen = Geom:new{ w = self.width, h = h },
                icon,
            }
        end)
        return row
    end
end

-- shared with the other files
O.hookHomeButton = hookHomeButton
O.hookCloseOnlyMenu = hookCloseOnlyMenu
O.hookFooterCritter = hookFooterCritter
O.resetPick = resetPick
return O
