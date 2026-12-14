-- AutoClearProbe round 5 (dungeons): learn how Raids / Hunts (Suppression) / dungeons start, finish and pay out, so the AutoClear
-- mod can hook the right places. Development only.
--
-- What it does:
--  * once (first time it runs): writes UE4SS's C++ header dump (CXXHeaderDump\ next to UE4SS.dll)
--  * hooks every reflected function on dungeon / raid / suppression / boss / reward / result / cheat classes and logs
--    each call with its arguments, as "[ACP] <seconds> <function> (<args>)"; spammy ones are throttled
--  * console (F10 or ~):  acp hook   re-scan for functions (Blueprint widgets load late; done on every map load too)
--                         acp state  dump the live dungeon actors and dungeon panels with their fields
--                         acp find <text>  list loaded classes / functions whose name contains <text>
--                         acp dump   write the header dump again
-- Everything goes to UE4SS.log.

local MATCH = { "Dungeon", "Raid", "Suppres", "Boss", "Reward", "Result", "Crack", "Trial", "Cheat", "Clear",
                "Matching", "WaitRoom", "Party", "Repeat" }
-- round 5: how dungeon rooms open their doors and lead to the boss. These words are everywhere in the game (about
-- 9,600 quest-trigger functions match "Trigger"; hooking them all crashed loading a save), so they only count for
-- assets under a dungeon folder.
local DUNGEON_MATCH = { "Door", "Gate", "Room", "Stage", "Wave", "Phase", "Sector", "Trigger", "Spawner" }
local SKIP_FN = { "Tick", "Paint", "Anim", "Hover", "Unhover", "PreConstruct", "Construct", "Destruct", "OnMouse",
                  "GetDesired", "OnFocus", "NativeOnFocus", "BndEvt", "OnPaint", "ExecuteUbergraph" }
local SKIP_CLASS = { "Niagara", "Anim", "Material", "Sound", "Slate", "MovieScene", "Chaos", "PCG", "Landscape", "WorldCrack" }

local hooked, calls, t0 = {}, {}, os.clock()
local nhooked = 0

local function log(s) print("[ACP] " .. s .. "\n") end
local function say(ar, s) log(s); if ar then pcall(function() ar:Log(s) end) end end

local function mod_dir()
    local src = debug.getinfo(1, "S").source:gsub("^@", "")
    return (src:gsub("[/\\]Scripts[/\\]main%.lua$", ""))
end

local function has_any(s, list)
    for _, w in ipairs(list) do if string.find(s, w, 1, true) then return true end end
    return false
end

-- A readable value for a param / property, depth-limited.
local function show(v, depth)
    depth = depth or 0
    local t = type(v)
    if t == "nil" or t == "number" or t == "boolean" then return tostring(v) end
    if t == "string" then return string.format("%q", v) end
    if t == "userdata" then
        local ok, r = pcall(function()
            if v.get then v = v:get() end                        -- RemoteUnrealParam
            local tv = type(v)
            if tv ~= "userdata" then return show(v, depth) end
            local sok, s = pcall(function() return v:ToString() end)   -- FString / FName / FText
            if sok and type(s) == "string" then return '"' .. s .. '"' end
            if v.IsValid then
                if not v:IsValid() then return "<invalid>" end
                if v.GetFullName then return "<" .. v:GetFullName() .. ">" end
            end
            if v.GetArrayNum then return "[" .. v:GetArrayNum() .. " items]" end
            return tostring(v)
        end)
        return ok and r or ("?" .. tostring(r))
    end
    if t == "table" then
        if depth > 1 then return "{...}" end
        local parts = {}
        for k, x in pairs(v) do table.insert(parts, tostring(k) .. "=" .. show(x, depth + 1)) end
        return "{" .. table.concat(parts, ", ") .. "}"
    end
    return tostring(v)
end

local function on_call(path)
    return function(ctx, ...)
        local n = (calls[path] or 0) + 1
        calls[path] = n
        if n > 15 and n % 200 ~= 0 then return end
        local args = {}
        for i, a in ipairs({ ... }) do args[i] = show(a) end
        local who = "?"
        pcall(function() who = ctx:get():GetFName():ToString() end)
        log(string.format("%.1f %s [%s] (%s)%s", os.clock() - t0, path, who, table.concat(args, ", "),
            n > 15 and (" x" .. n) or ""))
    end
end

local function scan(ar)
    local added = 0
    ForEachUObject(function(obj)
        local ok, full = pcall(function() return obj:GetFullName() end)
        if not ok or not full then return end
        if string.sub(full, 1, 9) ~= "Function " then return end
        local path = string.sub(full, 10)
        if hooked[path] then return end
        local cls, fn = string.match(path, "^[^%.]+%.([^:]+):(.+)$")
        if not cls then return end
        if not (string.find(path, "/Script/DS", 1, true) or string.find(path, "/Game/", 1, true)) then return end
        local in_dungeon = string.find(path, "/Dungeon", 1, true) ~= nil and string.find(path, "/QuestTrigger/", 1, true) == nil
        if not (has_any(cls, MATCH) or (in_dungeon and has_any(cls, DUNGEON_MATCH))) then return end
        if has_any(cls, SKIP_CLASS) or has_any(fn, SKIP_FN) or string.find(fn, "OnUpdate", 1, true) then return end
        hooked[path] = true
        local hok, err = pcall(function() RegisterHook(path, on_call(path)) end)
        if hok then added = added + 1; nhooked = nhooked + 1
        else log("could not hook " .. path .. ": " .. tostring(err)) end
    end)
    say(ar, "hooked " .. added .. " new functions (" .. nhooked .. " in all)")
end

-- Every field of an object (its class and the classes above it), one line each.
local function dump_object(o, ar)
    say(ar, "== " .. o:GetFullName())
    local cls = o:GetClass()
    while cls and cls:IsValid() do
        local cname = cls:GetFName():ToString()
        if cname == "Object" or cname == "Actor" or cname == "UserWidget" or cname == "Widget" then break end
        cls:ForEachProperty(function(prop)
            local name = prop:GetFName():ToString()
            local kind = prop:GetClass():GetFName():ToString()
            local ok, v = pcall(function() return o[name] end)
            say(ar, "   " .. cname .. "." .. name .. " : " .. kind .. " = " .. (ok and show(v) or "?"))
        end)
        cls = cls:GetSuperStruct()
    end
end

local STATE_CLASSES = { "DsDungeon", "DPanelDungeon", "DPanelDungeonSuppresion", "DPanelDungeonRaid",
                        "DPanelDungeonRaidParty", "DPanelDungeonSuppresionParty", "DPopupDungeonResult",
                        "DPanelBossBase", "DDungeonRepeatTab", "DsCheatManager", "DLayerDungeonSuppresionLobby" }

local function state(ar)
    for _, cname in ipairs(STATE_CLASSES) do
        for _, o in ipairs(FindAllOf(cname) or {}) do
            pcall(function()
                if o:IsValid() and not string.find(o:GetFullName(), "Default__", 1, true) then dump_object(o, ar) end
            end)
        end
    end
    say(ar, "state done")
end

local function find(q, ar)
    q = string.lower(q)
    local n = 0
    ForEachUObject(function(obj)
        if n >= 300 then return end
        local ok, full = pcall(function() return obj:GetFullName() end)
        if not ok or not full then return end
        local kind = string.match(full, "^(%S+)")
        if kind ~= "Class" and kind ~= "Function" and kind ~= "ScriptStruct" and kind ~= "Enum"
            and kind ~= "WidgetBlueprintGeneratedClass" and kind ~= "BlueprintGeneratedClass" then return end
        if string.find(string.lower(full), q, 1, true) then n = n + 1; say(ar, full) end
    end)
    say(ar, n .. " matches" .. (n >= 300 and " (stopped at 300)" or ""))
end

local function dump(ar)
    say(ar, "writing the C++ header dump (the game pauses for a while)...")
    local ok, err = pcall(GenerateSDK)
    say(ar, ok and "header dump written (CXXHeaderDump next to UE4SS.dll)" or ("dump failed: " .. tostring(err)))
    if ok then
        local f = io.open(mod_dir() .. "\\dumped.txt", "w")
        if f then f:write(os.date()); f:close() end
    end
end

local function cheat_manager()
    for _, cm in ipairs(FindAllOf("DsCheatManager") or {}) do
        if cm:IsValid() and not string.find(cm:GetFullName(), "Default__", 1, true) then return cm end
    end
    return nil
end

-- Round 2 tests: can the developer cheat manager kill everything in a dungeon (so the game finishes it and pays
-- out by itself), and does ServerCheat reach the built-in server emulator's command table?
local function kill(ar)
    local cm = cheat_manager()
    if cm then
        local ok, err = pcall(function() cm:KillAllMonsters() end)
        say(ar, ok and "KillAllMonsters called on " .. cm:GetFullName() or ("KillAllMonsters failed: " .. tostring(err)))
        return
    end
    say(ar, "no DsCheatManager instance; trying the console command instead")
    local pc = FindFirstOf("PlayerController")
    local ksl = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    local ok, err = pcall(function() ksl:ExecuteConsoleCommand(pc, "KillAllMonsters", pc) end)
    say(ar, ok and "console KillAllMonsters sent" or ("console failed: " .. tostring(err)))
end

local function sys(cmdline, ar)
    local pc = FindFirstOf("EzPlayerController")
    if not (pc and pc:IsValid()) then return say(ar, "no EzPlayerController") end
    local ok, err = pcall(function() pc:ServerCheat(cmdline) end)
    say(ar, ok and ("ServerCheat sent: " .. cmdline .. " (watch for ClientResultCheat)") or ("ServerCheat failed: " .. tostring(err)))
end

RegisterConsoleCommandHandler("acp", function(full, params, ar)
    local cmd = params and params[1] or ""
    if cmd == "hook" then scan(ar)
    elseif cmd == "state" then state(ar)
    elseif cmd == "find" and params[2] then find(params[2], ar)
    elseif cmd == "dump" then dump(ar)
    elseif cmd == "kill" then kill2(ar)
    elseif cmd == "killall" then kill(ar)
    elseif cmd == "sys" and params[2] then
        local rest = {}
        for i = 2, #params do rest[#rest + 1] = params[i] end
        sys(table.concat(rest, " "), ar)
    else say(ar, "acp hook | acp state | acp find <text> | acp dump | acp kill | acp sys <command>") end
    return true
end)

for _, path in ipairs({ "/Script/EzApp.EzPlayerController:ClientResultCheat", "/Script/EzApp.EzPlayerController:ServerCheat" }) do
    hooked[path] = true
    pcall(function() RegisterHook(path, on_call(path)) end)
end

-- Round 3: KillAllMonsters ran but did nothing (the server emulator owns monster HP). Kill the way the game's own
-- event triggers do: UDETUtil.ETMonsterKillInServer(world, GID, tag), GID = the monster's spawn group
-- (SpawnableActorComponent.ExtraInfo.GroupID).
local function monsters()
    local out = {}
    for _, m in ipairs(FindAllOf("DsMonsterCharacter") or {}) do
        pcall(function()
            if not m:IsValid() or string.find(m:GetFullName(), "Default__", 1, true) then return end
            local gid, idx = -1, -1
            pcall(function()
                local info = m.SpawnableActorComponent.ExtraInfo
                gid, idx = info.GroupID, info.GroupIndex
            end)
            local hp = "?"
            table.insert(out, { actor = m, gid = gid, idx = idx, name = m:GetFName():ToString(),
                                uid = m.MonsterUniqueID, tid = m.NPCTableID, npc = m.bNPCState })
        end)
    end
    return out
end

local function kill2(ar, tag)
    tag = tag or "Monster.HPKill"
    local util = StaticFindObject("/Script/DS.Default__DETUtil")
    local pc = FindFirstOf("PlayerController")
    if not (util and util:IsValid() and pc and pc:IsValid()) then return say(ar, "no DETUtil / PlayerController") end
    local list, done = monsters(), {}
    say(ar, #list .. " monsters")
    for _, e in ipairs(list) do
        say(ar, string.format("  %s gid=%s idx=%s uid=%s tid=%s npc=%s", e.name, tostring(e.gid), tostring(e.idx),
            tostring(e.uid), tostring(e.tid), tostring(e.npc)))
        if e.gid and e.gid > 0 and not done[e.gid] then
            done[e.gid] = true
            local ok, err = pcall(function() util:ETMonsterKillInServer(pc, e.gid, { TagName = FName(tag) }) end)
            say(ar, ok and ("  ETMonsterKillInServer gid " .. e.gid .. " tag " .. tag) or ("  kill failed: " .. tostring(err)))
        end
    end
end

-- F9: defeat every monster spawned so far, by spawn group, with Monster.HPKill (the kill that counts as a win).
-- (Monster.DestroyKill soft-locks a run and KillAllMonsters does nothing: both removed.)
RegisterKeyBind(Key.F9, function() ExecuteInGameThread(function() kill2(nil, "Monster.HPKill") end) end)

local first_map = true
local last_scan_map, last_scan_time = nil, 0
RegisterLoadMapPostHook(function()
    ExecuteWithDelay(3000, function()
        ExecuteInGameThread(function()
            local mname = "?"
            pcall(function() mname = FindFirstOf("PlayerController"):GetWorld():GetFullName() end)
            log("map loaded: " .. mname)
            -- the scan walks every object (a visible hitch): once per map, not for the hook's second firing
            if mname == last_scan_map and os.clock() - last_scan_time < 10 then return end
            last_scan_map, last_scan_time = mname, os.clock()
            scan(nil)
            if first_map then
                first_map = false
                local f = io.open(mod_dir() .. "\\dumped.txt", "r")
                if f then f:close() else dump(nil) end
            end
        end)
    end)
end)

ExecuteInGameThread(function() scan(nil) end)
log("round 5 loaded; F9 = defeat the spawned monsters (HPKill); console: acp hook|state|find|dump|kill|killall|sys")
