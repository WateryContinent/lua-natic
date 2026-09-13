# Setup and troubleshooting

## Options

- `--game`: your game folder, ZIP-format `.love`, or macOS `.app`.
- `--download-mods core`: Steamodded, Cryptid, and Talisman.
- `--download-mods all`: core mods plus the selected extras.
- `--mods-dir "/path/to/Mods"`: use your own mods instead of downloading.
- `--output "/path/to/new/folder"`: change the output location. It must not exist.
- `--identity MySave`: use a separate save profile location.

Without a mod option, the output's `mods/` folder is empty.
Use `python` instead of `python3` if that's how your computer runs Python 3.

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
