-- AutoClearTestKill: a developer cheat for testing Auto Clear, not part of the release.
-- F9 defeats every monster spawned so far, the same way the game's own event triggers do
-- (UDETUtil.ETMonsterKillInServer with Monster.HPKill, per spawn group), so the run ends as a normal win.
-- Waves that spawn later need another press. Allied NPCs (bNPCState) are left alone.

local function log(msg) print("[AutoClearTestKill] " .. msg .. "\n") end

local function kill_spawned()
    local util = StaticFindObject("/Script/DS.Default__DETUtil")
    local pc = FindFirstOf("PlayerController")
    if not (util and util:IsValid() and pc and pc:IsValid()) then return log("no DETUtil / PlayerController") end
    local done, n = {}, 0
    for _, m in ipairs(FindAllOf("DsMonsterCharacter") or {}) do
        pcall(function()
            if not m:IsValid() or string.find(m:GetFullName(), "Default__", 1, true) then return end
            if m.bNPCState == true then return end
            local gid = m.SpawnableActorComponent.ExtraInfo.GroupID
            if gid and gid > 0 and not done[gid] then
                done[gid] = true
                util:ETMonsterKillInServer(pc, gid, { TagName = FName("Monster.HPKill") })
                n = n + 1
            end
        end)
    end
    log("F9: defeated " .. n .. " spawn group(s)")
end

RegisterKeyBind(Key.F9, function() ExecuteInGameThread(kill_spawned) end)
log("loaded; F9 = defeat the monsters spawned so far")
