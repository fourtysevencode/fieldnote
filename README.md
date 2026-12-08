# Fieldnote

A native, keyboard-first Markdown notebook for macOS. Organize documents into `#` channels, group related channels into servers, and jump between them with Quick Search.

![Fieldnote in True Black with a Mint accent. Live mode shows rendered Markdown on the left and the source editor on the right.](docs/fieldnote.png)

## Install

Download [Fieldnote for macOS](https://github.com/fourtysevencode/fieldnote/releases/latest), unzip it, and drag **Fieldnote.app** into Applications. It supports macOS 14 or later on Apple silicon and Intel. The release uses an ad hoc signature. You can also build from source.

## Use Fieldnote

| Action | Shortcut |
| --- | --- |
| Quick Search across servers | ⌘K or ⌘F |
| Choose and open a search result | ↑ / ↓, then Return |
| New channel / server | ⌘N / ⇧⌘N |
| Focus server rail / channel list / editor | ⌘1 / ⌘2 / ⌘3 |
| Live preview on the left | ⌥⌘L |
| Split with the preview on the right | ⌃⌘P |
| Toggle writing and preview | ⇧⌘P |
| Enter or leave Focus Mode | ⇧⌘D |
| Import or export Markdown | ⌘O / ⇧⌘E |
| Keyboard shortcuts | ⌘/ |

Quick Search looks through channel names, Markdown text, and tags. Start a term with `#` to match a channel name or tag. The palette button switches between several themes, including High Contrast and True Black. True Black has six preset accents.

Every regular Fieldnote build opens the same **Documents/Fieldnote** library, including your channels, server icons, and app settings. **File → Show Library in Finder** takes you there. On upgrade, Fieldnote copies your earlier library from Application Support and keeps the original copy. Export a channel as a standard `.md` file to use it in another app.

## Connect an agent over local MCP

1. Keep Fieldnote open. In **Settings**, turn on **Local MCP**.
2. Choose **Add to an Agent** and select **Claude Desktop**, **Claude Code**, **Codex**, or **Gemini CLI**. Restart the client after registering. Claude Code and Codex registration use their installed command-line tools.
3. Ask your agent to list Fieldnote channels or to read and edit a specific channel.

The connection uses a local stdio bridge and a private Unix socket. With the toggle on, connected clients under your macOS account can search, read, create, edit, move, pin, and tag channels. They can organize servers and move channels to Trash or restore them. The server provides access to the Fieldnote library. You can turn it off in Settings at any time.

If you move Fieldnote.app after registration, the client will still have the old executable path. Move the app to its intended location before registering. To register it again, remove the old Fieldnote entry from your client and use **Add to an Agent**.

For a different chatbot, open **Fieldnote → Settings → Manual Setup**. Choose **Command** to copy the server name, executable path, and argument separately, or copy the **JSON** or **TOML** snippet. Add the entry to a chatbot on this Mac that supports local stdio MCP, then keep Fieldnote open with Local MCP on.

The registration formats follow the client documentation. [Claude Code](https://code.claude.com/docs/en/mcp) · [Claude Desktop](https://modelcontextprotocol.io/docs/develop/connect-local-servers) · [Codex](https://developers.openai.com/codex/mcp) · [Gemini CLI](https://geminicli.com/docs/tools/mcp-server/)

## Online MCP

In **Settings → Online MCP**, select channels and start a session. Online access is read-only and uses a private bearer token.

- **Temporary Cloudflare Link** creates a session URL with [cloudflared](https://developers.cloudflare.com/tunnel/downloads/). Fieldnote stays open on this Mac while the link is active. Cloudflare forwards traffic for temporary sessions. A new URL may take a moment to become reachable. [Quick Tunnel limits](https://developers.cloudflare.com/tunnel/get-started/quick-tunnels/)
- **Your HTTPS Proxy** uses a URL you control. Forward the remote endpoint to `http://127.0.0.1:41789/mcp` on this Mac, or use the local port you select. Preserve the Authorization header and send a JSON request with a Content-Length.

In a client that supports **Streamable HTTP** and custom bearer credentials, use the displayed URL and token or copy the JSON connection. The client can read only selected channels and can process the text it reads. Clicking **Stop Sharing**, closing the Fieldnote window, or quitting the app revokes the token. Each new session uses a new token.

## Build from source

Install the Xcode command-line tools. Then run:

```sh
./build.sh
open build/Fieldnote.app
```

Set `FIELDNOTE_ARCH=universal` for both Apple silicon and Intel slices. Set `FIELDNOTE_SDK` to override the selected SDK. Run `python3 Tests/smoke.py` to check upgrades, library migration, and local MCP. Run `python3 Tests/online_smoke.py` after building to check Online MCP with disposable notes. Pass `--quick` to test a temporary Cloudflare link.

Fieldnote uses SwiftUI and AppKit for the interface, WebKit for Markdown preview, and [cmark-gfm](https://github.com/github/cmark-gfm) for Markdown parsing. The vendored parser’s version and license are in `Vendor/cmark-gfm`. The interface was built with the [macOS design skill](https://github.com/ceorkm/macos-design-skill).
