import SwiftUI

struct ServerRail: View {
    @Bindable var workspace: Workspace
    let palette: Palette
    let hasFocus: Bool

    var body: some View {
        VStack(spacing: 10) {
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 9) {
                        serverButton("All Channels", symbol: "square.stack.fill",
                                     target: .all, selected: workspace.folderContext == nil, color: palette.accent)
                        Rectangle().fill(palette.theme == .trueBlack ? Color.clear : palette.border)
                            .frame(width: 27, height: 1).padding(.vertical, 1)
                        if workspace.journalServerID.flatMap(workspace.library.folder) == nil {
                            Button { workspace.openJournalEntry() } label: {
                                Image(systemName: "book.closed.fill")
                                    .font(.system(size: 17, weight: .medium))
                                    .foregroundStyle(palette.accent)
                                    .frame(width: 40, height: 40)
                                    .background(palette.hovering, in: RoundedRectangle(cornerRadius: 16))
                            }
                            .buttonStyle(.plain).accessibilityLabel("Journal").help("Journal (⌥⌘J)")
                        }
                        ForEach(workspace.library.folders) { server in
                            serverButton(server.name, symbol: server.symbol, target: .folder(server.id),
                                         selected: workspace.folderContext == server.id, color: palette.folderColor(server.color))
                                .contextMenu {
                                    Button("Server Settings…") { workspace.presentFolder(editing: server.id) }
                                    Button("Delete Server…", role: .destructive) {
                                        workspace.activate(.folder(server.id))
                                        workspace.confirmation = .deleteFolder
                                    }
                                }
                        }
                        Button { workspace.presentFolder() } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(palette.accent)
                                .frame(width: 40, height: 40)
                                .background(palette.hovering, in: RoundedRectangle(cornerRadius: 13))
                        }
                        .buttonStyle(.plain)
                        .help("New Server (⇧⌘N)")
                        .accessibilityLabel("New server")
                    }
                    .padding(.vertical, 13)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.hidden)
                .onChange(of: workspace.scope) { _, scope in
                    reader.scrollTo(workspace.folderContext == nil ? .all : scope)
                }
            }
            Button { workspace.toggleFocusMode() } label: {
                Image(systemName: "viewfinder")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 35, height: 35)
            }
            .buttonStyle(.plain)
            .foregroundStyle(hasFocus && palette.theme == .trueBlack ? palette.accent : palette.muted)
            .padding(.bottom, 5)
            .help("Focus Mode (⇧⌘D)")
            .accessibilityLabel("Focus mode")
        }
        .background(palette.sidebar)
        .overlay {
            if hasFocus && palette.theme != .trueBlack {
                Rectangle().strokeBorder(palette.accent.opacity(0.68), lineWidth: 1).allowsHitTesting(false)
            }
        }
    }

    private func serverButton(_ name: String, symbol: String, target: LibraryScope, selected: Bool, color: Color) -> some View {
        Button { workspace.activate(target) } label: {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(selected ? palette.onButton : color)
                .frame(width: 40, height: 40)
                .background(selected ? palette.button : palette.hovering, in: RoundedRectangle(cornerRadius: selected ? 12 : 16))
                .frame(maxWidth: .infinity)
                .overlay(alignment: .leading) {
                    if selected { Capsule().fill(palette.accent).frame(width: 3, height: 22) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityValue(selected ? "Selected" : "")
        .id(target)
    }
}

struct NoteList: View {
    @Bindable var workspace: Workspace
    let palette: Palette
    let hasFocus: Bool

    var body: some View {
        let notes = workspace.visibleNotes
        let pinned = workspace.scope != .pinned && workspace.scope != .trash ? notes.filter(\.pinned) : []
        let rest = pinned.isEmpty ? notes : notes.filter { !$0.pinned }

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 4) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(workspace.scopeTitle)
                        .font(.system(size: 23, weight: .semibold, design: .serif))
                        .tracking(-0.45)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    Text("\(notes.count) \(notes.count == 1 ? "channel" : "channels")")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.muted)
                }
                Spacer(minLength: 0)
                if !notes.isEmpty || workspace.folderContext != nil { channelMenu }
            }
            .padding(.horizontal, 16)
            .padding(.top, 19)
            .padding(.bottom, 15)

            if workspace.folderContext == nil {
                HStack(spacing: 3) {
                    filter("All", icon: "square.stack", target: .all)
                    filter("Pinned", icon: "pin", target: .pinned)
                    filter("Trash", icon: "trash", target: .trash)
                }
                .padding(3)
                .background(palette.sidebar, in: RoundedRectangle(cornerRadius: 7))
                .padding(.horizontal, 12)
                .padding(.bottom, 11)
            }

            if notes.isEmpty {
                Text(workspace.scope == .trash ? "Trash is empty" : "No channels here yet")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.soft)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                Spacer()
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            if !pinned.isEmpty {
                                listHeader("Pinned", symbol: "pin")
                                ForEach(pinned) { row($0) }
                            }
                            if !rest.isEmpty {
                                if !pinned.isEmpty { listHeader("Channels").padding(.top, 9) }
                                ForEach(rest) { row($0) }
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.bottom, 10)
                    }
                    .onChange(of: workspace.selectedID) { _, id in if let id { reader.scrollTo(id) } }
                }
            }

            HStack(spacing: 6) {
                KeyHint(text: "⌘2", palette: palette)
                Text(hasFocus && palette.theme == .trueBlack ? "Channel list focused" : "Focus channel list")
                Spacer(minLength: 0)
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(palette.soft)
            .padding(.horizontal, 13)
            .frame(height: 34)
            .background(alignment: .top) {
                Rectangle().fill(palette.theme == .trueBlack ? Color.clear : palette.border).frame(height: 1)
            }
        }
        .background(palette.list)
        .overlay {
            if hasFocus && palette.theme != .trueBlack {
                Rectangle().strokeBorder(palette.accent.opacity(0.62), lineWidth: 1).allowsHitTesting(false)
            }
        }
    }

    private var channelMenu: some View {
        Menu {
            Picker("Sort Channels", selection: $workspace.sort) {
                ForEach(NoteSort.allCases, id: \.self) { sort in Text(sort.rawValue).tag(sort) }
            }
            if let id = workspace.folderContext {
                Divider()
                Button("Server Settings…") { workspace.presentFolder(editing: id) }
                Button("Delete Server…", role: .destructive) { workspace.confirmation = .deleteFolder }
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.muted)
                .frame(width: 26, height: 25)
                .background(palette.hovering, in: RoundedRectangle(cornerRadius: 6))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Channel list options")
        .accessibilityLabel("Channel list options")
    }

    private func filter(_ title: String, icon: String, target: LibraryScope) -> some View {
        let selected = workspace.scope == target
        return Button { workspace.activate(target) } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                .lineLimit(1)
                .foregroundStyle(selected ? palette.accent : palette.muted)
                .frame(maxWidth: .infinity, minHeight: 24)
                .background(selected ? palette.tint : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(selected ? "Selected" : "")
    }

    private func listHeader(_ title: String, symbol: String? = nil) -> some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .semibold)) }
            Text(title).font(.system(size: 10, weight: .bold)).tracking(0.8).textCase(.uppercase)
        }
        .foregroundStyle(palette.soft)
        .frame(height: 21)
        .padding(.leading, 7)
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ note: Note) -> some View {
        ChannelRow(note: note, palette: palette, selected: workspace.selectedID == note.id,
                   color: workspace.channelColors[note.id]) { workspace.open(note) }
            .onDrag { note.itemProvider() }
            .contextMenu {
                if note.trashed {
                    Button("Restore Channel") { workspace.open(note); workspace.trashOrRestore() }
                    Button("Delete Permanently…", role: .destructive) {
                        workspace.open(note); workspace.confirmation = .deleteNote
                    }
                } else {
                    Button(note.pinned ? "Unpin Channel" : "Pin Channel") { workspace.open(note); workspace.togglePin() }
                    Button("Edit Tags…") { workspace.open(note); workspace.sheet = .tags }
                    Button("Move Channel…") { workspace.open(note); workspace.sheet = .move }
                    Button("Copy Channel Link") { workspace.copyChannelLink(note) }
                    Menu("Channel Color") {
                        Picker("Channel Color", selection: Binding(
                            get: { workspace.channelColors[note.id] },
                            set: { workspace.setChannelColor($0, for: note) }
                        )) {
                            Text("Default").tag(nil as ChannelColor?)
                            ForEach(ChannelColor.allCases) { color in Text(color.rawValue).tag(Optional(color)) }
                        }
                    }
                    Button("Export Markdown…") { workspace.open(note); workspace.exportPanel() }
                    Button("Move to Trash", role: .destructive) { workspace.open(note); workspace.trashOrRestore() }
                }
            }
            .id(note.id)
    }
}

private struct ChannelRow: View {
    let note: Note
    let palette: Palette
    let selected: Bool
    let color: ChannelColor?
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "number")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(color?.swatch ?? (selected ? palette.accent : palette.soft))
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(note.displayTitle)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Text(note.summary)
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .background(selected ? palette.tint : (hovering ? palette.hovering : .clear), in: RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .leading) {
                if selected { Capsule().fill(color?.swatch ?? palette.accent).frame(width: 2, height: 21).padding(.leading, 1) }
            }
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(note.channelTitle)
        .accessibilityValue((color.map { "\($0.rawValue). " } ?? "") + (selected ? "Selected" : note.summary))
    }
}
