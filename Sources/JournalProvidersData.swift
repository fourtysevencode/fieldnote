import Foundation

struct JournalItem: Identifiable {
    let title: String
    let detail: String
    let url: URL
    var exercises: [String] = []
    var id: URL { url }

    private func escaped(_ value: String) -> String {
        value
            .components(separatedBy: .newlines).joined(separator: " ")
            .replacingOccurrences(of: #"([\\\[\]*_`<>])"#, with: #"\\$1"#, options: .regularExpression)
    }

    func markdown(service: JournalService, includeExercises: Bool) -> String {
        let label = escaped(detail.isEmpty ? title : title + " · " + detail)
        let link = "[\(label)](<\(url.absoluteString)> \"\(service.rawValue)\")"
        guard includeExercises, !exercises.isEmpty else { return link }
        return ([link] + exercises.map { "• " + escaped($0) }).joined(separator: "  \n")
    }
}

enum JournalMusicScope: String, CaseIterable {
    case current = "Playing now", writing = "While writing", day = "Entry day"
}

extension JournalService {
    private struct Song: Decodable {
        struct Artist: Decodable { let name: String }
        let name: String
        let artists: [Artist]?
        let id: String?
        let type: String?
        var row: JournalItem? {
            guard type == "track", let id, id.allSatisfy({ $0.isLetter || $0.isNumber }),
                  let link = URL(string: "https://open.spotify.com/track/" + id) else { return nil }
            return JournalItem(title: name, detail: artists?.map(\.name).joined(separator: ", ") ?? "", url: link)
        }
    }
    private struct Playback: Decodable { let item: Song?; let is_playing: Bool }
    private struct History: Decodable {
        struct Play: Decodable { let track: Song; let played_at: String }
        let items: [Play]
    }
    private struct Activity: Decodable {
        let id: Int64
        let name: String
        let moving_time: Int
        let distance: Double
        let sport_type: String?
    }
    private struct Log: Decodable {
        struct Workout: Decodable {
            struct Exercise: Decodable {
                struct SetInfo: Decodable { let weight_kg: Double?; let reps: Int? }
                let title: String
                let sets: [SetInfo]
            }
            let id: String
            let title: String
            let start_time: String
            let end_time: String
            let exercises: [Exercise]
        }
        let workouts: [Workout]
        let page_count: Int
    }

    func items(date: Date, writingSince: Date, scope: JournalMusicScope) async throws -> [JournalItem] {
        let token = try await token()
        let decoder = JSONDecoder()
        let iso = ISO8601DateFormatter()
        let precise = ISO8601DateFormatter()
        precise.formatOptions.insert(.withFractionalSeconds)
        func timestamp(_ value: String) -> Date? { precise.date(from: value) ?? iso.date(from: value) }
        guard let day = Calendar.current.dateInterval(of: .day, for: date) else { return [] }
        var rows: [JournalItem] = []
        switch self {
        case .spotify:
            let player = "https://api.spotify.com/v1/me/player/"
            if scope == .current {
                let data = try await fetch(player + "currently-playing", token: token)
                if data.isEmpty { return [] }
                let playback = try decoder.decode(Playback.self, from: data)
                if playback.is_playing, let item = playback.item?.row { return [item] }
                return []
            }
            let start = scope == .writing ? writingSince : day.start
            var before = Int64((scope == .writing ? Date.now : min(Date.now, day.end)).timeIntervalSince1970 * 1000)
            var seen = Set<URL>()
            for _ in 0..<10 {
                try Task.checkCancellation()
                let data = try await fetch(player + "recently-played?limit=50&before=\(before)", token: token)
                let history = try decoder.decode(History.self, from: data)
                for play in history.items {
                    guard let played = timestamp(play.played_at), played >= start,
                          let item = play.track.row, seen.insert(item.url).inserted else { continue }
                    rows.append(item)
                }
                guard history.items.count == 50, let last = history.items.last,
                      let played = timestamp(last.played_at), played > start else { break }
                let next = Int64(played.timeIntervalSince1970 * 1000)
                guard next < before else { break }
                before = next
            }
        case .strava:
            let start = Int(day.start.timeIntervalSince1970) - 1
            let end = Int(day.end.timeIntervalSince1970)
            let data = try await fetch("https://www.strava.com/api/v3/athlete/activities?after=\(start)&before=\(end)&per_page=200", token: token)
            for activity in try decoder.decode([Activity].self, from: data) {
                let km = activity.distance / 1000
                let time = activity.moving_time
                var detail = String(format: "%.2f km · %d:%02d", km, time / 60, time % 60)
                if km > 0.01, activity.sport_type?.hasSuffix("Run") == true {
                    let pace = Int((Double(time) / km).rounded())
                    detail += String(format: " · %d:%02d/km", pace / 60, pace % 60)
                }
                rows.append(JournalItem(title: activity.name, detail: detail,
                                        url: URL(string: "https://www.strava.com/activities/\(activity.id)")!))
            }
        case .hevy:
            for page in 1...100 {
                try Task.checkCancellation()
                let data = try await fetch("https://api.hevyapp.com/v1/workouts?page=\(page)&pageSize=10", token: token)
                let log = try decoder.decode(Log.self, from: data)
                for workout in log.workouts {
                    guard let start = timestamp(workout.start_time), start >= day.start, start < day.end,
                          let end = timestamp(workout.end_time), UUID(uuidString: workout.id) != nil,
                          let url = URL(string: "https://hevy.com/workout/" + workout.id) else { continue }
                    let exercises = workout.exercises.map { exercise in
                        let sets = exercise.sets.map { set in
                            [set.weight_kg.map { "\($0.formatted()) kg" }, set.reps.map { "\($0) reps" }]
                                .compactMap { $0 }.joined(separator: " × ")
                        }
                        return exercise.title + "  " + sets.joined(separator: ", ")
                    }
                    let sets = workout.exercises.reduce(0) { $0 + $1.sets.count }
                    let detail = "\(Int(end.timeIntervalSince(start) / 60)) min · \(exercises.count) exercises · \(sets) sets"
                    rows.append(JournalItem(title: workout.title, detail: detail, url: url, exercises: exercises))
                }
                if page >= log.page_count || log.workouts.isEmpty || log.workouts.allSatisfy({ (timestamp($0.start_time) ?? .distantFuture) < day.start }) { break }
            }
        }
        return rows
    }
}
