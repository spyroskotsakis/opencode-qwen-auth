#!/usr/bin/env bash
# setup.sh — one-command installer for the Qwen OAuth proxy for OpenCode.
#
# What it does:
#   1. Checks for Node.js >= 20
#   2. Installs proxy.mjs to ~/.local/share/qwen-oauth-proxy/
#   3. Logs you in with your Qwen account (device flow — browser opens)
#   4. Adds the `qwen` provider to your OpenCode config (opencode.json/jsonc)
#   5. Installs auto-start (launchd on macOS, systemd user unit on Linux)
#
# Safe to re-run: every step is idempotent.
set -euo pipefail

HOST="${QWEN_PROXY_HOST:-127.0.0.1}"
PORT="${QWEN_PROXY_PORT:-8865}"
INSTALL_DIR="$HOME/.local/share/qwen-oauth-proxy"
CREDS_PATH="${QWEN_CREDS_PATH:-$HOME/.qwen/oauth_creds.json}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

say()  { printf "\033[1;36m==>\033[0m %s\n" "$*"; }
ok()   { printf "\033[1;32m✔\033[0m %s\n" "$*"; }
warn() { printf "\033[1;33m!\033[0m %s\n" "$*"; }
die()  { printf "\033[1;31m✖\033[0m %s\n" "$*" >&2; exit 1; }

# ── 0. Node check (walk common nvm/brew installs) ───────────────────────────
find_node() {
  if command -v node >/dev/null 2>&1; then command -v node; return; fi
  local cand
  for cand in "$HOME/.nvm/versions/node"/*/bin/node /opt/homebrew/bin/node /usr/local/bin/node; do
    [ -x "$cand" ] && { echo "$cand"; return; }
  done
  die "Node.js not found. Install it (https://nodejs.org) and re-run."
}
NODE_BIN="$(find_node)"
NODE_MAJOR="$("$NODE_BIN" --version | sed 's/^v//' | cut -d. -f1)"
[ "$NODE_MAJOR" -ge 20 ] || die "Node.js >= 20 required (found $("$NODE_BIN" --version))."
ok "Node.js $("$NODE_BIN" --version) ($NODE_BIN)"

# ── 1. Install proxy ────────────────────────────────────────────────────────
mkdir -p "$INSTALL_DIR"
cp "$SCRIPT_DIR/proxy.mjs" "$INSTALL_DIR/proxy.mjs"
chmod +x "$INSTALL_DIR/proxy.mjs"
ok "Proxy installed to $INSTALL_DIR/proxy.mjs"

# ── 2. Login ────────────────────────────────────────────────────────────────
if [ -f "$CREDS_PATH" ]; then
  say "Existing credentials found — skipping login."
  say "To re-authenticate: $NODE_BIN $INSTALL_DIR/proxy.mjs login"
else
  say "No credentials yet. Logging in with your Qwen account…"
  say "A browser window will open — approve the request (you can use any Qwen Free/Plus/Pro account)."
  "$NODE_BIN" "$INSTALL_DIR/proxy.mjs" login
  ok "Logged in."
fi

# ── 3. Add the `qwen` provider to the OpenCode config ───────────────────────
CONFIG_FILE="$HOME/.config/opencode/opencode.jsonc"
[ -f "$CONFIG_FILE" ] || CONFIG_FILE="$HOME/.config/opencode/opencode.json"
mkdir -p "$HOME/.config/opencode"
touch "$CONFIG_FILE"

say "Merging the qwen provider into $CONFIG_FILE …"
export QWEN_PROVIDER_JSON
QWEN_PROVIDER_JSON="$(cat <<EOF
{
  "name": "Qwen (OAuth)",
  "npm": "@ai-sdk/openai-compatible",
  "options": { "apiKey": "qwen-oauth-proxy", "baseURL": "http://$HOST:$PORT/v1" },
  "models": {
    "qwen4-max":     { "name": "Qwen4 Max",     "tool_call": true, "limit": { "context": 1000000, "output": 65536 } },
    "qwen3.8-max":   { "name": "Qwen3.8 Max",   "tool_call": true, "limit": { "context": 1000000, "output": 65536 } },
    "qwen3.8-flash": { "name": "Qwen3.8 Flash", "tool_call": true, "limit": { "context": 1000000, "output": 65536 } }
  }
}
EOF
)"

"$NODE_BIN" - "$CONFIG_FILE" <<'NODEJS'
const fs = require("fs");
const path = require("path");

const file = process.argv[2];
const providerJson = process.env.QWEN_PROVIDER_JSON;

function stripJsonc(text) {
  // Remove // and /* */ comments outside of strings (heuristic; adequate for
  // typical OpenCode config files).
  let out = "";
  let inString = false;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (inString) {
      out += ch;
      if (ch === "\\") { out += text[++i] ?? ""; continue; }
      if (ch === '"') inString = false;
      continue;
    }
    if (ch === '"') { inString = true; out += ch; continue; }
    if (ch === "/" && text[i + 1] === "/") { while (i < text.length && text[i] !== "\n") i++; out += "\n"; continue; }
    if (ch === "/" && text[i + 1] === "*") { i += 2; while (i < text.length && !(text[i] === "*" && text[i + 1] === "/")) i++; i++; continue; }
    out += ch;
  }
  return out;
}

const raw = fs.existsSync(file) ? fs.readFileSync(file, "utf8") : "{}";
let config;
try {
  config = JSON.parse(raw);
} catch {
  config = JSON.parse(stripJsonc(raw) || "{}");
}

const provider = JSON.parse(providerJson);
// Merge into the key the file already uses; prefer `providers` (OpenCode v2),
// fall back to `provider` (v1-style, still accepted by v2).
if (config.providers && typeof config.providers === "object") {
  config.providers.qwen = provider;
} else if (config.provider && typeof config.provider === "object") {
  config.provider.qwen = provider;
} else {
  config.providers = { qwen: provider };
}

fs.writeFileSync(file, JSON.stringify(config, null, 2) + "\n");
console.log("  merged:", Object.keys(provider.models).map((m) => "qwen/" + m).join(", "));
NODEJS
ok "OpenCode config updated."

# ── 4. Auto-start ───────────────────────────────────────────────────────────
if [ "${QWEN_SETUP_NO_AUTOSTART:-0}" = "1" ]; then
  warn "Skipping auto-start (QWEN_SETUP_NO_AUTOSTART=1)."
  warn "Start the proxy manually: $NODE_BIN $INSTALL_DIR/proxy.mjs"
else
case "$(uname -s)" in
  Darwin)
    PLIST="$HOME/Library/LaunchAgents/com.qwen-oauth-proxy.plist"
    mkdir -p "$HOME/Library/LaunchAgents"
    cat > "$PLIST" <<PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.qwen-oauth-proxy</string>
    <key>ProgramArguments</key>
    <array>
        <string>$NODE_BIN</string>
        <string>$INSTALL_DIR/proxy.mjs</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
        <key>QWEN_PROXY_HOST</key>
        <string>$HOST</string>
        <key>QWEN_PROXY_PORT</key>
        <string>$PORT</string>
    </dict>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>$HOME/.qwen/proxy-launchd.log</string>
    <key>StandardErrorPath</key>
    <string>$HOME/.qwen/proxy-launchd.err.log</string>
</dict>
</plist>
PLISTEOF
    mkdir -p "$HOME/.qwen"
    launchctl unload "$PLIST" 2>/dev/null || true
    launchctl load "$PLIST"
    ok "Auto-start installed (launchd: com.qwen-oauth-proxy)"
    ;;
  Linux)
    UNIT_DIR="$HOME/.config/systemd/user"
    mkdir -p "$UNIT_DIR"
    cat > "$UNIT_DIR/qwen-oauth-proxy.service" <<UNITEOF
[Unit]
Description=Qwen OAuth proxy for OpenCode
After=network-online.target

[Service]
ExecStart=$NODE_BIN $INSTALL_DIR/proxy.mjs
Environment=QWEN_PROXY_HOST=$HOST QWEN_PROXY_PORT=$PORT
Restart=on-failure
RestartSec=3

[Install]
WantedBy=default.target
UNITEOF
    systemctl --user daemon-reload
    systemctl --user enable --now qwen-oauth-proxy.service
    ok "Auto-start installed (systemd user unit: qwen-oauth-proxy.service)"
    ;;
  *)
    warn "No auto-start installed for this OS."
    warn "Start the proxy manually: $NODE_BIN $INSTALL_DIR/proxy.mjs"
    ;;
esac
fi

# ── Done ────────────────────────────────────────────────────────────────────
cat <<DONE

All set!

  • Proxy runs on http://$HOST:$PORT
  • Provider "qwen" added to $CONFIG_FILE
  • Models: qwen/qwen4-max · qwen/qwen3.8-max · qwen/qwen3.8-flash

Next steps:
  1. Start OpenCode in your project:  opencode
  2. Switch model (Ctrl+X, then M — or /models) and pick qwen/qwen4-max

Diagnostics:  $NODE_BIN $INSTALL_DIR/proxy.mjs diagnose
Uninstall:   ./uninstall.sh
DONE
