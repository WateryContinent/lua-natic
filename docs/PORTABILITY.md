# Setup and troubleshooting

## Options

- Run `python3 installer.py` for guided setup. Arrow keys move, Space ticks mods, and Enter continues. Lua-natic and Steamodded are required; other mods are optional.
- `--plain`: use numbered prompts when arrow-key menus aren't suitable.
- `--list-mods`: show available mod names and descriptions.
- `--dry-run`: check paths and preview the setup without downloads or output changes. Combine with `--interactive` for a guided preview.
- `--interactive`: open the menu with any supplied paths already filled in.
- `--game`: your game folder, ZIP-format `.love`, or macOS `.app`.
- `--download-mods core`: Steamodded, Cryptid, and Talisman.
- `--download-mods all`: core mods plus the selected extras.
- `--select-mods Cryptid CardSleeves`: download only the named mods and their dependencies. Use directory names from `mod-sources.json`.
- `--mods-dir "/path/to/Mods"`: use your own mods instead of downloading. This folder must include Steamodded.
- `--output "/path/to/new/folder"`: change the output location. It must not exist.
- `--identity MySave`: use a separate save profile location.

In command-line mode, without a mod option, setup downloads Steamodded only.
Use `python` instead of `python3` if that's how your computer runs Python 3.

Setup shows a reusable command before installing. Downloads show progress and
retry temporary connection failures up to three attempts. A failed install
doesn't leave a partially prepared output folder; rerun it to try again.

## Switch

Lua-natic doesn't include a Switch runtime or build an NRO. It also doesn't
change Steam initialization. Your game and runtime must already work together.
Transfer the output using that runtime's instructions.

Startup can be slow. Caching isn't implemented yet. Not every mod or Lovely
patch is supported, and online mod features are disabled. Restart closes the
game; reopen it manually.

The loader ignores macOS `._` metadata files. Keep the latest loader files
when transferring updates.

## Saves and updates

Saves use LÖVE's save directory, not necessarily the game folder.
The default identity is still `BalatroNative` so the rename doesn't move saves.
Internal `portable_loader` paths also stay unchanged for compatibility.

Back up saves before changing mods. If you replace Steamodded, rerun setup into
a new folder to reapply the compatibility fixes. Don't overwrite a working copy.

## Reporting a problem

Send the error message, filename, runtime version, and mod versions.
Logs live under `portable_loader/` in the save directory.
Don't upload whole logs, generated Lua dumps, saves, or game folders: they may
contain game code or personal information.

## Output paths and desktop apps

- `--target folder|windows|macos` chooses a game folder, Windows runtime folder, or Mac app.
- `--destination "/some/folder"` creates the standard output name inside that folder.
- `--output "/some/folder/MyGame.app"` specifies the exact new output path.
- An existing ordinary directory passed to `--output` is treated as a destination and reported explicitly. Existing `.love` and `.app` outputs are never overwritten.
- Paths with spaces should be quoted. Relative paths use your current terminal directory, not the installer's location.
- `--dry-run` shows the resolved destination without downloading or creating output.
- Windows packaging works on any installer host. Mac packaging requires macOS to preserve framework links and apply a local signature.
- Apple source builds live in `platforms/apple`; native dependencies are downloaded by setup and are not game files.
