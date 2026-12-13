# Fieldnote

A native, keyboard-first Markdown notebook for macOS. Organize documents into `#` channels, group related channels into servers, and jump between them with Quick Search.

![Fieldnote in True Black with a Mint accent. Live mode shows rendered Markdown on the left and the source editor on the right.](docs/fieldnote.png)

## Install

Download [Fieldnote for macOS](https://github.com/fourtysevencode/fieldnote/releases/latest), unzip it, and drag **Fieldnote.app** into Applications. It supports macOS 14 or later on Apple silicon and Intel. The release uses an ad hoc signature. You can also build from source.

Fieldnote checks GitHub in the background shortly after startup and every six hours while it’s open. It asks before downloading and installing a signed update. In Settings, turn off **Automatically check for updates** to opt out, or use **Check for Updates…** to check manually.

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

Spaces in channel names become hyphens. In **Live** mode, double-click a rendered block or focus it and press Return to edit its Markdown from the preview pane. The source and preview update as you type. Use `- [ ]` or `- [x]` for clickable checkboxes in lists, table cells, and inline text.

Choose **File → Attach Media…** to add a raster image, audio file, or video file to the selected channel. Images appear in the Markdown preview. Audio and video links open in the Mac’s default app. Fieldnote copies attachments into **Documents/Fieldnote/Attachments** on that Mac. Cloud Sync and Markdown export carry the links while the files stay in that folder.

Every regular Fieldnote build opens the same **Documents/Fieldnote** library, including your channels, server icons, and app settings. **File → Show Library in Finder** takes you there. On upgrade, Fieldnote copies your earlier library from Application Support and keeps the original copy. Export a channel as a standard `.md` file to use it in another app.

## Organize and write

- Use **File → Reminders…** to create and manage countdowns and scheduled alerts. The bell in the editor toolbar or **⇧⌘B** opens **Insert Reminder…**. Create a reminder, pick an upcoming event under **From Calendar**, or reuse one under **Saved**. Open the resulting link in the preview to see the countdown, mark it complete, or reopen it.
- Use **⌥⌘J** for today’s journal. Navigate back and forward with **⌘[** and **⌘]**.
- Use **Copy Channel Link** or **Copy Server Link**, then paste the Markdown link into another Fieldnote note. Open the link from the preview. Choose **Channel Color** from a channel’s context menu to color its icon on this Mac.
- In **Format**, insert a Markdown table with **⇧⌘7** or the current date and time with **⇧⌘;**. In Live View, double-click a rendered block or focus it and press Return to edit it.
- In **Settings → Account and Sync**, use **Sign In…** to save your Fieldnote session in Keychain, even for Calendar only. Fieldnote opens local notes first and restores the session silently. If macOS can’t read an older Keychain item, sign in once to save a new session.

## Journal

Open the book in the server rail. Select a day, then press Return to write. Use ⌘N for another entry on that day. Click the month to browse the year. Brighter dots mean more entries. Use **All entries → New Project** to group writing by project. Project names, icons and colors stay on this Mac.

Focus the calendar with ⌘2. Arrows move by day or week, ⌥← and ⌥→ change months, and ⌥↑ and ⌥↓ move between entries.

New entries stay in the local Documents/Fieldnote library. Click **Local** beside the project to include the entry in Cloud Sync or grant [MCP access](MCP.md#journal-permissions) separately. Previously dated channels in the original journal retain regular channel access. Local storage does not prevent macOS Documents sync or backups.

**Settings → Integrations** uses your own provider credentials stored in Keychain. For Spotify register `http://127.0.0.1:49821/callback` as the loopback redirect and enter your app client ID. For Strava use a personal app with callback domain `127.0.0.1` and enter the client ID and secret. Hevy requires a Pro API key. Use **⌥⌘I** to choose music or workouts, or paste a supported link without connecting. Spotify history depends on the plays available from Spotify. Disconnecting removes saved credentials and keeps inserted Markdown.

## Calendars and event links

To connect Google Calendar directly, open **Settings → Account and Sync…**. Sign in to Fieldnote, then select **Connect Google Calendar…** and approve the requested Google Calendar permissions. You can choose Google Calendar in **From Calendar** or select a writable Google calendar when uploading a reminder. Enabling Cloud Sync for notes is optional.

You can also use calendars already set up in [Apple Calendar on your Mac](https://support.apple.com/guide/calendar/add-or-delete-calendar-accounts-icl4308d6701/mac), including iCloud, Outlook or Microsoft Exchange, and CalDAV. Teams meetings appear through their Outlook or Exchange calendar. Every new reminder starts with **On This Mac Only**.

- Select a writable calendar during creation or choose **Upload to Calendar** in the details of an upcoming local reminder. macOS syncs the resulting event to the provider. **From Calendar** links a reminder to the original event and sets the Mac alert for its start time. Fieldnote follows title and start time changes while it is running or when you reopen it.
- Reminder alerts and completion are stored on this Mac. Markdown notes retain their reminder links when synced or exported. Marking a reminder complete or removing it leaves the calendar event in place.
- Use **File → Link Calendar Event…** to search a one-month window from the date you select. Insert the link into the selected note. Fieldnote stores the event’s title and original date in Markdown, so the reference remains readable when a calendar is unavailable. Open the link in the preview to see current details on a Mac with that calendar connected.
- Fieldnote opens provider links when you choose them in an event’s details. Calendar access and notification access can be managed in macOS System Settings.

## Connect an agent over local MCP

The **MCP** menu in Fieldnote’s menu bar provides quick access to Local MCP, client registration, manual setup, and online sharing.

1. Keep Fieldnote open. In **Settings**, turn on **Local MCP**.
2. Choose **Add to an Agent** and select **Claude Desktop**, **Claude Code**, **Codex**, or **Gemini CLI**. Restart the client after registering. Claude Code and Codex registration use their installed command-line tools.
3. Ask your agent to list Fieldnote channels or to read and edit a specific channel.

The connection uses a local stdio bridge and a private Unix socket. With the toggle on, connected clients under your macOS account can search, read, create, edit, move, pin, and tag channels. They can organize servers and move channels to Trash or restore them. The server provides access to the Fieldnote library. You can turn it off in Settings at any time.

If you move Fieldnote.app after registration, the client will still have the old executable path. Move the app to its intended location before registering. To register it again, remove the old Fieldnote entry from your client and use **Add to an Agent**.

For a different chatbot, open **Fieldnote → Settings → Manual Setup**. Choose **Command** to copy the server name, executable path, and argument separately, or copy the **JSON** or **TOML** snippet. Add the entry to a chatbot on this Mac that supports local stdio MCP, then keep Fieldnote open with Local MCP on.

The registration formats follow the client documentation. [Claude Code](https://code.claude.com/docs/en/mcp) · [Claude Desktop](https://modelcontextprotocol.io/docs/develop/connect-local-servers) · [Codex](https://developers.openai.com/codex/mcp) · [Gemini CLI](https://geminicli.com/docs/tools/mcp-server/)

## Cloud Sync

Cloud-enabled builds can sign in under **Settings → Account and Sync…** to sync a library while keeping the full copy on the Mac. Hosted ChatGPT access uses the account’s synced copy. See the [Fieldnote Cloud guide](docs/cloud.md) for deployment and setup.

## Online MCP

In **Settings → Online MCP**, start a **Read Only** session for selected channels or confirm **Full Access** to let a remote client read and manage channels and servers across your entire Fieldnote library. Both modes support a temporary Cloudflare link or your own HTTPS proxy. **Stop Sharing** revokes the session token. See the [MCP setup guide](MCP.md) for client configuration and examples.

## Build from source

Install the Xcode command-line tools. Then run:

```sh
./build.sh
open build/Fieldnote.app
```

Set `FIELDNOTE_ARCH=universal` for both Apple silicon and Intel slices. Set `FIELDNOTE_SDK` to override the selected SDK. If you have a macOS code-signing certificate, set `FIELDNOTE_CODESIGN_IDENTITY` to use it. Run `python3 Tests/smoke.py` to check upgrades, library migration, and local MCP. Run `python3 Tests/online_smoke.py` after building to check Online MCP with disposable notes. Pass `--quick` to test a temporary Cloudflare link.

Fieldnote uses SwiftUI and AppKit for the interface, WebKit for Markdown preview, and [cmark-gfm](https://github.com/github/cmark-gfm) for Markdown parsing. The vendored parser’s version and license are in `Vendor/cmark-gfm`. The interface was built with the [macOS design skill](https://github.com/ceorkm/macos-design-skill).

Fieldnote was vibe-coded with GPT‑6.2 Sol as my first end-to-end vibe coding experiment.
