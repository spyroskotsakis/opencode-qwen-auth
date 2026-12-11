# opencode-qwen-auth

Use your **Qwen account** (Free, Plus, or Pro) with [OpenCode](https://opencode.ai) — no API key, no password, no extra billing. Sign in once with the same OAuth flow the official Qwen Code CLI uses, and OpenCode runs on your subscription quota.

> **v2 rewrite.** This project started as a v1-era OpenCode plugin by [bad-noodles](https://github.com/bad-noodles/opencode-qwen-auth). OpenCode v2 removed the legacy plugin API that version relied on, and Qwen also replaced the underlying OAuth endpoints it talked to. This fork replaces the broken plugin with a small **local sidecar proxy** that works with OpenCode v2 (and v1-style configs) using Qwen's *current* subscription OAuth flow — verified live against a Qwen Plus account (Dec 2026).

## How it works

```
OpenCode ──► 127.0.0.1:8865 (proxy) ──► api.qwen.ai/compatible-mode/v1
                │  adds Bearer token (auto-refreshed before expiry)
                └─ tokens stored in ~/.qwen/oauth_creds.json (chmod 600)
```

- **Device-flow OAuth** against `auth.qwen.ai` (same flow as `qwen` CLI)
- **Automatic token refresh** — refresh tokens rotate silently, 60s before expiry
- **Local-only** — the proxy binds to `127.0.0.1`, nothing is exposed to your network
- **No secrets in config files** — your OpenCode config only points at localhost

## Quickstart

```bash
git clone https://github.com/spyroskotsakis/opencode-qwen-auth.git
cd opencode-qwen-auth
./setup.sh
```

`setup.sh` checks Node.js, installs the proxy, logs you in (a browser window opens — approve it with your Qwen account), merges the `qwen` provider into `~/.config/opencode/opencode.json(c)`, and installs auto-start (launchd on macOS, systemd on Linux).

Then:

```bash
opencode          # in your project
```

Switch model with **`Ctrl+X` then `M`** (or `/models`) and pick **`qwen/qwen4-max`**.

## Requirements

- Node.js ≥ 20
- [OpenCode](https://opencode.ai/docs) (v1 or v2)
- A free [Qwen](https://chat.qwen.ai) account (Plus/Pro work too)

## Manual install

1. Copy the proxy somewhere and log in:

   ```bash
   mkdir -p ~/.local/share/qwen-oauth-proxy
   cp proxy.mjs ~/.local/share/qwen-oauth-proxy/
   node ~/.local/share/qwen-oauth-proxy/proxy.mjs login
   ```

2. Start it (or install auto-start; see `setup.sh` for your OS):

   ```bash
   node ~/.local/share/qwen-oauth-proxy/proxy.mjs
   ```

3. Add the provider to `~/.config/opencode/opencode.jsonc`:

   ```jsonc
   {
     "$schema": "https://opencode.ai/config.json",
     "provider": {
       "qwen": {
         "name": "Qwen (OAuth)",
         "npm": "@ai-sdk/openai-compatible",
         "options": {
           "apiKey": "qwen-oauth-proxy",
           "baseURL": "http://127.0.0.1:8865/v1"
         },
         "models": {
           "qwen4-max":     { "name": "Qwen4 Max",     "tool_call": true, "limit": { "context": 1000000, "output": 65536 } },
           "qwen3.8-max":   { "name": "Qwen3.8 Max",   "tool_call": true, "limit": { "context": 1000000, "output": 65536 } },
           "qwen3.8-flash": { "name": "Qwen3.8 Flash", "tool_call": true, "limit": { "context": 1000000, "output": 65536 } }
         }
       }
     }
   }
   ```

   (OpenCode v2 also accepts the `"providers"` key — `setup.sh` merges into whichever your file uses. The `apiKey` value is a placeholder the proxy ignores; real auth is injected per request.)

## Models

The model IDs depend on what your account tier exposes — the proxy just forwards. On a Plus account you get:

| OpenCode model | Description |
|---|---|
| `qwen/qwen4-max` | Qwen's strongest model — 1M context, native vision |
| `qwen/qwen3.8-max` | Main reasoning model, 1M context |
| `qwen/qwen3.8-flash` | Fast model, 1M context |

If a model ID doesn't exist on your tier, the API returns an error listing the ID — adjust the `models` block accordingly.

## Plan & limits

- Requests count against **your Qwen subscription quota** (Free / Plus / Pro) — no API-key billing.
- Quota and limits are defined by your plan; see **chat.qwen.ai → Settings → Plan** for your numbers. The API does not expose rate-limit headers.
- You can check which plan your login is bound to with:

  ```bash
  TOKEN=$(node -e "console.log(JSON.parse(require('fs').readFileSync(process.env.HOME+'/.qwen/oauth_creds.json')).access_token)")
  curl -s https://auth.qwen.ai/api/oauth/userinfo -H "Authorization: Bearer $TOKEN" \
    -H "User-Agent: Mozilla/5.0" -H "Origin: https://chat.qwen.ai"
  ```

  → `member_type` tells you (`free` / `plus` / `pro`).

## Troubleshooting

Run diagnostics first — include the output in any bug report:

```bash
./diagnose.sh
# or
node ~/.local/share/qwen-oauth-proxy/proxy.mjs diagnose
```

| Symptom | Fix |
|---|---|
| Browser opens but you only see the chat, no approval screen | Use the authorize URL printed in the terminal (`OPEN_THIS_URL:`), which carries the required `client/entry/paywallScene` params |
| `device/code` or `token` request fails with 405 / 404 | Qwen changed the OAuth endpoints again — check `REVERSE_ENGINEERING.md` and update `proxy.mjs`, or open an issue |
| `429` / quota errors | Your plan quota is exhausted — check usage on chat.qwen.ai, wait for reset, or switch accounts and re-login |
| Refresh token rejected (`invalid_grant`) | The session expired. Re-login: `node ~/.local/share/qwen-oauth-proxy/proxy.mjs login` |
| OpenCode fails with `BrotliDecompressionError` | You're running an old proxy version — pull the latest `proxy.mjs` |
| Everything looks right but OpenCode errors | Confirm the provider block points at `http://127.0.0.1:8865/v1` and the proxy is running (`diagnose`) |

## Security

- The proxy listens on **127.0.0.1 only** — no network exposure.
- Tokens are stored in `~/.qwen/oauth_creds.json` with `0600` permissions.
- Your **password never touches this tool** — only short-lived OAuth tokens.
- OpenCode config contains only a localhost URL and a placeholder API key.

## Uninstall

```bash
./uninstall.sh                      # proxy + auto-start (keeps credentials)
./uninstall.sh --purge-creds        # also delete stored tokens
./uninstall.sh --purge-config       # also remove the qwen provider block
```

## FAQ

**Does this work with the free Qwen tier?**
Yes — any account that can sign in to chat.qwen.ai. Free-tier quotas are lower; Plus/Pro get more headroom and stronger models.

**Does this need my password or an API key?**
Neither. OAuth device flow: you approve in the browser, only tokens are stored locally.

**Will Qwen break this?**
Possibly — this reverse-engineers the official CLI's OAuth flow (like all third-party clients). If Alibaba changes the flow, update `proxy.mjs` (see `REVERSE_ENGINEERING.md`) or file an issue.

**What happened to the original npm plugin?**
It targeted OpenCode v1's plugin API, which v2 dropped ("Plugin entrypoint not found"), and its OAuth endpoints have since changed. This fork ships the working replacement.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Bug reports should include the output of `./diagnose.sh`.

## Credits & license

- Original concept and v1 plugin: [bad-noodles/opencode-qwen-auth](https://github.com/bad-noodles/opencode-qwen-auth) (MIT)
- OAuth flow facts derived from the official [QwenLM/qwen-code](https://github.com/QwenLM/qwen-code) CLI (Apache-2.0) — see [REVERSE_ENGINEERING.md](REVERSE_ENGINEERING.md) and [NOTICE.md](NOTICE.md)

MIT licensed — see [LICENSE](LICENSE).
