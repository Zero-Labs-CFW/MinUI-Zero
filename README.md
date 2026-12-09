# MinUI Zero

**Same simple MinUI. Tuned end to end.**

MinUI Zero keeps what makes [MinUI](https://github.com/shauninman/MinUI) great (fast, simple, distraction-free gaming) while tuning the hardware underneath to run cooler, last longer, and stay full speed with no CPU modes and no tinkering.

**Full speed. Zero tinkering.**

Runs on the **TrimUI Brick**, **Brick Pro**, **Smart Pro**, **Anbernic H700 handhelds** (RG35XX, RG40XX, RG34XX, RG CubeXX, RG28XX and RG SP families), and the **Miyoo Mini family**.

<p>
  <img src="docs/img/brickpro-menu.png" width="275" alt="Main menu" />
  <img src="docs/img/brickpro-optimize-cpu.png" width="275" alt="Optimize CPU: per-chip undervolting" />
  <img src="docs/img/brickpro-ingame-menu-v2.png" width="275" alt="In-game menu" />
  <br>
  <em>Screenshots from TrimUI Brick Pro.</em>
  <br>
  <br>
</p>

## Why Zero

Our handhelds have more power than most retro games need. Zero uses only what the game asks for.

* **Tuned per game**: the lowest clock that holds full speed (60 fps), with no CPU setting to pick
* **Cooler, longer battery**: no wasted CPU or GPU work, and deep sleep when idle (TrimUI, Anbernic)
* **Fast**: boots in seconds, games launch almost instantly, and the menu is drawn in software
* **Smooth**: even scrolling and clean audio, even under load
* **Hard to break**: bad ROMs exit cleanly, saves are crash-safe, and stock bugs are fixed
* **Optimize CPU**: finds your chip's lowest safe voltage (TrimUI, opt-in)
* **[Device Sync](docs/device-sync.md)**: copy saves and games between two handhelds, with no network needed
* **File Transfer**: move files over FTP or a web browser, plus USB on TrimUI
* **Night brightness**: steps darker than the backlight's minimum
* **[Focus mode](docs/settings.md#five-game-handheld)**: a main menu of only your favorites
* **Still MinUI**: no stores, themes, or LED light shows

*Nothing to configure. Just play.*

[Decisions](docs/DECISIONS.md) · [NextUI Comparison](docs/nextui-comparison.md) · [Benchmarks](docs/bench/README.md)

## Consoles

**Ready to play:** Game Boy Color, Game Boy Advance, NES, SNES, Sega Genesis, PlayStation.

**Also included, hidden until you add games:** Game Boy, mGBA, Super Game Boy, Game Gear, Master System, TurboGrafx-16, Virtual Boy, PICO-8. Create the matching Roms folder (e.g. "Virtual Boy (VB)") and the system appears, with its tuned core already installed.

**More systems:** Zero runs standard MinUI emulator paks, so you can [add about 20 more](docs/install.md#more-systems).

## Download and install

[The latest release](https://github.com/Zero-Labs-CFW/MinUI-Zero/releases/latest) carries a TrimUI zip, a Miyoo zip, and an Anbernic zip. A card serves its whole family, and no card crosses families.

| Device | Download | Install |
|---|---|---|
| TrimUI Brick / Brick Pro / Smart Pro | `MinUI-Zero-trimui-*.zip` | copy onto the card |
| Miyoo Mini / Plus / Flip | `MinUI-Zero-miyoo-*.zip` | copy onto the card |
| Anbernic RG35XX Plus / H, RG34XX, RG CubeXX (tested) | `MinUI-Zero-anbernic-baseos-*.zip` | flash [BaseOS](https://github.com/pvaibhav/BaseOS) for your model, then unzip onto the card |
| Anbernic RG35XX 2024 / Pro / SP, RG40XX H / V, RG34XX SP, RG SP, RG28XX (**untested**) | same zip as above | same as above; may have issues, please file a [device report](https://github.com/Zero-Labs-CFW/MinUI-Zero/issues/new?template=device-report.yml) |

**Install with [RetroSD](https://mode16.com/retrosd/) (Mac only):** set up a card for TrimUI or Miyoo in a few clicks, and it checks the download first.

* **TrimUI and Miyoo**: unzip onto a blank FAT32 card, or drop `MinUI.zip` on the card root to update. Stock firmware stays in place.
* **Anbernic**: flash BaseOS 1.5.5 for your model, boot it once, then unzip the Anbernic zip onto the `BASEOS` volume. Flashing erases the card, so copy `Saves`, `Roms`, `Bios` and the hidden `.userdata` folder off first.

Full steps, updating and what Zero changes on the device: [Install guide](docs/install.md).

### TrimUI kernel

On the Brick, Brick Pro and Smart Pro, Zero starts its own Linux kernel, so the menu comes up about 2.5 to 3 seconds sooner. TrimUI's own system stays installed and unchanged, and takes over by itself if Zero's kernel ever fails to reach the menu.

* **Turn it off**: put `restore-boot-env.txt` on the card root and boot once. Do this before you switch to another firmware.
* **Turn it back on**: put `enable-zero-kernel.txt` on the card root and boot once.
* **Source**: [zero-kernel-source](https://github.com/Zero-Labs-CFW/zero-kernel-source) (GPL-2.0), with patches from [plastron](https://github.com/ericreinsmidt/plastron) by Eric Reinsmidt.

How it works, what it changes and how it recovers: [TrimUI kernel details](docs/trimui-kernel.md).

## Settings

Tools > Settings is the one screen for everything you can change: Recents, Favorites, Menu Hints, Deep Sleep, WiFi, Date & Time and more. Every row is also a small file on the card, so you can set it from a computer.

Every row, every file, and the five game handheld setup: [Settings guide](docs/settings.md).

## Devices

* **TrimUI (Brick, Brick Pro, Smart Pro)**: the primary platform, where Zero is tuned and measured, on its own kernel with stock as the fallback.
* **Anbernic H700 boards**: Zero is the launcher on [BaseOS](https://github.com/pvaibhav/BaseOS), which does the boot, kernel and screen setup. Newer and less proven. The RG35XX Plus and H are verified on hardware with BaseOS 1.5.5, and testers have confirmed the RG34XX and RG CubeXX; every other board is untested and may have issues. Deep sleep is on for the Plus and H only. The Files tool isn't there; use File Transfer.
* **Miyoo Mini family**: same launcher and governor, cores rebuilt for ARMv7. The Plus is verified; the Mini and Flip are untested on hardware. The tuning gains don't transfer here (the CPU is a small share of this SoC's power), and deep sleep is impossible (the vendor kernel has no suspend).

Running Zero on an untested model? A [device report](https://github.com/Zero-Labs-CFW/MinUI-Zero/issues/new?template=device-report.yml) helps, good or bad. Bugs and questions go in [Issues](https://github.com/Zero-Labs-CFW/MinUI-Zero/issues) too. Pull requests aren't accepted; open an issue instead.

## Disclaimer

MinUI Zero is unofficial personal firmware, provided as-is without warranty. Custom firmware can cause data loss or failed boots; back up your card before installing. Use at your own risk.

## Credits

Built on [MinUI](https://github.com/shauninman/MinUI) by Shaun Inman. Deep sleep from [zhaofengli](https://github.com/zhaofengli/MinUI); techniques from [MyMinUI](https://github.com/Turro75/MyMinUI) and [NextUI](https://github.com/LoveRetro/NextUI); dynamic rate control from [RetroArch](https://github.com/libretro/RetroArch); the power-off haptic cue from [SpruceOS](https://github.com/spruceUI/spruceOS); the Anbernic hardware layer from [muOS](https://muos.dev). On Anbernic, Zero runs on [BaseOS](https://github.com/pvaibhav/BaseOS) by pvaibhav. The TrimUI kernel builds on [plastron](https://github.com/ericreinsmidt/plastron) by Eric Reinsmidt (patches and build method) and Allwinner's A133 Linux 4.9; its GPL source is in [zero-kernel-source](https://github.com/Zero-Labs-CFW/zero-kernel-source). An independent fork, not affiliated with or endorsed by any of them. See [`LICENSE.md`](LICENSE.md) and [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
