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
        guard interval > 0 else { return }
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
                        calendarID: String? = nil, calendars: FieldnoteCalendars? = nil) async -> Bool {
        guard loaded, !busy else { return false }
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, dueAt > Date.now else {
            message = "Choose a time in the future."
            return false
        }
        busy = true
        defer { busy = false }
        var reminder = FieldnoteReminder(title: label, dueAt: dueAt)
        let updated = sorted(reminders + [reminder])
        do {
            try ReminderStore(libraryRoot: libraryRoot).save(updated)
            reminders = updated
        } catch {
            message = "Fieldnote couldn’t save the reminder."
            return false
        }
        var exportFailed = false
        if let calendarID, let calendars {
            do {
                let reference = try calendars.export(title: label, dueAt: dueAt, calendarID: calendarID)
                let linked = FieldnoteReminder(title: label, dueAt: dueAt, id: reminder.id, calendarEvent: reference)
                do {
                    let linkedReminders = updated.map { $0.id == linked.id ? linked : $0 }
                    try ReminderStore(libraryRoot: libraryRoot).save(linkedReminders)
                    reminders = linkedReminders
                    reminder = linked
                } catch {
                    calendars.discardNewEvent(reference)
                    throw error
                }
            } catch { exportFailed = true }
        }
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
        if exportFailed { message = "Reminder saved on this Mac. Fieldnote couldn’t sync it to the selected calendar." }
        return true
    }

    @MainActor private func reconcile(calendars: FieldnoteCalendars, libraryRoot: URL) async throws {
        guard calendars.hasAccess else { return }
        var changed: [FieldnoteReminder] = []
        let updated = reminders.map { reminder in
            guard let reference = reminder.calendarEvent, let event = calendars.resolve(reference) else { return reminder }
            let current = FieldnoteReminder(title: event.title ?? reminder.title, dueAt: event.startDate,
                                            id: reminder.id, calendarEvent: calendars.reference(for: event))
            if current != reminder { changed.append(current) }
            return current
        }
        guard !changed.isEmpty else { return }
        let sortedReminders = sorted(updated)
        try ReminderStore(libraryRoot: libraryRoot).save(sortedReminders)
        reminders = sortedReminders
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
            try ReminderStore(libraryRoot: libraryRoot).save(updated)
            reminders = updated
            ReminderNotifications.cancel(reminder)
            message = "Reminder removed."
        } catch {
            message = "Fieldnote couldn’t remove the reminder."
        }
    }

    private func sorted(_ items: [FieldnoteReminder]) -> [FieldnoteReminder] {
        items.sorted { $0.dueAt < $1.dueAt }
    }
}

struct ReminderControls: View {
    let libraryRoot: URL
    let palette: Palette
    let book: ReminderBook
    let calendars: FieldnoteCalendars

    private enum Schedule: String, CaseIterable, Identifiable {
        case countdown = "Countdown", date = "Date and time"
        var id: Self { self }
    }

    @ViewState private var schedule: Schedule = .countdown
    @ViewState private var title = ""
    @ViewState private var minutes = 15
    @ViewState private var date = Date.now.addingTimeInterval(60 * 60)
    @FocusState private var editingTitle: Bool
    @ViewState private var calendarID = ""
    @ViewState private var calendarChoices: [EKCalendar] = []
    @ViewState private var allowed = false
    @ViewState private var authorizing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Reminder name", text: $title).focused($editingTitle)
            Picker("When", selection: $schedule) {
                ForEach(Schedule.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            switch schedule {
            case .countdown:
                Stepper(value: $minutes, in: 1...1440) {
                    Text("In \(minutes.formatted()) min")
                }
                .accessibilityLabel("Countdown minutes")
                .accessibilityValue(minutes.formatted())
            case .date:
                DatePicker("Remind me at", selection: $date, displayedComponents: [.date, .hourAndMinute])
            }
            if allowed {
                Picker("Sync to calendar", selection: $calendarID) {
                    Text("On This Mac Only").tag("")
                    ForEach(calendarChoices, id: \.calendarIdentifier) { calendar in
                        Text(calendars.label(calendar)).tag(calendar.calendarIdentifier)
                    }
                }
                if calendarChoices.isEmpty {
                    Text("Add a writable calendar in System Settings → Internet Accounts.")
                        .font(.caption).foregroundStyle(palette.muted)
                }
            } else {
                Button("Connect Calendar…") {
                    Task {
                        authorizing = true
                        defer { authorizing = false }
                        do {
                            _ = try await calendars.requestAccess()
                            refreshCalendarChoices()
                            if !allowed { book.message = "Allow Fieldnote in System Settings → Privacy & Security → Calendars." }
                        } catch { book.message = error.localizedDescription }
                    }
                }
                .disabled(authorizing)
            }
            Button("Add Reminder") {
                let dueAt = schedule == .countdown ? Date.now.addingTimeInterval(Double(minutes) * 60) : date
                Task {
                    if await book.add(title: title, dueAt: dueAt, libraryRoot: libraryRoot,
                                      calendarID: calendarID.isEmpty ? nil : calendarID, calendars: calendars) {
                        title = ""
                        calendarID = ""
                    }
                }
            }
            .disabled(!book.loaded || book.busy || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if let message = book.message {
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !book.reminders.isEmpty {
                Divider()
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(book.reminders) { reminder in
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(reminder.title).lineLimit(2)
                                        Text(reminder.dueAt.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption)
                                            .foregroundStyle(palette.muted)
                                        if reminder.calendarEvent != nil {
                                            Label("Linked to Calendar", systemImage: "calendar")
                                                .font(.caption).foregroundStyle(palette.muted)
                                        }
                                    }
                                    Spacer()
                                    if reminder.dueAt > context.date {
                                        Text(reminder.dueAt, style: .timer)
                                            .monospacedDigit()
                                    } else {
                                        Text("Due").foregroundStyle(palette.muted)
                                    }
                                    Button(reminder.calendarEvent == nil ? "Remove" : "Remove Local Alert") {
                                        book.remove(reminder, libraryRoot: libraryRoot)
                                    }
                                        .disabled(book.busy)
                                        .accessibilityLabel("Remove \(reminder.title)")
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 190)
                }
            }
        }
        .task {
            editingTitle = true
            refreshCalendarChoices()
            await book.load(libraryRoot: libraryRoot, calendars: calendars)
        }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
            refreshCalendarChoices()
        }
    }

    private func refreshCalendarChoices() {
        allowed = calendars.hasAccess
        calendarChoices = calendars.writableCalendars()
        if !calendarChoices.contains(where: { $0.calendarIdentifier == calendarID }) { calendarID = "" }
    }
}
