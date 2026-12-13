# Settings

Tools > Settings is the one screen for everything you can change, drawn like the in-game Options: a value on each row and a line under the list saying what it does. Every row is also a small file, so you can set it from a computer: create the file to switch it, delete it to undo. Files at the card root work with or without a `.txt` extension.

| Row | Values | What it does | File |
|---|---|---|---|
| Recents | On / Off | Recently Played on the main menu; Off also stops recording plays | `no-recents` = Off |
| Favorites | Off / On / Focus | favorite a game with Y in its in-game menu (a star beside the title and a Favorited button show it is one); On adds Favorites to the main menu, Focus makes the main menu only your favorites | `no-favorites` = Off, `focus` = Focus |
| Tools | Shown / Hidden | SELECT + START at the main menu opens Tools even when hidden | `hide-tools` = Hidden |
| Quick Load Menu | Hold / Tap / Off | X on a game in a list: Hold shows its save states with a picture and age of each, and a tap just resumes; Tap opens that menu on every press; Off always resumes the last save | `picker-tap` = Tap, `no-picker` = Off |
| Menu Hints | On / Off | button hints under each list; Off hides them and lists show one more row | `no-hints` = Off |
| Deep Sleep | On / Off | suspend to RAM when idle (TrimUI, Anbernic); Off sleeps like stock | `.userdata/shared/disable-deep-sleep` = Off |
| Optimize CPU | Stock / Optimized | per-chip undervolting; A runs or manages it (TrimUI) | |
| WiFi | On / Off | shown once `wifi.txt` exists; on TrimUI, On also starts SSH on port 2022 once you add `authorized_keys` (key only) | `wifi.txt` (renamed `wifi.txt.off` when Off) |
| Date & Time | | A opens the clock setter, which also owns the menu clock; on Anbernic it also has Time Zone and Network Time | `.userdata/shared/show-clock` = clock on the menu |

**Files only** (no Settings row)

| File | Effect |
|---|---|
| `wifi.txt` | one network as `SSID:password` on the first line; the password is yours to type, empty for an open network; the name can't contain `:` |
| `timezone` | an IANA name like `America/New_York`, for the clock and DST (TrimUI; on Anbernic it sets Time Zone once and is then removed) |
| `devmode` | stays awake and starts SSH; for development, costs idle battery |
| `restore-boot-env.txt` | puts the TrimUI boot settings and kernel back to stock and keeps Zero from setting them again on that device, until `enable-zero-kernel.txt`; removed once done (TrimUI) |
| `enable-zero-kernel.txt` | turns the TrimUI boot settings and kernel back on after `restore-boot-env.txt`; removed once done (TrimUI) |
| `authorized_keys` | your SSH public key; SSH accepts only this key, never a password (TrimUI keeps it in `.userdata/shared/`) |
| `.userdata/shared/enable-simple-mode` | hides Tools and replaces Options with Reset in the game menu; no escape hatch and no Settings row on purpose, for a locked-down or kid's device |

### Five Game Handheld

The [Retro Game Corps "Five Game Handheld"](https://retrogamecorps.com/2025/10/24/minui-starter-guide/#Five) ([video](https://www.youtube.com/watch?v=t2rMB5z9dQw)) idea, a handheld with just a few games on it so you actually play them, takes three settings in Zero, with no files to move:

1. Favorite your games: press Y in each game's in-game menu.
2. Tools > Settings > Favorites: **Focus**. The main menu is now only your favorites.
3. Recents: **Off** and Tools: **Hidden** for a menu with nothing else on it (SELECT + START still opens Tools).

Your whole library stays on the card. Set Favorites back to On to see it again.

<p>
  <img src="img/brickpro-focus-mode.png" width="275" alt="Focus: the main menu is only your favorites" />
  <img src="img/brickpro-focus-boxart.png" width="275" alt="Focus with box art" />
</p>

*__Optional box art__, like the guide's: put a PNG named after the ROM file, extension included, in a `.res` folder inside that system's folder, for example `Roms/2) Game Boy Advance (GBA)/.res/Advance Wars.gba.png`. It shows beside the list when the game is selected. Keep it about 300 px wide on TrimUI and 200 px on 480p screens (Miyoo, Anbernic).*
