#!/bin/bash
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
while read app; do
    osascript -e "tell application \"System Events\" to make new login item at end with properties {path:\"/Applications/${app}.app\", hidden:false}"
done < "$SCRIPT_DIR/backup/items.txt"