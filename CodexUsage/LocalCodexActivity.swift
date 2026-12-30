import Foundation

struct LocalCodexActivity: Codable, Equatable, Sendable {
    struct Model: Identifiable, Equatable, Sendable {
        let name: String
        let tokens: Int64
        var id: String { name }
    }

    private(set) var requests = 0
    private(set) var newestModel: String?
    private(set) var tokens: Int64 = 0
    private var tokensByModel: [String: Int64] = [:]
    private var newestRequest: Date?
    private var cost: Double?
    private var hasUnpricedRequests: Bool?

    var models: [Model] {
        tokensByModel.map { Model(name: $0.key, tokens: $0.value) }.sorted {
            $0.tokens != $1.tokens ? $0.tokens > $1.tokens : $0.name < $1.name
        }
    }

    var estimatedCost: Double? { requests == 0 ? nil : cost }
    var isCostPartial: Bool { estimatedCost != nil && hasUnpricedRequests == true }

    fileprivate mutating func merge(_ other: Self) {
        requests += other.requests
        tokens += min(other.tokens, .max - tokens)
        for (model, amount) in other.tokensByModel {
            let previous = tokensByModel[model, default: 0]
            tokensByModel[model] = previous + min(amount, .max - previous)
        }
        if let date = other.newestRequest, newestRequest.map({ date >= $0 }) ?? true {
            newestRequest = date
            newestModel = other.newestModel
        }
        if let estimate = other.estimatedCost { cost = (cost ?? 0) + estimate }
        if other.hasUnpricedRequests == true { hasUnpricedRequests = true }
    }

    private mutating func record(_ usage: Tokens, model: String?, date: Date) {
        let name = model ?? "Unknown model"
        let previous = tokensByModel[name, default: 0]
        tokensByModel[name] = previous + min(usage.total_tokens, .max - previous)
        tokens += min(usage.total_tokens, .max - tokens)
        requests += 1
        if newestRequest.map({ date >= $0 }) ?? true {
            newestRequest = date
            newestModel = model
        }
        if let estimate = usage.standardAPIEstimate(model: name) {
            cost = (cost ?? 0) + estimate
        } else {
            hasUnpricedRequests = true
        }
    }

    struct SessionLog {
        var days: [Date: LocalCodexActivity] = [:]
        var hasFutureRecords = false
        private var model: String?
        private var previousTotal: Int64?
        private static let decoder = JSONDecoder()
        private static let fractional: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter
        }()
        private static let whole = ISO8601DateFormatter()
        private static let turnContext = Data("\"turn_context\"".utf8)
        private static let tokenCount = Data("\"token_count\"".utf8)

        // The log index serializes decoding and retains this cursor across append-only reads.
        mutating func ingest(_ line: Data, from start: Date, through now: Date, calendar: Calendar) {
            guard line.range(of: Self.turnContext) != nil || line.range(of: Self.tokenCount) != nil,
                  let event = try? Self.decoder.decode(Event.self, from: line) else { return }
            if event.type == "turn_context" {
                model = event.payload.model.flatMap { $0.isEmpty || $0.count > 80 ? nil : $0 }
                return
            }
            guard event.type == "event_msg", event.payload.type == "token_count",
                  let info = event.payload.info, info.last_token_usage.total_tokens > 0,
                  let date = Self.fractional.date(from: event.timestamp) ?? Self.whole.date(from: event.timestamp) else { return }
            let total = info.total_token_usage.total_tokens
            // Repeated cumulative totals can be emitted with quota changes and do not add a request.
            guard previousTotal.map({ total > $0 }) ?? true else { return }
            previousTotal = total
            if date > now { hasFutureRecords = true }
            guard date >= start, date <= now else { return }
            days[calendar.startOfDay(for: date), default: LocalCodexActivity()]
                .record(info.last_token_usage, model: model, date: date)
        }
    }

    private struct Event: Decodable {
        let timestamp: String
        let type: String
        let payload: Payload
    }

    private struct Payload: Decodable {
        let type: String?
        let model: String?
        let info: TokenInfo?
    }

    private struct TokenInfo: Decodable {
        struct Total: Decodable { let total_tokens: Int64 }
        let total_token_usage: Total
        let last_token_usage: Tokens
    }

    private struct Tokens: Decodable {
        let total_tokens: Int64
        let input_tokens: Int64?
        let cached_input_tokens: Int64?
        let output_tokens: Int64?

        func standardAPIEstimate(model: String) -> Double? {
            // Published Standard text rates per million, in USD. Unknown models stay unpriced.
            // https://developers.openai.com/api/docs/pricing
            let rates: (input: Double, cache: Double, output: Double, hasLongRate: Bool)
            switch model {
            case "gpt-6.3-astra", "gpt-6.2-astra": rates = (8, 0.4, 40, true)
            case "gpt-6-astra": rates = (10, 1, 50, true)
            case "gpt-6.2-sol", "gpt-6.1-sol": rates = (2, 0.1, 10, true)
            case "gpt-6-sol": rates = (2, 0.2, 10, true)
            case "gpt-6.1-terra": rates = (1, 0.05, 5, true)
            case "gpt-6-luna": rates = (0.1, 0.01, 0.5, true)
            case "gpt-5.6-sol", "gpt-5.6", "gpt-5.5", "gpt-5.5-2026-04-23": rates = (5, 0.5, 30, true)
            case "gpt-5.6-terra": rates = (2, 0.2, 12, true)
            case "gpt-5.6-luna": rates = (0.2, 0.02, 1.2, true)
            case "gpt-5.4", "gpt-5.4-2026-03-05": rates = (2.5, 0.25, 15, true)
            case "gpt-5.4-mini", "gpt-5.4-mini-2026-03-17": rates = (0.75, 0.075, 4.5, false)
            case "gpt-5.3-codex": rates = (1.75, 0.175, 14, false)
            default: return nil
            }
            guard let input = input_tokens, let cached = cached_input_tokens, let output = output_tokens,
                  input >= 0, cached >= 0, cached <= input, output >= 0 else { return nil }
            let long = rates.hasLongRate && input > 272_000
            return (Double(input - cached) * rates.input * (long ? 2 : 1)
                    + Double(cached) * rates.cache * (long ? 2 : 1)
                    + Double(output) * rates.output * (long ? 1.5 : 1)) / 1_000_000
        }
    }
}


struct LocalCodexHistory: Codable, Equatable, Sendable {
    struct Day: Identifiable, Codable, Equatable, Sendable {
        let date: Date
        let tokens: Int64?
        var id: Date { date }
    }

    let today: LocalCodexActivity?
    let days: [Day]
    let isPartial: Bool

    private static let index = LocalCodexLogIndex()

    static var home: URL {
        ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap {
            $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil
        } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    static func readRecent() async -> Self? {
        return await index.read(home: home)
    }
}

actor LocalCodexLogIndex {
    private struct LogFile {
        let url: URL
        let size: UInt64
        let modified: Date
        let created: Date?
    }

    private struct Entry {
        var file: LogFile
        var log = LocalCodexActivity.SessionLog()
        var offset: UInt64 = 0
        var needsRetry = false
    }

    private var home: URL?
    private var calendar: Calendar?
    private var earliestDay: Date?
    private var entries: [String: Entry] = [:]
    private static let chunkSize = 256 * 1024
    private static let recordLimit = 2 * 1024 * 1024

    func read(home: URL, now: Date = Date(), calendar: Calendar = .current) -> LocalCodexHistory? {
        guard !Task.isCancelled else { return nil }
        let today = calendar.startOfDay(for: now)
        let dates = (0..<7).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        guard let start = dates.first else { return nil }
        if self.home != home || self.calendar != calendar || earliestDay.map({ start < $0 }) == true {
            entries.removeAll()
        }
        self.home = home
        self.calendar = calendar
        earliestDay = start

        let (files, listingIncomplete) = findLogs(home: home, since: start)
        entries = entries.filter { files[$0.key] != nil }
        var partial = listingIncomplete
        var totals: [Date: LocalCodexActivity] = [:]
        for (id, file) in files {
            var entry = entries[id] ?? Entry(file: file)
            let previous = entry.file
            let changed = previous.modified != file.modified || previous.size != file.size
            if previous.url != file.url || previous.created != file.created || file.size < previous.size
                || (file.size == previous.size && changed) || entry.log.hasFutureRecords {
                entry = Entry(file: file)
            }
            if entry.offset == 0 || changed || entry.needsRetry {
                entry.needsRetry = false
                do {
                    try scan(file, into: &entry, from: start, through: now, calendar: calendar)
                } catch {
                    entry.needsRetry = true
                }
            }
            entry.file = file
            entry.log.days = entry.log.days.filter { $0.key >= start }
            entries[id] = entry
            partial = partial || entry.needsRetry
            for (date, activity) in entry.log.days {
                totals[date, default: LocalCodexActivity()].merge(activity)
            }
        }

        guard !totals.isEmpty || partial else { return nil }
        let days = dates.map { date in
            LocalCodexHistory.Day(date: date, tokens: totals[date]?.tokens ?? (partial ? nil : 0))
        }
        return LocalCodexHistory(today: totals[today] ?? (partial ? nil : LocalCodexActivity()),
                                 days: days, isPartial: partial)
    }

    private func findLogs(home: URL, since start: Date) -> ([String: LogFile], Bool) {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey,
                                         .creationDateKey, .fileSizeKey]
        var files: [String: LogFile] = [:]
        var partial = false
        for folder in ["sessions", "archived_sessions"] {
            let root = home.appendingPathComponent(folder)
            do {
                _ = try root.resourceValues(forKeys: [.isDirectoryKey])
            } catch {
                let error = error as NSError
                let missing = error.domain == NSCocoaErrorDomain
                    && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code)
                partial = partial || !missing
                continue
            }
            guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles], errorHandler: { _, _ in partial = true; return true }) else {
                partial = true
                continue
            }
            for case let url as URL in entries {
                do {
                    let values = try url.resourceValues(forKeys: keys)
                    if values.isSymbolicLink == true {
                        entries.skipDescendants()
                        continue
                    }
                    guard url.pathExtension == "jsonl", values.isRegularFile == true,
                          let modified = values.contentModificationDate, modified >= start,
                          let size = values.fileSize, size > 0 else { continue }
                    let name = url.deletingPathExtension().lastPathComponent
                    // An archived rollout can share its session ID with an active file.
                    let id = name.hasPrefix("rollout-") ? UUID(uuidString: String(name.suffix(36)))?.uuidString : nil
                    let key = id ?? url.path
                    if let existing = files[key], existing.size >= UInt64(size) { continue }
                    files[key] = LogFile(url: url, size: UInt64(size), modified: modified, created: values.creationDate)
                } catch {
                    partial = true
                }
            }
        }
        return (files, partial)
    }

    private func scan(_ file: LogFile, into entry: inout Entry, from start: Date, through now: Date,
                      calendar: Calendar) throws {
        let handle = try FileHandle(forReadingFrom: file.url)
        defer { try? handle.close() }
        try handle.seek(toOffset: entry.offset)
        var position = entry.offset
        var pending = Data()
        var oversized = false

        // Commit only completed JSONL records. An append can finish the last record on a later scan.
        while position < file.size {
            let count = Int(min(UInt64(Self.chunkSize), file.size - position))
            guard let chunk = try handle.read(upToCount: count), !chunk.isEmpty else {
                throw CocoaError(.fileReadUnknown)
            }
            var first = chunk.startIndex
            while let end = chunk[first...].firstIndex(of: 10) {
                if !oversized, pending.count + end - first <= Self.recordLimit {
                    if pending.isEmpty {
                        entry.log.ingest(chunk[first..<end], from: start, through: now, calendar: calendar)
                    } else {
                        pending.append(chunk[first..<end])
                        entry.log.ingest(pending, from: start, through: now, calendar: calendar)
                    }
                }
                pending.removeAll(keepingCapacity: true)
                oversized = false
                first = end + 1
                entry.offset = position + UInt64(first - chunk.startIndex)
            }
            if !oversized {
                if pending.count + chunk.endIndex - first <= Self.recordLimit {
                    pending.append(chunk[first...])
                } else {
                    oversized = true
                    pending.removeAll(keepingCapacity: true)
                }
            }
            position += UInt64(chunk.count)
        }
    }
}
