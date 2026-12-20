/**
 * Private feedback relay for Copycat (Cloudflare Workers).
 *
 * Keeps the main `Virtualriotc/copycat` repo 100% PUBLIC while routing all in-app user feedback
 * to a SEPARATE **private** GitHub repository (e.g. `Virtualriotc/copycat-feedback`) so user
 * feedback is NEVER exposed publicly — and zero tokens or private repo names ship in the app.
 *
 * Required Cloudflare Worker Secrets (`wrangler secret put ...`):
 *   - GITHUB_TOKEN : Fine-grained PAT with `Issues: Read and write` on your PRIVATE feedback repo ONLY
 *   - GITHUB_REPO  : Your PRIVATE feedback inbox repo (e.g. "Virtualriotc/copycat-feedback")
 */

const ALLOWED_CATEGORIES = new Set(["bug", "idea", "uxPolish"]);
const MAX_BODY_CHARS = 4000;
const MAX_TITLE_CHARS = 140;

export default {
  async fetch(request, env) {
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204 });
    }
    if (request.method !== "POST") {
      return json({ error: "Method not allowed" }, 405);
    }
    if (!env.GITHUB_TOKEN || !env.GITHUB_REPO) {
      return json({ error: "Feedback relay is not configured" }, 503);
    }

    let payload;
    try {
      payload = await request.json();
    } catch {
      return json({ error: "Invalid JSON body" }, 400);
    }

    const category = typeof payload.category === "string" && ALLOWED_CATEGORIES.has(payload.category)
      ? payload.category
      : "bug";
    const title = typeof payload.title === "string" ? payload.title.trim().slice(0, MAX_TITLE_CHARS) : "";
    const body = typeof payload.body === "string" ? payload.body.trim().slice(0, MAX_BODY_CHARS) : "";

    if (!title || !body) {
      return json({ error: "Title and feedback message are required" }, 400);
    }

    const ghResp = await fetch(`https://api.github.com/repos/${env.GITHUB_REPO}/issues`, {
      method: "POST",
      headers: {
        "Authorization": `Bearer ${env.GITHUB_TOKEN}`,
        "Accept": "application/vnd.github+json",
        "User-Agent": "Copycat-Feedback-Relay/1.0",
        "Content-Type": "application/json"
      },
      body: JSON.stringify({
        title,
        body: `${body}\n\n<!-- submitted-via: copycat-private-feedback-relay; category: ${category} -->`
      })
    });

    if (!ghResp.ok) {
      return json({ error: `Upstream returned HTTP ${ghResp.status}` }, 502);
    }

    const created = await ghResp.json();
    // Never return the private repo URL to public clients — only a confirmation receipt number.
    return json({ ok: true, number: created.number }, 201);
  }
};

function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "Content-Type": "application/json" }
  });
}
