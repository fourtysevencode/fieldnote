# Fieldnote development

Fieldnote is a keyboard-first macOS Markdown notebook built with SwiftUI and AppKit. Notes are displayed as `#` channels and can be grouped into servers. The app targets macOS 14 or later.

## Working directory

- Use `~/Documents/Projects/Fieldnote` for local development on the owner's Mac. The upstream repository is [fourtysevencode/fieldnote](https://github.com/fourtysevencode/fieldnote).
- `Sources/` contains the app, library, and MCP code. `Resources/` contains the bundle metadata and icon. `Tests/` contains the smoke tests. The Markdown parser is vendored in `Vendor/cmark-gfm/`.

## Build and verify

```sh
./build.sh
python3 Tests/smoke.py
python3 Tests/online_smoke.py
```

Use the Xcode command-line tools and Python 3. The default build uses the host architecture. Set `FIELDNOTE_ARCH=universal` for a release with Apple silicon and Intel support. Keep generated builds in the ignored `build/` directory. Review the diff before release builds, verify the bundle signature and both architectures, and keep only the latest installed `/Applications/Fieldnote.app` on the owner's Mac after a verified upgrade.

GitHub releases used by the updater need both `Fieldnote-macOS-<version>.zip` and its detached `.zip.sig` signature. Package the app with `ditto -c -k --keepParent`, then run `swift Tools/sign-release.swift <path-to-archive.zip>`. Back up the private key at `.git/fieldnote-release-signing.key` securely before replacing the local clone. Published builds trust the public key in `Resources/UpdateSigningKey.txt`.

## App behavior to preserve

- Keep Quick Search available with ⌘K, including arrow-key navigation and Return to open a result. Test keyboard focus and dismissal when changing dialogs. Preserve the current fonts, left-side live Markdown preview, and borderless True Black styling. Apply the saved theme before the first window appears.
- Keep regular builds on the same `~/Documents/Fieldnote` library and settings. Preserve legacy migration and the saved Local MCP preference across upgrades. Run tests with disposable data. The local smoke test uses a test bundle identifier and temporary libraries.
- Keep Local MCP on the private local transport and retain the manual and client registration flows. Online MCP starts explicitly and defaults to read-only sharing of selected channels outside Trash. Require confirmation for each Full Access session and revoke the token when any session stops. Use synthetic notes when testing remote connections or capturing screenshots. Keep library contents and credentials out of commits and release assets.

## Cloud sync and hosted MCP

- Keep the Mac library complete and usable offline. Cloud sync is opt-in. Preserve pending local changes during snapshot recovery and require an explicit local deletion before removing a cloud record.
- `cloud/` contains the Cloudflare Worker, D1 migrations, OAuth server, and hosted MCP. Run `npm ci && npm run typecheck && npm test` there. Hosted MCP starts with selected-channel read access. Verify revocation, token audience separation, and revision checks for explicitly approved edits.
- `web/` is the Vercel project root. Run `npm ci && npm test && npm run build` there. Set the server-side `FIELDNOTE_WORKER_ORIGIN` to the deployed Worker before testing account routes. Use stable production origins for the Google OAuth callbacks. See [Fieldnote Cloud deployment](docs/cloud.md) for provisioning and verification.
- A temporary anonymous Vercel deployment can verify frontend delivery. An authenticated Vercel project and deployed Worker are required to verify the production account and ChatGPT flows.

## Remaining production setup and verification

Use the [cloud deployment guide](docs/cloud.md) to confirm which steps are already complete.

- [x] Verify the production frontend at [fieldnote.ronakbuilds.tech](https://fieldnote.ronakbuilds.tech/account). The account page loads. The account API returns HTTP 503 until its Worker origin is configured.
- [x] Build the universal Mac app and web frontend, run the native MCP smoke suites and Worker/web tests, and check that Wrangler can bundle the Worker. Local fixtures cover Unicode edits, offline merges, conflict copies, and grant revocation.
- [ ] Deploy the Worker with production D1 and OAuth KV bindings, apply the remote D1 migrations, and set `WORKER_ORIGIN` and `FRONTEND_ORIGIN` to the stable HTTPS origins. In Vercel, set the Production variable `FIELDNOTE_WORKER_ORIGIN` to the Worker origin and redeploy.
- [ ] Configure one Google OAuth Web application client for both sign-in flows. Register `/api/account/callback` on the Vercel origin and `/oauth/google/callback` on the Worker origin. Set `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` as Worker secrets. Add pilot testers or complete Google's production consent setup for public access.
- [ ] Provision the public Mac OAuth client with the one-time Worker bootstrap. Verify the published Mac build has the Worker URL and public client ID. If needed, enter them under **Settings → Account and Sync…** and bundle them in the next signed release.
- [ ] Sign in to `/account` and the Mac app with the same Google account. Use disposable notes to verify sync between two Macs, offline edits and conflict recovery, and hosted ChatGPT reads, approved Markdown edits, and revocation with the Mac closed.
