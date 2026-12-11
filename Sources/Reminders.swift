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

    @MainActor func load(libraryRoot: URL) async {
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
            try await ReminderNotifications.restorePending(reminders)
        } catch is CancellationError {
            return
        } catch {
            message = "Fieldnote couldn’t restore a notification for a saved reminder."
        }
    }

    @MainActor func add(title: String, dueAt: Date, libraryRoot: URL) async -> Bool {
        guard loaded, !busy else { return false }
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, dueAt > Date.now else {
            message = "Choose a time in the future."
            return false
        }
        busy = true
        defer { busy = false }
        let reminder = FieldnoteReminder(title: label, dueAt: dueAt)
        let updated = sorted(reminders + [reminder])
        do {
            try ReminderStore(libraryRoot: libraryRoot).save(updated)
            reminders = updated
        } catch {
            message = "Fieldnote couldn’t save the reminder."
            return false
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
        return true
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

    private enum Schedule: String, CaseIterable, Identifiable {
        case countdown = "Countdown", date = "Date and time"
        var id: Self { self }
    }

    @State private var schedule: Schedule = .countdown
    @State private var title = ""
    @State private var minutes = 15
    @State private var date = Date.now.addingTimeInterval(60 * 60)
    @FocusState private var editingTitle: Bool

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
            Button("Add Reminder") {
                let dueAt = schedule == .countdown ? Date.now.addingTimeInterval(Double(minutes) * 60) : date
                Task {
                    if await book.add(title: title, dueAt: dueAt, libraryRoot: libraryRoot) { title = "" }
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
                                    }
                                    Spacer()
                                    if reminder.dueAt > context.date {
                                        Text(reminder.dueAt, style: .timer)
                                            .monospacedDigit()
                                    } else {
                                        Text("Due").foregroundStyle(palette.muted)
                                    }
                                    Button("Remove") { book.remove(reminder, libraryRoot: libraryRoot) }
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
            await book.load(libraryRoot: libraryRoot)
        }
    }
}
