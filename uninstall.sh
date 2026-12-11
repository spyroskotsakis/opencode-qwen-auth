#!/usr/bin/env bash
# uninstall.sh — remove the Qwen OAuth proxy, its auto-start service, and
# (optionally) your credentials and the `qwen` provider block from your
# OpenCode config.
#
#   ./uninstall.sh                remove proxy + auto-start (keep credentials)
#   ./uninstall.sh --purge-creds  also delete ~/.qwen/oauth_creds.json
#   ./uninstall.sh --purge-config also remove the qwen provider from opencode.json(c)
set -euo pipefail

PURGE_CREDS=0
PURGE_CONFIG=0
for arg in "$@"; do
  case "$arg" in
    --purge-creds) PURGE_CREDS=1 ;;
    --purge-config) PURGE_CONFIG=1 ;;
  esac
done

say() { printf "\033[1;36m==>\033[0m %s\n" "$*"; }
ok()  { printf "\033[1;32m✔\033[0m %s\n" "$*"; }

say "Stopping and removing the auto-start service…"
case "$(uname -s)" in
  Darwin)
    PLIST="$HOME/Library/LaunchAgents/com.qwen-oauth-proxy.plist"
    launchctl unload "$PLIST" 2>/dev/null || true
    rm -f "$PLIST"
    ;;
  Linux)
    systemctl --user disable --now qwen-oauth-proxy.service 2>/dev/null || true
    rm -f "$HOME/.config/systemd/user/qwen-oauth-proxy.service"
    systemctl --user daemon-reload
    ;;
esac
ok "Auto-start removed."

say "Removing the proxy files…"
rm -rf "$HOME/.local/share/qwen-oauth-proxy"
ok "Removed ~/.local/share/qwen-oauth-proxy."

if [ "$PURGE_CREDS" -eq 1 ]; then
  rm -f "$HOME/.qwen/oauth_creds.json"
  ok "Removed credentials (~/.qwen/oauth_creds.json)."
else
  say "Kept credentials at ~/.qwen/oauth_creds.json (re-run with --purge-creds to delete)."
fi

if [ "$PURGE_CONFIG" -eq 1 ] && command -v node >/dev/null 2>&1; then
  CONFIG_FILE="$HOME/.config/opencode/opencode.jsonc"
  [ -f "$CONFIG_FILE" ] || CONFIG_FILE="$HOME/.config/opencode/opencode.json"
  if [ -f "$CONFIG_FILE" ]; then
    node - "$CONFIG_FILE" <<'NODEJS'
const fs = require("fs");
const file = process.argv[2];
try {
  const config = JSON.parse(fs.readFileSync(file, "utf8"));
  let removed = false;
  for (const key of ["providers", "provider"]) {
    if (config[key] && config[key].qwen) { delete config[key].qwen; removed = true; }
  }
  if (removed) fs.writeFileSync(file, JSON.stringify(config, null, 2) + "\n");
} catch {
  // leave the file untouched if it can't be parsed
}
NODEJS
    ok "Removed the qwen provider block from $CONFIG_FILE."
  fi
else
  say "To remove the 'qwen' provider from your OpenCode config, delete the"
  say "qwen block under \"provider\" (or \"providers\") in ~/.config/opencode/opencode.json(c)."
fi

say "Done. The proxy and OpenCode provider are uninstalled."
