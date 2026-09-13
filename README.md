# Portable Balatro mod loader

A pure-Lua, Lovely-style patch loader and **bring-your-own-game installer**.
The repository contains no Balatro game source, textures, audio, or saves.

The loader applies supported Lovely TOML manifests before Lua files are
compiled, loads mods from the game's own `mods/` folder, and provides a
LÖVE-filesystem-backed replacement for nativefs. No injected DLL, dylib, or
shared library is required by the loader.

## What this is, and is not

- A mod-loader toolkit for LÖVE 11.x and compatible runtimes.
- An experimental subset of Lovely 0.7.1, not full Lovely compatibility.
- Startup was reported working by a user on Nintendo Switch with a separately
  prepared game and console runtime. This is not comprehensive gameplay testing.
- Not a Switch runtime, NRO builder, game download, or automatic Steam port.
- Does not remove ownership checks or rewrite Steam/platform initialization.
  Your supplied game must already be able to boot on your target runtime.
- The new installer itself has not yet been exercised end-to-end. Preserve your
  working game and try its output separately.

## Requirements

- Python 3.10 or newer on your computer; no pip dependencies.
- Your own game files, matching the development baseline Balatro 1.0.1o.
- A suitable LÖVE runtime on the target platform, obtained separately.
- Internet access only if you request mod downloads.

## Prepare a game folder

Run from this repository:

```sh
python3 installer.py --game "/path/to/your/Balatro.love" --download-mods core
```

This creates `dist/Balatro.love/`. It is an unpacked game folder, not a zip or
console executable. Use `python` instead of `python3` if required on Windows.

The input can be an unpacked game directory, a ZIP-format `.love` archive, or
a macOS `.app` containing `Contents/Resources/Balatro.love`. ZIP-compatible
fused game files are accepted too. Encrypted console packages are not supported.

To install the selected extra mods as well:

```sh
python3 installer.py --game "/path/to/your/game" --download-mods all
```

To supply mods yourself without downloading anything:

```sh
python3 installer.py --game "/path/to/your/game" --mods-dir "/path/to/Mods"
```

No mods are copied implicitly from the input. Choose either `--mods-dir` or
`--download-mods`; without either option, the output has an empty `mods/` folder.
Copy your own mods there before launch if desired. The known compatibility
guards are installed during setup; rerun setup into a new output folder after
replacing Steamodded to apply those guards to the replacement.

Use `--output "/another/new/folder"` to change the destination. The installer
refuses an existing output directory and never patches your input in place.
It does not copy save files, the input's old loader, or native libraries.
Normal game assets are copied only into the local output, never into tracked
repository directories. Back up your game and saves before experimenting.

## Included compatibility work

- Ignores macOS `._*`, `.DS_Store`, and `__MACOSX` metadata during asset scans.
- Keeps writable mod configuration in LÖVE's save directory rather than the app.
- Falls back to console logging when Steamodded's debug socket is unavailable.
- Skips optional HTTPS worker/upload initialization when no backend exists.
- Disables Steamodded's experimental online index/updater in generated builds.
- Restart closes the game for a manual relaunch instead of invoking a shell.
- Restores Cryptid 0.5.12a intro speech for calls without a quip ID and requests
  saving after confirming the intro's gameset.
- Connects the global high-contrast toggle to Steamodded's per-suit palettes.

Setup applies these local changes to the user's generated files; neither the
original game files nor complete third-party mod files are distributed here.

## Saves and diagnostics

The default LÖVE save identity is `BalatroNative`, separate from vanilla saves.
Use `--identity AnotherName` for an isolated installation. Existing profiles
are not imported or deleted. The exact physical save location depends on your
runtime; do not assume it is the source game folder on Switch.

Within that save directory:

- `portable_config/mods/`: writable mod config overlays.
- `portable_loader/loader.log` and `threads.log`: loader diagnostics.
- `portable_loader/failed-source.lua`: generated source when compilation fails.

**Do not post full logs, source dumps, or generated game folders publicly.**
They can contain game code, personal paths, or save details. Report the error
message, relevant filename, loader revision, runtime version, and mod versions.

## Publishing and contributing

Only source explicitly allowed by `.gitignore` belongs in this repository.
Never use `git add -f` for game inputs, `dist/`, mod downloads, or source dumps.
Do not copy `portable_loader/base_main.lua` from a working installation: it is
the user's game entrypoint, not redistributable loader code.

Use synthetic Lua/text fixtures for tests. Changes to runtime modules belong
under `loader/portable_loader/`; platform adaptations belong in the installer
or the original compatibility module, not in copied game files.

See [portability notes](docs/PORTABILITY.md) and [third-party notices](THIRD_PARTY.md).
The MIT license applies to this project's original code only.
