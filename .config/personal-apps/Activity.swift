import Foundation

struct TokenUsage: Decodable {
    let input: Int?
    let output: Int?
    let cache_read: Int?
    let cache_write: Int?
    let reasoning: Int?

    // Atuin normalizes cache separately, but reasoning is already part of output.
    var total: Int { (input ?? 0) + (output ?? 0) + (cache_read ?? 0) + (cache_write ?? 0) }
}

struct ThreadRecord: Decodable {
    let tokens: TokenUsage?
    let harness: String
    let model: String?
    let started_at: Date
    let message_count: Int

    static func load() throws -> [Self] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = ["\(home)/.atuin/bin/atuin", "/opt/homebrew/bin/atuin", "/usr/local/bin/atuin"]
        guard let path = paths.first(where: FileManager.default.isExecutableFile) else { throw CocoaError(.fileNoSuchFile) }
        let output = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["threads", "list", "--style", "json"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
        let decoder = JSONDecoder()
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = try? fractional.parse(text) { return date }
            return try Date.ISO8601FormatStyle().parse(text)
        }
        return try decoder.decode([Self].self, from: data).filter { $0.message_count > 0 }
    }
}

enum Span: String, CaseIterable {
    case today = "Today", hours24 = "Last 24 hours"
    case thisWeek = "This week", days7 = "Last 7 days"
    case thisMonth = "This month", days30 = "Last 30 days", days90 = "Last 90 days"
    case thisYear = "This year", months6 = "Last 6 months", months12 = "Last 12 months"
    case all = "All time"

    var unit: Calendar.Component {
        switch self {
        case .today, .hours24: .hour
        case .thisWeek, .days7, .thisMonth, .days30: .day
        case .days90: .weekOfYear
        case .thisYear, .months6, .months12, .all: .month
        }
    }

    func start(now: Date, earliest: Date?, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        switch self {
        case .today: return today
        case .hours24: return now.addingTimeInterval(-86400)
        case .thisWeek: return calendar.dateInterval(of: .weekOfYear, for: now)!.start
        case .thisMonth: return calendar.dateInterval(of: .month, for: now)!.start
        case .thisYear: return calendar.dateInterval(of: .year, for: now)!.start
        case .days7, .days30, .days90:
            let days = self == .days7 ? 7 : self == .days30 ? 30 : 90
            return calendar.date(byAdding: .day, value: 1 - days, to: today)!
        case .months6, .months12:
            return calendar.date(byAdding: .month, value: self == .months6 ? -6 : -12, to: now)!
        case .all: return min(now, earliest ?? today)
        }
    }

}

private func modelName(_ raw: String) -> String {
    let id = raw.lowercased()
    let parts = id.split(separator: "-")
    if parts.count >= 3, parts[0] == "claude", ["opus", "sonnet", "haiku", "fable"].contains(parts[1]),
       Int(parts[2].prefix(1)) != nil {
        let version = parts.count == 4 && parts[3].count <= 2 && Int(parts[3]) != nil
            ? "\(parts[2]).\(parts[3])" : parts.dropFirst(2).joined(separator: "-")
        return "Claude \(parts[1].capitalized) \(version)"
    }
    switch id {
    case "accounts/fireworks/models/glm-5p2", "frank/glm-5.2", "z-ai/glm-5.2": return "glm-5.2"
    case "gpt-5-1-codex-max": return "gpt-5.1-codex-max"
    case "fable-5@1m": return "Claude Fable 5@1m"
    default: return raw
    }
}

struct Ranking {
    let name: String
    let count: Int
}

struct Breakdown {
    let count: Int
    let agents: [Ranking]
    let models: [Ranking]

    init(_ records: [ThreadRecord], weight: (ThreadRecord) -> Int) {
        count = records.reduce(0) { $0 + weight($1) }
        let names = ["pi": "Pi", "claude-code": "Claude Code", "codex": "Codex", "copilot": "Copilot", "omp": "Oh My Pi", "opencode": "OpenCode"]
        func ranking(_ key: (ThreadRecord) -> String) -> [Ranking] {
            var totals: [String: Int] = [:]
            for record in records where weight(record) > 0 {
                totals[key(record), default: 0] += weight(record)
            }
            return totals.map { Ranking(name: $0.key, count: $0.value) }
                .sorted { (-$0.count, $0.name) < (-$1.count, $1.name) }
        }
        agents = ranking { names[$0.harness] ?? $0.harness }
        models = ranking { $0.model.map(modelName) ?? "Unreported" }
    }
}

struct ActivityBucket {
    let threads: Breakdown
    let tokens: Breakdown
    let usage: TokenUsage
    let withTokens: Int

    init(_ records: [ThreadRecord]) {
        threads = Breakdown(records) { _ in 1 }
        tokens = Breakdown(records) { $0.tokens?.total ?? 0 }
        let data = records.compactMap(\.tokens)
        withTokens = data.filter { $0.total > 0 }.count
        func sum(_ key: KeyPath<TokenUsage, Int?>) -> Int? {
            let values = data.compactMap { $0[keyPath: key] }
            return values.isEmpty ? nil : values.reduce(0, +)
        }
        usage = TokenUsage(input: sum(\.input), output: sum(\.output), cache_read: sum(\.cache_read),
                           cache_write: sum(\.cache_write), reasoning: sum(\.reasoning))
    }
}

struct Activity {
    let dates: [Date]
    let buckets: [ActivityBucket]
    let total: ActivityBucket
    let range: String
    let periods: [String]
    let unit: Calendar.Component

    func label(_ date: Date) -> String {
        switch unit {
        case .hour: date.formatted(.dateTime.hour().minute())
        case .month: date.formatted(.dateTime.month(.abbreviated).year())
        default: date.formatted(.dateTime.month(.abbreviated).day())
        }
    }

    init(_ threads: [ThreadRecord], span: Span, now: Date = Date(), calendar: Calendar = .current) {
        let start = span.start(now: now, earliest: threads.lazy.map(\.started_at).min(), calendar: calendar)
        let unit: Calendar.Component
        if calendar.isDate(start, inSameDayAs: now) || span == .hours24 {
            unit = .hour
        } else if span.unit == .month && calendar.isDate(start, equalTo: now, toGranularity: .month) {
            unit = .day
        } else {
            unit = span.unit
        }
        self.unit = unit
        var starts = [start]
        var cursor = start
        while cursor < now {
            let next = span == .hours24 ? cursor.addingTimeInterval(3600)
                : calendar.dateInterval(of: unit, for: cursor)!.end
            if next > now || (next == now && span == .hours24) { break }
            starts.append(next)
            cursor = next
        }
        dates = starts
        func interval(_ start: Date, _ end: Date) -> String {
            if unit == .hour {
                return (start..<end).formatted(.interval.day().month(.abbreviated).hour().minute())
            }
            if calendar.isDate(start, inSameDayAs: end) {
                return start.formatted(.dateTime.day().month(.abbreviated).year())
            }
            return (start..<end).formatted(.interval.day().month(.abbreviated).year())
        }
        range = interval(start, now)
        periods = starts.indices.map { i in
            guard i + 1 < starts.count else { return interval(starts[i], now) }
            let end = starts[i + 1].addingTimeInterval(unit == .hour ? 0 : -1)
            return interval(starts[i], max(starts[i], end))
        }
        let recent = threads.filter { $0.started_at >= start && $0.started_at <= now }
            .sorted { $0.started_at < $1.started_at }
        var index = 0
        buckets = starts.indices.map { i in
            let first = index
            while index < recent.count && (i + 1 == starts.count || recent[index].started_at < starts[i + 1]) {
                index += 1
            }
            return ActivityBucket(Array(recent[first..<index]))
        }
        total = ActivityBucket(recent)
    }
}
