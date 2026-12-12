import EventKit
import SwiftUI

@MainActor final class FieldnoteCalendars {
    private lazy var store = EKEventStore()

    var hasAccess: Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        return status == .fullAccess
    }

    func requestAccess() async throws -> Bool {
        if hasAccess { return true }
        return try await store.requestFullAccessToEvents()
    }

    func writableCalendars() -> [EKCalendar] {
        guard hasAccess else { return [] }
        return store.calendars(for: .event).filter(\.allowsContentModifications)
            .sorted { label($0).localizedStandardCompare(label($1)) == .orderedAscending }
    }

    func label(_ calendar: EKCalendar) -> String { "\(calendar.title) · \(calendar.source.title)" }

    func events(starting day: Date) -> [EKEvent] {
        guard hasAccess else { return [] }
        let start = Calendar.current.startOfDay(for: day)
        guard let end = Calendar.current.date(byAdding: .day, value: 31, to: start) else { return [] }
        return store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .sorted { $0.startDate < $1.startDate }
    }

    func reference(for event: EKEvent) -> CalendarEventReference {
        CalendarEventReference(identifier: event.eventIdentifier,
                               externalIdentifier: event.calendarItemExternalIdentifier, start: event.startDate)
    }

    func resolve(_ reference: CalendarEventReference) -> EKEvent? {
        guard reference.googleCalendarID == nil, hasAccess else { return nil }
        if let direct = store.event(withIdentifier: reference.identifier) {
            if !direct.hasRecurrenceRules || direct.startDate == reference.start { return direct }
        }
        guard let external = reference.externalIdentifier, !external.isEmpty else { return nil }
        let matches = store.calendarItems(withExternalIdentifier: external).compactMap { $0 as? EKEvent }
        let exact = matches.filter { $0.startDate == reference.start }
        if exact.count == 1 { return exact[0] }
        if matches.count == 1, !matches[0].hasRecurrenceRules { return matches[0] }
        // A recurring series usually resolves to its first occurrence via external ID.
        let range = reference.start.addingTimeInterval(-1)...reference.start.addingTimeInterval(1)
        let aroundStart = store.predicateForEvents(withStart: range.lowerBound, end: range.upperBound,
                                                   calendars: nil)
        let instances = store.events(matching: aroundStart).filter {
            $0.calendarItemExternalIdentifier == external && $0.startDate == reference.start
        }
        return instances.count == 1 ? instances[0] : nil
    }

    func export(title: String, dueAt: Date, calendarID: String) throws -> CalendarEventReference {
        guard hasAccess, let calendar = store.calendar(withIdentifier: calendarID),
              calendar.allowsContentModifications else { throw CalendarAccessError.calendarUnavailable }
        let event = EKEvent(eventStore: store)
        event.calendar = calendar
        event.title = title
        event.startDate = dueAt
        event.endDate = dueAt.addingTimeInterval(15 * 60)
        try store.save(event, span: .thisEvent)
        return reference(for: event)
    }

    func discardNewEvent(_ reference: CalendarEventReference) {
        guard let exact = store.event(withIdentifier: reference.identifier) else { return }
        try? store.remove(exact, span: .thisEvent)
    }

    private enum CalendarAccessError: LocalizedError {
        case calendarUnavailable
        var errorDescription: String? { "Choose a writable calendar in a connected account." }
    }
}
