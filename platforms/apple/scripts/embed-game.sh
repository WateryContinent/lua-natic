#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
GAME=${LOVE_GAME_DIR:-"$ROOT/game"}
if [ ! -f "$GAME/main.lua" ]; then
  printf 'error: Missing main.lua in %s\n' "$GAME" >&2
  exit 1
fi
mkdir -p "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH" "$TEMP_DIR"
ARCHIVE="$TEMP_DIR/lua-natic-game.love"
# Always create a fresh archive so deleted Lua files do not survive rebuilds.
rm -f "$ARCHIVE"
(cd "$GAME" && COPYFILE_DISABLE=1 /usr/bin/zip -q -r "$ARCHIVE" . -x '._*' '*/._*' '.DS_Store' '*/.DS_Store' '__MACOSX/*' '*/__MACOSX/*' '.git/*' '*/.git/*')
cp "$ARCHIVE" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/game.love"
