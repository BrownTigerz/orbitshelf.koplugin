-- OrbitShelf: Save And Watch (2.2.18, TK Dec 6, m55a-c)
--
-- The Offline Library save, watched: a popup with the count, a bar, the time left and
-- the book being saved. Its numbers are drawn again every 10 s with no flash, and the
-- window gets one soft flash every 10% (ghosting; test 28: was the whole screen). Only Hide / Pause / Cancel can be
-- tapped. While it's shown the Kobo doesn't go to sleep by itself (AutoSuspend paused);
-- the 10 s redraw stops when it's hidden, closed or the Kobo sleeps.

local O = require("orbitshelf_core")
local T, UIManager, _ = O.T, O.UIManager, O._

local Watch = {}

local REDRAW_S = 10
local widget, timer, last_tenth, last_sig
-- test65 (TK Dec 30: background start looked stuck; "creating-list
-- window should pop up, then background once list created"):
-- Watch.starting is set by a Save In Background start. When the
-- book list starts creating, the Watch window pops up on its own
-- (startingPop); once the list is created / saving starts it goes
-- back to the background by itself (startingDone). Hide, Cancel or
-- opening Watch yourself clears it, so it never re-pops or hides a
-- window you asked for.
Watch.starting = nil
local starting_shown = false
-- test66 (Bear test65 medium): a startingPop held by sleep is retried
-- on the wake (Watch.onResume, also wired from onOutOfScreenSaver);
-- the retry is bounded and single-flight, never a timer all night
local starting_held = false
local starting_retry, starting_retry_gen = nil, 0
local function stopStartingRetry()
    starting_retry_gen = starting_retry_gen + 1
    if starting_retry then UIManager:unschedule(starting_retry) starting_retry = nil end
end
-- test66: the window is claimed by hand (Save And Watch / Watch):
-- it is no longer a background start's to hide, even if that start
-- popped it and it is already up
function Watch.clearStarting()
    Watch.starting, starting_shown, starting_held = nil, false, false
    stopStartingRetry()
end
local function slog(fmt, ...)
    if O.saveLog then pcall(O.saveLog, fmt, ...) end
end

-- 2.2.18 (TK m74b): also no light standby between taps (AutoStandby) while shown;
-- AutoDim is told the Kobo is in use at each redraw (below), so the light stays up
local standby_held = false
local function keepAwake(on)
    local ok, PluginShare = pcall(require, "pluginshare")
    if ok and type(PluginShare) == "table" then PluginShare.pause_auto_suspend = on or nil end
    if on and not standby_held and UIManager.preventStandby then
        standby_held = true
        pcall(UIManager.preventStandby, UIManager)
    elseif not on and standby_held and UIManager.allowStandby then
        standby_held = false
        pcall(UIManager.allowStandby, UIManager)
    end
end
local function stillInUse()
    pcall(function() UIManager.event_hook:execute("InputEvent") end)
end

local function stopTimer()
    if timer then UIManager:unschedule(timer) end
    timer = nil
end

local function libraryName()
    local ok, name = pcall(function()
        -- 2.2.18: the libraries being saved (the Library)
        local G, names = O.Genres, O.Libs and O.Libs.names and O.Libs.names() or {}
        local libs = G and G.savedLibs and G.savedLibs()
        if libs and #libs > 0 then
            local out = {}
            for i = 1, #libs do out[#out + 1] = names[libs[i]] or tostring(libs[i]) end
            return table.concat(out, " + ")
        end
        local f = O.Libs and O.Libs.folders and O.Libs.folders()
        return f and f[1] and f[1].name
    end)
    return ok and type(name) == "string" and name ~= "" and name or _("BookOrbit")
end

-- seconds left at this session's speed (kept while paused: Genres.rate)
local function secsLeft(G)
    local per = G.rate
    if G.running and G.started_at and (G.done or 0) > 0 then per = (os.time() - G.started_at) / G.done end
    if not per or per <= 0 then return nil end
    return per * math.max(0, (G.total or 0) - (G.done or 0))
end

-- test 46 (TK, Dec 19: wording pass): the tip says what the buttons on screen do
local TIP = _("Your Kobo stays awake with the light on while this is open (auto sleep is paused). Hide: keeps saving in the background and lets the Kobo sleep. Pause: stops for now.")
local TIP_PAUSED = _("Resume: picks up where it stopped. Hide: closes this; saving stays paused.")

local function wifiOff()
    if not O.isWifiOn then return false end
    local ok, on = pcall(O.isWifiOn)
    return ok and not on
end

-- test68 (TK Dec 31 1:01 AM, Bear ruling): paused display
-- derives from live state. Resume restarts listing at once but
-- Genres.paused only cleared after list+scan, so the window kept
-- showing Resume/paused while it worked. Running wins.
local function pausedShown(G)
    return G.paused and not G.running and true or false
end
local function traceDisplay(why, G)
    if O.cfg and O.cfg.diagnostics and O.logger then
        O.logger.info(O.TAG, string.format(
            "diag: watch display (%s): running=%s paused=%s paused_shown=%s listing=%s",
            why, tostring(G.running and true or false),
            tostring(G.paused and true or false),
            tostring(pausedShown(G)), tostring(G.listing and true or false)))
    end
end
local function pills(G)
    -- test 34 (TK): Wi-Fi off while saving: a button to turn it on (not shown when it is on);
    -- the save picks up by itself once it is connected
    if wifiOff() then
        return { kind = "pills", list = {
            { text = _("Turn Wi-Fi On"), keep = true, fill = true, colour = "green", callback = function()
                pcall(function()
                    local NetworkMgr = require("ui/network/manager")
                    if NetworkMgr.turnOnWifiAndWaitForConnection then
                        NetworkMgr:turnOnWifiAndWaitForConnection(function() if O.Genres and O.Genres.onWifi then pcall(O.Genres.onWifi) end end)
                    else
                        NetworkMgr:turnOnWifi()
                    end
                end)
            end },
            { text = _("Hide"), keep = true, callback = function() Watch.hide("Hide button") end },
            { text = _("Cancel"), keep = true, callback = function() Watch.askCancel() end },
        } }
    end
    -- 2.2.18 test 28: paused for memory: a restart frees it, and the save picks up there
    if pausedShown(G) and G.lowmem_paused then
        return { kind = "pills", list = {
            { text = _("Restart KOReader"), keep = true, fill = true, colour = "green", callback = function()
                pcall(function() UIManager:restartKOReader() end)
            end },
            { text = _("Hide"), keep = true, callback = function() Watch.hide("Hide button") end },
            { text = _("Cancel"), keep = true, callback = function() Watch.askCancel() end },
        } }
    end
    return { kind = "pills", list = {
        { text = _("Hide"), keep = true, callback = function() Watch.hide("Hide button") end },
        pausedShown(G) and { text = _("Resume"), keep = true, fill = true, colour = "green", callback = function()
            if G.resume then G.resume() else G.build(false) end -- test70: clears paused flag
            traceDisplay("resume", G)
            Watch.refresh()
            Watch.kick()
        end } or { text = _("Pause"), keep = true, callback = function()
            G.stop(true)
            traceDisplay("pause", G)
            keepAwake(false) -- test 47: paused, the Kobo may dim and sleep
            Watch.refresh()
        end },
        { text = _("Cancel"), keep = true, callback = function() Watch.askCancel() end },
    } }
end

local function spec(G)
    -- 2.2.18 (m74b): the book list first (a big library takes a minute)
    local got, of = nil, nil
    if G.listProgress then got, of = G.listProgress() end
    if got then
        local items = {
            { kind = "bar", frac = (of and of > 0) and math.min(1, got / of) or 0, colour = "green" },
            { kind = "text", text = _("Getting the book list"), size = 22, bold = true },
            { kind = "text", text = of and T(_("%1 of %2 books listed"), got, of) or T(_("%1 books listed"), got) },
            -- test70 Board 214 (TK approved mockup Dec 31): the
            -- background line only when background download was
            -- chosen; Watch/foreground keeps the current wording
            { kind = "text", dim = true, text = (Watch.starting or starting_shown)
                and _("Creating the list first. Background download will start when the list is ready.")
                or _("Saving starts when the list is in") },
            pills(G),
            { kind = "text", text = TIP, size = 11, dim = true },
        }
        return { title = _("Saving Offline Library"), subtitle = libraryName(), modal = true,
            on_close = function() Watch.closed() end,
            sections = { { colour = "green", plain = true, items = items } } }
    end
    local done, total = G.counts()
    local frac = total > 0 and done / total or 0
    local bits = { T(_("%1%"), math.floor(frac * 100)) }
    -- test 31: the last count at once (was a look-up per cover, once a minute); nothing before the first
    local okS, txt = pcall(function() return O.Offline and O.Offline.sizeText and O.Offline.sizeText() end)
    local mb = okS and tonumber(txt)
    if mb and mb > 0 then
        -- covers + details only: the shelf lists under settings/orbitshelf
        -- aren't in this number, so it doesn't claim to be all of it
        bits[#bits + 1] = T(_("%1 MB covers + details"), math.floor(mb + 0.5))
    end
    local items = {
        { kind = "bar", frac = frac, colour = "green" },
        { kind = "text", text = T(_("%1 of %2"), done, total), size = 22, bold = true },
        { kind = "text", text = table.concat(bits, " · ") },
    }
    -- test 20 (TK, m77a/b): how long it has been saving in all (only while saving, across
    -- pauses and restarts) and about how long is left
    local ran, left = G.activeSecs and G.activeSecs() or 0, secsLeft(G)
    local tl
    if G.running then
        tl = left and T(_("%1 so far · about %2 left"), G.duration(ran), G.duration(left))
            or T(_("%1 so far"), G.duration(ran))
    elseif pausedShown(G) and ran > 0 then
        tl = left and T(_("Paused after %1 · about %2 left"), G.duration(ran), G.duration(left))
            or T(_("Paused after %1"), G.duration(ran))
    end
    if tl then items[#items + 1] = { kind = "text", text = tl, bold = true } end
    -- 2.2.18 test 28 (TK): the Kobo's free memory, and what the save is doing about it
    local free = G.memFreeKB and G.memFreeKB()
    if pausedShown(G) and G.lowmem_paused then
        items[#items + 1] = { kind = "text", text = T(_("Paused: the Kobo is low on memory. Restart KOReader to carry on (it picks up from book %1)."), done + 1), bold = true }
    elseif wifiOff() and (G.running or G.paused) then
        items[#items + 1] = { kind = "text", text = _("Wi-Fi is off. Turn it on to carry on."), bold = true, lines = 2 }
    elseif G.running and G.lowmem then
        items[#items + 1] = { kind = "text", text = _("Waiting: the Kobo is low on memory, freeing some up…"), bold = true, lines = 2 }
    elseif G.running and G.now_title then
        items[#items + 1] = { kind = "text", text = T(_("Now: %1"), G.now_title), dim = true, lines = 2 } -- test 32: a fixed slot, the window keeps its size
    elseif pausedShown(G) and not (ran > 0) then -- test 46: else the line above says it
        items[#items + 1] = { kind = "text", text = _("Paused."), dim = true }
    end
    if free then
        items[#items + 1] = { kind = "text", text = T(_("Kobo memory: %1 MB free"), math.floor(free / 1024)), dim = true }
    end
    items[#items + 1] = pills(G)
    items[#items + 1] = { kind = "text", text = pausedShown(G) and TIP_PAUSED or TIP, size = 11, dim = true }
    return {
        title = _("Saving Offline Library"),
        subtitle = libraryName(),
        modal = true, -- only its buttons close it
        on_close = function() Watch.closed() end,
        sections = { { colour = "green", plain = true, items = items } },
    }
end

local FLASH_MIN = 1000 -- test 35: smaller libraries don't flash while saving
local last_flash
-- test 47 (outside audits: paused, low on memory or without Wi-Fi, the window still kept
-- the Kobo lit and awake): awake only while it's actually saving; otherwise the Kobo dims
-- and sleeps as usual, and the window is redrawn when you touch it or the save goes on
local function saving()
    local G = O.Genres
    return G and G.running and not pausedShown(G) and not G.lowmem_paused and not wifiOff()
end
local function tick()
    timer = nil
    if not widget then return end
    if require("device").screen_saver_mode then return end -- asleep: nothing until shown again
    local on = saving()
    keepAwake(on and true or false)
    if on then stillInUse() end
    Watch.refresh()
    local G = O.Genres
    -- test66: a starting window between phases (list in, which-left
    -- scan running) keeps its tick; startingDone/finish/cancel hide it
    if widget and G and (G.running or starting_shown) then -- (paused: no tick; Resume or a tap brings it back)
        timer = tick
        UIManager:scheduleIn(REDRAW_S, timer)
    end
end
function Watch.kick() -- the save started again (Resume): the tick and awake come back
    if widget and not timer then timer = tick UIManager:scheduleIn(1, timer) end
end

function Watch.refresh()
    local G = O.Genres
    if not (widget and G) then return end
    -- done: close and let the usual "Offline Library ready" note say so
    -- test66: except a background start's window between phases
    -- (running drops while the which-left scan runs): only
    -- startingDone / finish / cancel / a quick stop hide that one
    -- 2.2.18 (Bear): hide only at a terminal state. Between
    -- phases (listing, which-left scan, finishing, a build still
    -- alive) a claimed window stays; the test70 silent close hid
    -- it while the list build was between phases.
    local alive = G.listing or G.map_busy or G.building or G._finishing
    if not G.running and not G.paused and not starting_shown then
        if alive then
            if not Watch._alive_logged then
                Watch._alive_logged = true
                slog("watch window kept: build alive (listing=%s map_busy=%s building=%s finishing=%s)",
                    tostring(G.listing and true or false), tostring(G.map_busy and true or false),
                    tostring(G.building and true or false), tostring(G._finishing ~= nil))
            end
            return
        end
        return Watch.hide("terminal: not running, not paused, not building")
    end
    Watch._alive_logged = nil
    -- 2.2.18 test 28: drawn again only when something on it changed (was every 10 s, 0.2-0.5 s
    -- each in TK's log)
    local free = G.memFreeKB and G.memFreeKB()
    -- test65: the creating-list count is part of the signature, so
    -- the popped-up window redraws as the list grows instead of
    -- sitting on its first numbers looking stuck
    local listed, listing_of = nil, nil
    if G.listProgress then listed, listing_of = G.listProgress() end
    local sig = table.concat({ G.done or 0, G.total or 0, tostring(G.running), tostring(pausedShown(G)), tostring(G.lowmem ~= nil),
        tostring(G.lowmem_paused), math.floor((G.activeSecs and G.activeSecs() or 0) / 60), free and math.floor(free / 10240) or 0,
        tostring(wifiOff()), tostring(G.listing), listed or 0, listing_of or 0 }, ":")
    if sig == last_sig then return end
    last_sig = sig
    local wt0 = O.perfNow and O.perfNow() -- test 33
    widget:rebuild(spec(G))
    if wt0 and O.perf then O.perf("watch: redraw (rebuild)", wt0) end
    local tenth = (G.total or 0) > 0 and math.floor((G.done or 0) * 10 / G.total) or 0
    -- test 35 (TK: saving Books, 133 books, flashed again and again; Bulk Books hardly ever):
    -- a 10% step came every few seconds with a small library. The soft flash is for ghosting
    -- that builds up over minutes: at most once a minute, and not under FLASH_MIN books.
    if last_tenth and tenth > last_tenth and (G.total or 0) >= FLASH_MIN
            and os.time() - (last_flash or 0) >= 60 then
        -- ghosting builds up under numbers that keep changing: a soft flash of the window
        -- every 10% (test 28, TK: was the whole screen)
        UIManager:setDirty(widget, "flashui")
        last_flash = os.time()
    end
    last_tenth = tenth
end

-- 2.2.18 (TK): while the Watch window is up it is the progress, so no corner notes
function Watch.isShown() return widget ~= nil end
function Watch.widget() return widget end -- 2.2.18: wake layering identity

function Watch.show(from_starting)
    -- test66: opened by hand (every caller but startingPop): claim
    -- the window, starting_shown included, before the already-up
    -- return -- a later startingDone must not hide a watched window
    if not from_starting then Watch.clearStarting() end
    local G = O.Genres
    if not (G and O.Sheet) or widget then return end
    last_tenth = (G.total or 0) > 0 and math.floor((G.done or 0) * 10 / G.total) or 0
    last_sig = nil
    -- 2.2.18 test 28 (TK): the Settings window closes behind it (one window, nothing redrawn
    -- under it when Watch goes)
    if O.Settings and O.Settings.closeOnSleep then pcall(O.Settings.closeOnSleep) end
    widget = O.Sheet.show(spec(G))
    if O.noteWatchSurface then pcall(O.noteWatchSurface) end -- test68
    keepAwake(saving() and true or false)
    stopTimer()
    timer = tick
    UIManager:scheduleIn(REDRAW_S, timer)
end

function Watch.hide(reason)
    -- 2.2.18 (Bear): every hide names its reason, never silent
    if widget then slog("watch window hidden (%s)", tostring(reason or "no reason given")) end
    if widget then UIManager:close(widget) end
    Watch.closed() -- test 51: don't rely on on_close alone; isShown must clear
end

-- the popup went (Hide, done, closed): back to the background, the Kobo may sleep again
function Watch.closed()
    widget = nil
    if O.clearWatchSurface then pcall(O.clearWatchSurface) end -- test68
    -- test65: Hide/done ends the background-start pop for good
    Watch.starting, starting_shown, starting_held = nil, false, false
    stopStartingRetry()
    stopTimer()
    keepAwake(false)
end

-- test65: the list started creating on a background start: pop the
-- creating-list window up (once; asleep it waits for the wake tick
-- / the next listing step, never over the sleep screen)
function Watch.startingPop()
    if not Watch.starting or widget then return end
    if require("device").screen_saver_mode then
        -- test66: held, not dropped: Watch.onResume retries it on
        -- the wake (bounded, while the sleep screen is still up)
        starting_held = true
        slog("creating-list window held: asleep, retry on wake")
        return
    end
    starting_held = false
    stopStartingRetry()
    slog("creating-list window popped (background start)")
    starting_shown = true
    Watch.show(true)
    if not widget then starting_shown = false end
end

-- test65: list created / saving started / list failed: the popped
-- window goes back to the background. A window you opened yourself
-- (starting_shown false) is never hidden by this.
function Watch.startingDone(why)
    if not Watch.starting and not starting_shown then return end
    Watch.starting, starting_held = nil, false
    stopStartingRetry()
    if starting_shown then
        slog("creating-list window back to background (%s)", tostring(why or "?"))
        Watch.hide("starting done: " .. tostring(why or "?")) -- closed() clears starting_shown
    end
end

-- m55c: Cancel asks what to do with what's saved so far
function Watch.askCancel()
    local G = O.Genres
    local done = G and G.done or 0
    local dlg
    dlg = O.Sheet.show({
        title = _("Stop Saving?"),
        modal = true,
        sections = { { colour = "red", plain = true, items = {
            { kind = "text", text = T(_("%1 books are saved so far."), done) },
            { kind = "pills", list = {
                { text = _("Keep What's Saved"), fill = true, main = true, keep = true, callback = function()
                    UIManager:close(dlg)
                    if G and G.cancelSave then G.cancelSave() elseif G then G.stop(false) end
                    Watch.hide("cancel: keep what's saved")
                end },
                { text = _("Remove It"), keep = true, colour = "red", callback = function()
                    UIManager:close(dlg)
                    if G and G.cancelSave then G.cancelSave() end
                    Watch.hide("cancel: remove it")
                    if O.offlineDelete then O.offlineDelete(true) end
                end },
            } },
        } } },
    })
end

-- sleep: the 10 s redraw stops and the awake/standby hold lets go; waking
-- with the popup still up starts it again
function Watch.onSuspend()
    stopTimer()
    stopStartingRetry() -- test66: the wake re-arms it, if still owed
    keepAwake(false)
    last_sig = nil
end
function Watch.onResume()
    if widget and not timer then
        keepAwake(saving() and true or false)
        timer = tick
        UIManager:scheduleIn(1, timer)
    end
    -- test66 (Bear test65 medium): a creating-list pop held by
    -- sleep retries now; tap-to-exit can keep the sleep screen up
    -- past onResume, so retry for a while, single-flight (the
    -- onOutOfScreenSaver call lands in the same guard). If the
    -- list was created / saving started meanwhile, startingDone
    -- already disarmed it and nothing pops.
    if Watch.starting and not widget and not starting_retry then
        local gen, left = starting_retry_gen, 20
        local try
        try = function()
            if gen ~= starting_retry_gen then return end
            starting_retry = nil
            if not Watch.starting or widget then return end
            if require("device").screen_saver_mode then
                left = left - 1
                if left > 0 then starting_retry = try UIManager:scheduleIn(1.5, try) end
                return
            end
            Watch.startingPop()
        end
        starting_retry = try
        UIManager:scheduleIn(0.5, try)
    end
end
-- low memory: nothing resident but the redraw signature (the window itself
-- is the user's, and stays)
function Watch.forget() last_sig, last_tenth, last_flash = nil, nil, nil end

O.Watch = Watch
return Watch
