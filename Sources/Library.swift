import AppKit
import Observation
import UniformTypeIdentifiers

struct Folder: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String
    var color: Int
    var icon: String?
    var journalMCPCreation: Bool?

    static let icons = [
        ("folder.fill", "Folder"), ("pencil.and.outline", "Studio"), ("house.fill", "Home"),
        ("book.closed.fill", "Book"), ("sparkles", "Sparkles"), ("graduationcap.fill", "Study"),
        ("terminal.fill", "Terminal"), ("gamecontroller.fill", "Games"), ("music.note", "Music"),
        ("camera.fill", "Camera"), ("leaf.fill", "Leaf"), ("globe", "Globe")
    ]
    var symbol: String { icon ?? Self.icons[abs(color % Self.icons.count)].0 }

    init(_ name: String, color: Int, id: UUID = UUID(), icon: String? = nil) {
        self.id = id
        self.name = name
        self.color = color
        self.icon = icon
    }
}

struct NoteRecord: Codable, Sendable {
    var id = UUID()
    var title = ""
    var body = ""
    var folderID: UUID?
    var tags: [String] = []
    var pinned = false
    var trashed = false
    var created = Date()
    var journalDay: String?
    var journalZone: String?
    var journalProject: UUID?
    var journalShared: Bool?
    var journalMCP: Bool?
    var updated = Date()
}

enum LibraryScope: Hashable {
    case all, pinned, trash, folder(UUID), tag(String)
}

enum NoteSort: String, CaseIterable {
    case edited = "Last edited"
    case created = "Date created"
    case title = "Title"
}

@Observable final class Note: Identifiable {
    let id: UUID
    let created: Date
    private(set) var title: String
    private(set) var body: String
    private(set) var folderID: UUID?
    private(set) var tags: [String]
    private(set) var pinned: Bool
    private(set) var trashed: Bool
    private(set) var journalDay: String?
    private(set) var journalZone: String?
    private(set) var journalProject: UUID?
    private(set) var journalShared: Bool?
    private(set) var journalMCP: Bool?
    private(set) var updated: Date
    private(set) var hasJournalContent = false
    private(set) var summary: String
    private var searchRevision = 0
    @ObservationIgnored private var searchIndex: String?

    var displayTitle: String { title.isEmpty ? (journalDay ?? "Untitled") : title }
    var channelTitle: String { "#" + displayTitle }

    static func withoutChannelPrefix(_ name: String) -> String {
        let visible = name.drop(while: \.isWhitespace)
        guard visible.first == "#" else { return name }
        return String(visible.drop(while: { $0 == "#" || $0.isWhitespace }))
    }

    static func channelName(_ value: String, keepingTrailingSeparator: Bool = false) -> String {
        let name = withoutChannelPrefix(value).split(whereSeparator: \.isWhitespace).joined(separator: "-")
        // A typed space is a visible hyphen even before the next word begins.
        if keepingTrailingSeparator, !name.isEmpty, value.last?.isWhitespace == true {
            return name + "-"
        }
        return name
    }
    fileprivate var record: NoteRecord {
        NoteRecord(id: id, title: title, body: body, folderID: folderID, tags: tags, pinned: pinned,
                   trashed: trashed, created: created,
                   journalDay: journalDay, journalZone: journalZone, journalProject: journalProject, journalShared: journalShared, journalMCP: journalMCP, updated: updated)
    }

    init(_ record: NoteRecord, excerpt: String? = nil) {
        id = record.id
        created = record.created
        title = Self.channelName(record.title)
        body = record.body
        folderID = record.folderID
        tags = record.tags
        pinned = record.pinned
        trashed = record.trashed
        journalDay = record.journalDay
        journalZone = record.journalZone
        journalProject = record.journalProject
        journalShared = record.journalShared
        journalMCP = record.journalMCP
        updated = record.updated
        summary = excerpt ?? Self.snippet(record.body)
        hasJournalContent = Self.hasContent(record)
    }

    private static func hasContent(_ record: NoteRecord) -> Bool {
        record.journalDay != nil && ((!record.title.isEmpty && record.title != record.journalDay) ||
            record.body.contains { !$0.isWhitespace })
    }

    @discardableResult
    func update(_ changes: (inout NoteRecord) -> Void) -> Bool {
        var draft = record
        changes(&draft)
        draft.title = Self.channelName(draft.title)
        let textChanged = title != draft.title || body != draft.body
        if textChanged || tags != draft.tags || journalDay != draft.journalDay {
            searchIndex = nil
            searchRevision += 1
        }
        if title != draft.title { title = draft.title }
        if body != draft.body { body = draft.body }
        if tags != draft.tags { tags = draft.tags }
        if folderID != draft.folderID { folderID = draft.folderID }
        if pinned != draft.pinned { pinned = draft.pinned }
        if trashed != draft.trashed { trashed = draft.trashed }
        if journalDay != draft.journalDay { journalDay = draft.journalDay }
        if journalZone != draft.journalZone { journalZone = draft.journalZone }
        if journalProject != draft.journalProject { journalProject = draft.journalProject }
        if journalShared != draft.journalShared { journalShared = draft.journalShared }
        if journalMCP != draft.journalMCP { journalMCP = draft.journalMCP }
        if updated != draft.updated { updated = draft.updated }
        let filled = Self.hasContent(draft)
        if filled != hasJournalContent { hasJournalContent = filled }
        return textChanged
    }

    func touch() { updated = Date() }

    func refreshSummary() {
        let excerpt = Self.snippet(body)
        if excerpt != summary { summary = excerpt }
    }

    func matches(_ terms: [String]) -> Bool {
        guard !terms.isEmpty else { return true }
        _ = searchRevision
        if searchIndex == nil {
            searchIndex = Self.normalized(([displayTitle, body, journalDay ?? ""] + tags).joined(separator: " "))
        }
        let index = searchIndex ?? ""
        return terms.allSatisfy { term in
            if term.hasPrefix("#"), term.count > 1 {
                let name = String(term.dropFirst())
                return Self.normalized(displayTitle).contains(name) ||
                    tags.contains { Self.normalized($0).contains(term.dropFirst()) }
            }
            return index.contains(term)
        }
    }

    func searchSnippet(_ terms: [String]) -> String {
        for line in body.prefix(80_000).split(whereSeparator: \.isNewline) {
            if terms.contains(where: { !$0.hasPrefix("#") && Self.normalized(String(line)).contains($0) }) {
                return Self.snippet(String(line))
            }
        }
        return summary
    }

    static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }

    static func snippet(_ body: String) -> String {
        let lines = body.prefix(8_000).split(whereSeparator: \.isNewline)
        let excerpt = lines.lazy.map { line in
            line.trimmingCharacters(in: CharacterSet(charactersIn: " #>*_`-+\t"))
        }.first { !$0.isEmpty }
        return excerpt.map { String($0.prefix(180)) } ?? "Empty note"
    }

    var markdownFile: String {
        let heading = "# \(displayTitle)"
        return body == heading || body.hasPrefix(heading + "\n") ? body : "\(heading)\n\n\(body)"
    }

    var markdownFilename: String {
        let forbidden = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)
        return String(displayTitle.components(separatedBy: forbidden).joined(separator: "-").prefix(80)) + ".md"
    }
}

@Observable final class Library {
    private(set) var notes: [Note] = []
    private(set) var folders: [Folder] = []
    var error: String?
    private(set) var isLoading = true
    private(set) var isReady = false
    private(set) var cloudReadComplete = false
    private(set) var loadError: String?
    private(set) var settings: LibrarySettings?
    @ObservationIgnored private var pending: [UUID: Note] = [:]
    @ObservationIgnored private var editedNotes: Set<UUID> = []
    @ObservationIgnored private var loadInProgress = false
    @ObservationIgnored private var libraryLock: LibraryLock?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var folderChangesPending = false
    @ObservationIgnored private var settingsChangesPending = false
    @ObservationIgnored private var starterRecords: LibraryStarterRecords?
    @ObservationIgnored var cloudDidWrite: (() -> Void)?
    @ObservationIgnored let root: URL
    @ObservationIgnored private let notesDirectory: URL
    @ObservationIgnored private let encoder = JSONEncoder()

    init(root: URL) {
        self.root = root
        notesDirectory = root.appendingPathComponent("Notes", isDirectory: true)
        encoder.outputFormatting = [.sortedKeys]
    }

    @MainActor func load(migrating legacy: URL?) async {
        guard !isReady, !loadInProgress else { return }
        loadInProgress = true
        isLoading = true
        loadError = nil
        let location = root
        defer {
            loadInProgress = false
            isLoading = false
        }
        do {
            let (lock, snapshot) = try await Task.detached(priority: .userInitiated) {
                let lock = try LibraryLock(root: location)
                let snapshot = try LibraryStorage.load(root: location, legacy: legacy)
                return (lock, snapshot)
            }.value
            libraryLock = lock
            apply(snapshot)
        } catch { showLoadError(error) }
    }

    private func apply(_ snapshot: LibrarySnapshot) {
        folders = snapshot.folders
        notes = snapshot.notes.map { Note($0.record, excerpt: $0.excerpt) }
        settings = snapshot.settings
        error = snapshot.warning
        cloudReadComplete = !snapshot.contentReadFailed
        starterRecords = snapshot.starter
        isReady = true
    }

    private func showLoadError(_ error: Error) {
        loadError = "Fieldnote could not open its library at \(root.path). \(error.localizedDescription)"
    }

    func storeSettings(_ newSettings: LibrarySettings) {
        guard settings != newSettings else { return }
        settings = newSettings
        settingsChangesPending = true
        scheduleSave()
    }

    func folder(_ id: UUID) -> Folder? { folders.first { $0.id == id } }

    var tags: [String] {
        Array(Set(notes.filter { !$0.trashed }.flatMap(\.tags)))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func notes(in scope: LibraryScope) -> [Note] {
        switch scope {
        case .all: notes.filter { !$0.trashed }
        case .pinned: notes.filter { $0.pinned && !$0.trashed }
        case .trash: notes.filter(\.trashed)
        case .folder(let id): notes.filter { !$0.trashed && $0.folderID == id }
        case .tag(let tag): notes.filter { !$0.trashed && $0.tags.contains(tag) }
        }
    }

    @discardableResult
    func create(title: String = "", body: String = "", folder: UUID? = nil, tags: [String] = [], pinned: Bool = false,
                journalDay: String? = nil, journalZone: String? = nil, journalProject: UUID? = nil,
                journalMCP: Bool? = nil) -> Note {
        let note = Note(NoteRecord(title: title, body: body, folderID: folder, tags: tags, pinned: pinned,
                                   journalDay: journalDay, journalZone: journalZone,
                                   journalProject: journalProject, journalMCP: journalMCP))
        notes.append(note)
        enqueue(note, immediate: true)
        return note
    }

    func change(_ note: Note, immediate: Bool = false, _ changes: (inout NoteRecord) -> Void) {
        if note.update(changes) { editedNotes.insert(note.id) }
        enqueue(note, immediate: immediate)
    }

    private func enqueue(_ note: Note, immediate: Bool) {
        pending[note.id] = note
        if immediate { flush(); return }
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    func flush() {
        saveTask?.cancel()
        saveTask = nil
        let changed = pending
        var wroteContent = false
        for (id, note) in changed {
            if editedNotes.remove(id) != nil { note.touch() }
            note.refreshSummary()
            do {
                try save(note.record, to: noteURL(id))
                pending.removeValue(forKey: id)
                wroteContent = true
            } catch {
                self.error = "“\(note.displayTitle)” could not be saved. \(error.localizedDescription)"
            }
        }
        if folderChangesPending {
            do {
                try save(folders, to: root.appendingPathComponent(LibraryStorage.foldersFilename))
                folderChangesPending = false
                wroteContent = true
            } catch {
                self.error = "Servers could not be saved. \(error.localizedDescription)"
            }
        }
        if settingsChangesPending, let settings {
            do {
                try save(settings, to: root.appendingPathComponent(LibraryStorage.settingsFilename))
                settingsChangesPending = false
            } catch {
                self.error = "Settings could not be saved. \(error.localizedDescription)"
            }
        }
        if wroteContent { cloudDidWrite?() }
    }

    var hasUnsavedChanges: Bool { !pending.isEmpty || folderChangesPending || settingsChangesPending }

    @discardableResult
    func saveFolder(named rawName: String, existing: UUID?, icon: String = "folder.fill") -> Folder? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if folders.contains(where: { $0.id != existing && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
            error = "A server named “\(name)” already exists."
            return nil
        }
        let folder: Folder
        if let existing, let index = folders.firstIndex(where: { $0.id == existing }) {
            folders[index].name = name
            folders[index].icon = icon
            folder = folders[index]
        } else {
            folder = Folder(name, color: folders.count % 5, icon: icon)
            folders.append(folder)
        }
        folderChangesPending = true
        flush()
        return folder
    }

    func setJournalCreation(_ enabled: Bool, server: UUID) {
        guard let index = folders.firstIndex(where: { $0.id == server }) else { return }
        folders[index].journalMCPCreation = enabled
        folderChangesPending = true
        flush()
    }

    func removeFolder(_ id: UUID) {
        guard folder(id) != nil else { return }
        do { try markCloudDeletion(id) }
        catch {
            self.error = "The server could not be removed. \(error.localizedDescription)"
            return
        }
        folders.removeAll { $0.id == id }
        for note in notes where note.folderID == id {
            note.update { $0.folderID = nil }
            pending[note.id] = note
        }
        folderChangesPending = true
        flush()
    }

    func delete(_ note: Note) {
        do {
            try markCloudDeletion(note.id)
            let url = noteURL(note.id)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            pending.removeValue(forKey: note.id)
            editedNotes.remove(note.id)
            notes.removeAll { $0.id == note.id }
            cloudDidWrite?()
        } catch {
            self.error = "“\(note.displayTitle)” could not be deleted. \(error.localizedDescription)"
        }
    }

    func importFiles(_ urls: [URL], folder: UUID?) -> [Note] {
        var imported: [Note] = []
        for url in urls {
            let securityAccess = url.startAccessingSecurityScopedResource()
            defer { if securityAccess { url.stopAccessingSecurityScopedResource() } }
            guard ["md", "markdown", "mdown", "mkd", "txt", "text"].contains(url.pathExtension.lowercased()) else {
                error = "Choose a Markdown or plain text file."
                continue
            }
            do {
                let raw = try String(contentsOf: url)
                let contents = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                let lines = contents.split(separator: "\n", omittingEmptySubsequences: false)
                var title = url.deletingPathExtension().lastPathComponent
                var body = contents
                if let line = lines.first, line.hasPrefix("# "), !line.dropFirst(2).trimmingCharacters(in: .whitespaces).isEmpty {
                    title = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                    body = lines.dropFirst().drop(while: { $0.isEmpty }).joined(separator: "\n")
                }
                imported.append(create(title: title, body: body, folder: folder))
            } catch {
                self.error = "“\(url.lastPathComponent)” could not be imported. \(error.localizedDescription)"
            }
        }
        return imported
    }

    private var cloudDeletionsURL: URL { root.appendingPathComponent(".cloud-deletions.json") }

    func cloudDeletions() throws -> Set<UUID> {
        do { return try JSONDecoder().decode(Set<UUID>.self, from: Data(contentsOf: cloudDeletionsURL)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }

    func clearCloudDeletions(_ ids: Set<UUID>) throws {
        let current = try cloudDeletions()
        let remaining = current.subtracting(ids)
        if remaining != current { try save(remaining, to: cloudDeletionsURL) }
    }

    private func markCloudDeletion(_ id: UUID) throws {
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent(CloudJournal.filename).path) else { return }
        var ids = try cloudDeletions()
        if ids.insert(id).inserted { try save(ids, to: cloudDeletionsURL) }
    }

    func cloudRecords() -> [UUID: CloudRecord] {
        var records: [UUID: CloudRecord] = [:]
        for folder in folders {
            records[folder.id] = folder.cloudRecord
        }
        for note in notes where note.journalDay == nil || note.journalShared == true { records[note.id] = note.record.cloudRecord }
        return records
    }

    func cloudStarterRecords() -> [CloudRecord] {
        guard let starterRecords else { return [] }
        return starterRecords.notes.map(\.cloudRecord) + starterRecords.folders.map(\.cloudRecord)
    }

    func applyCloudChanges(_ changes: [CloudIncoming]) throws {
        guard !hasUnsavedChanges else { throw CloudSyncError.localSave }
        var existing = cloudRecords()
        for change in changes {
            // Replay files already written after an interrupted commit and keep any newer local edit.
            guard existing[change.id] == change.before, existing[change.id] != change.after else { continue }
            if notes.contains(where: { $0.id == change.id && $0.journalDay != nil && $0.journalShared != true }) { continue }
            switch change.kind {
            case .channel:
                if let after = change.after {
                    let record = try NoteRecord(cloudRecord: after)
                    try save(record, to: noteURL(record.id))
                    if let note = notes.first(where: { $0.id == record.id }) {
                        note.update { $0 = record }
                        note.refreshSummary()
                    } else {
                        notes.append(Note(record))
                    }
                } else {
                    let url = noteURL(change.id)
                    if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                    notes.removeAll { $0.id == change.id }
                }
            case .server:
                var updated = folders
                if let after = change.after {
                    guard let name = after.fields["name"]?.text, let color = after.fields["color"]?.number else {
                        throw CloudSyncError.invalidResponse
                    }
                    var folder = Folder(name, color: color, id: after.id, icon: after.fields["icon"]?.text)
                    folder.journalMCPCreation = after.fields["journalMCPCreation"]?.flag
                    if let index = updated.firstIndex(where: { $0.id == folder.id }) { updated[index] = folder }
                    else { updated.append(folder) }
                } else {
                    updated.removeAll { $0.id == change.id }
                }
                try save(updated, to: root.appendingPathComponent(LibraryStorage.foldersFilename))
                folders = updated
            }
            existing[change.id] = change.after
        }
    }

    private func noteURL(_ id: UUID) -> URL { notesDirectory.appendingPathComponent(id.uuidString + ".json") }

    private func save<T: Encodable>(_ value: T, to url: URL) throws {
        try encoder.encode(value).write(to: url, options: [.atomic])
    }
}

enum StarterLibrary {
    static func make() -> (folders: [Folder], records: [NoteRecord]) {
        let studio = Folder("Studio", color: 0, icon: "pencil.and.outline")
        let personal = Folder("Personal", color: 1, icon: "house.fill")
        let reading = Folder("Reading", color: 2, icon: "book.closed.fill")
        let now = Date()
        let records = [
            NoteRecord(title: "Welcome to Fieldnote", body: """
            A little space for ideas, lists, and things you want to remember. Each channel is a Markdown document. Group your channels into servers.

            ## Find your way around

            | To | Press |
            | :-- | :-- |
            | Start a new channel | `⌘ N` |
            | Find a channel across servers | `⌘ K` |
            | Go straight to the editor | `⌘ 3` |
            | See changes in Live view | `⌥ ⌘ L` |

            ## Try it out

            - [ ] Open Quick Search with **⌘K** and look for **#Reading log**. Use **↑ / ↓** and **Return**.
            - [ ] Press **⌘3** to edit this note. Try adding a heading with `##`.
            - [ ] Press **⌘N** to make a channel of your own.

            > A good note starts with whatever’s on your mind.
            """, tags: ["getting-started"], pinned: true, created: now, updated: now),
            NoteRecord(title: "Weekly reset", body: """
            A short checklist for ending the week and starting the next one.

            ## Clear the decks
            - [ ] Review loose notes and file what’s useful.
            - [ ] Choose three priorities for next week.
            - [ ] Make time for something enjoyable.

            ## A small win
            Write down one thing that went well.
            """, folderID: personal.id, tags: ["planning"], pinned: true, created: now, updated: now.addingTimeInterval(-3600)),
            NoteRecord(title: "Ideas for a quieter desk", body: """
            Keep the things I reach for within arm’s reach.

            - A small tray for objects that need a home.
            - A warm lamp beside the notebook.
            - One clear corner for sketching.
            """, folderID: studio.id, tags: ["ideas"], created: now, updated: now.addingTimeInterval(-7200)),
            NoteRecord(title: "Reading log", body: """
            Books, essays, and passages worth coming back to.

            ## Next up
            - [ ] Find an essay on creative habits.
            - [ ] Revisit the notes I made last month.

            ## Margins
            Use this section for a sentence or question from each reading.
            """, folderID: reading.id, tags: ["ideas"], created: now, updated: now.addingTimeInterval(-84000)),
            NoteRecord(title: "Weekend plans", body: """
            Leave a little room for improvising.

            1. Pick somewhere to walk.
            2. Bring a notebook.
            3. Try a new café.
            """, folderID: personal.id, tags: ["planning"], created: now, updated: now.addingTimeInterval(-172000)),
            NoteRecord(title: "Things to make", body: """
            A running list of small projects for a rainy afternoon.

            - A one-page zine
            - A photo map of the neighborhood
            - A tiny shelf
            """, folderID: studio.id, tags: ["ideas"], created: now, updated: now.addingTimeInterval(-245000))
        ]
        return ([studio, personal, reading], records)
    }
}


private extension Folder {
    var cloudRecord: CloudRecord {
        var fields: CloudFields = [
            "name": .text(name), "color": .number(color), "icon": icon.map(CloudField.text) ?? .null
        ]
        if let journalMCPCreation { fields["journalMCPCreation"] = .flag(journalMCPCreation) }
        return CloudRecord(kind: .server, id: id, fields: fields)
    }
}

private extension NoteRecord {
    var cloudRecord: CloudRecord {
        let dates = ISO8601DateFormatter()
        dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var fields: CloudFields = [
            "title": .text(title), "body": .text(body), "folderID": folderID.map { .text($0.uuidString.lowercased()) } ?? .null,
            "tags": .strings(tags), "pinned": .flag(pinned), "trashed": .flag(trashed),
            "created": .text(dates.string(from: created)), "updated": .text(dates.string(from: updated))
        ]
        if let journalDay {
            fields["journalDay"] = .text(journalDay)
            fields["journalZone"] = .text(journalZone ?? "UTC")
            fields["journalProject"] = journalProject.map { .text($0.uuidString.lowercased()) } ?? .null
            fields["journalMCP"] = .flag(journalMCP == true)
        }
        return CloudRecord(kind: .channel, id: id, fields: fields)
    }

    init(cloudRecord: CloudRecord) throws {
        let fields = cloudRecord.fields
        let dates = ISO8601DateFormatter()
        dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func parse(_ field: String) -> Date? {
            guard let value = fields[field]?.text else { return nil }
            return dates.date(from: value) ?? ISO8601DateFormatter().date(from: value)
        }
        guard let title = fields["title"]?.text, let body = fields["body"]?.text,
              let tags = fields["tags"]?.strings, let pinned = fields["pinned"]?.flag,
              let trashed = fields["trashed"]?.flag, let created = parse("created"), let updated = parse("updated") else {
            throw CloudSyncError.invalidResponse
        }
        let folderID = fields["folderID"]?.text.flatMap(UUID.init(uuidString:))
        if fields["folderID"] != .null, folderID == nil { throw CloudSyncError.invalidResponse }
        self.init(id: cloudRecord.id, title: title, body: body, folderID: folderID, tags: tags,
                  pinned: pinned, trashed: trashed, created: created, updated: updated)
        if let day = fields["journalDay"]?.text {
            journalDay = day
            journalZone = fields["journalZone"]?.text
            journalProject = fields["journalProject"]?.text.flatMap(UUID.init(uuidString:))
            journalShared = true
            journalMCP = fields["journalMCP"]?.flag == true
        }
    }
}
