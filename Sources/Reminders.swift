import EventKit
import Observation
import SwiftUI
import UserNotifications

private extension FieldnoteReminder {
    var notificationID: String { "fieldnote.reminder." + id.uuidString }
}

final class ReminderNotifications: NSObject, UNUserNotificationCenterDelegate {
    private static let presentation = ReminderNotifications()

    @MainActor static func install() {
        UNUserNotificationCenter.current().delegate = presentation
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    static func authorized(asking: Bool) async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional: return true
        case .notDetermined:
            return asking ? try await center.requestAuthorization(options: [.alert, .sound]) : false
        default: return false
        }
    }

    static func schedule(_ reminder: FieldnoteReminder) async throws {
        let interval = reminder.dueAt.timeIntervalSinceNow
        guard reminder.completedAt == nil, interval > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = "Fieldnote Reminder"
        content.body = reminder.title
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, interval), repeats: false)
        try await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: reminder.notificationID, content: content, trigger: trigger)
        )
    }

    static func restorePending(_ reminders: [FieldnoteReminder]) async throws {
        guard try await authorized(asking: false) else { return }
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
        let scheduled = Set(pending.map(\.identifier))
        for reminder in reminders where reminder.completedAt != nil && scheduled.contains(reminder.notificationID) {
            cancel(reminder)
        }
        for reminder in reminders where reminder.dueAt > Date.now && !scheduled.contains(reminder.notificationID) {
            try Task.checkCancellation()
            try await schedule(reminder)
        }
    }

    static func cancel(_ reminder: FieldnoteReminder) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [reminder.notificationID])
        center.removeDeliveredNotifications(withIdentifiers: [reminder.notificationID])
    }
}

@Observable final class ReminderBook {
    private(set) var reminders: [FieldnoteReminder] = []
    private(set) var loaded = false
    private(set) var busy = false
    var message: String?

    @MainActor func load(libraryRoot: URL, calendars: FieldnoteCalendars? = nil) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            reminders = sorted(try ReminderStore(libraryRoot: libraryRoot).load())
            loaded = true
        } catch {
            loaded = false
            message = "Fieldnote couldn’t open the reminders for this library."
            return
        }
        do {
            if let calendars { try await reconcile(calendars: calendars, libraryRoot: libraryRoot) }
            try await ReminderNotifications.restorePending(reminders)
        } catch is CancellationError {
            return
        } catch {
            message = "Fieldnote couldn’t restore a notification for a saved reminder."
        }
    }

    @MainActor func add(title: String, dueAt: Date, libraryRoot: URL,
                        calendarID: String? = nil, calendars: FieldnoteCalendars? = nil,
                        event: CalendarEventReference? = nil) async -> FieldnoteReminder? {
        guard loaded, !busy else { return nil }
        if let event, let existing = reminders.first(where: { $0.calendarEvent == event }) {
            message = "This event already has a Fieldnote reminder."
            return existing
        }
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, dueAt > Date.now else {
            message = "Choose a time in the future."
            return nil
        }
        busy = true
        defer { busy = false }
        var reminder = FieldnoteReminder(title: label, dueAt: dueAt, calendarEvent: event)
        do {
            try save(reminders + [reminder], libraryRoot: libraryRoot)
        } catch {
            message = "Fieldnote couldn’t save the reminder."
            return nil
        }
        var exportFailed = false
        if event == nil, let calendarID, let calendars {
            do {
                reminder = try export(reminder, to: calendarID, calendars: calendars, libraryRoot: libraryRoot)
            } catch { exportFailed = true }
        }
        await scheduleAlert(reminder)
        if exportFailed { message = "Reminder saved on this Mac. Fieldnote couldn’t upload it to the selected calendar." }
        return reminder
    }

    @MainActor func upload(_ reminder: FieldnoteReminder, to calendarID: String,
                           calendars: FieldnoteCalendars, libraryRoot: URL) {
        guard loaded, !busy, let current = reminders.first(where: { $0.id == reminder.id }),
              current.calendarEvent == nil, current.completedAt == nil, current.dueAt > Date.now else { return }
        do {
            _ = try export(current, to: calendarID, calendars: calendars, libraryRoot: libraryRoot)
            message = "Reminder uploaded to Calendar."
        } catch {
            message = "Fieldnote couldn’t upload this reminder to the selected calendar."
        }
    }

    @MainActor func toggleCompleted(_ reminder: FieldnoteReminder, libraryRoot: URL) async {
        guard loaded, !busy, var current = reminders.first(where: { $0.id == reminder.id }) else { return }
        busy = true
        defer { busy = false }
        current.completedAt = current.completedAt == nil ? Date.now : nil
        do {
            try replace(current, libraryRoot: libraryRoot)
        } catch {
            message = "Fieldnote couldn’t save this change."
            return
        }
        if current.completedAt != nil {
            ReminderNotifications.cancel(current)
            message = "Reminder completed on this Mac."
        } else if current.dueAt > Date.now {
            await scheduleAlert(current)
        } else {
            message = "Reminder reopened. Its scheduled time has passed."
        }
    }

    @MainActor private func export(_ reminder: FieldnoteReminder, to calendarID: String,
                                   calendars: FieldnoteCalendars, libraryRoot: URL) throws -> FieldnoteReminder {
        let reference = try calendars.export(title: reminder.title, dueAt: reminder.dueAt, calendarID: calendarID)
        var linked = reminder
        linked.calendarEvent = reference
        do {
            try replace(linked, libraryRoot: libraryRoot)
            return linked
        } catch {
            calendars.discardNewEvent(reference)
            throw error
        }
    }

    @MainActor private func scheduleAlert(_ reminder: FieldnoteReminder) async {
        do {
            if try await ReminderNotifications.authorized(asking: true) {
                try await ReminderNotifications.schedule(reminder)
                message = reminder.dueAt > Date.now
                    ? "Reminder scheduled."
                    : "Reminder saved. It became due before alerts were enabled."
            } else {
                message = "Reminder saved. Enable Fieldnote notifications in System Settings to receive an alert."
            }
        } catch {
            message = "Reminder saved. Fieldnote couldn’t schedule its notification."
        }
    }

    @MainActor private func reconcile(calendars: FieldnoteCalendars, libraryRoot: URL) async throws {
        guard calendars.hasAccess else { return }
        var changed: [FieldnoteReminder] = []
        let updated = reminders.map { reminder in
            guard let reference = reminder.calendarEvent, let event = calendars.resolve(reference) else { return reminder }
            var current = reminder
            current.title = event.title ?? reminder.title
            current.dueAt = event.startDate
            current.calendarEvent = calendars.reference(for: event)
            if current != reminder { changed.append(current) }
            return current
        }
        guard !changed.isEmpty else { return }
        try save(updated, libraryRoot: libraryRoot)
        changed.forEach(ReminderNotifications.cancel)
        let authorized = try await ReminderNotifications.authorized(asking: false)
        if authorized {
            for reminder in changed { try await ReminderNotifications.schedule(reminder) }
        }
    }

    @MainActor func remove(_ reminder: FieldnoteReminder, libraryRoot: URL) {
        guard loaded, !busy else { return }
        do {
            let updated = reminders.filter { $0.id != reminder.id }
            try save(updated, libraryRoot: libraryRoot)
            ReminderNotifications.cancel(reminder)
            message = "Reminder removed."
        } catch {
            message = "Fieldnote couldn’t remove the reminder."
        }
    }

    private func replace(_ reminder: FieldnoteReminder, libraryRoot: URL) throws {
        try save(reminders.map { $0.id == reminder.id ? reminder : $0 }, libraryRoot: libraryRoot)
    }

    private func save(_ reminders: [FieldnoteReminder], libraryRoot: URL) throws {
        let updated = sorted(reminders)
        try ReminderStore(libraryRoot: libraryRoot).save(updated)
        self.reminders = updated
    }

    private func sorted(_ items: [FieldnoteReminder]) -> [FieldnoteReminder] {
        items.sorted { $0.dueAt < $1.dueAt }
    }
}
