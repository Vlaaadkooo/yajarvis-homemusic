#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="/var/home/admin/Projects/homemusic-plugin-jarvis"
SRC_DIR="$PROJECT_DIR/src"
ZIP="$PROJECT_DIR/homemusic-navidrome.zip"

cd "$SRC_DIR"
luac -p main.lua
rm -f "$ZIP"
zip -q -r "$ZIP" plugin.json main.lua
echo "Built: $ZIP"
ls -lh "$ZIP"
