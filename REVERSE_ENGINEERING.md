# Reverse engineering notes

How the current Qwen subscription OAuth flow was derived, so future changes can
be fixed the same way.

## Source of truth

The constants and endpoints in `proxy.mjs` are verified against the **official
Qwen Code CLI** source, as of Dec 2026:

- Repo: [QwenLM/qwen-code](https://github.com/QwenLM/qwen-code) (Apache-2.0)
- `packages/core/src/qwen/subscription-oauth-client.ts` — device flow client
- `packages/core/src/qwen/oauth-config.ts` — base URL, client ID, model constants
- `packages/cli/src/ui/auth/use-subscription.ts` — how the authorize URL is built

The relevant values:

| Constant | Value |
|---|---|
| OAuth base | `https://auth.qwen.ai` |
| Client ID | `qwen-code-cli` |
| Scope | `model:invoke profile:read` |
| Device code endpoint | `POST /api/oauth/device/code` |
| Token endpoint | `POST /api/oauth/token` |
| Device grant type | `urn:ietf:params:oauth:grant-type:device_code` |
| Refresh grant type | `refresh_token` |
| Authorize URL | `https://chat.qwen.ai/authorize?user_code=<code>&client=cli&entry=qwen_code&paywallScene=cli` |
| Inference base | `https://api.qwen.ai/compatible-mode/v1` |
| Inference auth | `Authorization: Bearer <access_token>` (no DashScope headers) |

## What changed from the old flow (why v1 plugins broke)

The original `bad-noodles` plugin (Mar 2026) used:

- `https://chat.qwen.ai/api/v1/oauth2/device/code` / `.../oauth2/token`
- Client ID `f0304373b74a44d2b584a3fb70ca9e56`
- PKCE (`code_challenge` / `code_verifier`)
- Scope `openid profile email model.completion`
- A `resource_url` field in the token response to pick the API base
- DashScope request headers (`X-DashScope-AuthType: qwen-oauth`, …)
- Model `qwen3-coder-plus`

All of that now returns errors from the server (e.g. `405` on the token
endpoint). The current flow:

- moved OAuth to `auth.qwen.ai` with a new client ID and scope,
- dropped PKCE from the device flow,
- dropped `resource_url` (API base is fixed at `api.qwen.ai`),
- uses plain Bearer auth on the API (no DashScope headers),
- authorizes via `/authorize?user_code=…&client=cli&entry=qwen_code&paywallScene=cli`
  (the server's `verification_uri_complete` points at a `/device` page that does
  **not** show an approval screen to signed-in users),
- serves subscription models (`qwen4-max`, `qwen3.8-max`, `qwen3.8-flash`) with
  `qwen3.8-max` as the CLI's default.

## Token & refresh behavior

- Device token response: `{ access_token, refresh_token, token_type, expires_in, scope }`
- Access tokens are short-lived (≈15 min observed); the proxy refreshes 60 s
  before expiry using the refresh token.
- Refresh token rotation: the token response to a refresh may include a new
  refresh token; the proxy stores it when present.
- On `invalid_grant` the proxy logs a re-login hint.

## Keeping up with Qwen changes

1. Pull the latest `qwen-code` source:

   ```bash
   git clone --depth 1 https://github.com/QwenLM/qwen-code /tmp/qwen-code
   ```

2. Compare the files listed above with `proxy.mjs` — update endpoints, client
   ID, scope, grant types, or model IDs as needed.

3. Also test with the `diagnose.sh` script and a live completion.

## Attribution

Facts in this document and the constants in `proxy.mjs` are derived from
QwenLM/qwen-code (Apache-2.0). See [NOTICE.md](NOTICE.md).
