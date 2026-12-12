import Foundation
import Observation

struct GoogleCalendar: Decodable, Identifiable, Sendable {
    let id: String
    let summary: String?
    let summaryOverride: String?
    let accessRole: String
    let primary: Bool?
    var title: String { summaryOverride ?? summary ?? "Google Calendar" }
    var writable: Bool { ["owner", "writer", "writerWithoutPrivateAccess"].contains(accessRole) }
}

struct GoogleCalendarEvent: Decodable, Identifiable, Sendable {
    struct Start: Decodable, Sendable {
        let dateTime: String?
        let date: String?

        var value: Date? {
            if let dateTime {
                return try? Date.ISO8601FormatStyle(includingFractionalSeconds: dateTime.contains(".")).parse(dateTime)
            }
            if let date {
                let parts = date.split(separator: "-").compactMap { Int($0) }
                guard parts.count == 3 else { return nil }
                return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
            }
            return nil
        }
    }

    let id: String
    let summary: String?
    let start: Start?
    let htmlLink: URL?
    let status: String?
    var title: String { summary ?? "Calendar Event" }
    var link: URL? {
        guard let htmlLink, htmlLink.scheme == "https", htmlLink.host == "calendar.google.com",
              htmlLink.user == nil, htmlLink.password == nil else { return nil }
        return htmlLink
    }

    func reference(in calendarID: String) -> CalendarEventReference? {
        guard status != "cancelled", let date = start?.value else { return nil }
        return CalendarEventReference(identifier: id, externalIdentifier: nil, start: date, googleCalendarID: calendarID)
    }
}

@MainActor @Observable final class GoogleCalendarClient {
    static let destinationPrefix = "google:"
    private let cloud: CloudSync
    private let library: Library
    private var connectedAccount: CloudAccount?
    private(set) var changing = false
    var message: String?

    var connected: Bool { cloud.account != nil && connectedAccount == cloud.account }
    var signedIn: Bool { cloud.account != nil }

    private struct Status: Decodable, Sendable { let connected: Bool }
    private struct Start: Decodable, Sendable { let url: URL }
    private struct Page<Value: Decodable & Sendable>: Decodable, Sendable {
        let nextPageToken: String?
        let items: [Value]?
    }
    private struct Upload: Encodable {
        let id: String
        let title: String
        let start: String
    }

    init(cloud: CloudSync, library: Library) {
        self.cloud = cloud
        self.library = library
    }

    func refresh() async {
        guard let account = cloud.account, !changing else { return }
        do {
            let status: Status = try await request("status")
            connectedAccount = status.connected ? account : nil
        } catch {
            // A network error should not overwrite a known connection status.
        }
    }

    func connect() async {
        guard let account = cloud.account, !changing else { return }
        changing = true
        message = nil
        defer { changing = false }
        do {
            let state = try CloudWebAuthentication.random()
            let flow: Start = try await request("connect", [URLQueryItem(name: "state", value: state)], body: Data())
            guard flow.url.scheme == "https", flow.url.host == "accounts.google.com",
                  flow.url.path == "/o/oauth2/v2/auth", flow.url.user == nil, flow.url.password == nil else {
                throw CloudSyncError.invalidResponse
            }
            let browser = CloudWebAuthentication()
            let callback = try await browser.open(flow.url, callbackScheme: "fieldnote")
            guard let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
                  parts.scheme == "fieldnote", parts.host == nil, parts.path == "/calendar/connected",
                  parts.fragment == nil, let items = parts.queryItems,
                  items.filter({ $0.name == "state" }).map(\.value) == [state], cloud.account == account else {
                throw CloudSyncError.authorization
            }
            switch items.first(where: { $0.name == "result" })?.value {
            case "connected":
                let status: Status = try await request("status")
                guard status.connected else { throw CloudSyncError.authorization }
                connectedAccount = account
                message = "Google Calendar connected."
            case "account_mismatch":
                message = "Choose the same Google account you used to sign in to Fieldnote."
            case "missing_permission":
                message = "Google did not grant both Calendar permissions. Connect again to allow them."
            case "denied":
                message = "Google Calendar access was declined."
            default:
                message = "Fieldnote couldn’t connect Google Calendar. Try again."
            }
        } catch {
            if (error as NSError).domain == "com.apple.AuthenticationServices.WebAuthenticationSession",
               (error as NSError).code == 1 { return }
            message = error.localizedDescription
        }
    }

    func disconnect() async {
        guard connected, !changing else { return }
        changing = true
        defer { changing = false }
        do {
            let _: Status = try await request("disconnect", body: Data())
            connectedAccount = nil
            message = "Google Calendar disconnected."
        } catch { message = error.localizedDescription }
    }

    func calendars() async throws -> [GoogleCalendar] {
        let items: [GoogleCalendar] = try await pages("calendars", [])
        return items.sorted { first, second in
            if (first.primary == true) != (second.primary == true) { return first.primary == true }
            return first.title.localizedStandardCompare(second.title) == .orderedAscending
        }
    }

    func events(in calendarID: String, from day: Date) async throws -> [GoogleCalendarEvent] {
        let start = Calendar.current.startOfDay(for: day)
        guard let end = Calendar.current.date(byAdding: .day, value: 31, to: start) else { return [] }
        return try await pages("events", [
            URLQueryItem(name: "calendar", value: calendarID),
            URLQueryItem(name: "from", value: start.ISO8601Format()),
            URLQueryItem(name: "to", value: end.ISO8601Format())
        ])
    }

    func event(_ reference: CalendarEventReference) async throws -> GoogleCalendarEvent {
        guard let id = reference.googleCalendarID else { throw CloudSyncError.invalidResponse }
        return try await fetchEvent(calendar: id, event: reference.identifier)
    }

    func create(_ reminder: FieldnoteReminder, in calendarID: String) async throws -> CalendarEventReference {
        let id = reminder.id.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let upload = Upload(id: id, title: reminder.title, start: reminder.dueAt.ISO8601Format())
        let event: GoogleCalendarEvent
        do {
            event = try await request("event", [URLQueryItem(name: "calendar", value: calendarID)],
                                      body: JSONEncoder().encode(upload))
        } catch CloudSyncError.remote(409, _) {
            // A lost response or failed local save can be retried without creating a duplicate.
            event = try await fetchEvent(calendar: calendarID, event: id)
        }
        guard let reference = event.reference(in: calendarID) else { throw CloudSyncError.invalidResponse }
        return reference
    }

    private func fetchEvent(calendar: String, event: String) async throws -> GoogleCalendarEvent {
        try await request("event", [URLQueryItem(name: "calendar", value: calendar), URLQueryItem(name: "event", value: event)])
    }

    private func pages<Value: Decodable & Sendable>(_ action: String, _ parameters: [URLQueryItem]) async throws -> [Value] {
        var token: String?
        var results: [Value] = []
        for _ in 0..<12 {
            var query = parameters
            if let token { query.append(URLQueryItem(name: "page", value: token)) }
            let page: Page<Value> = try await request(action, query)
            results += page.items ?? []
            guard let next = page.nextPageToken, next != token else { break }
            token = next
        }
        return results
    }

    private func request<Value: Decodable & Sendable>(_ action: String, _ parameters: [URLQueryItem] = [],
                                                     body: Data? = nil) async throws -> Value {
        try await cloud.googleCalendar(action, library: library, parameters: parameters, body: body)
    }
}
