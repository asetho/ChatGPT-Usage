import Foundation

struct LocalCodexActivity: Equatable {
    struct Model: Identifiable, Equatable {
        let name: String
        let tokens: Int64
        var id: String { name }
    }

    private(set) var requests = 0
    private(set) var newestModel: String?
    private(set) var isPartial = false
    private var tokensByModel: [String: Int64] = [:]
    private var newestRequest: Date?
    private var cost: Double? = 0

    var models: [Model] {
        tokensByModel.map { Model(name: $0.key, tokens: $0.value) }.sorted {
            $0.tokens != $1.tokens ? $0.tokens > $1.tokens : $0.name < $1.name
        }
    }

    var estimatedCost: Double? { isPartial || requests == 0 ? nil : cost }

    static func readToday(now: Date = Date()) async -> Self? {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap {
            $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil
        } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        return await Task.detached(priority: .utility) {
            read(sessions: home.appendingPathComponent("sessions"), now: now)
        }.value
    }

    static func read(sessions: URL, now: Date) -> Self? {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: now)
        let dayPath = DateFormatter()
        dayPath.locale = Locale(identifier: "en_US_POSIX")
        dayPath.calendar = Calendar(identifier: .gregorian)
        dayPath.dateFormat = "yyyy/MM/dd"
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
        var files: [(url: URL, modified: Date, size: Int)] = []
        for offset in 0..<7 {
            guard let date = calendar.date(byAdding: .day, value: -offset, to: start) else { continue }
            let folder = sessions.appendingPathComponent(dayPath.string(from: date))
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
            ) else { continue }
            for file in entries where file.pathExtension == "jsonl" {
                guard let values = try? file.resourceValues(forKeys: keys),
                      values.isRegularFile == true, values.isSymbolicLink == false,
                      let modified = values.contentModificationDate, modified >= start,
                      let size = values.fileSize, size > 0 else { continue }
                files.append((file, modified, size))
            }
        }

        var result = Self()
        var remainingBytes = 32 * 1_024 * 1_024
        for file in files.sorted(by: { $0.modified > $1.modified }) {
            let count = min(file.size, remainingBytes, 8 * 1_024 * 1_024)
            guard count > 0 else { result.isPartial = true; break }
            remainingBytes -= count
            let truncated = count < file.size
            result.isPartial = result.isPartial || truncated
            do {
                let handle = try FileHandle(forReadingFrom: file.url)
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64(file.size - count))
                if let data = try handle.read(upToCount: count) {
                    result.ingest(data, from: start, through: now, discardingFirstLine: truncated)
                }
            } catch {
                result.isPartial = true
            }
        }
        return result.requests > 0 ? result : nil
    }

    mutating func ingest(_ data: Data, from start: Date, through now: Date, discardingFirstLine: Bool = false) {
        let decoder = JSONDecoder()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let whole = ISO8601DateFormatter()
        let turnContext = Data("\"turn_context\"".utf8)
        let tokenCount = Data("\"token_count\"".utf8)
        var model: String?
        var previousTotal: Int64?
        let lines = data.split(separator: 10).dropFirst(discardingFirstLine ? 1 : 0)
        for line in lines where line.range(of: turnContext) != nil || line.range(of: tokenCount) != nil {
            guard let event = try? decoder.decode(Event.self, from: Data(line)) else { continue }
            if event.type == "turn_context" {
                let name = event.payload.model
                model = name.flatMap { $0.isEmpty || $0.count > 80 ? nil : $0 }
                continue
            }
            guard event.type == "event_msg", event.payload.type == "token_count",
                  let info = event.payload.info, info.last_token_usage.total_tokens > 0 else { continue }
            let total = info.total_token_usage.total_tokens
            let previous = previousTotal
            previousTotal = total
            // Quota-only and duplicated cumulative events are not additional requests.
            if let previous, total <= previous { continue }
            guard let date = fractional.date(from: event.timestamp) ?? whole.date(from: event.timestamp),
                  date >= start, date <= now else { continue }
            let usage = info.last_token_usage
            let name = model ?? "Unknown model"
            let (sum, overflow) = (tokensByModel[name] ?? 0).addingReportingOverflow(usage.total_tokens)
            tokensByModel[name] = overflow ? .max : sum
            requests += 1
            if newestRequest.map({ date >= $0 }) ?? true {
                newestRequest = date
                newestModel = model
            }
            if let runningCost = cost, let estimate = usage.standardAPIEstimate(model: name) {
                cost = runningCost + estimate
            } else {
                cost = nil
            }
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
            let rates: (input: Double, cache: Double, output: Double)
            switch model {
            case "gpt-6.2-sol", "gpt-6.1-sol": rates = (2, 0.1, 10)
            case "gpt-6.2-astra": rates = (8, 0.4, 40)
            default: return nil
            }
            guard let input = input_tokens, let cached = cached_input_tokens, let output = output_tokens,
                  input >= 0, cached >= 0, cached <= input, output >= 0 else { return nil }
            let long = input > 272_000
            return (Double(input - cached) * rates.input * (long ? 2 : 1)
                    + Double(cached) * rates.cache * (long ? 2 : 1)
                    + Double(output) * rates.output * (long ? 1.5 : 1)) / 1_000_000
        }
    }
}
