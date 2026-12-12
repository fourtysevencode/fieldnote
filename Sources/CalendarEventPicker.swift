import AppKit
import EventKit
import SwiftUI

struct CalendarEventPicker: View {
    let workspace: Workspace
    let palette: Palette
    let reference: CalendarEventReference?
    var importingReminder = false
    var onImport: ((String, CalendarEventReference) -> Void)?
    @ViewState private var provider: Provider = .mac
    @ViewState private var date = Date.now
    @ViewState private var search = ""
    @ViewState private var macEvents: [Entry] = []
    @ViewState private var googleEvents: [Entry] = []
    @ViewState private var googleCalendars: [GoogleCalendar] = []
    @ViewState private var googleID = ""
    @ViewState private var selected: Entry?
    @ViewState private var allowed = false
    @ViewState private var busy = false
    @ViewState private var loadingGoogle = false
    @ViewState private var message: String?
    @ViewState private var googleDetails: Entry?
    @Environment(\.dismiss) private var dismiss

    private enum Provider: String {
        case mac = "Mac Calendars", google = "Google Calendar"
    }

    private struct Entry: Identifiable {
        let title: String
        let calendar: String
        let reference: CalendarEventReference
        let link: URL?
        var id: String { reference.url?.absoluteString ?? reference.identifier }
    }

    private struct SearchContext: Equatable {
        let provider: Provider
        let date: Date
        let calendar: String
        let connected: Bool
    }

    private var calendars: FieldnoteCalendars { workspace.calendars }
    private var google: GoogleCalendarClient { workspace.googleCalendar }
    private var matches: [Entry] {
        (provider == .mac ? macEvents : googleEvents).filter { event in
            (!importingReminder || event.reference.start > Date.now) &&
                (search.isEmpty || [event.title, event.calendar].contains { $0.localizedCaseInsensitiveContains(search) })
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let reference {
                if reference.googleCalendarID != nil {
                    GoogleCalendarConnection(workspace: workspace, palette: palette)
                    if let googleDetails { eventDetails(googleDetails, onMac: false) }
                    else if loadingGoogle { ProgressView() }
                    else if google.connected && message == nil { unavailable }
                } else if !allowed {
                    connectMac
                } else if let event = calendars.resolve(reference) {
                    eventDetails(macEntry(event), onMac: true)
                } else { unavailable }
            } else {
                Picker("Calendar source", selection: $provider) {
                    Text(Provider.mac.rawValue).tag(Provider.mac)
                    Text(Provider.google.rawValue).tag(Provider.google)
                }
                .pickerStyle(.segmented)
                if provider == .google {
                    GoogleCalendarConnection(workspace: workspace, palette: palette)
                    if google.connected {
                        if !googleCalendars.isEmpty {
                            Picker("Calendar", selection: $googleID) {
                                ForEach(googleCalendars) { calendar in Text(calendar.title).tag(calendar.id) }
                            }
                        }
                        eventList
                    }
                } else if allowed {
                    eventList
                } else {
                    connectMac
                }
            }
            if let message { Text(message).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true) }
        }
        .onAppear {
            allowed = calendars.hasAccess
            if google.connected { provider = .google }
            reloadMac()
        }
        .onChange(of: date) {
            if provider == .mac { reloadMac() }
        }
        .onChange(of: provider) {
            selected = nil
            message = nil
            if provider == .mac { reloadMac() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
            allowed = calendars.hasAccess
            if provider == .mac { reloadMac() }
        }
        .task(id: SearchContext(provider: provider, date: date, calendar: googleID, connected: google.connected)) {
            await reloadGoogle()
        }
    }

    private var connectMac: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Allow macOS Calendar access to find events from accounts added to your Mac.")
                .foregroundStyle(palette.muted)
            Button("Allow macOS Calendar Access…") {
                Task {
                    busy = true
                    defer { busy = false }
                    do {
                        allowed = try await calendars.requestAccess()
                        message = allowed ? nil : "Allow Fieldnote in System Settings → Privacy & Security → Calendars."
                        reloadMac()
                    } catch { message = error.localizedDescription }
                }
            }
            .disabled(busy)
        }
    }

    private var eventList: some View {
        VStack(alignment: .leading, spacing: 8) {
            DatePicker("Show events from", selection: $date, displayedComponents: .date)
            TextField("Search events in the next 31 days", text: $search)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if loadingGoogle && provider == .google { ProgressView() }
                    else if matches.isEmpty { Text("No matching events.").foregroundStyle(palette.muted) }
                    ForEach(matches) { event in
                        Button {
                            selected = event
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(event.title).fontWeight(.medium)
                                Text("\(event.reference.start.formatted(date: .abbreviated, time: .shortened)) · \(event.calendar)")
                                    .font(.caption).foregroundStyle(palette.muted)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                            .background(selected?.id == event.id ? palette.tint : .clear, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected?.id == event.id ? .isSelected : [])
                    }
                }
            }
            .frame(height: 200)
            Button(importingReminder ? "Use Event as Reminder" : "Insert Event Link") {
                guard let selected else { return }
                if let onImport {
                    onImport(selected.title, selected.reference)
                    return
                }
                guard let note = workspace.selected, !note.trashed,
                      let text = selected.reference.markdown(title: selected.title) else { return }
                workspace.appendNoteLink(text, to: note)
                dismiss()
            }
            .disabled(selected == nil || (provider == .google && loadingGoogle) || (importingReminder
                ? !workspace.reminderBook.loaded || workspace.reminderBook.busy : !workspace.canEdit))
            .keyboardShortcut(.defaultAction)
        }
    }

    private func eventDetails(_ event: Entry, onMac: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(event.title).font(.headline)
            Text(event.reference.start.formatted(date: .complete, time: .shortened))
            Text(event.calendar).foregroundStyle(palette.muted)
            if let url = event.link, ["https", "http"].contains(url.scheme ?? "") {
                Link(onMac ? "Open Event Link" : "Open in Google Calendar", destination: url)
            }
            if onMac {
                Button("Open Apple Calendar") {
                    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Calendar.app"),
                                                       configuration: .init())
                }
            }
        }
    }

    private var unavailable: some View {
        Text("This event is unavailable. The note still has its saved title and date.").foregroundStyle(palette.muted)
    }

    private func macEntry(_ event: EKEvent) -> Entry {
        Entry(title: event.title ?? "Calendar Event", calendar: calendars.label(event.calendar),
              reference: calendars.reference(for: event), link: event.url)
    }

    private func reloadMac() {
        guard reference == nil else { return }
        macEvents = calendars.events(starting: date).map(macEntry)
        selected = nil
    }

    private func reloadGoogle() async {
        guard google.connected, reference?.googleCalendarID != nil || (reference == nil && provider == .google) else { return }
        loadingGoogle = true
        message = nil
        defer { if !Task.isCancelled { loadingGoogle = false } }
        do {
            if let reference {
                let event = try await google.event(reference)
                try Task.checkCancellation()
                if let id = reference.googleCalendarID, let reference = event.reference(in: id) {
                    googleDetails = Entry(title: event.title, calendar: "Google Calendar", reference: reference, link: event.link)
                }
                return
            }
            selected = nil
            googleEvents = []
            if googleCalendars.isEmpty {
                let choices = try await google.calendars()
                try Task.checkCancellation()
                googleCalendars = choices
                if googleID.isEmpty {
                    googleID = choices.first?.id ?? ""
                    return
                }
            }
            guard let calendar = googleCalendars.first(where: { $0.id == googleID }) else { return }
            let events = try await google.events(in: calendar.id, from: date)
            try Task.checkCancellation()
            googleEvents = events.compactMap { event in
                event.reference(in: calendar.id).map { Entry(title: event.title, calendar: calendar.title,
                                                             reference: $0, link: event.link) }
            }
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }
}
