# Fieldnote Cloud

Fieldnote keeps the full working library in `~/Documents/Fieldnote`. Signing in and enabling Cloud Sync uploads the local library, including Trash, and downloads the account’s existing library. The sync API sends revised fields and Markdown patches after the initial transfer. The Mac can keep editing offline while sync waits for a connection. Appearance, window state, and the Local MCP preference are stored on the Mac.

Synced notes are stored by account in Cloudflare D1. The Mac keeps its working copy in `~/Documents/Fieldnote`. Cloudflare KV stores OAuth state and credentials for the hosted authorization service.

A hosted MCP connection can remain active with the Mac closed. The approval screen defaults to read and write for all synced channels outside Trash. Users can choose read-only access, select specific channels, or shorten the write window. Library management is a separate opt-in that requires active write access to all channels. The web account dashboard can update or revoke each connection. Local MCP and temporary online sharing remain available from the Mac.

Hosted MCP checks current permissions on each request. If ChatGPT still shows the old read-only tool list, check that its server URL matches the hosted MCP URL in the Fieldnote dashboard. Open Fieldnote in ChatGPT’s plugin settings, select **Refresh tools**, and start a new chat. Once ChatGPT discovers the edit tool, later Fieldnote permission changes take effect without another refresh. [ChatGPT Plugins](https://chatgpt.com/plugins) · [OpenAI’s refresh instructions](https://developers.openai.com/plugins/deploy/connect-chatgpt#refresh-metadata)

For the pilot, keep the Google client in testing mode with a small cohort and monitor Worker, D1 and OAuth KV usage. Cloud sync supports Markdown bodies up to 768 KiB per channel. The account’s active change log retains up to 256 events. Permanent deletion removes the note’s earlier bodies from the active sync history. Cloudflare database recovery can retain earlier data for its Time Travel window.

## Deploy the pilot

The Vercel production origin is `https://fieldnote.ronakbuilds.tech`. Use it as the Worker’s `FRONTEND_ORIGIN` and register `https://fieldnote.ronakbuilds.tech/api/account/callback` as the frontend Google OAuth redirect URI. Use a stable Cloudflare Workers origin for the API and reserve its exact HTTPS URL before registering the Worker callback. Keep the Google credentials and bootstrap token in managed secrets.

The production Worker is `https://fieldnote-cloud.rxx4u.workers.dev`. Its deployment bindings are in `cloud/wrangler.production.jsonc`. For production Wrangler commands below, pass `--config wrangler.production.jsonc` from `cloud/`. The default config remains available for local development.

Use `https://fieldnote.ronakbuilds.tech/mcp` for new hosted MCP connections. Vercel forwards that path to the Worker, where the OAuth challenge points clients to protected resource metadata. The issuer and Google callbacks keep their existing addresses. Existing connections to the Worker URL continue to work. Clients switching to the branded URL authorize it separately because it has its own token audience.

The public macOS OAuth client ID for this Worker is `XPXKQkJoxeCwLzC8`. Use it with the Worker origin in **Settings → Account and Sync…** or pass it to the release build as `FIELDNOTE_OAUTH_CLIENT_ID`.

To offer direct Google Calendar connections, enable the Google Calendar API in the same Google Cloud project as the Worker’s OAuth client, and configure the OAuth consent screen for `calendar.calendarlist.readonly` and `calendar.events`. Add a separate Worker secret `GOOGLE_CALENDAR_KEY`, a random 32-byte key encoded as 64 hexadecimal characters. Preserve the key across deployments so the Worker can decrypt existing grants. The extension uses the existing Worker callback. Calendar grants are optional, tied to the signed-in Fieldnote account, and stored encrypted in D1. Disconnecting deletes the stored grant. Users can also revoke Google’s consent through their Google account.

1. Use the existing **fieldnote** Vercel project. If setting up another project, import the repository with the **Root Directory** set to `web`. The Vite build, account functions, and branded MCP rewrite are configured in [web/vercel.json](../web/vercel.json). Deploy the Worker first, then set the Production environment variable `FIELDNOTE_WORKER_ORIGIN` to its HTTPS origin and redeploy the frontend.
2. Install the Worker dependencies, then create the production D1 database and KV namespace.

   ```sh
   cd cloud
   npm ci
   npx wrangler d1 create fieldnote
   npx wrangler kv namespace create OAUTH_KV
   ```

   Set the returned binding IDs in [cloud/wrangler.jsonc](../cloud/wrangler.jsonc). Replace `WORKER_ORIGIN` and `FRONTEND_ORIGIN` with their canonical production HTTPS origins. Apply the migrations and deploy from `cloud/`.

   ```sh
   npx wrangler d1 migrations apply fieldnote --remote
   npx wrangler deploy
   ```

3. Create a Google OAuth **Web application** client for the pilot. Register these authorized redirect URIs, replacing the origins with the deployed values.

   - `https://<frontend>/api/account/callback`
   - `https://<worker>/oauth/google/callback`

   Set `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` with `npx wrangler secret put <NAME>`. Add pilot testers to the Google consent screen if the client is in testing mode.
4. Generate a one-time bootstrap token and set the Worker secret `NATIVE_BOOTSTRAP_TOKEN` using `wrangler secret put`. Set the matching `FIELDNOTE_BOOTSTRAP_TOKEN` and the Worker’s `FIELDNOTE_WORKER_ORIGIN` in your shell for this request.

   ```sh
   curl -fsS -X POST \
     -H "Authorization: Bearer ${FIELDNOTE_BOOTSTRAP_TOKEN:?}" \
     "${FIELDNOTE_WORKER_ORIGIN:?}/internal/native-client"
   npx wrangler secret delete NATIVE_BOOTSTRAP_TOKEN
   ```

   Save the returned public `clientId`. Enter the Worker origin and client ID under **Fieldnote → Settings → Account and Sync…**, or set `FIELDNOTE_CLOUD_URL` and `FIELDNOTE_OAUTH_CLIENT_ID` when running `./build.sh` to bundle them with a signed build.
5. Sign in from a cloud-enabled Mac build and sync a disposable channel. At the Vercel `/account` page, sign in with the same Google account and copy the MCP URL. Add it as an OAuth app in ChatGPT’s Developer Mode on an eligible account, approve the disposable channel, and test a read after quitting the Mac app. Then disconnect it from the dashboard and verify access ends.

## Local checks

Run `npm ci && npm test && npm run typecheck` in `cloud/`, then `npm ci && npm test && npm run build` in `web/`. For local development, use `npx wrangler d1 migrations apply fieldnote --local` before starting the Worker. From `web/`, start Vite with `FIELDNOTE_WORKER_ORIGIN=http://127.0.0.1:8787 npm run dev -- --host localhost --port 3000`. Real Google OAuth callbacks should be tested on the deployed HTTPS origins.

On macOS, run `./build.sh`, `python3 Tests/smoke.py`, and `python3 Tests/online_smoke.py`. Use disposable libraries for sync testing. Test a second Mac, edits made offline, retries after interruption, Trash, and revoking a hosted grant.
