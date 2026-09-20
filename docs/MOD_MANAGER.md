# Mod manager

Open **Options > Lua-natic > Mods**.

- **Installed:** disable bundled mods or remove downloaded mods. Steamodded is required.
- **Browse:** install mods from the installer catalog. Dependencies are queued when available.
- **Imports:** install a mod ZIP. On desktop, drop it onto the game or use **Open imports folder**. On iOS, copy it into the shared mod library's `imports` folder using Files, then press **Rescan**.
- **Pending:** review or undo your choices.

Return to the main menu and press **Apply changes & restart**. The game prepares all downloads before saving the new mod list and restarting. If preparation fails, the existing list is unchanged. Error details are saved as `mod-manager-error.txt` in the shared library.

Downloaded mods live outside the app, in a shared `<save identity>-mods/library` folder. Standard and Cryptid profiles use the same library. Rebuilding the app does not remove it. Removed archives are cleaned up on the next launch; imported ZIPs are kept.

Bundled mods cannot be physically removed from a running app. Disabling one in this manager hides its folder on the next launch. The existing Steamodded Mods screen still controls its own enable/disable settings.

Only install mods you trust. Mods execute code, and external mods are not guaranteed to work. Import one Steamodded mod per ZIP. Native libraries, executables, split ZIPs, ZIP64 archives, and links are not supported. Archives are limited to 128 MiB compressed and 512 MiB expanded.

Steamodded, Amulet, private repositories, and catalog entries without a downloadable revision must be handled by the installer. The browser uses the catalog shipped with your Lua-natic build, not an automatically updated index. Linux downloads require `curl`.
