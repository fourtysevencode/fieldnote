import Foundation

struct JournalProject: Codable, Equatable, Identifiable, Sendable {
    static let personalID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    var id = UUID()
    var name: String
    var icon: String
    var color: Int
    var archived = false
}

enum JournalDay {
    // Keep a civil day stable even when the writer changes time zones.
    static func key(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    static func date(_ key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, key.count == 10, (1...9999).contains(parts[0]),
              (1...12).contains(parts[1]), (1...31).contains(parts[2]),
              let result = Calendar(identifier: .gregorian).date(from:
                DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)),
              self.key(result) == key else { return nil }
        return result
    }
}

struct WorkspaceLocation: Equatable {
    let scope: LibraryScope
    let id: UUID?
    let day: String?
    let filter: UUID?
}

extension Workspace {
    var location: WorkspaceLocation {
        WorkspaceLocation(scope: scope, id: selectedID, day: inJournal ? JournalDay.key(journalDate) : nil,
                          filter: inJournal ? journalFilter : nil)
    }

    func remember(_ before: WorkspaceLocation) {
        guard before != location else { return }
        if backHistory.last != before { backHistory.append(before) }
        if backHistory.count > 100 { backHistory.removeFirst() }
        forwardHistory.removeAll()
    }

    func navigate(back: Bool) {
        library.flush()
        while let target = back ? backHistory.popLast() : forwardHistory.popLast() {
            if case let .folder(id) = target.scope, library.folder(id) == nil { continue }
            if let id = target.id, !library.notes(in: target.scope).contains(where: { $0.id == id }) { continue }
            guard target != location else { continue }
            if back { forwardHistory.append(location) } else { backHistory.append(location) }
            query = ""
            editorRequest = nil
            focusRequest = nil
            scope = target.scope
            journalFilter = target.filter
            if let date = target.day.flatMap(JournalDay.date) { journalDate = date }
            selectedID = target.id
            return
        }
    }

    var inJournal: Bool { folderContext != nil && folderContext == journalServerID }

    var journalEntries: [Note] {
        guard let server = journalServerID else { return [] }
        return library.notes.filter {
            $0.folderID == server && !$0.trashed &&
            (journalFilter == nil || ($0.journalProject ?? JournalProject.personalID) == journalFilter)
        }.sorted {
            let left = $0.journalDay ?? "", right = $1.journalDay ?? ""
            return left == right ? $0.created > $1.created : left > right
        }
    }

    func assignJournal(_ note: Note, to project: UUID?) {
        guard note.journalDay != nil, !note.trashed else { return }
        library.change(note, immediate: true) { $0.journalProject = project == JournalProject.personalID ? nil : project }
        if journalFilter != nil { journalFilter = project ?? JournalProject.personalID }
    }

    func filterJournal(_ id: UUID?) {
        let before = location
        journalFilter = id
        selectJournalDay(journalDate, recording: false)
        remember(before)
    }

    func selectJournalDay(_ date: Date, recording: Bool = true) {
        let before = location
        library.flush()
        journalDate = date
        let day = JournalDay.key(date)
        let note = journalEntries.first { $0.journalDay == day }
        if let note { open(note, recording: false) }
        else { selectedID = nil; editorRequest = nil }
        if recording { remember(before) }
    }

    func newJournalEntry(recording: Bool = true) {
        guard inJournal, let id = journalServerID, library.folder(id) != nil else { return }
        let before = location
        let project = journalProjects.first { $0.id == journalFilter && !$0.archived }
        if project == nil && journalFilter != nil { journalFilter = JournalProject.personalID }
        let note = library.create(folder: id, journalDay: JournalDay.key(journalDate),
                                  journalZone: TimeZone.current.identifier, journalProject: project?.id)
        open(note, focusEditing: true, recording: false)
        newEmptyNoteID = note.id
        if recording { remember(before) }
    }
}
