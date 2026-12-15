# DragonSword Awakening: Auto Clear

An unofficial mod for **DragonSword Awakening** (Steam, Windows) that lets you skip content you have already
mastered. Win a Hunt, Raid or dungeon on a difficulty a few times yourself, and an **Auto Clear** button on its screen
finishes further runs for you: no loading screen, no fighting, the game's normal rewards. A limited number of times
per hour.

Not affiliated with the game's developer or publisher. Use at your own risk; back up your save before installing.

## Features

- **Opt-in.** Nothing changes about the game's own buttons. Auto Clear is a separate button, above **Solo Mode** (or
  **Start** on the dungeon screen).
- **Earned.** Each boss or dungeon unlocks per difficulty after 3 Solo wins (`CLEARS_TO_UNLOCK`).
- **Limited.** 10 Auto Clears in any hour (`MAX_AUTO_PER_HOUR`). Each charge comes back one hour after it was used.
- **The game's own rewards.** The mod creates no items. It takes the game's built-in server through the same steps
  as a finished run, so the game rolls the drops, counts the clear and updates quests exactly as if you had played.
- **Leaves your records alone.** A skipped run doesn't write a score, so your best score on a Hunt is untouched.
- **Solo only.** Multiplayer runs are never touched or counted.
- **Controller support.** **L3** (click the left stick) presses Auto Clear.

| Content | Status |
| --- | --- |
| Hunts | Working |
| Dungeons (Goblin Bandits' Cave, Corrupted Bedchamber, ...) | Working |
| Raids | Working |
| Currency dungeons | Working |
| Trait dungeons | Working |

## Requirements

- DragonSword Awakening on Steam (Windows).
- [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) **4.x** (tested with 4.0.0).

## Install

1. **Install UE4SS** if you don't have it: download the latest 4.x release from the UE4SS GitHub page and extract it
   into the game's `DS\Binaries\Win64` folder (next to `DSClient-Win64-Shipping.exe`). In Steam: right-click the
   game, **Manage > Browse local files**, then open `DS\Binaries\Win64`.
2. **Extract the release zip into the game's folder** (the one with `DS` in it; in Steam: right-click the game,
   **Manage > Browse local files**). It puts the mod in `DS\Binaries\Win64\ue4ss\Mods\AutoClear`, with
   `Scripts\main.lua`, `dlls\main.dll` and `enabled.txt`; all three are needed.
3. **Start the game.** The mod is active once you reach the main menu.

To check it loaded, open `DS\Binaries\Win64\ue4ss\UE4SS.log` and look for a line like
`[AutoClear] native part: ready (...)`.

## How to use

1. **Win in Solo Mode.** Every Solo win of a Hunt, Raid or dungeon counts for that boss and difficulty; a small notice
   shows the count.
2. **Open its screen.** The button reads `Auto Clear` until that difficulty is unlocked, then `Auto Clear (9/10)`:
   your charges left this hour. It's greyed out, like Solo Mode, on difficulties the game itself hasn't unlocked.
3. **Press it** (or L3). A dialog shows your charges and when the next one comes back, or how many more wins a locked
   difficulty needs.
4. **Start.** The run is cleared at once and the game's "items received" popup lists your rewards.

**F7** shows your status. In the UE4SS console (F10), `autoclear list` lists every boss and dungeon with its wins.

## Settings

Edit the `CONFIG` table at the top of `AutoClear\Scripts\main.lua` (a text editor is fine), then restart the game:

| Setting | Default | What it does |
| --- | --- | --- |
| `CLEARS_TO_UNLOCK` | 3 | Solo wins that unlock a boss or dungeon on a difficulty |
| `MAX_AUTO_PER_HOUR` | 10 | Auto Clears in any hour |
| `PLAY_RUNS` | false | play each run and win it automatically instead of skipping it (see below) |
| `PAD_KEY` | `Gamepad_LeftThumbstick` | controller button for Auto Clear (L3) |
| `STATUS_KEY` | F7 | show the status |

Your wins and used charges are saved in `AutoClear.sav`, next to the game's own saves in
`DS\Saved\SaveGames\<your Steam account id>\`, so **Steam Cloud syncs them** between your PCs like your save
(it's the mod's own text file; the game never reads it). They're kept by the game's internal dungeon id, so they
don't depend on the game's language. Steam syncs when the game starts and closes: close the game on one PC before
playing on another. Earlier test builds kept them in `AutoClear\clears.txt`; the mod moves that file over by
itself.

## After a game update

Part of the mod (`dlls\main.dll`) calls into the game's code directly, so a game update can break it. The mod is
built to fail safely: whatever it can't find is switched off, and the log says what.

- **The button is gone:** the DLL didn't load. Look for `[AutoClear]` errors in `UE4SS.log`, and check for a
  newer version of the mod.
- **The dialog says runs can't be skipped:** the skipping code wasn't found. As a stopgap, set `PLAY_RUNS = true`.
  Start then plays the run and wins it for you: in a Hunt the boss is defeated a few seconds after it loads; in a
  dungeon each room's monsters are defeated as you walk in, and you still walk to the boss. With `PLAY_RUNS`,
  pressing **Retry** on the result screen auto-clears again while you have charges; **F6** stops.
- **L3 doesn't press the button:** the controller hook wasn't found; the mouse still works.

Please report what the log says along with the game version.

## Uninstall

Delete `DS\Binaries\Win64\ue4ss\Mods\AutoClear`. Everything the mod gave you came from the game's own reward
system, so it stays in your inventory. To also remove your Auto Clear progress, delete `AutoClear.sav` from
`DS\Saved\SaveGames\<your Steam account id>\` (only that file; the others are the game's save).

## FAQ

**Is this cheating?** It's a single-player convenience: you have to beat content yourself before you can skip it, and
you get exactly what a normal clear gives. It never touches multiplayer.

**Does it change my save?** Only the way a normal clear does: the game itself grants the rewards and counts the
clear. The mod's own data is in its own file, `AutoClear.sav`.

**Why a limit per hour?** To keep farming from replacing the game. Raise `MAX_AUTO_PER_HOUR` if you disagree.

## For developers

- `AutoClear/`: the mod (Lua script; the built DLL goes in `dlls/`).
- `native/`: the C++ part, a UE4SS C++ mod built against
  [RE-UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) (see `DEVELOPMENT.md` for the build).
- `tools/install.ps1`: builds nothing, copies the mod (and the built DLL, with the game closed) into the game.
- `AutoClearProbe/`: the logging mod used to research the game (not needed to play).
- `AutoClearTestKill/`: a test cheat, F9 defeats the spawned monsters so a run ends as a win (not needed to play).
- `research/`: notes, the game's extracted message schema and scripts used to find its functions.
- `DEVELOPMENT.md`: how the game works underneath, what was learned, and the release checklist.

## License

[MIT](LICENSE). DragonSword Awakening and its assets belong to their owners; this mod contains none of them.
