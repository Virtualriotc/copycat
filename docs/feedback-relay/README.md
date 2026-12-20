# Private Feedback Relay (Cloudflare Workers — Free Tier)

The main **Copycat** repository stays **100% public**, while this hardened Cloudflare Worker routes every in-app **Send Feedback (`⌘⇧B`)** submission to a **separate private GitHub repository** so:

- User feedback is **never** posted publicly.
- Users need **zero** GitHub account, login, or token.
- **Zero** tokens or private repo names ship in `Copycat.app`.
- Only a **least-privilege Fine-Grained GitHub PAT** (`Issues: Read and write` on the private feedback repo ONLY) is stored encrypted inside Cloudflare Worker Secrets.

## Security Controls Built Into `worker.js`

- **Least-privilege upstream PAT:** Scoped strictly to one private feedback inbox repo with `Issues: Read and write` only (zero code, PR, workflow, or org permissions).
- **Two-layer rate limiting:** Native Cloudflare edge `[[ratelimits]]` (5 req / 60s per SHA-256 hashed IP) + in-isolate sliding window (5 req / 10m). Raw IPs are never stored or logged.
- **Abuse & CSRF protection:** Enforces `POST` on `/` or `/feedback`, `Content-Type: application/json`, `X-Copycat-Client: copycat-macos`, strict 16 KB raw payload cap before JSON parsing, and zero permissive CORS headers.
- **Zero secret/URL leakage:** Never echoes private repo URLs or upstream GitHub error responses — returns only `{ "ok": true, "number": <issueNumber> }`.

## Safe 3-Minute Deploy (Zero Lingering Laptop Credentials)

1. Create a **separate private** GitHub repository for feedback (keeping `Virtualriotc/copycat` public):
   ```bash
   gh repo create <owner>/copycat-feedback --private --description "Private incoming feedback inbox for Copycat"
   ```
2. Create a **Fine-Grained GitHub PAT** at <https://github.com/settings/personal-access-tokens/new>:
   - **Repository access:** *Only select repositories* → `<owner>/copycat-feedback`
   - **Repository permissions:** `Issues` → **Read and write** (leave everything else *No access*)
3. Deploy from `docs/feedback-relay/` using ephemeral `npx wrangler` (no global install) and log out right after so zero Cloudflare token stays on your laptop:
   ```bash
   cd docs/feedback-relay
   npx wrangler login
   npx wrangler secret put GITHUB_TOKEN   # paste fine-grained PAT
   npx wrangler secret put GITHUB_REPO    # enter <owner>/copycat-feedback
   npx wrangler deploy
   npx wrangler logout                    # removes local Cloudflare OAuth token immediately
   ```
   *(Or paste `worker.js` directly into Cloudflare Dashboard → Workers & Pages → Create Worker and add `GITHUB_TOKEN` + `GITHUB_REPO` under Settings → Variables and Secrets with zero local CLI login.)*
4. Set `CopycatFeedbackRelayURL` in `Resources/Info.plist` (or env `COPYCAT_FEEDBACK_URL`) to your deployed `https://copycat-feedback-relay.<subdomain>.workers.dev` URL.
