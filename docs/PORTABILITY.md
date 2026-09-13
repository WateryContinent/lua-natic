# Portability and known limits

## Source and patch lifecycle

The installed entrypoint starts the loader before loading any game modules.
The user's original entrypoint is copied locally to
`portable_loader/base_main.lua` and compiled under the target name `main.lua`.
LÖVE file loading, Lua module search, and named SMODS buffers are intercepted.
Thread source receives the loader bootstrap too.

The parser and matcher implement the features used during development, not the
entire TOML or Rust regex specifications. Unsupported patch types or regex
constructs can stop startup. Pattern/regex match counts are logged; zero matches
are sometimes intentional for optional integrations. Never treat a mod-menu
entry alone as evidence that all its patches and assets loaded successfully.

## Selected mod versions

Core versions follow the Cryptid 0.5.12a combination used during development.
JokerDisplay 1.9.1 was selected because checked newer versions declare Lovely
0.9.0, while this loader targets 0.7.1. Handy 1.5.1p is selected instead of 2.x.
Mika's collection uses the legacy Steamodded API. Compatibility of every feature
in the complete combination has not been established.

GitHub release tags are version-pinned but not immutable cryptographic locks.
The installer records the SHA-256 of downloaded archives in a local manifest
for provenance; that is not a signature or a publisher authenticity guarantee.
Review source changes before updating refs. Original mod licenses are retained.

## Switch

Obtain a compatible LÖVE homebrew runtime separately. This repo neither builds
nor bundles it. Input APIs, shaders, threading, storage identity and memory
limits depend on that runtime. The game's platform services must also be
compatible; the installer does not strip Steam initialization or ownership code.

Transfer the generated folder using your runtime's documented layout. It may
need a separately packaged archive; this installer does not build an NRO.
The runtime filters macOS metadata, and setup avoids copying metadata sidecars.

The user reported successful Switch startup after metadata and native-module
fixes. Cold startup was reported around 30 seconds before an earlier error.
Patch parsing, regex processing, per-thread bootstrap and SD logging are possible
contributors, not measured causes. Patched-source caching is not implemented.

The prior development unit/regex checks were on desktop with synthetic and
private local inputs. They do not validate this new installer or all console
gameplay. No game-source test corpus is distributed.

## Optional services

The loader blocks its native curl/SMODS HTTPS module backends. The installer
guards the stock HTTPS imports and debug socket and disables the experimental
Steamodded online updater. It does not provide a fake networking implementation.
Other mods may still require unsupported services and must fail honestly.

Restart requests normal quit and manual relaunch, including on desktop portable
builds. Do not force-kill save threads to simulate a restart.

## Filesystem boundaries

Mod reads use LÖVE's source/save namespace. Writes to `mods/...` through nativefs
are redirected into `portable_config/mods/...` in the save directory. Arbitrary
host paths are rejected. This adapter is not a security sandbox: trusted mods
execute Lua and may call other runtime APIs.

Game files in `dist/`, any supplied mods and generated source dumps must never
be uploaded as repository content or release attachments.
