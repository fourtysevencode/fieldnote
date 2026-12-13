import AppKit
import EventKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum EditorMode: String, CaseIterable, Identifiable {
    case write = "Write"
    case split = "Split"
    case live = "Live"
    case preview = "Preview"

    var id: Self { self }
    var usesTwoPanes: Bool { self == .split || self == .live }
    var symbol: String {
        switch self {
        case .write: "pencil"
        case .split: "rectangle.split.2x1"
        case .live: "rectangle.leadinghalf.inset.filled"
        case .preview: "eye"
        }
    }
}

enum WorkspaceFocus: Hashable {
    case search, sidebar, list, title, editor, reader
}

struct FocusRequest: Equatable {
    let id = UUID()
    let target: WorkspaceFocus
}

enum MCPState {
    case stopped, starting, running
}

enum MCPPanel {
    case manual, online, cloudAccount, integrations
}

enum WorkspaceSheet: String, Identifiable {
    case shortcuts, settings, folder, tags, move, journal, reminders, insertReminder, reminderDetails, calendarEvent
    var id: Self { self }
}

enum Confirmation: String, Identifiable {
    case deleteNote, deleteFolder
    var id: Self { self }
}

@Observable final class Workspace {
    let library: Library
    var scope: LibraryScope = .all
    var sort: NoteSort = .edited {
        didSet { persistSettings() }
    }
    var mode: EditorMode = .preview {
        didSet { persistSettings() }
    }
    var selectedID: UUID? {
        didSet {
            if oldValue != selectedID {
                newEmptyNoteID = nil
                writingSince = .now
                if let date = selected?.journalDay.flatMap(JournalDay.date) { journalDate = date }
            }
            persistSettings()
        }
    }
    @ObservationIgnored var newEmptyNoteID: UUID?
    var searchPresented = false
    @ObservationIgnored private var searchReturnFocus: WorkspaceFocus = .list
    var searchSelection: UUID?
    var query = "" {
        didSet { if oldValue != query { searchSelection = nil } }
    }
    var sidebarVisible = true
    var focusMode = false
    var focusRequest: FocusRequest?
    var editorRequest: EditorRequest?
    var sheet: WorkspaceSheet?
    var mcpPanel: MCPPanel?
    var confirmation: Confirmation?
    var folderBeingEdited: UUID?
    var notice: String?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var restoringSettings = false
    @ObservationIgnored private var windowFrame: String?
    private let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    let onlineMCP = MCPOnlineSession()
    let cloudSync = CloudSync()
    let reminderBook = ReminderBook()
    var reminderNoteID: UUID?
    var openedReminderID: UUID?
    @ObservationIgnored @MainActor lazy var calendars = FieldnoteCalendars()
    @ObservationIgnored @MainActor lazy var googleCalendar = GoogleCalendarClient(cloud: cloudSync, library: library)
    var calendarReference: CalendarEventReference?
    let updater = AppUpdater()
    @ObservationIgnored var updatePreferenceChanged: ((Bool) -> Void)?
    @ObservationIgnored var checkForUpdates: (() -> Void)?
    var automaticallyChecksForUpdates = true {
        didSet {
            guard !restoringSettings, oldValue != automaticallyChecksForUpdates else { return }
            persistSettings()
            library.flush()
            updatePreferenceChanged?(automaticallyChecksForUpdates)
        }
    }
    @ObservationIgnored private lazy var mcpTransport = MCPTransport()
    @ObservationIgnored private var mcpStartTask: Task<Void, Never>?
    private(set) var mcpEnabled = false
    private(set) var mcpState: MCPState = .stopped
    private(set) var registeringClient: MCPClient?
    private(set) var mcpMessage: String?

    private(set) var channelColors: [UUID: ChannelColor] = [:]
    var journalServerID: UUID?
    var journalDate = Date.now
    var journalFilter: UUID?
    var journalProjects: [JournalProject] = [] { didSet { persistSettings() } }
    var backHistory: [WorkspaceLocation] = []
    var forwardHistory: [WorkspaceLocation] = []
    var providerPicker = false
    var writingSince = Date.now

    var fontSize = 15 {
        didSet { persistSettings() }
    }
    var blackAccent: BlackAccent = .silver {
        didSet { persistSettings() }
    }

    var theme: Theme = .trueBlack {
        didSet {
            persistSettings()
            applyTheme()
        }
    }

    func applyTheme() {
        NSApp.appearance = theme == .system ? nil : NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
    }

    init(library: Library) {
        self.library = library
    }

    @MainActor func prepareLaunchAppearance() async {
        let root = library.root
        let legacy = FieldnoteLocation.legacyLibrary
        let settings = await Task.detached(priority: .userInitiated) {
            try? LibraryStorage.startupSettings(root: root, legacy: legacy)
        }.value
        restoreAppearance(from: settings ?? Self.previousSettings())
        applyTheme()
    }

    @MainActor func loadLibrary() async {
        guard !library.isReady else { return }
        await library.load(migrating: FieldnoteLocation.legacyLibrary)
        if library.isReady {
            restoreSettings()
            cloudSync.load(library: library)
            if !FieldnoteLocation.isTestBuild {
                Task { await reminderBook.load(libraryRoot: library.root, calendars: calendars) }
            }
            library.cloudDidWrite = { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.cloudSync.localChangesSaved(library: self.library)
                }
            }
        }
    }

    private func restoreSettings() {
        restoringSettings = true
        let savedSettings = library.settings
        let settings = savedSettings ?? Self.previousSettings()
        restoreAppearance(from: settings)
        channelColors = settings.channelColors ?? [:]
        journalProjects = settings.journalProjects ?? []
        journalServerID = settings.journalServerID.flatMap(library.folder)?.id
            ?? library.notes.first(where: { $0.journalDay != nil && $0.folderID != nil })?.folderID
        if settings.journalProjects == nil, let id = settings.journalServerID {
            // Legacy daily channels were ordinary notes with existing sync and MCP access.
            for note in library.notes where note.folderID == id && note.journalDay == nil && JournalDay.date(note.title) != nil {
                library.change(note) {
                    $0.journalDay = note.title
                    $0.journalZone = TimeZone.current.identifier
                    $0.journalShared = true
                    $0.journalMCP = true
                }
            }
            library.flush()
        }
        fontSize = min(22, max(12, settings.fontSize ?? 15))
        sort = settings.sort.flatMap(NoteSort.init(rawValue:)) ?? .edited
        mode = settings.mode.flatMap(EditorMode.init(rawValue:)) ?? .preview
        windowFrame = settings.windowFrame
        mcpEnabled = settings.mcpEnabled ?? false
        automaticallyChecksForUpdates = settings.automaticallyChecksForUpdates ?? true
        selectedID = visibleNotes.first { $0.id == settings.lastNote }?.id ?? visibleNotes.first?.id
        if let id = journalServerID, selected?.folderID == id { scope = .folder(id) }
        restoringSettings = false
        persistSettings()
        if let appVersion, let savedSettings {
            // Existing libraries from before version tracking also get the first upgrade notice.
            let upgraded = savedSettings.lastLaunchedVersion.map {
                appVersion.compare($0, options: .numeric) == .orderedDescending
            } ?? true
            if upgraded { flash("Updated to \(appVersion)", for: .seconds(5)) }
        }
        startMCP()
    }

    private func restoreAppearance(from settings: LibrarySettings) {
        let savedTheme = settings.theme.flatMap(Theme.init(rawValue:)) ?? .trueBlack
        let savedAccent = settings.blackAccent.flatMap(BlackAccent.init(rawValue:)) ?? .silver
        if theme != savedTheme { theme = savedTheme }
        if blackAccent != savedAccent { blackAccent = savedAccent }
    }

    private static func previousSettings() -> LibrarySettings {
        let defaults = UserDefaults.standard
        let appearance = defaults.string(forKey: "appearance")
        let legacyTheme: Theme? = switch appearance {
        case "Light": .daylight
        case "System": .system
        case "Dark": .graphite
        default: nil
        }
        let storedFrame = defaults.string(forKey: "NSWindow Frame FieldnoteMain")?
            .split(separator: " ").prefix(4).compactMap { Double($0) }
        let oldFrame = storedFrame.flatMap { components -> String? in
            guard components.count == 4 else { return nil }
            return NSStringFromRect(NSRect(x: components[0], y: components[1], width: components[2], height: components[3]))
        }
        return LibrarySettings(theme: defaults.string(forKey: "theme") ?? legacyTheme?.rawValue,
                               blackAccent: defaults.string(forKey: "blackAccent"),
                               fontSize: defaults.object(forKey: "fontSize") as? Int,
                               sort: defaults.string(forKey: "sort"), mode: defaults.string(forKey: "mode"),
                               lastNote: defaults.string(forKey: "lastNote").flatMap(UUID.init(uuidString:)),
                               windowFrame: oldFrame)
    }

    private func persistSettings() {
        guard library.isReady, !restoringSettings else { return }
        library.storeSettings(LibrarySettings(theme: theme.rawValue, blackAccent: blackAccent.rawValue,
                                              fontSize: fontSize, sort: sort.rawValue, mode: mode.rawValue,
                                              lastNote: selectedID, windowFrame: windowFrame,
                                              mcpEnabled: mcpEnabled,
                                              automaticallyChecksForUpdates: automaticallyChecksForUpdates,
                                              lastLaunchedVersion: appVersion,
                                              channelColors: channelColors.isEmpty ? nil : channelColors,
                                              journalServerID: journalServerID, journalProjects: journalProjects))
    }

    func restoreWindowFrame(_ window: NSWindow) {
        guard let windowFrame, let screen = window.screen ?? NSScreen.main else { return }
        let saved = NSRectFromString(windowFrame)
        guard saved.width >= window.minSize.width, saved.height >= window.minSize.height,
              screen.visibleFrame.intersection(saved).width >= 180,
              screen.visibleFrame.intersection(saved).height >= 100 else { return }
        window.setFrame(saved, display: true)
    }

    func storeWindowFrame(_ window: NSWindow) {
        guard library.isReady else { return }
        windowFrame = NSStringFromRect(window.frame)
        persistSettings()
    }

    func setMCPEnabled(_ enable: Bool) {
        guard library.isReady, enable != mcpEnabled else { return }
        mcpEnabled = enable
        persistSettings()
        library.flush()
        if enable {
            startMCP()
        } else {
            stopMCP()
            mcpMessage = nil
        }
    }

    func startMCP() {
        guard mcpEnabled, mcpState == .stopped else { return }
        mcpState = .starting
        mcpMessage = nil
        mcpStartTask = Task { @MainActor [weak self] in
            let delays: [Duration] = [.zero, .milliseconds(150), .milliseconds(300),
                                      .milliseconds(600), .seconds(1), .seconds(2)]
            defer { if !Task.isCancelled { self?.mcpStartTask = nil } }
            for (attempt, delay) in delays.enumerated() {
                if delay > .zero { try? await Task.sleep(for: delay) }
                guard !Task.isCancelled, let self, mcpEnabled else { return }
                do {
                    try mcpTransport.start { [weak self] request in
                        guard let self, self.mcpEnabled, self.mcpState == .running else { return nil }
                        return FieldnoteMCP.reply(to: request, workspace: self)
                    }
                    mcpState = .running
                    return
                } catch {
                    if attempt < delays.count - 1, MCPTransport.isListenerBusy(error) { continue }
                    mcpState = .stopped
                    mcpMessage = "Couldn’t start the local MCP server. \(error.localizedDescription)"
                    return
                }
            }
        }
    }

    func stopMCP() {
        mcpStartTask?.cancel()
        mcpStartTask = nil
        if mcpState == .running { mcpTransport.stop() }
        mcpState = .stopped
    }

    func showSettings(_ panel: MCPPanel? = nil) {
        mcpPanel = panel
        sheet = .settings
    }

    func startOnlineMCP(access: MCPOnlineAccess, route: MCPOnlineRoute) {
        guard library.isReady else { return }
        var sessionAccess = access
        if case .readOnly(let channels) = access {
            let available = library.notes(in: .all).map(\.id)
            sessionAccess = .readOnly(channels.intersection(available))
        }
        onlineMCP.start(access: sessionAccess, route: route) { [weak self] request, grantedAccess in
            guard let self else { return nil }
            return FieldnoteMCP.reply(to: request, workspace: self, access: .online(grantedAccess))
        }
    }

    func registerMCP(_ client: MCPClient) {
        guard mcpState == .running, registeringClient == nil, let bridge = Bundle.main.executableURL else { return }
        registeringClient = client
        mcpMessage = nil
        Task { @MainActor [weak self] in
            let status = await Task.detached(priority: .utility) {
                do {
                    try client.register(bridge: bridge)
                    return "Fieldnote added to \(client.rawValue). Restart the client to connect."
                } catch { return error.localizedDescription }
            }.value
            self?.registeringClient = nil
            if self?.mcpState == .running { self?.mcpMessage = status }
        }
    }

    var selected: Note? { library.notes.first { $0.id == selectedID } }
    var canEdit: Bool { selected?.trashed == false }
    var tokens: [String] { Note.normalized(query).split(whereSeparator: \.isWhitespace).map(String.init) }
    var visibleNotes: [Note] {
        library.notes(in: scope).sorted { left, right in
            if scope != .trash, left.pinned != right.pinned { return left.pinned }
            switch sort {
            case .edited:
                if left.updated != right.updated { return left.updated > right.updated }
            case .created:
                if left.created != right.created { return left.created > right.created }
            case .title: break
            }
            let alphabetical = left.displayTitle.localizedStandardCompare(right.displayTitle)
            if alphabetical != .orderedSame { return alphabetical == .orderedAscending }
            return left.id.uuidString < right.id.uuidString
        }
    }

    var searchResults: [Note] {
        let terms = tokens.filter { $0 != "#" }
        let titleQuery = Note.channelName(terms.joined(separator: " "))
        let source = library.notes(in: scope == .trash ? .trash : .all)
        return source.compactMap { note -> (note: Note, rank: Int)? in
            guard note.matches(terms) else { return nil }
            guard !titleQuery.isEmpty else { return (note, 0) }
            let title = Note.normalized(note.displayTitle)
            if title == titleQuery { return (note, 3) }
            if title.hasPrefix(titleQuery) { return (note, 2) }
            if title.contains(titleQuery) { return (note, 1) }
            return (note, 0)
        }
        .sorted {
            if $0.rank != $1.rank { return $0.rank > $1.rank }
            if $0.note.updated != $1.note.updated { return $0.note.updated > $1.note.updated }
            return $0.note.displayTitle.localizedStandardCompare($1.note.displayTitle) == .orderedAscending
        }
        .map(\.note)
    }

    var scopes: [LibraryScope] { [.all] + library.folders.map { .folder($0.id) } }

    var scopeTitle: String {
        switch scope {
        case .all: "All Channels"
        case .pinned: "Pinned"
        case .trash: "Trash"
        case .folder(let id): library.folder(id)?.name ?? "Server"
        case .tag(let tag): tag
        }
    }

    var folderContext: UUID? {
        if case .folder(let id) = scope { return id }
        return nil
    }

    func activate(_ destination: LibraryScope) {
        if let id = journalServerID, destination == .folder(id) { openJournalEntry(); return }
        let before = location
        defer { remember(before) }
        library.flush()
        query = ""
        scope = destination
        let visible = visibleNotes
        if !visible.contains(where: { $0.id == selectedID }) { selectedID = visible.first?.id }
    }

    func open(_ note: Note, focusEditing: Bool = false, recording: Bool = true) {
        let before = location
        defer { if recording { remember(before) } }
        if let day = note.journalDay.flatMap(JournalDay.date) {
            journalDate = day
            if let filter = journalFilter, filter != (note.journalProject ?? JournalProject.personalID) { journalFilter = nil }
        }
        guard selectedID != note.id else {
            if focusEditing && !note.trashed { focus(.editor) }
            return
        }
        library.flush()
        editorRequest = nil
        if let target = focusRequest?.target, [.editor, .title, .reader].contains(target) { focusRequest = nil }
        selectedID = note.id
        if focusEditing && !note.trashed { focus(.editor) }
    }

    func newNote() {
        if inJournal { newJournalEntry(); return }
        guard library.isReady else { return }
        searchPresented = false
        let tags: [String]
        if case .tag(let tag) = scope { tags = [tag] } else { tags = [] }
        let folder = folderContext
        if scope == .trash { scope = .all }
        query = ""
        let note = library.create(folder: folder, tags: tags, pinned: scope == .pinned)
        open(note)
        newEmptyNoteID = note.id
        if mode == .preview { mode = .write }
        focus(.title)
    }

    @discardableResult
    func discardNewEmptyNote(_ note: Note) -> Bool {
        guard note.id == selectedID, note.id == newEmptyNoteID, !note.trashed,
              note.title.isEmpty, note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        library.delete(note)
        if !library.notes.contains(where: { $0.id == note.id }) {
            selectedID = visibleNotes.first?.id
            focus(.list)
        }
        return true
    }

    func focus(_ requested: WorkspaceFocus) {
        if requested == .editor, !canEdit { return }
        if requested == .editor, mode == .preview { mode = .write }
        if requested == .sidebar {
            focusMode = false
            sidebarVisible = true
        }
        if requested == .list { focusMode = false }
        focusRequest = FocusRequest(target: requested)
    }

    func cycleSidebar(_ offset: Int) {
        let order = scopes
        let current = order.firstIndex(of: scope) ?? 0
        let next = min(max(current + offset, 0), order.count - 1)
        activate(order[next])
    }

    func cycleNotes(_ offset: Int) {
        let notes = visibleNotes
        guard !notes.isEmpty else { return }
        let position = notes.firstIndex { $0.id == selectedID } ?? 0
        open(notes[min(max(position + offset, 0), notes.count - 1)])
    }

    func openHighlighted() {
        guard let highlighted = selected ?? visibleNotes.first else { return }
        enter(highlighted)
    }

    func showSearch() {
        guard library.isReady else { return }
        if searchPresented {
            dismissSearch()
            return
        }
        if NSApp.keyWindow?.firstResponder is SourceTextView, canEdit {
            searchReturnFocus = .editor
        } else if let previous = focusRequest?.target, previous != .search {
            searchReturnFocus = previous
        } else {
            searchReturnFocus = focusMode ? .reader : .list
        }
        query = ""
        searchSelection = nil
        searchPresented = true
        focus(.search)
    }

    func dismissSearch(restoreFocus: Bool = true) {
        searchPresented = false
        query = ""
        searchSelection = nil
        if restoreFocus { focus(searchReturnFocus) }
    }

    func cycleSearchResults(_ offset: Int) {
        let results = searchResults
        guard !results.isEmpty else { return }
        let current = results.firstIndex { $0.id == searchSelection } ?? 0
        searchSelection = results[min(max(current + offset, 0), results.count - 1)].id
    }

    func openSearchResult(_ note: Note? = nil) {
        let result: Note?
        if let note {
            result = note
        } else {
            let results = searchResults
            result = results.first { $0.id == searchSelection } ?? results.first
        }
        guard let result else { return }
        dismissSearch(restoreFocus: false)
        let before = location
        defer { remember(before) }
        if !visibleNotes.contains(where: { $0.id == result.id }) || result.journalDay != nil {
            scope = result.trashed ? .trash : (result.folderID.flatMap(library.folder).map { .folder($0.id) } ?? .all)
        }
        enter(result, recording: false)
    }

    private func enter(_ note: Note, recording: Bool = true) {
        open(note, recording: recording)
        if !note.trashed && mode != .preview { focus(.editor) }
        else if !note.body.isEmpty { focus(.reader) }
        else { focus(.list) }
    }

    func format(_ style: MarkdownEdit) {
        guard canEdit else { return }
        focus(.editor)
        editorRequest = EditorRequest(command: style)
    }

    func togglePreview() {
        guard canEdit else { return }
        if mode == .preview { setMode(.write) } else { setMode(.preview) }
    }

    func setMode(_ newMode: EditorMode) {
        guard canEdit, mode != newMode else { return }
        mode = newMode
        if newMode != .preview { focus(.editor) }
        else if selected?.body.isEmpty == false { focus(.reader) }
    }

    func toggleFocusMode() {
        focusMode.toggle()
        if focusMode && mode != .preview && canEdit { focus(.editor) }
    }

    func togglePin() {
        guard let note = selected, !note.trashed else { return }
        let pinned = !note.pinned
        library.change(note, immediate: true) { $0.pinned = pinned }
        flash(pinned ? "Channel pinned" : "Channel unpinned")
        if scope == .pinned && !pinned { selectedID = visibleNotes.first?.id }
    }

    func trashOrRestore() {
        guard let note = selected else { return }
        let trash = !note.trashed
        library.change(note, immediate: true) { $0.trashed = trash }
        selectedID = visibleNotes.first?.id
        flash(trash ? "Moved to Trash" : "Channel restored")
    }

    func duplicate() {
        guard let source = selected, !source.trashed else { return }
        query = ""
        let duplicate = library.create(title: source.displayTitle + " copy", body: source.body,
                                       folder: source.folderID, tags: source.tags, pinned: scope == .pinned,
                                       journalDay: source.journalDay, journalZone: source.journalZone,
                                       journalProject: source.journalProject)
        open(duplicate)
        flash("Channel duplicated")
    }

    func setTags(_ text: String) {
        guard let note = selected, !note.trashed else { return }
        var used = Set<String>()
        let tags = text.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "#"))) }
            .filter { !$0.isEmpty && used.insert(Note.normalized($0)).inserted }
            .map { tag in library.tags.first { Note.normalized($0) == Note.normalized(tag) } ?? tag }
        library.change(note, immediate: true) { $0.tags = tags }
        if case .tag = scope, !visibleNotes.contains(where: { $0.id == selectedID }) {
            selectedID = visibleNotes.first?.id
        }
        flash("Tags updated")
    }

    func move(to folder: UUID?) {
        guard let note = selected, !note.trashed else { return }
        library.change(note, immediate: true) { $0.folderID = folder }
        if case .folder = scope, folder != folderContext { selectedID = visibleNotes.first?.id }
        flash(folder.flatMap(library.folder).map { "Moved to \($0.name)" } ?? "Moved to All Channels")
    }

    func presentFolder(editing id: UUID? = nil) {
        guard library.isReady else { return }
        folderBeingEdited = id
        sheet = .folder
    }

    func finishFolder(name: String, icon: String) {
        if let folder = library.saveFolder(named: name, existing: folderBeingEdited, icon: icon) {
            activate(.folder(folder.id))
            flash(folderBeingEdited == nil ? "Server created" : "Server updated")
        }
    }

    func confirmRemoval(_ removal: Confirmation) {
        switch removal {
        case .deleteNote:
            if let note = selected, note.trashed {
                library.delete(note)
                selectedID = visibleNotes.first?.id
            }
        case .deleteFolder:
            if let id = folderContext {
                library.removeFolder(id)
                activate(.all)
            }
        }
    }

    func importPanel() {
        guard library.isReady else { return }
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.title = "Import Markdown"
        panel.allowedContentTypes = [.plainText, .fieldnoteMarkdown, UTType(filenameExtension: "markdown") ?? .plainText]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK else { return }
            self?.importFiles(panel.urls)
        }
    }

    func importFiles(_ urls: [URL]) {
        guard library.isReady else { return }
        let imported = library.importFiles(urls, folder: folderContext)
        guard let first = imported.first else { return }
        if scope == .trash || scope == .pinned { activate(.all) }
        if case .tag = scope { activate(.all) }
        query = ""
        open(first)
        flash(imported.count == 1 ? "Note imported" : "\(imported.count) notes imported")
    }

    func exportPanel() {
        guard let note = selected, let window = NSApp.keyWindow else { return }
        let panel = NSSavePanel()
        panel.title = "Export Markdown"
        panel.allowedContentTypes = [.fieldnoteMarkdown]
        panel.nameFieldStringValue = note.markdownFilename
        let contents = note.markdownFile
        panel.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let url = panel.url else { return }
            do {
                try contents.write(to: url, atomically: true, encoding: .utf8)
                self?.flash("Markdown exported")
            } catch { self?.library.error = "Export failed. \(error.localizedDescription)" }
        }
    }

    func openJournalEntry(for date: Date = .now) {
        guard library.isReady else { return }
        let namedJournal = library.folders.first { $0.name.caseInsensitiveCompare("Journal") == .orderedSame }
        guard let folder = journalServerID.flatMap(library.folder) ?? namedJournal
                ?? library.saveFolder(named: "Journal", existing: nil, icon: "book.closed.fill") else { return }
        let before = location
        journalServerID = folder.id
        scope = .folder(folder.id)
        query = ""
        journalFilter = nil
        selectJournalDay(date, recording: false)
        if selected == nil { newJournalEntry(recording: false) }
        else { focus(.editor) }
        remember(before)
        persistSettings()
    }

    func setChannelColor(_ color: ChannelColor?, for note: Note) {
        guard channelColors[note.id] != color else { return }
        channelColors[note.id] = color
        persistSettings()
    }

    func copyChannelLink(_ note: Note) {
        copyLibraryLink(label: note.channelTitle, kind: "channel", id: note.id)
    }

    func copyServerLink(_ id: UUID) {
        guard let folder = library.folder(id) else { return }
        copyLibraryLink(label: folder.name, kind: "server", id: id)
    }

    private func copyLibraryLink(label: String, kind: String, id: UUID) {
        let escaped = label.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
            .replacingOccurrences(of: "\n", with: " ")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("[\(escaped)](fieldnote://\(kind)/\(id.uuidString.lowercased()))", forType: .string)
        flash(kind == "channel" ? "Channel link copied" : "Server link copied")
    }

    func showCalendarPicker() {
        calendarReference = nil
        sheet = .calendarEvent
    }

    func showReminderPicker() {
        guard let selected, !selected.trashed else { return }
        reminderNoteID = selected.id
        reminderBook.message = nil
        sheet = .insertReminder
    }

    func showReminder(_ id: UUID) {
        openedReminderID = id
        reminderBook.message = nil
        sheet = .reminderDetails
    }

    func insertReminder(_ reminder: FieldnoteReminder, into noteID: UUID) -> Bool {
        guard let note = library.notes.first(where: { $0.id == noteID }), !note.trashed else { return false }
        appendNoteLink(reminder.markdownLink, to: note)
        return true
    }

    func appendNoteLink(_ link: String, to note: Note) {
        library.change(note, immediate: true) {
            if !$0.body.isEmpty, !$0.body.hasSuffix("\n\n") {
                $0.body += $0.body.hasSuffix("\n") ? "\n" : "\n\n"
            }
            $0.body += link + "\n"
        }
    }

    func openLibraryLink(_ url: URL) {
        if let reference = CalendarEventReference(url: url) {
            calendarReference = reference
            sheet = .calendarEvent
            return
        }
        guard url.scheme == "fieldnote", url.pathComponents.count == 2,
              let id = UUID(uuidString: url.lastPathComponent) else { return }
        switch url.host {
        case "channel":
            guard let note = library.notes.first(where: { $0.id == id }), !note.trashed else {
                flash("Channel is unavailable")
                return
            }
            let before = location
            scope = note.folderID.flatMap(library.folder).map { .folder($0.id) } ?? .all
            open(note, recording: false)
            remember(before)
        case "server":
            guard library.folder(id) != nil else { flash("Server is unavailable"); return }
            activate(.folder(id))
        case "reminder": showReminder(id)
        default: break
        }
    }

    func copyMarkdown() {
        guard let note = selected else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(note.markdownFile, forType: .string)
        flash("Markdown copied")
    }

    func flash(_ message: String, for duration: Duration = .seconds(2.5)) {
        noticeTask?.cancel()
        notice = message
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }
}

extension UTType {
    static let fieldnoteMarkdown = UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText
}

extension Note {
    func itemProvider() -> NSItemProvider {
        let provider = NSItemProvider(object: markdownFile as NSString)
        let filename = markdownFilename
        let contents = markdownFile
        provider.suggestedName = filename
        provider.registerFileRepresentation(forTypeIdentifier: UTType.fieldnoteMarkdown.identifier, fileOptions: [], visibility: .all) { completion in
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let url = directory.appendingPathComponent(filename)
                try contents.write(to: url, atomically: true, encoding: .utf8)
                completion(url, false, nil)
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 120) {
                    try? FileManager.default.removeItem(at: directory)
                }
            } catch { completion(nil, false, error) }
            return nil
        }
        return provider
    }
}

final class MenuAction {
    let enabled: () -> Bool
    let checked: (() -> Bool)?
    let run: () -> Void

    init(enabled: @escaping () -> Bool, checked: (() -> Bool)?, run: @escaping () -> Void) {
        self.enabled = enabled
        self.checked = checked
        self.run = run
    }
}

@main
final class FieldnoteApp: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSWindowDelegate {
    private let workspace = Workspace(library: Library(root: FieldnoteLocation.library))
    private var window: NSWindow?
    private var preparedUpdate: PreparedUpdate?

    static func main() {
        if CommandLine.arguments.dropFirst().first == "--mcp-stdio" { MCPTransport.runBridge() }
        if CommandLine.arguments.dropFirst().first == "--finish-update" {
            PreparedUpdate.finish(arguments: Array(CommandLine.arguments.dropFirst(2)))
        }
        let app = NSApplication.shared
        let delegate = FieldnoteApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !FieldnoteLocation.isTestBuild {
            ReminderNotifications.install()
            NotificationCenter.default.addObserver(self, selector: #selector(calendarStoreDidChange(_:)),
                                                   name: .EKEventStoreChanged, object: nil)
        }
        setUpMenus()
        Task { @MainActor [weak self] in
            guard let self else { return }
            await workspace.prepareLaunchAppearance()
            let appWindow = showMainWindow()
            await workspace.loadLibrary()
            workspace.restoreWindowFrame(appWindow)
            if workspace.library.isReady {
                workspace.updatePreferenceChanged = { [weak self] enabled in self?.scheduleUpdates(enabled) }
                workspace.checkForUpdates = { [weak self] in
                    self?.workspace.updater.checkForUpdate(manual: true) { [weak self] update in
                        guard let self else { update.discard(); return }
                        try await self.install(update)
                    }
                }
                scheduleUpdates(workspace.automaticallyChecksForUpdates)
            }
        }
    }

    @MainActor private func scheduleUpdates(_ enabled: Bool) {
        workspace.updater.scheduleChecks(enabled: enabled) { [weak self] update in
            guard let self else { update.discard(); return }
            try await self.install(update)
        }
    }

    @MainActor private func install(_ update: PreparedUpdate) async throws {
        // AppKit can ignore termination while a sheet is attached, before it consults the delegate.
        while workspace.sheet != nil || workspace.confirmation != nil || window?.attachedSheet != nil ||
                NSApp.modalWindow != nil {
            if workspace.sheet == .settings { workspace.sheet = nil }
            try await Task.sleep(for: .milliseconds(100))
        }
        try Task.checkCancellation()
        preparedUpdate = update
        NSApp.terminate(self)
        if preparedUpdate != nil {
            preparedUpdate = nil
            let message = "Fieldnote couldn’t restart. Check for updates to try again."
            workspace.flash(message)
            throw UpdateError(message)
        }
    }

    private func showMainWindow() -> NSWindow {
        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1250, height: 840)
        let size = NSSize(width: min(1216, screen.width - 32), height: min(800, screen.height - 32))
        let appWindow = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
        appWindow.title = "Fieldnote"
        appWindow.titleVisibility = .hidden
        appWindow.titlebarAppearsTransparent = true
        appWindow.isMovableByWindowBackground = true
        appWindow.isReleasedWhenClosed = false
        appWindow.minSize = NSSize(width: 880, height: 610)
        appWindow.contentView = NSHostingView(rootView: WorkspaceView(workspace: workspace))
        appWindow.center()
        appWindow.delegate = self
        window = appWindow
        appWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return appWindow
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { window?.makeKeyAndOrderFront(nil) }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        workspace.onlineMCP.stop()
        if let window { workspace.storeWindowFrame(window) }
        workspace.library.flush()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        if let window { workspace.storeWindowFrame(window) }
    }

    func windowDidMove(_ notification: Notification) {
        if let window { workspace.storeWindowFrame(window) }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        workspace.cloudSync.foreground(true, library: workspace.library)
        refreshCalendarReminders()
    }

    @objc private func calendarStoreDidChange(_ notification: Notification) {
        refreshCalendarReminders()
    }

    private func refreshCalendarReminders() {
        Task { @MainActor [weak self] in
            guard let self, !FieldnoteLocation.isTestBuild, workspace.library.isReady else { return }
            if workspace.calendars.hasAccess {
                await workspace.reminderBook.load(libraryRoot: workspace.library.root, calendars: workspace.calendars)
            }
            await workspace.reminderBook.refreshGoogle(workspace.googleCalendar, libraryRoot: workspace.library.root)
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        workspace.cloudSync.foreground(false, library: workspace.library)
        workspace.library.flush()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let window { workspace.storeWindowFrame(window) }
        workspace.library.flush()
        if let update = preparedUpdate {
            preparedUpdate = nil
            let message: String
            if workspace.library.hasUnsavedChanges {
                message = "Save your changes before installing the update."
            } else {
                do {
                    try update.handOff()
                    return .terminateNow
                } catch {
                    message = "Fieldnote couldn’t start the update installer."
                }
            }
            update.discard()
            workspace.updater.reportRestartFailure(message)
            workspace.flash(message)
            return .terminateCancel
        }
        guard workspace.library.hasUnsavedChanges else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Some changes could not be saved"
        alert.informativeText = "Keep Fieldnote open to try saving again, or quit and discard unsaved changes."
        alert.addButton(withTitle: "Keep Open")
        alert.addButton(withTitle: "Quit")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        workspace.updater.stopCheck()
        workspace.onlineMCP.stop()
        workspace.stopMCP()
    }

    @objc private func invoke(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? MenuAction, action.enabled() else { return }
        if window?.isVisible == false { window?.makeKeyAndOrderFront(nil) }
        action.run()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let action = item.representedObject as? MenuAction else { return true }
        if let checked = action.checked { item.state = checked() ? .on : .off }
        return action.enabled()
    }

    private func setUpMenus() {
        let main = NSMenu()
        NSApp.mainMenu = main
        let app = submenu("Fieldnote", in: main)
        let file = submenu("File", in: main)
        let edit = submenu("Edit", in: main)
        let format = submenu("Format", in: main)
        let view = submenu("View", in: main)
        let mcp = submenu("MCP", in: main)
        let windowMenu = submenu("Window", in: main)
        let help = submenu("Help", in: main)
        let ws = workspace
        let canEdit = { ws.canEdit }
        let hasSelection = { ws.selected != nil }
        let libraryReady = { ws.library.isReady }

        system("About Fieldnote", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), in: app)
        app.addItem(.separator())
        command("Settings…", ",", in: app, enabled: libraryReady) { ws.showSettings() }
        app.addItem(.separator())
        system("Hide Fieldnote", #selector(NSApplication.hide(_:)), "h", in: app)
        system("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], in: app)
        system("Show All", #selector(NSApplication.unhideAllApplications(_:)), in: app)
        app.addItem(.separator())
        system("Quit Fieldnote", #selector(NSApplication.terminate(_:)), "q", in: app)

        command("New Channel", "n", in: file, enabled: libraryReady) { ws.newNote() }
        command("New Server…", "n", [.command, .shift], in: file, enabled: libraryReady) { ws.presentFolder() }
        let journalMenu = submenu("Journal", in: file)
        command("Open Today’s Entry", "j", [.command, .option], in: journalMenu, enabled: libraryReady) { ws.openJournalEntry() }
        command("Insert Music or Activity…", "i", [.command, .option], in: journalMenu,
                enabled: { ws.canEdit && ws.selected?.journalDay != nil }) { ws.providerPicker = true }
        command("Open Entry by Date…", "", in: journalMenu, enabled: libraryReady) { ws.sheet = .journal }
        command("Reminders…", "", in: file, enabled: libraryReady) {
            ws.reminderBook.message = nil
            ws.sheet = .reminders
        }
        file.addItem(.separator())
        command("Server Settings…", "r", [.command, .option], in: file, enabled: { ws.folderContext != nil }) {
            ws.presentFolder(editing: ws.folderContext)
        }
        command("Copy Server Link", "", in: file, enabled: { ws.folderContext != nil }) {
            if let id = ws.folderContext { ws.copyServerLink(id) }
        }
        command("Delete Server…", "", in: file, enabled: { ws.folderContext != nil }) { ws.confirmation = .deleteFolder }
        file.addItem(.separator())
        command("Import Markdown…", "o", in: file, enabled: libraryReady) { ws.importPanel() }
        command("Link Calendar Event…", "", in: file, enabled: canEdit) { ws.showCalendarPicker() }
        command("Attach Media…", "", in: file, enabled: canEdit) { Task { @MainActor in ws.attachMediaPanel() } }
        command("Export Markdown…", "e", [.command, .shift], in: file, enabled: hasSelection) { ws.exportPanel() }
        command("Show Library in Finder", "", in: file, enabled: libraryReady) {
            NSWorkspace.shared.activateFileViewerSelecting([ws.library.root])
        }
        command("Save Now", "s", in: file, enabled: libraryReady) {
            ws.library.flush()
            if !ws.library.hasUnsavedChanges { ws.flash("Changes saved") }
        }
        file.addItem(.separator())
        command("Duplicate Channel", "d", in: file, enabled: canEdit) { ws.duplicate() }
        command("Pin or Unpin Channel", "p", [.command, .option], in: file, enabled: canEdit) { ws.togglePin() }
        command("Edit Tags…", "t", [.command, .shift], in: file, enabled: canEdit) { ws.sheet = .tags }
        command("Move Channel…", "m", [.command, .shift], in: file, enabled: canEdit) { ws.sheet = .move }
        command("Move to Trash or Restore", "\u{8}", in: file, enabled: hasSelection) { ws.trashOrRestore() }
        command("Delete Permanently…", "", in: file, enabled: { ws.selected?.trashed == true }) { ws.confirmation = .deleteNote }
        file.addItem(.separator())
        system("Close Window", #selector(NSWindow.performClose(_:)), "w", in: file)

        system("Undo", Selector(("undo:")), "z", in: edit)
        system("Redo", Selector(("redo:")), "z", [.command, .shift], in: edit)
        edit.addItem(.separator())
        system("Cut", #selector(NSText.cut(_:)), "x", in: edit)
        system("Copy", #selector(NSText.copy(_:)), "c", in: edit)
        system("Paste", #selector(NSText.paste(_:)), "v", in: edit)
        system("Select All", #selector(NSText.selectAll(_:)), "a", in: edit)
        command("Copy Channel Link", "", in: edit, enabled: canEdit) {
            if let note = ws.selected { ws.copyChannelLink(note) }
        }
        command("Copy Channel as Markdown", "c", [.command, .shift], in: edit, enabled: hasSelection) { ws.copyMarkdown() }
        edit.addItem(.separator())
        command("Search Channels", "f", in: edit, enabled: libraryReady) { ws.showSearch() }
        command("Quick Search", "k", in: edit, enabled: libraryReady) { ws.showSearch() }
        command("Find in Channel", "f", [.command, .option], in: edit, enabled: canEdit) {
            ws.focus(.editor)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                let action = NSMenuItem()
                action.tag = NSTextFinder.Action.showFindInterface.rawValue
                NSApp.sendAction(#selector(NSTextView.performFindPanelAction(_:)), to: nil, from: action)
            }
        }

        for item in MarkdownEdit.allCases {
            let flags: NSEvent.ModifierFlags = item.modifiers.contains(.shift) ? [.command, .shift] : .command
            command(item.rawValue, String(item.key.character), flags, in: format, enabled: canEdit) { ws.format(item) }
        }
        command("Insert Reminder…", "b", [.command, .shift], in: format, enabled: canEdit) { ws.showReminderPicker() }

        command("Back", "[", in: view, enabled: { !ws.backHistory.isEmpty }) { ws.navigate(back: true) }
        command("Forward", "]", in: view, enabled: { !ws.forwardHistory.isEmpty }) { ws.navigate(back: false) }
        view.addItem(.separator())
        command("Focus Servers", "1", in: view) { ws.focus(.sidebar) }
        command("Focus Channel List", "2", in: view) { ws.focus(.list) }
        command("Focus Editor", "3", in: view, enabled: canEdit) { ws.focus(.editor) }
        command("Focus Title", "r", in: view, enabled: canEdit) { ws.focus(.title) }
        command("All Channels", "1", [.command, .shift], in: view) { ws.activate(.all) }
        command("Pinned Channels", "2", [.command, .shift], in: view) { ws.activate(.pinned) }
        command("Trash", "3", [.command, .shift], in: view) { ws.activate(.trash) }
        view.addItem(.separator())
        command("Toggle Markdown Preview", "p", [.command, .shift], in: view, enabled: canEdit) { ws.togglePreview() }
        command("Split Editor and Preview", "p", [.command, .control], in: view, enabled: canEdit) { ws.setMode(.split) }
        command("Live Preview on Left", "l", [.command, .option], in: view, enabled: canEdit) { ws.setMode(.live) }
        command("Toggle Sidebar", "s", [.command, .control], in: view) { ws.sidebarVisible.toggle() }
        command("Toggle Focus Mode", "d", [.command, .shift], in: view) { ws.toggleFocusMode() }
        view.addItem(.separator())
        command("Increase Text Size", "=", in: view) { ws.fontSize = min(22, ws.fontSize + 1) }
        command("Decrease Text Size", "-", in: view) { ws.fontSize = max(12, ws.fontSize - 1) }
        command("Reset Text Size", "0", in: view) { ws.fontSize = 15 }
        let themeMenu = submenu("Theme", in: view)
        for theme in Theme.allCases {
            command(theme.rawValue, "", in: themeMenu) { ws.theme = theme }
        }
        let accentMenu = submenu("True Black Accent", in: view)
        for accent in BlackAccent.allCases {
            command(accent.rawValue, "", in: accentMenu, enabled: { ws.theme == .trueBlack }) {
                ws.blackAccent = accent
            }
        }

        let localMCP = submenu("Local", in: mcp)
        command("Local MCP", "", in: localMCP, enabled: libraryReady, checked: { ws.mcpEnabled }) {
            ws.setMCPEnabled(!ws.mcpEnabled)
        }
        command("Retry Local MCP", "", in: localMCP, enabled: { ws.mcpEnabled && ws.mcpState == .stopped }) {
            ws.startMCP()
        }
        command("Manual Setup…", "", in: localMCP, enabled: { libraryReady() && Bundle.main.executableURL != nil }) {
            ws.showSettings(.manual)
        }
        let agents = submenu("Add to an Agent", in: localMCP)
        for client in MCPClient.allCases {
            command(client.rawValue, "", in: agents, enabled: { ws.mcpState == .running && ws.registeringClient == nil }) {
                ws.showSettings()
                ws.registerMCP(client)
            }
        }
        let onlineMCP = submenu("Temporary Online Session", in: mcp)
        command("Online MCP…", "", in: onlineMCP, enabled: libraryReady) { ws.showSettings(.online) }
        command("Stop Online MCP", "", in: onlineMCP, enabled: {
            ws.onlineMCP.starting || ws.onlineMCP.connection != nil
        }) { ws.onlineMCP.stop() }
        command("Hosted MCP (OAuth)…", "", in: mcp, enabled: libraryReady) { ws.showSettings(.cloudAccount) }

        system("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", in: windowMenu)
        system("Zoom", #selector(NSWindow.performZoom(_:)), in: windowMenu)
        system("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control], in: windowMenu)
        NSApp.windowsMenu = windowMenu
        command("Keyboard Shortcuts", "/", in: help) { ws.sheet = .shortcuts }
    }

    private func submenu(_ name: String, in main: NSMenu) -> NSMenu {
        let item = NSMenuItem()
        let menu = NSMenu(title: name)
        item.title = name
        item.submenu = menu
        main.addItem(item)
        return menu
    }

    private func system(_ title: String, _ selector: Selector, _ key: String = "",
                        _ modifiers: NSEvent.ModifierFlags = .command, in menu: NSMenu) {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        menu.addItem(item)
    }

    private func command(_ title: String, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command,
                         in menu: NSMenu, enabled: @escaping () -> Bool = { true }, checked: (() -> Bool)? = nil,
                         run: @escaping () -> Void) {
        let item = NSMenuItem(title: title, action: #selector(invoke(_:)), keyEquivalent: key)
        item.target = self
        item.keyEquivalentModifierMask = modifiers
        item.representedObject = MenuAction(enabled: enabled, checked: checked, run: run)
        menu.addItem(item)
    }
}
