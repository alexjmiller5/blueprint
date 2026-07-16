#!/usr/bin/env bash
# seed-vault.sh — Documents how the OpenClaw 1Password vault was created.
# This is a REFERENCE script. The vault lives in 1Password's cloud and persists.
# Only run this if you need to recreate the vault from scratch.

set -euo pipefail

echo "This script creates the OpenClaw 1Password vault and seeds it with secrets"
echo "from the live OpenClaw config. Only run this for initial setup or recreation."
read -p "Continue? [y/N] " -n 1 -r; echo
[[ $REPLY =~ ^[Yy]$ ]] || exit 0

SOURCE="${1:-$HOME/.openclaw}"

# Create vault
op vault create "OpenClaw"

# Seed items from live config
TELEGRAM_TOKEN=$(jq -r '.channels.telegram.botToken' "$SOURCE/openclaw.json")
op item create --vault "OpenClaw" --category "API Credential" \
  --title "Telegram Bot Token" "credential=$TELEGRAM_TOKEN"

GATEWAY_TOKEN=$(jq -r '.gateway.auth.token' "$SOURCE/openclaw.json")
op item create --vault "OpenClaw" --category "API Credential" \
  --title "OpenClaw Gateway" "credential=$GATEWAY_TOKEN"

ANTHROPIC_KEY=$(jq -r '.profiles["anthropic:manual"].token' "$SOURCE/agents/main/agent/auth-profiles.json")
op item create --vault "OpenClaw" --category "API Credential" \
  --title "OpenClaw Claude OAuth Token" "credential=$ANTHROPIC_KEY"

# Create service account scoped to the OpenClaw vault (read-only)
# This returns a token (ops_...) — store it in the vault itself for safekeeping
echo ""
echo "Creating service account with read access to OpenClaw vault..."
SA_TOKEN=$(op service-account create "OpenClaw Service Account" \
  --vault "OpenClaw:read_items" \
  --raw)

echo "Service account token: $SA_TOKEN"
echo "Storing token in 1Password..."

# Store the service account token in the vault for reference
op item create --vault "OpenClaw" --category "API Credential" \
  --title "OpenClaw Service Account" "credential=$SA_TOKEN"

echo ""
echo "Done. Verify with: op item list --vault OpenClaw"
echo "Test service account with: OP_SERVICE_ACCOUNT_TOKEN='$SA_TOKEN' op vault list"
