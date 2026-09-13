<div align="center">
   <img height="170" src="/assets/branding/logo.png" alt="Logo">
</div>
<div align="center">
  <p><i><b>Balatro mods, a little unhinged...</b></a></i></p>
  <p><small>(yes i know cooltext.com to the rescue)</small></p>
</div>

Lua-natic is a Balatro mod loader, built with places where dlls can't take you in mind. No native Lovely injector needed. Please note that this repo **does NOT** include the game assets, you have to provide them.

## Setup

You need Python 3.10+ and your own Balatro files.
Development used Balatro 1.0.1o.

From this folder, run:

```sh
python3 installer.py
```

Choose your game and build type, then use **arrow keys and Space** to tick mods.
Press **Enter** to review and confirm. Use `--plain` for numbered prompts instead.
Lua-natic and Steamodded are always included. Other mods are optional; dependencies are selected automatically.

The game-folder export is created at `dist/game/Lua-natic.love/`. Transfer it using your runtime's usual setup.
Your original files aren't changed.

**Startup can take a little while**, especially with lots of mods. Give the game some time to load before closing it or trying again.

Prefer a single command? Use `python3 installer.py --game "/path/to/Balatro.love" --download-mods core`.

[Mod compatibility](docs/COMPATIBILITY.md) · [Credits](THIRD_PARTY.md)

## Choose where it goes

Exports stay beside the installer, separated by platform:

- Xcode: `dist/xcode/Lua-natic-iOS/`
- Windows: `dist/windows/Lua-natic/`
- Mac: `dist/macos/Lua-natic.app`
- Game folder: `dist/game/Lua-natic.love/`

If the selected platform folder contains files, the installer asks before clearing it. Other platforms and older exports directly under `dist` stay untouched. Legacy `--destination` and `--output` options do not change these paths.

## Windows .exe

The game-free Windows runtime and DLLs are bundled. Run on Windows, Mac, or Linux:

```sh
python3 installer.py --game "/path/to/your/game" --target windows --download-mods core
```

Open `dist/windows/Lua-natic/Lua-natic.exe` on Windows. Keep the entire output folder together, including the DLLs. On Windows, use `py` instead of `python3` if needed.

## Mac .app

You can create the **.app from the installer or build it from source in Xcode**.

### Installer (easiest)

Run on a Mac:

```sh
python3 installer.py --game "/path/to/your/game" --target macos --download-mods core
```

Open `dist/macos/Lua-natic.app`. Packaging uses a local ad-hoc signature, not Apple notarization.

### Xcode (Mac or iPhone)

Install Xcode, Node.js and CMake. Choose **iOS / Xcode workspace** in the installer, or run the command below. Setup extracts the bundled Apple source ZIP and downloads its additional native dependencies.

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

The bundled runtimes contain no Balatro files. See [runtime credits](runtimes/README.md).

### App names

The application names are fixed: `Lua-natic.exe` on Windows and `Lua-natic.app` on Mac. Game-folder output is named `Lua-natic.love`. Windows DLLs stay beside `Lua-natic.exe`.

## Separate Cryptid saves

Lua-natic keeps non-Cryptid saves in `luanatic` and Cryptid saves in `luanatic-cryptid` by default.

Enable or disable Cryptid in Mods, then restart. Mod enable/disable choices carry across; runs, progress, settings and mod configuration stay separate. A custom `--identity` is used directly for non-Cryptid saves, with `-cryptid` added for Cryptid saves.

New builds use these names. Existing `BalatroNative-standard`, `BalatroNative-cryptid` and older mixed saves are left untouched and are not automatically imported, so the new profiles start fresh unless you transfer your saves.

## License

Copyright (c) 2026 Lua-natic contributors.

Lua-natic's original code is licensed under [GNU GPL v3.0](LICENSE) (`GPL-3.0-only`). Third-party code, mods and runtimes retain their own licenses; see [Credits](THIRD_PARTY.md).

### Mod cache

Downloads and the mod catalog (`mod-sources.json`) live in `cache/mods` beside the installer. Each install checks the selected GitHub version/ref before reusing downloads; it does not automatically switch to the latest release. Internet access is still required for that check. Rebuilding `dist` keeps the cache. To clear downloads, delete the folders inside `cache/mods`, but keep `mod-sources.json`. Only the catalog is tracked in GitHub; downloads stay ignored. Local `--mods-dir` installs do not use the download cache.
