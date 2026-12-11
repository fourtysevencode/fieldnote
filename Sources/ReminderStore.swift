import Foundation

struct FieldnoteReminder: Codable, Identifiable, Sendable, Equatable {
    let id: UUID
    let title: String
    let dueAt: Date

    init(title: String, dueAt: Date, id: UUID = UUID()) {
        self.id = id
        self.title = title
        self.dueAt = dueAt
    }
}

struct ReminderStore {
    private let url: URL

    init(libraryRoot: URL) {
        url = libraryRoot.appendingPathComponent(".fieldnote-reminders.json")
    }

    func load() throws -> [FieldnoteReminder] {
        do {
            return try JSONDecoder().decode([FieldnoteReminder].self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
    }

    func save(_ reminders: [FieldnoteReminder]) throws {
        try JSONEncoder().encode(reminders).write(to: url, options: .atomic)
    }
}
