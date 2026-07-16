#!/usr/bin/env bash
# restore.sh — Read blueprint with op:// placeholders → resolve from 1Password → write to target.
#
# Usage: restore.sh [--target DIR] [--blueprint DIR]
#   Defaults: --target ~/.openclaw  --blueprint <script-dir>

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# --- Defaults ---
TARGET="$HOME/.openclaw"
BLUEPRINT="$SCRIPT_DIR"

# --- Parse args ---
while [[ $# -gt 0 ]]; do
  case "$1" in
    --target)    TARGET="$2";    shift 2 ;;
    --blueprint) BLUEPRINT="$2"; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

SECRET_MAP="$BLUEPRINT/secret-map.json"

# --- Prerequisites ---
if ! command -v jq &>/dev/null; then
  echo "Error: jq is required but not installed." >&2
  exit 1
fi

if ! command -v op &>/dev/null; then
  echo "Error: 1Password CLI (op) is required but not installed." >&2
  exit 1
fi

# Check op is signed in (either interactive or service account)
if ! op vault list &>/dev/null; then
  echo "Error: 1Password CLI is not signed in." >&2
  echo "Run 'eval \$(op signin)' or set OP_SERVICE_ACCOUNT_TOKEN." >&2
  exit 1
fi

if [[ ! -f "$SECRET_MAP" ]]; then
  echo "Error: secret-map.json not found at: $SECRET_MAP" >&2
  exit 1
fi

echo "==> Restoring blueprint to target"
echo "    Blueprint: $BLUEPRINT"
echo "    Target:    $TARGET"
echo ""

# --- Step 1: Secret-mapped files → resolve and write ---
echo "--- Resolving secrets into config files ---"

for file_key in $(jq -r 'keys[]' "$SECRET_MAP"); do
  src_file="$BLUEPRINT/config/$file_key"
  dest_file="$TARGET/$file_key"

  if [[ ! -f "$src_file" ]]; then
    echo "Warning: Blueprint config not found, skipping: $src_file" >&2
    continue
  fi

  # Create destination directory
  mkdir -p "$(dirname "$dest_file")"

  # Start with the template
  cp "$src_file" "$dest_file"

  # Resolve each secret
  while IFS= read -r entry; do
    jq_path=$(echo "$entry" | jq -r '.jq')
    op_ref=$(echo "$entry" | jq -r '.ref')

    echo "    Resolving: $op_ref"
    value=$(op read "$op_ref")

    # Use jq --arg to properly escape the value into the JSON
    jq --arg v "$value" "$jq_path = \$v" "$dest_file" > "$dest_file.tmp"
    mv "$dest_file.tmp" "$dest_file"
  done < <(jq -c ".\"$file_key\"[]" "$SECRET_MAP")

  # Secure permissions — config files contain secrets
  chmod 600 "$dest_file"
  echo "    Wrote: $file_key (mode 600)"
done

# --- Step 2: State files → copy preserving structure ---
echo ""
echo "--- Copying state files ---"

if [[ -d "$BLUEPRINT/state" ]]; then
  # credentials/
  if [[ -d "$BLUEPRINT/state/credentials" ]]; then
    mkdir -p "$TARGET/credentials"
    cp "$BLUEPRINT/state/credentials/"*.json "$TARGET/credentials/" 2>/dev/null || true
    echo "    Copied: credentials/"
  fi

  # telegram/
  if [[ -d "$BLUEPRINT/state/telegram" ]]; then
    mkdir -p "$TARGET/telegram"
    cp "$BLUEPRINT/state/telegram/"*.json "$TARGET/telegram/" 2>/dev/null || true
    echo "    Copied: telegram/"
  fi

  # cron/
  if [[ -d "$BLUEPRINT/state/cron" ]]; then
    mkdir -p "$TARGET/cron"
    cp "$BLUEPRINT/state/cron/"*.json "$TARGET/cron/" 2>/dev/null || true
    echo "    Copied: cron/"
  fi

  # agents/main/sessions/
  if [[ -d "$BLUEPRINT/state/agents/main/sessions" ]]; then
    mkdir -p "$TARGET/agents/main/sessions"
    cp "$BLUEPRINT/state/agents/main/sessions/"* "$TARGET/agents/main/sessions/" 2>/dev/null || true
    echo "    Copied: agents/main/sessions/"
  fi
fi

# --- Step 3: Patch sessions.json — replace Docker paths ---
echo ""
echo "--- Patching session paths ---"

SESSIONS_FILE="$TARGET/agents/main/sessions/sessions.json"
if [[ -f "$SESSIONS_FILE" ]]; then
  # Replace /home/node/.openclaw → target path using jq walk+gsub
  jq --arg target "$TARGET" '
    walk(
      if type == "string" then
        gsub("/home/node/.openclaw"; $target)
      else
        .
      end
    )
  ' "$SESSIONS_FILE" > "$SESSIONS_FILE.tmp"
  mv "$SESSIONS_FILE.tmp" "$SESSIONS_FILE"
  chmod 600 "$SESSIONS_FILE"
  echo "    Patched /home/node/.openclaw → $TARGET in sessions.json"
fi

# --- Step 4: Workspace → copy ---
echo ""
echo "--- Copying workspace ---"

if [[ -d "$BLUEPRINT/workspace" ]]; then
  mkdir -p "$TARGET/workspace/memory"

  # Copy *.md files
  for f in "$BLUEPRINT/workspace/"*.md; do
    if [[ -f "$f" ]]; then
      cp "$f" "$TARGET/workspace/"
      echo "    Copied: workspace/$(basename "$f")"
    fi
  done

  # Copy memory/
  if [[ -d "$BLUEPRINT/workspace/memory" ]]; then
    for f in "$BLUEPRINT/workspace/memory/"*; do
      if [[ -f "$f" ]]; then
        cp "$f" "$TARGET/workspace/memory/"
        echo "    Copied: workspace/memory/$(basename "$f")"
      fi
    done
  fi

  # Initialize workspace git repo if it doesn't exist
  if [[ ! -d "$TARGET/workspace/.git" ]]; then
    (cd "$TARGET/workspace" && git init -q && git add -A && git commit -q -m "Initial workspace" 2>/dev/null || true)
    echo "    Initialized workspace git repo"
  fi
fi

# --- Step 5: Skills → copy ---
echo ""
echo "--- Copying skills ---"

if [[ -d "$BLUEPRINT/skills" ]] && [ "$(ls -A "$BLUEPRINT/skills" 2>/dev/null)" ]; then
  mkdir -p "$TARGET/skills"
  # Only copy if there are actual files (not just .gitkeep)
  find "$BLUEPRINT/skills" -mindepth 1 -not -name '.gitkeep' -print -quit | grep -q . && {
    cp -r "$BLUEPRINT/skills/"* "$TARGET/skills/" 2>/dev/null
    echo "    Copied custom skills"
  } || echo "    No custom skills to copy"
else
  echo "    No skills directory"
fi

echo ""
echo "==> Restore complete!"
echo ""
echo "Files written to: $TARGET"
echo "Config files have mode 600 (owner-read/write only)."
