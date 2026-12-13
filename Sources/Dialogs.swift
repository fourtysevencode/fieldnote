import SwiftUI

struct WorkspaceDialog: View {
    @Bindable var workspace: Workspace
    let palette: Palette
    let sheet: WorkspaceSheet
    @Environment(\.dismiss) private var dismiss
    @ViewState private var text = ""
    @ViewState private var destination = ""
    @ViewState private var journalDate = Date.now
    @ViewState private var serverIcon = "folder.fill"
    @FocusState private var editing: Bool

    private var mcpPanel: MCPPanel? { sheet == .settings ? workspace.mcpPanel : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(title)
                .font(.system(size: 24, weight: .semibold, design: .serif))
                .accessibilityAddTraits(.isHeader)

            switch sheet {
            case .shortcuts: shortcuts
            case .settings:
                if mcpPanel == .integrations {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            JournalProviderSettings()
                            if let id = workspace.journalServerID, let server = workspace.library.folder(id) {
                                Divider()
                                Toggle("Allow MCP clients with write access to create journal entries",
                                       isOn: Binding(get: { server.journalMCPCreation == true },
                                                     set: { workspace.library.setJournalCreation($0, server: id) }))
                                Text("Existing entries have separate access controls in the Journal.")
                                    .font(.callout).foregroundStyle(palette.muted)
                            }
                        }.padding(4)
                    }.frame(height: 410)
                } else if mcpPanel == .online {
                    MCPOnlineSetup(workspace: workspace, palette: palette)
                } else if mcpPanel == .cloudAccount {
                    CloudAccountSettings(workspace: workspace, palette: palette)
                } else if mcpPanel == .manual, let executable = Bundle.main.executableURL {
                    MCPManualSetup(configuration: MCPConfiguration(executable: executable), palette: palette)
                } else {
                    settings
                }
            case .folder:
                input("Server name")
                HStack(spacing: 9) {
                    Image(systemName: serverIcon)
                        .foregroundStyle(palette.accent)
                        .frame(width: 34, height: 34)
                        .background(palette.tint, in: RoundedRectangle(cornerRadius: 9))
                        .accessibilityHidden(true)
                    Picker("Server icon", selection: $serverIcon) {
                        ForEach(Folder.icons, id: \.0) { icon in
                            Label(icon.1, systemImage: icon.0).tag(icon.0)
                        }
                    }
                }
            case .tags: input("Tags", hint: "Separate tags with commas. Search for them with #.")
            case .reminders:
                ReminderControls(workspace: workspace, palette: palette)
            case .insertReminder:
                ReminderControls(workspace: workspace, palette: palette, noteID: workspace.reminderNoteID)
            case .reminderDetails:
                ReminderDetails(workspace: workspace, palette: palette, id: workspace.openedReminderID)
            case .calendarEvent:
                CalendarEventPicker(workspace: workspace, palette: palette, reference: workspace.calendarReference)
            case .journal: DatePicker("Entry date", selection: $journalDate, displayedComponents: .date)
            case .move:
                Picker("Destination", selection: $destination) {
                    Text("All Channels (no server)").tag("")
                    ForEach(workspace.library.folders) { folder in Text(folder.name).tag(folder.id.uuidString) }
                }
                .pickerStyle(.radioGroup)
            }

            HStack {
                Spacer()
                if mcpPanel != nil {
                    Button("Back to Settings") { workspace.mcpPanel = nil }.keyboardShortcut(.defaultAction)
                } else if sheet == .shortcuts || sheet == .settings || sheet == .reminders || sheet == .calendarEvent
                          || sheet == .insertReminder || sheet == .reminderDetails {
                    Button("Done") { dismiss() }.keyboardShortcut(sheet == .shortcuts || sheet == .settings ? .defaultAction : nil)
                } else {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(sheet == .move ? "Move" : (sheet == .journal ? "Open Entry" : "Save")) { apply() }
                        .disabled(sheet == .folder && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: mcpPanel != nil ? 560 : (sheet == .shortcuts ? 535 : (sheet == .settings ? 454 : 384)))
        .foregroundStyle(palette.ink)
        .onAppear {
            switch sheet {
            case .folder:
                let server = workspace.folderBeingEdited.flatMap(workspace.library.folder)
                text = server?.name ?? ""
                serverIcon = server?.symbol ?? "folder.fill"
                editing = true
            case .tags:
                text = workspace.selected?.tags.joined(separator: ", ") ?? ""
                editing = true
            case .move: destination = workspace.selected?.folderID?.uuidString ?? ""
            default: break
            }
        }
        .onExitCommand {
            if mcpPanel != nil { workspace.mcpPanel = nil }
            else { dismiss() }
        }
    }

    private var title: String {
        switch sheet {
        case .shortcuts: "Keyboard Shortcuts"
        case .settings:
            switch mcpPanel {
            case .integrations: "Integrations"
            case .manual: "Manual MCP Setup"
            case .online: "Online MCP"
            case .cloudAccount: "Fieldnote Account"
            case nil: "Settings"
            }
        case .folder: workspace.folderBeingEdited == nil ? "New Server" : "Server Settings"
        case .tags: "Edit Tags"
        case .move: "Move Channel"
        case .journal: "Open Journal Entry"
        case .reminders: "Reminders"
        case .insertReminder: "Insert Reminder"
        case .reminderDetails: "Reminder Details"
        case .calendarEvent: workspace.calendarReference == nil ? "Link Calendar Event" : "Calendar Event"
        }
    }

    private func input(_ label: String, hint: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            TextField(label, text: $text).focused($editing)
            if let hint { Text(hint).font(.system(size: 11.5)).foregroundStyle(palette.muted) }
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsGroup("Appearance") {
                Picker("Color theme", selection: $workspace.theme) {
                    ForEach(Theme.allCases) { theme in
                        Label(theme.rawValue, systemImage: theme.symbol).tag(theme)
                    }
                }
                if workspace.theme == .trueBlack {
                    HStack(spacing: 9) {
                        Circle().fill(workspace.blackAccent.swatch).frame(width: 15, height: 15)
                            .accessibilityHidden(true)
                        Picker("True Black accent", selection: $workspace.blackAccent) {
                            ForEach(BlackAccent.allCases) { accent in Text(accent.rawValue).tag(accent) }
                        }
                    }
                }
                Stepper("Markdown text size: \(workspace.fontSize) pt", value: $workspace.fontSize, in: 12...22)
            }
            settingsGroup("Updates") {
                Toggle("Automatically check for updates", isOn: $workspace.automaticallyChecksForUpdates)
                Button("Check for Updates…") { workspace.checkForUpdates?() }
                    .disabled(workspace.updater.busy || workspace.checkForUpdates == nil)
                if let message = workspace.updater.message {
                    Text(message).font(.system(size: 11.5)).foregroundStyle(palette.muted)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
            settingsGroup("Connections") {
                Button("Integrations…") { workspace.mcpPanel = .integrations }
                Button("Account and Sync…") { workspace.mcpPanel = .cloudAccount }
                mcpSettings
            }
        }
    }

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        GroupBox(title) {
            VStack(alignment: .leading, spacing: 8, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var mcpSettings: some View {
        VStack(alignment: .leading, spacing: 9) {
            Toggle("Local MCP", isOn: Binding(get: { workspace.mcpEnabled }, set: workspace.setMCPEnabled))
                .font(.system(size: 13, weight: .semibold))
            Text("Connected agents can read and change Fieldnote channels while the app is open.")
                .font(.system(size: 11.5))
                .foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 9) {
                Button("Manual Setup…") { workspace.mcpPanel = .manual }
                    .disabled(Bundle.main.executableURL == nil)
                Button("Online MCP…") { workspace.mcpPanel = .online }
                if workspace.mcpState == .running {
                    Menu("Add to an Agent…") {
                        ForEach(MCPClient.allCases) { client in
                            Button(client.rawValue) { workspace.registerMCP(client) }
                        }
                    }
                    .disabled(workspace.registeringClient != nil)
                }
            }
            if workspace.mcpState == .running {
                if let client = workspace.registeringClient {
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.small)
                        Text("Adding to \(client.rawValue)…")
                    }
                    .foregroundStyle(palette.muted)
                }
            } else if workspace.mcpEnabled {
                if workspace.mcpState == .starting {
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.small)
                        Text("Starting Local MCP…")
                    }
                    .foregroundStyle(palette.muted)
                } else {
                    Button("Retry Local MCP") { workspace.startMCP() }
                }
            }
            if let message = workspace.mcpMessage {
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    private var shortcuts: some View {
        HStack(alignment: .top, spacing: 23) {
            VStack(alignment: .leading, spacing: 16) {
                shortcutGroup("Navigate", [
                    ("Back / Forward", "⌘[ / ⌘]"), ("Journal", "⌥⌘J"), ("Insert Music or Activity", "⌥⌘I"),
                    ("Quick Search", "⌘K / ⌘F"), ("Choose search result", "↑ ↓ / ↵"),
                    ("Focus servers / channels", "⌘1 / ⌘2"), ("Focus editor / title", "⌘3 / ⌘R"),
                    ("Find in channel", "⌥⌘F"), ("Toggle focus mode", "⇧⌘D")
                ])
                shortcutGroup("Markdown", [
                    ("Bold / Italic", "⌘B / ⌘I"), ("Heading", "⇧⌘H"),
                    ("Insert link", "⌘L"), ("Checklist", "⇧⌘9"), ("Bulleted list", "⇧⌘8"),
                    ("Insert table", "⇧⌘7"), ("Insert date & time", "⇧⌘;"), ("Insert reminder", "⇧⌘B")
                ])
            }
            VStack(alignment: .leading, spacing: 16) {
                shortcutGroup("Organize", [
                    ("New channel / server", "⌘N / ⇧⌘N"), ("Pin or unpin", "⌥⌘P"),
                    ("Edit tags", "⇧⌘T"), ("Move to server", "⇧⌘M"),
                    ("Trash or restore", "⌘⌫"), ("Duplicate channel", "⌘D")
                ])
                shortcutGroup("View & Files", [
                    ("Toggle preview", "⇧⌘P"), ("Split view", "⌃⌘P"), ("Live preview on left", "⌥⌘L"),
                    ("Import Markdown", "⌘O"), ("Export Markdown", "⇧⌘E"), ("Settings", "⌘,")
                ])
            }
        }
    }

    private func shortcutGroup(_ title: String, _ shortcuts: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold)).accessibilityAddTraits(.isHeader)
            ForEach(shortcuts, id: \.0) { entry in
                HStack {
                    Text(entry.0).font(.system(size: 11.5))
                    Spacer(minLength: 5)
                    KeyHint(text: entry.1, palette: palette).accessibilityHidden(false)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func apply() {
        switch sheet {
        case .folder:
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            workspace.finishFolder(name: text, icon: serverIcon)
        case .tags: workspace.setTags(text)
        case .move: workspace.move(to: UUID(uuidString: destination))
        case .journal: workspace.openJournalEntry(for: journalDate)
        default: break
        }
        dismiss()
    }
}
