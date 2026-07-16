#!/usr/bin/env bash
# setup.sh — Full native OpenClaw setup: user, install, systemd, Tailscale lockdown.
#
# Usage: setup.sh [--user USERNAME] [--blueprint DIR] [--cleanup-docker]
#   Defaults: --user openclaw  --blueprint <script-dir>

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# --- Defaults ---
OC_USER="openclaw"
BLUEPRINT="$SCRIPT_DIR"
CLEANUP_DOCKER=false

# --- Parse args ---
while [[ $# -gt 0 ]]; do
  case "$1" in
    --user)      OC_USER="$2";    shift 2 ;;
    --blueprint) BLUEPRINT="$2";  shift 2 ;;
    --cleanup-docker) CLEANUP_DOCKER=true; shift ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

OC_HOME="/home/$OC_USER"
OC_STATE="$OC_HOME/.openclaw"

# ============================================================
# Step 1: Prerequisites
# ============================================================
echo "==> Step 1: Checking prerequisites"

if [[ $EUID -eq 0 ]]; then
  echo "Error: Do not run this script as root. Run as your admin user (uses sudo internally)." >&2
  exit 1
fi

if ! sudo -n true 2>/dev/null; then
  echo "Error: sudo access required. Run 'sudo -v' first." >&2
  exit 1
fi

if ! command -v op &>/dev/null; then
  echo "Error: 1Password CLI (op) is required." >&2
  exit 1
fi

if ! op vault list &>/dev/null; then
  echo "Error: 1Password CLI is not signed in." >&2
  echo "Run 'eval \$(op signin)' or set OP_SERVICE_ACCOUNT_TOKEN." >&2
  exit 1
fi

# Install jq if missing
if ! command -v jq &>/dev/null; then
  echo "    Installing jq..."
  sudo apt-get update -qq && sudo apt-get install -y -qq jq
fi

echo "    OK"

# ============================================================
# Step 2: Create user
# ============================================================
echo ""
echo "==> Step 2: Creating user '$OC_USER'"

if id "$OC_USER" &>/dev/null; then
  echo "    User '$OC_USER' already exists — skipping"
else
  sudo useradd -m -s /bin/bash "$OC_USER"
  echo "    Created user: $OC_USER"
fi

# ============================================================
# Step 3: Home dir permissions
# ============================================================
echo ""
echo "==> Step 3: Setting home directory permissions"

# Allow openclaw user to read the admin user's home (for blueprint access during setup)
chmod 755 "$HOME"
echo "    Set $HOME to 755"

# Allow the admin user to write into openclaw's home during restore (restore.sh runs as the admin user for op access)
sudo chmod 755 "$OC_HOME"
echo "    Set $OC_HOME to 755 (temporary — restore needs write access)"

# ============================================================
# Step 4: Install OpenClaw
# ============================================================
echo ""
echo "==> Step 4: Installing OpenClaw for $OC_USER"

if sudo -u "$OC_USER" test -x "$OC_STATE/bin/openclaw"; then
  echo "    OpenClaw already installed — skipping"
else
  sudo -u "$OC_USER" bash -c 'curl -fsSL https://openclaw.ai/install-cli.sh | bash'
  echo "    Installed OpenClaw CLI"
fi

# ============================================================
# Step 5: Create directory structure
# ============================================================
echo ""
echo "==> Step 5: Creating directory structure"

sudo -u "$OC_USER" mkdir -p \
  "$OC_STATE/agents/main/agent" \
  "$OC_STATE/agents/main/sessions" \
  "$OC_STATE/credentials" \
  "$OC_STATE/telegram" \
  "$OC_STATE/cron" \
  "$OC_STATE/workspace/memory" \
  "$OC_STATE/skills"

# Make writable by the admin user so restore.sh can write files (runs as the admin user for op access)
sudo chmod -R 777 "$OC_STATE"
echo "    Created directories under $OC_STATE (world-writable for restore)"

# ============================================================
# Step 6: Run restore.sh
# ============================================================
echo ""
echo "==> Step 6: Running restore.sh (as $(whoami) — has op access)"

"$BLUEPRINT/restore.sh" --target "$OC_STATE" --blueprint "$BLUEPRINT"

# ============================================================
# Step 7: Fix ownership
# ============================================================
echo ""
echo "==> Step 7: Fixing file ownership"

sudo chown -R "$OC_USER:$OC_USER" "$OC_STATE"
sudo chmod 750 "$OC_HOME"
echo "    Set ownership: $OC_USER:$OC_USER on $OC_STATE"
echo "    Set $OC_HOME to 750"

# ============================================================
# Step 8: Install Chromium for browser tool
# ============================================================
echo ""
echo "==> Step 8: Installing Chromium"

if command -v chromium-browser &>/dev/null; then
  echo "    Chromium already installed — skipping"
else
  sudo apt-get update -qq && sudo apt-get install -y -qq chromium-browser
  echo "    Installed chromium-browser"
fi

# ============================================================
# Step 9: Enable lingering
# ============================================================
echo ""
echo "==> Step 9: Enabling user lingering"

sudo loginctl enable-linger "$OC_USER"
echo "    Enabled linger for $OC_USER"

# ============================================================
# Step 10: Wait for user manager
# ============================================================
echo ""
echo "==> Step 10: Waiting for user manager"

OC_UID=$(id -u "$OC_USER")
RUNTIME_DIR="/run/user/$OC_UID"

# Poll for the runtime directory to appear (up to 30 seconds)
for i in $(seq 1 30); do
  if [[ -d "$RUNTIME_DIR" ]]; then
    echo "    User manager ready: $RUNTIME_DIR"
    break
  fi
  if [[ $i -eq 30 ]]; then
    echo "    Warning: $RUNTIME_DIR not found after 30s. Attempting to start user manager..."
    sudo systemctl start "user@$OC_UID.service"
    sleep 2
  fi
  sleep 1
done

# ============================================================
# Step 11: Install systemd service
# ============================================================
echo ""
echo "==> Step 11: Installing systemd user service"

OC_ENV="XDG_RUNTIME_DIR=$RUNTIME_DIR DBUS_SESSION_BUS_ADDRESS=unix:path=$RUNTIME_DIR/bus"

# Use the openclaw CLI to install the gateway service
sudo -u "$OC_USER" env $OC_ENV "$OC_STATE/bin/openclaw" gateway install
echo "    Installed openclaw-gateway user service"

# ============================================================
# Step 12: Start service
# ============================================================
echo ""
echo "==> Step 12: Starting openclaw-gateway service"

sudo -u "$OC_USER" env $OC_ENV systemctl --user start openclaw-gateway
echo "    Started openclaw-gateway"

# Give it a moment to start up
sleep 3

sudo -u "$OC_USER" env $OC_ENV systemctl --user status openclaw-gateway --no-pager || true

# ============================================================
# Step 13: Lock down Tailscale
# ============================================================
echo ""
echo "==> Step 13: Locking down Tailscale"

sudo tailscale set --operator="$(whoami)"
echo "    Set Tailscale operator to $(whoami)"

# ============================================================
# Step 14: Firewall (Tailscale-only inbound)
# ============================================================
echo ""
echo "==> Step 14: Configuring UFW firewall"

# Check if ufw is installed
if command -v ufw &>/dev/null; then
  sudo ufw allow in on tailscale0
  sudo ufw default deny incoming
  # Non-interactive enable (use echo, not yes — yes triggers SIGPIPE + pipefail)
  echo "y" | sudo ufw enable
  echo "    Firewall configured: allow tailscale0, deny other incoming"
  sudo ufw status
else
  echo "    Warning: ufw not installed — skipping firewall setup"
  echo "    Install with: sudo apt-get install -y ufw"
fi

# ============================================================
# Step 15: Health check
# ============================================================
echo ""
echo "==> Step 15: Health check"

# Get Tailscale IP
TS_IP=$(tailscale ip -4 2>/dev/null || true)
if [[ -n "$TS_IP" ]]; then
  GATEWAY_TOKEN=$(op read "op://OpenClaw/OpenClaw Gateway/credential" 2>/dev/null || true)
  if [[ -n "$GATEWAY_TOKEN" ]]; then
    HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" \
      -H "Authorization: Bearer $GATEWAY_TOKEN" \
      "http://$TS_IP:18789/" 2>/dev/null || echo "000")
    if [[ "$HTTP_CODE" == "200" ]]; then
      echo "    Gateway health check passed (HTTP 200 at $TS_IP:18789)"
    else
      echo "    Warning: Gateway returned HTTP $HTTP_CODE (may still be starting up)"
      echo "    Try: curl -H 'Authorization: Bearer <token>' http://$TS_IP:18789/"
    fi
  else
    echo "    Skipping health check (could not read gateway token)"
  fi
else
  echo "    Skipping health check (no Tailscale IP found)"
fi

# ============================================================
# Step 16: Docker cleanup (optional)
# ============================================================
if [[ "$CLEANUP_DOCKER" == "true" ]]; then
  echo ""
  echo "==> Step 16: Docker cleanup"

  # Remove containers
  echo "    Removing containers..."
  docker ps -a --filter "name=openclaw" -q | xargs -r docker rm 2>/dev/null && echo "      Removed openclaw containers" || true

  # Remove images
  echo "    Removing images..."
  docker rmi openclaw:local 2>/dev/null && echo "      Removed: openclaw:local" || true
  docker rmi node:22-bookworm 2>/dev/null && echo "      Removed: node:22-bookworm" || true
  docker rmi openclaw-sandbox:bookworm-slim 2>/dev/null && echo "      Removed: openclaw-sandbox:bookworm-slim" || true
  docker rmi openclaw-sandbox-browser:bookworm-slim 2>/dev/null && echo "      Removed: openclaw-sandbox-browser:bookworm-slim" || true

  # Compose cleanup
  if [[ -d "$HOME/repos/openclaw" ]]; then
    echo "    Running docker compose down..."
    (cd "$HOME/repos/openclaw" && docker compose down --remove-orphans 2>/dev/null) && echo "      Done" || true
  fi

  echo "    Docker cleanup complete"
fi

# ============================================================
# Summary
# ============================================================
echo ""
echo "============================================================"
echo "  OpenClaw Native Setup Complete!"
echo "============================================================"
echo ""
echo "  User:     $OC_USER"
echo "  Home:     $OC_HOME"
echo "  State:    $OC_STATE"
echo "  Service:  openclaw-gateway (systemd user service)"
echo ""
echo "  Useful commands:"
echo ""
echo "    # Check service status"
echo "    OC_UID=\$(id -u $OC_USER)"
echo "    sudo -u $OC_USER XDG_RUNTIME_DIR=/run/user/\$OC_UID systemctl --user status openclaw-gateway"
echo ""
echo "    # View logs"
echo "    sudo -u $OC_USER XDG_RUNTIME_DIR=/run/user/\$OC_UID journalctl --user -u openclaw-gateway -f"
echo ""
echo "    # Restart service"
echo "    sudo -u $OC_USER XDG_RUNTIME_DIR=/run/user/\$OC_UID systemctl --user restart openclaw-gateway"
echo ""
echo "    # Test gateway"
echo "    curl -H 'Authorization: Bearer <token>' http://$(tailscale ip -4 2>/dev/null || echo '<tailscale-ip>'):18789/"
echo ""
echo "  Next steps:"
echo "    1. Send a Telegram message to verify the bot responds"
echo "    2. sudo reboot — verify the service comes back automatically"
echo "    3. Run setup.sh --cleanup-docker to remove Docker artifacts (~7.7GB)"
