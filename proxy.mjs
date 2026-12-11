#!/usr/bin/env node
// qwen-oauth-proxy — local sidecar that signs OpenCode into a Qwen account
// (Free / Plus / Pro) using the same subscription device-flow OAuth as the
// official Qwen Code CLI. OpenCode talks to it as a plain OpenAI-compatible
// provider on 127.0.0.1 — no API key, no password, tokens auto-refresh.
//
// Usage:
//   node proxy.mjs login     — device-flow login, saves tokens, exits
//   node proxy.mjs           — start the proxy server (auto-refreshes tokens)
//   node proxy.mjs diagnose  — print environment + credential diagnostics
//
// Endpoints mirror the current official Qwen Code CLI (see
// REVERSE_ENGINEERING.md for sources).

import { execFile } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir, platform } from "node:os";
import { join } from "node:path";
import http from "node:http";

const HOST = process.env.QWEN_PROXY_HOST || "127.0.0.1";
const PORT = Number(process.env.QWEN_PROXY_PORT || 8865);
const CREDS_PATH = process.env.QWEN_CREDS_PATH || join(homedir(), ".qwen", "oauth_creds.json");
const LOG_PATH = join(homedir(), ".qwen", "proxy.log");

// Official Qwen Code CLI OAuth configuration.
const OAUTH_BASE = "https://auth.qwen.ai";
const CLIENT_ID = "qwen-code-cli";
const SCOPE = "model:invoke profile:read";
const DEVICE_URL = `${OAUTH_BASE}/api/oauth/device/code`;
const TOKEN_URL = `${OAUTH_BASE}/api/oauth/token`;
const API_BASE = "https://api.qwen.ai/compatible-mode";

// The portal grants subscription quota only when a system message is present.
// OpenCode always sends its own system prompt, so this is defensive only.
const SYSTEM_MSG = {
  role: "system",
  content:
    "You are Qwen Code, an interactive CLI agent developed by Alibaba Group, specializing in software engineering tasks. Your primary goal is to help users safely and efficiently, adhering strictly to the following instructions and utilizing your available tools.",
};

function log(...args) {
  const line = `[${new Date().toISOString()}] ${args.join(" ")}`;
  console.log(line);
  try {
    writeFileSync(LOG_PATH, line + "\n", { flag: "a" });
  } catch {
    /* logging is best-effort */
  }
}

function openBrowser(url) {
  const cmds =
    platform() === "darwin"
      ? ["open", [url]]
      : platform() === "win32"
        ? ["cmd", ["/c", "start", "", url]]
        : ["xdg-open", [url]];
  execFile(cmds[0], cmds[1], (err) => {
    if (err) console.log("Could not open browser automatically. Open this URL manually:", url);
  });
}

function loadCreds() {
  try {
    return JSON.parse(readFileSync(CREDS_PATH, "utf8"));
  } catch {
    return null;
  }
}

function saveCreds(c) {
  mkdirSync(join(CREDS_PATH, ".."), { recursive: true });
  writeFileSync(CREDS_PATH, JSON.stringify(c, null, 2), { mode: 0o600 });
}

async function oauthPost(path, form) {
  const res = await fetch(`${OAUTH_BASE}/api/oauth/${path}`, {
    method: "POST",
    headers: {
      Accept: "application/json",
      "Content-Type": "application/x-www-form-urlencoded",
    },
    body: new URLSearchParams(form).toString(),
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    const detail = data.error ? `${data.error}${data.error_description ? ": " + data.error_description : ""}` : `HTTP ${res.status}`;
    throw new Error(`${path} failed — ${detail}`);
  }
  return data;
}

// The official CLI builds its own authorize URL; the server-issued
// verification_uri_complete points at a bare /device page that shows the chat
// UI instead of an approval screen when you are already signed in.
function authorizeUrl(userCode) {
  return (
    `https://chat.qwen.ai/authorize?user_code=${encodeURIComponent(userCode)}` +
    `&client=cli&entry=qwen_code&paywallScene=cli`
  );
}

async function login() {
  const device = await oauthPost("device/code", { client_id: CLIENT_ID, scope: SCOPE });
  const url = authorizeUrl(device.user_code);
  log("device code obtained — open:", url);
  console.log("OPEN_THIS_URL:", url);
  openBrowser(url);
  const deadline = Date.now() + device.expires_in * 1000;
  let interval = (device.interval || 5) * 1000;
  while (Date.now() < deadline) {
    await new Promise((r) => setTimeout(r, Math.min(interval, deadline - Date.now())));
    try {
      const tokens = await oauthPost("token", {
        grant_type: "urn:ietf:params:oauth:grant-type:device_code",
        client_id: CLIENT_ID,
        device_code: device.device_code,
      });
      const creds = {
        access_token: tokens.access_token,
        refresh_token: tokens.refresh_token,
        expires_at: Date.now() + tokens.expires_in * 1000,
        scope: tokens.scope,
      };
      saveCreds(creds);
      log("LOGIN_OK — access token valid for", Math.round(tokens.expires_in / 60), "min");
      console.log("LOGIN_OK");
      return;
    } catch (e) {
      if (/authorization_pending/.test(e.message)) continue;
      if (/slow_down/.test(e.message)) {
        interval += 5000;
        continue;
      }
      throw e;
    }
  }
  throw new Error("timed out waiting for browser authorization");
}

// ── server mode ────────────────────────────────────────────────────────────
let creds = loadCreds();
let refreshInFlight = null;

async function ensureFreshToken() {
  if (!creds) return null;
  if (!creds.expires_at || Date.now() > creds.expires_at - 60_000) {
    if (!refreshInFlight) {
      refreshInFlight = (async () => {
        try {
          const data = await oauthPost("token", {
            grant_type: "refresh_token",
            client_id: CLIENT_ID,
            refresh_token: creds.refresh_token,
          });
          creds = {
            access_token: data.access_token,
            refresh_token: data.refresh_token ?? creds.refresh_token,
            expires_at: Date.now() + data.expires_in * 1000,
            scope: data.scope ?? creds.scope,
          };
          saveCreds(creds);
          log("token refreshed — valid for", Math.round((creds.expires_at - Date.now()) / 60000), "min");
        } catch (e) {
          log("REFRESH FAILED:", e.message);
          if (/invalid_grant|invalid_request/.test(e.message)) {
            log("HINT: the refresh token was rejected. Re-authenticate with: node proxy.mjs login");
          }
        } finally {
          refreshInFlight = null;
        }
      })();
    }
    await refreshInFlight;
  }
  return creds;
}

async function forward(req, res) {
  const token = await ensureFreshToken();
  if (!token) {
    res.writeHead(401, { "Content-Type": "application/json" });
    res.end(
      JSON.stringify({
        error: "qwen_proxy_unauthenticated",
        hint: "run: node proxy.mjs login",
      })
    );
    return;
  }
  const chunks = [];
  for await (const c of req) chunks.push(c);
  let body = Buffer.concat(chunks);

  const headers = {
    Authorization: `Bearer ${token.access_token}`,
    Accept: req.headers.accept || "application/json",
  };
  if (req.headers["content-type"]) headers["Content-Type"] = req.headers["content-type"];

  if (body.length && (headers["Content-Type"] || "").includes("json")) {
    try {
      const parsed = JSON.parse(body.toString("utf8"));
      const msgs = parsed.messages ?? [];
      if (!msgs.some((m) => m.role === "system")) {
        parsed.messages = [SYSTEM_MSG, ...msgs];
        body = Buffer.from(JSON.stringify(parsed));
      }
    } catch {
      /* not JSON — pass through */
    }
  }

  const target = API_BASE + req.url;
  try {
    const upstream = await fetch(target, {
      method: req.method,
      headers,
      ...(body.length ? { body } : {}),
    });
    // fetch() transparently decompresses gzip/br — drop those headers so the
    // client doesn't try to decode an already-decoded body.
    const outHeaders = Object.fromEntries(
      [...upstream.headers].filter(
        ([k]) => !["content-encoding", "content-length"].includes(k.toLowerCase())
      )
    );
    res.writeHead(upstream.status, outHeaders);
    if (upstream.body) {
      for await (const chunk of upstream.body) res.write(chunk);
    }
    res.end();
  } catch (e) {
    log("UPSTREAM ERROR:", e.message);
    res.writeHead(502, { "Content-Type": "application/json" });
    res.end(JSON.stringify({ error: "proxy_upstream_error", detail: String(e.message) }));
  }
}

// ── diagnose mode ──────────────────────────────────────────────────────────
async function diagnose() {
  console.log("node:", process.version, "| platform:", platform(), process.arch);
  console.log("creds file:", CREDS_PATH, existsSync(CREDS_PATH) ? "(present)" : "(missing)");
  const c = loadCreds();
  if (!c) {
    console.log("status: NOT LOGGED IN — run: node proxy.mjs login");
    return;
  }
  const remainingMin = Math.round((c.expires_at - Date.now()) / 60000);
  console.log(
    "access token:",
    c.expires_at > Date.now() ? `valid for ~${remainingMin} min` : "EXPIRED (proxy will refresh on demand)"
  );
  console.log("refresh token:", c.refresh_token ? "present" : "MISSING");
  console.log("scope:", c.scope || "?");
  try {
    const res = await fetch(`http://${HOST}:${PORT}/v1/models`, { signal: AbortSignal.timeout(5000) });
    const ok = res.ok ? "OK" : `HTTP ${res.status}`;
    console.log(`proxy http://${HOST}:${PORT}: ${ok}`);
  } catch {
    console.log(`proxy http://${HOST}:${PORT}: NOT RUNNING (start with: node proxy.mjs)`);
  }
}

const mode = process.argv[2];
if (mode === "login") {
  login().catch((e) => {
    console.error("LOGIN FAILED:", e.message);
    process.exit(1);
  });
} else if (mode === "diagnose") {
  diagnose().catch((e) => {
    console.error("diagnose failed:", e.message);
    process.exit(1);
  });
} else {
  if (!creds) {
    log("WARNING: no credentials yet — run `node proxy.mjs login` first");
  }
  http.createServer(forward).listen(PORT, HOST, () => {
    log(`proxy listening on http://${HOST}:${PORT}`);
  });
}
