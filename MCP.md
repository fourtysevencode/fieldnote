# Connect Fieldnote to an MCP client

Use the **MCP** menu in Fieldnote’s menu bar to open setup, toggle Local MCP, or stop an online session.

## Hosted ChatGPT access

Open **MCP → Hosted MCP (OAuth)…** on the Mac. Sign in and enable Cloud Sync, then use **Copy MCP URL**. In ChatGPT or another client that supports remote Streamable HTTP with OAuth, add Fieldnote as a custom MCP server and approve the connection.

The approval form defaults to read and write for all synced channels outside Trash, including future channels. Choose read-only access, an earlier write expiry, or specific channels if you want to limit the grant. Read and write access edits the Markdown of existing channels. To create servers and channels, move or rename channels, change tags and pins, or use Trash, explicitly enable **Allow this app to create and manage servers and channels** with **All channels** and **Read and write**. This permission expires with write access. In the [web account dashboard](https://fieldnote.ronakbuilds.tech/account), choose **Change access** beside a connected app to change its permissions, or **Disconnect** to revoke them. The Mac app can be closed while a client uses hosted MCP.

For library management, use `fieldnote_list_servers` to get server IDs, icons, and revisions. Create a channel at the library root or pass `server_id` to create it in a server. Use an empty `server_id` to move an existing channel back to the root. Read the latest channel revision before editing, moving, trashing, or restoring it. List channels with `include_trashed: true` to find items in Trash. Hosted MCP supports recoverable Trash operations.

Hosted MCP checks current permissions on each request. If ChatGPT still shows the old read-only tool list, check that its server URL matches the hosted MCP URL in the Fieldnote dashboard. Open Fieldnote in ChatGPT’s plugin settings, select **Refresh tools**, and start a new chat. Once ChatGPT discovers the edit tool, later Fieldnote permission changes take effect without another refresh. [ChatGPT Plugins](https://chatgpt.com/plugins) · [OpenAI’s refresh instructions](https://developers.openai.com/plugins/deploy/connect-chatgpt#refresh-metadata)

## Journal permissions

New entries created in Fieldnote stay on this Mac until you choose to sync them. Give an entry MCP access separately, even for Local MCP or an app with access to all channels. The connection's existing channel selection and read/write permissions still apply. Hosted clients only see changes after sync completes. Previously shared daily channels retain their access when migrated.

Use `journal_date` in `YYYY-MM-DD` format with `fieldnote_list_channels` or `fieldnote_search_channels` to filter by day. Read and edit an approved entry with the usual channel tools and revision checks.

To allow clients to create entries, open Journal first, then enable journal creation in **Settings → Integrations**. Pass the Journal `server_id`, `title`, `journal_date`, and optional `markdown` to `fieldnote_create_channel`. Hosted clients also need library management permission. An entry created through MCP is MCP-enabled. Entries created through Local or Online MCP stay local until synced. Entries created through Hosted MCP start in the cloud. Turning off creation leaves existing entries' permissions unchanged.

## Online MCP

1. Open **Fieldnote → Settings → Online MCP** and choose an access level.
   - **Read Only** is the default. Select the channels the client can list, search, and read.
   - **Full Access** covers ordinary channels including Trash and newly created channels, plus MCP-enabled journal entries. The client can read, search, create, edit, move, tag, pin, trash, and restore channels. It can list, create, rename, and change icons for Fieldnote servers. Removing a channel through MCP moves it to Trash.
2. Choose **Temporary Cloudflare Link** or **Your HTTPS Proxy**. The temporary link requires [cloudflared](https://developers.cloudflare.com/tunnel/downloads/). The proxy option uses an HTTPS endpoint you control.
3. Click **Start Online MCP**. For Full Access, confirm with **Start Full Access**.
4. In your client, add a remote server using **Streamable HTTP**. Copy the HTTPS URL and token into the client, or use **Copy JSON** if your client accepts an `mcpServers` JSON configuration. For clients that ask for a header, set `Authorization` to `Bearer YOUR_TOKEN`. The client must support supplying a custom bearer credential and receiving JSON responses. [MCP transport specification](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports)
5. Keep Fieldnote open while using the connection. **Stop Sharing**, closing the Fieldnote window, or quitting the app revokes the token. Starting a new session generates a fresh token. To switch access levels, stop the current session first.

Anyone holding a Full Access token can read and change the library while the session runs. Keep the token private and connect only clients you trust. Stopping the session ends future access. Changes already made remain saved.

### Use your own HTTPS proxy

Enter your public HTTPS endpoint in Fieldnote. Forward that endpoint to `http://127.0.0.1:41789/mcp` on the Mac running Fieldnote, or use the local port you selected. Preserve the `Authorization` header and forward uncompressed JSON with a `Content-Length`. Keep the upstream listener on loopback. Online requests are limited to 128 KiB of JSON per request, so use smaller edits for large notes.

### Try a write

Ask the connected client to create a channel called `# MCP test` with one line of Markdown, then ask it to edit that line. For an existing channel, the client calls `fieldnote_read_channel` and uses the returned `revision` as `expected_revision` when editing, trashing, or restoring. If the revision changed, read the item again before retrying. Server updates use the revision from `fieldnote_list_servers`.

## Local MCP

On the same Mac, turn on **Local MCP** in Fieldnote Settings. Use **Add to an Agent** for a supported client or **Manual Setup** for a local stdio configuration. Keep Fieldnote open while working. The executable path should point to the installed app if you want client registration to survive updates.

Use `fieldnote_delete_server` with the server ID and the revision returned by `fieldnote_list_servers`. Hosted MCP requires the library management grant. For any MCP connection, move the server’s channels out before deleting it, including channels in Trash.
