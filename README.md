# Lua-natic

*Balatro mods, a little unhinged.*

A portable Balatro mod loader, built with Nintendo Switch homebrew in mind, although any platform that can run Balatro should be able to run Lua-natic.

No native Lovely injector needed. **You supply the game, none of the offical game files are included.**

## Setup

You need Python 3.10+ and your own Balatro files.
Development used Balatro 1.0.1o.

From this folder, run:

```sh
python3 installer.py --game "/path/to/Balatro.love" --download-mods core
```

The new game folder is `dist/Balatro.love/`, with Steamodded, Cryptid, and
Talisman installed. Transfer it using your runtime's usual setup.
Your original files aren't changed.

Use `all` instead of `core` for the extra mods.

Switch startup has been reported working, but support is experimental and the
installer hasn't been tested end-to-end. Keep your working copy safe.
**Don't upload the output folder: it contains your game.**

[Setup options and troubleshooting](docs/PORTABILITY.md) · [Credits](THIRD_PARTY.md)

