import Foundation

struct CalendarEventReference: Codable, Equatable, Sendable {
    let identifier: String
    let externalIdentifier: String?
    let start: Date
    let googleCalendarID: String?

    var url: URL? {
        var components = URLComponents()
        components.scheme = "fieldnote"
        components.host = "calendar"
        components.path = "/event"
        components.queryItems = [
            URLQueryItem(name: "id", value: identifier),
            URLQueryItem(name: "external", value: externalIdentifier),
            URLQueryItem(name: "start", value: String(start.timeIntervalSince1970)),
            URLQueryItem(name: "googleCalendar", value: googleCalendarID),
        ]
        return components.url
    }

    init(identifier: String, externalIdentifier: String?, start: Date, googleCalendarID: String? = nil) {
        self.identifier = identifier
        self.externalIdentifier = externalIdentifier
        self.start = start
        self.googleCalendarID = googleCalendarID
    }

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "fieldnote", components.host == "calendar", components.path == "/event",
              components.user == nil, components.password == nil, components.port == nil,
              components.fragment == nil, let items = components.queryItems,
              let id = items.first(where: { $0.name == "id" })?.value, !id.isEmpty, id.utf8.count <= 4096,
              let value = items.first(where: { $0.name == "start" })?.value,
              let time = Double(value), time.isFinite, abs(time) < 10_000_000_000 else { return nil }
        let external = items.first(where: { $0.name == "external" })?.value
        let google = items.first(where: { $0.name == "googleCalendar" })?.value
        guard (external?.utf8.count ?? 0) <= 4096 else { return nil }
        guard google == nil || (google?.isEmpty == false && (google?.utf8.count ?? 0) <= 1024) else { return nil }
        self.init(identifier: id, externalIdentifier: external, start: Date(timeIntervalSince1970: time), googleCalendarID: google)
    }

    func markdown(title: String) -> String? {
        guard let url else { return nil }
        let label = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
        return "[\(label) · \(start.formatted(date: .abbreviated, time: .shortened))](<\(url.absoluteString)>)"
    }
}
