<div align="center">
   <img height="170" src="/assets/branding/logo.png" alt="Logo">
</div>
<div align="center">
  <p><i><b>Balatro mods, a little unhinged...</b></a></i></p>
</div>

## Features

- Install, update and manage mods in-game, then apply changes and restart.
- Touch controls for buying, selling and selecting cards on mobile, with read-only Joker descriptions during scoring.
- Optional mobile shortcuts for deselecting, sorting, playing, discarding and rerolling, with movable and resizable buttons.
- Custom music and backgrounds, with saved background presets.
- Automatic save backups before mod changes, plus manual backups and restore from Settings.
- Named mod profiles: save an enabled-mod selection and switch it from Lua-natic Settings.
- Separate standard and Cryptid saves.

Lua-natic is a Balatro mod loader, built with places where dlls can't take you in mind. No native Lovely injector needed. Please note that this repo **does NOT** include the game assets, you have to provide them.

## Setup

You need Python 3.10+ and your own Balatro files.
Development used Balatro 1.0.1o, although any version should work.

From this folder, run:

```sh
python3 installer.py
```

Choose your game and build type, then use **arrow keys and Space** to tick mods.
Press **Enter** to review and confirm. Use `--plain` for numbered prompts instead.
Lua-natic and Steamodded are always included. Other mods are optional, mod dependencies are selected automatically.

If you use the game-folder export, it is created at `dist/game/Lua-natic.love/`. Transfer it using your runtime's usual setup.

***Your original files aren't changed.***

Prefer a single command? Use `python3 installer.py --game "/path/to/Balatro.love" --download-mods core`.

[Mod compatibility](docs/COMPATIBILITY.md) · [Credits](THIRD_PARTY.md)

## Choose where it goes

Builds are inside of the dist, separated by platform:

- Xcode: `dist/xcode/Lua-natic-iOS/`
- Windows: `dist/windows/Lua-natic/`
- Mac: `dist/macos/Lua-natic.app`
- Game folder: `dist/game/Lua-natic.love/`

If the selected platform folder contains files, the installer asks before clearing it. Other platforms and older exports directly under `dist` stay untouched.

## Windows .exe

The LÖVE runtime and DLLs are bundled. Run on Windows, Mac, or Linux:

```sh
python3 installer.py --game "/path/to/your/game" --target windows --download-mods core
```

Open `dist/windows/Lua-natic/Lua-natic.exe` on Windows.

## Mac .app

You can create the **.app from the installer or build it from source in Xcode**.

### Installer (easiest)

Run on a Mac:

```sh
python3 installer.py --game "/path/to/your/game" --target macos --download-mods core
```

Open `dist/macos/Lua-natic.app`.

## Xcode (Mac or iPhone)

Install Xcode, Choose **iOS / Xcode workspace** in the installer, or run the command below. Setup extracts the bundled Apple source zip and downloads its additional native dependencies.

```sh
python3 installer.py --game "/path/to/your/game" --target ios --download-mods core
open dist/xcode/Lua-natic-iOS/Lua-natic.xcworkspace
```

Your game path and chosen icon are already configured. Keep the generated folder together. Other platform exports will not remove it; back it up before confirming replacement of the Xcode export.

Choose **Lua-natic macOS** and **My Mac** to build the Mac app. For iPhone, choose **Lua-natic iOS**, select your physical device, and choose your signing team. No simulators.

Or build the Mac app from Terminal:

```sh
bash dist/xcode/Lua-natic-iOS/build.sh macos
```

The result is in `dist/xcode/Lua-natic-iOS/build/Build/Products/Release/Lua-natic.app`. Use `bash dist/xcode/Lua-natic-iOS/build.sh ios` for an unsigned device build, or Xcode signing to install it.

The bundled runtimes **do NOT** contain Balatro files. See [runtime credits](runtimes/README.md).

### Application Names

The application names are: `Lua-natic.exe` on Windows, `Lua-natic.app` on Mac and the Game-folder output is named `Lua-natic.love`.

> [!NOTE]
When building for Windows, the accompanying `.dlls` files need to be kept next to the `Lua-natic.exe`

## Running the Game, Separate Cryptid saves

**Startup can take a little while**, especially with lots of mods. Give the game some time to load before closing it or trying again.

Lua-natic keeps non-Cryptid saves in `luanatic` and Cryptid saves in `luanatic-cryptid` by default, this is done to avoid save corruption, you can enable or disable Cryptid in Mods, then restart.

## License

Copyright (c) 2026 Lua-natic contributors.

Lua-natic's original code is licensed under [GNU GPL v3.0](LICENSE) (`GPL-3.0-only`). Third-party code, mods and runtimes retain their own licenses; see [Credits](THIRD_PARTY.md).

### Mod cache

Downloads and the mod catalog (`mod-sources.json`) live in `cache/mods` beside the installer. Each install checks the selected GitHub version/ref before reusing downloads; it does not automatically switch to the latest release. Internet access is still required for that check. Rebuilding `dist` keeps the cache. To clear downloads, delete the folders inside `cache/mods`, but keep `mod-sources.json`. Only the catalog is tracked in GitHub; downloads stay ignored. Local `--mods-dir` installs do not use the download cache.
