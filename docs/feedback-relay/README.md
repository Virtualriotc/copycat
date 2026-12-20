# Private Feedback Relay (Cloudflare Worker)

The main **Copycat** repository stays **100% public**, while this 65-line Cloudflare Worker routes every in-app **Send Feedback (`⌘⇧B`)** submission to a **separate private GitHub repository** (e.g. `your-user/copycat-feedback`) so user feedback is never posted publicly — and zero tokens or private repo names ship in the app binary.

## 5-Minute Deploy

1. Create a **separate private** repository (e.g. `Virtualriotc/copycat-feedback`) strictly for incoming feedback issues — keeping the main `Virtualriotc/copycat` repo public.
2. Create a fine-grained GitHub Personal Access Token scoped **only** to that private feedback repo with **Issues: Read and write** (no code, PR, or admin permissions).
3. Deploy `worker.js` with Wrangler (free Cloudflare Workers tier):
   ```bash
   npx wrangler init copycat-feedback --yes
   cp docs/feedback-relay/worker.js copycat-feedback/src/index.js
   cd copycat-feedback
   npx wrangler secret put GITHUB_TOKEN
   npx wrangler secret put GITHUB_REPO
   npx wrangler deploy
   ```
4. Add a Cloudflare Rate Limiting rule (e.g. max 5 POST requests per IP per 10 minutes) in the Cloudflare dashboard.
5. Point Copycat at your Worker URL via either:
   - `COPYCAT_FEEDBACK_URL=https://copycat-feedback.<your-subdomain>.workers.dev`, or
   - Setting `CopycatFeedbackRelayURL` in `Resources/Info.plist` for distributed releases.

When no private relay is configured, Copycat clearly displays an amber **Public GitHub Issue** badge so users never accidentally submit private notes publicly.
