# Installer

Run `python3 installer.py` for guided setup. On Windows, `py installer.py` also works.

Choose a platform and game source, select mods and an icon, then review the build.
The review screen lets you change the game, platform, mods, local mods, icon, or
save identity without restarting setup. Press **B** to build or **Q** to cancel.

The installer remembers the last successful setup for each platform. It accepts
game folders, `.love`/ZIP archives, fused Windows executables, and macOS apps.
Quoted paths, terminal drag-and-drop paths, and local `file://` URLs are supported.

## Choosing mods

The cursor menu supports arrow keys, Space to toggle, and `/` to filter. Small or
unsupported terminals use a numbered menu; `--plain` forces that mode. In the
numbered menu, you can enter several numbers or mod IDs separated by commas.

- **R / core:** the catalog's core selection.
- **S / standard:** a smaller quality-of-life selection without Cryptid.
- **A / all:** all available catalog mods.
- **N / minimal:** Steamodded only.

Steamodded stays selected. Required dependencies are added automatically, and a
dependency cannot be deselected while another selected mod still needs it.

Put additional mod folders, ZIPs, or Lua files in `mods` beside the installer.
Use **O** to open that folder or **R** to rescan. External mods may not work, and
their dependencies are not installed automatically.

## Builds and reports

Outputs always stay beside the installer:

| Platform | Output |
| --- | --- |
| Game folder | `dist/game/Lua-natic.love/` |
| Windows | `dist/windows/Lua-natic/Lua-natic.exe` |
| macOS | `dist/macos/Lua-natic.app` |
| iOS | `dist/xcode/Lua-natic-iOS/Lua-natic.xcworkspace` |

Replacing a platform replaces **all contents of that platform folder**, but leaves
other platform folders alone. The old build remains available during preparation.
The final swap keeps a backup until the replacement is published and restores it
if the swap fails. A second installer cannot build in the same checkout concurrently.

Each platform folder contains `build-report.json` and `rebuild.txt`. The latter
contains a command to repeat that setup, including explicit replacement flags.
The latest build log is `cache/installer-last-build.log`; failure details go in
`cache/installer-last-error.txt`. Preferences and logs are local, ignored files.

Existing saves are not copied, moved, or deleted. Changing the save identity
selects different profiles, so leave it unchanged when rebuilding an existing game.
The default profiles remain `luanatic` and `luanatic-cryptid`.

## Command-line examples

Preview a Windows build without downloads or output writes:

```sh
python3 installer.py --game "/path/to/Balatro.exe" --target windows --preset standard --dry-run
```

Repeat the last Windows build and replace only `dist/windows`:

```sh
python3 installer.py --last --target windows --yes --replace
```

Prepare an iOS workspace on a Mac:

```sh
python3 installer.py --game "/path/to/game" --target ios --preset core --yes
```

Choose specific catalog mods and exclude the local drop folder:

```sh
python3 installer.py --game "/path/to/game" --target macos --select-mods Steamodded JokerDisplay HandyBalatro --no-local-mods
```

Use `--list-mods` to list catalog IDs, `--scan-mods` to inspect the drop folder,
and `--local-mod-ids ID1 ID2` to select particular local mods. `--open` opens the
finished output folder, not the game. Run `--help` for all options.

## Downloads

Every normal build checks the selected upstream revisions before using cached
payloads. Cache contents are hash-checked; incomplete or corrupt entries are not
reused. `--force-download` bypasses payload cache hits. The catalog pins supported
references rather than automatically switching every mod to its latest release.

Downloads retry interrupted connections and show transfer speed and estimated
time remaining. Use `--download-timeout 90 --retries 4` for a slower connection.
After a failure, rerun the same build; completed downloads remain cached.

Private mods require GitHub access through `gh auth login`, `GH_TOKEN`, or
`GITHUB_TOKEN`. Tokens are not stored in preferences or build reports and are
redacted from installer logs. GitHub access is not checked by `--dry-run`.

Preflight checks input structure, required installer files/tools, output paths,
and estimated working space. They do not compile or run the finished game. iOS
workspace preparation does not run an Xcode build.
