# DragonSword Awakening: Auto Clear

An unofficial fan mod for **DragonSword Awakening** (Steam) that lets you skip the fighting in content you have
already beaten. Once you have won a Hunt on a difficulty a few times yourself, an **Auto Clear** button on its screen
starts a run that wins itself and pays out the game's normal rewards, a limited number of times per hour.

Not affiliated with the game's developer or publisher.

## What it does

- **Opt-in, per run.** Hunts play exactly as before. Auto Clear is a separate button, above **Solo Mode**.
- **Earned.** Each boss and difficulty unlocks after 3 manual Solo wins (`CLEARS_TO_UNLOCK`).
- **Capped.** 10 auto-clears in any hour (`MAX_AUTO_PER_HOUR`). Each charge comes back one hour after it was used.
- **The game's own rewards.** The mod does not create items. It runs the game's own server logic for a finished run,
  so the game rolls the drops, counts the clear and updates quests as if you had played it.
- **Single player only.** Multiplayer runs are never touched or counted.

The button reads `Auto Clear (7/10)` (charges left this hour). Clicking it, or pressing **L3** on a controller, opens
a dialog with the charges and recharge timers, or with how many more wins a locked boss needs. **Start** skips the
run: no loading screen, and the rewards appear in the game's "items received" popup. If a run can't be skipped, the
dialog says why and offers only OK; the mod never plays a run unless you set `PLAY_RUNS`.

Skipping needs the native part (`dlls/main.dll`), which reads the selected boss or dungeon from the open screen and
calls into the game's code directly. A game update can break it: the log then says what is missing, and the dialog
says runs can't be skipped.

**After a game update, as a last resort:** set `PLAY_RUNS = true` in `AutoClear\Scripts\main.lua`. Start then plays
the run and wins it for you: about 3 seconds after a Hunt loads the boss is defeated, and in a dungeon each room's
monsters are defeated as you walk in (you still walk from room to room to the boss). This mode only uses the game's
scripting, so it survives most updates.

| Content | Skipped (default) | Played (`PLAY_RUNS = true`) |
| --- | --- | --- |
| Hunts | Working, tested in game (Furcas) | Working, tested in game |
| Raids | Not tested yet | Not tested yet |
| Dungeons (Goblin Bandits' Cave, ...) | Working, tested in game (Corrupted Bedchamber) | Working, tested in game (Corrupted Bedchamber) |
| Gold/EXP dungeons | Only after a run started by hand (the screen isn't read yet) | Not tested yet |

### Before release

- [ ] Idle test: leave the game on a screen with the Auto Clear button for 10+ minutes without a crash (fix for the
      Lua timers running on two threads, 15 Dec 2026)
- [ ] Raids: unlock and Auto Clear a Raid, skipped and with `PLAY_RUNS = true`
- [x] Reading the id from the screen: Hunts and dungeons, every difficulty, change with the selection (15 Dec 2026)
- [ ] Skipping content whose id was never recorded from a run started by hand
- [ ] After a skip: teleporting, starting a normal run and quest progress still work
- [ ] Without the native part: the dialog says runs can't be skipped

## Install

Needs [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) 4.x installed in the game (`DS\Binaries\Win64`).

Copy the `AutoClear` folder into `DS\Binaries\Win64\ue4ss\Mods\` (or run `tools\install.ps1`), then start the game,
or press Ctrl+R in game to reload Lua mods.

## Settings

The `CONFIG` table at the top of `AutoClear\Scripts\main.lua`:

| Setting | Default | |
| --- | --- | --- |
| `CLEARS_TO_UNLOCK` | 3 | manual wins that unlock a boss and difficulty |
| `MAX_AUTO_PER_HOUR` | 10 | auto-clears in any hour |
| `PLAY_RUNS` | false | play each run and win it instead of skipping it (a last resort after a game update) |
| `USE_DIALOG` | true | the button opens the dialog first |
| `AUTO_REPEAT` | false | with `PLAY_RUNS`: press Retry by itself after an auto-won run |
| `PAD_KEY` | `Gamepad_LeftThumbstick` | controller button for Auto Clear (L3) |
| `STOP_KEY` / `STATUS_KEY` | F6 / F7 | stop an auto-clear / show status |

Win counts and used charges are kept in `AutoClear\clears.txt`, per the game's dungeon id (`#100001`, with a
`name:` line saying which boss and difficulty it is), so they don't depend on the game's language. Without the
native part the mod can't see ids and counts wins under the on-screen name instead; those move to the id the first
time the native part sees that content. Files from older versions are converted on load (`clears.txt.bak` keeps the
old one).

Console commands (F10): `autoclear` (status), `autoclear list` (every boss and its wins).

## Repository

- `AutoClear/`: the mod.
- `AutoClearProbe/`: the logging mod used to research the game (not needed to play; ships disabled).
- `tools/install.ps1`: copies the mod into the game.
- `DEVELOPMENT.md`: how the game works underneath, and what was learned building this.
