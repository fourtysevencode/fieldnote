import SwiftUI

struct JournalHeading: View {
    @Bindable var workspace: Workspace
    let note: Note
    let date: Date
    let palette: Palette
    let titleFocused: FocusState<Bool>.Binding
    @ViewState private var sharing = false
    @ViewState private var confirmSync = false

    private var project: JournalProject? {
        workspace.journalProjects.first { $0.id == note.journalProject }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(date.formatted(.dateTime.weekday(.wide).month(.wide).day().year()))
                .font(.system(size: 32, weight: .semibold, design: .serif))
                .tracking(-0.7).minimumScaleFactor(0.75).lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            if !note.trashed && !workspace.focusMode {
                HStack(spacing: 12) {
                    Menu {
                        Button("Personal") { workspace.assignJournal(note, to: nil) }
                        ForEach(workspace.journalProjects.filter { !$0.archived }) { item in
                            Button { workspace.assignJournal(note, to: item.id) } label: {
                                Label(item.name, systemImage: item.icon)
                            }
                        }
                    } label: {
                        Label(project?.name ?? (note.journalProject == nil ? "Personal" : "Other project"),
                              systemImage: project?.icon ?? "person")
                            .foregroundStyle(project.map { palette.folderColor($0.color) } ?? palette.accent)
                            .lineLimit(1)
                    }.menuStyle(.borderlessButton).frame(maxWidth: 145, alignment: .leading)
                    Spacer()
                    Button { sharing.toggle() } label: {
                        Label(note.journalMCP == true ? "MCP allowed" : (note.journalShared == true ? "Sync enabled" : "Local"),
                              systemImage: note.journalMCP == true ? "link" : (note.journalShared == true ? "icloud" : "lock"))
                    }.buttonStyle(.plain).popover(isPresented: $sharing) { access }
                    Menu {
                        Button("Music or Activity…") { workspace.providerPicker = true }
                        Button("Reminder…") { workspace.showReminderPicker() }
                        Button("Calendar Event…") { workspace.showCalendarPicker() }
                        Button("Media…") { workspace.attachMediaPanel() }
                    } label: { Image(systemName: "plus.circle").font(.system(size: 15)) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Insert into journal").help("Insert Music or Activity (⌥⌘I)")
                }.foregroundStyle(palette.muted).font(.system(size: 12, weight: .medium))
            }
            if !note.trashed {
                TextField("Entry title (optional)", text: Binding(get: { note.title }, set: { value in
                    workspace.library.change(note) { $0.title = Note.channelName(value, keepingTrailingSeparator: true) }
                }))
                .font(.system(size: 19, weight: .medium, design: .serif))
                .textFieldStyle(.plain).focused(titleFocused)
                .onSubmit { workspace.focus(.editor) }
                .onKeyPress(.escape) { workspace.discardNewEmptyNote(note) ? .handled : .ignored }
            } else { Text(note.displayTitle) }
        }
        .sheet(isPresented: $workspace.providerPicker) {
            JournalProviderPicker(date: date, writingSince: workspace.writingSince) { markdown in
                guard !note.trashed, workspace.selectedID == note.id else { return }
                workspace.appendNoteLink(markdown, to: note)
            }
        }
    }

    private var access: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Entry access").font(.headline)
            Text(note.journalShared == true ? "This entry syncs when Cloud Sync is on." : "This entry stays in your local Fieldnote library.")
            if note.journalShared != true {
                Button("Enable Sync for This Entry…") { confirmSync = true }
                    .alert("Include this entry in Cloud Sync?", isPresented: $confirmSync) {
                        Button("Cancel", role: .cancel) {}
                        Button("Enable Sync") { workspace.library.change(note, immediate: true) { $0.journalShared = true } }
                    } message: { Text("Fieldnote will upload this entry when Cloud Sync is enabled. This choice persists for the life of this entry.") }
            }
            Toggle("Allow MCP access", isOn: Binding(get: { note.journalMCP == true }, set: { enabled in
                workspace.library.change(note, immediate: true) { $0.journalMCP = enabled }
            }))
            Text("Applies to connected clients with matching access, including existing full-access connections. Hosted changes take effect after sync.")
                .foregroundStyle(.secondary).font(.callout)
        }.fixedSize(horizontal: false, vertical: true).frame(width: 270).padding(16)
    }
}
