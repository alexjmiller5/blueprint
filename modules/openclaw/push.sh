#!/usr/bin/env bash
# push.sh — Capture live OpenClaw state → redact secrets → write to blueprint.
#
# Usage: push.sh [--source DIR] [--blueprint DIR]
#   Defaults: --source ~/.openclaw  --blueprint <script-dir>

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# --- Defaults ---
SOURCE="$HOME/.openclaw"
BLUEPRINT="$SCRIPT_DIR"

# --- Parse args ---
while [[ $# -gt 0 ]]; do
  case "$1" in
    --source)   SOURCE="$2";    shift 2 ;;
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

if [[ ! -d "$SOURCE" ]]; then
  echo "Error: Source directory does not exist: $SOURCE" >&2
  exit 1
fi

if [[ ! -f "$SECRET_MAP" ]]; then
  echo "Error: secret-map.json not found at: $SECRET_MAP" >&2
  exit 1
fi

echo "==> Pushing live config to blueprint"
echo "    Source:    $SOURCE"
echo "    Blueprint: $BLUEPRINT"
echo ""

# --- Step 1: Secret-mapped files → config/ ---
echo "--- Redacting secrets into config/ ---"

# Iterate over each file key in secret-map.json
for file_key in $(jq -r 'keys[]' "$SECRET_MAP"); do
  src_file="$SOURCE/$file_key"
  dest_file="$BLUEPRINT/config/$file_key"

  if [[ ! -f "$src_file" ]]; then
    echo "Warning: Source file not found, skipping: $src_file" >&2
    continue
  fi

  # Create destination directory
  mkdir -p "$(dirname "$dest_file")"

  # Build jq filter chain: replace each secret value with its op:// ref
  jq_filter="."
  while IFS= read -r entry; do
    jq_path=$(echo "$entry" | jq -r '.jq')
    op_ref=$(echo "$entry" | jq -r '.ref')
    jq_filter="$jq_filter | $jq_path = \"$op_ref\""
  done < <(jq -c ".\"$file_key\"[]" "$SECRET_MAP")

  # Apply filter
  jq "$jq_filter" "$src_file" > "$dest_file"
  echo "    Redacted: $file_key"
done

# --- Step 2: Normalize Docker paths in config/openclaw.json ---
echo ""
echo "--- Normalizing config/openclaw.json for native mode ---"

OPENCLAW_CONFIG="$BLUEPRINT/config/openclaw.json"
if [[ -f "$OPENCLAW_CONFIG" ]]; then
  jq '
    del(.agents.defaults.workspace) |
    del(.agents.defaults.sandbox) |
    .gateway.bind = "tailnet" |
    .gateway.tailscale.mode = "off" |
    del(.gateway.tailscale.resetOnExit)
  ' "$OPENCLAW_CONFIG" > "$OPENCLAW_CONFIG.tmp"
  mv "$OPENCLAW_CONFIG.tmp" "$OPENCLAW_CONFIG"
  echo "    Deleted .agents.defaults.workspace (OpenClaw defaults correctly)"
  echo "    Deleted .agents.defaults.sandbox (native mode, no Docker sandbox)"
  echo "    Set .gateway.bind = \"tailnet\""
  echo "    Set .gateway.tailscale.mode = \"off\""
fi

# --- Step 3: Non-secret state → state/ ---
echo ""
echo "--- Copying non-secret state files ---"

# credentials/
if [[ -d "$SOURCE/credentials" ]]; then
  mkdir -p "$BLUEPRINT/state/credentials"
  cp "$SOURCE/credentials/telegram-allowFrom.json" "$BLUEPRINT/state/credentials/" 2>/dev/null && echo "    Copied: credentials/telegram-allowFrom.json" || true
  cp "$SOURCE/credentials/telegram-pairing.json" "$BLUEPRINT/state/credentials/" 2>/dev/null && echo "    Copied: credentials/telegram-pairing.json" || true
fi

# telegram/
if [[ -d "$SOURCE/telegram" ]]; then
  mkdir -p "$BLUEPRINT/state/telegram"
  cp "$SOURCE/telegram/update-offset-default.json" "$BLUEPRINT/state/telegram/" 2>/dev/null && echo "    Copied: telegram/update-offset-default.json" || true
fi

# cron/
if [[ -d "$SOURCE/cron" ]]; then
  mkdir -p "$BLUEPRINT/state/cron"
  cp "$SOURCE/cron/jobs.json" "$BLUEPRINT/state/cron/" 2>/dev/null && echo "    Copied: cron/jobs.json" || true
fi

# agents/main/sessions/
if [[ -d "$SOURCE/agents/main/sessions" ]]; then
  mkdir -p "$BLUEPRINT/state/agents/main/sessions"
  cp "$SOURCE/agents/main/sessions/sessions.json" "$BLUEPRINT/state/agents/main/sessions/" 2>/dev/null && echo "    Copied: agents/main/sessions/sessions.json" || true
  # Copy session JSONL files
  for f in "$SOURCE/agents/main/sessions/"*.jsonl; do
    if [[ -f "$f" ]]; then
      cp "$f" "$BLUEPRINT/state/agents/main/sessions/"
      echo "    Copied: agents/main/sessions/$(basename "$f")"
    fi
  done
fi

# --- Step 4: Workspace → workspace/ ---
echo ""
echo "--- Copying workspace files ---"

mkdir -p "$BLUEPRINT/workspace/memory"

# Copy *.md files (not .git/)
for f in "$SOURCE/workspace/"*.md; do
  if [[ -f "$f" ]]; then
    cp "$f" "$BLUEPRINT/workspace/"
    echo "    Copied: workspace/$(basename "$f")"
  fi
done

# Copy memory/
if [[ -d "$SOURCE/workspace/memory" ]]; then
  for f in "$SOURCE/workspace/memory/"*.md; do
    if [[ -f "$f" ]]; then
      cp "$f" "$BLUEPRINT/workspace/memory/"
      echo "    Copied: workspace/memory/$(basename "$f")"
    fi
  done
fi

# --- Step 5: Skills → skills/ ---
echo ""
echo "--- Copying skills ---"

mkdir -p "$BLUEPRINT/skills"
if [[ -d "$SOURCE/skills" ]] && [ "$(ls -A "$SOURCE/skills" 2>/dev/null)" ]; then
  cp -r "$SOURCE/skills/"* "$BLUEPRINT/skills/" 2>/dev/null && echo "    Copied skills" || echo "    No custom skills found"
else
  echo "    No custom skills directory (using bundled skills only)"
fi

# --- Step 6: Verification ---
echo ""
echo "--- Verifying no plaintext secrets in config/ ---"

LEAK_FOUND=0

# Known secret patterns to check for
# Telegram bot tokens: digits:alphanumeric (at least 30 chars after colon)
if grep -rqE '[0-9]{8,}:[A-Za-z0-9_-]{30,}' "$BLUEPRINT/config/" 2>/dev/null; then
  echo "ERROR: Possible Telegram bot token found in config/" >&2
  grep -rnE '[0-9]{8,}:[A-Za-z0-9_-]{30,}' "$BLUEPRINT/config/" >&2
  LEAK_FOUND=1
fi

# Anthropic API keys: sk-ant-
if grep -rq 'sk-ant-' "$BLUEPRINT/config/" 2>/dev/null; then
  echo "ERROR: Possible Anthropic API key found in config/" >&2
  grep -rn 'sk-ant-' "$BLUEPRINT/config/" >&2
  LEAK_FOUND=1
fi

# Long hex strings (64+ chars) that aren't op:// refs
if grep -rPo '(?<!op://)[a-f0-9]{64,}' "$BLUEPRINT/config/" 2>/dev/null; then
  echo "ERROR: Possible gateway token (long hex string) found in config/" >&2
  LEAK_FOUND=1
fi

if [[ "$LEAK_FOUND" -eq 1 ]]; then
  echo ""
  echo "FAILED: Plaintext secrets detected in config/ files!" >&2
  echo "Check secret-map.json covers all secrets." >&2
  exit 1
fi

echo "    OK — no known secret patterns found"
echo ""
echo "==> Push complete!"
echo ""
echo "Review the generated files:"
echo "  config/       — Config files with op:// placeholders"
echo "  state/        — Non-secret state files"
echo "  workspace/    — Agent workspace files"
