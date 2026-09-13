# Lua-natic

*Balatro mods, a little unhinged.*

A portable Balatro mod loader, built with Nintendo Switch homebrew in mind, although any platform that can run Balatro should be able to run Lua-natic.

No native Lovely injector needed. **You supply the game, none of the offical game files are included.**

## Setup

You need Python 3.10+ and your own Balatro files.
Development used Balatro 1.0.1o.

From this folder, run:

```sh
python3 installer.py
```

Choose your game and output folder, then use **arrow keys and Space** to tick mods.
Press **Enter** to review and confirm. Use `--plain` for numbered prompts instead.
Lua-natic and Steamodded are always included. Other mods are optional; dependencies are selected automatically.

The new game folder defaults to `dist/Balatro.love/`. Transfer it using your runtime's usual setup.
Your original files aren't changed.

Prefer a single command? Use `python3 installer.py --game "/path/to/Balatro.love" --download-mods core`.

Switch startup has been reported working, but support is experimental and the
installer hasn't been tested end-to-end. Keep your working copy safe.
**Don't upload the output folder: it contains your game.**

[Setup options and troubleshooting](docs/PORTABILITY.md) · [Credits](THIRD_PARTY.md)

## Choose where it goes

The menu asks for a **destination folder**, then an **output name**, and shows the full path before starting. Existing files are never replaced.

Use `--destination` for a parent folder, or `--output` for an exact new path. Quote paths containing spaces. Relative paths start from your terminal's current folder.

## Windows .exe

The game-free Windows runtime and DLLs are bundled. Run on Windows, Mac, or Linux:

```sh
python3 installer.py --game "/path/to/your/game" --target windows --destination "/path/to/output" --download-mods core
```

Open `Lua-natic/Lua-natic.exe` in that destination on Windows. Keep the entire output folder together, including the DLLs. On Windows, use `py` instead of `python3` if needed.

## Mac .app

You can create the **.app from the installer or build it from source in Xcode**.

### Installer (easiest)

Run on a Mac; the game-free Mac runtime is bundled:

```sh
python3 installer.py --game "/path/to/your/game" --target macos --destination "/path/to/output" --download-mods core
```

Open `Lua-natic.app` in that destination. Packaging uses a local ad-hoc signature, not Apple notarization.

### Xcode (Mac or iPhone)

Install Xcode, Node.js and CMake. The repo includes the LOVE engine source and Apple workspace; setup downloads the additional native dependencies.

```sh
node platforms/apple/setup.mjs
python3 installer.py --game "/path/to/your/game" --output dist/Balatro.love --download-mods core
open platforms/apple/Lua-natic.xcworkspace
```

In Xcode, set the app target's **Build Settings > User-Defined > LOVE_GAME_DIR** to the full path of `dist/Balatro.love`. Without it, you get a small game-free placeholder.

Choose **Lua-natic macOS** and **My Mac** to build the Mac app. For iPhone, choose **Lua-natic iOS**, select your physical device, and choose your signing team. No simulators.

Or build the Mac app from Terminal:

```sh
LOVE_GAME_DIR="$PWD/dist/Balatro.love" bash platforms/apple/build.sh macos
```

The result is in `platforms/apple/build/Build/Products/Release/Lua-natic.app`. `bash platforms/apple/build.sh ios` creates an unsigned device build; use Xcode signing to install it.

The bundled runtimes contain no Balatro files. Generated apps and your game folder must stay out of GitHub. See [runtime credits](runtimes/README.md).
