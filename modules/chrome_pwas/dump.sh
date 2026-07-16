#!/bin/bash
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PWA_DIR="$HOME/Applications/Chrome Apps.localized"
BACKUP_DIR="$SCRIPT_DIR/backup"
mkdir -p "$BACKUP_DIR"
OUT="$BACKUP_DIR/pwa_list.md"
echo "# Chrome PWAs" > "$OUT"
[ -d "$PWA_DIR" ] && ls "$PWA_DIR" | grep ".app" >> "$OUT"
