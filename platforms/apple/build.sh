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
xcodebuild -workspace Lua-natic.xcworkspace -scheme "$scheme" \
  -configuration Release -destination "$destination" -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO build
