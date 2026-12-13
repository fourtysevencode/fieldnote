import SwiftUI

struct NoteDetail: View {
    @Bindable var workspace: Workspace
    let note: Note
    let palette: Palette
    @FocusState private var titleFocused: Bool
    @StateObject private var liveEditing = LivePreviewEditingState()

    private var mode: EditorMode { note.trashed ? .preview : workspace.mode }
    private var folder: Folder? { note.folderID.flatMap(workspace.library.folder) }
    private var liveEdit: LivePreviewEdit? {
        get { liveEditing.edit }
        nonmutating set { liveEditing.edit = newValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
            line
            VStack(alignment: .leading, spacing: 0) {
                if let date = note.journalDay.flatMap(JournalDay.date) {
                    JournalHeading(workspace: workspace, note: note, date: date, palette: palette,
                                   titleFocused: $titleFocused)
                } else { heading }
                line.padding(.top, 20).padding(.bottom, 17)
                content
            }
            .padding(.horizontal, mode.usesTwoPanes ? 28 : 45)
            .padding(.top, 30)
            .frame(maxWidth: mode.usesTwoPanes ? 1120 : 802)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .background(palette.paper)
        .onChange(of: workspace.focusRequest, initial: true) { _, request in
            if request?.target == .title, !note.trashed {
                DispatchQueue.main.async { titleFocused = true }
            }
        }
        .onChange(of: note.body) { _, value in
            if let liveEdit, liveEdit.document != value { self.liveEdit = nil }
        }
        .onChange(of: mode) { _, _ in liveEdit = nil }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            if workspace.focusMode {
                Button { workspace.toggleFocusMode() } label: {
                    Image(systemName: "rectangle.split.3x1")
                }
                .buttonStyle(ChromeStyle(palette: palette))
                .help("Exit Focus Mode (⇧⌘D)")
                .accessibilityLabel("Exit focus mode")
            }
            Label(folder?.name ?? "All Channels", systemImage: folder?.symbol ?? "square.stack")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.muted)
                .lineLimit(1)
            if note.pinned && !note.trashed {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(palette.accent)
                    .accessibilityLabel("Pinned")
            }
            Spacer(minLength: 6)
            if note.trashed {
                Button("Restore Channel") { workspace.trashOrRestore() }
                    .buttonStyle(ChromeStyle(palette: palette, prominent: true))
                    .help("Restore Channel (⌘Delete)")
            } else {
                modePicker
            }
            noteMenu
        }
        .padding(.horizontal, 15)
        .frame(height: 45)
    }

    private var modePicker: some View {
        HStack(spacing: 2) {
            ForEach(EditorMode.allCases) { option in
                Button { workspace.setMode(option) } label: {
                    Label(option.rawValue, systemImage: option.symbol)
                        .font(.system(size: 11, weight: mode == option ? .semibold : .medium))
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .frame(height: 23)
                        .foregroundStyle(mode == option ? palette.accent : palette.muted)
                        .background(mode == option ? palette.paper : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .overlay {
                            if mode == option {
                                RoundedRectangle(cornerRadius: 6).strokeBorder(palette.border, lineWidth: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(mode == option ? .isSelected : [])
                .help(modeHelp(option))
            }
        }
        .padding(2)
        .background(palette.hovering, in: RoundedRectangle(cornerRadius: 8))

    }

    private func modeHelp(_ option: EditorMode) -> String {
        switch option {
        case .write: "Write (⌘3)"
        case .split: "Split with preview on the right (⌃⌘P)"
        case .live: "Editable live preview on the left (⌥⌘L)"
        case .preview: "Preview (⇧⌘P)"
        }
    }

    private var noteMenu: some View {
        Menu {
            if note.trashed {
                Button("Restore Channel") { workspace.trashOrRestore() }
                Button("Delete Permanently…", role: .destructive) { workspace.confirmation = .deleteNote }
            } else {
                Button(note.pinned ? "Unpin Note" : "Pin Note") { workspace.togglePin() }
                Button("Edit Tags…") { workspace.sheet = .tags }
                Button("Move Channel…") { workspace.sheet = .move }
                Button("Duplicate Channel") { workspace.duplicate() }
                Button("Insert Reminder…") { workspace.showReminderPicker() }
                Button("Link Calendar Event…") { workspace.showCalendarPicker() }
                Button("Attach Media…") { workspace.attachMediaPanel() }
                Divider()
                Button("Copy Channel Link") { workspace.copyChannelLink(note) }
                Button("Copy Markdown") { workspace.copyMarkdown() }
                Button("Export Markdown…") { workspace.exportPanel() }
                ShareLink(item: note.markdownFile)
                Divider()
                Button("Move to Trash", role: .destructive) { workspace.trashOrRestore() }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.muted)
                .frame(width: 27, height: 25)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Channel Actions")
        .accessibilityLabel("Channel actions")
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "number")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
                if note.trashed {
                    Text(note.displayTitle).accessibilityLabel(note.channelTitle).accessibilityAddTraits(.isHeader)
                } else {
                    TextField("Untitled", text: Binding(get: { note.title }, set: { value in
                        workspace.library.change(note) { $0.title = Note.channelName(value, keepingTrailingSeparator: true) }
                    }))
                    .textFieldStyle(.plain)
                    .focused($titleFocused)
                    .onKeyPress(.escape) {
                        titleFocused && workspace.discardNewEmptyNote(note) ? .handled : .ignored
                    }
                    .onSubmit { workspace.focus(.editor) }
                    .accessibilityLabel("Channel name")
                    .accessibilityHint("Spaces become hyphens")
                }
            }
            .font(.system(size: 39, weight: .semibold, design: .serif))
            .tracking(-1.1)
            .foregroundStyle(palette.ink)

            HStack(spacing: 7) {
                Image(systemName: "clock").font(.system(size: 10, weight: .medium)).accessibilityHidden(true)
                Text(note.updated.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                    .font(.system(size: 11.5, weight: .medium)).fixedSize()
                if !note.tags.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 5) {
                            ForEach(note.tags, id: \.self) { tag in
                                Button { if !note.trashed { workspace.activate(.tag(tag)) } } label: {
                                    Text("#" + tag)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(palette.accent)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(palette.tint, in: RoundedRectangle(cornerRadius: 5))
                                }
                                .buttonStyle(.plain)
                                .disabled(note.trashed)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .padding(.leading, 4)
                    .frame(height: 21)
                } else if !note.trashed {
                    Button { workspace.sheet = .tags } label: {
                        Label("Add Tags", systemImage: "tag")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.accent)
                    .padding(.leading, 5)
                    .help("Edit Tags (⇧⌘T)")
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(palette.soft)
        }
    }

    private enum Pane: Hashable { case editor, separator, preview }

    private var panes: [Pane] {
        switch mode {
        case .write: [.editor]
        case .preview: [.preview]
        case .split: [.editor, .separator, .preview]
        case .live: [.preview, .separator, .editor]
        }
    }

    private var content: some View {
        HStack(spacing: mode.usesTwoPanes ? 16 : 0) {
            ForEach(panes, id: \.self) { pane in
                switch pane {
                case .editor: editorPane
                case .separator:
                    Rectangle().fill(palette.border).frame(width: 1)
                        .accessibilityHidden(true)
                case .preview: previewPane
                }
            }
        }
    }

    private var editorPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !workspace.focusMode { formatBar }
            ZStack(alignment: .topLeading) {
                MarkdownEditor(text: note.body, size: workspace.fontSize, palette: palette,
                               focusRequest: workspace.focusRequest?.target == .editor ? workspace.focusRequest?.id : nil,
                               command: workspace.editorRequest,
                               onCancel: { workspace.discardNewEmptyNote(note) }) { value in
                    workspace.library.change(note) { $0.body = value }
                }
                if note.body.isEmpty {
                    Text(note.journalDay == nil ? "Start writing in Markdown…" : "Start writing…")
                        .font(.system(size: CGFloat(workspace.fontSize), design: .monospaced))
                        .foregroundStyle(palette.soft)
                        .padding(.top, 3)
                        .padding(.leading, 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var previewPane: some View {
        let heading = note.journalDay == nil && mode.usesTwoPanes && !note.title.isEmpty ? note.channelTitle : nil
        return VStack(alignment: .leading, spacing: 8) {
            if mode.usesTwoPanes {
                HStack {
                    Label(mode == .live ? "Editable live preview" : "Preview", systemImage: "eye")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.soft)
                        .accessibilityAddTraits(.isHeader)
                        .help(mode == .live ? "Double-click a block or focus it and press Return to edit" : "Markdown preview")
                    Spacer(minLength: 4)
                    if mode == .live {
                        Button(liveEdit == nil ? "Edit Markdown" : "Done") {
                            if liveEdit == nil {
                                beginLiveEdit(NSRange(location: 0, length: (note.body as NSString).length))
                            } else {
                                finishLiveEdit()
                            }
                        }
                        .buttonStyle(ChromeStyle(palette: palette))
                        .help(liveEdit == nil ? "Edit this channel from Live View" : "Finish editing in Live View")
                    }
                }
                .frame(height: 28)
            }
            if let edit = liveEdit, mode == .live {
                MarkdownEditor(text: edit.markdown, size: workspace.fontSize, palette: palette,
                               focusRequest: edit.id, command: nil, accessibilityName: "Markdown in Live View",
                               onCancel: {
                                   if !workspace.discardNewEmptyNote(note) { finishLiveEdit() }
                                   return true
                               }) { value in
                    updateLiveEdit(id: edit.id, markdown: value)
                }
                .id(edit.id)
                .frame(minHeight: 72, idealHeight: 125, maxHeight: 160)
                line
            }
            Group {
                if !note.body.isEmpty || heading != nil {
                    MarkdownPreview(text: note.body, size: workspace.fontSize, colors: palette.preview,
                                    allowTaskEditing: !note.trashed,
                                    focusRequest: workspace.focusRequest?.target == .reader ? workspace.focusRequest?.id : nil,
                                    heading: heading,
                                    onEditBlock: mode == .live ? editPreviewBlock : nil,
                                    attachmentRoot: workspace.library.root,
                                    onOpenAttachment: workspace.openAttachment,
                                    onOpenLibraryLink: workspace.openLibraryLink) { position in
                        if let content = Markdown.toggleTask(at: position, in: note.body) {
                            workspace.library.change(note, immediate: true) { $0.body = content }
                        }
                    }
                } else if liveEdit == nil {
                    Text(note.trashed ? "This note is empty." :
                            (mode == .live ? "Choose Edit Markdown to start writing." : "Write something to see your preview."))
                        .font(.system(size: 13))
                        .foregroundStyle(palette.soft)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func editPreviewBlock(_ block: PreviewSourceBlock, source: String) {
        guard source == note.body, let range = block.range(in: note.body) else { return }
        beginLiveEdit(range)
    }

    private func beginLiveEdit(_ range: NSRange) {
        guard mode == .live else { return }
        liveEdit = LivePreviewEdit(source: note.body, range: range)
    }

    private func updateLiveEdit(id: UUID, markdown: String) {
        guard var edit = liveEdit, edit.id == id, edit.document == note.body else { return }
        edit.markdown = markdown
        liveEdit = edit
        workspace.library.change(note) { $0.body = edit.document }
    }

    private func finishLiveEdit() {
        liveEdit = nil
        workspace.focus(.reader)
    }

    private var formatBar: some View {
        ViewThatFits(in: .horizontal) {
            formatButtons(MarkdownEdit.allCases)
            formatButtons([.bold, .italic, .heading, .task, .table])
            formatButtons([.bold, .task, .table])
        }

    }

    private func formatButtons(_ items: [MarkdownEdit]) -> some View {
        HStack(spacing: 1) {
            ForEach(items) { format in
                Button { workspace.format(format) } label: {
                    Image(systemName: format.symbol).font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(ChromeStyle(palette: palette))
                .help(format.rawValue)
                .accessibilityLabel(format.rawValue)
            }
            Button { workspace.showReminderPicker() } label: {
                Image(systemName: "bell").font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(ChromeStyle(palette: palette))
            .help("Insert Reminder…")
            .accessibilityLabel("Insert Reminder")
        }
        .padding(1)
        .background(palette.list, in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(palette.border, lineWidth: 1).allowsHitTesting(false) }
        .fixedSize()
    }

    private var footer: some View {
        HStack(spacing: 7) {
            Image(systemName: "text.alignleft").accessibilityHidden(true)
            Text("Markdown")
            Spacer(minLength: 6)
            NoteWordCount(note: note)
            Divider().frame(height: 10)
            Image(systemName: workspace.library.error == nil ? "internaldrive" : "exclamationmark.triangle")
                .accessibilityHidden(true)
            Text(workspace.library.error == nil ? "In Documents" : "Check save status")
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(palette.soft)
        .padding(.horizontal, 15)
        .frame(height: 34)
        .background(palette.list)
        .overlay(alignment: .top) { line }
    }

    private var line: some View { Rectangle().fill(palette.border).frame(height: 1) }
}

private final class LivePreviewEditingState: ObservableObject {
    @Published var edit: LivePreviewEdit?
}

private struct LivePreviewEdit {
    let id = UUID()
    let prefix: String
    let suffix: String
    var markdown: String

    var document: String { prefix + markdown + suffix }

    init(source: String, range: NSRange) {
        let text = source as NSString
        prefix = text.substring(to: range.location)
        markdown = text.substring(with: range)
        suffix = text.substring(from: NSMaxRange(range))
    }
}

private struct NoteWordCount: View {
    let note: Note
    @ViewState private var count = 0

    var body: some View {
        Text("\(count.formatted()) \(count == 1 ? "word" : "words")")
            .monospacedDigit()
            .task(id: note.body) {
                let source = note.body
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                let total = await Task.detached(priority: .utility) {
                    var count = 0
                    var inWord = false
                    for scalar in source.unicodeScalars {
                        let isWord = CharacterSet.alphanumerics.contains(scalar)
                        if isWord && !inWord { count += 1 }
                        inWord = isWord || (inWord && CharacterSet.nonBaseCharacters.contains(scalar))
                    }
                    return count
                }.value
                if !Task.isCancelled { count = total }
            }
    }
}
