# Apple builds

Run `node platforms/apple/setup.mjs` from the repository root, then open `Lua-natic.xcworkspace` here.

Choose `Lua-natic macOS` for Mac or `Lua-natic iOS` for a physical iPhone/iPad. Select your own signing team for device installation. No simulators.

Set `LOVE_GAME_DIR` in the app target's user-defined build settings to an absolute path containing your installer-generated game. Otherwise the project embeds the game-free placeholder.

Setup needs macOS, Xcode and Node.js. Device builds also need CMake. Source setup does not compile or launch anything. Downloaded dependencies and build products are ignored by Git.

The included LOVE source is third-party code; its license notices are preserved. Lua-natic's setup applies the Apple lifecycle and packaging changes. Do not add your actual game files or signing profiles to this directory.
