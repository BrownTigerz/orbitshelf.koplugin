-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
local O = require("orbitshelf_core")
local BoCovers, Genres, MENU_ID, Offline, SOURCE_ID, T = O.BoCovers, O.Genres, O.MENU_ID, O.Offline, O.SOURCE_ID, O.T
local UIManager, _, applyAutoRewrite, bookOrbitInstalled, bookOrbitSignedIn, cfg = O.UIManager, O._, O.applyAutoRewrite, O.bookOrbitInstalled, O.bookOrbitSignedIn, O.cfg
local clearPageCache, getBookshelf, hookCloseOnlyMenu, hookFooterCritter, isWifiOn, page_cache = O.clearPageCache, O.getBookshelf, O.hookCloseOnlyMenu, O.hookFooterCritter, O.isWifiOn, O.page_cache
local registerSource, resetPick, saveConfig, savePageCache, unregisterSource = O.registerSource, O.resetPick, O.saveConfig, O.savePageCache, O.unregisterSource

-- ---- Settings menu ----------------------------------------------------------------

-- Grouped like the other patches: the two main switches first, then Hero, Shelf,
-- Footer, and Clean Up Cache at the end.
local function rebuildShelf()
    local bs = getBookshelf()
    if bs and type(bs._rebuild) == "function" then pcall(bs._rebuild, bs) end
end
O.rebuildShelf = rebuildShelf

local function toggle(key, label, help, after, enabled_func)
    return {
        text = label,
        help_text = help,
        checked_func = function() return cfg[key] and true or false end,
        enabled_func = enabled_func,
        keep_menu_open = true,
        callback = function()
            cfg[key] = not cfg[key]
            saveConfig()
            if after then pcall(after) end
        end,
    }
end

local function critterSays(key, label)
    return {
        text = label,
        checked_func = function() return cfg[key] and true or false end,
        enabled_func = function() return cfg.footer_critter end,
        keep_menu_open = true,
        callback = function()
            local on = 0
            for _i, k in ipairs({ "critter_say_page", "critter_say_witty", "critter_say_recs", "critter_say_quotes" }) do
                if cfg[k] then on = on + 1 end
            end
            if cfg[key] and on <= 1 then return end -- keep at least one
            cfg[key] = not cfg[key]
            saveConfig()
            resetPick()
            rebuildShelf()
        end,
    }
end

local function cleanUpCacheItem()
    return {
        text = _("Clean Up Cache…"),
        help_text = _("Old covers and leftovers go. The newest cover of each book is kept (at most 600, or all of them with Offline Library on). Half-finished downloads and deleted Side Panel downloads are removed. The saved Reading Stats numbers are cleared too, even with Offline Library on; they are worked out again when needed. The saved BookOrbit lists are pulled fresh, except with Offline Library on: its saved books and lists are never touched here. Nothing you set changes, and nothing on your BookOrbit server."),
        keep_menu_open = true,
        callback = function()
            UIManager:show(require("ui/widget/confirmbox"):new{
                text = _("Clean up the cache?\n\nOld covers and leftovers go. Newest cover of each book is kept (at most 600, or all of them with Offline Library on). Half-finished downloads and deleted Side Panel downloads are removed. The saved Reading Stats numbers are cleared too, even with Offline Library on; they are worked out again when needed. With Offline Library on, its saved books and lists are not touched. Nothing you set changes, and nothing on your BookOrbit server."),
                ok_text = _("Clean Up"),
                ok_callback = function()
                    local res = BoCovers.cleanUp()
                    -- 2.1.8: Reading Stats' saved numbers (worked out
                    -- again when needed), cleared even with Offline
                    -- Library on. 0.2d: counted, so the message below
                    -- reports them instead of claiming already clean.
                    local stats_files, stats_bytes = 0, 0
                    pcall(function()
                        local okS, Stats = pcall(require, "orbitshelf_stats")
                        if okS and type(Stats) == "table" and Stats.clearStore then
                            stats_files, stats_bytes = Stats.clearStore()
                            stats_files, stats_bytes = stats_files or 0, stats_bytes or 0
                        else
                            local path = require("datastorage"):getDataDir() .. "/cache/bookorbit/orbitshelf_stats.lua"
                            local sz = O.lfs and O.lfs.attributes(path, "size") or 0
                            if os.remove(path) then stats_files, stats_bytes = 1, sz end
                        end
                    end)
                    -- 2.2.18 (TK, m76e): never the Offline Library's data (its lists stay; only
                    -- Delete Offline Library removes them)
                    local parked_cleared = true
                    if not cfg.offline_library then
                        clearPageCache()
                        -- test62: honour the return -- false means a
                        -- writer is busy and the clear retries; the
                        -- message below says so instead of claiming done
                        if O.clearParkedLists then
                            local okC, cleared = pcall(O.clearParkedLists)
                            parked_cleared = okC and cleared == true
                        end
                        savePageCache()
                    end
                    local bs = getBookshelf()
                    if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
                    if not (O.helpersAlive and O.helpersAlive()) then collectgarbage() end
                    local msg
                    if (res.files or 0) + (res.entries or 0) + stats_files == 0 then
                        msg = _("Cache already clean")
                    else
                        local bits = {}
                        if res.files > 0 then
                            bits[#bits + 1] = string.format("%d old files (%.1f MB)", res.files, (res.bytes or 0) / 1048576)
                        end
                        if res.entries > 0 then
                            bits[#bits + 1] = string.format("%d stale downloads", res.entries)
                        end
                        if stats_files > 0 then
                            bits[#bits + 1] = string.format(_("%d saved Reading Stats files (%.1f MB), worked out again when needed"),
                                stats_files, stats_bytes / 1048576)
                        end
                        msg = _("Cleaned: ") .. table.concat(bits, ", ")
                    end
                    if not parked_cleared then
                        msg = msg .. "\n" .. _("Set-aside lists are still being cleared; they will finish in the background.")
                    end
                    UIManager:show(require("ui/widget/infomessage"):new{ text = msg, timeout = 3 })
                end,
            })
        end,
    }
end

-- Offline Library menu: on / off, where it's at, Update Now, Delete
-- 2.2.18: a save started (or carried on) from the menu, watched or in the background
local function offlineRun(watch)
    -- test65: from_menu is sticky summary-owed (cleared only by the
    -- finished summary, cancel, or nothing-left); a background start
    -- also arms the creating-list window pop
    Genres.from_menu = true
    if O.Watch then
        if watch == false then
            O.Watch.starting = true
        elseif O.Watch.clearStarting then
            -- test66 (Bear test65 medium): Save And Watch claims any
            -- window a background start already popped
            -- (starting_shown cleared), so list-created/saving-started
            -- never hides the window being watched
            pcall(O.Watch.clearStarting)
        else
            O.Watch.starting = nil
        end
    end
    if O.saveLog then pcall(O.saveLog, "menu start: watch=%s, summary owed=yes", tostring(watch)) end
    Genres.build(false)
    if watch and O.Watch and (Genres.running or Genres.paused) then O.Watch.show()
    elseif watch == false and O.Watch and O.Watch.startingPop
            and (Genres.running or Genres.listing) then
        -- test66: pop only if the build actually started (listing /
        -- quick check). A deferred (refresh/delete), paused or
        -- quick-finished build pops nothing now; the armed pop
        -- still fires when listing really starts, and finish /
        -- cancel / a quick stop disarm it.
        pcall(O.Watch.startingPop)
    end
end
O.offlineRun = offlineRun

-- the saved lists and the hero lose the saved details at once (off or deleted)
local function offlineForgetShown()
    for _k, entry in pairs(page_cache) do
        if type(entry) == "table" and type(entry.items) == "table" then
            for _i, rec in ipairs(entry.items) do Offline.fill(rec, true) end
        end
    end
    -- test 29: the pieces of lists on disk held are read again (prepared afresh)
    if O.Lists then O.Lists.forget() end
    pcall(function()
        local bs = getBookshelf()
        local w = bs and bs._widget
        if type(w) == "table" then
            w._hero_book_cache = nil
            if type(w._preview_book) == "table" then Offline.fill(w._preview_book) end
        end
    end)
end

-- test 37: the delete-running flag, logged when it's set and cleared (TK's log Dec 17: it was
-- left set and nothing said so)
local function setDeleting(on, why)
    O.offline_deleting = on and true or nil
    if cfg.diagnostics then
        O.logger.info(O.TAG, "diag: delete running: " .. (on and "yes" or "no") .. (why and (" (" .. why .. ")") or ""))
    end
end

-- Dialog queue: the download-finish window and the delete-removed window share one
-- queue. Neither auto-closes and neither has an X (modal + no_x): Done / Library…
-- (and Open Bookshelf) dismiss. One shows at a time; the other waits its turn, in
-- arrival order. Shown or still waiting, both survive sleep: at sleep the shown one
-- closes back to the front of the queue, and after the wake it is shown again (with
-- retries while the sleep screen is still up; OutOfScreenSaver tries again too).
-- An entry: { build = function(dismiss) -> spec end,
--             before_show = function(plain) end, after_show = function() end }
-- dismiss(after): closes the shown dialog, runs after (Library… / Open Bookshelf),
-- then shows the next queued dialog on top of whatever after opened (plain tells
-- that dialog's before_show not to close the window after just opened).
local dlg_queue, dlg_current, dlg_w = {}, nil, nil
local genre_pop -- test57: the genre/tags rewrite popup in hand (below), for sleep/wake
local genre_bg -- test66: that popup sent to the background; the Offline
local downloaded_cache -- test66 revised (Bear): Build Genres grey check,
-- cached by Offline.rev / library generation / pick / totals (below)
-- Library card / Genres status row read it (Watch reopens it when safe,
-- Cancel still works), and done/cancel/a new pick clear it
local function genreMenuRefresh()
    -- test66: the still-building card/row appear and clear with the
    -- rewrite, even while Settings stays open (next tick: the
    -- caller's updating state is settled first)
    UIManager:nextTick(function()
        if O.offlineMenuChanged then pcall(O.offlineMenuChanged, true) end
    end)
end
local dlg_retry, dlg_retry_gen = nil, 0
local dlg_close_mode, dlg_close_after -- set just before a close we start ourselves
local dlgShowNext

local function dlgStopRetry()
    dlg_retry_gen = dlg_retry_gen + 1
    if dlg_retry then UIManager:unschedule(dlg_retry) dlg_retry = nil end
end

local function dlgClosed(w, entry)
    if dlg_w ~= w or dlg_current ~= entry then return end -- stale, or already handled
    dlg_w, dlg_current = nil, nil
    local mode, after = dlg_close_mode, dlg_close_after
    dlg_close_mode, dlg_close_after = nil, nil
    if mode == "sleep" then
        table.insert(dlg_queue, 1, entry) -- shown again after the wake, still first
        return
    end
    -- dismissed by a button, or closed from outside: the next one waits no longer
    if after then pcall(after) end
    if #dlg_queue > 0 then
        local plain = after ~= nil
        UIManager:nextTick(function() dlgShowNext(plain) end)
    end
end

-- after the wake: try again while the sleep screen is still up (tap-to-exit can
-- outlast onResume), then leave it to onOutOfScreenSaver calling this again
function O.finishWake()
    if dlg_w or dlg_current or #dlg_queue == 0 then return end
    -- test66 (Bear test65 medium): onResume + onOutOfScreenSaver
    -- double-fire must not reset a retry already counting; the
    -- pending try re-checks the queue and the sleep screen itself
    if dlg_retry then return end
    dlgStopRetry()
    local gen, left = dlg_retry_gen, 20
    local try
    try = function()
        if gen ~= dlg_retry_gen then return end
        dlg_retry = nil
        if dlg_w or dlg_current or #dlg_queue == 0 then return end
        if require("device").screen_saver_mode then
            left = left - 1
            if left > 0 then dlg_retry = try UIManager:scheduleIn(1.5, try) end
            return
        end
        dlgShowNext()
    end
    dlg_retry = try
    -- 1.5 s: after the home screen is back (SimpleUI draws it on the wake)
    UIManager:scheduleIn(1.5, try)
end

dlgShowNext = function(plain)
    -- test57: an entry dropped while waiting/parked (its work finished, or it
    -- was cancelled/superseded) never shows
    while #dlg_queue > 0 and dlg_queue[1].dropped do table.remove(dlg_queue, 1) end
    if dlg_w or dlg_current or #dlg_queue == 0 then return end
    if require("device").screen_saver_mode then return O.finishWake() end
    dlgStopRetry()
    local entry = table.remove(dlg_queue, 1)
    dlg_current = entry
    if entry.before_show then pcall(entry.before_show, plain) end
    local dismiss = function(after)
        if dlg_current ~= entry or not dlg_w then return end
        dlg_close_mode, dlg_close_after = "dismiss", after
        local w = dlg_w
        UIManager:close(w)
        if dlg_w == w then dlgClosed(w, entry) end -- on_close did not run (yet)
    end
    local spec = entry.build(dismiss)
    spec.no_x = true
    local w
    spec.on_close = function() dlgClosed(w, entry) end
    w = O.Sheet.show(spec)
    dlg_w = w
    if entry.after_show then pcall(entry.after_show) end
end

local function dlgEnqueue(entry)
    dlg_queue[#dlg_queue + 1] = entry
    -- asleep: dlgShowNext defers to the wake retry; one already up: this one waits
    if not dlg_w and not dlg_current then dlgShowNext() end
end

-- going to sleep with one open: it closes (SimpleUI's home goes back up on the
-- wake) and comes back after the wake; ones still waiting simply stay waiting
function O.finishSleep()
    dlgStopRetry()
    if dlg_w and dlg_current then
        dlg_close_mode, dlg_close_after = "sleep", nil
        local w, entry = dlg_w, dlg_current
        w.quiet_close = true
        UIManager:close(w)
        if dlg_w == w then dlgClosed(w, entry) end -- on_close did not run (yet)
    end
end

-- low-memory reclaim must never drop a dialog still waiting to be seen (it runs at
-- sleep, right after finishSleep put the shown one back in the queue)
function O.menuForget() end

-- test 37 (TK, m106b: "make it not dismissable until delete is done"; "soft flash for delete
-- progress"): "Removing… please wait" stays up until the delete is done (taps, swipes and Back
-- do nothing; sleep still works), with the covers done so far. Redrawn every 5 s without a
-- flash; a soft flash at most once a minute, only for 1,000 books or more.
-- test 40 (TK, m110a, approved Dec 17-18): the Removing window, Watch's look: the windows
-- behind close first; the covers to go are counted first, then "x of total" with a bar, MB,
-- time left; numbers drawn again every 10 s only when they moved ("ui", no flash), one soft
-- flash at half way for 1,000+ books; no X, Back and taps do nothing (a full-screen layer under
-- it), auto sleep paused, the power button still works. pop.finish(summary) closes it and shows
-- the floating done window (m110b).
local busy_current -- the Removing window in hand, for sleep (its timer stops, then resumes)
-- test67 (TK visual fail, Bear ruling narrowed): slept mid-delete,
-- SimpleUI closed its own home on sleep and the stock file browser
-- showed behind the Removing window on wake. Restore is wake-side
-- only, only while a delete/save dialog is live AND home was live
-- pre-sleep, via SimpleUI's own show path (screens/sui_homescreen
-- ScreenEngine.show), moved behind the dialog. No supported entry
-- = SimpleUI-owned, named in the tracer, no hand-rolled home clone.
-- Summary-after-finish already restores; scope is mid-operation only.
local surface_records = {} -- test69 (Bear): stack of { op, kind, home }; a second dialog never overwrites the first
local surface_op_seq = 0
local wake_restore_skip_logged = false
local function homeInStack()
    for _i, entry in ipairs(UIManager._window_stack or {}) do
        local w = entry and entry.widget
        if type(w) == "table" and w.covers_fullscreen
                and (w.name == "homescreen" or w.name == "simpleui") then
            return w
        end
    end
    return nil
end
-- 2.2.18 (Bear): named full stack, bottom to top. The stock file
-- browser and the governing dialog are named by identity (their
-- widget name is nil in TK's log, which hid the layer fault).
local function fileBrowserWidget()
    local FM = package.loaded["apps/filemanager/filemanager"]
    return type(FM) == "table" and FM.instance or nil
end
local function governingWidget(r)
    if not r then return nil end
    if r.kind == "watch" then
        return O.Watch and O.Watch.widget and O.Watch.widget() or nil
    end
    return type(r.op) == "table" and r.op.widget or nil
end
local function stackNames(governing)
    local names = {}
    local fb, dlg = fileBrowserWidget(), governingWidget(governing)
    for _i, entry in ipairs(UIManager._window_stack or {}) do
        local w = entry and entry.widget
        if type(w) == "table" and w.covers_fullscreen
                and (w.name == "homescreen" or w.name == "simpleui") then
            names[#names + 1] = "SimpleUI home"
        elseif w ~= nil and w == fb then
            names[#names + 1] = "file browser"
        elseif w ~= nil and w == dlg then
            names[#names + 1] = "dialog"
        else
            names[#names + 1] = tostring(type(w) == "table" and w.name or "?")
        end
    end
    return table.concat(names, " > ")
end
local function stackIndexOf(widget)
    if not widget then return nil end
    for i, entry in ipairs(UIManager._window_stack or {}) do
        if entry and entry.widget == widget then return i end
    end
    return nil
end
local function dialogLive()
    if busy_current then return true end
    return O.Watch and O.Watch.isShown and O.Watch.isShown() or false
end
-- test68 (Bear ruling, device-proven test67 revised): SimpleUI
-- closes its home when the sleep screen shows, before the suspend
-- handler runs, so capture at suspend always saw home=false.
-- Record the surface under the dialog when the dialog opens,
-- tied to that operation; restore on wake only for a recorded
-- home with the same dialog still live. Stock library, a book,
-- or a finished operation records no home / clears the record,
-- so nothing is restored there.
local function noteDialogSurface(op, kind)
    for _i, r in ipairs(surface_records) do
        if r.op == op then return r end -- already noted (reopen/re-show)
    end
    surface_op_seq = surface_op_seq + 1
    local rec = { op = op, kind = kind, id = surface_op_seq,
        home = homeInStack() ~= nil }
    surface_records[#surface_records + 1] = rec
    if cfg.diagnostics then
        O.logger.info(O.TAG, string.format(
            "diag: dialog surface record op=%d kind=%s home=%s stack [%s]",
            rec.id, tostring(kind), tostring(rec.home), stackNames()))
    end
    return rec
end
local function clearDialogSurface(op)
    for i = #surface_records, 1, -1 do
        if surface_records[i].op == op then
            if cfg.diagnostics then
                O.logger.info(O.TAG, string.format(
                    "diag: dialog surface record cleared op=%d kind=%s",
                    surface_records[i].id, tostring(surface_records[i].kind)))
            end
            table.remove(surface_records, i)
        end
    end
end
local function recordLive(r)
    if r.kind == "busy" then return busy_current == r.op end
    -- test70 (Bear): no shown gate. Sleep parks the genre popup
    -- (shown=false at suspend), so the gate made restore dead in
    -- practice (test69 log op8 skip); the record noted at show
    -- time governs while this popup is still the live one.
    if r.kind == "genre" then return genre_pop == r.op end
    if r.kind == "watch" then
        return O.Watch and O.Watch.isShown and O.Watch.isShown() or false
    end
    return false
end
-- test69: the topmost live record with a recorded home governs
local function liveHomeRecord()
    for i = #surface_records, 1, -1 do
        local r = surface_records[i]
        if r.home and recordLive(r) then return r end
    end
    return nil
end
local function surfaceRecordText()
    local r = surface_records[#surface_records]
    return r and string.format("op=%d kind=%s home=%s depth=%d",
        r.id, tostring(r.kind), tostring(r.home), #surface_records) or "none"
end
O.noteWatchSurface = function() noteDialogSurface("watch", "watch") end
O.clearWatchSurface = function() clearDialogSurface("watch") end
local function restoreHomeBehindDialog(why)
    -- test67 revised (Bear): a silent skip proved nothing. Log the
    -- reason once per sleep (resume + out-of-screensaver both call).
    local function skip(reason)
        if cfg.diagnostics and not wake_restore_skip_logged then
            wake_restore_skip_logged = true
            O.logger.info(O.TAG, string.format(
                "diag: wake home restore (%s): skipped, %s; record=%s dialog=%s stack [%s]",
                why, reason, surfaceRecordText(),
                tostring(dialogLive()), stackNames()))
        end
    end
    local governing = liveHomeRecord()
    if not governing then
        skip("no recorded home under a live dialog") return
    end
    if require("device").screen_saver_mode then return end -- OutOfScreenSaver retries
    local before = stackNames(governing)
    local home = homeInStack()
    local dlg = governingWidget(governing)
    -- 2.2.18 (Bear): effective position, not mere presence. Home
    -- buried under a full-screen window (the stock file browser
    -- in TK's test70 photos) is repositioned, not skipped. The
    -- governing dialog above home is the one allowed cover.
    if home then
        local home_at, buried = stackIndexOf(home), false
        for i = (home_at or 0) + 1, #(UIManager._window_stack or {}) do
            local w = UIManager._window_stack[i]
                and UIManager._window_stack[i].widget
            if type(w) == "table" and w.covers_fullscreen
                    and not w._parked and w ~= dlg then
                buried = true break
            end
        end
        if not buried then skip("home already effective") return end
    end
    local ok, hs_source = true, "already in stack"
    if not home then
        -- test67 revised (Bear): package.loaded alone named SimpleUI-owned
        -- even when require would load it; try require as the fallback.
        local HS = package.loaded["screens/sui_homescreen"]
        hs_source = HS and "loaded" or "require"
        if not HS then
            local okHS, loaded = pcall(require, "screens/sui_homescreen")
            HS = okHS and loaded or nil
        end
        if not (type(HS) == "table" and type(HS.show) == "function") then
            if cfg.diagnostics then
                O.logger.info(O.TAG, "diag: wake home restore (" .. why
                    .. "): no supported SimpleUI show entry, SimpleUI-owned; stack " .. before)
            end
            return
        end
        ok = pcall(HS.show)
        home = ok and homeInStack() or nil
    end
    if home then
        -- 2.2.18 (Bear): place home by identity, above the stock
        -- file browser and below the live governing dialog. The
        -- old fixed position 2 assumed the dialog was still in
        -- the stack; the genre popup is parked at sleep, so home
        -- landed under the file browser and stock painted on top.
        -- No dialog in stack (parked/background): home goes above
        -- the file browser and the re-shown dialog lands above it.
        local stack = UIManager._window_stack
        local entry
        for i = #stack, 1, -1 do
            if stack[i].widget == home then entry = table.remove(stack, i) break end
        end
        if entry then
            local file_at = stackIndexOf(fileBrowserWidget())
            local dlg_at = stackIndexOf(dlg)
            local pos = file_at and file_at + 1 or #stack + 1
            if dlg_at and pos > dlg_at then pos = dlg_at end
            table.insert(stack, pos, entry)
        end
        UIManager:setDirty(nil, "flashui")
    end
    if cfg.diagnostics then
        O.logger.info(O.TAG, string.format(
            "diag: wake home restore (%s): governing op=%d kind=%s show ok=%s home=%s via %s home_at=%s file_at=%s dialog_at=%s stack before [%s] after [%s]",
            why, governing.id, tostring(governing.kind), tostring(ok), tostring(home ~= nil), hs_source,
            tostring(stackIndexOf(home)), tostring(stackIndexOf(fileBrowserWidget())),
            tostring(stackIndexOf(dlg)), before, stackNames(governing)))
    end
end
local genre_sleep_at
function O.menuOnSuspend()
    -- test68: capture order is device-proven (home already closed
    -- here); the dialog-open record above governs restore. This
    -- log stays as evidence. Sleep time is excluded from the
    -- item 209 elapsed display (Bear ruling).
    if not genre_sleep_at then genre_sleep_at = os.time() end -- test69: double suspend keeps first span
    local dlg, home = dialogLive(), homeInStack()
    wake_restore_skip_logged = false
    if cfg.diagnostics then
        O.logger.info(O.TAG, string.format(
            "diag: suspend home capture: dialog=%s home=%s record=%s stack [%s]",
            tostring(dlg), tostring(home ~= nil),
            surfaceRecordText(),
            stackNames()))
    end
    if busy_current and busy_current.suspend then pcall(busy_current.suspend) end
    -- test57: the genre popup parks in the dialog queue (finishSleep, right
    -- after this); its tick stops so nothing redraws into the sleep screen
    if genre_pop and genre_pop.suspend then pcall(genre_pop.suspend) end
end
local function excludeSleepFromElapsed()
    if not genre_sleep_at then return end
    local slept = math.max(0, os.time() - genre_sleep_at)
    genre_sleep_at = nil
    if slept > 0 then
        if genre_pop and genre_pop.at then genre_pop.at = genre_pop.at + slept end
        if genre_bg and genre_bg ~= genre_pop and genre_bg.at then
            genre_bg.at = genre_bg.at + slept
        end
        if Genres.updating and Genres.updating.at then
            Genres.updating.at = Genres.updating.at + slept
        end
    end
end
function O.menuOnResume()
    excludeSleepFromElapsed()
    if busy_current and busy_current.resume then pcall(busy_current.resume) end
    restoreHomeBehindDialog("resume")
    -- test57: tick again; finishWake re-shows the parked popup, and the tick
    -- drops it instead if the picked library finished while asleep
    if genre_pop and genre_pop.resume then pcall(genre_pop.resume) end
end
function O.menuOutOfScreenSaver()
    excludeSleepFromElapsed() -- test69 (Bear): wake without resume also excludes sleep
    restoreHomeBehindDialog("out-of-screensaver")
end
local function busyPopup(title, n, mb, sub)
    if O.closeEverything then pcall(O.closeEverything) end
    local path = O.Store.root() .. "/.delete-progress"
    os.remove(path)
    local pop = { path = path, n = n, mb = mb }
    local t0 = os.time()
    local dlg
    local stopped, half_flashed, last_done = false, false, -1
    local function spec()
        local done, total = BoCovers.readProgress(path)
        local items = {}
        if pop.details_done then items[#items + 1] = { kind = "text", text = "✓ " .. _("Book details and lists removed") } end
        if total and total > 0 then
            local frac = math.min(1, (done or 0) / total)
            items[#items + 1] = { kind = "text", text = T(_("%1 of %2 covers"), done or 0, total), size = 22, bold = true }
            items[#items + 1] = { kind = "bar", frac = frac, colour = "red" }
            local el = os.time() - t0
            local line = T(_("%1%"), math.floor(frac * 100))
            if (done or 0) > 0 and el >= 5 then
                local left = math.floor(el * (total - done) / done)
                line = line .. " · " .. T(_("about %1 left"), Genres.duration(math.max(left, 1)))
            end
            items[#items + 1] = { kind = "text", text = line }
        else
            items[#items + 1] = { kind = "text", text = _("Counting the covers…"), size = 22, bold = true }
            items[#items + 1] = { kind = "bar", frac = 0, colour = "red" }
        end
        items[#items + 1] = { kind = "text", size = 11, dim = true,
            text = _("The screen is locked until it's done, then you'll see what was removed. Auto sleep is paused; the power button still works.") }
        return { title = title, subtitle = sub or (n > 0 and (mb and T(_("%1 books · %2 MB"), n, mb) or T(_("%1 books"), n)) or nil),
            modal = true, no_x = true, sections = { { colour = "red", plain = true, items = items } } }
    end
    -- a full-screen layer under it: taps, holds and swipes do nothing (test 39)
    local blocker
    pcall(function()
        local Geom = require("ui/geometry")
        local GestureRange = require("ui/gesturerange")
        local InputContainer = require("ui/widget/container/inputcontainer")
        local Screen = require("device").screen
        local full = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
        blocker = InputContainer:new{ dimen = full, covers_fullscreen = false }
        blocker.ges_events = {}
        for _i, g in ipairs({ "tap", "hold", "hold_release", "swipe", "pan", "pan_release",
                "two_finger_tap", "two_finger_swipe", "spread", "pinch", "double_tap" }) do
            blocker.ges_events["Eat_" .. g] = { GestureRange:new{ ges = g, range = full } }
            blocker["onEat_" .. g] = function() return true end
        end
        function blocker:onClose() return true end
        function blocker:paintTo() end
        UIManager:show(blocker)
    end)
    local held = false
    pcall(function()
        local PluginShare = require("pluginshare")
        if not PluginShare.pause_auto_suspend then PluginShare.pause_auto_suspend, held = true, true end
    end)
    dlg = O.Sheet.show(spec())
    pop.widget = dlg -- 2.2.18: governing dialog identity for wake layering
    local tick
    tick = function()
        if stopped then return end
        if not require("device").screen_saver_mode and dlg then
            local done, total = BoCovers.readProgress(path)
            if (done or 0) ~= last_done or pop.redraw then
                pop.redraw = nil
                last_done = done or 0
                pcall(dlg.rebuild, dlg, spec())
                if not half_flashed and n >= 1000 and total and total > 0 and (done or 0) * 2 >= total then
                    half_flashed = true
                    UIManager:setDirty(dlg, function() return "flashui", dlg.region end)
                end
            end
        end
        UIManager:scheduleIn(10, tick)
    end
    UIManager:scheduleIn(2, tick)
    function pop.update() pop.redraw = true end
    -- sleep: the 10 s redraw timer stops (it used to fire into the sleep
    -- screen and re-arm); waking starts it again while the delete runs
    function pop.suspend() UIManager:unschedule(tick) end
    function pop.resume() if not stopped then UIManager:scheduleIn(1, tick) end end
    busy_current = pop
    noteDialogSurface(pop, "busy")
    local function stop()
        stopped = true
        if busy_current == pop then busy_current = nil end
        clearDialogSurface(pop)
        UIManager:unschedule(tick)
        os.remove(path)
        if held then
            held = false
            pcall(function()
                if not (O.Watch and O.Watch.isShown and O.Watch.isShown()) then
                    require("pluginshare").pause_auto_suspend = nil
                end
            end)
        end
        if blocker then UIManager:close(blocker) blocker = nil end
        if dlg then dlg.quiet_close = true UIManager:close(dlg) dlg = nil end
    end
    function pop.close() stop() UIManager:setDirty(nil, "flashui") end
    -- summary: { title, sub, books, covers, bytes }
    -- the removed window goes through the dialog queue (above): no auto-close, no X,
    -- Done / Library… dismiss, and it survives sleep (finished asleep, still open at
    -- sleep, or waiting behind the download-finish window)
    function pop.finish(sm)
        stop()
        sm = sm or {}
        local el = math.max(1, os.time() - t0)
        local big = T(_("%1 books"), sm.books or n)
        if sm.covers and sm.covers > 0 then big = big .. " · " .. T(_("%1 covers"), sm.covers) end
        local freed = sm.bytes and sm.bytes > 0 and string.format("%.0f", sm.bytes / 1048576) or mb
        dlgEnqueue({
            after_show = function() UIManager:setDirty(nil, "flashui") end,
            build = function(dismiss)
                local lines = {}
                lines[#lines + 1] = { kind = "text", text = big, size = 22, bold = true }
                lines[#lines + 1] = { kind = "bar", frac = 1, colour = "red" }
                lines[#lines + 1] = { kind = "text", text = freed and T(_("%1 MB freed in %2"), freed, Genres.duration(el))
                    or T(_("Done in %1"), Genres.duration(el)) }
                lines[#lines + 1] = { kind = "text", dim = true, text = sm.note or _("Shelves fill from BookOrbit when Wi-Fi is on.") }
                lines[#lines + 1] = { kind = "pills", list = {
                    { text = _("Done"), fill = true, keep = true, callback = function() dismiss() end },
                    { text = _("Library…"), keep = true, callback = function()
                        dismiss(function()
                            if O.libraryPicker then UIManager:nextTick(function() pcall(O.libraryPicker, nil) end) end
                        end)
                    end },
                } }
                return { title = sm.title or _("Removed"), subtitle = sm.sub, float = true, modal = true, no_x = true,
                    sections = { { colour = "red", plain = true, items = lines } } }
            end,
        })
    end
    UIManager:forceRePaint()
    return pop
end

-- (test 40: the whole delete is removeLibs with every saved library; see below)

-- 2.2.18 (TK, m72 / m75 / m76): the Library picker and Offline Library's start and stop.
-- The Library: All Libraries or Custom (ticked); the shelves show it and Offline Library
-- saves it. Nothing changes until Done; saving always asks first (test 17).
local WATCH_TIP = _("Save And Watch keeps your Kobo awake with the light on (auto sleep paused) until it's done or you hide it. Best plugged in for big libraries.")
O.WATCH_TIP = WATCH_TIP
local function libName(id)
    if tonumber(id) == 0 then return _("No Library") end
    local n = O.Libs.names()[tonumber(id)]
    return n or T(_("Library %1"), tostring(id))
end
-- 2.2.18 (TK, m76): what the Library row says
local function libraryText()
    local mode, list = O.libraryChoice()
    if mode == "all" then return _("All Libraries") end
    if mode == "custom" then
        if #list == 0 then return _("None") end
        local names = {}
        for i = 1, #list do names[#names + 1] = libName(list[i]) end
        return table.concat(names, " + ")
    end
    -- not picked yet: as before
    local tl = Genres.tweaksOn() and Genres.tweaksLib()
    return tl and libName(tl) or _("All Libraries")
end

-- test57 (approved hybrid): What Counts As A Genre gets a progress popup.
-- A picked library with its own exact-scope list: modal, no X, Back/outside
-- taps do nothing, and it stays until that list is rewritten (the rewrite
-- queue does it first); the whole-library rewrite then carries on in the
-- background. All Libraries, a picked library that is only a filtered view
-- of a covering whole list (test64c: Books out of the 14,975 list), or no
-- exact picked list loaded to watch: Continue In Background dismisses it
-- and the full rewrite carries on behind it. Cancel either way puts the
-- old setting back,
-- cancels the rewrite and clears its kept pending pick, so a restart never
-- resumes the cancelled pick; lists already rewritten are rewritten back in
-- the background. It rides the dialog queue above, so sleep parks it and
-- the wake shows it again (dropped instead if it finished meanwhile).
-- rewriteLoadedLists only reports at the very end, so "picked library done"
-- and the lists-done count are read off page_cache: a rewritten big list is
-- replaced (new folder), a rewritten small list's rev moves.
local function genrePopFingerprint(e)
    return type(e) == "table" and { e = e, dir = e.dir, rev = e.rev } or nil
end
local function genrePopMoved(snap, cur)
    if not snap then return false end
    return cur ~= snap.e or (type(cur) == "table" and (cur.dir ~= snap.dir or cur.rev ~= snap.rev))
end
local function genrePopChanged(st)
    local n = 0
    for k, snap in pairs(st.snap) do
        if genrePopMoved(snap, page_cache[k]) then n = n + 1 end
    end
    local picked_done = st.picked_key ~= nil
        and genrePopMoved(st.picked_snap, page_cache[st.picked_key]) or false
    return n, picked_done
end
local function genrePopClose(st)
    if not st or st.closed then return end
    st.closed = true
    if st.stop_tick then st.stop_tick() end
    if st.entry then st.entry.dropped = true end -- waiting/parked: never shows
    if genre_pop == st then genre_pop = nil end
    clearDialogSurface(st)
    local dismiss, shown = st.dismiss, st.shown
    st.dismiss, st.shown, st.widget = nil, false, nil
    if shown and dismiss then pcall(dismiss) end
end
-- test66: to the background, but kept: Offline Library settings
-- shows it still building (card + Genres status row) until the
-- rewrite finishes or is cancelled there
local function genrePopToBackground(st, note)
    st.background = true
    genre_bg = st
    genrePopClose(st)
    Genres.note(note, true)
    genreMenuRefresh()
end
local function genrePopBackground(st)
    if st.closed then return end
    -- test70 (Bear): banner follows the pick, same Title Case
    -- family as the approved headings (was genres for Tags/Both)
    genrePopToBackground(st, st.v == "tags" and _("Updating Tags in the background")
        or st.v == "both" and _("Updating Genres/Tags in the background")
        or _("Updating Genres in the background"))
    if cfg.diagnostics then
        O.logger.info(O.TAG, "diag: genre popup: continue in background (" .. tostring(st.v) .. ")")
    end
end
local function genrePopCancel(st, from_background)
    if st.cancelled or (st.closed and not from_background) then return end
    st.cancelled = true
    if genre_bg == st then genre_bg = nil end
    local prev, v = st.prev, st.v
    cfg.genre_source = prev ~= "both" and prev or nil
    saveConfig()
    Genres.rev = (Genres.rev or 0) + 1
    if O.clearGroupMemo then pcall(O.clearGroupMemo) end
    Genres.updating = nil -- the cancelled rewrite's late callback owns nothing
    if O._genre_rewrite_handle == st.handle then O._genre_rewrite_handle = nil end
    if st.handle then pcall(st.handle.cancel) end
    if O._genrePendingClear then pcall(O._genrePendingClear, v) end
    local changed = genrePopChanged(st)
    genrePopClose(st)
    local bs = getBookshelf()
    if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
    if cfg.diagnostics then
        O.logger.info(O.TAG, string.format(
            "diag: genre popup: cancel %s -> back to %s, %d list(s) already rewritten",
            tostring(v), tostring(prev), changed))
    end
    if changed == 0 or not O.rewriteLoadedLists then
        Genres.note(_("Genres stay as they were"), true)
        genreMenuRefresh() -- test66: the still-building card clears
        return
    end
    -- some lists already carry the cancelled pick: write them back, in the
    -- background (its kept pending pick is the old setting, cleared on done)
    -- test66: back/books ride along so the card can say what it is
    Genres.updating = { source = prev, gen = nil, at = os.time(),
        back = true, books = st.books }
    Genres.note(_("Putting genres back…"), true)
    local okR, _n, _w, h = pcall(O.rewriteLoadedLists, function(ok, w2, gen)
        if not Genres.updating or Genres.updating.gen ~= gen then return end
        Genres.updating = nil
        O._genre_rewrite_handle = nil
        if O.clearGroupMemo then pcall(O.clearGroupMemo) end
        local bs2 = getBookshelf()
        if bs2 and bs2.sourceChanged then pcall(bs2.sourceChanged, bs2, SOURCE_ID) end
        Genres.note(ok and _("Genres back as they were")
            or _("Genres couldn't go back yet"), true)
        genreMenuRefresh() -- test66: the still-building card clears
        if cfg.diagnostics then
            O.logger.info(O.TAG, "diag: genre popup: rewrite back "
                .. (ok and "done" or tostring(w2)))
        end
    end)
    if okR and h then
        O._genre_rewrite_handle = h
        if Genres.updating then Genres.updating.gen = h.gen end
        genreMenuRefresh() -- test66: card shows the rewrite back
    else
        Genres.updating = nil
        genreMenuRefresh()
    end
end
-- test68 Board item 209 (TK approved mockups Dec 31): Time
-- Elapsed instead of a non-moving progress bar, on the big Watch
-- window and the Offline Library card. Headings follow the pick.
local function elapsedText(sec)
    sec = math.max(0, math.floor(sec or 0))
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    local ss = sec % 60
    if h > 0 then return string.format("%d:%02d:%02d", h, m, ss) end
    return string.format("%d:%02d", m, ss)
end
-- 2.2.18 (Bear): completion/auto banner follows the pick, same
-- family as the approved headings and background banner
local function updatedText(v)
    if v == "tags" then return _("Tags updated") end
    if v == "both" then return _("Genres/Tags updated") end
    return _("Genres updated")
end
local function updatingTitle(v)
    if v == "tags" then return _("Updating Tags") end
    if v == "both" then return _("Updating Genres/Tags") end
    return _("Updating Genres")
end
local function genrePopSpec(st)
    local changed = genrePopChanged(st)
    st.changed = changed
    st.sig = "switching" -- test58: no progress line (lists-done could not show closeness)
    local items = {
        { kind = "text", bold = true,
            text = T(_("What Counts As A Genre: %1"), st.v_name) },
        { kind = "text", text = st.can_background
            and _("This can carry on in the background. Cancel keeps the old setting.")
            or T(_("This stays until %1 is rewritten. The whole library then carries on in the background."), st.name) },
        { kind = "text", dim = true,
            text = _("Switching, Please Wait. Still Working.") },
        { kind = "text", bold = true,
            text = T(_("Time Elapsed %1"),
                elapsedText(os.time() - (st.at or os.time()))) },
    }
    if st.warn then
        items[#items + 1] = { kind = "text", size = 11, dim = true,
            text = _("No tags have come from BookOrbit for these books yet, so Genres Only and Tags Only look the same. If tags are added in BookOrbit, Rebuild Genres picks them up.") }
    end
    local pills = {}
    if st.can_background then
        pills[#pills + 1] = { text = _("Continue In Background"), fill = true,
            keep = true, colour = "green",
            callback = function() genrePopBackground(st) end }
    end
    pills[#pills + 1] = { text = _("Cancel"), keep = true,
        callback = function() genrePopCancel(st) end }
    items[#items + 1] = { kind = "pills", list = pills }
    local spec = { title = updatingTitle(st.v), float = true, modal = true,
        no_x = true,
        subtitle = st.books and T(_("%1 · %2 books"), st.name, st.books) or st.name,
        sections = { { colour = "blue", plain = true, items = items } } }
    st.spec = spec
    return spec
end
local function genrePopTick(st)
    if st.closed or st.finished then return end
    local changed, picked_done = genrePopChanged(st)
    if picked_done and not st.can_background then
        genrePopToBackground(st, updatedText(st.v) .. _("; rest in background"))
        if cfg.diagnostics then
            O.logger.info(O.TAG, "diag: genre popup: picked library rewritten, whole list in background")
        end
        return
    end
    if st.shown and st.widget and not require("device").screen_saver_mode then
        -- test68 item 209 (Bear): elapsed rides the existing 1 s
        -- tick, rebuilt every 30 s (Bear supplement), no new timer; sleep excluded
        -- by the suspend/resume adjustment of st.at
        local elapsed = os.time() - (st.at or os.time())
        if elapsed - (st.elapsed_shown_at or 0) >= 30
                and st.widget.rebuild then
            st.elapsed_shown_at = elapsed
            pcall(st.widget.rebuild, st.widget, genrePopSpec(st))
            if cfg.diagnostics and elapsed >= 60 and not st.still_logged then
                st.still_logged = true
                O.logger.info(O.TAG, string.format(
                    "diag: genre popup: still working, %d s elapsed", elapsed))
            end
        end
    end
end
-- snapshot before the setting/rewrite changes anything; show once the
-- rewrite is actually queued (genrePopShow), discard otherwise (genrePopDone)
local function genrePopBegin(v, prev, v_name, prev_name)
    local mode, list = O.libraryChoice()
    local all = mode == "all" or (mode == "custom" and #list == 0)
        or (not mode and not Genres.tweaksLib())
    local list_key = Genres.listKey()
    local shown_list = page_cache[list_key]
    local shown_total = type(shown_list) == "table"
        and (tonumber(shown_list.total)
            or (type(shown_list.items) == "table" and #shown_list.items)) or nil
    -- test64c (TK Dec 30, piece 0.2c): exact scope versus covering
    -- superset. Only a loaded list that is exactly the picked scope
    -- can be watched for "picked library done" and hold the popup;
    -- a picked library served as a filtered view of the whole list
    -- (Books out of 14,975) has no finish of its own before the full
    -- rewrite ends, so it behaves like All Libraries: the popup
    -- shows the picked count and offers Continue In Background, with
    -- the full rewrite carrying on behind it. A loaded list that
    -- neither matches nor covers the pick (or no list at all) also
    -- cannot be watched, so it gets the background offer too rather
    -- than locking the screen on a finish that cannot be seen.
    -- Scope is proven by the test60 helpers, not the libs tag alone.
    local scope = not all and O.listFilterNow and O.listFilterNow() or nil
    local exact, superset = false, false
    if not all and type(shown_list) == "table" and scope then
        local okE, is_exact = pcall(O.scopeMatches, shown_list, scope)
        exact = okE and is_exact == true
        if not exact then
            local okC, covers = pcall(O.scopeCovers, shown_list, scope)
            superset = okC and covers == true
        end
    end
    local picked_key = exact and list_key or nil
    local picked = exact and shown_list or nil
    local books = shown_total
    if superset then
        -- the picked count, from the same filtered view the shelves
        -- use (memoised in Genres.library); never the whole-list
        -- total. Unknown/empty: show no count rather than a wrong one.
        local okN, n = pcall(Genres.libraryCount)
        books = okN and tonumber(n) and tonumber(n) > 0 and tonumber(n) or nil
    elseif not all and not exact then
        books = nil -- no exact list: its total is not the picked count
    end
    if cfg.diagnostics then
        O.logger.info(O.TAG, string.format(
            "diag: genre popup: scope %s list %s total %s exact %s superset %s picked books %s background %s",
            tostring(scope or (all and "all" or "?")), tostring(list_key),
            tostring(shown_total), tostring(exact), tostring(superset),
            tostring(books), tostring(all or not exact)))
    end
    local snap = {}
    for k, e in pairs(page_cache) do snap[k] = genrePopFingerprint(e) end
    local st = { v = v, prev = prev, v_name = v_name, prev_name = prev_name,
        all = all, name = libraryText(), picked_key = picked_key,
        picked_snap = genrePopFingerprint(picked),
        exact = exact, superset = superset,
        can_background = all or not exact,
        books = books,
        snap = snap, at = os.time(), n = 0, tick_gen = 0 }
    function st.stop_tick()
        st.tick_gen = st.tick_gen + 1
        if st.tick_fn then UIManager:unschedule(st.tick_fn) st.tick_fn = nil end
    end
    function st.start_tick()
        local gen = st.tick_gen + 1
        st.tick_gen = gen
        local tick
        tick = function()
            if st.closed or gen ~= st.tick_gen then return end
            genrePopTick(st)
            if not st.closed and gen == st.tick_gen then
                UIManager:scheduleIn(1, tick)
            end
        end
        st.tick_fn = tick
        UIManager:scheduleIn(1, tick)
    end
    function st.suspend()
        st.shown, st.widget = false, nil
        st.stop_tick()
    end
    function st.resume()
        if not st.closed then st.start_tick() end
    end
    return st
end
local function genrePopShow(st)
    genre_pop = st
    st.entry = {
        build = function(dismiss)
            st.dismiss = dismiss
            return genrePopSpec(st)
        end,
        after_show = function()
            st.shown = true
            noteDialogSurface(st, "genre") -- test69 (Bear): note at show, not enqueue
            -- the queue owns the widget; the sheet just shown is on top
            local stack = UIManager._window_stack or {}
            local top = stack[#stack] and stack[#stack].widget
            if type(top) == "table" and top.spec == st.spec then st.widget = top end
        end,
    }
    dlgEnqueue(st.entry)
    st.start_tick()
end
local function genrePopDone(st)
    if not st then return end
    st.finished = true
    if genre_bg == st then genre_bg = nil end
    genrePopClose(st)
    genreMenuRefresh() -- test66: the still-building card clears
end
-- test66: is the background rewrite still the one running, and can
-- its popup come back? Only a Continue In Background popup can:
-- an exact picked library already rewritten would bounce straight
-- back to the background on its tick, so that one is card-only
-- (its Cancel still works from the card).
local function genreBgLive()
    local st, up = genre_bg, Genres.updating
    if not st or st.cancelled or st.finished or not up then return nil end
    if up.source ~= st.v then return nil end
    if st.handle and up.gen and up.gen ~= st.handle.gen then return nil end
    return st
end
local function genrePopReopen()
    local st = genreBgLive()
    if not st or not st.can_background then return false end
    -- test67 (TK request, Bear ruling wider): Watch closes the
    -- Settings menu / Library window behind it, like the save card
    -- and Library window Watch already do -- in both branches,
    -- including already-up. closeEverything closes menus/Settings
    -- only, never this popup or the background rewrite itself.
    if genre_pop == st then -- already up / parked for wake
        if O.closeEverything then pcall(O.closeEverything) end
        return true
    end
    if O.closeEverything then pcall(O.closeEverything) end
    -- test67 revised (Bear HIGH): genre_bg must stay set until the
    -- popup actually shows. Clearing it before the tick made the
    -- tick guard read nil, so the popup never showed and the card
    -- lost Watch/Cancel while the rewrite ran on orphaned.
    UIManager:nextTick(function()
        if genreBgLive() == st and not genre_pop then
            genre_bg = nil
            st.closed, st.background = false, false
            st.entry, st.dismiss, st.shown, st.widget = nil, nil, false, nil
            st.elapsed_shown_at, st.still_logged = nil, nil
            genrePopShow(st)
            if cfg.diagnostics then
                O.logger.info(O.TAG, "diag: genre popup: reopened from Offline Library (" .. tostring(st.v) .. ")")
            end
        elseif genre_pop ~= st and not st.cancelled and not st.finished
                and Genres.updating and Genres.updating.source == st.v
                and not (st.handle and Genres.updating.gen
                    and Genres.updating.gen ~= st.handle.gen) then
            -- show did not happen (another popup up): keep the card's
            -- Watch/Cancel alive instead of orphaning the rewrite
            genre_bg = st
            genreMenuRefresh()
            if cfg.diagnostics then
                O.logger.info(O.TAG, "diag: genre popup: reopen deferred, background card kept (" .. tostring(st.v) .. ")")
            end
        end
    end)
    return true
end
local function genreBgCancel()
    local st = genreBgLive()
    if not st then genreMenuRefresh() return false end
    genrePopCancel(st, true)
    return true
end

-- test 35 (m102b): one library's saved books go (details now, covers in a background helper,
-- its set-aside lists); the others stay saved. test 40: in the Removing window removeLibs
-- opened (pop); done(n, covers, bytes). Without a helper the covers go in slices (Board 100).
local function offlineDeleteLibrary(lib, name, done, pop)
    setDeleting(true, "library " .. tostring(lib))
    UIManager:scheduleIn(0.3, function()
        local okR, cnt, gone = pcall(Offline.removeLibrary, lib)
        -- test62: honour the return; false retries on its own and
        -- is logged, never silently left to resurrect
        if O.clearParkedListsFor then
            local okC, cleared = pcall(O.clearParkedListsFor, lib)
            if not (okC and cleared == true) and cfg.diagnostics then
                O.logger.info(O.TAG, "diag: delete: library", tostring(lib),
                    "set-aside lists not cleared yet; retry scheduled")
            end
        end
        pop.details_done = true
        pop.update()
        local set = {}
        for _i, id in ipairs(okR and type(gone) == "table" and gone or {}) do set[tostring(id)] = true end
        local function finish(res)
            setDeleting(false, "library " .. tostring(lib) .. " done")
            pcall(BoCovers.forget)
            Offline.sizeChanged()
            pcall(offlineForgetShown)
            if cfg.diagnostics then
                O.logger.info(O.TAG, string.format("diag: delete: library %s: %s details, covers %s files", tostring(lib),
                    tostring(okR and cnt or "?"), tostring(type(res) == "table" and res.files or "?")))
            end
            if done then pcall(done, okR and tonumber(cnt) or 0, type(res) == "table" and res.files or 0,
                type(res) == "table" and res.bytes or 0) end
        end
        if next(set) == nil then return finish(nil) end
        BoCovers.progress_path = pop.path
        local started = O.listHelper and O.listHelper("covers-lib", function() return BoCovers.removeIds(set) end, finish, 1800)
        if not started then
            if cfg.diagnostics then O.logger.info(O.TAG, "diag: delete: the helper couldn't start (low memory?): covers go in slices") end
            local okC = pcall(BoCovers.removeIds, set, function(res) BoCovers.progress_path = nil finish(res) end)
            if not okC then BoCovers.progress_path = nil finish(nil) end
            return
        end
        BoCovers.progress_path = nil
    end)
end

-- the start always asks (Background / Watch / Not Now). test 17 (TK: "i want the option to
-- watch no matter size of library, so its always a confirmation"; was over BIG only).
-- left: books still to save (nil: not known yet); nothing left: no question, just a note
-- test 39 (TK: "the menu behind needs to close on watch and download, library is still open"):
-- starting a save closes the Library window, Settings and KOReader's menu
local function closeEverything()
    if O.lib_window then
        local w = O.lib_window
        O.lib_window, O.lib_window_again = nil, nil
        pcall(function() UIManager:close(w) end)
    end
    if O.Settings and O.Settings.closeOnSleep then pcall(O.Settings.closeOnSleep) end
    local stack = UIManager._window_stack or {}
    for i = #stack, 1, -1 do
        local w = stack[i] and stack[i].widget
        local tm = type(w) == "table" and (type(w.closeMenu) == "function" and w.updateItems and w
            or (type(w[1]) == "table" and type(w[1].closeMenu) == "function" and w[1].updateItems and w[1]))
        if tm then pcall(tm.closeMenu, tm) end
    end
end
O.closeEverything = closeEverything

-- test 39 (TK, m107): while Wi-Fi is off, a Turn On Wi-Fi button beside the X. Tapped it says
-- Connecting…; once connected it's gone and the popup changes in place (then()). If it can't
-- connect in 45 s it says Turn On Wi-Fi again.
local function wifiButton(get_dlg, spec_fn, then_fn)
    if isWifiOn() then return nil end
    local state = { busy = false }
    local function redo()
        local d = get_dlg()
        if d and d.rebuild then pcall(d.rebuild, d, spec_fn()) end
    end
    state.button = function()
        return { text = state.busy and _("Connecting…") or _("Turn On Wi-Fi"), icon = "wifi", callback = function()
            if state.busy then return end
            state.busy = true
            redo()
            local done = false
            O.runWhenOnline(function()
                if done then return end
                done = true
                then_fn()
            end)
            UIManager:scheduleIn(45, function()
                if done then return end
                state.busy = false
                redo()
            end)
        end }
    end
    return state
end

local function askStart(left, title, go, replaces)
    if left == 0 then
        Genres.note(_("Offline Library: all books are saved"), true)
        return go(false)
    end
    local text
    if left then
        -- test 46 (Board 145: it said 69 min while Watch said 48): the speed it last saved at
        local per = tonumber(Genres.rate) or 0.3
        if per <= 0 or per > 5 then per = 0.3 end
        local mins = math.max(1, math.floor(left * per / 60 + 0.5))
        local mb = math.max(1, math.floor(left * 25 / 1024 + 0.5))
        text = T(_("Saves the cover and details (description, pages, genres) of %1 books, not the books themselves. About %2 MB and %3 min with Wi-Fi on. If Wi-Fi drops, it pauses and carries on when Wi-Fi is back."), left, mb, mins)
    else
        text = _("Saves the cover and details (description, pages, genres) of every book in your Library, not the books themselves. If Wi-Fi drops, it pauses and carries on when Wi-Fi is back.")
    end
    local dlg
    local function start(watch)
        UIManager:close(dlg)
        if watch ~= nil then closeEverything() end
        go(watch)
    end
    local wb
    local function spec()
        return {
            title = title,
            subtitle = _("Download Books Offline"),
            modal = true,
            replaces = replaces,
            head_button = wb and wb.button() or nil,
            sections = { { colour = "green", plain = true, items = {
                { kind = "text", text = text },
                { kind = "pills", list = {
                    { text = _("Save In Background"), fill = true, keep = true, colour = "green",
                        callback = function() start(false) end },
                    { text = _("Save And Watch"), keep = true, colour = "teal",
                        callback = function() start(true) end },
                    { text = _("Not Now"), keep = true, callback = function() start(nil) end },
                } },
                { kind = "text", size = 11, dim = true, text = WATCH_TIP },
            } } },
        }
    end
    -- Wi-Fi off: the button too; connected, the same popup without it
    wb = wifiButton(function() return dlg end, spec, function()
        wb = nil
        if dlg and dlg.rebuild then pcall(dlg.rebuild, dlg, spec()) end
    end)
    dlg = O.Sheet.show(spec())
end

-- books in the Library not saved yet, from the sizes the picker looked up (nil: unknown)
local function leftToSave(mode, list)
    local totals, by_lib = Genres.libraryTotals(), Offline.countByLibrary()
    local ids = {}
    if mode == "custom" then ids = list
    else for id in pairs(O.Libs.names()) do ids[#ids + 1] = id end end
    local left, known = 0, false
    for _i, lib in ipairs(ids) do
        local t = tonumber(totals[tostring(lib)])
        if t then left, known = left + math.max(0, t - (by_lib[lib] or 0)), true end
    end
    return known and left or nil
end

-- Offline Library on: always asks first (Background / Watch / Not Now)
local WAITING_KEY = "orbitshelf_offline_waiting"
-- test 36 (m103): apply(): what changes once you say yes (which libraries are kept); title
local function offlineOn(touchmenu, left, apply, title)
    local function refresh() if touchmenu then touchmenu:updateItems() end end
    local nbooks = Genres.libraryCount()
    if not left then
        if nbooks > 0 then left = Genres.missingCount(true) end -- else unknown yet: still asks
    end
    -- test 20 (TK: turned on with Wi-Fi off after Clean Up Cache, Watch showed 0 of 0): no
    -- book list and no Wi-Fi to get one: it turns on and starts by itself when Wi-Fi is back
    if nbooks == 0 and not isWifiOn() then
        local dlg, wb
        local go
        local function spec()
          return {
            title = _("Start Saving?"),
            subtitle = _("Download Books Offline"),
            modal = true,
            head_button = wb and wb.button() or nil,
            sections = { { colour = "green", plain = true, items = {
                { kind = "text", text = _("Your Library's book list comes with Wi-Fi, and Wi-Fi is off. Turn Wi-Fi on here to start now, or it starts by itself when Wi-Fi is back.") },
                { kind = "pills", list = {
                    { text = _("Save When Wi-Fi Is Back"), fill = true, keep = true, colour = "green", callback = function()
                        UIManager:close(dlg)
                        if apply then apply() end
                        cfg.offline_library = true
                        cfg.offline_optout = false
                        saveConfig()
                        O.kept:saveSetting(WAITING_KEY, true)
                        Genres.listen()
                        local bs = getBookshelf()
                        if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
                        refresh()
                    end },
                    { text = _("Not Now"), keep = true, callback = function() UIManager:close(dlg) refresh() end },
                } },
            } } },
          }
        end
        -- test 39 (m107b): connected from here: the same popup becomes the usual question
        wb = wifiButton(function() return dlg end, spec, function()
            wb = nil
            askStart(nil, title or _("Start Saving?"), go, dlg)
        end)
        go = function(watch)
            if watch == nil then return refresh() end
            if apply then apply() end
            Genres.forgetLeft()
            cfg.offline_library = true
                        cfg.offline_optout = false
            saveConfig()
            Genres.listen()
            offlineRun(watch)
            refresh()
        end
        dlg = O.Sheet.show(spec())
        return
    end
    askStart(left, title or _("Start Saving?"), function(watch)
        if watch == nil then return refresh() end -- Not Now: nothing changes
        if apply then apply() end
        Genres.forgetLeft()
        cfg.offline_library = true
                        cfg.offline_optout = false
        saveConfig()
        Genres.listen()
        offlineRun(watch)
        refresh()
    end)
end

-- test 20 (TK: "the setting saved doesnt change until i change menu and come back"): while
-- saving, an open settings window or Tools menu shows the new count. Called as batches land,
-- redrawn at most every 15 s (each redraw is a screen update), and once more when it stops.
local menu_drawn_at = 0
function O.offlineMenuChanged(now_too)
    local t = os.time()
    if not now_too and t - menu_drawn_at < 15 then return end
    menu_drawn_at = t
    if require("device").screen_saver_mode then return end
    -- Watch on top shows the count itself; what's under it is brought up to date when it stops
    if not now_too and O.Watch and O.Watch.isShown and O.Watch.isShown() then return end
    -- test 37: the Library window, if it's open
    if O.lib_window_again then pcall(O.lib_window_again) end
    local S = O.Settings
    if S and S.current and S.current_refresh then pcall(S.current_refresh) return end
    -- KOReader's menu (Tools › Offline Library): the touch menu on top, if it's showing
    local stack = UIManager._window_stack or {}
    local top = stack[#stack] and stack[#stack].widget
    local tm = type(top) == "table" and (type(top.updateItems) == "function" and top
        or (type(top[1]) == "table" and type(top[1].updateItems) == "function" and top[1]))
    if tm then pcall(tm.updateItems, tm) end
end

-- test 37 (TK, m105 / m106a, Dec 17: "remove offline library or library, and have only one.
-- Inside there shows all library and what you pick changes shelves and below has option to
-- download offline or remove and update"): one Library window. All Libraries, or Custom (a
-- tick on each library, any number; no Multi Library switch). A tap changes the shelves (a
-- moment later, so several ticks are one change). Saved libraries are tagged. Underneath, the
-- picked libraries' offline state: Download Offline / Update / Remove Offline.
-- cfg.offline_library: on while anything is kept; cfg.offline_skip: libraries in the Library
-- not kept offline (a library ticked but never downloaded, or removed), so the automatic check
-- for new books leaves them alone.
local function allIds()
    local names, ids = O.Libs.names(), {}
    for id in pairs(names) do ids[#ids + 1] = id end
    table.sort(ids, function(a, b) return tostring(names[a]):lower() < tostring(names[b]):lower() end)
    return ids
end
-- the libraries the shelves show now
local function pickedIds()
    local mode, list = O.libraryChoice()
    if mode == "custom" then return list or {} end
    if not mode then
        local tl = Genres.tweaksOn() and Genres.tweaksLib()
        if tl then return { tl } end
    end
    return allIds()
end
local function skipSet() return O.offlineSkip() or {} end
local function skipList(set)
    local out = {}
    for id in pairs(set) do out[#out + 1] = id end
    table.sort(out)
    cfg.offline_skip = #out > 0 and out or nil
end
local function isKept(lib, by_lib)
    return cfg.offline_library and (by_lib[lib] or 0) > 0 and not skipSet()[lib]
end
local function namesOf(ids)
    local out = {}
    for _i, id in ipairs(ids) do out[#out + 1] = libName(id) end
    return table.concat(out, " + ")
end

-- Download Offline / Update: the picked libraries are kept, then saving asks as before
local function downloadPicked(ids, refresh)
    local mode, list = O.libraryChoice()
    local function apply()
        local skip = skipSet()
        if not cfg.offline_library then
            -- nothing kept before: every library not picked stays out
            for _i, id in ipairs(allIds()) do skip[id] = true end
        end
        for _i, id in ipairs(ids) do skip[id] = nil end
        skipList(skip)
    end
    local left = leftToSave(mode or "all", list)
    offlineOn(nil, left, function() apply() if refresh then refresh() end end,
        T(_("Download %1 Offline?"), namesOf(ids)))
end

-- test 40 (TK, m110c / m110d, approved Dec 18): a save is done: Watch, the Library window,
-- Settings and menus close; this floating window says what was saved (downloading vs in all,
-- the steps done), with Done, Open Bookshelf and Library… (and Restart KOReader when memory is
-- high after the save). It goes through the dialog queue (above): no auto-close, no X,
-- Done / Library… dismiss; finished asleep, still open at sleep, or waiting behind the
-- delete-removed window, it is shown after the wake / its turn (Board 101).
local function finishSpec(info, dismiss)
    local items = {}
    local big = info.full and T(_("%1 books saved"), info.books or 0) or T(_("%1 books looked up"), info.total or 0)
    items[#items + 1] = { kind = "text", text = big, size = 22, bold = true }
    items[#items + 1] = { kind = "bar", frac = 1, colour = "green" }
    if info.full then
        local mb
        pcall(function() mb = Offline.sizeText() end)
        -- covers + details only (the shelf lists aren't counted here)
        if mb and tonumber(mb) and tonumber(mb) > 0 then items[#items + 1] = { kind = "text", text = T(_("%1 MB covers + details"), mb) } end
    end
    if info.took and info.took > 0 then
        if info.wall and info.wall - info.took >= 120 then
            items[#items + 1] = { kind = "text", text = T(_("%1 downloading · %2 in all"), Genres.duration(info.took), Genres.duration(info.wall)) }
            items[#items + 1] = { kind = "text", dim = true, text = T(_("(%1 asleep or paused)"), Genres.duration(info.wall - info.took)) }
        else
            items[#items + 1] = { kind = "text", text = T(_("%1 downloading"), Genres.duration(info.took)) }
        end
    end
    items[#items + 1] = { kind = "text", text = "✓ " .. _("Shelf lists, groups and indexes ready") }
    if info.asleep then
        items[#items + 1] = { kind = "text", dim = true, text = T(_("Finished at %1 while the Kobo was asleep."), (os.date("%I:%M %p", info.at):gsub("^0", ""))) }
    end
    -- (TK Dec 18: no restart prompts for memory; KOReader's memory is handed back on its own
    -- when Bookshelf closes and at sleep. After a save that left it high: one plain button)
    local pills = { { text = _("Done"), fill = true, keep = true, callback = function() dismiss() end } }
    if info.full then
        pills[#pills + 1] = { text = _("Open Bookshelf"), keep = true, callback = function()
            dismiss(function()
                UIManager:nextTick(function()
                    pcall(function() UIManager:broadcastEvent(require("ui/event"):new("SetBookshelf", true)) end)
                end)
            end)
        end }
    end
    if info.rss then
        pills[#pills + 1] = { text = _("Restart"), keep = true, callback = function() pcall(function() UIManager:restartKOReader() end) end }
    end
    pills[#pills + 1] = { text = _("Library…"), keep = true, callback = function()
        dismiss(function()
            if O.libraryPicker then UIManager:nextTick(function() pcall(O.libraryPicker, nil) end) end
        end)
    end }
    items[#items + 1] = { kind = "pills", list = pills }
    return { title = info.full and _("Offline Library Ready") or _("Genres Ready"), subtitle = libraryText(),
        float = true, modal = true, no_x = true,
        sections = { { colour = "green", plain = true, items = items } } }
end
function O.showFinish(info)
    dlgEnqueue({
        -- Watch, the Library window, Settings and menus close when it is actually
        -- shown (not while it waits asleep or behind the removed window); plain:
        -- it came up over the Library / Bookshelf the last dialog's button opened,
        -- so that window stays
        before_show = function(plain)
            if O.Watch and O.Watch.hide then pcall(O.Watch.hide, "menu close") end
            if not plain then pcall(closeEverything) end
        end,
        build = function(dismiss) return finishSpec(info, dismiss) end,
    })
end

-- Remove Offline: these libraries' saved books go, one after another, in one Removing window.
-- test 40 (TK's log Dec 18, 8:52 AM: removing Bulk Books, the last one saved, took the whole
-- delete: every library's shelf lists and covers went, so every shelf was empty offline):
-- only these libraries' saved books, covers and set-aside lists ever go; other libraries'
-- shelf lists and the usual covers stay. The last one gone: Offline Library off.
local function removeLibs(list, refresh, delete_all)
    -- test 51: removing (even with nothing saved yet, e.g. cancelled while the
    -- list was creating) clears the Watch/paused/waiting state for good
    if Genres.cancelSave then Genres.cancelSave() elseif Genres.running or Genres.paused then Genres.stop(false) end
    if #list == 0 then
        if delete_all then
            if O.purgeOfflineContent then pcall(O.purgeOfflineContent) end
            cfg.offline_library, cfg.offline_optout = false, true
            saveConfig()
        end
        if refresh then refresh() end
        return
    end
    local by_lib = Offline.countByLibrary()
    local skip = skipSet()
    for _i, lib in ipairs(list) do skip[lib] = true end
    skipList(skip)
    saveConfig()
    Genres.forgetLeft()
    local n = 0
    for _i, lib in ipairs(list) do n = n + (by_lib[lib] or 0) end
    local names = namesOf(list)
    local pop = busyPopup(T(_("Removing %1 Offline"), names), n, nil)
    local sum = { books = 0, covers = 0, bytes = 0 }
    local i = 0
    local swept = false
    local function nxt(cnt, covers, bytes)
        if i > 0 then
            sum.books = sum.books + (cnt or 0)
            sum.covers = sum.covers + (covers or 0)
            sum.bytes = sum.bytes + (bytes or 0)
        end
        i = i + 1
        if i <= #list then return offlineDeleteLibrary(list[i], libName(list[i]), nxt, pop) end
        if delete_all and not swept then
            swept = true
            local extra = {}
            for lib, c in pairs(Offline.countByLibrary()) do if c > 0 then extra[#extra + 1] = lib end end
            table.sort(extra)
            if #extra > 0 then
                for _i, lib in ipairs(extra) do list[#list + 1] = lib end
                return offlineDeleteLibrary(list[i], libName(list[i]), nxt, pop)
            end
        end
        if delete_all and Offline.count() > 0 then
            -- last-resort sweep: details zero, covers for every remaining id go too
            local ids = Offline.ids()
            local set = {}
            for _i, id in ipairs(ids) do set[tostring(id)] = true end
            pcall(Offline.delete)
            sum.books = sum.books + #ids
            local okC, res = pcall(BoCovers.removeIds, set)
            if okC and type(res) == "table" then sum.covers = sum.covers + (res.files or 0) sum.bytes = sum.bytes + (res.bytes or 0) end
        end
        if delete_all and O.purgeOfflineContent then
            local okP, rep = pcall(O.purgeOfflineContent)
            if okP and type(rep) == "table" then
                sum.bytes = sum.bytes + (rep.freed_bytes or rep.before_bytes or 0) -- test55: freed, not before (incomplete purge must not overclaim)
                -- test59 CRIT2: an incomplete purge is surfaced, never
                -- claimed as Removed
                if rep.ok == false then
                    sum.purge_incomplete = rep.after_files or -1
                    sum.purge_residual_mb = (rep.after_bytes or 0) / 1048576
                end
            else
                sum.purge_incomplete = -1
            end
        end
        -- all of them done
        pcall(function() if O.forgetOffList then O.forgetOffList() end end)
        -- test 41 (TK's zip Dec 18: ~55 MB left: the Books + Bulk Books list and two unused list
        -- folders): set-aside lists that include a removed library go, then unused folders
        pcall(function() if O.dropParkedWith then O.dropParkedWith(list) end end)
        UIManager:scheduleIn(4, function() pcall(O.pruneLists) end)
        local left = 0
        for lib, c in pairs(Offline.countByLibrary()) do if c > 0 and lib then left = left + c end end
        if left == 0 then
            cfg.offline_library = false
            cfg.offline_optout = true -- test 51: no auto-redownload; manual save clears
            cfg.offline_skip = nil
            if O.kept:readSetting("orbitshelf_offline_waiting") then O.kept:delSetting("orbitshelf_offline_waiting") end
            pcall(Genres.activeReset)
            pcall(Genres.dropListPart)
            Genres.map_busy, Genres.listing = nil, nil
            saveConfig()
        end
        if Genres.cancelSave then Genres.cancelSave() end
        Genres.forgetLeft()
        local bs = getBookshelf()
        if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
        if cfg.diagnostics then
            O.logger.info(O.TAG, string.format("diag: delete: %s done: %d books, %d covers, %.1f MB; %d saved books left",
                names, sum.books, sum.covers, sum.bytes / 1048576, left))
        end
        if sum.purge_incomplete then
            pop.finish({ title = T(_("%1 Removal Incomplete"), names), books = sum.books, covers = sum.covers, bytes = sum.bytes,
                note = T(_("Some saved files could not be removed (%1 left). Try Remove again, or restart KOReader and remove again."),
                    sum.purge_incomplete >= 0 and tostring(sum.purge_incomplete) or "?") })
        else
            pop.finish({ title = T(_("%1 Removed"), names), books = sum.books, covers = sum.covers, bytes = sum.bytes,
                note = left > 0 and _("Your other saved libraries stay saved.") or nil })
        end
        -- test 51: count/size caches invalidated now; the menu row refreshes at once and
        -- again when the cover recount lands (it sat on the pre-delete 39 books / MB)
        if Offline.sizeChanged then pcall(Offline.sizeChanged, true, refresh) end
        if refresh then pcall(refresh) end
    end
    nxt()
end
-- 2.2.18: Save And Watch's Cancel › Remove It; test 40: every saved library, the same way
local function offlineDelete(_turn_off, done)
    local ids = {}
    for lib, c in pairs(Offline.countByLibrary()) do if c > 0 then ids[#ids + 1] = lib end end
    table.sort(ids)
    removeLibs(ids, done, true)
end
O.offlineDelete = offlineDelete

local function askRemove(ids, refresh)
    local by_lib = Offline.countByLibrary()
    local saved = {}
    for _i, id in ipairs(ids) do if (by_lib[id] or 0) > 0 then saved[#saved + 1] = id end end
    if #saved == 0 then return end
    local dlg
    local function confirm(list, total)
        dlg = O.Sheet.show({
            title = T(_("Remove %1 Offline?"), namesOf(list)),
            modal = true,
            replaces = dlg,
            sections = { { colour = "red", plain = true, items = {
                { kind = "text", text = T(_("Remove the saved covers and details of %1 (%2 books)?"), namesOf(list), total) },
                { kind = "pills", list = {
                    { text = _("Remove"), fill = true, keep = true, colour = "red", callback = function()
                        UIManager:close(dlg)
                        removeLibs(list, refresh)
                    end },
                } },
                { kind = "text", size = 11, dim = true, text = _("The shelves keep showing it with Wi-Fi on. Books downloaded to this Kobo and BookOrbit aren't touched.") },
            } } },
        })
    end
    if #saved == 1 then return confirm(saved, by_lib[saved[1]] or 0) end
    -- several saved among the picked: which
    local rows, all_n = {}, 0
    for _i, id in ipairs(saved) do
        all_n = all_n + (by_lib[id] or 0)
        rows[#rows + 1] = { text = libName(id), arrow = false, keep = true, note = T(_("%1 saved"), by_lib[id] or 0),
            callback = function() confirm({ id }, by_lib[id] or 0) end }
    end
    rows[#rows + 1] = { text = _("All of these"), bold = true, arrow = false, keep = true, note = T(_("%1 saved"), all_n),
        callback = function() confirm(saved, all_n) end }
    dlg = O.Sheet.show({ title = _("Remove Offline"), modal = true,
        sections = { { colour = "red", plain = true, items = {
            { kind = "text", bold = true, text = _("Which library?") },
            { kind = "list", list = rows },
        } } } })
end

local libraryPicker
libraryPicker = function(touchmenu, state, prev)
    if not state then
        local mode, list = O.libraryChoice()
        if not mode then
            local tl = Genres.tweaksOn() and Genres.tweaksLib()
            mode, list = tl and "custom" or "all", tl and { tl } or {}
        end
        list = list or {}
        -- All Libraries: Custom shows the last ticks again
        if mode == "all" and type(cfg.library_ids) == "table" then
            list = {}
            for _i, v in ipairs(cfg.library_ids) do list[#list + 1] = v end
        end
        -- test 39 (TK: "I want the multi toggle back and choose back how it was")
        state = { mode = mode, list = list, multi = #list > 1 }
    end
    local names = O.Libs.names()
    local totals = Genres.libraryTotals()
    local by_lib = Offline.countByLibrary()
    local on = {}
    for _i, v in ipairs(state.list) do on[v] = true end
    local ids = allIds()
    local dlg
    local function again()
        if O.lib_window ~= dlg then return end
        state.redrawing = true
        pcall(libraryPicker, touchmenu, state, dlg)
        state.redrawing = false
    end
    -- the shelves follow a moment after the last tap (one change for several ticks)
    local function apply()
        local mode, list = O.libraryChoice()
        local before = tostring(mode) .. ":" .. table.concat(list or {}, ",")
        local now_list = {}
        for _i, v in ipairs(state.list) do now_list[#now_list + 1] = v end
        table.sort(now_list)
        if before == state.mode .. ":" .. (state.mode == "custom" and table.concat(now_list, ",") or "") then return end
        cfg.library_mode = state.mode
        if state.mode == "custom" then cfg.library_ids = now_list end
        -- a library newly on the shelves isn't kept offline until Download Offline
        if cfg.offline_library then
            local skip, changed = skipSet(), false
            local shown = state.mode == "custom" and now_list or ids
            for _i, id in ipairs(shown) do
                if (by_lib[id] or 0) == 0 and not skip[id] then skip[id], changed = true, true end
            end
            if changed then skipList(skip) end
        end
        saveConfig()
        if Genres.running then Genres.stop(true) end
        Genres.forgetLeft()
        if O.checkListsFilter then O.checkListsFilter() end
        local bs = getBookshelf()
        if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
        if touchmenu then touchmenu:updateItems() end
    end
    local function changed()
        UIManager:unschedule(apply)
        UIManager:scheduleIn(1.5, apply)
        again()
    end
    -- test 39 (m105b/c): All Libraries / Choose, and the Multi Library switch. Off: one library
    -- (round buttons); on: ticks for several. Turning it off keeps the first one ticked.
    local top = { kind = "pills", list = {
        { text = _("All Libraries"), fill = state.mode == "all", keep = true,
            callback = function() state.mode = "all" changed() end },
        -- test 46 (TK, Dec 19: wording pass): Choose -> Library
        { text = _("Library"), fill = state.mode == "custom", keep = true, callback = function()
            state.mode = "custom"
            if #state.list == 0 and ids[1] then state.list = { ids[1] } end
            if not state.multi and #state.list > 1 then state.list = { state.list[1] } end
            changed()
        end },
    } }
    if state.mode == "custom" then
        top.switch = { text = _("Multi Library"), on = state.multi, keep = true, callback = function()
            state.multi = not state.multi
            if not state.multi and #state.list > 1 then state.list = { state.list[1] } end
            changed()
        end }
    end
    local items = { top }
    local rows = {}
    for _i, id in ipairs(ids) do
        local total = tonumber(totals[tostring(id)])
        local ticked = state.mode == "all" or on[id]
        local note = total and T(_("%1 books"), total) or nil
        if (by_lib[id] or 0) > 0 then note = (note and (note .. " · ") or "") .. _("Saved") end
        rows[#rows + 1] = {
            text = (state.mode == "custom" and (state.multi and (on[id] and "✓  " or "□  ")
                or (on[id] and "●  " or "○  ")) or "") .. tostring(names[id]),
            bold = ticked, arrow = false, keep = true, note = note, nodot = state.mode == "custom",
            callback = function()
                if state.mode == "all" or not state.multi then
                    -- a library tapped under All Libraries, or Choose with Multi off: just it
                    if state.mode == "custom" and on[id] and #state.list == 1 then return end
                    state.mode, state.list = "custom", { id }
                else
                    local list = {}
                    for _j, v in ipairs(state.list) do if v ~= id then list[#list + 1] = v end end
                    if not on[id] then list[#list + 1] = id end
                    if #list == 0 then return end -- at least one stays ticked
                    state.list = list
                end
                changed()
            end,
        }
    end
    if #rows == 0 then
        rows[1] = { text = isWifiOn() and _("Looking up your libraries…") or _("Turn on Wi-Fi to see your libraries"),
            arrow = false, enabled = false }
    end
    items[#items + 1] = { kind = "list", list = rows }
    -- test 46 (Board 145): what All Libraries does that ticking them all doesn't
    items[#items + 1] = { kind = "text", size = 11, dim = true, text = _("All Libraries also picks up libraries you add later.") }

    -- the offline box: about the picked libraries (as ticked here, even before they apply)
    local picked = state.mode == "custom" and state.list or ids
    local offline_items
    if #picked > 0 then
        local saved_n, total_n, known, unsaved = 0, 0, true, {}
        for _i, id in ipairs(picked) do
            saved_n = saved_n + (by_lib[id] or 0)
            local t = tonumber(totals[tostring(id)])
            if t then total_n = total_n + t else known = false end
            if not isKept(id, by_lib) then unsaved[#unsaved + 1] = id end
        end
        local box = { { kind = "text", bold = true, size = 11, text = T(_("Offline · %1"), namesOf(picked)) } }
        local saving = Genres.running and Genres.full
        if saving then
            local d, t = Genres.counts()
            box[#box + 1] = { kind = "text", text = T(_("Saving %1 of %2"), d, t) }
            if (tonumber(t) or 0) > 0 then box[#box + 1] = { kind = "bar", frac = math.min(1, (tonumber(d) or 0) / t) } end
            box[#box + 1] = { kind = "pills", list = {
                -- test 43 (Board 119, TK Dec 19: the Library stayed open behind Watch): the Library
                -- window and everything behind it close first, as starting a save does
                { text = _("Watch"), fill = true, keep = true, callback = function()
                    pcall(closeEverything)
                    UIManager:nextTick(function() if O.Watch then O.Watch.show() end end)
                end },
                { text = _("Pause"), keep = true, callback = function() Genres.stop(true) again() end },
            } }
        else
            local line
            if saved_n == 0 then
                line = _("Not saved on this Kobo")
            elseif #unsaved == 0 then
                line = known and T(_("Saved: %1 of %2 books"), saved_n, total_n) or T(_("Saved: %1 books"), saved_n)
                if known and total_n > saved_n then line = line .. " · " .. T(_("%1 new"), total_n - saved_n) end
            else
                line = (known and T(_("Saved: %1 of %2"), saved_n, total_n) or T(_("Saved: %1 books"), saved_n))
                    .. " · " .. T(_("%1 not saved yet"), namesOf(unsaved))
            end
            if O.offline_deleting then line = _("Removing… this window updates when it's done") end
            box[#box + 1] = { kind = "text", text = line }
            box[#box + 1] = { kind = "pills", list = {
                { text = #unsaved > 0 and _("Download Offline") or _("Update"), fill = true, keep = true, colour = "green",
                    enabled = not O.offline_deleting,
                    callback = function() apply() downloadPicked(picked, again) end },
                { text = #picked > 1 and _("Remove Offline…") or _("Remove Offline"), keep = true, colour = "red",
                    enabled = saved_n > 0 and not O.offline_deleting,
                    callback = function() apply() askRemove(picked, again) end },
            } }
            if not isWifiOn() and #unsaved > 0 then
                box[#box + 1] = { kind = "text", size = 11, dim = true,
                    text = T(_("%1 isn't saved: its shelves fill when Wi-Fi is on."), namesOf(unsaved)) }
            end
        end
        offline_items = box
    end
    -- test 46 (TK, Dec 19): only when BookOrbit Tweaks' Library Filter is actually set
    if Genres.tweaksLib() then
        items[#items + 1] = { kind = "text", size = 11, dim = true,
            text = _("BookOrbit Tweaks' Library Filter doesn't apply to OrbitShelf's shelves while this is set. BookOrbit still uses it.") }
    end
    dlg = O.Sheet.show({ title = _("Library"), subtitle = _("What the shelves show, and what's saved offline"),
        modal = true, replaces = prev,
        on_close = function()
            if state.redrawing then return end -- drawn again in place, still open
            if O.lib_window == dlg then O.lib_window, O.lib_window_again = nil, nil end
            -- a change still waiting applies now
            UIManager:unschedule(apply)
            apply()
            -- test 41: several libraries with no list yet: built now, over the closed window
            local mode_n, list_n = O.libraryChoice()
            -- test 43: one library too (made from a saved list when it has none of its own)
            -- test60: All Libraries too; buildCombination itself returns
            -- at once when a covering saved list is already loaded, and
            -- a wrong-scope big list no longer blocks the build
            if mode_n == "custom" and type(list_n) == "table" and #list_n >= 1 and O.buildCombination then
                UIManager:scheduleIn(0.3, function() pcall(O.buildCombination, list_n) end)
            elseif mode_n == "all" and O.buildCombination then
                UIManager:scheduleIn(0.3, function() pcall(O.buildCombination, "all") end)
            end
        end,
        sections = { { colour = "green", plain = true, items = items },
            offline_items and { colour = "teal", items = offline_items } or nil } })
    O.lib_window, O.lib_window_again = dlg, again
    if not state.fetched and isWifiOn() then
        state.fetched = true
        Genres.fetchLibraryTotals(function(ok)
            if ok then again() end
        end)
    end
end
O.libraryPicker = libraryPicker
O.libraryText = libraryText

-- test 37 (m105a): Settings › Library: the Library row (it opens the one window), Check For
-- New Books, then the genres (added where the groups are made)
local function libraryRowText()
    local base = libraryText()
    if Genres.running and Genres.full then
        return T(_("Library: %1 · Saving %2 of %3"), base, Genres.counts())
    end
    if O.offline_deleting then return T(_("Library: %1 · removing…"), base) end
    -- test66: a genre rewrite in the background is still building
    if Genres.updating then return T(_("Library: %1 · Updating Genres"), base) end
    local by_lib, any, all = Offline.countByLibrary(), false, true
    for _i, id in ipairs(pickedIds()) do
        if isKept(id, by_lib) then any = true else all = false end
    end
    if any and all then return T(_("Library: %1 · saved"), base) end
    if any then return T(_("Library: %1 · partly saved"), base) end
    return T(_("Library: %1"), base)
end
local function offlineMenu()
    return { text = _("Library"), sub_item_table = {
        {
            text_func = libraryRowText,
            help_text = _("What the shelves show (All Libraries, or Choose: one library, or several with Multi Library), and what's saved offline: Download Offline, Update and Remove Offline for the libraries picked. Saved libraries work with Wi-Fi off."),
            enabled_func = function() return O.boActive() end,
            keep_menu_open = true,
            callback = function(touchmenu) libraryPicker(touchmenu) end,
        },
        {
            text_func = function()
                local nm = { wifi = _("On Wi-Fi Connect"), refresh = _("On Refresh / Sync"),
                    both = _("Both"), manual = _("Off (Update only)") }
                return T(_("Check For New Books: %1"), nm[cfg.offline_update] or nm.wifi)
            end,
            help_text = _("When the libraries saved offline look for new or changed books by themselves. On Wi-Fi Connect: when KOReader starts and every time Wi-Fi connects (the default). On Refresh / Sync: when you tap the hero's Sync button or swipe down to refresh a BookOrbit shelf. Both. Off: never by itself; new books come in when you tap Update in Library. A run that was cut short by Wi-Fi going off always finishes when it's back."),
            sub_item_table = (function()
                local out = {}
                for _i, opt in ipairs({ { "wifi", _("On Wi-Fi Connect") }, { "refresh", _("On Refresh / Sync") },
                        { "both", _("Both") }, { "manual", _("Off (Update only)") } }) do
                    out[#out + 1] = {
                        text = opt[2],
                        radio = true,
                        checked_func = function() return (cfg.offline_update or "wifi") == opt[1] end,
                        keep_menu_open = true,
                        callback = function()
                            cfg.offline_update = opt[1]
                            saveConfig()
                        end,
                    }
                end
                return out
            end)(),
        },
        {
            text = _("Offline Library In BookOrbit"),
            help_text = _("With Wi-Fi off, BookOrbit opens on its saved Home without turning Wi-Fi on. With Wi-Fi off, or the server not answering, its book lists open from the libraries saved offline, and with Wi-Fi off so do Authors, Series and Search. Books on this device open; the rest need a connection to download. Off by default."),
            enabled_func = function() return O.boActive() and cfg.offline_library end,
            checked_func = function() return cfg.bookorbit_offline == true end,
            keep_menu_open = true,
            callback = function()
                cfg.bookorbit_offline = not cfg.bookorbit_offline
                saveConfig()
                if cfg.bookorbit_offline and not (O.hookBoCatalog and O.hookBoCatalog()) then
                    cfg.bookorbit_offline = false
                    saveConfig()
                    UIManager:show(require("ui/widget/infomessage"):new{
                        text = _("This BookOrbit version isn't supported yet."),
                    })
                end
            end,
        },
    } }
end

-- 1.3.8: one radio row of a choice menu
local function radio(label, is_on, set)
    return {
        text = label,
        radio = true,
        keep_menu_open = true,
        checked_func = is_on,
        callback = function()
            set()
            saveConfig()
        end,
    }
end

-- 1.3.8: Flash as one choice, worked out from the eight 1.x switches (kept as they
-- are). A mix that isn't one of the four shows as Custom and keeps working exactly as
-- before until another choice is picked.
local FLASH_POPUPS = { "flash_description", "flash_hold_menu", "flash_download_menu", "flash_book_menu", "flash_shelf_editor" }
local function flashLevel()
    local n = 0
    for _i, k in ipairs(FLASH_POPUPS) do if cfg[k] then n = n + 1 end end
    local popups = n == #FLASH_POPUPS and "all" or (n == 0 and "none" or "some")
    if popups == "some" then return "custom" end
    local shelf, hero = cfg.flash_shelf and true or false, cfg.flash_hero and true or false
    if popups == "none" and not shelf and not hero then return "off" end
    if popups == "all" and not shelf and not hero then return "popups" end
    if popups == "all" and shelf and not hero then return "popups_shelf" end
    if popups == "all" and shelf and hero then return "all" end
    return "custom"
end
local FLASH_NAMES = { off = _("Off"), popups = _("Popups"), popups_shelf = _("Popups + Shelf Pages"),
    all = _("Everything"), custom = _("Custom (kept from 1.x)") }
local function nextSeriesMenu()
    local function mode()
        if not cfg.next_in_series then return "off" end
        return cfg.next_series_mode == "queue" and "queue" or "ask"
    end
    local names = { off = _("Off"), ask = _("Ask"), queue = _("Add To Queue") }
    return {
        text_func = function() return T(_("Next Book In Series: %1"), names[mode()]) end,
        help_text = _("Finishing a BookOrbit book when the next one in its series isn't on the device. Ask: back on the home screen, you're asked whether to download it (nothing pops up inside the book). Add To Queue: no question, it goes into the Queue and downloads with Wi-Fi on (now, or at the next connect). Off by default."),
        sub_item_table_func = function()
            return {
                radio(names.off, function() return mode() == "off" end, function() cfg.next_in_series = false end),
                radio(names.ask, function() return mode() == "ask" end, function()
                    cfg.next_in_series = true
                    cfg.next_series_mode = "ask"
                end),
                radio(names.queue, function() return mode() == "queue" end, function()
                    cfg.next_in_series = true
                    cfg.next_series_mode = "queue"
                end),
            }
        end,
    }
end

local function closeXMenu()
    local function side()
        if not cfg.close_only_menu then return "off" end
        return cfg.close_menu_side or "bottom"
    end
    local names = { off = _("Off"), left = _("Left"), right = _("Right"), bottom = _("Bookshelf's Side") }
    local function set(v)
        if v == "off" then
            cfg.close_only_menu = false
        else
            cfg.close_only_menu = true
            cfg.close_menu_side = v
        end
        saveConfig()
        hookCloseOnlyMenu()
        rebuildShelf()
    end
    return {
        text_func = function() return T(_("Close X: %1"), names[side()]) end,
        help_text = _("The footer's hamburger becomes a close X: one tap closes Bookshelf, no menu first. Left or Right: that bottom corner. Bookshelf's Side: where Bookshelf's own Start menu sits. Off: Bookshelf's hamburger as usual."),
        sub_item_table_func = function()
            local out = {}
            for _i, v in ipairs({ "off", "left", "right", "bottom" }) do
                out[#out + 1] = {
                    text = names[v],
                    radio = true,
                    keep_menu_open = true,
                    checked_func = function() return side() == v end,
                    callback = function() set(v) end,
                }
            end
            return out
        end,
    }
end

local function homeMenu()
    local function tabName(id)
        local ok, TabModel = pcall(require, "lib/bookshelf_tab_model")
        local tab = ok and id and TabModel.getById(id)
        return tab and tostring(tab.label or tab.id) or nil
    end
    local function set(on, target)
        cfg.home_button = on
        if on then cfg.home_target = target end
        saveConfig()
        pcall(O.hookHomeButton)
        rebuildShelf()
    end
    return {
        text_func = function()
            if not cfg.home_button then return _("Home Button: Off") end
            return T(_("Home Button: %1"), cfg.home_target and (tabName(cfg.home_target) or _("This Shelf")) or _("This Shelf"))
        end,
        help_text = _("A house in the footer corner opposite the close X / hamburger. This Shelf: one tap back to page 1 of the shelf you're on (inside a folder it comes back out first). Or pick a shelf: always page 1 of that one. Off by default."),
        sub_item_table_func = function()
            local t = {
                {
                    text = _("Off"), radio = true, keep_menu_open = true,
                    checked_func = function() return not cfg.home_button end,
                    callback = function() set(false) end,
                },
                {
                    text = _("This Shelf"), radio = true, keep_menu_open = true,
                    checked_func = function() return cfg.home_button and not cfg.home_target end,
                    callback = function() set(true, false) end,
                    separator = true,
                },
            }
            local ok, TabModel = pcall(require, "lib/bookshelf_tab_model")
            local tabs = ok and type(TabModel.getActive) == "function" and TabModel.getActive() or {}
            for _i, tab in ipairs(tabs) do
                local id = tab.id
                t[#t + 1] = {
                    text = tostring(tab.label or id), radio = true, keep_menu_open = true,
                    checked_func = function() return cfg.home_button and cfg.home_target == id end,
                    callback = function() set(true, id) end,
                }
            end
            if #tabs == 0 then
                t[#t + 1] = { text = _("Open Bookshelf once to list its shelves"), enabled_func = function() return false end }
            end
            return t
        end,
    }
end

-- 1.3.8: Download / Remove buttons and the Sync icon as one switch. Each 1.x switch is
-- kept as it was; it shows on when either was on, and turning it on or off sets both.
local function group(label, items, help)
    return { text = label, help_text = help, sub_item_table = items }
end

-- 2.0.0: Help, at the bottom of Tools › OrbitShelf. One topic per window (TextViewer).
local HELP = {
    { _("Getting Started"), _([[OrbitShelf puts your BookOrbit library inside Bookshelf.

1. Sign in to BookOrbit (BookOrbit's own menu).
2. Tools › OrbitShelf › BookOrbit › Offline Integration › Bookshelf (turn it on).
3. In Bookshelf's shelf editor, pick BookOrbit shelves: Recently Added, Authors, Series, Genres, Queue, Up Next and more.

Tap a book on the device to open it. Tap one that isn't to see it in the hero (Download / Status / BookOrbit). Hold a book for its Book Page or the quick menu (Books & Downloads › Tap And Hold).]]) },
    { _("Shelves"), _([[BookOrbit shelves come from your library list, saved on the device, so they open quickly and work offline.

• Up Next: for every series you've started, the next book after the furthest one you've read or are reading. A series with a missing or doubled number is skipped.
• Queue: books waiting to download. A reading status waiting for Wi-Fi shows on the book; Don't Send in its Reading Status drops it.
• Return To: which shelf Bookshelf opens on after you close a book.
• Search BookOrbit: search your BookOrbit library from Bookshelf's search.]]) },
    { _("Book Page"), _([[Hold a book (or pick Book Page from a book's menu) for its page. A book on this device: hold it for Bookshelf's book menu, then Book Page.

• Top: Bulk Download, Bulk Remove, Help; where the book is and free space; X closes it.
• Beside the cover: Download / Open, Reading Status / Collection, BookOrbit / Remove. A tall book has them under the cover.
• The status line: Reading, progress, and when it was last read (this device's history or BookOrbit's). A book finished on this device shows when.
• Tap the title for all of it, tap the description to read it all.
• The bottom: the series, more by the author, or similar books. Similar books are one tap away (Similar ›, or swipe left past the series / More by); ‹ Series or a swipe right goes back. Covers show their status (Read, On Hold 30%…) and On device / Queued.
• BookOrbit opens over the page; closing it comes back here. Sleep closes the page.]]) },
    { _("Downloads And The Queue"), _([[With Wi-Fi off, Download becomes Queue and Reading Status changes are saved to send later. A clock mark shows queued books.

The queue runs once, 15 seconds after Wi-Fi connects (or Download Queue Now): statuses first, then the books one at a time. A book that doesn't fit (50 MB kept free) stays queued with a note. Sleep pauses it.

Bulk Download / Bulk Remove: tick books on the shelf. Bulk Remove › Select › Finished Books ticks only the finished ones.

Remove Finished Books: removes the finished BookOrbit books you haven't opened here for a while (Not Opened For). It always asks first. Books stay in BookOrbit.]]) },
    { _("Offline Library"), _([[Saves each book's cover and details (description, pages, genres) so the shelves, the Book Page and Genres work without Wi-Fi. The books themselves aren't downloaded.

Settings › Offline Library › Library is one window: pick what the shelves show (All Libraries, or Custom: tick any libraries), and underneath, Download Offline, Update or Remove Offline for the libraries picked. Saved libraries are tagged Saved, and switching to one with Wi-Fi off shows its saved books. Removing shows "please wait" until it's done.

Check For New Books: when the saved libraries look for new books by themselves: on Wi-Fi connect, on Sync / a swipe-down refresh, both, or Off (Update only).

Build / Rebuild Genres runs in the background and carries on after sleep.]]) },
    { _("Look, Footer And Flashing"), _([[• Hero Buttons and their size: the hero's Download / Status / BookOrbit and the round icons.
• Cover Marks: the Not On Device mark and the Queue clock; Mark Style picks how they look.
• Colour: on, the buttons, the popups' sections, the Book Page's boxes and Settings are in colour; off (the default), everything is plain. Charts and rings keep their colours.
• Colour Theme: the colours used (Vibrant, Pastel, Ocean, …, or your own).
• Popup Style: the popups' edge: Standard, Rainbow or Solid (one colour you pick).
• Book Sheet Cover: a book's popup with its cover small beside the title, or across the top, fading down.
• Screen Flashes: how each kind of screen refreshes to clear ghosting (Book Page, its changes, Hero, Popups, Shelf Pages, Stats Page, its changes): No Flash, Quick Flash or Full Flash.
• Settings from anywhere: More ▾ › Settings on the Book Page opens the same Settings window. Groups on the left, their settings on the right; hold one for what it does.
• A switch with a › has settings: tap its box to turn it on or off, tap its words for its settings.
• Footer: the critter and what it says, the Close X, and the Home button.]]) },
    { _("Something's Wrong"), _([[• Shelves empty: check BookOrbit's sign-in and Wi-Fi, then Sync. Saved lists still show offline.
• A book missing: Sync, or Offline Library › Library › Update.
• Slow or odd: Advanced › Diagnostics writes what OrbitShelf does to crash.log for 1 hour after each start (off by itself after 3 days; the Debugging Menu patch can change both). Send crash.log.
• Clean Up Cache frees cover space; covers come back when shown. It also clears the saved Reading Stats numbers, even with Offline Library on; they are worked out again when needed. With Offline Library on, its saved books and lists are not touched.]]) },
    -- "What's New": newest version first; older versions stay below
    { _("What's New"), _([[2.2
• Reading Stats: Book | Stats | All Time at the top of the Book Page. Stats: one book's time, days, pace, calendar, chapters, moments, rewards (ReadMastery), X-Ray (or KOAssistant's) and Glimpse's pictures, spoiler-free. All Time: all your reading, with Your Year (its ring and its shelf: tap a spine for that book). From this Kobo or from BookOrbit; what's seen once works offline, and BookOrbit Account › Save All Stats For Offline saves it all at once.
• Settings is a window: groups on the left, settings on the right, open until ✕.
• Look: Colour (off: everything plain), Colour Theme, Popup Style (Standard, Rainbow or Solid) and Screen Flashes for each kind of screen.
• More ▾ on the Book Page: sync, link, highlights, bookmarks, X-Ray and Manage Downloads in one popup.
• Downloads › Book Type for read-along books (text only, with narration, both, or as BookOrbit).

2.0
• The Book Page: everything about a book on one page.
• The Queue: downloads and reading statuses wait for Wi-Fi.
• Up Next shelf, Similar books, status on covers, finished dates.
• Remove Finished Books, and a Finished filter in Bulk Remove.
• Settings regrouped (Shelves, Books, Downloads, Look, Offline, Footer, Advanced); Add To Collection, Reading Status and Bulk Download / Remove are always there.
• This Help.

Nothing you set was changed by the update.]]) },
}

-- 2.0.0: a topic opens in a window sized to its text (up to 80% of the screen; a
-- longer one scrolls), not full screen
local function showHelp(title, text)
    local Screen = require("device").screen
    local TextViewer = require("ui/widget/textviewer")
    local width = math.floor(Screen:getWidth() * 0.88)
    local max_h = math.floor(Screen:getHeight() * 0.8)
    local viewer = TextViewer:new{ title = title, text = text, width = width, height = max_h }
    local ok, want = pcall(function()
        local TextBoxWidget = require("ui/widget/textboxwidget")
        local box = viewer.box_widget
        local pad = 2 * viewer.text_padding + 2 * viewer.text_margin
        local measure = TextBoxWidget:new{
            text = text, face = box.face, width = box.width, justified = box.justified,
        }
        local text_h = measure:getSize().h
        measure:free()
        return viewer.titlebar:getHeight() + viewer.button_table:getSize().h + pad + text_h
            + Screen:scaleBySize(4)
    end)
    if ok and type(want) == "number" and want < max_h then
        viewer:free()
        viewer = TextViewer:new{ title = title, text = text, width = width, height = want }
    end
    UIManager:show(viewer)
end

local function helpMenu()
    local sub = {}
    for _i, topic in ipairs(HELP) do
        sub[#sub + 1] = {
            text = topic[1],
            keep_menu_open = true,
            callback = function()
                showHelp(topic[1], topic[2])
            end,
        }
    end
    -- 2.2.7 (TK): Quick Setup became Settings › Advanced › Get Setup
    return { text = _("Help"), help_text = _("How OrbitShelf works, one topic at a time."), sub_item_table = sub }
end

-- ---- 2.1.18 (TK): the menu regrouped -------------------------------------------------
-- Groups A to Z (Help last). In each: the switches first, A to Z, then the rest A to Z.
-- A switch with settings of its own is one row: tap its box to turn it on or off, tap
-- its words for its settings (when it's off, the words turn it on). The API key is
-- its own group, BookOrbit Account. Look › Screen Flashes replaces Flash.

-- a switch that has its own settings. get(): on?; set(on, touchmenu); sub(): its rows
local function switchWith(label, help, get, set, sub, enabled_func)
    return {
        text = label,
        help_text = help and (help .. "\n\n" .. _("Tap the box to turn it on or off; tap the words for its settings.")) or nil,
        checked_func = get,
        enabled_func = enabled_func,
        keep_menu_open = true,
        checkmark_callback = function() set(not get()) end,
        -- reached only when it's off (no rows then): the words turn it on
        callback = function(touchmenu) set(not get(), touchmenu) end,
        sub_item_table_func = function()
            if not get() then return nil end
            return sub()
        end,
    }
end

-- a group: switches first, then a line, then the rest (each list already A to Z)
local function sorted(switches, rest)
    local out = {}
    for _i, it in ipairs(switches or {}) do out[#out + 1] = it end
    if #out > 0 and rest and #rest > 0 then out[#out].separator = true end
    for _i, it in ipairs(rest or {}) do out[#out + 1] = it end
    return out
end

-- Look › Screen Flashes: one choice per kind of screen
local FLASH_WORDS = { ui = _("No Flash"), flashui = _("Quick Flash"), full = _("Full Flash") }
local function flashChoice(kind, label, help)
    return {
        text_func = function() return T(_("%1: %2"), label, FLASH_WORDS[O.flash and O.flash(kind) or "ui"]) end,
        help_text = help,
        sub_item_table_func = function()
            local out = {}
            for _i, m in ipairs({ "ui", "flashui", "full" }) do
                out[#out + 1] = radio(FLASH_WORDS[m], function() return (O.flash and O.flash(kind) or "ui") == m end, function()
                    cfg["flash_" .. kind] = m
                    -- the popups from before the sheets (Book Description, the hold and download
                    -- menus, Bookshelf's book menu and shelf editor) follow Popups too
                    if kind == "popup" then
                        for _j, k in ipairs(FLASH_POPUPS) do cfg[k] = m ~= "ui" end
                        pcall(O.hookPopupFlash)
                    end
                end)
            end
            return out
        end,
    }
end

local function screenFlashesMenu()
    local hero_names = { [0] = _("No Flash"), [1] = _("Every Change"), [4] = _("Every 4th Change"), [6] = _("Every 6th Change") }
    local function heroNow() return cfg.flash_hero and math.max(1, tonumber(cfg.flash_hero_every) or 1) or 0 end
    return {
        text = _("Screen Flashes"),
        help_text = _("How each kind of screen refreshes, to clear e-ink ghosting: No Flash, Quick Flash (a quick blink, the popup only) or Full Flash (the whole screen). Changes: another book or Series ↔ Similar on the Book Page, a tile, card, month or the Device | BookOrbit switch on the stats page."),
        sub_item_table_func = function()
            return {
                flashChoice("bookpage", _("Book Page"), _("The Book Page opening and closing. Full Flash by default.")),
                flashChoice("bookpage_change", _("Book Page Changes"), _("Another book on the Book Page, Series ↔ Similar, a strip's swipe. Quick Flash by default.")),
                {
                    text_func = function() return T(_("Hero: %1"), hero_names[heroNow()] or hero_names[1]) end,
                    help_text = _("The hero showing another book: a quick flash every time, or every 4th or 6th time so most taps stay quick."),
                    sub_item_table_func = function()
                        local out = {}
                        for _i, n in ipairs({ 0, 1, 4, 6 }) do
                            out[#out + 1] = radio(hero_names[n], function() return heroNow() == n end, function()
                                cfg.flash_hero = n > 0
                                if n > 0 then cfg.flash_hero_every = n end
                            end)
                        end
                        return out
                    end,
                },
                flashChoice("popup", _("Popups"), _("OrbitShelf's popups opening and closing (More, Manage Downloads, a book's popup, Reading Status, …) and the older ones (Book Description, Bookshelf's book menu and shelf editor). Quick Flash by default.")),
                {
                    text_func = function() return T(_("Shelf Pages: %1"), cfg.flash_shelf and FLASH_WORDS.flashui or FLASH_WORDS.ui) end,
                    help_text = _("Every shelf page turn in Bookshelf."),
                    sub_item_table_func = function()
                        return {
                            radio(FLASH_WORDS.ui, function() return not cfg.flash_shelf end, function() cfg.flash_shelf = false end),
                            radio(FLASH_WORDS.flashui, function() return cfg.flash_shelf and true or false end, function() cfg.flash_shelf = true end),
                        }
                    end,
                },
                flashChoice("stats", _("Stats Page"), _("The stats page opening and closing. Full Flash by default.")),
                flashChoice("stats_change", _("Stats Page Changes"), _("A tile or card, a month, Your Year, the Device | BookOrbit switch. Full Flash by default.")),
            }
        end,
    }
end

local function radioList(opts, get, set)
    local out = {}
    for _i, o in ipairs(opts) do
        out[#out + 1] = radio(o[2], function() return get() == o[1] end, function() set(o[1]) end)
    end
    return out
end

-- 2.2.11 (TK, plan row 89): Settings › Advanced › Language. KOReader's (Automatic) or one of
-- the languages OrbitShelf has a file for; a draft is one no native speaker has checked yet.
-- The words change after a restart (they're read once, at start-up).
function O.languageItem()
    local I = O.i18n
    local function label(id)
        for k = 1, #I.LANGS do
            local l = I.LANGS[k]
            if l[1] == id then
                if id == "auto" then return T(_("Automatic (KOReader's: %1)"), I.koLang()) end
                return l[2] .. (l.draft and (" · " .. _("draft")) or "")
            end
        end
        return id
    end
    local opts = {}
    for k = 1, #I.LANGS do opts[#opts + 1] = { I.LANGS[k][1], label(I.LANGS[k][1]) } end
    return {
        text_func = function() return T(_("Language: %1"), label(cfg.language or "auto")) end,
        help_text = _("The language OrbitShelf's words are in. Automatic uses KOReader's. A line with no translation shows in English. Draft: not checked by a native speaker yet. Changes after a restart. Translators: turn on Translation Diagnostics to see what's missing."),
        sub_item_table_func = function()
            return radioList(opts, function() return cfg.language or "auto" end, function(v)
                if (cfg.language or "auto") == v then return end
                cfg.language = v
                pcall(O.saveConfig)
                if UIManager.askForRestart then
                    UIManager:askForRestart(_("OrbitShelf's language changes after a restart."))
                else
                    UIManager:show(require("ui/widget/infomessage"):new{ text = _("OrbitShelf's language changes after a restart.") })
                end
            end)
        end,
    }
end

-- 2.1.33 (TK): Save All Stats For Offline. Only by hand, from here: every book you've
-- read in BookOrbit and your years, fetched now and saved (otherwise each is saved the
-- first time you look at it)
local STATS_SAVED_KEY = "orbitshelf_stats_offline_at"
local function saveAllStatsItem()
    return {
        text_func = function()
            local t = G_reader_settings and tonumber(O.kept:readSetting(STATS_SAVED_KEY))
            if not t then return _("Save All Stats For Offline") end
            return T(_("Save All Stats For Offline: %1"), O.i18n.date("%b ", t) .. tonumber(os.date("%d", t)))
        end,
        help_text = _("Fetches BookOrbit's stats for every book you've read there, and Your Year / All Time, and saves them on this device, so they all open with Wi-Fi off. Without this, each book's stats are saved the first time you look at them. Needs Wi-Fi; it takes a little while (one look-up per book). It only runs when you tap it."),
        enabled_func = function()
            return O.Collections ~= nil and O.Collections.hasSaved ~= nil and O.Collections.hasSaved()
        end,
        keep_menu_open = true,
        callback = function(touchmenu)
            local okS, Stats = pcall(require, "orbitshelf_stats")
            if not (okS and type(Stats) == "table" and Stats.saveAllOffline) then return end
            if not isWifiOn() then
                UIManager:show(require("ui/widget/infomessage"):new{ text = _("Turn Wi-Fi on first, then Save All Stats For Offline again."), timeout = 4 })
                return
            end
            UIManager:show(require("ui/widget/confirmbox"):new{
                text = _("Save all stats for offline?\n\nBookOrbit's stats for every book you've read there, and your years, are fetched now and saved on this device. It takes a little while."),
                ok_text = _("Save"),
                ok_callback = function()
                    Stats.saveAllOffline(function(books, years, err)
                        if books and err ~= "cancelled" and G_reader_settings then
                            O.kept:saveSetting(STATS_SAVED_KEY, os.time())
                        end
                        local msg
                        if not books then msg = tostring(err or _("Couldn't save the stats."))
                        else msg = T(_("Saved for offline: %1 books, %2 years."), books, years or 0) end
                        UIManager:show(require("ui/widget/infomessage"):new{ text = msg, timeout = 4 })
                        if touchmenu then touchmenu:updateItems() end
                    end)
                end,
            })
        end,
    }
end

-- 2.1.34 (TK): Look › Popup Style: Rainbow, Solid (a colour of your choice) or Standard
local SOLID_ORDER = { "blue", "gold", "green", "orange", "pink", "purple", "red", "teal" }
local SOLID_NAMES = { blue = _("Blue"), gold = _("Gold"), green = _("Green"), orange = _("Orange"), pink = _("Pink"),
    purple = _("Purple"), red = _("Red"), teal = _("Teal") }
local function popupStyle()
    local st = cfg.popup_style
    return (st == "rainbow" or st == "solid") and st or "standard"
end

-- 2.2.7 (TK, mockups m15 / m17): where the Book Page shows in each home screen's book menu
local BP_MENU = { bottom = _("At The Bottom"), top = _("At The Top"), hold = _("Hold Opens The Book Page") }
local function bookPageMenus()
    local HS = O.HomeScreens
    local rows = {
        {
            text_func = function() return T(_("Book Page In The Book Menu: %1"), BP_MENU[cfg.bookpage_menu] or BP_MENU.bottom) end,
            help_text = _("KOReader's own book menu (holding a book in the file browser, Cover Browser or Project: Title). At The Bottom (as before): Book Page under KOReader's buttons. At The Top: the first row. Hold Opens The Book Page: holding a book goes straight to its Book Page; KOReader's menu is its Book menu… button. Folders always keep KOReader's menu. SimpleUI and Bookshelf have their own menus with the Book Page in them."),
            sub_item_table_func = function()
                return radioList({ { "bottom", BP_MENU.bottom }, { "top", BP_MENU.top }, { "hold", BP_MENU.hold } },
                    function() return cfg.bookpage_menu or "bottom" end, function(v) cfg.bookpage_menu = v end)
            end,
        },
    }
    if HS and HS.has("cyberui") then
        rows[#rows + 1] = {
            text_func = function() return T(_("CyberUI: %1"), cfg.bookpage_cyberui == "hold" and _("Hold Opens The Book Page") or _("Book Page Button")) end,
            help_text = _("Holding a book in CyberUI. Book Page Button (the default): a Book Page tile in CyberUI's own sheet. Hold Opens The Book Page: straight to the Book Page; its CyberUI ⇄ button opens CyberUI's sheet."),
            sub_item_table_func = function()
                return radioList({ { "button", _("Book Page Button") }, { "hold", _("Hold Opens The Book Page") } },
                    function() return cfg.bookpage_cyberui or "button" end, function(v) cfg.bookpage_cyberui = v end)
            end,
        }
    end
    if HS and HS.has("aleph") then
        rows[#rows + 1] = {
            text_func = function() return T(_("Aleph: %1"), cfg.bookpage_aleph == "hold" and _("Hold Opens The Book Page") or _("Aleph's Page + Switch")) end,
            help_text = _("Holding a book in Aleph. Aleph's Page + Switch (the default): Aleph's own book page stays, with a Book Page ⇄ button at its top to switch over (and Aleph ⇄ back). Hold Opens The Book Page: straight to the Book Page; Aleph ⇄ goes to Aleph's page."),
            sub_item_table_func = function()
                return radioList({ { "switch", _("Aleph's Page + Switch") }, { "hold", _("Hold Opens The Book Page") } },
                    function() return cfg.bookpage_aleph or "switch" end, function(v) cfg.bookpage_aleph = v end)
            end,
        }
    end
    if HS and HS.has("zen") then
        rows[#rows + 1] = { text = _("ZenOS: Plugin Actions"), keep_menu_open = true,
            help_text = _("ZenOS has its own book menu: other plugins' rows (the Book Page among them) show when its Library › Context Menu › Plugin actions is on. It's off in ZenOS by default."),
            callback = function()
                UIManager:show(require("ui/widget/infomessage"):new{ text = _("In ZenOS: Library › Context Menu › Plugin actions, on. The Book Page then shows when you hold a book.") })
            end }
    end
    return rows
end

-- The groups, by what you're changing. The rows are the same ones as before.
local function regroup(items, R, adv, get_setup, has_bs, hero_size_rows)
    -- only the lines set here
    local function add(list, row)
        if row then row.separator = nil list[#list + 1] = row end
        return list
    end
    local function all(list, rows)
        for i = 1, #(rows or {}) do add(list, rows[i]) end
        return list
    end
    local function put(label, list, help)
        if #list > 0 then items[#items + 1] = group(label, list, help) end
    end
    local function page(label, list)
        if #list > 0 then return group(label, list) end
    end

    local bo_rows = add({}, R.master)
    add(bo_rows, R.account)
    add(bo_rows, R.save_stats)

    -- one switch per app; on, its words open that app's own settings
    local works = {}
    local use = R.use_shelf
    if use then
        local inside = {}
        for i = 1, #R.shelves do
            if R.shelves[i] ~= use then add(inside, R.shelves[i]) end
        end
        local row = switchWith(_("Bookshelf"), use.help_text,
            function() return cfg.use_bookorbit and true or false end,
            function(on, tm)
                if (cfg.use_bookorbit and true or false) ~= on then use.callback() end
                if tm and tm.updateItems then tm:updateItems() end
            end,
            function() return inside end, use.enabled_func)
        add(works, row)
    else
        add(works, page(_("Bookshelf"), all({}, R.shelves)))
    end
    local bo_row = R.in_bookorbit
    if bo_row and O.boActive() then
        -- test64a (TK Dec 30): the two tap options live in this row's
        -- submenu, not Bookshelf's. The switch itself is unchanged
        -- (same checked/enabled/callback): tap its box to turn it on
        -- or off, tap its words for the submenu. The submenu is a
        -- plain table, so it opens with the switch off too, and
        -- page_when_disabled keeps it reachable in the Settings
        -- window while the switch is greyed (no library saved yet);
        -- the switch still can't be turned on then.
        add(works, {
            text_func = function()
                return cfg.offline_library and _("BookOrbit Offline Use") or _("BookOrbit Offline Use: Save A Library First")
            end,
            help_text = bo_row.help_text .. "\n\n" .. _("Tap the box to turn it on or off; tap the words for its settings."),
            checked_func = bo_row.checked_func,
            enabled_func = bo_row.enabled_func,
            keep_menu_open = true,
            checkmark_callback = bo_row.callback,
            callback = bo_row.callback,
            sub_item_table = R.bs_taps,
            page_when_disabled = true,
        })
    end
    -- Return To works without BookOrbit, so it stays reachable with the switch off
    if use and not cfg.use_bookorbit then add(works, R.return_to) end
    if #works > 0 then table.insert(bo_rows, R.master and 2 or 1, group(_("Offline Integration"), works)) end
    put(_("BookOrbit"), bo_rows)
    if R.offline then
        R.offline[2].separator = true
        items[#items + 1] = group(_("Offline Library"), R.offline)
    end

    local tap = {}
    if has_bs and O.boActive() then
        local icon = hero_size_rows()[2]
        if icon then
            icon.enabled_func = function() return (cfg.hero_pills or cfg.hero_sync) and true or false end
            add(tap, icon)
        end
    end
    add(tap, R.hold)
    local books = add({}, R.catchup)
    add(books, page(_("Tap And Hold"), tap))
    add(books, page(_("Book Page"), all({}, R.bp_menus)))
    local dl = R.downloads or {}
    add(books, dl[1]) -- Book Type
    add(books, R.next_series)
    for i = 2, #dl do add(books, dl[i]) end -- Queue, Remove Finished Books
    put(_("Books & Downloads"), books)

    -- R.look ends: Colour, Tile Icons, Colour Theme, Popup Style, Book Sheet Cover, Screen Flashes
    local look, n = R.look, #R.look
    local colour, tile, theme = look[n - 5], look[n - 4], look[n - 3]
    local popup, cover, flashes = look[n - 2], look[n - 1], look[n]
    local looks = add({}, page(_("Colours"), add(add(add({}, colour), theme), popup)))
    add(looks, R.hero)
    add(looks, R.hero_time)
    add(looks, page(_("Covers"), add(add({}, R.marks), cover)))
    add(looks, tile)
    add(looks, flashes)
    all(looks, R.cards) -- All Time Cards, Book Stats Cards
    put(_("Appearance"), looks)

    put(_("Footer"), R.footer or {})
    put(_("Advanced"), all({}, adv))

    -- in every menu the switches come first
    local function switchesFirst(list)
        local switches, rest = {}, {}
        for i = 1, #list do
            local row = list[i]
            if type(row.sub_item_table) == "table" then switchesFirst(row.sub_item_table) end
            local into = row.checked_func and not row.radio and switches or rest
            into[#into + 1] = row
        end
        if #switches == 0 or #rest == 0 then return end
        switches[#switches].separator = true
        for i = 1, #list do list[i] = switches[i] or rest[i - #switches] end
    end
    switchesFirst(items)

    local help = helpMenu()
    get_setup.separator = true
    table.insert(help.sub_item_table, 1, get_setup)
    if #items > 0 then items[#items].separator = true end
    items[#items + 1] = help
end

local function menuItems()
    local bo_ok = function() return bookOrbitInstalled() end
    -- 2.2.7 (TK): Use BookOrbit off (or no BookOrbit): its groups and rows aren't here at all
    local bo = O.boActive()
    local has_bs = O.HomeScreens and O.HomeScreens.has("bookshelf") or getBookshelf() ~= nil
    local items = {}
    local R = {} -- the rows, put into their groups at the end
    if bo and not bookOrbitSignedIn() then
        items[#items + 1] = { text = _("Sign in to BookOrbit first"), enabled_func = function() return false end, separator = true }
    end
    local function clearPages()
        local bs = getBookshelf()
        if bs and type(bs._pageCacheClear) == "function" then pcall(bs._pageCacheClear, bs) end
        rebuildShelf()
    end


    -- BookOrbit Account (the API key; was Books › BookOrbit Sign-In)
    if bo then R.account = {
        text_func = function()
            if O.Collections and O.Collections.hasSaved and O.Collections.hasSaved() then
                return _("BookOrbit Account · API key active")
            end
            return _("BookOrbit Account")
        end,
        help_text = _("The BookOrbit API key OrbitShelf uses for Add To Collection, BookOrbit's stats and Your Year (Settings > You > API keys on the website, Read and write). Saved on this device encrypted, shared with BookOrbit Tweaks. Easiest: Create API Key File, paste over USB, then Set API Key… (the file is deleted)."),
        sub_item_table = {
            {
                text = _("About The API Key"),
                keep_menu_open = true,
                callback = function() O.Collections.about() end,
            },
            {
                text = _("Create API Key File"),
                help_text = _("Writes koreader/orbitshelf_api_key.txt (over USB). Paste your bok_ key on the marked line, then use Add To Collection or Set API Key… — the file is imported and deleted."),
                callback = function()
                    if O.Collections and O.Collections.writeTempKeyFile then O.Collections.writeTempKeyFile() end
                end,
            },
            {
                text = _("Forget Saved API Key"),
                help_text = _("Removes the API key from this device (encrypted). Shared with BookOrbit Tweaks. After this, Create API Key File or Set API Key… again."),
                enabled_func = function() return O.Collections ~= nil and O.Collections.hasSaved() end,
                callback = function() O.Collections.forget() end,
            },
            {
                text_func = function()
                    if O.Collections and O.Collections.hasSaved and O.Collections.hasSaved() then return _("API Key Active") end
                    return _("Set API Key…")
                end,
                help_text = _("When a key is saved: shows active. To change it, Forget first. When none: paste or type, or use Create API Key File over USB."),
                callback = function()
                    if O.Collections and O.Collections.setKey then
                        O.Collections.setKey(O.boApiClient and O.boApiClient())
                    end
                end,
            },
        },
    } end
    if bo then R.save_stats = saveAllStatsItem() end

    -- Books
    R.books = sorted({
        toggle("bookpage_stats", _("Book Page: Reading Stats"),
            _("The Book Page's Book | Stats switch: one screen of tiles (the book and where you are, time, days, pace, time left, Day by Day, this week, your reads, moments, chapters, pages you came back to, X-Ray, habits); tap a tile for its own page, and Your Year. From KOReader's statistics on this device, saved when a book closes; a book not read here shows BookOrbit's (saved per book). Off by default."),
            nil),
    }, (function()
        local rest = {}
        -- test 40 (TK, Board 97): on by default (a fix)
        if bo then R.catchup = toggle("bookorbit_catchup", _("BookOrbit Catch-Up"),
            _("Books read with no Wi-Fi reach BookOrbit later. A book closed after real reading (5 page turns or 2 minutes; marking it Finished always counts) is remembered; Wi-Fi comes on quietly to send it, then goes off again. No network: it waits, with no new Wi-Fi tries for 30 minutes. Each book is kept until BookOrbit has it. On by default."),
            nil) end
        R.bp_menus = bookPageMenus()
        if bo then R.hold = {
            text_func = function()
                return T(_("Hold A Book Opens: %1"), cfg.hold_opens == "page" and _("Book Page") or _("Quick Menu"))
            end,
            help_text = _("Holding a BookOrbit book that isn't on the device. Quick Menu (the default): the small popup with Download, Open In BookOrbit, Book Page and More. Book Page: the full page with the cover, details, buttons, files, the description and the series / more by the author; it works offline from what's saved."),
            sub_item_table_func = function()
                return {
                    radio(_("Book Page"), function() return cfg.hold_opens == "page" end, function() cfg.hold_opens = "page" end),
                    radio(_("Quick Menu"), function() return (cfg.hold_opens or "menu") == "menu" end, function() cfg.hold_opens = "menu" end),
                }
            end,
        } end
        if bo then R.next_series = nextSeriesMenu() end
        -- test 42 (Board 95): Reading Stats Source is gone (one merged Stats page)
        local more_rows = {
        -- 2.2.3 (TK): Edit Cards (presets, the pages, what's hidden), not a list of switches
        {
            text = _("All Time Cards"),
            help_text = _("Edit Cards: pick a preset (Classic, Quick Look, Habits, Books, Everything), or tap a card to pick it up and move it up or down, to another page, hide it, or make it half or full width. A card with nothing to show (BookOrbit's cards without BookOrbit, ReadMastery without it) stays hidden."),
            keep_menu_open = true,
            callback = function()
                local okA, AT = pcall(require, "orbitshelf_alltime")
                if okA and AT.editCards then AT.editCards() end
            end,
        },
        -- 2.2.5 (TK): the cards after a book's stats page (Classic, Progress, Story, Everything)
        {
            text = _("Book Stats Cards"),
            help_text = _("Edit Cards for a book's Stats page: the page as it was stays first; the newer cards (Vs Your Usual, Pace Through the Book, When You Read This One, Breaks, Highlight Map, Who Shows Up Where, Finish Forecast, This vs Last Read, Words, Pictures, Where You Read It) go on the pages after it. Pick a preset or move them yourself. A card with nothing for the book stays hidden; X-Ray and Glimpse only up to your page."),
            keep_menu_open = true,
            callback = function()
                local okB, BK = pcall(require, "orbitshelf_bookcards")
                if okB and BK.editCards then BK.editCards() end
            end,
        },
        }
        R.cards = more_rows
        return rest
    end)())

    -- Downloads: Book Type, the Queue, Remove Finished Books
    local ra_names = { text = _("Text Only"), narration = _("With Narration"), both = _("Both"), bookorbit = _("Same As BookOrbit") }
    local downloads = {
        {
            text_func = function() return T(_("Book Type: %1"), ra_names[cfg.readalong_download] or ra_names.text) end,
            help_text = _([[Which kind of file a read-along book (an EPUB with the book's narration in it) downloads as, for every book. A book's own Files line on its Book Page can change it for that book only.

Text Only: the book without the narration, small.
With Narration: the book with its audio. Much bigger; KOReader itself doesn't play it.
Both: the text-only copy, plus one with narration beside it. Removing the book removes both.
Same As BookOrbit: whatever this device is set to under BookOrbit's own EPUB delivery.]]),
            sub_item_table_func = function()
                return radioList({ { "both", ra_names.both }, { "bookorbit", ra_names.bookorbit }, { "text", ra_names.text },
                    { "narration", ra_names.narration } }, function() return cfg.readalong_download or "text" end,
                    function(v) cfg.readalong_download = v end)
            end,
        },
    }
    if O.Queue then
        local q = O.Queue.menu()
        downloads[#downloads + 1] = {
            text_func = function() return q.text_func() end,
            help_text = q.help_text,
            sub_item_table_func = q.sub_item_table_func,
        }
    end
    downloads[#downloads + 1] = {
        text = _("Remove Finished Books"),
        help_text = _("Removes the BookOrbit books on this device that are finished (KOReader's own status, or Read / Skimmed in BookOrbit) and that you haven't opened here for a while. It lists them and asks first. They stay in BookOrbit."),
        sub_item_table_func = function()
            return {
                {
                    text_func = function()
                        local d = tonumber(cfg.finished_days) or 30
                        return d > 0 and T(_("Not Opened For: %1 Days"), d) or _("Not Opened For: Any Time")
                    end,
                    help_text = _("Remove Now… only offers books you haven't opened on this device for this long. Any Time offers every finished book."),
                    sub_item_table_func = function()
                        local out = {}
                        for _i, d in ipairs({ 0, 7, 30, 90 }) do
                            out[#out + 1] = radio(d > 0 and T(_("%1 Days"), d) or _("Any Time"),
                                function() return (tonumber(cfg.finished_days) or 30) == d end, function() cfg.finished_days = d end)
                        end
                        return out
                    end,
                },
                { text = _("Remove Now…"), callback = function() O.removeFinishedBooks() end },
            }
        end,
    }
    if bo then R.downloads = downloads end

    -- Footer
    local function critterSub()
        return {
            critterSays("critter_say_page", _("Page")),
            critterSays("critter_say_recs", _("Picks")),
            critterSays("critter_say_quotes", _("Sayings")),
            critterSays("critter_say_witty", _("Witty")),
        }
    end
    if has_bs then R.footer = sorted({
        switchWith(_("Footer Critter"),
            _("Your SimpleUI critter in place of the page numbers at the bottom. Tap it for another line; the left and right edges still turn the page. Its settings: what it says."),
            function() return cfg.footer_critter and true or false end,
            function(on, tm)
                cfg.footer_critter = on
                saveConfig()
                hookFooterCritter()
                rebuildShelf()
                if tm then tm:updateItems() end
            end, critterSub),
    }, { closeXMenu(), homeMenu(),
        -- test 40 (TK, m112): how the hold-Home menu looks (test 45, TK: the page picker is
        -- the slider only; its Numbers choice is gone)
        { text_func = function() return T(_("Hold Home Menu: %1"), cfg.home_menu == "list" and _("List") or _("Pills")) end,
          help_text = _("Hold the footer Home button: a small menu above it with OrbitShelf, Bookshelf and Library…. Pills: one row. List: three bigger rows."),
          enabled_func = function() return cfg.home_button and true or false end,
          sub_item_table = radioList({ { "pills", _("Pills") }, { "list", _("List") } },
              function() return cfg.home_menu == "list" and "list" or "pills" end,
              function(v) cfg.home_menu = v end) },
    }) end

    -- Look
    local hero_size_rows = function()
        local sizes = { large = _("Large"), medium = _("Medium"), small = _("Small") }
        local rows = { {
            text_func = function() return T(_("Button Size: %1"), sizes[cfg.hero_button_size or "small"] or _("Small")) end,
            sub_item_table = radioList({ { "large", _("Large") }, { "medium", _("Medium") }, { "small", _("Small") } },
                function() return cfg.hero_button_size or "small" end,
                function(v) cfg.hero_button_size = v rebuildShelf() end),
        } }
        -- 2.2.14 (TK, m28): what the middle icon of a book on the device opens (BookOrbit on)
        if bo then
            rows[#rows + 1] = {
                text_func = function()
                    return T(_("Book Icon Opens: %1"), cfg.hero_open == "bookpage" and _("Book Page") or _("BookOrbit"))
                end,
                help_text = _("The middle icon on the hero of a book on this device: BookOrbit (as before) or its Book Page."),
                sub_item_table = radioList({ { "bookorbit", _("BookOrbit") }, { "bookpage", _("Book Page") } },
                    function() return cfg.hero_open == "bookpage" and "bookpage" or "bookorbit" end,
                    function(v) cfg.hero_open = v saveConfig() rebuildShelf() end),
            }
        end
        return rows
    end
    local mark_rows = function()
        return radioList({ { "auto", _("Auto Black / White") }, { "badge", _("Badge") } },
            function() return cfg.mark_style == "badge" and "badge" or "auto" end,
            function(v) cfg.mark_style = v clearPages() end)
    end
    local look_sw = {}
    if bo and has_bs then R.marks = switchWith(_("Cover Marks"),
            _("A small mark on the bottom-left of a BookOrbit cover whose book isn't on the device, and a clock on a queued one. Covers view only. Its settings: Mark Style (Auto Black / White, or Badge). Off by default."),
            function() return cfg.mark_not_on_device and true or false end,
            function(on, tm)
                cfg.mark_not_on_device = on
                saveConfig()
                O.Extras.hookNotOnDeviceMark()
                clearPages()
                if tm then tm:updateItems() end
            end, mark_rows) end
    if has_bs then R.hero = switchWith(_("Hero Buttons"),
            _("On the hero of a BookOrbit book: Download (Queue with Wi-Fi off), Status and Manage Downloads for one not on the device; small Remove, Open In BookOrbit (or its Book Page) and Sync icons for one that is. Its settings: Button Size, Book Icon Opens."),
            function() return (cfg.hero_pills or cfg.hero_sync) and true or false end,
            function(on, tm)
                cfg.hero_pills, cfg.hero_sync = on, on
                saveConfig()
                rebuildShelf()
                if tm then tm:updateItems() end
            end, function() return { hero_size_rows()[1] } end) end
    -- test72 (TK Dec 31, mockup approved): its own Appearance switch beside
    -- Hero Buttons, because the time-left line is independent of the hero
    -- buttons (a plain book on the device gets it too). Off by default.
    if has_bs then R.hero_time = toggle("hero_time_left", _("Show Time Left In Hero"),
            _("On the hero of a book you have started and not finished: about how long is left to read it, on the left of the hero's bottom row. Off by default."),
            function() rebuildShelf() end) end
    -- 2.1.36 (TK): off is standard
    look_sw[#look_sw + 1] = toggle("pill_colours", _("Colour"),
            _("Colour on a colour screen: the pill buttons (Sync, Show, Book | Stats | All Time, Your Year, …), the popups' sections, the Book Page's boxes and this window, each in its own colour (or Solid's with Popup Style Solid), whatever the edge. Off: everything standard, no colours: plain pills (black with white words, white with black at night), sections outlined. The edge is still Popup Style's, and charts and rings keep their colours. Off by default."))
    -- 2.2.18 (TK, m85 / m86b): icons in the stats tiles, off by default
    look_sw[#look_sw + 1] = toggle("tile_icons", _("Tile Icons"),
            _("A small icon beside each stats tile's title (Book Stats, All Time), from KOReader's own icon font, in place of the colour dash. Off by default."))
    R.look = sorted(look_sw, {
        {
            text_func = function() return T(_("Colour Theme: %1"), O.Theme and O.Theme.name() or _("Vibrant")) end,
            help_text = _("The colours of OrbitShelf's popups, the stats page and its rings, and the Book Page on a colour screen: Vibrant (as before), Pastel, Ocean, Sunset, Forest, Kobo Mono, or Custom (tap any colour to change it). Grey screens stay grey."),
            keep_menu_open = true,
            callback = function() if O.Theme then O.Theme.show() end end,
        },
        {
            -- 2.1.23 (TK): the popups' edge. 2.1.34 (TK): Solid, one colour you pick
            text_func = function()
                local st = popupStyle()
                if st == "solid" then return T(_("Popup Style: Solid · %1"), SOLID_NAMES[cfg.popup_colour] or SOLID_NAMES.blue) end
                return T(_("Popup Style: %1"), st == "rainbow" and _("Rainbow") or _("Standard"))
            end,
            help_text = _("How OrbitShelf's popups (More, Manage Downloads, X-Ray, a book's popup, the stats page's popups, Settings, …) look on a colour screen. Rainbow: an edge in the 8 colours, a rainbow grab bar and the colour line under the title. Solid: the edge, the grab bar, the colour line and every pill button in one colour you pick (Solid Colour). Standard: a plain edge, no colour line. Grey screens stay plain."),
            sub_item_table_func = function()
                local out = radioList({ { "rainbow", _("Rainbow") }, { "solid", _("Solid") }, { "standard", _("Standard") } },
                    popupStyle, function(v) cfg.popup_style = v end)
                out[#out].separator = true
                out[#out + 1] = {
                    text_func = function() return T(_("Solid Colour: %1"), SOLID_NAMES[cfg.popup_colour] or SOLID_NAMES.blue) end,
                    help_text = _("Solid's colour, from the Colour Theme's 8."),
                    enabled_func = function() return popupStyle() == "solid" end,
                    sub_item_table_func = function()
                        local opts = {}
                        for _i, n in ipairs(SOLID_ORDER) do opts[#opts + 1] = { n, SOLID_NAMES[n] } end
                        return radioList(opts, function() return SOLID_NAMES[cfg.popup_colour] and cfg.popup_colour or "blue" end,
                            function(v) cfg.popup_colour = v end)
                    end,
                }
                return out
            end,
        },
        {
            -- 2.2.17 (TK, m50): the book popup's cover: Small (as before) or Across The Top (m48a)
            text_func = function()
                return T(_("Book Sheet Cover: %1"), cfg.sheet_cover == "top" and _("Across The Top") or _("Small"))
            end,
            help_text = _("The cover in a book's popup (from a shelf, the Side Panel, Next In Series). Small: beside the title, as before. Across The Top: the cover across the top of the popup, fading down into it, with the title on it (grey screens: a plain band under the words instead of the fade). Small by default."),
            sub_item_table_func = function()
                return radioList({ { "small", _("Small") }, { "top", _("Across The Top") } },
                    function() return cfg.sheet_cover == "top" and "top" or "small" end, function(v) cfg.sheet_cover = v end)
            end,
        },
        screenFlashesMenu(),
    })

    -- Offline: 2.2.18 (TK, m76): the same rows as the Tools
    -- menu (was a Keep Library Offline switch around it); then the status, the rest A to Z,
    -- then the genres
    local off = offlineMenu().sub_item_table
    -- test66: Offline Library downloaded for the picked Library?
    -- Saved books with none left to save (the picker's own totals).
    -- A partly saved pick is not downloaded: Build Genres still has
    -- work. Revised (Bear): unknown totals never grey Build (a partly
    -- saved pick with no totals read as downloaded), and the answer is
    -- cached -- text_func and enabled_func both ask on every menu
    -- refresh, and countByLibrary walks every saved book (15k), so an
    -- uncached row was ~4 whole-library recounts per render. The cache
    -- key is everything the answer depends on: Offline.rev (saved set
    -- changed), the library-map generation, the pick, and the totals.
    local function offlineDownloaded()
        local mode, list = O.libraryChoice()
        local ids
        if mode == "custom" then ids = list or {}
        elseif mode == "all" then ids = allIds()
        else ids = pickedIds() end
        local totals = Genres.libraryTotals() or {}
        -- test66 revised2 (Bear supplement): totals are only fetched
        -- when the Library picker opens, so they can be stale (the
        -- Library grew since): saved == stale total must not grey
        -- Build while genre work demonstrably remains. The known
        -- missing-genre count vetoes the grey; unknown never does,
        -- and a chunked count is started so the veto can land.
        local missing_known = Genres.missingCountKnown
            and Genres.missingCountKnown(false) or nil
        local tkeys = {}
        for k in pairs(totals) do tkeys[#tkeys + 1] = tostring(k) end
        table.sort(tkeys)
        local tparts = {}
        for _i, k in ipairs(tkeys) do
            tparts[#tparts + 1] = k .. "=" .. tostring(totals[k] or totals[tonumber(k)])
        end
        local key = table.concat({
            tostring(Offline.rev or 0), tostring((O.Libs and O.Libs.gen) or 0),
            tostring(mode), table.concat(ids, ","), table.concat(tparts, ","),
            tostring(missing_known),
            tostring(Genres.libraryTotalsAt and Genres.libraryTotalsAt() or 0),
        }, "|")
        if downloaded_cache and downloaded_cache.key == key then
            return downloaded_cache.value
        end
        local value = false
        if #ids > 0 then
            local ok, by_lib = pcall(Offline.countByLibrary)
            if ok and type(by_lib) == "table" then
                local left, saved, known = 0, 0, true
                for _i, id in ipairs(ids) do
                    local t = tonumber(totals[tostring(id)] or totals[id])
                    if not t then known = false break end
                    saved = saved + (by_lib[id] or 0)
                    left = left + math.max(0, t - (by_lib[id] or 0))
                end
                value = known and saved > 0 and left == 0
                    and not (missing_known and missing_known > 0)
                if value and missing_known == nil and Genres.missingCount then
                    Genres.missingCount(false) -- chunked; refreshes the menu when known
                end
            end
        end
        downloaded_cache = { key = key, value = value }
        return value
    end
    local function offlineSavedAny()
        local ok, n = pcall(Offline.count)
        return ok and (tonumber(n) or 0) > 0
    end
    local genres_build = {
        text_func = function()
            -- test 37: no recount when the page opens (2.2 s on 14,801 books); the last count
            local left = Genres.missingCountKnown(false)
            if Genres.running and Genres.full then
                return _("Genres: coming with Offline Library")
            elseif Genres.running then
                return T(_("Genres: building, %1 of %2"), Genres.done, Genres.total)
            elseif Genres.updating then
                return _("Genres: updating in background")
            elseif offlineDownloaded() then
                -- test66: greyed below; the row says why
                return _("Genres: ready with Offline Library")
            elseif left == 0 then
                return _("Genres: ready")
            end
            return left and T(_("Build Genres (%1 books)"), left) or _("Build Genres")
        end,
        help_text = _("BookOrbit doesn't send genres with its book lists, so each book's genres and tags are looked up once from its BookOrbit page, in the background (about 2 minutes for 130 books, Wi-Fi on). Books on the device use the genres in their own file. Wi-Fi off pauses it; it carries on when Wi-Fi is back. Afterwards only new or changed books are looked up. Offline Library does this too: with Offline Library downloaded for the picked Library, Build Genres is greyed and only Rebuild Genres is needed."),
        -- test66: greyed while building/updating, and once Offline
        -- Library is downloaded (genres came with it)
        enabled_func = function()
            return bookOrbitInstalled() and not Genres.running
                and not Genres.updating and not offlineDownloaded()
        end,
        keep_menu_open = true,
        callback = function() Genres.asked = true; Genres.from_menu = true; Genres.build(false) end,
    }
    local genres_rebuild = {
        text = _("Rebuild Genres"),
        help_text = _("Forgets the saved genres and looks every book up again. Use it after changing genres or tags in BookOrbit for many books at once. Greyed until genres have been built once or Offline Library has saved books: after Delete All Offline, Build Genres comes first. Also greyed while a build/save is running or paused, or genres are updating in the background."),
        -- test66: greyed with nothing saved to rebuild (fresh, or
        -- all offline deleted) until the first genre build; also
        -- never a reset mid-save (paused included) or mid-rewrite
        enabled_func = function()
            return bookOrbitInstalled() and not Genres.running
                and not Genres.paused and not Genres.updating
                and (offlineSavedAny() or Genres.hasSaved())
        end,
        keep_menu_open = true,
        callback = function()
            UIManager:show(require("ui/widget/confirmbox"):new{
                text = _("Rebuild genres?\n\nEvery book's genres are looked up again, in the background."),
                ok_text = _("Rebuild"),
                ok_callback = function()
                    Genres.reset()
                    Genres.asked, Genres.from_menu = true, true
                    Genres.build(false)
                end,
            })
        end,
    }
    -- test 39 (TK): What Counts As A Genre: Genres Only / Tags Only / Both (Both: as before)
    local GS_NAMES = { both = _("Both"), genres = _("Genres Only"), tags = _("Tags Only") }
    local function genreSourceSet(v)
        local prev = cfg.genre_source or "both"
        if prev == v then return end
        -- test57: the progress popup (above); snapshot the lists before the
        -- pick changes anything, show it once the rewrite is queued
        if genre_pop then genrePopClose(genre_pop) end
        genre_bg = nil -- test66: a new pick supersedes the background one
        local warn = v ~= "both" and not Genres.tagsKnown()
            and Genres.libraryCount() > 0 or nil
        local pop = genrePopBegin(v, prev, GS_NAMES[v], GS_NAMES[prev])
        pop.warn = warn
        cfg.genre_source = v ~= "both" and v or nil
        saveConfig()
        Genres.rev = (Genres.rev or 0) + 1
        if O.clearGroupMemo then pcall(O.clearGroupMemo) end
        -- test53: honest Updating. It clears only when the background queue
        -- finishes or is cancelled; a superseded pick cancels the actual
        -- remaining chunk work, and its late callback must not clear the
        -- newer pick's Updating state.
        Genres.updating = { source = v, gen = nil, at = os.time(), books = pop.books }
        if O._genre_rewrite_handle then
            pcall(O._genre_rewrite_handle.cancel)
            O._genre_rewrite_handle = nil
        end
        local started, why, handle, list_n = false, "no rewrite", nil, 0
        if O.rewriteLoadedLists then
            local okR, n, w, h = pcall(O.rewriteLoadedLists, function(ok, w2, gen)
                if not Genres.updating or Genres.updating.gen ~= gen then
                    return -- superseded: the newer pick owns Updating
                end
                genrePopDone(pop) -- test57: the popup's work is over either way
                Genres.updating = nil
                O._genre_rewrite_handle = nil
                if O.clearGroupMemo then pcall(O.clearGroupMemo) end
                local bs = getBookshelf()
                if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
                if ok then
                    Genres.note(updatedText(v), true)
                elseif w2 == "no saved list" then
                    Genres.note(_("Genres will update when the library list loads"), true)
                elseif w2 ~= "cancelled" then
                    Genres.note(_("Genres couldn't update yet; the old list still shows"), true)
                end
                if cfg.diagnostics then
                    O.logger.info(O.TAG, string.format(
                        "diag: What Counts As A Genre -> %s: rewrite %s (%s)",
                        v, ok and "done" or "not done", tostring(w2 or "")))
                end
            end)
            started, why, handle, list_n = okR and (n or 0) > 0,
                okR and (w or (tostring(n) .. " lists")) or tostring(n), h,
                okR and (n or 0) or 0
            if handle then
                O._genre_rewrite_handle = handle
                if Genres.updating then
                    Genres.updating.gen = handle.gen
                    Genres.updating.lists = list_n
                end
            elseif Genres.updating then
                Genres.updating = nil
            end
        else
            Genres.updating = nil
        end
        if cfg.diagnostics then
            local n = 0
            for _k in pairs(Genres.tagSet()) do n = n + 1 end
            O.logger.info(O.TAG, string.format("diag: What Counts As A Genre -> %s: %d tag names known; list rewrite %s",
                v, n, started and ("queued: " .. tostring(why)) or ("not started (" .. tostring(why) .. ")")))
        end
        if started and handle then
            -- test57/test64c: non-dismissable until an exact picked list
            -- is rewritten (whole list then in the background), or
            -- Continue In Background for All Libraries / a picked
            -- filtered view of the whole list; Cancel reverts (above)
            pop.n, pop.handle = list_n, handle
            genrePopShow(pop)
        else
            genrePopDone(pop)
            Genres.note(_("Updating genres… the shelf shows the old list until it's ready"), true)
            if pop.warn then
                Genres.note(_("No tags have come from BookOrbit for these books yet, so Genres Only and Tags Only look the same. If tags are added in BookOrbit, Rebuild Genres picks them up."), true)
            end
        end
    end
    local genre_source = {
        text_func = function()
            local base = T(_("What Counts As A Genre: %1"), GS_NAMES[cfg.genre_source or "both"])
            return Genres.updating and (base .. " · " .. _("updating")) or base
        end,
        help_text = _("Genres are the book's category (Thriller, Fantasy). Tags are extra labels from BookOrbit (TBR, road trip). Pick what the genre chips, the Genres shelf and the genre lists use. Both is the default. Changing it rewrites the lists behind a progress popup (Cancel keeps the old setting): a picked library with its own list is rewritten first, then the whole library in the background. With All Libraries picked, or a picked library shown from the whole list, the popup can be sent to the background while the full rewrite carries on."),
        sub_item_table = {
            radio(GS_NAMES.both, function() return (cfg.genre_source or "both") == "both" end, function() genreSourceSet("both") end),
            radio(GS_NAMES.genres, function() return cfg.genre_source == "genres" end, function() genreSourceSet("genres") end),
            radio(GS_NAMES.tags, function() return cfg.genre_source == "tags" end, function() genreSourceSet("tags") end),
        },
    }
    -- test 42 (TK, m115: "We need a Delete All Offline, maybe below what counts"): every saved
    -- library, one after another, in the Removing window; greyed when nothing is saved
    local function savedSummary()
        local libs, books = {}, 0
        for lib, c in pairs(Offline.countByLibrary()) do
            if c > 0 then libs[#libs + 1] = lib books = books + c end
        end
        table.sort(libs)
        return libs, books
    end
    local function commas(n)
        local s = tostring(math.floor(n or 0))
        local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
        return (out:gsub("^,", ""))
    end
    local delete_all = {
        danger = true,
        text_func = function()
            local libs, books = savedSummary()
            if #libs == 0 then return _("Delete All Offline: nothing saved") end
            local mb = Offline.sizeText and Offline.sizeText() or "…"
            -- test 48 (TK's screenshot Dec 26: the MB was cut off): what goes, short enough for the row
            return T(_("Delete All Offline: %1 books · %2 MB covers+details"), commas(books), mb)
        end,
        help_text = _("Removes every saved library's covers and details from the Kobo, one library after another. Books downloaded to this Kobo and BookOrbit aren't touched. To remove just one library: Library › pick it › Remove Offline."),
        enabled_func = function() local libs = savedSummary() return #libs > 0 end,
        keep_menu_open = true,
        callback = function(touchmenu)
            local libs, books = savedSummary()
            if #libs == 0 then return end
            local mb = Offline.sizeText and Offline.sizeText() or "…"
            local dlg
            dlg = O.Sheet.show({
                title = _("Delete All Offline?"),
                modal = true,
                sections = { { colour = "red", plain = true, items = {
                    { kind = "text", text = T(_("%1: %2 saved books and their covers (%3 MB covers + details) are removed from the Kobo, one library after another. Shelves fill again when Wi-Fi is on."),
                        namesOf(libs), commas(books), mb) },
                    { kind = "text", size = 11, dim = true, text = _("To remove just one library: Library › pick it › Remove Offline.") },
                    { kind = "pills", list = {
                        { text = _("Delete All"), keep = true, colour = "red", callback = function()
                            UIManager:close(dlg)
                            removeLibs(libs, function()
                                if touchmenu and touchmenu.updateItems then pcall(touchmenu.updateItems, touchmenu) end
                            end, true)
                        end },
                        { text = _("Cancel"), keep = true, callback = function() UIManager:close(dlg) end },
                    } },
                } } },
            })
        end,
    }
    -- test66: a genre rewrite sent to the background (Continue In
    -- Background, or the picked library done and the rest carrying
    -- on) is still building: a status row in Genres and a card in
    -- Offline Library, like the save card's Resume/Watch, until it
    -- finishes or is cancelled. Elapsed and the book count only --
    -- no lists-done progress claim (test58).
    local function genreUpdatingLine()
        local up = Genres.updating
        if not up then return nil end
        local elapsed = os.time() - (up.at or os.time())
        local line = (up.back and _("Putting genres back") or _("Updating in background"))
            .. " · " .. (elapsed >= 60
                and T(_("%1 so far"), Genres.duration(elapsed))
                or _("under a minute so far"))
        local books = up.books or (genre_bg and genre_bg.books)
        if books then line = line .. " · " .. T(_("%1 books"), books) end
        return line, elapsed, books
    end
    local function genreStatusRow()
        if not Genres.updating then return nil end
        return {
            -- no ": " / " · " split: Settings would cut the value
            text_func = function()
                local _line, elapsed, books = genreUpdatingLine()
                local when = (elapsed or 0) >= 60
                    and T(_("%1 so far"), Genres.duration(elapsed))
                    or _("under a minute so far")
                return books
                    and T(_("Genres Still Building (%1, %2 books)"), when, books)
                    or T(_("Genres Still Building (%1)"), when)
            end,
            help_text = _("What Counts As A Genre is still rewriting the lists in the background. Tap to watch it again when its popup can come back; the Offline Library card's Cancel puts the old setting back. This row goes when it finishes or is cancelled."),
            keep_menu_open = true,
            callback = function()
                if not genrePopReopen() then genreMenuRefresh() end
            end,
        }
    end
    local genre_card = { os_card = function()
        local up = Genres.updating
        if not up then return nil end
        local live = genreBgLive()
        local pills = {}
        if live and live.can_background then
            pills[#pills + 1] = { text = _("Watch"), fill = true, colour = "green",
                callback = function()
                    if not genrePopReopen() then genreMenuRefresh() end
                end }
        end
        if live then
            pills[#pills + 1] = { text = _("Cancel"),
                callback = function() genreBgCancel() end }
        end
        local _line, elapsed = genreUpdatingLine()
        return {
            head = up.back and _("Genres · Putting Them Back")
                or updatingTitle(up.source),
            line = _("Still Working In The Background"),
            line2 = T(_("Time Elapsed %1"), elapsedText(elapsed or 0)),
            no_bar = true, -- test68 item 209: no non-moving bar
            pills = pills,
        }
    end }
    if bo then
        -- 2.2.18 (m76): Library, Offline Library, Saved; then the rest A to Z; the genres
        -- test 37 (m105a): the group is Library: Library, Check For New Books, the genres
        -- test 46 (m129 B, approved; m132): the Offline Library save at the bottom, only while it
        -- runs or is paused (TK: "when nothing to show its not there")
        local save_card = { os_card = function()
            local G = Genres
            local saving, paused = G.running and G.full, G.paused and not G.running and G.full
            if not cfg.offline_library or cfg.offline_optout then saving, paused = false, false end
            if not (saving or paused) then return O.Bulk and O.Bulk.card and O.Bulk.card() or nil end
            local d, t = G.counts()
            t = tonumber(t) or 0
            local mode, list = O.libraryChoice()
            local names = (mode == "custom" and type(list) == "table" and #list > 0) and namesOf(list) or _("All Libraries")
            local per = tonumber(G.rate)
            if saving and G.started_at and (G.done or 0) > 0 then per = (os.time() - G.started_at) / G.done end
            local left = per and per > 0 and per * math.max(0, (G.total or 0) - (G.done or 0)) or nil
            local tl = left and G.duration and (" · " .. T(_("about %1 left"), G.duration(left))) or ""
            local function watch()
                pcall(closeEverything)
                UIManager:nextTick(function() if O.Watch then O.Watch.show() end end)
            end
            return {
                head = T(_("Offline · %1"), names),
                line = (paused and T(_("Paused · %1 of %2"), d, t) or T(_("Saving %1 of %2"), d, t)) .. tl,
                frac = t > 0 and (tonumber(d) or 0) / t or 0,
                paused = paused,
                pills = paused and {
                    { text = _("Resume"), fill = true, colour = "green", callback = function()
                        if G.resume then G.resume() else G.build(false) end -- test70: clears paused flag
                        if O.offlineMenuChanged then O.offlineMenuChanged(true) end
                    end },
                    { text = _("Watch"), callback = watch },
                } or {
                    { text = _("Watch"), fill = true, callback = watch },
                    { text = _("Pause"), callback = function()
                        G.stop(true)
                        if O.offlineMenuChanged then O.offlineMenuChanged(true) end
                    end },
                },
            }
        end }
        R.in_bookorbit = off[3]
        off[2].separator = true
        local lib_items = { off[1], off[2],
            { text_func = function()
                    return Genres.updating and _("Genres · Updating…") or _("Genres")
                end,
              -- test66: asked afresh each refresh, so the still-
              -- building status row appears and clears with the rewrite
              sub_item_table_func = function()
                    local out = {}
                    local status = genreStatusRow()
                    if status then out[#out + 1] = status end
                    out[#out + 1] = genres_build
                    out[#out + 1] = genres_rebuild
                    out[#out + 1] = genre_source
                    return out
                end },
            delete_all }
        if Genres.updating then
            lib_items[#lib_items + 1] = genre_card
            lib_items[#lib_items + 1] = { os_spacer = true }
        end
        if Genres.full and (Genres.running or Genres.paused)
                and cfg.offline_library and not cfg.offline_optout then
            lib_items[#lib_items + 1] = save_card
            lib_items[#lib_items + 1] = { os_spacer = true }
        end
        R.offline = lib_items
    end

    -- Shelves
    local return_to = {
        text_func = function()
            local id = cfg.return_shelf
            if not id then return _("Return To: Bookshelf's Choice") end
            return T(_("Return To: %1"), O.shelfLabel(id) or id)
        end,
        help_text = _("Which shelf Bookshelf shows when it opens or when you close a book. Bookshelf's Choice keeps whatever shelf you were on (Bookshelf's own behaviour); pick a shelf to always come back to it."),
        enabled_func = function() return getBookshelf() ~= nil end,
        sub_item_table_func = function()
            local out = { {
                text = _("Bookshelf's Choice (last shelf)"),
                radio = true,
                checked_func = function() return not cfg.return_shelf end,
                callback = function() cfg.return_shelf = false saveConfig() end,
                separator = true,
            } }
            local list = {}
            for _i, t in ipairs(O.shelfList()) do list[#list + 1] = t end
            table.sort(list, function(x, y) return tostring(x.label) < tostring(y.label) end)
            for _i, t in ipairs(list) do
                out[#out + 1] = {
                    text = t.label,
                    radio = true,
                    checked_func = function() return cfg.return_shelf == t.id end,
                    callback = function()
                        cfg.return_shelf = t.id
                        saveConfig()
                        pcall(O.hookReturnShelf)
                    end,
                }
            end
            return out
        end,
    }
    -- 0.2d: touching either tap option is an explicit OrbitShelf
    -- choice, both-off included. Record it (bs_taps_copied) and save
    -- before the write-back, so a later one-time Tweaks copy can
    -- never overwrite it. toggle() already saved the flipped value;
    -- this second save persists the choice flag with it.
    local function bsTapChosen()
        cfg.bs_taps_copied = true
        saveConfig()
        if O.bsTapsWriteBack then pcall(O.bsTapsWriteBack) end
        -- test65 (TK Dec 30): an already-open BookOrbit dashboard
        -- keeps the tap areas it was built with, so turning an
        -- option off here still opened Book Detail from the cover
        -- (or left a tap anywhere doing nothing) until the
        -- dashboard happened to rebuild. Rebuild it now, the same
        -- way the BookOrbit Tweaks rows did when they owned these.
        for _i, e in ipairs(UIManager._window_stack or {}) do
            local w = e.widget
            if type(w) == "table" and type(w.boardItemAction) == "function"
                    and type(w.updateItems) == "function" then
                pcall(w.updateItems, w, nil, true)
            end
        end
    end
    local shelf_sw = not bo and {} or {
        toggle("auto_rewrite_stock", _("Rewrite Stock Series / Authors / Genres"),
            _("Points Bookshelf's own Series, Authors, Genres, Recent and Latest chips at BookOrbit. Off puts the stock chips back."),
            function()
                pcall(applyAutoRewrite)
                local bs = getBookshelf()
                if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
            end, function() return cfg.use_bookorbit and bookOrbitInstalled() end),
        toggle("search_bookorbit", _("Search BookOrbit"),
            _("Bookshelf's search looks in your BookOrbit library instead of the books on the device. Results open like a folder; back returns to where you were. With Wi-Fi off it searches the saved library list (title, author, series, genres). Off by default."),
            nil),
        toggle("use_bookorbit", _("Use BookOrbit In Bookshelf"),
            _("Adds a BookOrbit shelf source to Bookshelf: Library, Recently added, Recently read, Series, Authors, Genres, Queue and Collections, books not on the device included."),
            function()
                if cfg.use_bookorbit then registerSource() else unregisterSource() end
            end, bo_ok),
    }
    -- test63 (TK Dec 30): the two BookOrbit Tweaks tap options;
    -- OrbitShelf is main when installed. test64a: they sit in the
    -- BookOrbit Offline Use submenu (regroup, above), not Bookshelf's.
    -- The rows themselves are unchanged.
    if bo then
        R.bs_taps = {
            toggle("bs_cover_bookpage", _("Cover Opens Book Page"),
                _("In Bookshelf, a tap on a BookOrbit book opens its Book Page instead of the book. The book still opens from the Book Page. Off by default."),
                bsTapChosen,
                function() return cfg.use_bookorbit end),
            toggle("bs_buttons_only", _("Open Book Only From Buttons"),
                _("In Bookshelf, a tap on a BookOrbit book does not open it by accident; only its buttons do. With Cover Opens Book Page also on, a tap still opens the Book Page. Off by default."),
                bsTapChosen,
                function() return cfg.use_bookorbit end),
        }
    end
    if has_bs then
        R.use_shelf = bo and shelf_sw[3] or nil
        R.shelves = sorted(shelf_sw, { return_to })
        R.return_to = return_to
    end

    -- Advanced: second to last, above Help (TK, Nov 22; the patch-pass order)
    local adv_sw = {}
    -- 2.2.7 (TK, mockup m14): the one BookOrbit switch, when BookOrbit is installed
    if bookOrbitInstalled() then
        R.master = {
            text = _("Use BookOrbit"),
            help_text = _("Everything works the same without BookOrbit. Stats and All Time use what's on this Kobo, like offline. Book Page, X-Ray, Glimpse, ShelfSync and Bookshelf don't change.\n\nOff: nothing from BookOrbit shows (its shelves, Sync / Link / Download, the BookOrbit side of Stats / All Time / Your Year, BookOrbit's own cards, these settings) and nothing waits on Wi-Fi for it. What it saved stays on the device; on again, everything is back as you had it."),
            checked_func = function() return cfg.bookorbit_on ~= false end,
            keep_menu_open = true,
            callback = function(tm)
                cfg.bookorbit_on = cfg.bookorbit_on == false
                saveConfig()
                pcall(O.applyBookOrbitSwitch)
                if tm and tm.updateItems then tm:updateItems() end
            end,
        }
    end
    -- 2.2.11 (TK, plan row 89): Translation Diagnostics, its own switch and file
    adv_sw[#adv_sw + 1] = toggle("lang_diag", _("Translation Diagnostics"),
            _("For translators: writes koreader/settings/orbitshelf/logs/translations.log, each line the first time it shows: OK (translated), MISSING (no translation, shown in English), SAME (the same as English), BROKEN (a %1 missing or extra) or CUT (too long for its place), with where it showed. Only OrbitShelf's English lines go in it, never book titles or names. Send it in to get the translation fixed. Turns itself off after 3 days. Off by default."),
            function()
                cfg.lang_diag_since = cfg.lang_diag and os.time() or false
                pcall(O.saveConfig)
                if O.i18n then O.i18n.setDiag(cfg.lang_diag) end
            end)
    adv_sw[#adv_sw + 1] = toggle("diagnostics", _("Diagnostics"),
            _("For troubleshooting: writes what OrbitShelf does (shelf loads, covers, downloads, hero, timings, how long each page takes) to crash.log, tagged \"orbitshelf diag\", for 1 hour after each start or after turning it on. Turns itself off after 3 days. With the Debugging Menu patch, its Logging Time and Stop After change both (for a full-day test). Problems go to crash.log either way. Also logs each BookOrbit look-up for Reading Stats (what was asked, how much came back) and Your Year shelf taps. Off by default."),
            function() if cfg.diagnostics then O.startDiag(true) end end)
    local adv_rest = {}
    if bo then adv_rest[#adv_rest + 1] = cleanUpCacheItem() end
    adv_rest[#adv_rest + 1] = O.languageItem()
    -- 2.2.7 (TK): Get Setup, first (moved from Help › Quick Setup)
    local get_setup = { text = _("Get Setup"), keep_menu_open = true,
        help_text = _("The setup walk-through again: each page shows what a part of OrbitShelf does, with its switches. Nothing changes unless you pick it."),
        callback = function() if O.Setup and O.Setup.show then O.Setup.show() end end }
    regroup(items, R, sorted(adv_sw, adv_rest), get_setup, has_bs, hero_size_rows)
    return items
end
O.menuItems = menuItems

-- 2.2.7 (TK): Use BookOrbit turned on or off: the shelves, the stock chips and the shelf
-- follow at once (nothing saved is touched)
function O.applyBookOrbitSwitch()
    if cfg.use_bookorbit and O.boActive() then pcall(registerSource) else pcall(unregisterSource) end
    pcall(applyAutoRewrite)
    pcall(rebuildShelf)
    if O.Library then O.Library.forget() end
end

-- 2.2.0 (TK, mockup m7): Quick Setup. The main picks in one popup, each showing what you
-- have now; a tap changes it at once (and saves it). Shown once (first start with BookOrbit
-- shelves, or once after updating to 2.2, in place of the What's New note); Help › Quick
-- Setup opens it again. Nothing changes unless you pick it.
function O.quickSetup()
    if not O.Sheet then return false end
    local widget
    local function onOff(key, after)
        return { { _("Off"), function() return not cfg[key] end, function() cfg[key] = false end },
                 { _("On"), function() return cfg[key] and true or false end, function() cfg[key] = true end }, after = after }
    end
    local function refreshShelf()
        local bs = getBookshelf()
        if bs and type(bs._pageCacheClear) == "function" then pcall(bs._pageCacheClear, bs) end
        rebuildShelf()
    end
    local rows = {
        { _("Hold A Book Opens"), _("What holding a book that isn't on this device opens"), {
            { _("Quick Menu"), function() return (cfg.hold_opens or "menu") ~= "page" end, function() cfg.hold_opens = "menu" end },
            { _("Book Page"), function() return cfg.hold_opens == "page" end, function() cfg.hold_opens = "page" end } } },
        { _("Colour"), _("Buttons, popup sections, the Book Page's boxes and Settings in colour"), onOff("pill_colours") },
        { _("Popup Style"), _("The popups' edge"), {
            { _("Standard"), function() return cfg.popup_style ~= "rainbow" and cfg.popup_style ~= "solid" end, function() cfg.popup_style = "standard" end },
            { _("Rainbow"), function() return cfg.popup_style == "rainbow" end, function() cfg.popup_style = "rainbow" end },
            { _("Solid"), function() return cfg.popup_style == "solid" end, function() cfg.popup_style = "solid" end } } },
        { _("Cover Marks"), _("A small mark on covers of books not on this device"), onOff("mark_not_on_device", function()
            if O.Extras and O.Extras.hookNotOnDeviceMark then pcall(O.Extras.hookNotOnDeviceMark) end
            refreshShelf()
        end) },
        { _("Hero Buttons"), _("Download / Open In BookOrbit on the hero, small icons for books on the device"), {
            { _("Off"), function() return not (cfg.hero_pills or cfg.hero_sync) end, function() cfg.hero_pills, cfg.hero_sync = false, false end },
            { _("On"), function() return (cfg.hero_pills or cfg.hero_sync) and true or false end, function() cfg.hero_pills, cfg.hero_sync = true, true end },
            after = rebuildShelf } },
        { _("Footer Critter"), _("Your SimpleUI critter at the bottom of the shelf"), onOff("footer_critter", function()
            pcall(hookFooterCritter)
            rebuildShelf()
        end) },
    }
    local spec
    spec = function()
        local sections = {}
        for i = 1, #rows do
            local r = rows[i]
            local pills = {}
            for j = 1, #r[3] do
                local o = r[3][j]
                pills[#pills + 1] = { text = o[1], pick = true, fill = o[2](), keep = true, colour = "blue", callback = function()
                    if o[2]() then return end
                    o[3]()
                    saveConfig()
                    if r[3].after then pcall(r[3].after) end
                    if widget then widget:rebuild(spec()) end
                end }
            end
            sections[#sections + 1] = { title = r[1], colour = O.Sheet.spaced(i, #rows),
                items = { { kind = "pills", list = pills } } } -- r[2]: what it is (kept short to fit one screen)
        end
        sections[#sections + 1] = { plain = true, items = { { kind = "pills", list = {
            { text = _("Done"), main = true, fill = true, callback = function() end },
        } } } }
        return { title = T(_("OrbitShelf %1"), O.VERSION_SHOWN or O.VERSION or ""),
            subtitle = _("Nothing changes unless you pick it. All in Settings too."),
            cancel = false, sections = sections }
    end
    widget = O.Sheet.show(spec())
    return true
end

-- 2.1.18 (TK): the same menu as a popup over the Book Page (More ▾ › Settings), the way
-- KOReader opens its own top menu
function O.showSettingsMenu()
    -- 2.1.33 (TK, mockup m1): the Settings window; KOReader's menu only if it can't open
    if O.Settings and O.Settings.show then
        local ok, shown = pcall(O.Settings.show, menuItems)
        if ok and shown then return end
        if not ok then O.logger.warn(O.TAG, "settings window:", tostring(shown)) end
    end
    local Screen = require("device").screen
    local CenterContainer = require("ui/widget/container/centercontainer")
    local TouchMenu = require("ui/widget/touchmenu")
    local container = CenterContainer:new{ ignore = "height", dimen = Screen:getSize() }
    local tab = menuItems()
    tab.icon = "appbar.settings"
    tab.text = _("OrbitShelf")
    local menu = TouchMenu:new{ width = Screen:getWidth(), last_index = 1, tab_item_table = { tab }, show_parent = container }
    menu.close_callback = function() UIManager:close(container) end
    container[1] = menu
    UIManager:show(container)
end

-- What's New, once, the first time a BookOrbit shelf shows after the update (not on a
-- new install: only when BookOrbit shelves were already on). 2.0.0: about 2.0, with the
-- regrouped settings' current values (1.3.8's note)
-- 2.1.0: a short note about Reading Stats for anyone who already saw 2.0's
local WHATS_NEW_ID = "2.2.0"
local STATS_NOTE = _("New in 2.2: Reading Stats (Book | Stats | All Time at the top of the Book Page), Your Year, a Settings window, and Look › Colour, Colour Theme, Popup Style and Screen Flashes. Help › What's New has the rest.")
function O.whatsNew()
    if not cfg.use_bookorbit then return end
    -- 2.2.7: Get Setup comes first (and in place of this note)
    if not cfg.setup_walk_seen then return end
    -- 2.2.0: Quick Setup once, in place of the What's New note
    if not cfg.setup_seen then
        cfg.setup_seen, cfg.whats_new_seen = true, WHATS_NEW_ID
        saveConfig()
        UIManager:scheduleIn(1, function() pcall(O.quickSetup) end)
        return
    end
    if cfg.whats_new_seen == WHATS_NEW_ID then return end
    local saw_2_0 = cfg.whats_new_seen == "2.0.0" or cfg.whats_new_seen == "2.1.0"
    cfg.whats_new_seen = WHATS_NEW_ID
    saveConfig()
    if saw_2_0 then
        UIManager:scheduleIn(1, function()
            UIManager:show(require("ui/widget/infomessage"):new{ text = _("OrbitShelf 2.2") .. "\n\n" .. STATS_NOTE })
        end)
        return
    end
    local hero = (cfg.hero_pills or cfg.hero_sync) and _("on") or _("off")
    local close = not cfg.close_only_menu and _("Off") or (cfg.close_menu_side == "left" and _("Left")
        or cfg.close_menu_side == "right" and _("Right") or _("Bookshelf's Side"))
    local nxt = not cfg.next_in_series and _("Off") or (cfg.next_series_mode == "queue" and _("Add To Queue") or _("Ask"))
    local text = _("OrbitShelf 2.0") .. "\n\n"
        .. _("New: the Book Page (hold a book), the Queue (downloads and statuses wait for Wi-Fi), the Up Next shelf, status on covers, Remove Finished Books, and Help at the bottom of Tools › OrbitShelf.") .. "\n\n"
        .. _("Tools › OrbitShelf now has Shelves, Books, Downloads, Look, Offline, Footer, Advanced and Help.") .. "\n\n"
        .. _("Always there now: Add To Collection, Reading Status and Bulk Download / Remove (under More… in a book's menu, and on the Book Page).") .. "\n\n"
        .. _("Single choices now, set from what you had:") .. "\n"
        .. T(_("• Flash: %1"), FLASH_NAMES[flashLevel()]) .. "\n"
        .. T(_("• Hero Buttons: %1"), hero) .. "\n"
        .. T(_("• Close X: %1"), close) .. "\n"
        .. T(_("• Home Button: %1"), cfg.home_button and _("on") or _("Off")) .. "\n"
        .. T(_("• Next Book In Series: %1"), nxt) .. "\n\n"
        .. STATS_NOTE .. "\n\n"
        .. _("Nothing you set was changed.")
    UIManager:scheduleIn(1, function()
        UIManager:show(require("ui/widget/infomessage"):new{ text = text })
    end)
end

-- 2.1.33 (TK): Tools › OrbitShelf opens the Settings window (KOReader's menu closes first)
local function menuItem()
    return {
        text = _("OrbitShelf"),
        callback = function() O.showSettingsMenu() end,
    }
end

-- Registered at load time, the way Screenshot Timer does it: the file manager menu
-- is built once and then kept, so hooking it later (or editing its items after it
-- was sorted) never shows anything.
local function addToolsMenu()
    -- Add-ons (2-tweaks-menu.lua): shared registry.
    local TM = package.loaded.tweaks_mods or {}
    package.loaded.tweaks_mods = TM
    TM.entries = TM.entries or {}
    TM.entries[MENU_ID] = {
        text = _("OrbitShelf"),
        order = 120,
        where = "filemanager",
        group = "Home & Library",
        build = menuItem,
    }

    -- Fallback: Tools, when the Add-ons patch isn't there (or the entry is turned off).
    local function addToOrder()
        local ok, order = pcall(require, "ui/elements/filemanager_menu_order")
        if not ok or type(order) ~= "table" or type(order.tools) ~= "table" then return end
        for _i, v in ipairs(order.tools) do if v == MENU_ID then return end end
        local pos = #order.tools + 1
        for i, v in ipairs(order.tools) do
            if type(v) == "string" and v:find("^%-%-%-") then pos = i break end
        end
        table.insert(order.tools, pos, MENU_ID)
    end
    -- Tools, when the Add-ons patch isn't there (or the entry is turned off there):
    -- the plugin's addToMainMenu (main.lua) calls this
    function O.addMainMenu(menu_items)
        local in_addons = TM.active and (type(TM.shows) ~= "function" or TM.shows(MENU_ID))
        if type(menu_items) == "table" and not in_addons then
            addToOrder()
            local m = menuItem()
            m.sorting_hint = "tools"
            menu_items[MENU_ID] = m
        end
    end
end

pcall(addToolsMenu)


-- shared with the other files
return O
