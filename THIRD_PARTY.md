# Credits

Lua-natic's original code uses the [GNU GPL v3.0 license](LICENSE) (`GPL-3.0-only`).
That license does not cover Balatro, downloaded mods, or console runtimes.

The loader follows part of [Lovely 0.9.0](https://github.com/ethangreen-dev/lovely-injector/tree/v0.9.0)'s
patch format. It is a separate implementation, 

> [!IMPORTANT]
please **do NOT** report issues to Lovely! This is a seperate project with its own modification, they can and will not be able to help.

Optional mods download from their original projects:

- [Steamodded](https://github.com/Steamodded/smods)
- [Cryptid](https://github.com/SpectralPack/Cryptid)
- [Amulet](https://github.com/frostice482/amulet), derived from Talisman
- [JokerDisplay](https://github.com/nh6574/JokerDisplay)
- [Saturn](https://github.com/OceanRamen/Saturn)
- [Handy](https://github.com/SleepyG11/HandyBalatro)
- [CardSleeves](https://github.com/larswijn/CardSleeves)
- [Regular Show Deck](https://github.com/Sesebasti/BalatroDeckSkins): art by rynagon, code by NyxForKicks.

Selected versions are in `mod-sources.json`.

## Bundled LÖVE runtimes and Apple source

The Windows and macOS runtime archives are unmodified LÖVE 11.5 release downloads. Their full bundled license notices are preserved inside each archive and copied into packaged apps. They are not covered solely by Lua-natic's license.

`runtimes/lua-natic-apple-source.zip` contains LÖVE 11.5 engine source with Lua-natic Apple lifecycle/project changes. See `love/license.txt` and upstream notices inside the archive. Setup fetches SDL 2.28.5 and love-apple-dependencies 11.5 with their original licenses. Game files are not included.

Sources and binary releases: 
- [LOVE 11.5](https://github.com/love2d/love/releases/tag/11.5)
- [LOVE source](https://github.com/love2d/love/tree/11.5)
- [Apple dependencies](https://github.com/love2d/love-apple-dependencies/tree/11.5)
-  [SDL source](https://github.com/libsdl-org/SDL/tree/release-2.28.5)
