import EventKit
import SwiftUI

struct ReminderControls: View {
    let workspace: Workspace
    let palette: Palette
    var noteID: UUID?
    @ViewState private var source: Source = .new
    @Environment(\.dismiss) private var dismiss

    private enum Source: String {
        case new = "New", calendar = "From Calendar", saved = "Saved"
    }

    private var book: ReminderBook { workspace.reminderBook }
    private var root: URL { workspace.library.root }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Reminder source", selection: $source) {
                Text(Source.new.rawValue).tag(Source.new)
                Text(Source.calendar.rawValue).tag(Source.calendar)
                Text(Source.saved.rawValue).tag(Source.saved)
            }
            .pickerStyle(.segmented)
            .disabled(book.busy)
            switch source {
            case .new:
                NewReminderForm(workspace: workspace, palette: palette, inserting: noteID != nil) { reminder in
                    if noteID == nil { source = .saved }
                    else { insert(reminder, message: book.message) }
                }
            case .calendar:
                CalendarEventPicker(workspace: workspace, palette: palette, reference: nil, importingReminder: true) { event in
                    let reference = workspace.calendars.reference(for: event)
                    let title = event.title ?? "Calendar Event"
                    Task {
                        if let reminder = await book.add(title: title, dueAt: reference.start, libraryRoot: root, event: reference) {
                            if noteID == nil { source = .saved }
                            else { insert(reminder, message: book.message) }
                        }
                    }
                }
            case .saved:
                savedReminders
            }
            ReminderMessage(text: book.message, palette: palette)
        }
        .task { await book.load(libraryRoot: root, calendars: workspace.calendars) }
    }

    private var savedReminders: some View {
        Group {
            if book.reminders.isEmpty {
                Text("No saved reminders.").foregroundStyle(palette.muted)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(book.reminders) { reminder in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(reminder.title).lineLimit(2)
                                    Text(reminder.dueAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(palette.muted)
                                }
                                Spacer(minLength: 8)
                                ReminderStatus(reminder: reminder, palette: palette)
                                if noteID == nil {
                                    Button("Details…") { workspace.showReminder(reminder.id) }
                                        .accessibilityLabel("Details for \(reminder.title)")
                                } else {
                                    Button("Insert") { insert(reminder) }
                                        .accessibilityLabel("Insert \(reminder.title)")
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 240)
                .disabled(book.busy)
            }
        }
    }

    private func insert(_ reminder: FieldnoteReminder, message: String? = nil) {
        guard let noteID, workspace.insertReminder(reminder, into: noteID) else {
            book.message = "The channel is unavailable. The reminder is still saved."
            return
        }
        dismiss()
        workspace.flash(message ?? "Reminder inserted", for: .seconds(5))
    }
}

private struct NewReminderForm: View {
    let workspace: Workspace
    let palette: Palette
    let inserting: Bool
    let onSaved: (FieldnoteReminder) -> Void

    private enum Schedule: String, CaseIterable, Identifiable {
        case countdown = "Countdown", date = "Date and time"
        var id: Self { self }
    }

    @ViewState private var schedule: Schedule = .countdown
    @ViewState private var title = ""
    @ViewState private var minutes = 15
    @ViewState private var date = Date.now.addingTimeInterval(60 * 60)
    @ViewState private var calendarID = ""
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
                Stepper("In \(minutes.formatted()) min", value: $minutes, in: 1...1440)
                    .accessibilityLabel("Countdown minutes")
                    .accessibilityValue(minutes.formatted())
            case .date:
                DatePicker("Remind me at", selection: $date, displayedComponents: [.date, .hourAndMinute])
            }
            CalendarDestinationPicker(calendars: workspace.calendars, palette: palette, calendarID: $calendarID)
            Button(inserting ? "Create and Insert" : "Add Reminder") {
                let dueAt = schedule == .countdown ? Date.now.addingTimeInterval(Double(minutes) * 60) : date
                let book = workspace.reminderBook
                Task {
                    if let reminder = await book.add(title: title, dueAt: dueAt, libraryRoot: workspace.library.root,
                                                     calendarID: calendarID.isEmpty ? nil : calendarID,
                                                     calendars: workspace.calendars) {
                        onSaved(reminder)
                    }
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!workspace.reminderBook.loaded || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .disabled(workspace.reminderBook.busy)
        .onAppear { editingTitle = true }
    }
}

struct ReminderDetails: View {
    let workspace: Workspace
    let palette: Palette
    let id: UUID?
    @ViewState private var calendarID = ""
    @ViewState private var confirmingRemoval = false
    @Environment(\.dismiss) private var dismiss

    private var book: ReminderBook { workspace.reminderBook }
    private var root: URL { workspace.library.root }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let reminder = book.reminders.first(where: { $0.id == id }) {
                Text(reminder.title).font(.headline).textSelection(.enabled)
                HStack {
                    Text(reminder.dueAt.formatted(date: .complete, time: .shortened))
                    Spacer()
                    ReminderStatus(reminder: reminder, palette: palette)
                }
                if reminder.calendarEvent != nil {
                    Label("Linked to Calendar", systemImage: "calendar").foregroundStyle(palette.muted)
                } else if reminder.completedAt == nil, reminder.dueAt > Date.now {
                    CalendarDestinationPicker(calendars: workspace.calendars, palette: palette, calendarID: $calendarID)
                    if !calendarID.isEmpty {
                        Button("Upload to Calendar") {
                            book.upload(reminder, to: calendarID, calendars: workspace.calendars, libraryRoot: root)
                        }
                    }
                }
                HStack {
                    Button(reminder.completedAt == nil ? "Mark Complete" : "Reopen Reminder") {
                        Task { await book.toggleCompleted(reminder, libraryRoot: root) }
                    }
                    Spacer()
                    Button("Remove Reminder…", role: .destructive) { confirmingRemoval = true }
                }
                .alert("Remove this reminder?", isPresented: $confirmingRemoval) {
                    Button("Cancel", role: .cancel) {}
                    Button("Remove", role: .destructive) {
                        book.remove(reminder, libraryRoot: root)
                        if !book.reminders.contains(where: { $0.id == reminder.id }) { dismiss() }
                    }
                } message: {
                    Text("Links in notes will remain. Any linked calendar event will stay in your calendar.")
                }
            } else if book.busy {
                ProgressView()
            } else {
                Text("This reminder is unavailable in this library.").foregroundStyle(palette.muted)
            }
            ReminderMessage(text: book.message, palette: palette)
        }
        .disabled(book.busy)
        .task { if !book.loaded { await book.load(libraryRoot: root, calendars: workspace.calendars) } }
    }
}

private struct ReminderStatus: View {
    let reminder: FieldnoteReminder
    let palette: Palette

    var body: some View {
        if reminder.completedAt != nil {
            Label("Completed", systemImage: "checkmark").font(.caption).foregroundStyle(palette.muted)
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if reminder.dueAt > context.date {
                    Text(reminder.dueAt, style: .timer).monospacedDigit()
                } else {
                    Text("Due").foregroundStyle(palette.muted)
                }
            }
        }
    }
}

private struct ReminderMessage: View {
    let text: String?
    let palette: Palette

    var body: some View {
        if let text {
            Text(text).font(.caption).foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct CalendarDestinationPicker: View {
    let calendars: FieldnoteCalendars
    let palette: Palette
    @Binding var calendarID: String
    @ViewState private var calendarChoices: [EKCalendar] = []
    @ViewState private var allowed = false
    @ViewState private var authorizing = false
    @ViewState private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if allowed {
                Picker("Sync to calendar", selection: $calendarID) {
                    Text("On This Mac Only").tag("")
                    ForEach(calendarChoices, id: \.calendarIdentifier) { calendar in
                        Text(calendars.label(calendar)).tag(calendar.calendarIdentifier)
                    }
                }
                if calendarChoices.isEmpty {
                    ReminderMessage(text: "Add a writable calendar in System Settings → Internet Accounts.", palette: palette)
                }
            } else {
                Button("Connect Calendar…") {
                    Task {
                        authorizing = true
                        defer { authorizing = false }
                        do {
                            let granted = try await calendars.requestAccess()
                            message = granted ? nil : "Allow Fieldnote in System Settings → Privacy & Security → Calendars."
                            refresh()
                        } catch { message = error.localizedDescription }
                    }
                }
                .disabled(authorizing)
            }
            ReminderMessage(text: message, palette: palette)
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in refresh() }
    }

    private func refresh() {
        allowed = calendars.hasAccess
        calendarChoices = calendars.writableCalendars()
        if !calendarChoices.contains(where: { $0.calendarIdentifier == calendarID }) { calendarID = "" }
    }
}
