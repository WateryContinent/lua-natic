# Third-party software and game ownership

This repository contains original loader and installer code, not Balatro.
Its MIT license covers only that original code and documentation. It does not
grant rights to the game, game artwork, music, mods, or console runtimes.

Users must supply their own legitimately obtained game files. Never publish
the installer's generated output: it contains those files.

The manifest behaviour was implemented with reference to
[Lovely 0.7.1](https://github.com/ethangreen-dev/lovely-injector/tree/v0.7.1).
This is a separate, incomplete Lua implementation, not the upstream injector.
No upstream native executable is included.

Optional downloads are fetched directly from these projects. Their original
license and attribution files remain in the user's local mod directories:

- [Steamodded](https://github.com/Steamodded/smods)
- [Cryptid](https://github.com/SpectralPack/Cryptid)
- [Talisman](https://github.com/SpectralPack/Talisman)
- [JokerDisplay](https://github.com/nh6574/JokerDisplay)
- [Saturn](https://github.com/OceanRamen/Saturn)
- [Handy](https://github.com/SleepyG11/HandyBalatro)
- [Mika's collection](https://github.com/MikaSchoenmakers/MikasBalatro)
- [CardSleeves](https://github.com/larswijn/CardSleeves)
- [Regular Show Deck collection source](https://github.com/Sesebasti/BalatroDeckSkins):
  Regular Show artwork by rynagon, code by NyxForKicks. Only that skin is selected.

See `mod-sources.json` for selected versions. Mods are not bundled in this repo
and are not relicensed under its MIT license. Downloads are opt-in. The
installer never runs downloaded install scripts; installed Lua mods are code
and will run when the user starts the game. Only install mods you trust.

LÖVE and any console runtime are separate requirements. No Nintendo SDK files,
firmware, encryption keys, console binaries, or Steam libraries are provided.
This project is not affiliated with LocalThunk, Playstack, Nintendo, or Valve.
