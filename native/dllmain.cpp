// AutoClear native part: skips a solo run by driving the game's built-in server directly.
//
// The Steam build runs its game server in-process. A solo run on that server is: enter, teleport
// completed, loading done, complete, leave, teleport completed. The server answers by calling the game's
// message handlers directly; four of those make the game travel (to the dungeon and back) and one shows
// the result screen. While a skip runs those five are blocked, and the mod sends the two "teleport
// completed" messages the game would send after each travel, so the server is left exactly as after a
// played run: rewards, clear counts and quest progress granted, no teleport pending, player in the field.
//
// Everything is found by byte pattern at load. If any pattern is missing (a game update), the mod
// reports it and refuses to skip: the Lua mod then keeps using its normal "play and win" mode.
//
// Lua functions, registered into the AutoClear Lua mod when it starts:
//   ACN_Ready()        -> bool             all patterns found and hooks installed
//   ACN_Status()       -> string           what was found, for the log
//   ACN_LastStart()    -> id, type          dungeon id and start type of the last run the game started
//   ACN_ScreenId(addr) -> id (0 = unknown)  dungeon id the open Hunt/Raid or dungeon screen would start
//   ACN_Mirror(ref, ours[, our key icon]) -> bool  our button follows the game button's SetDisable calls
//   ACN_Skip(id)       -> code, stage       0,0 on success; else the server's error code and the step
//                                           that failed (1 enter, 2 loading, 3 complete, -1 not ready)
//   ACN_Blocked()      -> string           which game handlers the last skip blocked, for testing
// ACN_Skip must be called on the game thread (from ExecuteInGameThread or a hook callback).

#include <Mod/CppUserModBase.hpp>
#include <DynamicOutput/DynamicOutput.hpp>
#include <LuaMadeSimple/LuaMadeSimple.hpp>
#include <polyhook2/Detour/x64Detour.hpp>
#include <Unreal/UObject.hpp>
#include <Unreal/UObjectGlobals.hpp>
#include <Unreal/UClass.hpp>
#include <Unreal/UScriptStruct.hpp>
#include <Unreal/Core/HAL/UnrealMemory.hpp>
#include <Unreal/FWeakObjectPtr.hpp>

#include <Windows.h>
#include <algorithm>
#include <filesystem>
#include <initializer_list>
#include <cstdint>
#include <memory>
#include <optional>
#include <string>
#include <vector>

using namespace RC;

namespace
{
    // ---------------------------------------------------------------- pattern scanning

    struct Pattern
    {
        const char* name;
        const char* bytes; // "48 8B ?? ..."
    };

    // Function starts (game build of 2026-12-10). See research/NOTES.md.
    constexpr Pattern P_SoloEnter{"SoloEnter", "48 89 74 24 10 57 48 83 EC 20 48 8B F1 8B FA 48 8B 49 40 48"};
    constexpr Pattern P_LoadingDone{"LoadingDone", "48 83 EC 28 48 8B 41 48 48 85 C0 75 0A B8 7A 17 00 00 48 83"};
    constexpr Pattern P_Complete{"Complete", "40 55 41 54 48 81 EC B8 00 00 00 48 8B 41 48 45 33 E4 48 8B"};
    constexpr Pattern P_Leave{"Leave", "40 55 56 48 8D 6C 24 B1 48 81 EC 88 00 00 00 48 8B 41 48 48"};
    constexpr Pattern P_OnConnect{"OnConnect", "4C 8B DC 53 56 48 81 EC B8 01 00 00 48 8B 05 ?? ?? ?? ?? 48"};
    constexpr Pattern P_OnLoading{"OnLoading", "40 53 48 83 EC 30 83 79 28 00 49 8B C0 48 8B DA 75 34 45 33"};
    constexpr Pattern P_OnGameEnd{"OnGameEnd", "4C 8B DC 55 56 57 41 56 41 57 49 8D AB 88 FE FF FF 48 81 EC"};
    constexpr Pattern P_OnLeaveRes{"OnLeaveRes", "48 89 5C 24 08 48 89 74 24 10 57 48 83 EC 20 83 79 30 00 49 8B F0"};
    // DPopupItemNotice's setup: (popup, FString* title, FString* text, TArray<FDItemInfo>* items, popup type).
    // Reads its arguments and frees none of them.
    constexpr Pattern P_SetItemNotice{"SetItemNotice",
            "48 89 5C 24 08 48 89 74 24 10 48 89 7C 24 18 55 41 54 41 55 41 56 41 57 48 8D 6C 24 80 48 81 EC 80 01 00 00 4C 8B"};
    // The popup manager's open: (manager, popup type, priority, force, TFunction* on-open) -> the popup widget.
    constexpr Pattern P_OpenPopup{"OpenPopup", "4C 8B DC 53 57 48 81 EC 98 00 00 00 49 89 6B E8 33 FF 48 8B"};
    // DPopupPublicMultiPurpose's setup: (popup, mode, title string id or 0, FString* text, confirm label id,
    // cancel label id). Mode 2 shows Confirm and Cancel, others Confirm only. Frees the text's buffer.
    constexpr Pattern P_SetupPopup{"SetupPopup", "48 8B C4 48 81 EC 88 00 00 00 48 89 58 08 0F B6 DA 48 89 68"};
    // UGameViewportClient::RemapControllerInput(FInputKeyEventArgs&): every controller key event passes here, from any
    // kind of controller (vtable +0x2E8 in UE 5.3; DS does not override it).
    constexpr Pattern P_SetDifficult{"SetDifficult", "48 8B C4 66 44 89 40 18 55 48 8D 68 B8 48 81 EC 40 01 00 00"};
    constexpr Pattern P_PlayAnimation{"PlayAnimation", "48 89 5C 24 08 48 89 74 24 10 57 48 83 EC 40 0F 29 74 24 30 41 8B F1 0F"};
    constexpr Pattern P_RemapControllerInput{"RemapControllerInput", "48 89 5C 24 10 56 48 83 EC 20 48 8B F1 48 8B DA 48 8B 49 78"};
    constexpr Pattern P_OnTeleportRes{"OnTeleportRes", "48 8B C4 4C 89 40 18 48 89 48 08 55 48 8D 68 A1 48 81 EC E0"};
    // The game's sender for TELEPORT_COMPLETED_REQ (id 1241 = 0x4D9 at the end).
    constexpr Pattern P_SendTeleportCompleted{
            "SendTeleportCompleted",
            "48 89 5C 24 08 57 48 83 EC 40 33 D2 48 8D 4C 24 20 E8 ?? ?? ?? ?? 48 8D 05 ?? ?? ?? ?? 48 89 44 24 20 E8 ?? ?? ?? ?? "
            "84 C0 74 5C 48 8B 05 ?? ?? ?? ?? 48 8B 58 30 48 8B 48 28 48 85 DB 74 04 F0 FF 43 08 48 85 C9 74 0A 48 8D 54 24 20 "
            "E8 ?? ?? ?? ?? 48 85 DB 74 3F BF FF FF FF FF 8B C7 F0 0F C1 43 08 83 F8 01 75 2E 48 8B 03 48 8B CB FF 10 F0 0F C1 "
            "7B 0C 83 FF 01 75 1C 48 8B 03 8B D7 48 8B CB FF 50 08 EB 0F B9 D9 04"};
    constexpr Pattern P_SendMatchingStart{
            "SendMatchingStart",
            "48 89 5C 24 08 48 89 74 24 10 48 89 7C 24 20 55 41 56 41 57 48 8D AC 24 70 FE FF FF 48 81 EC 90 02 00 00 48 8B 05 ?? ?? ?? ?? 48 33 C4 48 89 85 80 01 00 00 48 8B"};
    // Every client "send" function loads the in-process server holder like this; the rip-relative
    // operand of the 'mov rax' (offset 4) is the holder's global, and the 'mov rcx, [rax + d8]' (offset 15) loads
    // the local player from it: d8 (offset 18) is the player's offset in the holder.
    constexpr Pattern P_Holder{"ServerHolder", "84 C0 74 ?? 48 8B 05 ?? ?? ?? ?? 48 8B 58 ?? 48 8B 48 ??"};
    constexpr int HOLDER_MOV_OFFSET = 4;
    constexpr int HOLDER_PLAYER_DISP_OFFSET = 18;
    // The game's own call of SoloEnter: lea rcx, [player + manager offset]; mov edx, eax; call SoloEnter. The
    // manager's offset in the player is read from it (v1.2 moved it from +0x1518 to +0x1530).
    constexpr Pattern P_ManagerLea{"DungeonManagerOffset", "49 8D 8E ?? ?? ?? ?? 8B D0 E8"};

    // Where the open screens keep the selected content's dungeon id, taken from the game's own button handlers
    // (each passes the id to the matching manager). Optional: without them, ids recorded from played runs are used.
    // Hunt/Raid Solo Mode (DPanelBossBase): id = *(u32*)(*(panel + A) + B); A at +0x21, B at +0x2A.
    constexpr Pattern P_BossSolo{"BossSolo",
            "40 53 48 83 EC 20 48 8B D9 E8 ?? ?? ?? ?? 48 8B C8 E8 ?? ?? ?? ?? 48 8B CB E8 ?? ?? ?? ?? 48 8B 93 ?? ?? ?? ?? 48 8B C8 8B 92 ?? ?? ?? ?? E8"};
    // UDButton::SetDisable(bool), the native body behind the UFUNCTION: how the game greys out its buttons (e.g. Solo
    // Mode while a difficulty is locked). Optional: hooked to give Auto Clear the same state at the same moment.
    constexpr Pattern P_SetDisable{"SetDisable", "48 8B C4 48 89 70 10 48 89 78 18 4C 89 70 20 55 48 8D A8 C8"};
    // Dungeon Start (DPanelDungeon): id = **(u32**)(panel + A); A at +0x1C.
    constexpr Pattern P_DungeonStart{"DungeonStart",
            "40 55 48 83 EC 40 48 8B E9 48 8B 89 ?? ?? ?? ?? 48 85 C9 0F 84 ?? ?? ?? ?? 48 8B 85 ?? ?? ?? ?? 48 89 5C 24 50 8B 10 E8"};

    // Trait dungeon Start (DPanelDungeonAbility): id = **(u32**)(panel + A); A at +0x19.
    constexpr Pattern P_TraitStart{"TraitStart",
            "40 57 48 83 EC 40 48 8B F9 E8 ?? ?? ?? ?? 48 8B CF E8 ?? ?? ?? ?? 48 8B 97 ?? ?? ?? ?? 48 8B C8 E8 ?? ?? ?? ?? 84 C0 0F 85"};

    struct Text
    {
        uint8_t* begin{};
        uint8_t* end{};
    };

    auto main_text() -> Text
    {
        auto base = reinterpret_cast<uint8_t*>(GetModuleHandleW(nullptr));
        auto dos = reinterpret_cast<IMAGE_DOS_HEADER*>(base);
        auto nt = reinterpret_cast<IMAGE_NT_HEADERS64*>(base + dos->e_lfanew);
        auto sec = IMAGE_FIRST_SECTION(nt);
        for (WORD i = 0; i < nt->FileHeader.NumberOfSections; ++i, ++sec)
        {
            if (memcmp(sec->Name, ".text", 5) == 0)
            {
                return {base + sec->VirtualAddress, base + sec->VirtualAddress + sec->Misc.VirtualSize};
            }
        }
        return {};
    }

    auto parse(const char* s) -> std::vector<int>
    {
        std::vector<int> out;
        while (*s)
        {
            if (*s == ' ') { ++s; continue; }
            if (s[0] == '?') { out.push_back(-1); s += (s[1] == '?') ? 2 : 1; continue; }
            out.push_back(static_cast<int>(strtoul(std::string(s, 2).c_str(), nullptr, 16)));
            s += 2;
        }
        return out;
    }

    // All matches of a pattern in the game's code.
    auto find_all(const Text& t, const Pattern& p, size_t limit = 64) -> std::vector<uint8_t*>
    {
        std::vector<uint8_t*> hits;
        auto pat = parse(p.bytes);
        if (pat.empty() || !t.begin) return hits;
        const size_t n = pat.size();
        const int first = pat[0];
        for (uint8_t* cur = t.begin; cur + n <= t.end; ++cur)
        {
            if (first >= 0 && *cur != first) continue;
            size_t k = 1;
            for (; k < n; ++k)
            {
                if (pat[k] >= 0 && cur[k] != pat[k]) break;
            }
            if (k == n)
            {
                hits.push_back(cur);
                if (hits.size() >= limit) break;
            }
        }
        return hits;
    }

    // ---------------------------------------------------------------- game functions

    using SoloEnterFn = uint64_t (*)(uintptr_t mgr, uint32_t dungeon_id);
    using LoadingDoneFn = uint64_t (*)(uintptr_t mgr);
    using CompleteFn = int32_t (*)(uintptr_t mgr);
    using LeaveFn = uint32_t (*)(uintptr_t mgr);
    using HandlerFn = void (*)(uintptr_t packet, uintptr_t a2, uintptr_t a3);
    using SendMatchingStartFn = void (*)(uint32_t id, uint32_t type, uintptr_t a3, uint8_t a4, uintptr_t a5);
    using SendTeleportCompletedFn = void (*)();
    struct ItemArray { uint8_t* data; int32_t num; int32_t max; };      // TArray<FDItemInfo>
    struct StringArg { const wchar_t* data; int32_t num; int32_t max; }; // FString
    using SetItemNoticeFn = void (*)(uintptr_t popup, StringArg* title, StringArg* text, ItemArray* items, uint8_t type);
    constexpr uint8_t ITEM_NOTICE_POPUP = 23; // DENM_PopupPanelType::ItemNotice
    using OpenPopupFn = uintptr_t (*)(uintptr_t manager, uint8_t type, int32_t priority, uint8_t force, void* on_open);
    using SetupPopupFn = void (*)(uintptr_t popup, uint8_t mode, uint64_t title_id, StringArg* text, uint32_t ok_id, uint32_t cancel_id);
    constexpr uint8_t DIALOG_POPUP = 48;          // DENM_PopupPanelType::PublicMultiPurpose
    constexpr uint32_t LABEL_CONFIRM = 100001, LABEL_CANCEL = 103; // the ids the game's own confirm dialogs pass
    OpenPopupFn g_open_popup{};
    SetupPopupFn g_setup_popup{};
    RC::Unreal::FWeakObjectPtr g_dialog;          // our open dialog
    uint64_t t_remap{};
    uint64_t t_play_anim{};
    uint64_t t_set_difficult{};
    std::vector<uint32_t> g_screen_classes;     // FName comparison indexes of the screens Lua adds the button to
    LuaMadeSimple::Lua* g_lua{};                // set while the AutoClear Lua mod runs
    bool g_in_lua{};
    RC::Unreal::FWeakObjectPtr g_pad_target;      // the Auto Clear button the controller key presses, while a screen is open
    uint32_t g_pad_key{};                         // that key's FName comparison index

    SoloEnterFn g_solo_enter{};
    LoadingDoneFn g_loading_done{};
    CompleteFn g_complete{};
    LeaveFn g_leave{};
    SendTeleportCompletedFn g_send_teleport_completed{};
    SetItemNoticeFn g_set_item_notice{};
    int32_t g_boss_layer_off{-1}, g_boss_id_off{-1}, g_dungeon_row_off{-1}, g_trait_row_off{-1};
    std::string g_screen_status = "not set up";

    // The rewards of the last skipped run, read from the result message the skip blocked.
    struct Reward { uint32_t cid; uint32_t count; };
    std::vector<Reward> g_rewards;
    uintptr_t* g_holder{}; // address of the global pointer to the in-process server holder

    // Trampolines to the original handlers.
    uint64_t t_on_connect{}, t_on_loading{}, t_on_game_end{}, t_on_leave_res{}, t_on_teleport_res{}, t_send_matching{};
    uint64_t t_set_disable{};

    // Auto Clear's button copies the disabled state of the game button it sits next to.
    struct Mirror
    {
        RC::Unreal::FWeakObjectPtr ref;
        RC::Unreal::FWeakObjectPtr ours;
        RC::Unreal::FWeakObjectPtr ours_key; // our controller icon: the game fades a disabled button's to 50%
    };
    constexpr float DISABLED_KEY_OPACITY = 0.5f;

    auto set_render_opacity(RC::Unreal::UObject* widget, float value) -> void
    {
        using namespace RC::Unreal;
        static UFunction* fn = UObjectGlobals::StaticFindObject<UFunction*>(nullptr, nullptr, STR("/Script/UMG.Widget:SetRenderOpacity"));
        if (!fn || !widget) return;
        struct { float InOpacity; } params{value};
        widget->ProcessEvent(fn, &params);
    }
    std::vector<Mirror> g_mirrors;
    bool g_mirroring{};
    std::vector<std::unique_ptr<PLH::x64Detour>> g_detours;

    bool g_ready{};
    std::string g_status{"not started"};

    // Skip state. The server calls the handlers synchronously during a skip; the grace window covers
    // any it might send a moment later.
    bool g_skipping{};
    ULONGLONG g_block_until{};
    std::string g_blocked_log;

    uint32_t g_last_id{};
    uint32_t g_last_type{};

    // Dungeon manager of the local player: holder -> player (+g_player_off) -> manager (+g_manager_off), both read
    // from the game's own code at load.
    uintptr_t g_player_off{};
    uintptr_t g_manager_off{};

    auto dungeon_manager() -> uintptr_t
    {
        if (!g_holder) return 0;
        uintptr_t holder = *g_holder;
        if (!holder) return 0;
        if (!g_player_off) return 0;
        uintptr_t player = *reinterpret_cast<uintptr_t*>(holder + g_player_off);
        return player && g_manager_off ? player + g_manager_off : 0;
    }

    auto blocking() -> bool
    {
        return g_skipping || GetTickCount64() < g_block_until;
    }

    auto note_blocked(const char* what, uintptr_t packet, int ret_offset) -> void
    {
        if (!g_blocked_log.empty()) g_blocked_log += ", ";
        g_blocked_log += what;
        if (ret_offset >= 0 && packet)
        {
            g_blocked_log += "(ret " + std::to_string(*reinterpret_cast<int32_t*>(packet + ret_offset)) + ")";
        }
    }

    // A protobuf RepeatedPtrField<ITEM_DROP_INFO>: a tagged pointer (bit 0 set: rep, whose element pointers start
    // at +8; clear: the single element itself) and the size at +8. ITEM_DROP_INFO: cid +0x40, item_cnt +0x44
    // (from the message's field-offset table).
    auto read_drop_list(uintptr_t field) -> void
    {
        auto tagged = *reinterpret_cast<uintptr_t*>(field);
        auto size = *reinterpret_cast<int32_t*>(field + 8);
        if (!tagged || size <= 0 || size > 256) return;
        auto elems = (tagged & 1) ? reinterpret_cast<uintptr_t*>(tagged - 1 + 8) : reinterpret_cast<uintptr_t*>(field);
        for (int32_t i = 0; i < size; ++i)
        {
            auto e = elems[i];
            if (!e) continue;
            auto cid = *reinterpret_cast<uint32_t*>(e + 0x40);
            auto count = *reinterpret_cast<uint32_t*>(e + 0x44);
            if (!cid || !count) continue;
            bool merged = false;
            for (auto& r : g_rewards)
            {
                if (r.cid == cid) { r.count += count; merged = true; break; }
            }
            if (!merged) g_rewards.push_back({cid, count});
        }
    }

    // ---------------------------------------------------------------- hooks

    auto hk_on_connect(uintptr_t p, uintptr_t a2, uintptr_t a3) -> void
    {
        if (blocking()) { note_blocked("connect", p, -1); return; }
        PLH::FnCast(t_on_connect, &hk_on_connect)(p, a2, a3);
    }

    auto hk_on_loading(uintptr_t p, uintptr_t a2, uintptr_t a3) -> void
    {
        if (blocking()) { note_blocked("loading", p, 0x28); return; }
        PLH::FnCast(t_on_loading, &hk_on_loading)(p, a2, a3);
    }

    // Call a global Lua function of the AutoClear mod with one integer, on the game thread (as its hooks run).
    auto call_lua(const char* fn, std::initializer_list<int64_t> args) -> void
    {
        if (!g_lua || g_in_lua) return;
        g_in_lua = true;
        try
        {
            g_lua->prepare_function_call(fn);
            for (auto a : args) g_lua->set_integer(a);
            g_lua->call_function(static_cast<int32_t>(args.size()), 0);
        }
        catch (...) {}
        g_in_lua = false;
    }
    auto call_lua(const char* fn, uintptr_t arg) -> void { call_lua(fn, {static_cast<int64_t>(arg)}); }

    auto hk_on_game_end(uintptr_t p, uintptr_t a2, uintptr_t a3) -> void
    {
        if (blocking())
        {
            note_blocked("result", p, 0x58);
            if (p)
            {
                g_blocked_log += " type " + std::to_string(*reinterpret_cast<uint8_t*>(p + 0x60));
                read_drop_list(p + 0x28); // reward_item_info_list
                read_drop_list(p + 0x40); // drop_item_info_list
            }
            return;
        }
        PLH::FnCast(t_on_game_end, &hk_on_game_end)(p, a2, a3);
        // A run the player played ended: tell the Lua side (it counts wins). WS2GC_DUNGEON_GAME_END_NTY: ret +0x58,
        // region_cid +0x5C, play_end_type +0x60. The dungeon id and start type are the last ones the game started.
        if (p)
        {
            call_lua("ACN_OnRunEnd", {static_cast<int64_t>(g_last_id), static_cast<int64_t>(g_last_type),
                                      *reinterpret_cast<int32_t*>(p + 0x58), *reinterpret_cast<uint32_t*>(p + 0x5C),
                                      *reinterpret_cast<uint32_t*>(p + 0x60)});
        }
    }

    auto hk_on_leave_res(uintptr_t p, uintptr_t a2, uintptr_t a3) -> void
    {
        if (blocking()) { note_blocked("leave", p, 0x30); return; }
        PLH::FnCast(t_on_leave_res, &hk_on_leave_res)(p, a2, a3);
    }

    auto hk_on_teleport_res(uintptr_t p, uintptr_t a2, uintptr_t a3) -> void
    {
        if (blocking()) { note_blocked("teleport", p, 0x30); return; }
        PLH::FnCast(t_on_teleport_res, &hk_on_teleport_res)(p, a2, a3);
    }

    // The controller key, the moment it is pressed: press our button the way a click does (its OnButtonReleased), so
    // the Lua side handles it exactly like a mouse click.
    auto hk_remap(uintptr_t self, uint8_t* args) -> void
    {
        reinterpret_cast<void (*)(uintptr_t, uint8_t*)>(t_remap)(self, args);
        // FInputKeyEventArgs: FKey at +0x10 (its FName first), EInputEvent at +0x28 (0 = pressed)
        if (!g_pad_key || *reinterpret_cast<uint32_t*>(args + 0x10) != g_pad_key || args[0x28] != 0) return;
        auto target = g_pad_target.Get();
        if (!target) return;
        auto fn = target->GetFunctionByNameInChain(STR("OnButtonReleased"));
        if (fn) target->ProcessEvent(fn, nullptr);
    }


    // UDLayerBossBase::SetDifficult(Enable, DifficultType): the Hunt/Raid screen shows the selected boss difficulty.
    auto hk_set_difficult(uintptr_t layer, bool enable, uint16_t type) -> void
    {
        reinterpret_cast<void (*)(uintptr_t, bool, uint16_t)>(t_set_difficult)(layer, enable, type);
        call_lua("ACN_OnSelectionChanged", layer);
    }

    // UUserWidget::PlayAnimation. When one of our screens starts its intro animation (the moment it opens), tell the
    // Lua side at once, instead of waiting for OnIntroAnimFinish about a second later.
    auto hk_play_anim(RC::Unreal::UObject* w, RC::Unreal::UObject* anim, float start, int32_t loops, uint8_t mode,
                      float speed, bool restore) -> void*
    {
        using namespace RC::Unreal;
        using Fn = void* (*)(UObject*, UObject*, float, int32_t, uint8_t, float, bool);
        void* r = reinterpret_cast<Fn>(t_play_anim)(w, anim, start, loops, mode, speed, restore);
        if (!g_lua || g_in_lua || g_screen_classes.empty() || !w || !anim) return r;
        auto cls = w->GetClassPrivate();
        if (!cls) return r;
        uint32_t name = cls->GetNamePrivate().GetComparisonIndex().ToUnstableInt();
        if (std::find(g_screen_classes.begin(), g_screen_classes.end(), name) == g_screen_classes.end()) return r;
        auto intro = w->GetValuePtrByPropertyNameInChain<UObject*>(STR("Intro_Anim"));
        if (!intro || *intro != anim) return r;
        call_lua("ACN_OnScreenOpening", reinterpret_cast<uintptr_t>(w));
        return r;
    }

    auto hk_set_disable(uintptr_t self, bool off) -> void
    {
        using Fn = void (*)(uintptr_t, bool);
        reinterpret_cast<Fn>(t_set_disable)(self, off);
        if (g_mirroring || g_mirrors.empty()) return;
        for (auto& m : g_mirrors)
        {
            if (reinterpret_cast<uintptr_t>(m.ref.Get()) != self) continue;
            if (auto ours = m.ours.Get())
            {
                g_mirroring = true;
                reinterpret_cast<Fn>(t_set_disable)(reinterpret_cast<uintptr_t>(ours), off);
                if (auto key = m.ours_key.Get()) set_render_opacity(key, off ? DISABLED_KEY_OPACITY : 1.0f);
                g_mirroring = false;
                // the game sets this button whenever the selection changes: refresh our label now
                call_lua("ACN_OnSelectionChanged", reinterpret_cast<uintptr_t>(ours));
            }
        }
    }

    auto hk_send_matching(uint32_t id, uint32_t type, uintptr_t a3, uint8_t a4, uintptr_t a5) -> void
    {
        g_last_id = id;
        g_last_type = type & 0xff;
        PLH::FnCast(t_send_matching, &hk_send_matching)(id, type, a3, a4, a5);
    }

    auto detour(uint8_t* target, void* hook, uint64_t* tramp) -> bool
    {
        auto d = std::make_unique<PLH::x64Detour>(reinterpret_cast<uint64_t>(target), reinterpret_cast<uint64_t>(hook), tramp);
        if (!d->hook()) return false;
        g_detours.push_back(std::move(d));
        return true;
    }

    // ---------------------------------------------------------------- setup

    auto setup() -> void
    {
        Text t = main_text();
        std::string missing;
        auto one = [&](const Pattern& p) -> uint8_t* {
            auto hits = find_all(t, p, 2);
            if (hits.size() != 1)
            {
                missing += std::string(missing.empty() ? "" : ", ") + p.name + (hits.empty() ? " (no match)" : " (several matches)");
                return nullptr;
            }
            return hits[0];
        };

        auto solo_enter = one(P_SoloEnter);
        auto loading_done = one(P_LoadingDone);
        auto complete = one(P_Complete);
        auto leave = one(P_Leave);
        auto on_connect = one(P_OnConnect);
        auto on_loading = one(P_OnLoading);
        auto on_game_end = one(P_OnGameEnd);
        auto on_leave_res = one(P_OnLeaveRes);
        auto send_matching = one(P_SendMatchingStart);
        auto on_teleport_res = one(P_OnTeleportRes);
        auto send_teleport_completed = one(P_SendTeleportCompleted);
        auto set_item_notice = one(P_SetItemNotice);
        auto set_disable_hits = find_all(t, P_SetDisable, 2);

        // Optional: reading the selected id from the open screen.
        {
            auto boss = find_all(t, P_BossSolo, 2);
            auto dungeon = find_all(t, P_DungeonStart, 2);
            if (boss.size() == 1)
            {
                g_boss_layer_off = *reinterpret_cast<int32_t*>(boss[0] + 0x21);
                g_boss_id_off = *reinterpret_cast<int32_t*>(boss[0] + 0x2A);
            }
            if (dungeon.size() == 1) g_dungeon_row_off = *reinterpret_cast<int32_t*>(dungeon[0] + 0x1C);
            auto trait = find_all(t, P_TraitStart, 2);
            if (trait.size() == 1) g_trait_row_off = *reinterpret_cast<int32_t*>(trait[0] + 0x19);
            char buf[160];
            snprintf(buf, sizeof buf, "hunt/raid %s, dungeon %s, trait %s",
                     boss.size() == 1 ? "ok" : (boss.empty() ? "no match" : "several matches"),
                     dungeon.size() == 1 ? "ok" : (dungeon.empty() ? "no match" : "several matches"),
                     trait.size() == 1 ? "ok" : (trait.empty() ? "no match" : "several matches"));
            g_screen_status = buf;
        }

        // Optional: our dialog through the game's own popup setup.
        {
            auto open = find_all(t, P_OpenPopup, 2);
            auto setup = find_all(t, P_SetupPopup, 2);
            if (open.size() == 1 && setup.size() == 1)
            {
                g_open_popup = reinterpret_cast<OpenPopupFn>(open[0]);
                g_setup_popup = reinterpret_cast<SetupPopupFn>(setup[0]);
            }
            g_screen_status += (g_open_popup ? "; dialog ok" : "; dialog not found");
            auto remap = find_all(t, P_RemapControllerInput, 2);
            bool pad = remap.size() == 1 && detour(remap[0], reinterpret_cast<void*>(&hk_remap), &t_remap);
            if (!pad) t_remap = 0;
            g_screen_status += (pad ? "; controller key ok" : "; controller key not found");
            auto play = find_all(t, P_PlayAnimation, 2);
            bool opening = play.size() == 1 && detour(play[0], reinterpret_cast<void*>(&hk_play_anim), &t_play_anim);
            if (!opening) t_play_anim = 0;
            g_screen_status += (opening ? "; screen open ok" : "; screen open not found");
            auto diff = find_all(t, P_SetDifficult, 2);
            bool sel = diff.size() == 1 && detour(diff[0], reinterpret_cast<void*>(&hk_set_difficult), &t_set_difficult);
            if (!sel) t_set_difficult = 0;
            g_screen_status += (sel ? "; selection ok" : "; selection not found");
        }

        // The holder global and the player's offset in it: every match must agree on both.
        uintptr_t* holder = nullptr;
        uint8_t player_off = 0;
        for (auto hit : find_all(t, P_Holder, 1024))
        {
            auto ins = hit + HOLDER_MOV_OFFSET;
            auto disp = *reinterpret_cast<int32_t*>(ins + 3);
            auto addr = reinterpret_cast<uintptr_t*>(ins + 7 + disp);
            auto off = hit[HOLDER_PLAYER_DISP_OFFSET];
            if (!holder) { holder = addr; player_off = off; }
            else if (holder != addr || player_off != off)
            {
                holder = nullptr;
                missing += std::string(missing.empty() ? "" : ", ") + "ServerHolder (ambiguous)";
                break;
            }
        }
        if (holder) g_player_off = player_off;
        if (!holder && missing.find("ServerHolder") == std::string::npos)
        {
            missing += std::string(missing.empty() ? "" : ", ") + "ServerHolder (no match)";
        }

        // The dungeon manager's offset: every game call of SoloEnter set up this way must agree.
        if (solo_enter)
        {
            int32_t off = -1;
            for (auto hit : find_all(t, P_ManagerLea))
            {
                auto call = hit + 9;
                if (call + 5 + *reinterpret_cast<int32_t*>(call + 1) != solo_enter) continue;
                auto disp = *reinterpret_cast<int32_t*>(hit + 3);
                if (off == -1) off = disp;
                else if (off != disp) { off = -2; break; }
            }
            if (off > 0) g_manager_off = static_cast<uintptr_t>(off);
            else missing += std::string(missing.empty() ? "" : ", ") + P_ManagerLea.name + (off == -2 ? " (ambiguous)" : " (no match)");
        }

        if (!missing.empty())
        {
            g_status = "patterns not found: " + missing;
            return;
        }

        g_solo_enter = reinterpret_cast<SoloEnterFn>(solo_enter);
        g_loading_done = reinterpret_cast<LoadingDoneFn>(loading_done);
        g_complete = reinterpret_cast<CompleteFn>(complete);
        g_leave = reinterpret_cast<LeaveFn>(leave);
        g_send_teleport_completed = reinterpret_cast<SendTeleportCompletedFn>(send_teleport_completed);
        g_set_item_notice = reinterpret_cast<SetItemNoticeFn>(set_item_notice);
        g_holder = holder;

        bool ok = detour(on_connect, reinterpret_cast<void*>(&hk_on_connect), &t_on_connect) &&
                  detour(on_loading, reinterpret_cast<void*>(&hk_on_loading), &t_on_loading) &&
                  detour(on_game_end, reinterpret_cast<void*>(&hk_on_game_end), &t_on_game_end) &&
                  detour(on_leave_res, reinterpret_cast<void*>(&hk_on_leave_res), &t_on_leave_res) &&
                  detour(on_teleport_res, reinterpret_cast<void*>(&hk_on_teleport_res), &t_on_teleport_res) &&
                  detour(send_matching, reinterpret_cast<void*>(&hk_send_matching), &t_send_matching);
        // optional: without it Lua copies the state itself
        if (ok && set_disable_hits.size() == 1)
        {
            if (!detour(set_disable_hits[0], reinterpret_cast<void*>(&hk_set_disable), &t_set_disable)) t_set_disable = 0;
        }
        if (!ok)
        {
            for (auto& d : g_detours) d->unHook();
            g_detours.clear();
            g_status = "could not install hooks";
            return;
        }

        auto base = reinterpret_cast<uintptr_t>(GetModuleHandleW(nullptr));
        char buf[256];
        snprintf(buf, sizeof(buf), "ready (enter +%llX, complete +%llX, holder +%llX, player +%llX, manager +%llX)",
                 static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(solo_enter) - base),
                 static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(complete) - base),
                 static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(holder) - base),
                 static_cast<unsigned long long>(g_player_off),
                 static_cast<unsigned long long>(g_manager_off));
        g_status = buf;
        g_ready = true;
    }

    // ---------------------------------------------------------------- the skip

    // Returns {code, stage}. Stage: 0 ok, 1 enter, 2 loading, 3 complete, -1 not ready / no player.
    // Fill an open DPopupItemNotice (the game's "items received" popup) with the last skip's rewards.
    auto show_rewards(uintptr_t popup, const std::wstring& title, const std::wstring& text) -> bool
    {
        using namespace RC::Unreal;
        if (!g_set_item_notice || !popup || g_rewards.empty()) return false;
        static UClass* cls = UObjectGlobals::StaticFindObject<UClass*>(nullptr, nullptr, STR("/Script/DSClient.DPopupItemNotice"));
        auto obj = reinterpret_cast<UObject*>(popup);
        if (!cls || !obj->IsA(cls)) return false;

        constexpr size_t ITEM_SIZE = 0x28; // FDItemInfo: item id +0x00, uid +0x08, count +0x10, kind +0x21
        // FDItemInfo has no reflected fields, but its size is: if an update changed it, the layout above is wrong.
        static UScriptStruct* item = UObjectGlobals::StaticFindObject<UScriptStruct*>(nullptr, nullptr, STR("/Script/DS.DItemInfo"));
        if (!item || static_cast<size_t>(item->GetStructureSize()) != ITEM_SIZE) return false;
        std::vector<uint8_t> buf(ITEM_SIZE * g_rewards.size(), 0);
        for (size_t i = 0; i < g_rewards.size(); ++i)
        {
            auto e = buf.data() + i * ITEM_SIZE;
            *reinterpret_cast<uint64_t*>(e + 0x00) = g_rewards[i].cid;
            *reinterpret_cast<int32_t*>(e + 0x10) = static_cast<int32_t>(g_rewards[i].count);
        }
        ItemArray items{buf.data(), static_cast<int32_t>(g_rewards.size()), static_cast<int32_t>(g_rewards.size())};
        StringArg t{title.c_str(), static_cast<int32_t>(title.size() + 1), static_cast<int32_t>(title.size() + 1)};
        StringArg x{text.c_str(), static_cast<int32_t>(text.size() + 1), static_cast<int32_t>(text.size() + 1)};
        g_set_item_notice(popup, &t, &x, &items, ITEM_NOTICE_POPUP);
        return true;
    }

    // ---------------------------------------------------------------- our dialog

    auto child(RC::Unreal::UObject* o, const wchar_t* name) -> RC::Unreal::UObject*
    {
        if (!o) return nullptr;
        auto p = o->GetValuePtrByPropertyNameInChain<RC::Unreal::UObject*>(name);
        return p ? *p : nullptr;
    }

    auto set_text(RC::Unreal::UObject* w, const std::wstring& s) -> void
    {
        using namespace RC::Unreal;
        if (!w) return;
        auto fn = w->GetFunctionByNameInChain(STR("SetText"));
        if (!fn) return;
        struct { FText InText; } params{FText(s.c_str())};
        w->ProcessEvent(fn, &params);
    }

    auto set_visibility(RC::Unreal::UObject* w, uint8_t v) -> void
    {
        using namespace RC::Unreal;
        static UFunction* fn = UObjectGlobals::StaticFindObject<UFunction*>(nullptr, nullptr, STR("/Script/UMG.Widget:SetVisibility"));
        if (!fn || !w) return;
        struct { uint8_t InVisibility; } params{v};
        w->ProcessEvent(fn, &params);
    }

    auto is_visible(RC::Unreal::UObject* w) -> bool
    {
        using namespace RC::Unreal;
        static UFunction* fn = UObjectGlobals::StaticFindObject<UFunction*>(nullptr, nullptr, STR("/Script/UMG.Widget:IsVisible"));
        if (!fn || !w) return false;
        struct { bool ReturnValue; } params{false};
        w->ProcessEvent(fn, &params);
        return params.ReturnValue;
    }

    auto set_label(RC::Unreal::UObject* button, const std::wstring& s) -> void
    {
        set_text(child(button, STR("ContentText")), s);
        set_text(child(button, STR("OnlyText")), s);
    }

    // The local player's UI manager (UDsClientLocalPlayer::UIManager, a reflected property), which opens popups.
    auto ui_manager(RC::Unreal::UObject* player) -> uintptr_t
    {
        using namespace RC::Unreal;
        static UClass* cls = UObjectGlobals::StaticFindObject<UClass*>(nullptr, nullptr, STR("/Script/DSClient.DUIManager"));
        auto m = child(player, STR("UIManager"));
        return cls && m && m->IsA(cls) ? reinterpret_cast<uintptr_t>(m) : 0;
    }

    // Opens the game's "items received" popup and fills it with the skipped run's rewards, in one call.
    auto open_rewards(const std::wstring& title, const std::wstring& text) -> bool
    {
        using namespace RC::Unreal;
        if (!g_open_popup || g_rewards.empty()) return false;
        auto player = UObjectGlobals::FindFirstOf(STR("DsClientLocalPlayer"));
        if (!player) return false;
        auto manager = ui_manager(player);
        if (!manager) return false;
        uint64_t no_callback[8]{};
        auto popup = g_open_popup(manager, ITEM_NOTICE_POPUP, 0, 0, no_callback);
        return popup && show_rewards(popup, title, text);
    }

    auto open_dialog_widget() -> RC::Unreal::UObject*
    {
        auto p = g_dialog.Get();
        return p && is_visible(p) ? p : nullptr;
    }

    // Opens the game's dialog (popup type 48) and fills it through its own setup in the same call, so nothing else
    // is ever drawn in it. cancel empty: OK only. Returns the popup, or 0.
    auto open_dialog(const std::wstring& title, const std::wstring& text, const std::wstring& ok, const std::wstring& cancel) -> uintptr_t
    {
        using namespace RC::Unreal;
        if (!g_open_popup || !g_setup_popup || open_dialog_widget()) return 0;
        static UClass* cls = UObjectGlobals::StaticFindObject<UClass*>(nullptr, nullptr, STR("/Script/DSClient.DPopupPublicMultiPurpose"));
        auto player = UObjectGlobals::FindFirstOf(STR("DsClientLocalPlayer"));
        if (!cls || !player) return 0;
        auto manager = ui_manager(player);
        if (!manager) return 0;
        uint64_t no_callback[8]{};
        auto popup = g_open_popup(manager, DIALOG_POPUP, 0, 0, no_callback);
        auto obj = reinterpret_cast<UObject*>(popup);
        if (!popup || !obj->IsA(cls)) return 0;

        // The setup takes the text's buffer and frees it, so it gets one from the engine's allocator.
        auto n = static_cast<int32_t>(text.size() + 1);
        auto buf = static_cast<wchar_t*>(FMemory::Malloc(sizeof(wchar_t) * n));
        memcpy(buf, text.c_str(), sizeof(wchar_t) * n);
        StringArg arg{buf, n, n};
        g_setup_popup(popup, cancel.empty() ? 1 : 2, 0, &arg, LABEL_CONFIRM, LABEL_CANCEL);

        auto title_w = child(obj, STR("TitleText"));
        set_text(title_w, title);
        set_visibility(title_w, 4); // SelfHitTestInvisible: the setup hides it without a title id
        set_label(child(obj, STR("Button_Confirm")), ok);
        if (!cancel.empty()) set_label(child(obj, STR("Button_Cancel")), cancel);
        g_dialog = obj;
        return popup;
    }

    // New text for the open dialog (its timers tick); false once it is gone.
    auto update_dialog(const std::wstring& text, const std::wstring& ok) -> bool
    {
        auto p = open_dialog_widget();
        if (!p) return false;
        set_text(child(p, STR("DescriptionText")), text);
        set_label(child(p, STR("Button_Confirm")), ok);
        return true;
    }

    // Reads guarded against a bad pointer: 0 if anything is off.
    auto read_u32_chain(uintptr_t base, int32_t off1, int32_t off2, bool deref_twice) -> uint32_t
    {
        __try
        {
            auto p = *reinterpret_cast<uintptr_t*>(base + off1);
            if (!p) return 0;
            return deref_twice ? *reinterpret_cast<uint32_t*>(p) : *reinterpret_cast<uint32_t*>(p + off2);
        }
        __except (EXCEPTION_EXECUTE_HANDLER)
        {
            return 0;
        }
    }

    // The dungeon id the open Hunt/Raid or dungeon screen would start, or 0.
    auto screen_id(uintptr_t panel) -> uint32_t
    {
        using namespace RC::Unreal;
        if (!panel) return 0;
        static UClass* boss = UObjectGlobals::StaticFindObject<UClass*>(nullptr, nullptr, STR("/Script/DSClient.DPanelBossBase"));
        static UClass* dungeon = UObjectGlobals::StaticFindObject<UClass*>(nullptr, nullptr, STR("/Script/DSClient.DPanelDungeon"));
        auto obj = reinterpret_cast<UObject*>(panel);
        if (boss && g_boss_layer_off > 0 && obj->IsA(boss)) return read_u32_chain(panel, g_boss_layer_off, g_boss_id_off, false);
        if (dungeon && g_dungeon_row_off > 0 && obj->IsA(dungeon)) return read_u32_chain(panel, g_dungeon_row_off, 0, true);
        static UClass* trait = UObjectGlobals::StaticFindObject<UClass*>(nullptr, nullptr, STR("/Script/DSClient.DPanelDungeonAbility"));
        if (trait && g_trait_row_off > 0 && obj->IsA(trait)) return read_u32_chain(panel, g_trait_row_off, 0, true);
        return 0;
    }

    auto save_dir() -> std::string
    {
        namespace fs = std::filesystem;
        try
        {
            wchar_t exe[MAX_PATH]{};
            GetModuleFileNameW(nullptr, exe, MAX_PATH);
            // <game>\DS\Binaries\Win64\DSClient-Win64-Shipping.exe -> <game>\DS\Saved\SaveGames
            auto root = fs::path(exe).parent_path().parent_path().parent_path() / L"Saved" / L"SaveGames";
            fs::path best;
            fs::file_time_type best_time{};
            for (auto& e : fs::directory_iterator(root))
            {
                if (!e.is_directory()) continue;
                auto name = e.path().filename().wstring();
                if (name.empty() || !std::all_of(name.begin(), name.end(), [](wchar_t c) { return c >= L'0' && c <= L'9'; })) continue;
                auto newest = e.last_write_time();
                for (auto& f : fs::directory_iterator(e.path()))
                {
                    if (f.is_regular_file() && f.last_write_time() > newest) newest = f.last_write_time();
                }
                if (best.empty() || newest > best_time) { best = e.path(); best_time = newest; }
            }
            return best.empty() ? std::string{} : best.string();
        }
        catch (...)
        {
            return {};
        }
    }

    auto widen(const std::string& s) -> std::wstring
    {
        if (s.empty()) return {};
        int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
        std::wstring w(n, L'\0');
        MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), w.data(), n);
        return w;
    }

    auto rewards_text() -> std::string
    {
        std::string s;
        for (auto& r : g_rewards)
        {
            if (!s.empty()) s += ", ";
            s += std::to_string(r.cid) + " x" + std::to_string(r.count);
        }
        return s;
    }

    auto skip(uint32_t dungeon_id) -> std::pair<int64_t, int32_t>
    {
        if (!g_ready) return {-1, -1};
        uintptr_t mgr = dungeon_manager();
        if (!mgr) return {-2, -1};

        g_blocked_log.clear();
        g_rewards.clear();
        g_skipping = true;

        int64_t code = static_cast<int64_t>(g_solo_enter(mgr, dungeon_id) & 0xffffffff);
        int32_t stage = 0;
        if (code != 0)
        {
            stage = 1; // the server undoes a failed enter itself
        }
        else
        {
            // The game sends this once the dungeon map has loaded; it clears the server's pending
            // teleport and moves the server-side player into the dungeon.
            g_send_teleport_completed();
            code = static_cast<int64_t>(g_loading_done(mgr) & 0xffffffff);
            if (code != 0) stage = 2;
            else
            {
                code = g_complete(mgr);
                if (code != 0) stage = 3;
            }
            g_leave(mgr);                // always end the run on the server
            g_send_teleport_completed(); // and finish its teleport back to the field
        }

        g_skipping = false;
        g_block_until = GetTickCount64() + 3000;
        return {code, stage};
    }
} // namespace

class AutoClearNative : public CppUserModBase
{
  public:
    AutoClearNative() : CppUserModBase()
    {
        ModName = STR("AutoClear");
        ModVersion = STR("1.0");
        ModDescription = STR("Skips solo runs through the game's built-in server");
        ModAuthors = STR("AutoClear");
        setup();
        Output::send<LogLevel::Normal>(STR("[AutoClear native] {}\n"), to_wstring(g_status));
    }

    ~AutoClearNative() override
    {
        for (auto& d : g_detours) d->unHook();
        g_detours.clear();
    }

    auto on_lua_stop(StringViewType mod_name,
                     LuaMadeSimple::Lua&,
                     LuaMadeSimple::Lua&,
                     LuaMadeSimple::Lua&,
                     LuaMadeSimple::Lua*) -> void override
    {
        if (mod_name == STR("AutoClear")) g_lua = nullptr;
    }

    auto on_lua_start(StringViewType mod_name,
                      LuaMadeSimple::Lua& lua,
                      LuaMadeSimple::Lua& main_lua,
                      LuaMadeSimple::Lua&,
                      LuaMadeSimple::Lua* hook_lua) -> void override
    {
        if (mod_name != STR("AutoClear")) return;
        g_lua = hook_lua ? hook_lua : &main_lua;   // hook callbacks run on the game thread, as ours does

        lua.register_function("ACN_Ready", [](const LuaMadeSimple::Lua& l) -> int {
            l.set_bool(g_ready);
            return 1;
        });
        // ACN_SaveDir() -> string: the game's Steam Cloud-synced save folder (DS\Saved\SaveGames\<Steam account id>),
        // the one written to most recently if there are several, or "" if there is none.
        lua.register_function("ACN_SaveDir", [](const LuaMadeSimple::Lua& l) -> int {
            l.set_string(save_dir());
            return 1;
        });
        lua.register_function("ACN_Status", [](const LuaMadeSimple::Lua& l) -> int {
            l.set_string(g_status + "; screen ids: " + g_screen_status);
            return 1;
        });
        // ACN_Mirror(game button's DButton, our DButton) -> bool: from now on, whenever the game disables or enables
        // its button, ours gets the same call. False if the hook isn't available.
        lua.register_function("ACN_Mirror", [](const LuaMadeSimple::Lua& l) -> int {
            if (!l.is_integer())
            {
                l.throw_error("ACN_Mirror(ref address, our address): integers expected");
            }
            auto ref = reinterpret_cast<RC::Unreal::UObject*>(static_cast<uintptr_t>(l.get_integer()));
            auto ours = reinterpret_cast<RC::Unreal::UObject*>(static_cast<uintptr_t>(l.get_integer()));
            RC::Unreal::UObject* ours_key = nullptr;
            if (l.is_integer()) ours_key = reinterpret_cast<RC::Unreal::UObject*>(static_cast<uintptr_t>(l.get_integer()));
            if (!t_set_disable || !ref || !ours)
            {
                l.set_bool(false);
                return 1;
            }
            // drop pairs whose buttons are gone, and any earlier pair for either button
            std::erase_if(g_mirrors, [&](Mirror& m) {
                auto r = m.ref.Get();
                auto o = m.ours.Get();
                return !r || !o || r == ref || o == ours;
            });
            Mirror m;
            m.ref = ref;
            m.ours = ours;
            if (ours_key) m.ours_key = ours_key;
            g_mirrors.push_back(m);
            l.set_bool(true);
            return 1;
        });
        lua.register_function("ACN_ScreenId", [](const LuaMadeSimple::Lua& l) -> int {
            if (!l.is_integer())
            {
                l.throw_error("ACN_ScreenId(panel address): integer expected");
            }
            l.set_integer(screen_id(static_cast<uintptr_t>(l.get_integer())));
            return 1;
        });
        lua.register_function("ACN_LastStart", [](const LuaMadeSimple::Lua& l) -> int {
            l.set_integer(g_last_id);
            l.set_integer(g_last_type);
            return 2;
        });
        lua.register_function("ACN_Blocked", [](const LuaMadeSimple::Lua& l) -> int {
            l.set_string(g_blocked_log);
            return 1;
        });
        lua.register_function("ACN_Rewards", [](const LuaMadeSimple::Lua& l) -> int {
            l.set_integer(static_cast<int64_t>(g_rewards.size()));
            l.set_string(rewards_text());
            return 2;
        });
        // ACN_OpenRewards(title, text) -> bool: the game's "items received" popup with the last skip's rewards.
        lua.register_function("ACN_OpenRewards", [](const LuaMadeSimple::Lua& l) -> int {
            std::string title = l.is_string() ? std::string(l.get_string()) : std::string("Auto Clear");
            std::string text = l.is_string() ? std::string(l.get_string()) : std::string();
            l.set_bool(open_rewards(widen(title), widen(text)));
            return 1;
        });
        lua.register_function("ACN_ShowRewards", [](const LuaMadeSimple::Lua& l) -> int {
            if (!l.is_integer())
            {
                l.throw_error("ACN_ShowRewards(popup address, title, text): integer expected");
            }
            auto popup = static_cast<uintptr_t>(l.get_integer());
            std::string title = l.is_string() ? std::string(l.get_string()) : std::string("Auto Clear");
            std::string text = l.is_string() ? std::string(l.get_string()) : std::string();
            l.set_bool(show_rewards(popup, widen(title), widen(text)));
            return 1;
        });
        // ACN_OpenDialog(title, text, ok label, cancel label or "") -> popup address, or 0: the game's dialog, filled
        // through its own setup as it opens.
        lua.register_function("ACN_OpenDialog", [](const LuaMadeSimple::Lua& l) -> int {
            std::string v[4];
            for (auto& x : v) if (l.is_string()) x = std::string(l.get_string());
            l.set_integer(static_cast<int64_t>(open_dialog(widen(v[0]), widen(v[1]), widen(v[2]), widen(v[3]))));
            return 1;
        });
        // ACN_PadTarget(our DButtonCommon address or 0, key name) -> bool: the button the controller key presses
        // (0: none). False if the hook is not in place (the Lua side then checks the key itself).
        lua.register_function("ACN_PadTarget", [](const LuaMadeSimple::Lua& l) -> int {
            using namespace RC::Unreal;
            auto addr = l.is_integer() ? static_cast<uintptr_t>(l.get_integer()) : 0;
            std::string key = l.is_string() ? std::string(l.get_string()) : std::string("Gamepad_LeftThumbstick");
            if (!t_remap) { l.set_bool(false); return 1; }
            auto wkey = widen(key);
            g_pad_key = FName(wkey.c_str(), FNAME_Find).GetComparisonIndex().ToUnstableInt();
            if (addr) g_pad_target = reinterpret_cast<UObject*>(addr);
            else g_pad_target = static_cast<UObject*>(nullptr);
            l.set_bool(true);
            return 1;
        });
        // ACN_WatchScreens("ClassA_C,ClassB_C") -> bool: call the global ACN_OnScreenOpening(address) when one of these
        // screens starts its intro. False if the hook is not in place.
        lua.register_function("ACN_WatchScreens", [](const LuaMadeSimple::Lua& l) -> int {
            using namespace RC::Unreal;
            std::string list = l.is_string() ? std::string(l.get_string()) : std::string();
            g_screen_classes.clear();
            size_t at = 0;
            while (at <= list.size())
            {
                size_t comma = list.find(',', at);
                if (comma == std::string::npos) comma = list.size();
                if (comma > at)
                {
                    auto w = widen(list.substr(at, comma - at));
                    g_screen_classes.push_back(FName(w.c_str(), FNAME_Add).GetComparisonIndex().ToUnstableInt());
                }
                at = comma + 1;
            }
            l.set_bool(t_play_anim != 0);
            return 1;
        });
        // ACN_DialogOpen() -> bool: our dialog is still on screen.
        lua.register_function("ACN_DialogOpen", [](const LuaMadeSimple::Lua& l) -> int {
            l.set_bool(open_dialog_widget() != nullptr);
            return 1;
        });
        // ACN_UpdateDialog(text, ok label) -> bool: false once our dialog is closed.
        lua.register_function("ACN_UpdateDialog", [](const LuaMadeSimple::Lua& l) -> int {
            std::string text = l.is_string() ? std::string(l.get_string()) : std::string();
            std::string ok = l.is_string() ? std::string(l.get_string()) : std::string("OK");
            l.set_bool(update_dialog(widen(text), widen(ok)));
            return 1;
        });
        lua.register_function("ACN_Skip", [](const LuaMadeSimple::Lua& l) -> int {
            if (!l.is_integer())
            {
                l.throw_error("ACN_Skip(id): id must be an integer");
            }
            auto id = static_cast<uint32_t>(l.get_integer());
            auto [code, stage] = skip(id);
            l.set_integer(code);
            l.set_integer(stage);
            return 2;
        });
    }

  private:
    static auto to_wstring(const std::string& s) -> std::wstring
    {
        return std::wstring(s.begin(), s.end());
    }
};

#define AUTOCLEAR_API __declspec(dllexport)
extern "C"
{
    AUTOCLEAR_API CppUserModBase* start_mod()
    {
        return new AutoClearNative();
    }

    AUTOCLEAR_API void uninstall_mod(CppUserModBase* mod)
    {
        delete mod;
    }
}
