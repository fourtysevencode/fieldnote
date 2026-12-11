import AppKit
import EventKit
import SwiftUI

struct CalendarEventPicker: View {
    let workspace: Workspace
    let palette: Palette
    let reference: CalendarEventReference?
    var importingReminder = false
    var onImport: ((EKEvent) -> Void)?
    @ViewState private var date = Date.now
    @ViewState private var search = ""
    @ViewState private var events: [EKEvent] = []
    @ViewState private var selected: EKEvent?
    @ViewState private var allowed = false
    @ViewState private var busy = false
    @ViewState private var message: String?
    @Environment(\.dismiss) private var dismiss

    private var calendars: FieldnoteCalendars { workspace.calendars }
    private var matches: [EKEvent] {
        events.filter {
            (!importingReminder || $0.startDate > Date.now) &&
                (search.isEmpty || [eventTitle($0), calendars.label($0.calendar)].contains { $0.localizedCaseInsensitiveContains(search) })
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !allowed {
                Text("Connect Calendar to find events from your macOS calendar accounts.")
                    .foregroundStyle(palette.muted)
                Button("Allow Calendar Access…") {
                    Task {
                        busy = true
                        defer { busy = false }
                        do {
                            allowed = try await calendars.requestAccess()
                            message = allowed ? nil : "Allow Fieldnote in System Settings → Privacy & Security → Calendars."
                            reload()
                        } catch { message = error.localizedDescription }
                    }
                }
                .disabled(busy)
            } else if let reference {
                if let event = calendars.resolve(reference) {
                    Text(eventTitle(event)).font(.headline)
                    Text(event.startDate.formatted(date: .complete, time: .shortened))
                    Text(calendars.label(event.calendar)).foregroundStyle(palette.muted)
                    if let url = event.url, ["https", "http"].contains(url.scheme ?? "") {
                        Link("Open Event Link", destination: url)
                    }
                    Button("Open Apple Calendar") {
                        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Calendar.app"),
                                                           configuration: .init())
                    }
                } else {
                    Text("This event is unavailable in your connected calendars. The note still has its saved title and date.")
                        .foregroundStyle(palette.muted)
                }
            } else {
                DatePicker("Show events from", selection: $date, displayedComponents: .date)
                TextField("Search events in the next 31 days", text: $search)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if matches.isEmpty { Text("No matching events.").foregroundStyle(palette.muted) }
                        ForEach(matches, id: \.self) { event in
                            Button {
                                selected = event
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(eventTitle(event)).fontWeight(.medium)
                                    Text("\(event.startDate.formatted(date: .abbreviated, time: .shortened)) · \(calendars.label(event.calendar))")
                                        .font(.caption).foregroundStyle(palette.muted)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(6)
                                .background(selected == event ? palette.tint : .clear, in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected == event ? .isSelected : [])
                        }
                    }
                }
                .frame(height: 200)
                Button(importingReminder ? "Use Event as Reminder" : "Insert Event Link") {
                    guard let selected else { return }
                    if let onImport {
                        onImport(selected)
                        return
                    }
                    guard let note = workspace.selected, !note.trashed,
                          let text = calendars.reference(for: selected).markdown(title: eventTitle(selected)) else { return }
                    workspace.appendNoteLink(text, to: note)
                    dismiss()
                }
                .disabled(selected == nil || (importingReminder
                    ? !workspace.reminderBook.loaded || workspace.reminderBook.busy : !workspace.canEdit))
                .keyboardShortcut(.defaultAction)
            }
            if let message { Text(message).foregroundStyle(palette.muted) }
        }
        .onAppear {
            allowed = calendars.hasAccess
            reload()
        }
        .onChange(of: date) { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
            allowed = calendars.hasAccess
            reload()
        }
    }

    private func reload() {
        if reference == nil { events = calendars.events(starting: date) }
        selected = nil
    }

    private func eventTitle(_ event: EKEvent) -> String { event.title ?? "Calendar Event" }
}
