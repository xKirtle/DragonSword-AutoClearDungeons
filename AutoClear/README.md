# AutoClear (DragonSword: Awakening, UE4SS Lua mod)

Adds an **Auto Clear** button to the Hunt and Raid screens. Once you have beaten a boss on a difficulty yourself a few
times, the button starts a single-player run that is won for you: the boss is defeated through the game's own
server-side kill, so the game rolls the drops, counts the clear and shows its normal result screen. Runs started with
the game's own buttons are played normally.

## Install

Needs [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) (tested with v4.0.0) in `DS\Binaries\Win64\`.
Copy the `AutoClear` folder into `DS\Binaries\Win64\ue4ss\Mods\` with an empty `enabled.txt` in it, then start the
game (or press Ctrl+R in game to reload the Lua mods).

## Use

- Win a Hunt or Raid with **Single Play**: each win counts for that boss and difficulty (a notice shows the count).
- The button shows `Auto Clear (7/10)` (charges left this hour) once unlocked. Before that it reads `Auto Clear`, and its
  dialog says how many more wins are needed.
- Clicking it opens a confirm dialog showing the charges left this hour, when the next one comes back and when all
  are back (`USE_DIALOG = false` skips it). **Start** begins the run, which wins itself and gives the normal rewards. Pressing
  **Retry** on its result screen auto-clears again while charges are left (`MAX_AUTO_PER_HOUR`, 10); `AUTO_REPEAT = true`
  makes the mod press Retry itself. **F6** stops an auto-clear. **F7** shows the status.
- On a controller, **LS / L3** (click the left stick) presses Auto Clear on the Hunt and Raid screens
  (`PAD_KEY`).
- Console (F10): `autoclear`, `autoclear list`, `autoclear ui` (logs the screen layout), `autoclear binds` (logs the game's controller bindings).
- Multiplayer runs are never touched or counted.

Settings are the `CONFIG` table at the top of `Scripts\main.lua`. Win counts live in `clears.txt`
(`Hunt | <boss> | <difficulty>` and a number); edit a number with the game closed.

## Notes

- Developed with `AutoClearProbe` (a logging/test mod, not needed to play). Findings are at the top of `main.lua`.
