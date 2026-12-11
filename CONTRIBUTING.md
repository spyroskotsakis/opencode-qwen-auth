# Contributing

Thanks for helping! This is a small, focused project: a local OAuth sidecar for
OpenCode + Qwen.

## Development setup

```bash
git clone git@github.com:spyroskotsakis/opencode-qwen-auth.git
cd opencode-qwen-auth
```

There are no dependencies — `proxy.mjs` runs on stock Node.js ≥ 20 (built-in
`fetch`, no npm packages).

## Testing

1. Log in and start the proxy locally:

   ```bash
   node proxy.mjs login     # approves in your browser
   node proxy.mjs           # serves http://127.0.0.1:8865
   ```

2. Point an OpenAI-compatible client at `http://127.0.0.1:8865/v1` — for a
   quick check:

   ```bash
   curl -s http://127.0.0.1:8865/v1/chat/completions \
     -H "Content-Type: application/json" \
     -d '{"model":"qwen3.8-flash","messages":[{"role":"user","content":"hi"}],"max_tokens":10}'
   ```

3. Full diagnostics: `./diagnose.sh`

Please run `./diagnose.sh` and include its output in bug reports.

## Pull requests

- Keep `proxy.mjs` dependency-free (std library only).
- If Qwen changed their OAuth flow, update `REVERSE_ENGINEERING.md` alongside
  the code.
- Test on the oldest Node LTS you support (≥ 20).
