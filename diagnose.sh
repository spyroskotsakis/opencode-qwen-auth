#!/usr/bin/env bash
# diagnose.sh — one-shot environment diagnostics for the Qwen OAuth proxy.
# Include the output of this script in any bug report.
set -uo pipefail

PORT="${QWEN_PROXY_PORT:-8865}"
CREDS="$HOME/.qwen/oauth_creds.json"

echo "── system ─────────────────────────────────────────────"
echo "OS: $(uname -srm)"
echo "Node: $(command -v node >/dev/null 2>&1 && node --version || echo 'NOT FOUND')"
echo "OpenCode: $(command -v opencode >/dev/null 2>&1 && opencode --version || echo 'NOT FOUND')"

echo "── credentials ────────────────────────────────────────"
if [ -f "$CREDS" ]; then
  node - "$CREDS" <<'NODEJS'
const fs = require("fs");
try {
  const c = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
  const mins = Math.round((c.expires_at - Date.now()) / 60000);
  console.log("creds file: present");
  console.log("access token:", c.expires_at > Date.now() ? `valid ~${mins} min` : "EXPIRED (proxy refreshes on demand)");
  console.log("refresh token:", c.refresh_token ? "present" : "MISSING");
  console.log("scope:", c.scope || "?");
} catch (e) {
  console.log("creds file: present but unreadable:", e.message);
}
NODEJS
else
  echo "creds file: MISSING (run: node ~/.local/share/qwen-oauth-proxy/proxy.mjs login)"
fi

echo "── proxy ──────────────────────────────────────────────"
if curl -sf -m 5 "http://127.0.0.1:$PORT/v1/models" -o /dev/null; then
  echo "proxy http://127.0.0.1:$PORT: OK"
else
  echo "proxy http://127.0.0.1:$PORT: NOT REACHABLE"
fi

echo "── live completion test ───────────────────────────────"
if curl -sf -m 90 "http://127.0.0.1:$PORT/v1/chat/completions" \
    -H "Content-Type: application/json" \
    -d '{"model":"qwen3.8-flash","messages":[{"role":"user","content":"Reply with exactly: PONG"}],"max_tokens":10}' \
    | grep -q '"content"' ; then
  echo "completion via proxy: OK"
else
  echo "completion via proxy: FAILED (see error output above)"
fi
