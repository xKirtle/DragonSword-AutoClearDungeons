# DragonSword Awakening: Auto Clear

An unofficial fan mod for **DragonSword Awakening** (Steam) that lets you skip the fighting in content you have
already beaten. Once you have won a Hunt on a difficulty a few times yourself, an **Auto Clear** button on its screen
starts a run that wins itself and pays out the game's normal rewards, a limited number of times per hour.

Not affiliated with the game's developer or publisher.

## What it does

- **Opt-in, per run.** Hunts play exactly as before. Auto Clear is a separate button, above **Solo Mode**.
- **Earned.** Each boss and difficulty unlocks after 3 manual Solo wins (`CLEARS_TO_UNLOCK`).
- **Capped.** 10 auto-clears in any hour (`MAX_AUTO_PER_HOUR`). Each charge comes back one hour after it was used.
- **The game's own rewards.** The mod does not create items. It wins the run the way the game's own scripts defeat a
  monster, and the game rolls drops, counts the clear and shows its normal result screen.
- **Single player only.** Multiplayer runs are never touched or counted.

The button reads `Auto Clear (7/10)` (charges left this hour). Clicking it, or pressing **L3** on a controller, opens
a dialog with the charges and recharge timers, or with how many more wins a locked boss needs. **Start** enters the
run; about 3 seconds after it loads, the boss is defeated. In a dungeon, each room's monsters are defeated as soon
as you walk in, so you only run from room to room to the boss. Pressing **Retry** on the result screen auto-clears again
while charges are left.

| Content | Played (Lua) | Skipped (native part) |
| --- | --- | --- |
| Hunts | Working, tested in game | Working, tested in game (Furcas): rewards shown in the game's item popup |
| Raids | Not tested yet | Not tested yet |
| Dungeons (Goblin Bandits' Cave, ...) | Working, tested in game (Corrupted Bedchamber) | Not tested yet |

With the native part installed (`dlls/main.dll`, `SKIP_RUN = true`), Start skips the run entirely: no loading screen,
the game's own server logic grants the rewards and counts the clear, and the items are shown in the game's popup.
Each boss or dungeon needs one manual win after installing it, so the mod learns the game's id for it; until then
(and if the native part does not load, e.g. after a game update) Start plays the run as above.

### Before release

- [ ] Idle test: leave the game on a screen with the Auto Clear button for 10+ minutes without a crash (fix for the
      Lua timers running on two threads, 15 Dec 2026)
- [ ] Raids: unlock and Auto Clear a Raid, played and skipped
- [ ] Dungeons: skip a dungeon run
- [ ] After a skip: teleporting, starting a normal run and quest progress still work
- [ ] Set `SKIP_RUN = false` as the shipped default (played runs stay the default; skipping is opt-in, since it
      breaks with game updates). It is on only for testing.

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
| `SKIP_RUN` | true | skip runs with the native part when it is installed |
| `USE_DIALOG` | true | the button opens the dialog first |
| `AUTO_REPEAT` | false | press Retry by itself after an auto-won run |
| `PAD_KEY` | `Gamepad_LeftThumbstick` | controller button for Auto Clear (L3) |
| `STOP_KEY` / `STATUS_KEY` | F6 / F7 | stop an auto-clear / show status |

Win counts and used charges are kept in `AutoClear\clears.txt`.

Console commands (F10): `autoclear` (status), `autoclear list` (every boss and its wins).

## Repository

- `AutoClear/`: the mod.
- `AutoClearProbe/`: the logging mod used to research the game (not needed to play; ships disabled).
- `tools/install.ps1`: copies the mod into the game.
- `DEVELOPMENT.md`: how the game works underneath, and what was learned building this.
