/**
 * Hardened Private Feedback Relay for Copycat (Cloudflare Workers — Free Tier).
 *
 * Keeps the main `Virtualriotc/copycat` repo 100% PUBLIC while routing all in-app
 * feedback (`⌘⇧B`) privately to a SEPARATE private GitHub inbox repo so:
 *   - User feedback is NEVER exposed publicly.
 *   - Users need ZERO GitHub account or token.
 *   - ZERO secrets or private repo names ship in the app binary.
 *   - Upstream GitHub token is a Fine-Grained PAT scoped ONLY to the private feedback
 *     repo with `Issues: Read and write` (no code, PR, workflow, or org access).
 *
 * Required Cloudflare Worker Secrets (`npx wrangler secret put ...`):
 *   - GITHUB_TOKEN : Fine-grained PAT (`Issues: Read and write` on private feedback repo ONLY)
 *   - GITHUB_REPO  : Private feedback repo slug (e.g. "owner/copycat-feedback")
 *
 * Optional Cloudflare Rate Limiting Binding (`wrangler.toml` `[[ratelimits]]`):
 *   - FEEDBACK_LIMITER : Native Cloudflare edge rate limiter (5 req / 60s per hashed IP)
 */

const ALLOWED_CATEGORIES = new Map([
  ["bug", "bug"],
  ["idea", "idea"],
  ["uxPolish", "ux-polish"],
]);

const EXPECTED_CLIENT_HEADER = "copycat-macos";
const MAX_RAW_BYTES = 16 * 1024; // 16 KB hard cap before JSON parsing
const MAX_TITLE_CHARS = 140;
const MAX_BODY_CHARS = 4000;
const REPO_SLUG_REGEX = /^[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+$/;

// Lightweight per-isolate fallback rate limiter (5 requests / 10 minutes per hashed IP).
// Complements Cloudflare's native edge `FEEDBACK_LIMITER` binding with zero storage or PII.
const ISOLATE_WINDOW_MS = 10 * 60 * 1000;
const ISOLATE_MAX_REQUESTS = 5;
const ISOLATE_MAX_KEYS = 2048;
const isolateBuckets = new Map();

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    // Minimal public health check (exposes zero secrets, repo names, or internals).
    if (request.method === "GET" && url.pathname === "/health") {
      return json({ ok: true, service: "copycat-feedback-relay" }, 200);
    }

    // Only accept POST on `/` or `/feedback`. Never advertise permissive CORS so
    // arbitrary third-party websites cannot submit browser spam.
    if (url.pathname !== "/" && url.pathname !== "/feedback") {
      return json({ error: "Not found" }, 404);
    }
    if (request.method !== "POST") {
      return json({ error: "Method not allowed" }, 405);
    }

    // Require Copycat's custom client header + JSON Content-Type (blocks casual CSRF / bots).
    const clientHeader = (request.headers.get("X-Copycat-Client") || "").trim();
    if (clientHeader !== EXPECTED_CLIENT_HEADER) {
      return json({ error: "Unauthorized client" }, 403);
    }
    const contentType = (request.headers.get("Content-Type") || "").toLowerCase();
    if (!contentType.includes("application/json")) {
      return json({ error: "Content-Type must be application/json" }, 415);
    }

    // Validate Worker secrets before doing any work.
    const repoSlug = typeof env.GITHUB_REPO === "string" ? env.GITHUB_REPO.trim() : "";
    if (!env.GITHUB_TOKEN || !REPO_SLUG_REGEX.test(repoSlug)) {
      return json({ error: "Feedback relay is not configured" }, 503);
    }

    // Enforce rate limits using a non-reversible SHA-256 hash of client IP (never log raw IP).
    const ipHash = await hashClientIP(request.headers.get("CF-Connecting-IP") || "unknown");
    if (env.FEEDBACK_LIMITER && typeof env.FEEDBACK_LIMITER.limit === "function") {
      const outcome = await env.FEEDBACK_LIMITER.limit({ key: ipHash });
      if (!outcome.success) {
        return json({ error: "Too many feedback submissions. Please try again shortly." }, 429);
      }
    }
    if (!checkIsolateRateLimit(ipHash)) {
      return json({ error: "Too many feedback submissions. Please try again shortly." }, 429);
    }

    // Enforce hard raw byte limit BEFORE parsing JSON (prevents memory exhaustion).
    const contentLength = Number(request.headers.get("Content-Length") || "0");
    if (Number.isFinite(contentLength) && contentLength > MAX_RAW_BYTES) {
      return json({ error: "Feedback payload is too large" }, 413);
    }
    const rawBuffer = await request.arrayBuffer();
    if (rawBuffer.byteLength === 0) {
      return json({ error: "Empty request body" }, 400);
    }
    if (rawBuffer.byteLength > MAX_RAW_BYTES) {
      return json({ error: "Feedback payload is too large" }, 413);
    }

    let payload;
    try {
      const text = new TextDecoder("utf-8", { fatal: true }).decode(rawBuffer);
      payload = JSON.parse(text);
    } catch {
      return json({ error: "Invalid JSON body" }, 400);
    }
    if (!payload || typeof payload !== "object" || Array.isArray(payload)) {
      return json({ error: "Invalid feedback payload" }, 400);
    }

    const rawCategory = typeof payload.category === "string" ? payload.category : "bug";
    const categoryLabel = ALLOWED_CATEGORIES.get(rawCategory) || "bug";
    const title = sanitizeText(payload.title, MAX_TITLE_CHARS, true);
    const body = sanitizeText(payload.body, MAX_BODY_CHARS, false);

    if (!title || !body) {
      return json({ error: "Title and feedback message are required" }, 400);
    }

    const ghResp = await fetch(`https://api.github.com/repos/${repoSlug}/issues`, {
      method: "POST",
      headers: {
        "Authorization": `Bearer ${env.GITHUB_TOKEN}`,
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "Copycat-Feedback-Relay/1.1",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        title,
        body: `${body}\n\n<!-- submitted-via: copycat-private-feedback-relay; category: ${categoryLabel} -->`,
        labels: ["in-app-feedback", categoryLabel],
      }),
    });

    if (!ghResp.ok) {
      // Never echo upstream GitHub error bodies (could leak repo slug or token details).
      return json({ error: "Feedback inbox temporarily unavailable" }, 502);
    }

    const created = await ghResp.json();
    const issueNumber = typeof created?.number === "number" ? created.number : null;

    // Never return the private repo URL to public clients — only a safe receipt number.
    return json({ ok: true, number: issueNumber }, 201);
  },
};

function sanitizeText(value, maxChars, singleLine) {
  if (typeof value !== "string") return "";
  // Strip NUL and non-printable ASCII control chars (preserving \n and \t for multiline bodies).
  const cleaned = singleLine
    ? value.replace(/[\u0000-\u001F\u007F]+/g, " ")
    : value.replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "");
  return cleaned.trim().slice(0, maxChars);
}

async function hashClientIP(ip) {
  const bytes = new TextEncoder().encode(`copycat-rl-v1:${ip}`);
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest).slice(0, 12))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

function checkIsolateRateLimit(key) {
  const now = Date.now();
  const existing = isolateBuckets.get(key);
  if (!existing || now >= existing.resetAt) {
    if (isolateBuckets.size >= ISOLATE_MAX_KEYS) {
      const oldestKey = isolateBuckets.keys().next().value;
      if (oldestKey) isolateBuckets.delete(oldestKey);
    }
    isolateBuckets.set(key, { count: 1, resetAt: now + ISOLATE_WINDOW_MS });
    return true;
  }
  if (existing.count >= ISOLATE_MAX_REQUESTS) {
    return false;
  }
  existing.count += 1;
  return true;
}

function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
    },
  });
}
