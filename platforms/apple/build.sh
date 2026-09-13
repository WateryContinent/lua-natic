#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode-beta.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer
fi
case "${1:-macos}" in
  macos) scheme='Lua-natic macOS'; destination='generic/platform=macOS' ;;
  ios|device) scheme='Lua-natic iOS'; destination='generic/platform=iOS' ;;
  *) printf 'Usage: ./build.sh macos|ios (no simulators)\n' >&2; exit 2 ;;
esac
icon_args=()
game_dir="${LOVE_GAME_DIR:-$PWD/game}"
if [[ -f "$game_dir/lua-natic-icon.xcconfig" ]]; then
  icon_args=(-xcconfig "$game_dir/lua-natic-icon.xcconfig")
fi
xcodebuild -workspace Lua-natic.xcworkspace -scheme "$scheme" "${icon_args[@]}" \
  -configuration Release -destination "$destination" -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO build
