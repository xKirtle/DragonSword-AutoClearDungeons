-- AutoClear: an "Auto Clear" button on the Hunt and Raid screens. Once you have beaten a boss on a difficulty
-- yourself a few times, the button starts a single-player run of it that is won for you, and the game pays out as
-- usual. Runs started with the normal buttons are untouched.
--
-- How it works (found with the AutoClearProbe mod, 14 Dec 2026):
--  * Hunts (DPanelDungeonSuppresion) and Raids (DPanelDungeonRaid) share DPanelBossBase; its lobby layer
--    (DLayerBossBase) shows the boss name (TextTitle) and difficulty (TextDifficult). Those two texts are the key
--    clears are counted under (clears.txt next to this Scripts folder).
--  * The button is a second instance of the layer's own DButtonCommon class, added next to ButtonRight. Its clicks
--    arrive through DButtonCommon:OnButtonReleased, which is hooked.
--  * The button calls the panel's OnReleasedSinglePlayButton, the run is marked as auto, and once the boss is in the
--    dungeon each monster is killed with DETUtil.ETMonsterKillInServer(<spawn group>, Monster.HPKill), the call the
--    game's own event scripts use. The boss trigger succeeds, the server emulator rolls the drops and the normal
--    result screen shows. (Monster.DestroyKill removes the boss without a win and soft-locks the run: never use it.)
--  * Retry after an auto-won run auto-clears again (while charges are left). With AUTO_REPEAT the mod presses Retry
--    itself until the hourly cap is reached or F6 is pressed.
--
--  * Skipping (the default; needs the native part, dlls/main.dll): Start skips the run instead of playing it. The
--    native part drives the game's built-in server through the same steps as a played run (enter, loading done,
--    complete, leave) while blocking the game's travel to the dungeon, so the server grants the normal rewards,
--    clear counts and quest progress without a loading screen. It reads the run's dungeon id from the open screen
--    (or uses the id recorded from a run you started yourself). When a run can't be skipped the dialog says why;
--    runs are only ever played (the description above) with PLAY_RUNS = true.
--
-- Keys: F6 stops auto-clearing (the current run and the repeats), F7 shows the status.
-- Console (F10 or ~):  autoclear        status
--                      autoclear list   every boss and difficulty with its clears
--                      autoclear ui     log the lobby's widget layout (for placing the button)

local CONFIG = {
    PLAY_RUNS         = false,
    DISABLED_KEY_OPACITY = 0.5, -- the game fades a disabled button's controller icon to this (seen 15 Dec 2026)  -- false: skip runs (no loading screen; needs the native part). true: play each run
                                -- and win it automatically instead (dungeons: rooms are cleared as you walk in). A
                                -- last resort for when skipping stops working after a game update.
    CLEARS_TO_UNLOCK  = 3,      -- manual wins of a boss on a difficulty before Auto Clear works for it
    MAX_AUTO_PER_HOUR = 10,     -- auto-won runs allowed in any 60 minutes
    AUTO_REPEAT       = false,  -- press Retry by itself after an auto-won run (off: you press Retry, and a Retry
                                -- after an auto-won run is auto-cleared too while charges are left)
    KILL_DELAY_MS     = 3000,   -- wait after the dungeon loads before killing
    RETRY_DELAY_MS    = 8000,   -- time to look at the rewards before Retry
    KILL_TIMEOUT_S    = 120,    -- Hunts / Raids: give up if the boss is not defeated by then (dungeons: no limit)    -- give up if the run is not won by then (keeps trying every 1.5 s until then)
    BUTTON_GAP        = 12,     -- pixels between the Auto Clear button and the button it is placed above
    PAD_KEY           = "Gamepad_LeftThumbstick",    -- controller button that presses Auto Clear (LS / L3);
                                -- "Gamepad_RightThumbstick" for RS / R3 (the Hunt screen already uses R3). Read directly, not through the game's bindings.
    PAD_ICON          = "/Game/Art/UI/InGame/Common/ControlKey/Icon_Pad_L_Push_Sprite.Icon_Pad_L_Push_Sprite",
                                -- the key icon drawn on the button in controller mode (Icon_Pad_R_Push_Sprite for R3)
    PAD_ICON_SCALE    = 0.9,    -- size of the L3 icon next to the game's own key icons (console: autoclear iconscale <n>)
    PAD_ICON_OFFSET_Y = 1,      -- moves the L3 icon down (pixels) to line up with the game's round key icons
    MATCH_SIZE        = false,  -- debug: measure the game's button and force ours to its size
    USE_DIALOG        = true,   -- the button opens a confirm dialog with charges and recharge timers first
    DIALOG_POPUP      = 48,     -- the game's popup type used for it (DENM_PopupPanelType 48 = PublicMultiPurpose)
    PAD_ACTION        = 0,      -- optional: a game UI action for the button instead (EActionInputType; 0 = none).
                                -- On the Hunt screen 102 is Solo (A), 105 Multiplayer (X), 106 the reward list (Y).
    STOP_KEY          = Key.F6,
    STATUS_KEY        = Key.F7,
}

local KILL_TAG = "Monster.HPKill"
local NOTICE_TRANSPARENT = 52   -- DENM_PopupPanelType::NoticeTransparent

-- Wins are kept per dungeon id ("#100001"), the game's own language-independent id, read from the open screen or
-- from the run the game started (native part). Without the native part they fall back to the on-screen
-- "<Kind> | <name> | <difficulty>", which is merged into the id the first time the id is known.
-- names: the on-screen text last seen for each id (for messages); ids: legacy name -> id, only while converting.
local data = { clears = {}, auto = {}, ids = {}, types = {}, names = {} }
local retry_auto = nil  -- when Retry was pressed on an auto-won run (os.clock)
local arm_next = false -- set by the button just before it presses Single Play
local pending = nil    -- { kind, key, armed } from Single Play until we are back in the open world
local run = nil        -- the dungeon run in progress
local hooked = {}
local buttons = {}     -- lobby layer full name -> { widget, panel, kind }
local loading = false  -- a map is loading: the UI must not be touched
local active_entry = nil   -- the button on the Hunt / Raid screen open right now (set by the 500 ms sweep)
local pad_down = false
local set_pad_target       -- defined with the screen sweep
local closing = {}         -- address of a screen the game is closing -> true, until it is really gone
local dialog = nil     -- the open Auto Clear dialog: { popup, name, entry, key }
local hook_dungeon_functions

------------------------------------------------------------------------------------------------------------ utility

local function log(s) print("[AutoClear] " .. s .. "\n") end

-- Timers run on the game thread only. (LoopAsync and ExecuteWithDelay run Lua on a second thread that shares this
-- script's Lua state; over minutes of polling that corrupted the state and crashed the game.)
-- every(ms, fn): calls fn every ms milliseconds until it returns true.
local function every(ms, fn)
    local handle
    handle = LoopInGameThreadWithDelay(ms, function()
        local ok, done = pcall(fn)
        if not ok then log("timer error: " .. tostring(done)) end
        if done and handle then CancelDelayedAction(handle) end
    end)
    return handle
end

local notice_ok = true
local function notice(s)
    log(s)
    if not notice_ok then return end
    local ok, err = pcall(function()
        StaticFindObject("/Script/DS.Default__DCustomUtil"):OpenNoticeString(s, NOTICE_TRANSPARENT)
    end)
    if not ok then notice_ok = false; log("on-screen notices unavailable: " .. tostring(err)) end
end

local function valid(o)
    local ok, r = pcall(function() return o and o:IsValid() and not string.find(o:GetFullName(), "Default__", 1, true) end)
    return ok and r
end

local function text_of(w)
    local s = nil
    pcall(function() s = w:GetText():ToString() end)
    return s
end

local function mod_dir()
    local src = debug.getinfo(1, "S").source:gsub("^@", "")
    return (src:gsub("[/\\]Scripts[/\\]main%.lua$", ""))
end
local DATA_FILE = mod_dir() .. "\\clears.txt"

local function save_data()
    local f = io.open(DATA_FILE, "w")
    if not f then return log("could not write " .. DATA_FILE) end
    f:write("# Manual Solo wins per dungeon id (#id) or, without the native part, per on-screen name.\n")
    f:write("# name: is the boss/dungeon and difficulty last shown for an id; type: the game's start type.\n")
    f:write("# Edit a number with the game closed.\n")
    local keys = {}
    for k in pairs(data.clears) do keys[#keys + 1] = k end
    for k in pairs(data.names) do if not data.clears[k] then keys[#keys + 1] = k end end
    table.sort(keys)
    for _, k in ipairs(keys) do
        if data.clears[k] then f:write(k, "\t", data.clears[k], "\n") end
        if data.names[k] then f:write("name:", k, "\t", data.names[k], "\n") end
        if data.types[k] then f:write("type:", k, "\t", data.types[k], "\n") end
    end
    for _, t in ipairs(data.auto) do f:write("auto\t", t, "\n") end
    f:close()
end

-- The record key for a boss/dungeon and difficulty: "#<dungeon id>" when the id is known, else the on-screen name.
-- With merge (loading the file, counting a win), wins kept under the name (older files, or runs without the native
-- part) move to the id. Without it only the remembered name is updated, in memory: while the selection changes the
-- screen's label and id can briefly disagree, so the UI never moves wins.
local function canon(name, id, merge)
    if not (id and id > 0) then return name end
    local k = "#" .. id
    if not name or name:sub(1, 1) == "#" then return k end
    if not merge then data.names[k] = name; return k end
    local changed = data.names[k] ~= name
    data.names[k] = name
    if data.clears[name] then
        data.clears[k] = (data.clears[k] or 0) + data.clears[name]
        data.clears[name] = nil
        log(string.format("wins for %s moved to dungeon id %d (%d)", name, id, data.clears[k]))
        changed = true
    end
    if data.types[name] then data.types[k] = data.types[k] or data.types[name]; data.types[name] = nil; changed = true end
    if data.ids[name] then data.ids[name] = nil; changed = true end
    if changed then save_data() end
    return k
end

local function label(k) return k and (data.names[k] or k) or "?" end

-- The dungeon id the open screen would start (native part), or nil.
local function screen_id(panel)
    if not (ACN_ScreenId and panel) then return nil end
    local id = 0
    pcall(function() id = ACN_ScreenId(panel:GetAddress()) end)
    return (id and id > 0) and id or nil
end
local function title(k) return (label(k):gsub("^[^|]*|%s*", "")) end   -- without the "Hunt |" part

local function load_data()
    local f = io.open(DATA_FILE, "r")
    if not f then return end
    for line in f:lines() do
        local a, b = line:match("^([^\t]+)\t([^\t]+)$")
        if not a or a:sub(1, 2) == "# " then
        elseif a == "auto" then
            if tonumber(b) then table.insert(data.auto, tonumber(b)) end
        elseif a:sub(1, 3) == "id:" and tonumber(b) then
            data.ids[a:sub(4)] = tonumber(b)
        elseif a:sub(1, 5) == "type:" and tonumber(b) then
            data.types[a:sub(6)] = tonumber(b)
        elseif a:sub(1, 5) == "name:" then
            data.names[a:sub(6)] = b
        elseif tonumber(b) then
            data.clears[a] = tonumber(b)
        end
    end
    f:close()
    -- files from before ids were keys: "id:<name>  <id>" lines say where each name's wins belong
    local old = {}
    for name, id in pairs(data.ids) do old[#old + 1] = { name, id } end
    if #old > 0 then
        local src, dst = io.open(DATA_FILE, "r"), io.open(DATA_FILE .. ".bak", "w")
        if src and dst then dst:write(src:read("a")) end
        if src then src:close() end
        if dst then dst:close() end
        for _, p in ipairs(old) do canon(p[1], p[2], true) end
        log("converted clears.txt to dungeon ids (old file kept as clears.txt.bak)")
    end
end

local function budget()
    local now, keep = os.time(), {}
    for _, t in ipairs(data.auto) do if now - t < 3600 then keep[#keep + 1] = t end end
    data.auto = keep
    return CONFIG.MAX_AUTO_PER_HOUR - #keep, keep[1] and (3600 - (now - keep[1])) or 0
end

local function minutes(s) return math.max(1, math.ceil(s / 60)) end

-- 754 s -> "12:34", 4000 s -> "1:06:40"
local function clock(sec)
    sec = math.max(0, math.floor(sec + 0.5))
    local h, m, s = math.floor(sec / 3600), math.floor(sec % 3600 / 60), sec % 60
    if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
    return string.format("%d:%02d", m, s)
end

local function current_world()
    local name = nil
    pcall(function() name = FindFirstOf("PlayerController"):GetWorld():GetFullName() end)
    return name
end

-- "Hunt | Lopi | Difficulty 3", from what the lobby shows
local function menu_key(panel, kind)
    local title, diff = nil, nil
    pcall(function()
        local layer = panel.LayerLobby
        title, diff = text_of(layer.TextTitle), text_of(layer.TextDifficult)
    end)
    if not title or title == "" then return nil end
    local clean = function(s) return (s or "?"):gsub("[\t\r\n]", " "):gsub("^%s+", ""):gsub("%s+$", "") end
    return kind .. " | " .. clean(title) .. " | " .. clean(diff)
end

-- "Dungeon | Goblin Bandits' Cave | Hard", from the dungeon screen: the selected entry of its list and the checked
-- difficulty tab. (Gold / EXP dungeons have a title and difficulty text like the Hunt screen.)
local DIFFICULTY_NAMES = { "Normal", "Hard", "Very Hard" }   -- the dungeon screen's tabs, by position (its own labels mix languages)
local dungeon_diff = {}   -- dungeon screen -> the difficulty tab last checked (from the tabs' own events)

-- Which difficulty tab is selected: whichever signal the tabs give (logged by dungeon_debug while this is worked out).
local function selected_tab(panel)
    -- only the selected tab shows its difficulty label under it
    local shown = {}
    pcall(function()
        panel.listCanvasBoxDiffText:ForEach(function(i, t)
            local w = t:get()
            local vis = false
            pcall(function() vis = w:IsVisible() and w:GetRenderOpacity() > 0.01 end)
            pcall(function() local p = w:GetParent(); if vis and valid(p) then vis = p:IsVisible() end end)
            if vis then shown[#shown + 1] = i end
        end)
    end)
    if #shown == 1 then return shown[1] end
    return dungeon_diff[panel:GetFullName()]
end

local function dungeon_key(panel)
    local title, diff = nil, nil
    pcall(function() title, diff = text_of(panel.TextTitle), text_of(panel.TextDifficult) end)   -- gold / EXP screen
    if not title or title == "" then
        title, diff = nil, nil
        local lib = StaticFindObject("/Script/UMG.Default__UserObjectListEntryLibrary")
        local iname = nil
        pcall(function() iname = panel.DungeonList:BP_GetSelectedItem():GetFullName() end)
        pcall(function()
            local list = panel.DungeonList:GetDisplayedEntryWidgets()
            if type(list) ~= "table" then return end
            for _, w in ipairs(list) do
                local e = (type(w) == "userdata" and w.get) and w:get() or w
                local sel = false
                pcall(function() sel = lib:IsListItemSelected(e) end)
                if not sel and iname then pcall(function() sel = lib:GetListItemObject(e):GetFullName() == iname end) end
                if sel then title = text_of(e.DungeonTitle) end
            end
        end)
        local i = selected_tab(panel)
        if i then diff = DIFFICULTY_NAMES[i] or ("Difficulty " .. i) end
    end
    if not title or title == "" then return nil end
    local clean = function(s) return (s or "?"):gsub("[\t\r\n]", " "):gsub("^%s+", ""):gsub("%s+$", "") end
    return "Dungeon | " .. clean(title) .. " | " .. clean(diff)
end

-- What the dungeon screen offers, to find where it keeps the selected dungeon (logged when the key cannot be read).
local function dungeon_debug(panel, say)
    say = say or log
    local lib = StaticFindObject("/Script/UMG.Default__UserObjectListEntryLibrary")
    say("dungeon screen: " .. tostring(panel:GetFullName()))
    pcall(function() say("   description: " .. tostring(text_of(panel.DungeonDesc))) end)
    local item = nil
    local ok, err = pcall(function() item = panel.DungeonList:BP_GetSelectedItem() end)
    say("   selected item: " .. (ok and (valid(item) and item:GetFullName() or "none") or ("error " .. tostring(err))))
    ok, err = pcall(function() say("   entry for it: " .. tostring(panel.DungeonList:GetEntryWidgetFromItem(item):GetFullName())) end)
    if not ok then say("   entry for it: error " .. tostring(err)) end
    ok, err = pcall(function()
        local n = 0
        local list = panel.DungeonList:GetDisplayedEntryWidgets()
        say("   entries come back as " .. type(list))
        for i, w in ipairs(list) do
            local e = (type(w) == "userdata" and w.get) and w:get() or w
            n = n + 1
            local sel, obj = "?", "?"
            pcall(function() sel = tostring(lib:IsListItemSelected(e)) end)
            pcall(function() obj = lib:GetListItemObject(e):GetFullName() end)
            say(string.format("   entry %d: %s '%s' selected %s item %s", i, e:GetFName():ToString(), tostring(text_of(e.DungeonTitle)), sel, obj))
        end
        say("   " .. n .. " entries shown")
    end)
    if not ok then say("   entries: error " .. tostring(err)) end
    ok, err = pcall(function()
        panel.listCanvasBoxDiffText:ForEach(function(i, t)
            local w = t:get()
            local v, pv = "?", "?"
            pcall(function() v = tostring(w:IsVisible()) .. "/" .. tostring(w:GetVisibility()) .. "/" .. string.format("%.2f", w:GetRenderOpacity()) end)
            pcall(function() pv = tostring(w:GetParent():IsVisible()) end)
            say(string.format("   difficulty %d: '%s' visible %s, parent %s", i, tostring(text_of(w)), v, pv))
        end)
        say("   selected tab: " .. tostring(selected_tab(panel)))
        local decos = {}
        pcall(function() panel.listCanvasBoxDiffDeco:ForEach(function(i, d) decos[i] = d:get() end) end)
        panel.listCanvasBoxDifficult:ForEach(function(i, tab)
            local t = tab:get()
            local parts = {}
            pcall(function() parts[#parts + 1] = "checked " .. tostring(t.DifficultTab:IsChecked()) end)
            pcall(function() parts[#parts + 1] = "state " .. tostring(t.DifficultTab:GetCheckedState()) end)
            pcall(function() parts[#parts + 1] = "make " .. tostring(t.DifficultTab.bMakeChecked) end)
            pcall(function() parts[#parts + 1] = "index " .. tostring(t.DifficultTab.ToggleIndex) .. "/" .. tostring(t.CheckboxToggleIndex) end)
            pcall(function() parts[#parts + 1] = "select img " .. tostring(t.DiffLock01_Select:GetVisibility()) end)
            pcall(function() parts[#parts + 1] = "lock " .. tostring(t.LockOverlay:GetVisibility()) end)
            pcall(function() parts[#parts + 1] = "deco " .. tostring(decos[i]:GetVisibility()) end)
            pcall(function() local sc = t.DifficultTab.RenderTransform.Scale; parts[#parts + 1] = string.format("scale %.2f", sc.X) end)
            say(string.format("   difficulty tab %d: %s", i, table.concat(parts, ", ")))
        end)
        say("   remembered tab: " .. tostring(dungeon_diff[panel:GetFullName()]))
    end)
    if not ok then say("   difficulties: error " .. tostring(err)) end
end

local function status_text(key)
    local shown = label(key)
    local left, wait = budget()
    local cap = left > 0 and (left .. " auto-clears left this hour") or ("hourly cap reached, next in " .. minutes(wait) .. " min")
    if not key then return "AutoClear: " .. cap .. "." end
    local n = data.clears[key] or 0
    local state = n >= CONFIG.CLEARS_TO_UNLOCK and "Auto Clear unlocked"
        or string.format("%d more win(s) to unlock Auto Clear", CONFIG.CLEARS_TO_UNLOCK - n)
    return string.format("%s: %d win(s), %s; %s.", shown, n, state, cap)
end

---------------------------------------------------------------------------------------------------------- monsters

local function live_monsters()
    local out = {}
    for _, m in ipairs(FindAllOf("DsMonsterCharacter") or {}) do
        pcall(function()
            if not valid(m) or m.bNPCState == true then return end
            out[#out + 1] = { gid = m.SpawnableActorComponent.ExtraInfo.GroupID, uid = m.MonsterUniqueID,
                              name = m:GetFName():ToString() }
        end)
    end
    return out
end

local function find_boss()
    local list = live_monsters()
    for _, e in ipairs(list) do if string.find(e.name, "Boss", 1, true) then return e end end
    return list[1]
end

local function kill_all()
    local util = StaticFindObject("/Script/DS.Default__DETUtil")
    local pc = FindFirstOf("PlayerController")
    if not (util and util:IsValid() and pc and pc:IsValid()) then return end
    local done = {}
    for _, e in ipairs(live_monsters()) do
        if e.gid and e.gid > 0 and not done[e.gid] then
            done[e.gid] = true
            local ok, err = pcall(function() util:ETMonsterKillInServer(pc, e.gid, { TagName = FName(KILL_TAG) }) end)
            if not ok then log("kill failed for group " .. e.gid .. ": " .. tostring(err)) end
        end
    end
end

---------------------------------------------------------------------------------------------------------- the run

local function result_popup()
    local best = nil
    for _, p in ipairs(FindAllOf("DPopupDungeonResult_C") or {}) do if valid(p) then best = p end end
    return best
end

local function stop(reason)
    if pending then pending.armed = false end
    if run then run.armed = false end
    notice("AutoClear stopped" .. (reason and (": " .. reason) or "") .. ".")
end

local function schedule_retry(r)
    ExecuteInGameThreadWithDelay(CONFIG.RETRY_DELAY_MS, function()
        ExecuteInGameThread(function()
            if run ~= r or not (r.armed and pending and pending.armed and CONFIG.AUTO_REPEAT) then return end
            local left, wait = budget()
            if left <= 0 then
                pending.armed = false
                return notice("AutoClear: hourly cap reached, next auto-clear in " .. minutes(wait) .. " min.")
            end
            local p = result_popup()
            if not p then return log("no result screen to retry from") end
            local ok, err = pcall(function() p:OnReleasedRetryButton() end)
            if ok then log("retry (" .. left .. " auto-clears left this hour)") else log("retry failed: " .. tostring(err)) end
        end)
    end)
end

local function start_auto(r)
    r.auto = true
    notice(string.format("AutoClear: winning %s (%d left this hour). F6 stops.", label(r.key), budget()))
    local started = os.time()
    every(1500, function()
        if run ~= r or r.victory or not r.armed then return true end
        if os.time() - started > CONFIG.KILL_TIMEOUT_S then
            notice("AutoClear: the run was not won in time; finish it yourself.")
            return true
        end
        ExecuteInGameThread(function() if run == r and not r.victory and r.armed then kill_all() end end)
        return false
    end)
end

-- Dungeons: monsters only exist once you walk into their room, so defeat each spawn group as it appears, until the
-- final boss's win. Each group once (defeated monsters stay around for a while).
local function start_dungeon(r)
    r.auto = true
    r.killed = {}
    notice(string.format("AutoClear: rooms clear as you enter them; walk to the boss (%d left this hour). F6 stops.", budget()))
    every(1000, function()
        if run ~= r or r.victory or not r.armed then return true end
        ExecuteInGameThread(function()
            if run ~= r or r.victory or not r.armed or loading then return end
            local util = StaticFindObject("/Script/DS.Default__DETUtil")
            local pc = FindFirstOf("PlayerController")
            if not (util and util:IsValid() and pc and pc:IsValid()) then return end
            for _, e in ipairs(live_monsters()) do
                if e.gid and e.gid > 0 and not r.killed[e.gid] then
                    r.killed[e.gid] = true
                    local ok, err = pcall(function() util:ETMonsterKillInServer(pc, e.gid, { TagName = FName(KILL_TAG) }) end)
                    log(ok and ("cleared group " .. e.gid .. " (" .. e.name .. ")") or ("kill failed for group " .. e.gid .. ": " .. tostring(err)))
                end
            end
        end)
        return false
    end)
end

-- Wait for the boss to be in the dungeon, then win the run if it was started with Auto Clear.
local function identify(r, tries)
    if run ~= r or r.boss then return end
    if r.kind == "Dungeon" then
        pcall(hook_dungeon_functions)
        log(string.format("run: %s, %s", label(r.key), r.armed and "Auto Clear" or "played by hand"))
        if not r.armed then return end
        if not r.key or (data.clears[r.key] or 0) < CONFIG.CLEARS_TO_UNLOCK then return stop("this dungeon is not unlocked") end
        local left, wait = budget()
        if left <= 0 then return stop("hourly cap reached, next in " .. minutes(wait) .. " min") end
        r.boss = true
        ExecuteInGameThreadWithDelay(CONFIG.KILL_DELAY_MS, function()
            ExecuteInGameThread(function() if run == r and not r.victory and r.armed then start_dungeon(r) end end)
        end)
        return
    end
    local boss = find_boss()
    if not boss then
        if tries < 30 then
            ExecuteInGameThreadWithDelay(1000, function() ExecuteInGameThread(function() identify(r, tries + 1) end) end)
        else
            log("no boss found in " .. r.map)
        end
        return
    end
    r.boss = boss
    pcall(hook_dungeon_functions)
    log(string.format("run: %s, boss %s (uid %s), %s", label(r.key), boss.name, tostring(boss.uid),
        r.armed and "Auto Clear" or "played by hand"))
    if not r.armed then return end
    if not r.key or (data.clears[r.key] or 0) < CONFIG.CLEARS_TO_UNLOCK then return stop("this boss is not unlocked") end
    local left, wait = budget()
    if left <= 0 then return stop("hourly cap reached, next in " .. minutes(wait) .. " min") end
    ExecuteInGameThreadWithDelay(CONFIG.KILL_DELAY_MS, function()
        ExecuteInGameThread(function() if run == r and not r.victory and r.armed then start_auto(r) end end)
    end)
end

local function on_victory()
    local r = run
    if not r or r.victory then return end
    r.victory = true
    if not r.key then return log("victory in a run not started from a Hunt / Raid / dungeon screen: not counted") end
    if r.auto then
        table.insert(data.auto, os.time())
        save_data()
        log(string.format("auto-won %s (%d left this hour)", label(r.key), budget()))
        schedule_retry(r)
    else
        -- the native part saw the game start this run: count it under the dungeon id the game used
        local k = r.key
        if ACN_LastStart then
            local ok, id, typ = pcall(ACN_LastStart)
            if ok and id and id > 0 then
                k = canon(data.names[r.key] or r.key, id, true)
                if k ~= r.key then log(string.format("%s: dungeon id %d", label(k), id)) end
                if typ and typ > 0 then data.types[k] = typ end
            end
        end
        data.clears[k] = (data.clears[k] or 0) + 1
        save_data()
        if data.clears[k] == CONFIG.CLEARS_TO_UNLOCK then
            notice(label(k) .. ": won " .. data.clears[k] .. " times, Auto Clear unlocked!")
        else
            notice(status_text(k))
        end
    end
end

---------------------------------------------------------------------------------------------------------- hooks

local function hook(path, fn)
    if hooked[path] then return true end
    local ok = pcall(function() RegisterHook(path, fn) end)
    if ok then hooked[path] = true end
    return ok
end

-- The win: the result screen's victory effect, one fixed name for every Hunt and Raid. (Each boss's own win trigger
-- fires too, but finding those meant scanning every object in the game, which froze it for a moment.) A Blueprint
-- function can only be hooked once its class is loaded, so this is retried each run until it takes.
local VICTORY = "/Game/UI/Popup/DPopupDungeonResult.DPopupDungeonResult_C:Fx_UI_Result_Victory01_Event"
hook_dungeon_functions = function()
    if hooked[VICTORY] then return end
    -- load the result screen's class (cheap, once) so its victory event exists before the first win
    pcall(function()
        if not valid(StaticFindObject("/Game/UI/Popup/DPopupDungeonResult.DPopupDungeonResult_C")) then
            LoadAsset("/Game/UI/Popup/DPopupDungeonResult.DPopupDungeonResult_C")
        end
    end)
    if hook(VICTORY, function() on_victory() end) then log("victory hook ready") end
end

local function panel_kind(panel)
    local kind = "Boss"
    pcall(function()
        local c = panel:GetClass():GetFName():ToString()
        if string.find(c, "Raid", 1, true) then kind = "Raid" elseif string.find(c, "Suppres", 1, true) then kind = "Hunt" end
    end)
    return kind
end

hook("/Script/DSClient.DPanelBossBase:OnReleasedSinglePlayButton", function(ctx)
    local panel = ctx:get()
    local kind = panel_kind(panel)
    local retrying = retry_auto and os.clock() - retry_auto < 10
    pending = { kind = kind, key = canon(menu_key(panel, kind), screen_id(panel)), armed = arm_next or retrying or false }
    arm_next, retry_auto = false, nil
    log("single play: " .. label(pending.key) .. (pending.armed and " (Auto Clear)" or ""))
end)
-- Retry on the result screen of an auto-won run: the next run is auto-cleared too (the run's own checks still apply).
for _, path in ipairs({ "/Script/DSClient.DPopupDungeonResult:OnReleasedRetryButton",
                        "/Script/DSClient.DLayerPanelIngameDungeonRetry:OnReleasedRetryButton" }) do
    hook(path, function()
        if run and run.auto and run.armed then
            retry_auto = os.clock()
            if pending then pending.armed = true end
            log("Retry after an auto-won run: Auto Clear again")
        end
    end)
end
hook("/Script/DSClient.DPanelBossBase:OnReleasedMultiPlayButton", function() pending = nil; arm_next = false end)
-- The dungeon screen's difficulty tabs: remember which one was last checked, per screen.
hook("/Script/DSClient.DCheckBox:CheckStateChanged", function(ctx, checked)
    pcall(function()
        if not checked:get() then return end
        local name = ctx:get():GetFullName()
        if not string.find(name, "DifficultTab", 1, true) then return end
        for _, holder in ipairs(FindAllOf("DPanelDungeon_C") or {}) do
            pcall(function()
                if not (valid(holder) and on_screen(holder)) then return end
                holder.listCanvasBoxDifficult:ForEach(function(i, t)
                    if t:get().DifficultTab:GetFullName() == name then
                        dungeon_diff[holder:GetFullName()] = i
                        log("difficulty tab " .. i .. " selected")
                        if ACN_OnSelectionChanged then ACN_OnSelectionChanged() end
                    end
                end)
            end)
        end
    end)
end)
for _, path in ipairs({ "/Script/DSClient.DPanelDungeon:OnReleaseStartButton", "/Script/DSClient.DPanelDungeonAbility:OnReleaseStartButton" }) do
    hook(path, function(ctx)
        local key = nil
        pcall(function() key = canon(dungeon_key(ctx:get()), screen_id(ctx:get())) end)
        local retrying = retry_auto and os.clock() - retry_auto < 10
        pending = { kind = "Dungeon", key = key, armed = arm_next or retrying or false }
        arm_next, retry_auto = false, nil
        log("dungeon start: " .. label(key) .. (pending.armed and " (Auto Clear)" or ""))
    end)
end

-- While a map loads, the menu widgets we keep references to are destroyed. Touching one then crashes the game
-- (pcall cannot catch that), so drop every reference when loading starts and leave the UI alone until it is done.
loading = false
local function forget_ui() buttons = {}; active_entry = nil; pad_down = false; dialog = nil end
pcall(function()
    RegisterLoadMapPreHook(function()
        loading = true
        forget_ui()
    end)
end)

local last_map, last_map_time = nil, 0
RegisterLoadMapPostHook(function()
    loading = true
    forget_ui()
    ExecuteInGameThreadWithDelay(1500, function()
        ExecuteInGameThread(function()
            loading = false
            local world = current_world()
            if not world then return end
            local now = os.clock()
            if world == last_map and now - last_map_time < 5 then return end   -- the hook fires twice per load
            last_map, last_map_time = world, now
            if not string.find(world, "/Maps/Dungeon/", 1, true) then
                run, pending = nil, nil                          -- back in the open world (or the title screen)
                return
            end
            local map = world:match("([^/%.%s]+)%.[^/%.%s]+$") or world
            run = { map = map, key = pending and pending.key, kind = pending and pending.kind, armed = pending and pending.armed or false }
            -- only runs started from a Hunt / Raid / dungeon screen; leave anything else alone
            if not pending then return log("not started from a Hunt / Raid / dungeon screen: not tracked (" .. map .. ")") end
            identify(run, 0)
        end)
    end)
end)

---------------------------------------------------------------------------------------------------------- the button

local function set_label(w, s)
    for _, field in ipairs({ "ContentText", "OnlyText" }) do
        pcall(function() w[field]:SetText(FText(s)) end)
    end
end

-- The game disables Solo Mode / Start while the selected difficulty is locked in the game itself, with its own
-- DButton:SetDisable (a 30% tint; the button stays enabled for the engine). Ours follows the button it sits next to
-- through the same call, so it looks the same, and ignores presses meanwhile. With the native part the copy is made
-- by a hook on the game's SetDisable (ACN_Mirror), the moment the game changes its button; without it the screen
-- check every half second copies it.
local function ref_disabled(entry)
    local off = false
    pcall(function() off = entry.ref.DButton:GetCurrentDisabled() == true end)
    return off
end

local function sync_enabled(entry)
    local off = ref_disabled(entry)
    if entry.disabled == off then return end
    pcall(function() entry.widget.DButton:SetDisable(off) end)
    pcall(function() entry.widget.DUWGKey:SetRenderOpacity(off and CONFIG.DISABLED_KEY_OPACITY or 1.0) end)
    entry.disabled = off
end

local function button_label(key)
    if not key then return "Auto Clear", false end
    local n = data.clears[key] or 0
    if n < CONFIG.CLEARS_TO_UNLOCK then return "Auto Clear", false end   -- dimmed; the dialog says why
    local left = budget()
    return string.format("Auto Clear (%d/%d)", left, CONFIG.MAX_AUTO_PER_HOUR), left > 0
end

local function describe(w)
    local s = "?"
    pcall(function()
        s = w:GetFName():ToString() .. " (" .. w:GetClass():GetFName():ToString() .. ")"
        local slot = w.Slot
        if slot and slot:IsValid() then
            s = s .. " slot " .. slot:GetClass():GetFName():ToString()
            pcall(function()
                local p, z = slot:GetPosition(), slot:GetSize()
                s = s .. string.format(" pos %.0f,%.0f size %.0f,%.0f", p.X, p.Y, z.X, z.Y)
            end)
        end
    end)
    return s
end

-- Log where the layer's buttons sit, to place ours (console: autoclear ui).
local function log_layout(layer, say)
    say = say or log
    for _, name in ipairs({ "ButtonLeft", "ButtonRight" }) do
        pcall(function()
            local b = layer[name]
            say(name .. ": " .. describe(b) .. " text '" .. tostring(text_of(b.ContentText)) .. "' / '" .. tostring(text_of(b.OnlyText)) .. "'")
            local p, depth = b:GetParent(), 0
            while p and p:IsValid() and depth < 4 do
                say("   in " .. describe(p)); p = p:GetParent(); depth = depth + 1
            end
        end)
    end
end

-- A vertical-box slot's layout, to put a widget back the way it was.
local function vslot_copy(slot)
    local t = {}
    pcall(function() local p = slot.Padding; t.pad = { Left = p.Left, Top = p.Top, Right = p.Right, Bottom = p.Bottom } end)
    pcall(function() local z = slot.Size; t.size = { Value = z.Value, SizeRule = z.SizeRule } end)
    pcall(function() t.h = slot.HorizontalAlignment end)
    pcall(function() t.v = slot.VerticalAlignment end)
    return t
end

local function vslot_apply(slot, t, extra_bottom, extra_right)
    if t.pad then
        local pad = { Left = t.pad.Left, Top = t.pad.Top, Right = t.pad.Right + (extra_right or 0), Bottom = t.pad.Bottom + (extra_bottom or 0) }
        pcall(function() slot:SetPadding(pad) end)
    elseif extra_bottom or extra_right then
        pcall(function() slot:SetPadding({ Left = 0, Top = 0, Right = extra_right or 0, Bottom = extra_bottom or 0 }) end)
    end
    if t.size then pcall(function() slot:SetSize(t.size) end) end
    if t.h then pcall(function() slot:SetHorizontalAlignment(t.h) end) end
    if t.v then pcall(function() slot:SetVerticalAlignment(t.v) end) end
end

-- The Solo Mode button sits alone in a SizeBox (SizeBox_2), inside a column (VerticalBox_55) of the lobby's button
-- row. Ours goes in that column, above it, in a SizeBox of the same size. Widgets cannot be inserted at an index, so
-- Solo Mode's box (and anything after it) is taken out, ours added, and they are put back with their old layout.
-- How the Solo button's key icon is drawn (which switcher page, which image), to draw ours the same way.
function log_key_icon(ref, say)
    say = say or log
    pcall(function()
        local k = ref.DUWGKey
        say(string.format("Solo key icon: visible %s, action %s, switcher page %s", tostring(k:IsVisible()),
            tostring(k.ActionInputType), tostring(k.KeySwitcher:GetActiveWidgetIndex())))
        for _, f in ipairs({ "MainPad_Horizon", "MainKey_Horizon", "MainPad_Vertical" }) do
            pcall(function()
                local res = k[f].Brush.ResourceObject
                say("   " .. f .. ": " .. (valid(res) and res:GetFullName() or "none"))
            end)
        end
        pcall(function() say("   image table: " .. k.RichImageTable:GetFullName()) end)
    end)
end

local function wclass(w) local n = "?"; pcall(function() n = w:GetClass():GetFName():ToString() end); return n end

-- The box (vertical or horizontal) our button goes into, and the child of it that holds the reference button.
local function slot_of(ref)
    local w = ref
    for _ = 1, 3 do
        local p = w:GetParent()
        if not valid(p) then break end
        local c = wclass(p)
        if c == "VerticalBox" or c == "HorizontalBox" then return w, p, c == "HorizontalBox" end
        w = p
    end
    error("no vertical or horizontal box above " .. describe(ref))
end

-- Our button's box gets the holder box's sizes, only the ones it has switched on (a stored but inactive height
-- would make ours shorter than the game's button).
function size_box(sb, holder, ref)
    for _, f in ipairs({ "WidthOverride", "HeightOverride", "MinDesiredWidth", "MinDesiredHeight",
                         "MaxDesiredWidth", "MaxDesiredHeight" }) do
        pcall(function() sb["Clear" .. f](sb) end)
    end
    if wclass(holder) == "SizeBox" then
        for _, f in ipairs({ "WidthOverride", "HeightOverride", "MinDesiredWidth", "MinDesiredHeight",
                             "MaxDesiredWidth", "MaxDesiredHeight" }) do
            local on = false
            pcall(function() on = holder["bOverride_" .. f] == true end)
            if on then sb["Set" .. f](sb, holder[f]) end
        end
        pcall(function()
            log(string.format("holder box: width %s %.0f, height %s %.0f", tostring(holder.bOverride_WidthOverride),
                holder.WidthOverride, tostring(holder.bOverride_HeightOverride), holder.HeightOverride))
        end)
    else
        pcall(function() local z = ref:GetDesiredSize(); sb:SetWidthOverride(z.X); sb:SetHeightOverride(z.Y) end)
    end
end

local function place(w, ref, tree)
    local holder, box, horizontal = slot_of(ref)
    local content = w
    local ok, err = pcall(function()
        local sb = StaticConstructObject(StaticFindObject("/Script/UMG.SizeBox"), tree)
        size_box(sb, holder, ref)
        sb:AddChild(w)
        content = sb
    end)
    if not ok then log("no SizeBox for the button (" .. tostring(err) .. "), adding it bare") end
    local idx, count = box:GetChildIndex(holder), box:GetChildrenCount()
    local moved = {}
    for _ = idx, count - 1 do
        local c = box:GetChildAt(idx)
        moved[#moved + 1] = { widget = c, layout = vslot_copy(c.Slot) }
        box:RemoveChildAt(idx)
    end
    local add = function(x) if horizontal then return box:AddChildToHorizontalBox(x) end return box:AddChildToVerticalBox(x) end
    vslot_apply(add(content), moved[1] and moved[1].layout or {}, (not horizontal) and CONFIG.BUTTON_GAP or nil, horizontal and CONFIG.BUTTON_GAP or nil)
    for _, m in ipairs(moved) do vslot_apply(add(m.widget), m.layout) end
    return (horizontal and "left of " or "above ") .. describe(ref) .. " in " .. describe(box) .. ", " .. #moved .. " widget(s) moved"
end

-- Draw the controller key on our button the way the Solo button draws its own: same visibility and switcher page
-- (2 = controller), with the L3 sprite. The game only fills the icon for buttons tied to one of its UI actions.
local pad_sprite = nil
local icon_scale = nil   -- set by  autoclear iconscale <n>, overrides PAD_ICON_SCALE until reload

local function cname(w) local n = "?"; pcall(function() n = w:GetClass():GetFName():ToString() end); return n end

-- The key icon's chain of containers inside a button, from the icon up to the button's root.
local function icon_chain(button)
    local chain, w = {}, button.DUWGKey
    while w and valid(w) and #chain < 10 do chain[#chain + 1] = w; w = w:GetParent() end
    return chain
end

local function chain_text(button)
    local parts = {}
    for _, w in ipairs(icon_chain(button)) do
        local s = w:GetFName():ToString() .. " vis " .. tostring(w:GetVisibility())
        if cname(w) == "WidgetSwitcher" then s = s .. " page " .. tostring(w:GetActiveWidgetIndex()) end
        parts[#parts + 1] = s
    end
    pcall(function() parts[#parts + 1] = "keyswitch page " .. tostring(button.DUWGKey.KeySwitcher:GetActiveWidgetIndex()) end)
    pcall(function()
        local k = button.DUWGKey
        local img = k.MainPad_Horizon
        local res = img.Brush.ResourceObject
        local sz = img.Brush.ImageSize
        parts[#parts + 1] = string.format("Pad_Horizon vis %s, image vis %s opacity %s, size %.0fx%.0f, %s",
            tostring(k.Pad_Horizon:GetVisibility()), tostring(img:GetVisibility()), tostring(img:GetRenderOpacity()),
            sz.X, sz.Y, valid(res) and res:GetFName():ToString() or "no image")
    end)
    pcall(function() parts[#parts + 1] = "switcher page " .. tostring(button.WidgetSwitcher:GetActiveWidgetIndex()) end)
    return table.concat(parts, " < ")
end

-- Make our button show its key icon exactly when and how the Solo button shows its own: copy the visibility and
-- switcher pages along the icon's chain of containers, the button's switcher and decorations, and put the L3 sprite
-- in. The game only manages the icon for buttons tied to one of its UI actions, which ours is not.
local function sync_icon(entry)
    local ours, theirs = entry.widget, entry.ref
    local tk = theirs.DUWGKey
    local mode = tostring(tk.KeySwitcher:GetActiveWidgetIndex()) .. "/" .. tostring(tk:GetVisibility())
    if mode ~= entry.mode then
        entry.mode = mode
        entry.sized = false   -- re-size in the new mode (the R3 icon to copy shows only with a controller)
        log("key icon mode " .. mode .. "\n   Solo:       " .. chain_text(theirs))
    end
    if not valid(pad_sprite) then
        pad_sprite = StaticFindObject(CONFIG.PAD_ICON)
        if not valid(pad_sprite) then pcall(function() pad_sprite = LoadAsset(CONFIG.PAD_ICON) end) end
    end
    local oc, tc = icon_chain(ours), icon_chain(theirs)
    for i = 1, math.min(#oc, #tc) do
        local o, t = oc[i], tc[i]
        if o:GetVisibility() ~= t:GetVisibility() then o:SetVisibility(t:GetVisibility()) end
        if cname(t) == "WidgetSwitcher" and o:GetActiveWidgetIndex() ~= t:GetActiveWidgetIndex() then
            o:SetActiveWidgetIndex(t:GetActiveWidgetIndex())
        end
    end
    local ok_, tkp = ours.DUWGKey, tk.KeySwitcher:GetActiveWidgetIndex()
    if ok_.KeySwitcher:GetActiveWidgetIndex() ~= tkp then ok_.KeySwitcher:SetActiveWidgetIndex(tkp) end
    pcall(function()
        if ours.WidgetSwitcher:GetActiveWidgetIndex() ~= theirs.WidgetSwitcher:GetActiveWidgetIndex() then
            ours.WidgetSwitcher:SetActiveWidgetIndex(theirs.WidgetSwitcher:GetActiveWidgetIndex())
        end
    end)
    -- the left decoration sits behind the key icon: the game's round icons cover it, our L3 icon does not, so hide it
    -- while a key icon shows
    local key_shown = false
    pcall(function() key_shown = tk:IsVisible() and tk.KeySwitcher:GetActiveWidgetIndex() == 2 end)
    for _, f in ipairs({ "DecoImage01", "DecoImage02" }) do
        pcall(function()
            local want = theirs[f]:GetVisibility()
            if f == "DecoImage01" and key_shown and valid(pad_sprite) then want = 2 end   -- Hidden
            if ours[f]:GetVisibility() ~= want then ours[f]:SetVisibility(want) end
        end)
    end
    -- inside the key icon: the same parts shown as in Solo's, and the same image settings (size, tint) with our sprite
    for _, f in ipairs({ "ScaleBox_Root", "Pad_Horizon", "MainPad_Horizon", "Pad_Vertical", "MainPad_Vertical",
                         "Key_Horizon", "MainKey_Horizon", "Key_Vertical", "MainKey_Vertical" }) do
        pcall(function() if ok_[f]:GetVisibility() ~= tk[f]:GetVisibility() then ok_[f]:SetVisibility(tk[f]:GetVisibility()) end end)
        pcall(function() ok_[f]:SetRenderOpacity(tk[f]:GetRenderOpacity()) end)
    end
    if valid(pad_sprite) then
        for _, f in ipairs({ "MainPad_Horizon", "MainPad_Vertical" }) do
            local cur = nil
            pcall(function() cur = ok_[f].Brush.ResourceObject end)
            if not (valid(cur) and cur:GetFullName() == pad_sprite:GetFullName()) or not entry.sized then
                local bok, berr = pcall(function()
                    ok_[f]:SetBrush(tk[f].Brush)
                    ok_[f]:SetBrushResourceObject(pad_sprite)
                    ok_[f]:SetColorAndOpacity(tk[f].ColorAndOpacity)
                    local sc = icon_scale or CONFIG.PAD_ICON_SCALE
                    ok_[f]:SetRenderScale({ X = sc, Y = sc })
                    ok_[f]:SetRenderTranslation({ X = 0, Y = CONFIG.PAD_ICON_OFFSET_Y })   -- the sprite's art sits high
                    if f == "MainPad_Horizon" then
                        local z = ok_[f].Brush.ImageSize
                        log(string.format("L3 icon: size %.0fx%.0f, scale %.2f", z.X, z.Y, sc))
                    end
                end)
                if not bok then log("icon brush " .. f .. ": " .. tostring(berr)) end
            end
        end
        for _, f in ipairs({ "PadPlus_Horizon", "CombinePad_Horizon", "PadPlus_Vertical", "CombinePad_Vertical" }) do
            pcall(function() if ok_[f]:GetVisibility() ~= 1 then ok_[f]:SetVisibility(1) end end)
        end
    end
    if valid(pad_sprite) then entry.sized = true end
    if entry.logged_mode ~= entry.mode then
        entry.logged_mode = entry.mode
        log("   Auto Clear: " .. chain_text(ours))
    end
end

-- Give our button's box the size the reference button actually has on screen (the layout's own numbers can differ
-- from what it ends up drawn at). Checked until it matches, then left alone.
local function match_size(entry)
    if entry.size_ok then return end
    if not entry.size_started then entry.size_started = true; log("button size check started") end
    local lib = StaticFindObject("/Script/UMG.Default__SlateBlueprintLibrary")
    if not valid(lib) then pcall(function() lib = StaticFindObject("/Script/UMG.SlateBlueprintLibrary"):GetCDO() end) end
    local box = entry.widget:GetParent()
    if not (valid(box) and wclass(box) == "SizeBox") then
        entry.size_ok = true
        return log("button size check skipped: holder " .. (valid(box) and wclass(box) or "none"))
    end
    -- drawn size if the layout library is there, else the size the widget asks for
    local measure = valid(lib) and function(w) return lib:GetLocalSize(w:GetCachedGeometry()) end
                                or function(w) return w:GetDesiredSize() end
    if not entry.size_how then entry.size_how = true; log("button size check: using " .. (valid(lib) and "drawn size" or "desired size")) end
    local want = measure(entry.ref)
    local have = measure(entry.widget)
    if want.X < 1 or want.Y < 1 or have.X < 1 then                  -- not laid out yet
        entry.size_waits = (entry.size_waits or 0) + 1
        if entry.size_waits == 6 then log(string.format("button size check: still 0 (game %.0fx%.0f, ours %.0fx%.0f)", want.X, want.Y, have.X, have.Y)) end
        return
    end
    if not entry.size_logged then
        entry.size_logged = true
        local function info(w)
            local t = string.format("%.0fx%.0f", measure(w).X, measure(w).Y)
            pcall(function() local r = w.RenderTransform; t = t .. string.format(" scale %.3f,%.3f shift %.1f,%.1f", r.Scale.X, r.Scale.Y, r.Translation.X, r.Translation.Y) end)
            pcall(function() local p = w.Slot.Padding; t = t .. string.format(" pad %.0f/%.0f/%.0f/%.0f", p.Left, p.Top, p.Right, p.Bottom) end)
            pcall(function() t = t .. " in " .. wclass(w:GetParent()) .. " " .. string.format("%.0fx%.0f", w:GetParent().WidthOverride, w:GetParent().HeightOverride) end)
            for _, f in ipairs({ "SizeBox", "DButton" }) do
                pcall(function()
                    local c = w[f]; local r = c.RenderTransform
                    t = t .. string.format(" | %s %.0fx%.0f scale %.3f", f, measure(c).X, measure(c).Y, r.Scale.Y)
                end)
            end
            return t
        end
        log("game's button: " .. info(entry.ref))
        log("our button:    " .. info(entry.widget))
    end
    if math.abs(want.X - have.X) < 1 and math.abs(want.Y - have.Y) < 1 then
        entry.size_ok = true
        return log(string.format("button size check: both %.0fx%.0f", want.X, want.Y))
    end
    box:SetWidthOverride(want.X)
    box:SetHeightOverride(want.Y)
    entry.size_tries = (entry.size_tries or 0) + 1
    log(string.format("button size %.0fx%.0f -> %.0fx%.0f (as the game's button)", have.X, have.Y, want.X, want.Y))
    if entry.size_tries >= 3 then entry.size_ok = true end
end

-- Auto Clear buttons already in the screen's layout (the screen survives being hidden, e.g. while picking a team,
-- and we drop our references meanwhile): keep the first, remove any extras, and return it to reuse.
local function find_existing(ref)
    local holder, column = slot_of(ref)
    local found, i = nil, 0
    while i < column:GetChildrenCount() do
        local c = column:GetChildAt(i)
        local ours = nil
        if valid(c) and c:GetFullName() ~= holder:GetFullName() then
            pcall(function()
                local inner = (cname(c) == "SizeBox") and c:GetChildAt(0) or c
                if valid(inner) and inner:GetFullName() ~= ref:GetFullName()
                    and inner:GetClass():GetFullName() == ref:GetClass():GetFullName() then ours = inner end
            end)
        end
        if ours and not found then
            found = ours; i = i + 1
        elseif ours then
            column:RemoveChildAt(i)
            log("removed a duplicate Auto Clear button")
        else
            i = i + 1
        end
    end
    return found
end

-- The screens that get a button: where the start button is, how to read what is selected, how to start it.
local SCREENS = {
    { cls = "DPanelDungeonSuppresion_C", kind = "Hunt", layer = function(p) return p.LayerLobby end,
      ref = function(p) return p.LayerLobby.ButtonRight end, key = function(p) return menu_key(p, "Hunt") end,
      start = function(p) p:OnReleasedSinglePlayButton() end },
    { cls = "DPanelDungeonRaid_C", kind = "Raid", layer = function(p) return p.LayerLobby end,
      ref = function(p) return p.LayerLobby.ButtonRight end, key = function(p) return menu_key(p, "Raid") end,
      start = function(p) p:OnReleasedSinglePlayButton() end },
    { cls = "DPanelDungeon_C", kind = "Dungeon", layer = function(p) return p end,
      ref = function(p) return p.DButton_Start end, key = dungeon_key,
      start = function(p) p:OnReleaseStartButton() end },
    { cls = "DPanelDungeonAbility_C", kind = "Dungeon", layer = function(p) return p end,
      ref = function(p) return p.BtnStart end, key = dungeon_key,
      start = function(p) p:OnReleaseStartButton() end },
}

local function ensure_button(panel, screen)
    local kind = screen.kind
    local layer = screen.layer(panel)
    if not valid(layer) then return end
    local lname = layer:GetFullName()
    local entry = buttons[lname]
    if not (entry and valid(entry.widget)) then
        local ref = screen.ref(panel)
        if not valid(ref) then return end
        local eok, existing = pcall(find_existing, ref)
        if not eok then log("looking for an existing button: " .. tostring(existing)); existing = nil end
        if valid(existing) then
            pcall(function()
                local sb, holder = existing:GetParent(), slot_of(ref)
                if wclass(sb) == "SizeBox" then size_box(sb, holder, ref) end
            end)
            entry = { widget = existing, panel = panel, kind = kind, ref = ref, screen = screen }
            buttons[lname] = entry
        end
    end
    if not (entry and valid(entry.widget)) then
        local ref = screen.ref(panel)
        local pc = FindFirstOf("PlayerController")
        local wbl = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
        local w = wbl:Create(pc, ref:GetClass(), pc)
        if not valid(w) then return log("could not create the button") end
        pcall(function() w.ButtonActionInputType = CONFIG.PAD_ACTION end)
        local ok, where = pcall(place, w, ref, layer.WidgetTree)
        if not ok then return log("could not place the button: " .. tostring(where)) end
        log("button added to " .. kind .. " screen (" .. tostring(where) .. ")")
        log_key_icon(ref)
        if kind == "Dungeon" then
            local k = screen.key(panel)
            log("dungeon screen shows: " .. tostring(k))
            if not k then pcall(dungeon_debug, panel) end
        end
        entry = { widget = w, panel = panel, kind = kind, ref = ref, screen = screen }
        buttons[lname] = entry
    end
    entry.panel = panel
    -- link our button to the game's once (new buttons, and ones found again after a reload)
    if not entry.linked then
        entry.linked = true
        if ACN_Mirror then
            local ok, on = pcall(function()
                return ACN_Mirror(entry.ref.DButton:GetAddress(), entry.widget.DButton:GetAddress(), entry.widget.DUWGKey:GetAddress())
            end)
            entry.mirrored = ok and on
            if not ok then log("could not link the button's disabled state: " .. tostring(on)) end
        end
        sync_enabled(entry)
    end
    local iok, ierr = pcall(sync_icon, entry)
    if not iok and not entry.icon_err then entry.icon_err = true; log("controller icon: " .. tostring(ierr)) end
    local text, usable = button_label(canon(screen.key(panel), screen_id(panel)))
    if entry.text ~= text or text_of(entry.widget.OnlyText) ~= text then   -- the widget can reset its own text
        set_label(entry.widget, text)
        pcall(function() entry.widget:SetRenderOpacity(1.0) end)   -- always looks clickable: the dialog explains a locked or empty one
        entry.text = text
    end
    if not entry.mirrored then sync_enabled(entry) end
    return entry
end

---------------------------------------------------------------------------------------------------------- dialog

-- The confirm dialog: the game's own generic popup (opened through its popup system, so mouse and controller work
-- as in any of its dialogs), retitled, with our text and the hourly charges, refreshed every half second.

-- Skipping needs the native part and the run's dungeon id: read from the open screen, or recorded when you started
-- the run yourself. Start types 3 and 4 are the game's single-player ones; Hunts and dungeons start with 4, other
-- content needs a run started by hand first so its start type is known.
local function native_ready()
    if CONFIG.PLAY_RUNS or not (ACN_Ready and ACN_Skip) then return false end
    local ok, ready = pcall(ACN_Ready)
    return ok and ready
end

-- id, start type (nil, reason when the run can't be skipped)
local function skip_target(entry, key)
    if not native_ready() then return nil, "native" end
    local id = entry and valid(entry.panel) and screen_id(entry.panel) or nil
    local recorded = key and key:sub(1, 1) == "#" and tonumber(key:sub(2)) or nil
    if id and recorded and id ~= recorded then
        log(string.format("%s: screen says dungeon id %d, the button %d; using the screen's", label(key), id, recorded))
    end
    id = id or recorded
    if not id then return nil, "id" end
    local k = "#" .. id
    local t = data.types[k]
    local kind = label(k):match("^(%a+)") or label(key):match("^(%a+)")
    if not t and (kind == "Hunt" or kind == "Dungeon") then t = 4 end
    if t ~= 3 and t ~= 4 then return nil, "id" end
    return id, t
end

-- The game's own "items received" popup (DENM_PopupPanelType 23 = ItemNotice, widget DPopupItemNotice), filled by
-- the native part with the items the skipped run gave. (Type 22, ItemReward, has no widget in this game.)
local REWARD_POPUP = 23
local function find_reward_popup()
    local popup = nil
    for _, cls in ipairs({ "DPopupItemNotice_C", "DPopupItemNotice" }) do
        for _, obj in ipairs(FindAllOf(cls) or {}) do
            pcall(function() if valid(obj) and obj:IsVisible() then popup = obj end end)
        end
        if popup then break end
    end
    return popup
end

-- The game creates the popup a frame or two after it is asked to, so look for it a few times and fill it once found.
local function show_reward_popup(key, left)
    if not ACN_ShowRewards then return false end
    local ok, err = pcall(function()
        StaticFindObject("/Script/DS.Default__DCustomUtil"):OpenNoticeString("Auto Clear", REWARD_POPUP)
    end)
    if not ok then log("could not open the reward popup: " .. tostring(err)); return false end
    local text = string.format("%s cleared (%d charges left)", title(key), left)
    local done = false
    local function try(final)
        if done or loading then return end
        local popup = find_reward_popup()
        if not popup then
            if final then
                done = true
                log("the reward popup did not appear")
                notice("Auto Clear: " .. text .. ". Rewards added.")
            end
            return
        end
        done = true
        local shown, err2 = false, nil
        local ok2 = pcall(function() shown = ACN_ShowRewards(popup:GetAddress(), "Auto Clear", text) end)
        log("reward popup " .. ((ok2 and shown) and "filled" or ("could not be filled " .. tostring(err2))))
    end
    try(false)
    for i, ms in ipairs({ 16, 50, 100, 200, 400, 700 }) do
        ExecuteInGameThreadWithDelay(ms, function() try(i == 6) end)
    end
    return true
end

local SKIP_STEPS = { [1] = "entering", [2] = "loading", [3] = "completing", [-1] = "starting" }

local function skip_run(key, id)
    log(string.format("skip: %s (dungeon id %d)", label(key), id))
    local ok, code, stage = pcall(ACN_Skip, id)
    local blocked = ""
    pcall(function() blocked = ACN_Blocked() end)
    log("skip: result " .. tostring(code) .. " at step " .. tostring(stage) .. "; blocked: " .. blocked)
    if not ok then return notice("AutoClear: skipping failed (" .. tostring(code) .. ")") end
    if code ~= 0 then
        return notice(string.format("AutoClear: the game refused the run while %s (error %d).", SKIP_STEPS[stage] or "skipping", code))
    end
    table.insert(data.auto, os.time())
    save_data()
    local count, list = 0, ""
    pcall(function() count, list = ACN_Rewards() end)
    log(string.format("skip: %d reward(s): %s", count or 0, tostring(list)))
    if not (count and count > 0 and show_reward_popup(key, budget())) then
        notice(string.format("Auto Clear: %s cleared. Rewards added (%d charges left).", title(key), budget()))
    end
end

local function start_run(entry)
    local left = budget()
    if left <= 0 then return notice("AutoClear: no charges left.") end
    local key = nil
    pcall(function() key = canon(entry.screen.key(entry.panel), screen_id(entry.panel)) end)
    if not CONFIG.PLAY_RUNS then
        local id, why = skip_target(entry, key)
        if id then return skip_run(key, id) end
        return notice(why == "native" and "AutoClear: can't skip runs, the native part did not load (see the README)."
            or "AutoClear: can't skip this run yet: win it once in Solo Mode.")
    end
    arm_next = true
    local ok, err = pcall(function() entry.screen.start(entry.panel) end)
    if not ok then arm_next = false; notice("AutoClear: could not start the run (" .. tostring(err) .. ")") end
end

local function dialog_text(key, entry)
    local left = budget()
    local now = os.time()
    local lines = {}
    lines[#lines + 1] = title(key)
    lines[#lines + 1] = ""
    local n = data.clears[key] or 0
    if n < CONFIG.CLEARS_TO_UNLOCK then
        local what = (label(key):match("^(%a+)") or "boss"):lower()
        local more = CONFIG.CLEARS_TO_UNLOCK - n
        lines[#lines + 1] = string.format("Defeat this %s %d more %s in Solo Mode", what, more, more == 1 and "time" or "times")
        lines[#lines + 1] = "to unlock Auto Clear."
        lines[#lines + 1] = ""
        lines[#lines + 1] = string.format("Wins: %d / %d", n, CONFIG.CLEARS_TO_UNLOCK)
        return table.concat(lines, "\n"), left, true
    end
    lines[#lines + 1] = string.format("Charges: %d / %d", left, CONFIG.MAX_AUTO_PER_HOUR)
    if not CONFIG.PLAY_RUNS then
        local id, why = skip_target(entry, key)
        if not id then
            lines[#lines + 1] = ""
            if why == "native" then
                lines[#lines + 1] = "Can't skip runs: the mod's native part did not load."
                lines[#lines + 1] = "Set PLAY_RUNS = true in the mod to play runs instead."
            else
                lines[#lines + 1] = "Can't skip this run yet: win it once in Solo Mode."
            end
            return table.concat(lines, "\n"), left, true
        end
    end
    if left < CONFIG.MAX_AUTO_PER_HOUR and #data.auto > 0 then
        local oldest, newest = data.auto[1], data.auto[1]
        for _, t in ipairs(data.auto) do oldest = math.min(oldest, t); newest = math.max(newest, t) end
        lines[#lines + 1] = "Next charge in " .. clock(3600 - (now - oldest))
        lines[#lines + 1] = "All charges back in " .. clock(3600 - (now - newest))
    end
    return table.concat(lines, "\n"), left, false
end

local function ftext(s) return FText(s) end

local DIALOG_CLASSES = { "DPublicPopup_DefVertical_C" }   -- the widget the game uses for popup type 48
-- The dialogs of that kind on screen right now.
local function find_dialog_popups()
    local list = {}
    for _, cls in ipairs(DIALOG_CLASSES) do
        for _, obj in ipairs(FindAllOf(cls) or {}) do
            local hit = false
            pcall(function() hit = valid(obj) and obj:IsVisible() end)
            if hit then list[#list + 1] = obj end
        end
    end
    return list
end

local function fill_popup(p, text, label)
    pcall(function() p.TitleText:SetText(ftext("Auto Clear")) end)
    pcall(function() p.DescriptionText:SetText(ftext(text)) end)
    pcall(function() if text_of(p.Button_Confirm.OnlyText) ~= label then set_label(p.Button_Confirm, label) end end)
    pcall(function() if text_of(p.Button_Cancel.OnlyText) ~= "Cancel" then set_label(p.Button_Cancel, "Cancel") end end)
    pcall(function() local v = p.Button_Cancel:GetVisibility(); if v == 1 or v == 2 then p.Button_Cancel:SetVisibility(4) end end)
    pcall(function() if p.CheckBoxPanel:GetVisibility() ~= 1 then p.CheckBoxPanel:SetVisibility(1) end end)
end

-- Our text on our dialog, if the game has changed it; false once the dialog is gone. Only ever touches the one
-- dialog found when it opened: touching a dialog the game is tearing down crashes the game.
local function dialog_refresh(d)
    if d.addr then
        -- native dialog: the DLL holds it; only send text that changed (its timers tick once a second)
        local text, left, locked = dialog_text(d.key, d.entry)
        d.locked = locked
        local label = (left > 0 and not locked) and "Start" or "OK"
        if text == d.text and label == d.label then
            return ACN_DialogOpen()
        end
        d.text, d.label = text, label
        return ACN_UpdateDialog(text, label)
    end
    local p = d.popup
    local alive = false
    pcall(function() alive = valid(p) and p:IsVisible() end)
    if not alive then return false end
    local text, left, locked = dialog_text(d.key, d.entry)
    d.locked = locked
    local label = (left > 0 and not locked) and "Start" or "OK"
    local shown, button = text_of(p.DescriptionText), nil
    pcall(function() button = text_of(p.Button_Confirm.OnlyText) end)
    if shown ~= text or button ~= label then fill_popup(p, text, label) end
    return true
end

local function open_dialog(entry, key)
    log(string.format("dialog for %s (%s)", label(key), key))
    local text, left, locked = dialog_text(key, entry)
    local function fallback(why)
        log(why)
        if locked then return notice("AutoClear: " .. text:gsub("\n+", " ")) end
        start_run(entry)
    end
    -- With the native part the game's own setup fills the dialog as it opens: nothing to find, retry or overwrite.
    if ACN_OpenDialog then
        local label = (left > 0 and not locked) and "Start" or "OK"
        local ok, addr = pcall(ACN_OpenDialog, "Auto Clear", text, label, "Cancel")
        if ok and addr and addr ~= 0 then
            dialog = { addr = addr, entry = entry, key = key, text = text, label = label, locked = locked }
            return log("dialog opened")
        end
        log("native dialog did not open (" .. tostring(addr) .. "), using the Lua one")
    end
    -- one at a time: while a dialog is still on screen (or closing), ignore the button
    if #find_dialog_popups() > 0 then return log("a dialog is still on screen") end
    local ok, err = pcall(function()
        StaticFindObject("/Script/DS.Default__DCustomUtil"):OpenNoticeString(text, CONFIG.DIALOG_POPUP)
    end)
    if not ok then return fallback("could not open the dialog (" .. tostring(err) .. ")") end
    -- Fill it in the same frame it opens, so its own placeholder text is never drawn; then check a few more times
    -- while it opens, in case the game sets its text again.
    local p = find_dialog_popups()[1]
    if not p then return fallback("the dialog did not appear") end
    local d = { popup = p, name = p:GetFullName(), entry = entry, key = key }
    dialog = d
    dialog_refresh(d)
    log("dialog opened")
    for _, ms in ipairs({ 30, 100, 250, 500 }) do
        ExecuteInGameThreadWithDelay(ms, function()
            ExecuteInGameThread(function()
                if dialog ~= d or loading then return end
                if not dialog_refresh(d) then dialog = nil end
            end)
        end)
    end
end

-- A plain message in the same dialog (OK closes it), for feedback the small notice would not show on every screen.
local function open_message(text)
    if ACN_OpenDialog then
        local ok, addr = pcall(ACN_OpenDialog, "Auto Clear", text, "OK", "")
        if ok and addr and addr ~= 0 then return end
    end
    if #find_dialog_popups() > 0 then return end
    local ok = pcall(function() StaticFindObject("/Script/DS.Default__DCustomUtil"):OpenNoticeString(text, CONFIG.DIALOG_POPUP) end)
    local p = ok and find_dialog_popups()[1] or nil
    if not p then return notice(text) end
    fill_popup(p, text, "OK")
    pcall(function() p.Button_Cancel:SetVisibility(1) end)
end

local function dialog_tick()
    local d = dialog
    if not d then return end
    if not dialog_refresh(d) then dialog = nil end
end

local function dialog_is(ctx)
    local d = dialog
    if not d then return nil end
    if d.addr then
        local addr = nil
        pcall(function() addr = ctx:get():GetAddress() end)
        if addr == d.addr then return d end
        return nil
    end
    local name = nil
    pcall(function() name = ctx:get():GetFullName() end)
    if name == d.name then return d end
    return nil
end

for _, f in ipairs({ "OnReleasedOkButton" }) do
    hook("/Script/DSClient.DPopupPublicMultiPurpose:" .. f, function(ctx)
        local d = dialog_is(ctx)
        if not d then return end
        dialog = nil
        if d.locked or budget() <= 0 then return log("dialog: OK") end
        log("dialog: Start")
        ExecuteInGameThreadWithDelay(300, function()
            ExecuteInGameThread(function()
                if loading or d.entry.closed or not valid(d.entry.panel) then return end
                start_run(d.entry)
            end)
        end)
    end)
end
for _, f in ipairs({ "OnReleasedCancelButton", "OnReleasedCloseButton", "OnClickedEscapeButton" }) do
    hook("/Script/DSClient.DPopupPublicMultiPurpose:" .. f, function(ctx)
        if dialog_is(ctx) then dialog = nil; log("dialog: closed") end
    end)
end

-- The game plays a screen's close animation first and only then calls CloseToScreen: while it plays (B / Esc were
-- pressed), the screen no longer takes input, and neither does our button.
local function panel_closing(panel)
    local playing = false
    pcall(function()
        for _, f in ipairs({ "Close_Anim", "Close2_Anim" }) do
            local a = panel[f]
            if valid(a) and panel:IsAnimationPlaying(a) then playing = true end
        end
    end)
    return playing
end

local function on_button(entry, source)
    if entry.closed or panel_closing(entry.panel) then return log("ignored: the screen is closing") end
    log("Auto Clear pressed (" .. (source or "mouse") .. ")")
    if dialog then return end
    if ref_disabled(entry) then return log("ignored: this difficulty is locked in the game") end
    local key = entry.screen.key(entry.panel)
    if key then key = canon(key, screen_id(entry.panel)) end
    if not key then
        if entry.kind == "Dungeon" then pcall(dungeon_debug, entry.panel) end
        local what = entry.kind == "Dungeon" and "dungeon" or "boss"
        log("could not read which " .. what .. " is selected")
        return open_message("Auto Clear could not read which " .. what .. " is selected.\n\nSelect one in the list and try again.")
    end
    local n = data.clears[key] or 0
    if CONFIG.USE_DIALOG then return open_dialog(entry, key) end
    if n < CONFIG.CLEARS_TO_UNLOCK then
        return notice(string.format("%s: win it %d more time(s) yourself to unlock Auto Clear.", label(key), CONFIG.CLEARS_TO_UNLOCK - n))
    end
    local left, wait = budget()
    if left <= 0 then return notice("AutoClear: hourly cap reached, next auto-clear in " .. minutes(wait) .. " min.") end
    start_run(entry)
end

hook("/Script/DSClient.DButtonCommon:OnButtonReleased", function(ctx)
    local b = ctx:get()
    local name = nil
    pcall(function() name = b:GetFullName() end)
    if not name then return end
    for _, entry in pairs(buttons) do
        if valid(entry.widget) and entry.widget:GetFullName() == name then return on_button(entry) end
    end
end)

-- The game closes a screen through CloseToScreen (its close button, B and Esc alike): forget its button at once, so
-- neither L3 nor a dialog still open can act on a screen that is gone.
hook("/Script/DSClient.DPanelBase:CloseToScreen", function(ctx)
    local addr = nil
    pcall(function() addr = ctx:get():GetAddress() end)
    if not addr then return end
    closing[addr] = true
    for k, e in pairs(buttons) do
        local pa = nil
        pcall(function() pa = e.panel:GetAddress() end)
        if pa == addr then
            buttons[k] = nil
            e.closed = true
            if active_entry == e then active_entry = nil; pad_down = false; set_pad_target(nil) end
            log(e.kind .. " screen closed")
        end
    end
end)

-- The controller key: polled while a Hunt / Raid screen with our button is open (the game's own input handler does
-- not route stick clicks to UI buttons).
local function poll_pad()
    local entry = active_entry
    if loading or not entry or entry.closed or os.clock() - (entry.seen or 0) > 0.7 then pad_down = false; return end
    local down = false
    pcall(function() down = FindFirstOf("PlayerController"):IsInputKeyDown({ KeyName = FName(CONFIG.PAD_KEY) }) end)
    if down and not pad_down then on_button(entry, "controller " .. CONFIG.PAD_KEY) end
    pad_down = down
end

every(50, function()
    if loading or not active_entry or native_pad then return false end
    pcall(poll_pad)
    return false
end)

-- Whether a screen is really on screen: visible itself and in every parent, up to a widget in the viewport. A
-- closed screen keeps its own "visible" flag but is detached; touching one of those after the game frees it
-- (garbage collection, about a minute later) crashes the game.
function on_screen(w)
    for _ = 1, 40 do
        if not valid(w) or not w:IsVisible() then return false end
        local ok, inview = pcall(function() return w:IsInViewport() end)
        if ok and inview then return true end
        local p = w:GetParent()
        if not valid(p) then
            -- top of this widget's tree: continue with the user widget that owns the tree
            local tree = w:GetOuter()
            p = valid(tree) and tree:GetOuter() or nil
            if not (valid(p) and p:IsA(StaticFindObject("/Script/UMG.UserWidget"))) then return false end
        end
        w = p
    end
    return false
end

-- Keep a button on every open Hunt / Raid / dungeon screen, with the selected entry's state on it.
-- Finds the open Hunt / Raid / dungeon screens and keeps their buttons. Runs when the game opens or closes a screen
-- (and once at load); while one is open, a half-second refresh keeps its label, charges and dialog timers current.
local refreshing = false
local pad_target = nil     -- the button the native controller-key hook presses
local native_pad = false   -- that hook is in place (else L3 is checked every 50 ms while a screen is open)

set_pad_target = function(entry)
    if not ACN_PadTarget then return end
    if entry == pad_target then return end
    pad_target = entry
    local addr = 0
    if entry then pcall(function() addr = entry.widget:GetAddress() end) end
    local ok, on = pcall(ACN_PadTarget, addr, CONFIG.PAD_KEY)
    native_pad = ok and on == true
end

local start_refresh
local function sweep()
    if loading then return end
    local found = nil
    for _, sc in ipairs(SCREENS) do
        for _, panel in ipairs(FindAllOf(sc.cls) or {}) do
            pcall(function()
                local shown = valid(panel) and on_screen(panel) and not panel_closing(panel)
                local addr = panel:GetAddress()
                -- a screen still playing its close animation is not open; once gone, it may open again
                if closing[addr] then
                    if shown then return end
                    closing[addr] = nil
                end
                if shown then
                    local e = ensure_button(panel, sc)
                    if e then
                        e.seen = os.clock(); found = e
                        if CONFIG.MATCH_SIZE and not e.size_ok then
                            local ok, err = pcall(match_size, e)
                            if not ok then e.size_ok = true; log("button size check failed: " .. tostring(err)) end
                        end
                    end
                end
            end)
        end
    end
    active_entry = found
    -- keep no references to screens that are not open (their widgets may be freed at any time)
    local now = os.clock()
    for k, e in pairs(buttons) do if now - (e.seen or 0) > 0.4 then buttons[k] = nil end end
    set_pad_target(found)
    if found then start_refresh() end
end

-- the open screen's button, kept current; stops once no screen is open
start_refresh = function()
    if refreshing then return end
    refreshing = true
    every(500, function()
        if loading then return false end
        local e = active_entry
        if e and not e.closed and valid(e.panel) and on_screen(e.panel) and not panel_closing(e.panel) then
            pcall(ensure_button, e.panel, e.screen)
            e.seen = os.clock()
        else
            sweep()
        end
        pcall(dialog_tick)
        if not active_entry and not dialog then refreshing = false; return true end
        return false
    end)
end

-- the game opens a screen: its intro animation finished
hook("/Script/DSClient.DPanelBase:OnIntroAnimFinish", function(ctx)
    local cls = nil
    pcall(function() closing[ctx:get():GetAddress()] = nil; cls = ctx:get():GetClass():GetFName():ToString() end)
    for _, sc in ipairs(SCREENS) do
        if cls == sc.cls then
            ExecuteInGameThreadWithDelay(16, function() ExecuteInGameThread(sweep) end)
            return
        end
    end
end)
ExecuteInGameThreadWithDelay(1000, function() ExecuteInGameThread(sweep) end)   -- screens already open (Ctrl+R)
-- The DLL tells us the moment one of our screens starts its intro animation, so the button shows up as it opens.
function ACN_OnScreenOpening(addr)
    closing[addr] = nil
    ExecuteInGameThread(sweep)
end
-- The DLL tells us when the game updates the button next to ours (it does on each boss/difficulty change):
-- refresh the label on the next frame, once the game's selection has settled.
local label_queued = false
function ACN_OnSelectionChanged(_)
    if label_queued then return end
    label_queued = true
    ExecuteInGameThread(function()
        label_queued = false
        local e = active_entry
        if e and not e.closed and valid(e.panel) and on_screen(e.panel) and not panel_closing(e.panel) then
            pcall(ensure_button, e.panel, e.screen)
        end
    end)
end

local watching = false
local function watch_screens()
    if watching or not ACN_WatchScreens then return end
    watching = true
    local names = {}
    for _, sc in ipairs(SCREENS) do names[#names + 1] = sc.cls end
    local ok, on = pcall(ACN_WatchScreens, table.concat(names, ","))
    if not (ok and on) then log("screen-open hook not found: the button shows after the intro") end
end
watch_screens()
ExecuteInGameThreadWithDelay(1000, function() ExecuteInGameThread(watch_screens) end)

---------------------------------------------------------------------------------------------------------- controls

RegisterKeyBind(CONFIG.STOP_KEY, function()
    ExecuteInGameThread(function()
        if (pending and pending.armed) or (run and run.armed) then stop("by F6") else notice("AutoClear: nothing to stop.") end
    end)
end)
RegisterKeyBind(CONFIG.STATUS_KEY, function()
    ExecuteInGameThread(function() notice(status_text(run and run.key or (pending and pending.key))) end)
end)

RegisterConsoleCommandHandler("autoclear", function(full, params, ar)
    local function say(s) log(s); pcall(function() ar:Log(s) end) end
    local cmd = params and params[1]
    if cmd == "list" then
        local keys = {}
        for k in pairs(data.clears) do keys[#keys + 1] = k end
        table.sort(keys)
        for _, k in ipairs(keys) do say(string.format("%3d  %s  (%s)", data.clears[k], label(k), k)) end
        say(#keys .. " bosses; " .. CONFIG.CLEARS_TO_UNLOCK .. " wins unlock Auto Clear")
    elseif cmd == "pad" and tonumber(params[2]) then
        CONFIG.PAD_ACTION = tonumber(params[2])
        for _, entry in pairs(buttons) do
            pcall(function()
                local w = entry.widget
                local parent = w:GetParent()
                if parent and parent:GetClass():GetFName():ToString() == "SizeBox" then parent:RemoveFromParent() else w:RemoveFromParent() end
            end)
        end
        buttons = {}
        say("controller action set to " .. CONFIG.PAD_ACTION .. "; the button is rebuilt (close and reopen the screen if it does not show)")
    elseif cmd == "iconscale" and tonumber(params[2]) then
        icon_scale = tonumber(params[2])
        for _, entry in pairs(buttons) do entry.sized = false end
        say("L3 icon scale " .. icon_scale .. " (put it in PAD_ICON_SCALE to keep it)")
    elseif cmd == "binds" then
        -- the game's controller bindings: action -> keys (EActionInputType -> EButtonKeyType)
        for _, h in ipairs(FindAllOf("DsClientInputHandler") or {}) do
            pcall(function()
                if not valid(h) then return end
                h.GamepadBinds:ForEach(function(k, v)
                    local b = v:get()
                    say(string.format("action %s: %s %s / %s %s", tostring(k:get()), tostring(b.Bind1_Key1), tostring(b.Bind1_Key2),
                        tostring(b.Bind2_Key1), tostring(b.Bind2_Key2)))
                end)
            end)
        end
        local down = "?"
        pcall(function() down = tostring(FindFirstOf("PlayerController"):IsInputKeyDown({ KeyName = FName(CONFIG.PAD_KEY) })) end)
        say(CONFIG.PAD_KEY .. " held now: " .. down)
    elseif cmd == "icons" and params[2] then
        -- loaded images whose name contains <text>, to find the controller icon for the button
        local q, n = string.lower(params[2]), 0
        ForEachUObject(function(obj)
            if n >= 60 then return end
            local ok, full = pcall(function() return obj:GetFullName() end)
            if not ok or not full then return end
            local kind = full:match("^(%S+)")
            if kind ~= "Texture2D" and kind ~= "PaperSprite" and kind ~= "SlateBrushAsset" then return end
            if string.find(string.lower(full), q, 1, true) then n = n + 1; say(full) end
        end)
        say(n .. " images match " .. params[2])
    elseif cmd == "keyicon" then
        for _, entry in pairs(buttons) do pcall(function() log_key_icon(entry.ref, say) end) end
    elseif cmd == "ui" then
        for _, entry in pairs(buttons) do
            pcall(function()
                if entry.kind ~= "Dungeon" then return log_layout(entry.panel.LayerLobby, say) end
                local w, depth = entry.ref, 0
                say("start button: " .. describe(w))
                while depth < 4 do w = w:GetParent(); if not valid(w) then break end; say("   in " .. describe(w)); depth = depth + 1 end
            end)
        end
    else
        say(status_text(run and run.key or (pending and pending.key)))
    end
    return true
end)

load_data()
log(string.format("loaded: %d wins unlock Auto Clear, %d auto-clears an hour; F6 stops, F7 status",
    CONFIG.CLEARS_TO_UNLOCK, CONFIG.MAX_AUTO_PER_HOUR))
ExecuteInGameThread(function() pcall(hook_dungeon_functions) end)
-- The native part registers its functions just after this script has run.
ExecuteInGameThreadWithDelay(1500, function()
    if ACN_Status then
        log("native part: " .. tostring(ACN_Status()) .. (CONFIG.PLAY_RUNS and " (PLAY_RUNS is on: runs are played)" or ""))
    else
        log("native part not installed" .. (CONFIG.PLAY_RUNS and "" or ": runs can't be skipped (set PLAY_RUNS = true to play them)"))
    end
end)
