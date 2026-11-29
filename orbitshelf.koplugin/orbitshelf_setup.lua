-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
-- luacheck: ignore 631
-- 2.2.7 (TK, mockups m13 / m14 / m15): Get Setup, the walk-through. One page per part of
-- OrbitShelf: what it does, then its switches, each with a line on what it does. Back /
-- Next / Skip; nothing is kept until Done (Look shows its changes at once, and goes back
-- if you skip). Shown once, the first time a home screen is up after installing or
-- updating (any home screen, never over a book); Done, Skip or ✕ and it doesn't come back
-- by itself. Settings › Advanced › Get Setup opens it again. Every switch here is in
-- Settings too.
local O = require("orbitshelf_core")
local _, T, UIManager, cfg = O._, O.T, O.UIManager, O.cfg

local Setup = {}
O.Setup = Setup

local SAME = _("Everything works the same without BookOrbit. Stats and All Time use what's on this Kobo, like offline. Book Page, X-Ray, Glimpse, ShelfSync and Bookshelf don't change.")

local shown_now = false -- one at a time

local function HS() return O.HomeScreens end
local function has(id) return HS() and HS().has(id) or false end

function Setup.show()
    if shown_now or not O.Sheet then return false end
    shown_now = true
    local pending = {}      -- key -> value, kept on Done
    local look_before = {}  -- Look's keys as they were (put back on Skip / ✕)
    local presets = {}      -- deck -> preset id, applied on Done
    local done = false
    local widget
    local page = 1

    local function get(k)
        if pending[k] ~= nil then return pending[k] end
        return cfg[k]
    end
    local LOOK = { popup_style = true, pill_colours = true, colour_theme = true, popup_colour = true }
    local function set(k, v)
        if LOOK[k] then
            if look_before[k] == nil then look_before[k] = { v = cfg[k] } end
            cfg[k] = v -- shows at once
        end
        pending[k] = v
    end
    local function boInstalled() return O.bookOrbitInstalled and O.bookOrbitInstalled() end
    local function boOn() return boInstalled() and get("bookorbit_on") ~= false end

    -- a switch or a choice: its name, what it does, the pills
    local function choice(title, help, colour, opts, key)
        local pills = {}
        for oi = 1, #opts do
            local o = opts[oi]
            local cur = get(key)
            local on
            if o[1] == true then on = cur and true or false
            elseif o[1] == false then on = not cur
            else on = cur == o[1] end
            pills[#pills + 1] = { text = o[2], fill = on, keep = true, colour = colour, callback = function()
                set(key, o[1])
                if LOOK[key] then widget.P = O.Sheet.palette() end
                widget:rebuild(Setup._spec())
            end }
        end
        return { title = title, colour = colour, items = {
            { kind = "text", text = help, size = 12, dim = true },
            { kind = "pills", list = pills },
        } }
    end
    local OFFON = { { false, _("Off") }, { true, _("On") } }

    -- ---- the pages -----------------------------------------------------------------------
    local function pageBookOrbit()
        local secs = {}
        -- 2.2.8: what it does is in the subtitle (room for the API key steps)
        if not boInstalled() then
            secs[#secs + 1] = { title = _("BookOrbit isn't installed"), colour = "orange", items = {
                { kind = "text", text = _("OrbitShelf runs on this Kobo only. Install BookOrbit later and turn it on in Settings › Advanced."), size = 13 } } }
            secs[#secs + 1] = { title = _("All good"), colour = "green", strong = true, items = { { kind = "text", text = SAME, size = 13 } } }
            return secs
        end
        secs[#secs + 1] = choice(_("Use BookOrbit"), _("Off: this Kobo only. Nothing from BookOrbit shows, and nothing waits on Wi-Fi for it."), "blue", OFFON, "bookorbit_on")
        if boOn() then
            -- 2.2.8 (TK, m22a): the account and the API key, step by step (or that it's there)
            local signed = O.bookOrbitSignedIn and O.bookOrbitSignedIn()
            local C = O.Collections
            local has_key = C and C.hasSaved and C.hasSaved()
            local kitems = {}
            if not signed then
                kitems[#kitems + 1] = { kind = "text", text = _("Not signed in yet. Sign in to see your library."), size = 13 }
                kitems[#kitems + 1] = { kind = "pills", list = { { text = _("Sign in…"), fill = true, colour = "green", keep = true, callback = function()
                    pcall(function()
                        local PL = require("pluginloader")
                        local inst = PL:getPluginInstance("bookorbit")
                        if inst and inst.promptLogin then inst:promptLogin() end
                    end)
                end } } }
            end
            if has_key then
                kitems[#kitems + 1] = { kind = "text", text = (signed and _("Signed in.") .. " " or "") .. _("API key active ✓  Your stats from BookOrbit, Your Year and Add To Collection are ready."), size = 13 }
            else
                kitems[#kitems + 1] = { kind = "text", text = (signed and _("Signed in.") .. " " or "") .. _("API key: not set yet. It's for BookOrbit's stats, Your Year and Add To Collection:"), size = 12, dim = true }
                kitems[#kitems + 1] = { kind = "text", text = _("1. BookOrbit's website: Settings › You › API keys › New key (Read and write).") .. "\n"
                    .. _("2. Create Key File, plug in the Kobo, paste the key into koreader/orbitshelf_api_key.txt.") .. "\n"
                    .. _("3. Unplug, then Set API Key (the file is read and deleted)."), size = 13 }
                kitems[#kitems + 1] = { kind = "pills", list = {
                    { text = _("Create Key File"), keep = true, colour = "teal", callback = function()
                        if C and C.writeTempKeyFile then pcall(C.writeTempKeyFile) end
                    end },
                    { text = _("Set API Key"), fill = true, keep = true, colour = "teal", callback = function()
                        if C and C.setKey then pcall(C.setKey, O.boApiClient and O.boApiClient()) end
                        widget:rebuild(Setup._spec())
                    end } } }
            end
            secs[#secs + 1] = { title = _("Account and API key"), colour = "teal", items = kitems }
            if has("bookshelf") then
                secs[#secs + 1] = choice(_("BookOrbit shelves in Bookshelf"), _("Recent, Authors, Series, Genres and your saved lists, books not on this Kobo too."), "teal", OFFON, "use_bookorbit")
            end
        else
            secs[#secs + 1] = { title = _("All good"), colour = "green", strong = true, items = { { kind = "text", text = SAME, size = 13 } } }
        end
        return secs
    end

    local function pageBookPage()
        local secs = {}
        secs[#secs + 1] = { title = _("What it does"), colour = "orange", items = {
            { kind = "text", text = has("bookshelf") and _("Hold a book: its own page with the cover, where you are, Reading Stats, X-Ray, Glimpse, the series and more by the author.")
                or _("The heart of OrbitShelf: hold a book for its own page, with the cover, where you are, Reading Stats, X-Ray, Glimpse, the series and more by the author."), size = 13 } } }
        secs[#secs + 1] = choice(_("Reading Stats on the Book Page"), _("Book | Stats | All Time at the top of the Book Page."), "blue", OFFON, "bookpage_stats")
        -- KOReader's own book menu: only where it's the one holding a book shows
        if not has("simpleui") or has("projecttitle") then
            secs[#secs + 1] = choice(_("Book Page in the book menu"), _("Bottom: under KOReader's buttons (as now). Top: the first row. Hold: holding a book opens the Book Page (KOReader's menu is a button on it)."),
                "purple", { { "bottom", _("Bottom") }, { "top", _("Top") }, { "hold", _("Hold") } }, "bookpage_menu")
        end
        if has("cyberui") then
            secs[#secs + 1] = choice(_("CyberUI"), _("A Book Page button in CyberUI's hold sheet, or holding a book opens the Book Page."),
                "teal", { { "button", _("Button") }, { "hold", _("Hold") } }, "bookpage_cyberui")
        end
        if has("aleph") then
            secs[#secs + 1] = choice(_("Aleph"), _("Keep Aleph's book page with a Book Page ⇄ switch at its top, or holding a book opens the Book Page."),
                "pink", { { "switch", _("Aleph's + Switch") }, { "hold", _("Hold") } }, "bookpage_aleph")
        end
        if has("bookshelf") and boOn() then
            secs[#secs + 1] = choice(_("Hold a BookOrbit book"), _("A BookOrbit book that isn't on this Kobo: the quick menu or its Book Page."),
                "gold", { { "menu", _("Quick Menu") }, { "page", _("Book Page") } }, "hold_opens")
        end
        local found = {}
        if has("bookshelf") then found[#found + 1] = _("Bookshelf: hold a book, then Book Page in its menu") end
        if has("simpleui") then found[#found + 1] = _("SimpleUI: on its book menu's first page already") end
        if has("zen") then found[#found + 1] = _("ZenOS: turn on Library › Context Menu › Plugin actions") end
        if #found > 0 then
            secs[#secs + 1] = { title = _("Found on this Kobo"), colour = "green", items = { { kind = "text", text = "• " .. table.concat(found, "\n• "), size = 12 } } }
        end
        return secs
    end

    local function pageBookshelf()
        local secs = {}
        secs[#secs + 1] = { title = _("What it does"), colour = "green", items = {
            { kind = "text", text = _("Small extras on Bookshelf's home screen."), size = 13 } } }
        secs[#secs + 1] = choice(_("Hero Buttons"), boOn() and _("Download / Open In BookOrbit on the hero, small icons for books on this Kobo.")
            or _("Small Remove and Book Page icons on the hero."), "blue", OFFON, "hero_pills")
        -- 2.2.14 (TK, m28): what the book icon opens (BookOrbit, as before, or the Book Page)
        if boOn() and get("hero_pills") then
            secs[#secs + 1] = choice(_("Book Icon Opens"), _("The middle icon on the hero of a book on this device."), "blue",
                { { "bookorbit", _("BookOrbit") }, { "bookpage", _("Book Page") } }, "hero_open")
        end
        secs[#secs + 1] = choice(_("Footer Critter"), _("Your SimpleUI critter in place of the page numbers at the bottom."), "gold", OFFON, "footer_critter")
        if boOn() then
            secs[#secs + 1] = choice(_("Cover Marks"), _("A small mark on covers of BookOrbit books not on this Kobo."), "purple", OFFON, "mark_not_on_device")
        end
        return secs
    end

    local function pageStats()
        local secs = {}
        secs[#secs + 1] = { title = _("What it does"), colour = "blue", items = {
            { kind = "text", text = _("Book | Stats | All Time: your time, days, pace and moments for a book, all your reading, and Your Year."), size = 13 } } }
        if boOn() then
            local dev = O.deviceName and O.deviceName() or _("This device")
            secs[#secs + 1] = choice(_("Stats from"), _("This device's own KOReader statistics, BookOrbit's (every device), or both with a switch."),
                "teal", { { "device", dev }, { "bookorbit", "BookOrbit" }, { "both", _("Both") } }, "stats_sources")
        else
            secs[#secs + 1] = { title = _("Stats from"), colour = "teal", items = {
                { kind = "text", text = T(_("KOReader's statistics on %1."), O.deviceName and O.deviceName() or _("this device")), size = 13 } } }
        end
        return secs
    end

    local function pageLook()
        local secs = {}
        -- 2.2.8: what it does is in the subtitle (room for the colours)
        local ps = choice(_("Popup Style"), _("The popups' edge: plain, the 8 colours, or one colour."), "purple",
            { { "standard", _("Standard") }, { "rainbow", _("Rainbow") }, { "solid", _("Solid") } }, "popup_style")
        secs[#secs + 1] = ps
        -- 2.2.8 (TK, m22b / m22c): Rainbow shows the colour sets, Solid its 8 colours
        local Th = O.Theme
        local function relook()
            widget.P = O.Sheet.palette()
            if O.clearPages then pcall(O.clearPages) end
            widget:rebuild(Setup._spec())
        end
        if Th and get("popup_style") == "rainbow" then
            local rows = {}
            for i = 1, #Th.PRESETS do
                local pr = Th.PRESETS[i]
                local list = {}
                for j = 1, #Th.NAMES do list[#list + 1] = pr.c[Th.NAMES[j]] end
                rows[#rows + 1] = { text = pr.name, colours = list, on = (get("colour_theme") or "vibrant") == pr.id, keep = true,
                    callback = function() set("colour_theme", pr.id) relook() end }
            end
            ps.items[#ps.items + 1] = { kind = "text", text = _("Colours"), size = 13, bold = true }
            ps.items[#ps.items + 1] = { kind = "swatches", list = rows }
        elseif Th and get("popup_style") == "solid" then
            local cur = Th.colours()
            local tiles = {}
            for j = 1, #Th.NAMES do
                local n = Th.NAMES[j]
                tiles[#tiles + 1] = { rgb = cur[n], label = Th.LABEL[n], on = (get("popup_colour") or "blue") == n, keep = true,
                    callback = function() set("popup_colour", n) relook() end }
            end
            ps.items[#ps.items + 1] = { kind = "text", text = _("Colour"), size = 13, bold = true }
            ps.items[#ps.items + 1] = { kind = "tiles", list = tiles, per = 4 }
        end
        secs[#secs + 1] = choice(_("Colour"), _("Pills, sections and the Book Page's boxes in colour. Off: black and white (charts keep theirs)."), "blue", OFFON, "pill_colours")
        return secs
    end

    local function pageCards()
        local secs = {}
        -- 2.2.9 (TK): what it does is in the subtitle; the page ran off the bottom on the Kobo
        local okA, AT = pcall(require, "orbitshelf_alltime")
        pcall(require, "orbitshelf_atcards")
        local okB, BK = pcall(require, "orbitshelf_bookcards")
        -- 2.2.8 (TK, m22d): All Time / Book Stats on top, one at a time, with a look at the pages
        Setup._deck = Setup._deck or "at"
        secs[#secs + 1] = { plain = true, items = { { kind = "pills", list = {
            { text = _("All Time"), fill = Setup._deck == "at", keep = true, colour = "gold", callback = function()
                Setup._deck = "at" widget:rebuild(Setup._spec()) end },
            { text = _("Book Stats"), fill = Setup._deck == "bk", keep = true, colour = "teal", callback = function()
                Setup._deck = "bk" widget:rebuild(Setup._spec()) end } } } } }
        local function deck(title, D, key, colour)
            if not (D and D.PRESETS) then return end
            if key ~= Setup._deck then return end
            local pills = { { text = _("Keep mine"), fill = presets[key] == nil, keep = true, colour = colour, callback = function()
                presets[key] = nil widget:rebuild(Setup._spec()) end } }
            for pi = 1, #D.PRESETS do
                local pr = D.PRESETS[pi]
                pills[#pills + 1] = { text = pr.name, fill = presets[key] == pr.id, keep = true, colour = colour, callback = function()
                    presets[key] = pr.id widget:rebuild(Setup._spec()) end }
            end
            secs[#secs + 1] = { title = title, colour = colour, items = {
                { kind = "text", text = T(_("Now: %1"), (function()
                    local cur = D.preset and D.preset()
                    if cur == "custom" then return _("your own") end
                    for k = 1, #D.PRESETS do if D.PRESETS[k].id == cur then return D.PRESETS[k].name end end
                    return tostring(cur or "")
                end)()), size = 12, dim = true },
                { kind = "pills", list = pills } } }
            -- what the picked preset (or yours) puts on the pages: each page, its cards in rows
            local okL, rows = pcall(Setup.previewRows, D, presets[key])
            if okL and rows then
                secs[#secs + 1] = { title = _("How it will look"), colour = "blue", items = {
                    { kind = "custom", build = function(w, P) return Setup.drawPreview(rows, w, P, colour) end } } }
            end
        end
        if okA then deck(_("All Time"), AT.DECK, "at", "gold") end
        if okB then deck(_("Book Stats"), BK.DECK, "bk", "teal") end
        return secs
    end

    local function pageDone()
        local rows = {}
        local function line(name, val) rows[#rows + 1] = { text = name, sub = val } end
        if boInstalled() then line(_("BookOrbit"), boOn() and _("on") or _("off · this Kobo only")) end
        local BPM = { bottom = _("at the bottom of the book menu"), top = _("at the top of the book menu"), hold = _("hold a book") }
        line(_("Book Page"), BPM[get("bookpage_menu") or "bottom"] or "")
        line(_("Reading Stats"), get("bookpage_stats") and _("on") or _("off"))
        local st = get("popup_style")
        line(_("Look"), ((st == "rainbow" and _("Rainbow")) or (st == "solid" and _("Solid")) or _("Standard")) .. " · " .. (get("pill_colours") and _("Colour on") or _("Colour off")))
        local secs = { { title = _("Here's what's on"), colour = "green", items = { { kind = "action", list = rows } } } }
        -- 2.2.11 (TK, plan row 89): the language too (after a restart)
        local I = O.i18n
        if I then
            local lopts = {}
            for k = 1, #I.LANGS do
                local l = I.LANGS[k]
                lopts[#lopts + 1] = { l[1], l[1] == "auto" and _("Automatic") or (l[2] .. (l.draft and (" · " .. _("draft")) or "")) }
            end
            local ch = choice(_("Language"), _("OrbitShelf's words. Automatic is KOReader's. Changes after a restart."), "teal", lopts, "language")
            secs[#secs + 1] = ch
        end
        secs[#secs + 1] = { colour = "blue", items = { { kind = "text", text = _("Change any of it in Settings, or run this again: Settings › Advanced › Get Setup."), size = 12, dim = true } } }
        return secs
    end

    local pages = {}
    local function plan()
        pages = {}
        local function add(title, sub, fn) pages[#pages + 1] = { title = title, sub = sub, fn = fn } end
        -- without Bookshelf the Book Page is the main thing: it comes first
        if has("bookshelf") then
            add(_("BookOrbit"), _("Every BookOrbit book on your shelves (on this Kobo or not), Sync, Download and its stats"), pageBookOrbit)
            add(_("Book Page"), _("Hold a book: its own page"), pageBookPage)
            add(_("Bookshelf"), _("Extras on the home screen"), pageBookshelf)
        else
            add(_("Book Page"), _("Hold a book: its own page"), pageBookPage)
            add(_("BookOrbit"), _("Your BookOrbit library"), pageBookOrbit)
        end
        add(_("Reading Stats"), _("Book | Stats | All Time"), pageStats)
        add(_("Look"), _("Popups and pills · this page changes as you tap"), pageLook)
        add(_("Cards"), _("Which cards show on All Time and after a book's stats (change them any time in Settings › Books)"), pageCards)
        add(_("All set"), _("Nothing changed yet: Done keeps it"), pageDone)
    end
    plan()

    local function finish(keep)
        done = true
        cfg.setup_walk_seen = true
        cfg.setup_seen = true
        if keep then
            for k, v in pairs(pending) do cfg[k] = v end
            if pending.hero_pills ~= nil then cfg.hero_sync = pending.hero_pills end
        else
            for k, b in pairs(look_before) do cfg[k] = b.v end
            if (look_before.colour_theme or look_before.popup_colour) and O.clearPages then pcall(O.clearPages) end
        end
        O.saveConfig()
        if keep then
            -- what follows each change
            if pending.bookorbit_on ~= nil or pending.use_bookorbit ~= nil then pcall(O.applyBookOrbitSwitch) end
            if pending.footer_critter ~= nil and O.hookFooterCritter then pcall(O.hookFooterCritter) end
            if pending.mark_not_on_device ~= nil and O.Extras and O.Extras.hookNotOnDeviceMark then pcall(O.Extras.hookNotOnDeviceMark) end
            if (pending.colour_theme ~= nil or pending.popup_colour ~= nil) and O.clearPages then pcall(O.clearPages) end
            if pending.language ~= nil and O.i18n and pending.language ~= O.i18n.startPick then
                UIManager:nextTick(function()
                    if UIManager.askForRestart then UIManager:askForRestart(_("OrbitShelf's language changes after a restart.")) end
                end)
            end
            for key, pid in pairs(presets) do
                pcall(function()
                    if key == "at" then
                        local AT = require("orbitshelf_alltime")
                        require("orbitshelf_atcards")
                        AT.DECK.applyPreset(pid)
                    else
                        require("orbitshelf_bookcards").DECK.applyPreset(pid)
                    end
                end)
            end
            if O.rebuildShelf then pcall(O.rebuildShelf) end
        end
        if cfg.diagnostics then O.logger.info(O.TAG, "setup:", keep and "done" or "skipped", "on page", page, "of", #pages) end
    end

    function Setup._spec()
        local pg = pages[page]
        local secs = pg.fn()
        -- the dots and Back / Skip / Next
        local dots = {}
        for i = 1, #pages do dots[i] = i == page and "●" or "○" end
        local nav = {}
        if page > 1 then nav[#nav + 1] = { text = _("‹ Back"), keep = true, colour = "blue", callback = function()
            page = page - 1 widget:rebuild(Setup._spec()) end } end
        if page < #pages then
            nav[#nav + 1] = { text = _("Skip setup"), colour = "red", keep = true, callback = function()
                finish(false) UIManager:close(widget) end }
            nav[#nav + 1] = { text = _("Next ›"), fill = true, keep = true, colour = "blue", callback = function()
                page = page + 1 widget:rebuild(Setup._spec()) end }
        else
            nav[#nav + 1] = { text = _("Done ✓"), fill = true, colour = "green", keep = true, callback = function()
                finish(true) UIManager:close(widget) end }
        end
        secs[#secs + 1] = { plain = true, items = {
            { kind = "text", text = table.concat(dots, " "), size = 14, bold = true },
            { kind = "pills", list = nav } } }
        return { title = T(_("Get Setup · %1"), pg.title), subtitle = T(_("%1 of %2 · %3"), page, #pages, pg.sub),
            cancel = false, modal = true, full = true, sections = secs, big = 1.15,
            on_swipe = function(dir)
                if dir == "west" and page < #pages then page = page + 1 widget:rebuild(Setup._spec()) return true end
                if dir == "east" and page > 1 then page = page - 1 widget:rebuild(Setup._spec()) return true end
                return false
            end,
            on_back = function()
                if page > 1 then page = page - 1 widget:rebuild(Setup._spec()) return true end
                return false
            end }
    end

    local spec = Setup._spec()
    spec.on_close = nil
    widget = O.Sheet.new(spec)
    -- ✕ or Back on the first page: skipped (seen)
    widget.on_close = function()
        shown_now = false
        if not done then finish(false) end
    end
    UIManager:show(widget)
    return true
end

-- 2.2.8 (TK, m22d): the pages a preset (or what you have now: pid nil) makes, as rows of
-- card ids, laid out the way the page lays them out (sizes and heights as last measured,
-- else each card's own guess)
function Setup.previewRows(D, pid)
    local AT = require("orbitshelf_alltime")
    local list = D.cardList()
    local size, ids = {}, {}
    for i = 1, #list do size[list[i].id] = list[i].size end
    if pid then
        local pr
        for i = 1, #D.PRESETS do if D.PRESETS[i].id == pid then pr = D.PRESETS[i] end end
        if not pr then return nil end
        for i = 1, #list do if list[i].locked then ids[#ids + 1] = list[i].id end end
        local want = pr.cards
        if not want then
            want = {}
            for i = 1, #D.CARDS do want[i] = D.CARDS[i].id end
        end
        local seen = {}
        for i = 1, #ids do seen[ids[i]] = true end
        for i = 1, #want do
            if not seen[want[i]] then ids[#ids + 1] = want[i] seen[want[i]] = true end
        end
        -- each card at its own size
        for k = 1, #D.CARDS do if D.CARDS[k].size then size[D.CARDS[k].id] = D.CARDS[k].size end end
    else
        for i = 1, #list do if list[i].on then ids[#ids + 1] = list[i].id end end
    end
    local Screen = require("device").screen
    local L = D.layoutInfo or {}
    local room = L.room or math.floor(Screen:getHeight() * 0.8)
    local function px(v) return Screen:scaleBySize(v) end
    local function heightOf(id, sz)
        if D.locked[id] then return room, true end
        local m = L.meas and L.meas[id]
        if m and m[sz] then return m[sz], true end
        local n0 = D.nat0[id]
        if n0 then return px(n0), true end
        local e = D.est[id]
        return px(e and (sz == "half" and e.half or e.full) or 140), true
    end
    local pages = AT.layout(ids, function(id) return size[id] end, heightOf, room, L.g or px(8))
    local names = {}
    for i = 1, #list do names[list[i].id] = list[i].name end
    return { pages = pages, room = room, names = names, parts = D.parts or {} }
end

-- up to 3 pages side by side, each card a box with its name
function Setup.drawPreview(info, w, P, colour)
    local K = O.Stats and O.Stats._kit
    if not (K and info and #info.pages > 0) then return nil end
    local px, text, roundFill, canvas = K.px, K.text, K.roundFill, K.canvas
    local Blitbuffer = require("ffi/blitbuffer")
    local n = math.min(3, #info.pages)
    local gap = px(12)
    local pw = math.floor((w - 2 * gap) / 3)
    local scale = pw / math.max(1, require("device").screen:getWidth() - px(48))
    local ph = math.min(math.floor(info.room * scale), px(190))
    scale = ph / math.max(1, info.room)
    local lab_h = px(20)
    local more = #info.pages > 3 and text(T(_("+ %1 more pages"), #info.pages - 3), 11, false, Blitbuffer.Color8(0x55)) or nil
    local h = lab_h + ph + (more and (more:getSize().h + px(4)) or 0)
    return canvas(w, h, function(bb, x, y)
        for p = 1, n do
            local px0 = x + (p - 1) * (pw + gap)
            local lt = text(T(_("Page %1"), p), 11, true, Blitbuffer.COLOR_BLACK)
            lt:paintTo(bb, px0, y)
            local yy = y + lab_h
            bb:paintBorder(px0, yy, pw, ph, px(1), Blitbuffer.Color8(0xAA), px(6))
            local rows = info.pages[p].rows
            local ry = yy + px(4)
            for r = 1, #rows do
                local rw = rows[r]
                local rh = math.max(px(16), math.floor(rw.hh * scale) - px(4))
                if ry + rh > yy + ph then break end
                local k = #rw.ids
                local cw = math.floor((pw - px(8) - (k - 1) * px(4)) / k)
                for j = 1, k do
                    local id = rw.ids[j]
                    local cx = px0 + px(4) + (j - 1) * (cw + px(4))
                    roundFill(bb, cx, ry, cw, rh, px(5), P.tint and P.tint(colour or "blue", 0.35) or { v = Blitbuffer.Color8(0xDD) })
                    local parts = info.parts[id]
                    local nm = parts and table.concat(parts, " · ") or info.names[id] or id
                    local t = text(nm, 9, true, Blitbuffer.COLOR_BLACK, cw - px(6))
                    t:paintTo(bb, cx + px(3), ry + px(2))
                end
                ry = ry + rh + px(4)
            end
        end
        if more then more:paintTo(bb, x, y + lab_h + ph + px(4)) end
    end)
end

-- once, the first time a home screen is up after installing or updating (never over a book)
function Setup.maybeShow()
    if cfg.setup_walk_seen or shown_now then return end
    local RUI = package.loaded["apps/reader/readerui"]
    if type(RUI) == "table" and RUI.instance then return end
    local ok, err = pcall(Setup.show)
    if not ok then
        shown_now = false
        O.logger.warn(O.TAG, "setup:", tostring(err))
    end
end

return Setup
