import Foundation

struct RateLimitsResponse: Decodable, Equatable {
    let ordinaryUsageAllowed: Bool?
    let rateLimits: RateLimitSnapshot
    let rateLimitsByLimitId: [String: RateLimitSnapshot]?
    let rateLimitResetCredits: RateLimitResetCreditsSummary?
}

struct RateLimitResetCreditsSummary: Decodable, Equatable {
    let availableCount: Int64
    let credits: [RateLimitResetCredit]?

    var nextExpiration: Int64? {
        credits?
            .filter { $0.status == "available" }
            .compactMap(\.expiresAt)
            .min()
    }
}

struct RateLimitResetCredit: Decodable, Equatable {
    let expiresAt: Int64?
    let status: String
    let title: String?
}

struct RateLimitSnapshot: Decodable, Equatable, Identifiable {
    let limitId: String?
    let limitName: String?
    let primary: RateLimitWindow?
    let secondary: RateLimitWindow?
    let credits: CreditsSnapshot?
    let individualLimit: SpendControlLimitSnapshot?
    let planType: String?
    let rateLimitReachedType: String?

    var id: String { limitId ?? limitName ?? "default" }

    var isLunaReserve: Bool {
        [limitId, limitName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .map { $0.replacingOccurrences(of: "_", with: "-") }
            .contains("gpt-reserve")
    }

    var displayName: String {
        if isLunaReserve { return "Luna Reserve" }
        if let limitName, !limitName.isEmpty {
            return limitName
        }
        if limitId == "codex" || limitId == nil {
            return "Codex"
        }
        return limitId?.replacingOccurrences(of: "_", with: " ").capitalized ?? "Codex"
    }

    func usingLimitIdIfMissing(_ fallback: String) -> RateLimitSnapshot {
        guard limitId?.isEmpty != false else { return self }
        return RateLimitSnapshot(
            limitId: fallback,
            limitName: limitName,
            primary: primary,
            secondary: secondary,
            credits: credits,
            individualLimit: individualLimit,
            planType: planType,
            rateLimitReachedType: rateLimitReachedType
        )
    }

    var fiveHourWindow: RateLimitWindow? {
        [primary, secondary]
            .compactMap { $0 }
            .first(where: { $0.windowDurationMins == 300 })
    }

    var weeklyWindow: RateLimitWindow? {
        [primary, secondary]
            .compactMap { $0 }
            .first(where: { $0.windowDurationMins == 10_080 })
    }
}

struct RateLimitWindow: Decodable, Equatable {
    let usedPercent: Int
    let windowDurationMins: Int64?
    let resetsAt: Int64?

    var remainingPercent: Int {
        min(100, max(0, 100 - usedPercent))
    }

    func displayedPercent(showsUsed: Bool) -> Int {
        showsUsed ? 100 - remainingPercent : remainingPercent
    }
}

struct CreditsSnapshot: Decodable, Equatable {
    let hasCredits: Bool
    let unlimited: Bool
    let balance: String?

    var formattedBalance: String? {
        if unlimited { return "Unlimited" }
        guard hasCredits, let balance else { return nil }
        return UsageFormatters.creditBalance(balance)
    }
}

struct SpendControlLimitSnapshot: Decodable, Equatable {
    let limit: String
    let remainingPercent: Int
    let resetsAt: Int64
    let used: String
}

struct AccountUsageResponse: Decodable, Equatable {
    let summary: AccountTokenUsageSummary
    let dailyUsageBuckets: [AccountTokenUsageDailyBucket]?
}

struct AccountTokenUsageSummary: Decodable, Equatable {
    let currentStreakDays: Int64?
    let lifetimeTokens: Int64?
    let longestRunningTurnSec: Int64?
    let longestStreakDays: Int64?
    let peakDailyTokens: Int64?
}

struct AccountTokenUsageDailyBucket: Decodable, Equatable {
    let startDate: String
    let tokens: Int64
}

struct CodexUsageSnapshot: Equatable {
    let defaultRateLimits: RateLimitSnapshot
    let rateLimitsById: [String: RateLimitSnapshot]
    let rateLimitResetCredits: RateLimitResetCreditsSummary?
    let accountUsage: AccountUsageResponse?
    let fetchedAt: Date
    var ordinaryUsageAllowed: Bool? = nil

    var codexRateLimits: RateLimitSnapshot {
        rateLimitsById["codex"] ?? defaultRateLimits
    }

    var creditsMayBeUsed: Bool {
        guard ordinaryUsageAllowed == false,
              let credits = codexRateLimits.credits, credits.hasCredits, !credits.unlimited,
              let rawBalance = credits.balance,
              let balance = Decimal(string: rawBalance, locale: Locale(identifier: "en_US_POSIX")) else {
            return false
        }
        return balance > 0
    }

    var additionalRateLimits: [RateLimitSnapshot] {
        rateLimitsById
            .filter { $0.key != "codex" }
            .map { $0.value.usingLimitIdIfMissing($0.key) }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    var todayTokens: Int64? {
        let key = UsageFormatters.isoDay.string(from: Date())
        return accountUsage?.dailyUsageBuckets?.first(where: { $0.startDate == key })?.tokens
    }
}

enum UsageFormatters {
    static let timeFormatKey = "uses24HourTime"

    static func uses24HourTime(defaults: UserDefaults = .standard) -> Bool {
        if let saved = defaults.object(forKey: timeFormatKey) as? Bool { return saved }
        let format = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current)
        return format?.contains("a") == false
    }

    static func updateAgeLabel(_ fetchedAt: Date, now: Date = Date()) -> String {
        let age = max(0, now.timeIntervalSince(fetchedAt))
        if age < 60 { return "just now" }
        if age < 3_600 { return "\(Int(age / 60))m ago" }
        if age < 86_400 { return "\(Int(age / 3_600))h ago" }
        return "\(Int(age / 86_400))d ago"
    }

    static let isoDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static var shortTime: DateFormatter { uses24HourTime() ? time24 : time12 }

    private static let time12 = timeFormatter("h:mm a")
    private static let time24 = timeFormatter("HH:mm")
    private static let dateTime12 = timeFormatter("yMMMd hmma", includesDate: true)
    private static let dateTime24 = timeFormatter("yMMMd HHmm", includesDate: true)

    private static func timeFormatter(_ format: String, includesDate: Bool = false) -> DateFormatter {
        let formatter = DateFormatter()
        if includesDate { formatter.setLocalizedDateFormatFromTemplate(format) }
        else { formatter.dateFormat = format }
        return formatter
    }

    static func resetDay(_ date: Date, calendar: Calendar = .current) -> String {
        let days = ["sun", "mon", "tue", "wed", "thur", "fri", "sat"]
        return days[calendar.component(.weekday, from: date) - 1]
    }

    static func clockTime(_ date: Date, uses24HourTime: Bool) -> String {
        (uses24HourTime ? time24 : time12).string(from: date)
    }

    static let shortDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.setLocalizedDateFormatFromTemplate("MMM d")
        return formatter
    }()

    static var fullDateTime: DateFormatter { uses24HourTime() ? dateTime24 : dateTime12 }

    static let compactNumber: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 1
        return formatter
    }()

    static func creditBalance(_ raw: String, locale: Locale = .current) -> String? {
        guard let balance = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")) else {
            return nil
        }
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 0
        formatter.roundingMode = .ceiling
        return formatter.string(from: NSDecimalNumber(decimal: max(.zero, balance)))
    }

    static func resetLabel(_ timestamp: Int64?, now: Date = Date()) -> String {
        guard let timestamp else { return "—" }
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let interval = date.timeIntervalSince(now)
        if Calendar.current.isDate(date, inSameDayAs: now) || (interval >= 0 && interval < 86_400) {
            return shortTime.string(from: date)
        }
        return shortDate.string(from: date)
    }

    static func fullResetLabel(_ timestamp: Int64?) -> String {
        guard let timestamp else { return "—" }
        return fullDateTime.string(from: Date(timeIntervalSince1970: TimeInterval(timestamp)))
    }

    static func tokenCount(_ value: Int64?) -> String {
        guard let value else { return "—" }
        let magnitude = Double(value)
        let divisor: Double
        let suffix: String
        switch abs(magnitude) {
        case 1_000_000_000...:
            divisor = 1_000_000_000
            suffix = "B"
        case 1_000_000...:
            divisor = 1_000_000
            suffix = "M"
        case 1_000...:
            divisor = 1_000
            suffix = "K"
        default:
            return compactNumber.string(from: NSNumber(value: value)) ?? String(value)
        }
        let number = compactNumber.string(from: NSNumber(value: magnitude / divisor)) ?? "—"
        return number + suffix
    }
}
