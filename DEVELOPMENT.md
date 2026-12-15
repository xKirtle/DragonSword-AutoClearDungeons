# Development notes

What the game does underneath, and what was learned building Auto Clear. The game is Unreal Engine 5.3.2
(`DSClient-Win64-Shipping.exe`), modded with UE4SS 4.0: a Lua script for the UI and bookkeeping, and a C++ mod (`native/`) for everything that
touches the game's own code.

## Before release

- [x] Idle test: 15 minutes on the Hunt screen with the Auto Clear button, no crash or errors (15 Dec 2026)
- [x] Raids: a Solo win counts and the skip works (Steelheart Fortress Defense Normal, #200001; win made with
  `AutoClearTestKill`, then set to 3 wins). Not tried with `PLAY_RUNS = true`.
- [x] Reading the id from the screen: Hunts and dungeons, every difficulty, change with the selection (15 Dec 2026)
- [x] After a skip: teleporting, starting a normal run and quest progress still work (15 Dec 2026)
- [x] Wins counted from the native run-end report (`ACN_OnRunEnd`): a won Solo run ends with type 4 and counts; an
      abandoned one sends no result and doesn't (15 Dec 2026)
- [x] Without the native part: no button, and an error in the log (15 Dec 2026)
- [x] Trait dungeons: `DPanelDungeonAbility`'s dungeon id read natively; button, dialog and names (15 Dec 2026)
- [x] Trait dungeons: a Solo win counts, and a skip works once unlocked (15 Dec 2026)

## The game

- **Server in the client.** The Steam build runs its game server in process (`FDsClientServerEmulator`). Dungeon
  results, drops and inventory are native C++ that is not exposed to UE4SS: `GC2WS_*` / `WS2GC_*` protobuf messages,
  e.g. `GC2WS_SOLO_DUNGEON_COMPLETE_REQ`. The save is an encrypted `.db`.
- **Rewards cannot be faked from Lua.** The result popup only displays what the server sent. Granting rewards
  without a run needs a C++ mod that builds the server's request itself (see "Skipping the run" below).
- **Names.** Hunts are `Suppresion` internally (`DPanelDungeonSuppresion`, `DLayerDungeonSuppresionLobby`), Raids
  are `DPanelDungeonRaidV2` (the older `DPanelDungeonRaid` is unused). Both derive from `DPanelBossBase` (`OnReleasedSinglePlayButton`,
  `OnReleasedMultiPlayButton`, `LayerLobby` with `TextTitle`, `TextDifficult`, `ButtonLeft` = Multiplayer,
  `ButtonRight` = Solo). Dungeons use `DPanelDungeon` (list, difficulties, `DButton_Start`); Trait dungeons use
  `DPanelDungeonAbility` (`BtnStart`).
- **Stats are protected.** HP and stats are `FDsSecureInt` / `FDsSecureFloat` (encrypted, cheat-detected): do not
  write them.

## Winning a run

- `Default__DETUtil:ETMonsterKillInServer(pc, GroupID, { TagName = FName("Monster.HPKill") })` defeats the monsters
  of a spawn group the way a real kill does. `GroupID` is `monster.SpawnableActorComponent.ExtraInfo.GroupID` on a
  `DsMonsterCharacter`.
- `Monster.DestroyKill` removes the boss **without** a win and soft-locks the run. An empty tag does nothing.
  `DsCheatManager:KillAllMonsters` and `ServerCheat("...")` do nothing.
- The win: the server's `WS2GC_DUNGEON_GAME_END_NTY` (ret, region_cid, play_end_type). `play_end_type` is `EDungeonEndType`: 1 DIE, 2 ANNIHILATION, 3 GIVE_UP,
  4 COMPLETED, 5 RE_TRY (sent when Retry is pressed after a run, so a won run reports 4 and then 5), 6 END,
  7 CONTENTS_OFF. Only 4 counts as a win. The
  native part hooks the client's handler and reports each played run's end to Lua (`ACN_OnRunEnd`, with the dungeon
  id and start type of the last `MATCHING_START`). Earlier versions hooked the result screen's victory effect
  (`DPopupDungeonResult_C:Fx_UI_Result_Victory01_Event`), which needed its class loaded first.
- Retry: `DPopupDungeonResult:OnReleasedRetryButton` (also `DLayerPanelIngameDungeonRetry`). A retried run goes
  through `OnReleasedSinglePlayButton` again.

## Dungeons

- Started from `DPanelDungeon` (`OnReleaseStartButton`, then a team screen `DLayerDungeonParty`), maps under
  `/Maps/Dungeon/single/`. Trait dungeons: `DPanelDungeonAbility` (`TextTitle`, `TextDifficult`, `BtnStart`).
- The dungeon screen's selection: the `DungeonList` entry (`DDungeonLevelUserWidget.DungeonTitle`) for which
  `UserObjectListEntryLibrary:IsListItemSelected` is true, and the checked `listCanvasBoxDifficult` tab
  (`DifficultTab:IsChecked()`), whose text is the same index of `listCanvasBoxDiffText`.
- **Monsters only exist once you enter their room.** Forgotten Catacomb: group 1 (room 1), 200-202, 301-306, 401,
  then the boss (`Skeleton_commander_1floor`, group 4). Defeating a room's groups with `Monster.HPKill` opens its
  door, and the boss win plays the same `Fx_UI_Result_Victory01_Event`. Auto Clear defeats each new group as it
  appears, once; the player walks. Defeated monsters stay in `FindAllOf` for a while.

## The UI

- **Button.** A second `DUWG_ButtonCommon_C` (`UDButtonCommon`) made with `WidgetBlueprintLibrary:Create`, wrapped in
  a `SizeBox` and inserted above Solo Mode in its `VerticalBox` (Solo's own parent is a `SizeBox`, which takes one
  child). The label is `OnlyText`. Clicks arrive through `DButtonCommon:OnButtonReleased`.
- **The screen survives being hidden** (e.g. while picking a team): reuse a button already in the layout instead of
  adding another.
- **Controller.** Buttons have a `ButtonActionInputType` (`EActionInputType`: 102 Solo/A, 105 Multiplayer/X,
  106 reward list/Y). R3 is used by the Hunt screen too. Stick clicks have no UI action, so the native part hooks
  `UGameViewportClient::RemapControllerInput` (every controller key passes through it) and presses our button.
- **Key icon.** The game only manages `DUWGKey` for buttons with a UI action. The mod mirrors Solo's icon state
  (switcher page 2 = controller) and sets `MainPad_*` to `Icon_Pad_L_Push_Sprite` at 0.8 scale.
- **Dialog.** The game's generic confirm popup (`DENM_PopupPanelType` 48 = `PublicMultiPurpose`, widget
  `DPublicPopup_DefVertical_C`). `Default__DCustomUtil:OpenNoticeString(text, 48)` opens it but never sets it up (a
  Korean placeholder shows); the native part opens it through the popup manager and fills it through the game's
  own setup function in the same call.
  `OnReleasedOkButton` / `OnReleasedCancelButton` / `OnReleasedCloseButton` report the choice. Type 52
  (`NoticeTransparent`) is the toast used for notices.

## Crashes to avoid

Touching a widget the game is destroying crashes the game, and `pcall` cannot catch it (an access violation inside
UE4SS). It has happened in these ways:

- **Map loads.** Widgets cached from the Hunt screen were read every 50 ms while the dungeon loaded. Now every UI
  reference is dropped in `RegisterLoadMapPreHook`, and nothing touches the UI until the map is loaded.
- **Closing popups.** Searching for popups with `FindAllOf` every 10 ms found one being torn down. Now the mod only
  touches the one dialog it opened, a few times, and ignores the button while a dialog is still on screen.

- **Object scans in dungeons.** Scanning every object (`ForEachUObject`) once a second while waiting for a boss
  stuttered the game and crashed it in a dungeon. The mod no longer scans at all during play.

- **Closed screens.** `IsVisible()` only reads a widget's own flag, and a closed screen keeps it. The mod kept
  updating the button of a detached dungeon screen until garbage collection freed it about a minute later. A screen
  now counts as open only if it and every parent up to a widget in the viewport are visible (`on_screen`).

- **Timers on two threads.** `LoopAsync` and `ExecuteWithDelay` run their Lua on a UE4SS worker thread that shares
  the script's Lua state with the game thread. Idling on a Hunt screen for a few minutes (a 50 ms and a 500 ms poll
  hopping between threads) corrupted the Lua state: an access violation inside the Lua VM. All timers now use
  `LoopInGameThreadWithDelay` / `ExecuteInGameThreadWithDelay` (wrapped as `every()`), so mod Lua only runs on the
  game thread.

Rule of thumb: use only game-thread timers, hold widget references only while their screen is confirmed open (attached, not just "visible"), never poll `FindAllOf` fast, and
never scan every object during play.

## Skipping the run (native part)

**Score.** The built-in server keeps a best score per dungeon (`tb_dungeon_rank`, up to 60000 on Hunts). It is saved
by the game's run-result handler (`OnGameEnd`, FUN_14607b350 → FUN_145fef490), from the client's own tally of the
run, and only when higher than the stored one. A skip blocks that handler (it only copies the rewards out), so a
skipped run never writes a score; a played run (`PLAY_RUNS`) scores as usual.

`native/` is a UE4SS C++ mod (`dlls/main.dll`) that drives the in-process server through a whole solo run: enter,
teleport completed, loading done, complete, leave, teleport completed. It blocks the game's travel, loading and
result handlers meanwhile, so the server grants rewards, clear counts and quest progress with no loading screen. The
rewards are read from the blocked result message and shown in the game's own "items received" popup (`DPopupItemNotice`, type 23). Every
function is found by byte pattern; after a game update the log says which pattern is missing, and the dialog says
runs can't be skipped (played runs are opt-in, `PLAY_RUNS`). Details and addresses: `research/NOTES.md`.

The selected content's dungeon id comes from the open screen, at the spot the game's own buttons read it:
`DPanelBossBase::OnReleasedSinglePlayButton` passes `*(u32*)(LayerLobby + 0x3EC)` (LayerLobby is the panel's
`+0x468`), and `DPanelDungeon::OnReleaseStartButton` passes `**(u32**)(panel + 0x500)`, both to the matching
manager. The DLL finds those two handlers by pattern and takes the offsets from their instructions, so a layout
change in an update is picked up as long as the code keeps its shape. Trait dungeons (`DPanelDungeonAbility`)
aren't read yet; they use the id recorded when you start one by hand.

Build (Visual Studio 2022 with the C++ workload, Rust for UE4SS's patternsleuth, RE-UE4SS at the commit in the
UE4SS.log header):

    cmake -B native/build -G "Visual Studio 17 2022" -A x64 -DRE_UE4SS_DIR=<RE-UE4SS checkout>
    cmake --build native/build --config Game__Shipping__Win64 --target AutoClearNative

`tools/install.ps1` copies the DLL when the game is closed.

## Research tools

- `AutoClearProbe`: hooks dungeon, reward and UI functions and logs them to `UE4SS.log`. Console `acp ...`;
  F9 kills the boss with `Monster.HPKill`. Enable it by renaming `disabled.txt` to `enabled.txt`.
- `AutoClearTestKill`: F9 defeats every monster spawned so far (`ETMonsterKillInServer`, `Monster.HPKill`, per
  spawn group), so a run ends as a normal win; press again for later waves. Install by copying it into `Mods` with an
  `enabled.txt`. Test only: it is not in the release zip.
- Header dump: Ctrl+H in game (Keybinds mod) writes `ue4ss\CXXHeaderDump`.
- Pak listing: `tools\paktool.ps1 list` in the English VO project lists the game's assets.
