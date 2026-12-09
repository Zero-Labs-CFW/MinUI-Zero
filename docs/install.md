# Installing MinUI Zero

Downloads are on [the latest release](https://github.com/Zero-Labs-CFW/MinUI-Zero/releases/latest). The short version is in the [README](../README.md#download-and-install).

## TrimUI and Miyoo

TrimUI and Miyoo ride along with the stock firmware, nothing is erased: unzip onto a blank FAT32 card, or drop `MinUI.zip` on the card root to update. On TrimUI, Zero also changes two boot settings on the device, which make it start about 3 to 4 seconds sooner: a quiet boot log and no wait for factory key programming. They stay if you remove Zero, and they're harmless on stock. To undo them, put `restore-boot-env.txt` on the card root and boot once. Doing that before the first boot keeps them from ever being set, and `enable-zero-kernel.txt` turns them back on. On TrimUI, Zero also runs its own kernel: see [TrimUI kernel](../README.md#trimui-kernel).

## Anbernic

Anbernic runs on [BaseOS](https://github.com/pvaibhav/BaseOS) by pvaibhav, a small open OS for the H700 handhelds. BaseOS does the boot and drives the screen, and Zero is the launcher on top. Zero doesn't include BaseOS: download BaseOS 1.5.5 for your model from the [BaseOS releases](https://github.com/pvaibhav/BaseOS/releases), flash it with Raspberry Pi Imager, balenaEtcher, or `dd` (which erases the card), and boot it once. Then unzip the Anbernic zip onto the card's `BASEOS` volume and power on. To update Zero later, unzip the new Anbernic zip over the old one. The Zero image from v1.10 and earlier is retired, and flashing BaseOS erases the card: copy `Saves`, `Roms`, `Bios` and the hidden `.userdata` folder (save states and settings) off that card first, and copy them back afterwards.

## More systems

Zero runs standard MinUI emulator paks, so you can add systems it doesn't ship. NextUI's [extras zip](https://github.com/LoveRetro/NextUI/releases/latest) has about 20 more (Atari, Lynx, Neo Geo Pocket, ColecoVision, MSX, Commodore and others).

1. Copy the zip's `Emus/tg5040/` folder onto your card. Zero keeps its own tuned versions of the systems it already ships, so only the new ones are added.
2. Make a Roms folder whose name ends in the pak's tag, e.g. `Roms/Atari 2600 (A2600)/`. Some systems need a BIOS in `Bios/<TAG>/`.
3. Exit a game or reboot, and the new system appears.

We don't build or tune these cores ourselves, but Zero's governor still runs them at the lowest clock that holds full speed.
