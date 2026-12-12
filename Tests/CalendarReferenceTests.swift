import Foundation

@main struct CalendarReferenceTests {
    static func main() throws {
        let event = CalendarEventReference(identifier: "calendar:id !/", externalIdentifier: "uid+☕@example.org",
                                          start: Date(timeIntervalSince1970: 1_789_000_000))
        let url = try require(event.url)
        precondition(CalendarEventReference(url: url) == event)
        precondition(CalendarEventReference(url: URL(string: "fieldnote://calendar/event?id=x&start=nan")!) == nil)
        precondition(CalendarEventReference(url: URL(string: "fieldnote://server/x")!) == nil)
        let link = try require(event.markdown(title: "Team [kickoff]"))
        precondition(link.hasPrefix("[Team \\[kickoff\\]"))
        precondition(link.contains(url.absoluteString))
        let google = CalendarEventReference(identifier: "recurring-event_123", externalIdentifier: nil, start: event.start,
                                            googleCalendarID: "group+test@group.calendar.google.com")
        let googleURL = try require(google.url)
        precondition(CalendarEventReference(url: googleURL) == google)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReminderStore(libraryRoot: root)
        let empty = try store.load()
        precondition(empty.isEmpty)

        let old = Data(#"[{"id":"C78C1D10-797B-4E8C-8CB0-209B21E29DC3","title":"Local only","dueAt":0}]"#.utf8)
        try old.write(to: root.appendingPathComponent(".fieldnote-reminders.json"))
        let legacy = try store.load()
        precondition(legacy.first?.calendarEvent == nil)
        precondition(legacy.first?.completedAt == nil)
        var linked = FieldnoteReminder(title: "Team [kickoff]\nwith notes", dueAt: event.start, calendarEvent: event)
        precondition(linked.markdownLink == "[Reminder · Team \\[kickoff\\] with notes](fieldnote://reminder/\(linked.id.uuidString.lowercased()))")
        linked.completedAt = event.start.addingTimeInterval(-120)
        try store.save(legacy + [linked])
        let saved = try store.load()
        precondition(saved == legacy + [linked])
        print("Passed calendar links, invalid references, and legacy and linked reminder persistence.")
    }

    private static func require<T>(_ value: T?) throws -> T {
        guard let value else { throw CocoaError(.fileReadCorruptFile) }
        return value
    }
}
