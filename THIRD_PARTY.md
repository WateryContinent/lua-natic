# Credits

Lua-natic's original code uses the [MIT license](LICENSE).
That license does not cover Balatro, downloaded mods, or console runtimes.

The loader follows part of [Lovely 0.7.1](https://github.com/ethangreen-dev/lovely-injector/tree/v0.7.1)'s
patch format. It is a separate implementation, not the upstream injector.

Optional mods download from their original projects:

- [Steamodded](https://github.com/Steamodded/smods)
- [Cryptid](https://github.com/SpectralPack/Cryptid)
- [Talisman](https://github.com/SpectralPack/Talisman)
- [JokerDisplay](https://github.com/nh6574/JokerDisplay)
- [Saturn](https://github.com/OceanRamen/Saturn)
- [Handy](https://github.com/SleepyG11/HandyBalatro)
- [CardSleeves](https://github.com/larswijn/CardSleeves)
- [Regular Show Deck](https://github.com/Sesebasti/BalatroDeckSkins): art by rynagon, code by NyxForKicks.

Selected versions are in `mod-sources.json`. Their licenses stay with the
local downloads. Mods run code, so only install ones you trust.

Bring your own legitimately obtained game. No game files, mods, console
binaries, or Nintendo SDK files are bundled here. Don't redistribute the
installer's output. This project isn't affiliated with the game or platform owners.

## Bundled LOVE runtimes and Apple source

The Windows and macOS runtime archives are unmodified LOVE 11.5 release downloads. Their full bundled license notices are preserved inside each archive and copied into packaged apps. They are not covered solely by Lua-natic's license.

`platforms/apple/love` contains LOVE 11.5 engine source with Lua-natic Apple lifecycle/project changes. See its `license.txt` and upstream source notices. Setup fetches SDL 2.28.5 and love-apple-dependencies 11.5 with their original licenses. Game files are not included.

Sources and binary release provenance: [LOVE 11.5](https://github.com/love2d/love/releases/tag/11.5), [LOVE source](https://github.com/love2d/love/tree/11.5), [Apple dependencies](https://github.com/love2d/love-apple-dependencies/tree/11.5), [SDL source](https://github.com/libsdl-org/SDL/tree/release-2.28.5).

## Supplied branding artwork

`assets/branding` and the `LuaNatic*` Xcode icon sets contain the title logo and five game/mod-inspired icon designs supplied by the project owner. These are not LOVE's stock artwork and are not covered by Lua-natic's code license; underlying artwork rights remain with their respective owners.

- [Banner](https://github.com/SylviBlossom/Banner), by SylviBlossom: pinned to 1.1.1 at `6670beca6ad1b63b60ebe36ae1af62df97083462`; downloaded only when selected.
- [Balatro Multiplayer](https://github.com/Balatro-Multiplayer/BalatroMultiplayer), by Virtualized and contributors: v0.5.5 catalog entry, currently unavailable due to loader/dependency requirements. No multiplayer files are bundled.
