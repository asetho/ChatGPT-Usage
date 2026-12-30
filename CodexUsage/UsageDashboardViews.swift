import SwiftUI

extension Color {
    static let usageAccent = Color(.sRGB, red: 0.37, green: 0.80, blue: 0.72)
    static let usagePrimaryText = Color(.sRGB, red: 237.0 / 255, green: 237.0 / 255, blue: 237.0 / 255)
    static let usageMutedText = Color(.sRGB, red: 135.0 / 255, green: 137.0 / 255, blue: 138.0 / 255)
    static let usageLow = Color(.sRGB, red: 1, green: 146.0 / 255, blue: 48.0 / 255)
    static let usageCritical = Color(.sRGB, red: 1, green: 80.0 / 255, blue: 84.0 / 255)
    static let usageLeader = Color(.sRGB, red: 46.0 / 255, green: 46.0 / 255, blue: 49.0 / 255)
}

struct DashboardStyle {
    var weeklyNumber: CGFloat = 40
    var title: CGFloat = 15
    var heading: CGFloat = 12
    var value: CGFloat = 12
    var secondary: CGFloat = 12
    var resetTiming: CGFloat = 11
    var resetCount: CGFloat = 11
    var balanceCaption: CGFloat = 11

    var sideMargin: CGFloat = 15
    var headerTopPadding: CGFloat = 10
    var headerBottomPadding: CGFloat = 10
    var footerTopPadding: CGFloat = 8
    var footerBottomPadding: CGFloat = 8
    var weeklyHorizontal: CGFloat = 10
    var weeklyVertical: CGFloat = 10
    var weeklySummaryGap: CGFloat = 10
    var sectionGap: CGFloat = 20
    var modelHeadingGap: CGFloat = 10
    var modelRowGap: CGFloat = 8

    var accent = Color.usageAccent
}

private struct DashboardStyleKey: EnvironmentKey {
    static let defaultValue = DashboardStyle()
}

extension EnvironmentValues {
    var dashboardStyle: DashboardStyle {
        get { self[DashboardStyleKey.self] }
        set { self[DashboardStyleKey.self] = newValue }
    }
}

func dashboardHeading(_ title: String, size: CGFloat, tint: Color = .usagePrimaryText) -> Text {
    let openingBracket = Text("[").foregroundColor(.usageMutedText)
    let label = Text(verbatim: title).foregroundColor(tint)
    let closingBracket = Text("]").foregroundColor(.usageMutedText)
    return Text("\(openingBracket)\(label)\(closingBracket)")
        .font(.system(size: size, weight: .semibold, design: .monospaced))
}

struct WeeklyUsagePace {
    let clockRemaining: Double
    let pointsAhead: Int
    let projectedExhaustion: Date?

    init?(window: RateLimitWindow, fetchedAt: Date) {
        guard let timestamp = window.resetsAt, let minutes = window.windowDurationMins, minutes > 0 else { return nil }
        let reset = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let duration = Double(minutes) * 60
        let untilReset = reset.timeIntervalSince(fetchedAt)
        guard untilReset > 0, untilReset < duration else { return nil }
        clockRemaining = untilReset / duration
        let remaining = window.remainingPercent
        pointsAhead = Int((clockRemaining * 100).rounded()) - remaining
        if pointsAhead > 0, remaining > 0, remaining < 100 {
            let elapsed = duration - untilReset
            projectedExhaustion = fetchedAt.addingTimeInterval(elapsed * Double(remaining) / Double(100 - remaining))
        } else {
            projectedExhaustion = nil
        }
    }
}

struct WeeklyUsageCard: View {
    @Environment(\.dashboardStyle) private var style
    let window: RateLimitWindow
    let fetchedAt: Date
    let isStale: Bool
    let uses24HourTime: Bool
    let showsUsed: Bool

    private var reset: Date? { window.resetsAt.map { Date(timeIntervalSince1970: TimeInterval($0)) } }
    private var pace: WeeklyUsagePace? { isStale ? nil : WeeklyUsagePace(window: window, fetchedAt: fetchedAt) }
    private var percentage: Int { window.displayedPercent(showsUsed: showsUsed) }
    private var level: WeeklyUsageLevel { .init(remaining: window.remainingPercent, isStale: isStale) }
    private var numberColor: Color {
        switch level {
        case .normal: .usagePrimaryText
        case .low: .usageLow
        case .critical, .depleted: .usageCritical
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                dashboardHeading("weekly", size: style.heading)
                Spacer()
                if let reset {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        Text(resetLabel(reset, now: context.date))
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                    }
                    .font(.system(size: style.resetTiming))
                    .foregroundStyle(.secondary)
                    .help(UsageFormatters.fullDateTime.string(from: reset))
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(percentage)")
                    .font(.system(size: style.weeklyNumber, weight: .semibold, design: .monospaced))
                    .foregroundStyle(numberColor)
                Text(showsUsed ? "% used" : "% left")
                    .font(.system(size: style.title))
                    .foregroundStyle(.secondary)
                if let label = level.label {
                    Spacer(minLength: 6)
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(numberColor)
                            .accessibilityHidden(true)
                        Text(label)
                            .foregroundStyle(Color.usagePrimaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .font(.system(size: style.resetTiming, weight: .semibold))
                }
            }
            .accessibilityElement(children: .combine)

            SegmentedUsageBar(height: 14, segmentWidth: 7) { count in
                let share = Double(min(100, max(0, percentage))) / 100
                let filled = Int((share * Double(count)).rounded())
                return Array(repeating: style.accent, count: filled)
            }

            if let estimate = pace?.projectedExhaustion, let reset, estimate > Date() {
                let time = resetTime(estimate)
                let lead = timeGap(reset.timeIntervalSince(estimate))
                HStack(spacing: 6) {
                    Image(systemName: "flame.fill")
                        .accessibilityHidden(true)
                    Text("at this pace: \(time) · \(lead) early")
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .accessibilityLabel("At this pace: \(time), \(lead) before reset.")
                }
                .font(.system(size: style.resetTiming))
                .foregroundStyle(.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, minHeight: 27, alignment: .leading)
                .background(.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 6))
                .help("Estimate based on average usage since the start of the weekly window.")
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: 348)
        .padding(.horizontal, style.weeklyHorizontal)
        .padding(.vertical, style.weeklyVertical)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
    }

    private func resetLabel(_ date: Date, now: Date) -> String {
        let time = "resets \(resetTime(date))"
        return date > now ? "\(time)・in \(timeGap(date.timeIntervalSince(now)))" : time
    }

    private func resetTime(_ date: Date) -> String {
        let time = UsageFormatters.clockTime(date, uses24HourTime: uses24HourTime).lowercased()
        return "\(UsageFormatters.resetDay(date)) \(time)"
    }

    private func timeGap(_ interval: TimeInterval) -> String {
        let hours = max(0, Int(interval / 3600))
        if hours >= 24 { return "\(hours / 24)d \(hours % 24)h" }
        if hours > 0 { return "\(hours)h" }
        return "\(max(1, Int(interval / 60)))m"
    }
}

private struct SegmentedUsageBar: View {
    let height: CGFloat
    let segmentWidth: CGFloat
    let segmentColors: (Int) -> [Color]

    var body: some View {
        GeometryReader { proxy in
            let gap: CGFloat = 2
            let count = max(1, Int(((proxy.size.width + gap) / (segmentWidth + gap)).rounded()))
            let colors = segmentColors(count)
            HStack(spacing: gap) {
                ForEach(0..<count, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(index < colors.count ? colors[index] : .white.opacity(0.11))
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

struct UsageActivityView: View {
    @Environment(\.dashboardStyle) private var style
    let history: LocalCodexHistory?
    let accountUsage: AccountUsageResponse?
    let isLoading: Bool
    var savedAt: Date? = nil

    private func sourceText(includesLocalDetails: Bool) -> String? {
        if !includesLocalDetails { return "No local details for today" }
        if let savedAt { return "Saved local activity · updated \(UsageFormatters.updateAgeLabel(savedAt))" }
        if isLoading { return "Reading local Codex logs…" }
        guard let history else { return "No local Codex activity" }
        if history.isPartial { return "Partial local activity" }
        return nil
    }

    var body: some View {
        let now = Date()
        let localDate = history?.days.last?.date ?? now
        let accountDays = accountUsage?.recentTokenDays(endingAt: now)
        let accountTokens = accountDays?.last?.tokens
        let usesAccountTokens = accountTokens != nil
        let date = usesAccountTokens ? now : localDate
        let includesLocalDetails = Calendar.current.isDate(localDate, inSameDayAs: date)
        let sourceNotice = sourceText(includesLocalDetails: includesLocalDetails)
        let localDetails = includesLocalDetails ? history?.today : nil
        let estimateNote = history?.isPartial == false && localDetails?.isCostPartial == true
            ? "Partial estimate. Some requests have no pricing or token details." : nil

        VStack(alignment: .leading, spacing: style.sectionGap) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    dashboardHeading(Calendar.current.isDateInToday(date) ? "today" : "activity", size: style.heading)
                    if usesAccountTokens, sourceNotice == nil {
                        Text(".local")
                            .font(.system(size: style.resetTiming))
                            .foregroundStyle(.secondary)
                            .help("Requests, estimated cost, and model come from local Codex logs.")
                            .accessibilityLabel("Local requests, estimated cost, and model")
                    }
                    Spacer()
                    Text("\(UsageFormatters.resetDay(date)), \(UsageFormatters.shortDate.string(from: date).lowercased())")
                        .font(.system(size: style.resetTiming))
                        .foregroundStyle(.secondary)
                }
                if let sourceNotice {
                    Text(sourceNotice)
                        .font(.system(size: style.resetTiming))
                        .foregroundStyle(.secondary)
                }
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                    GridRow {
                        DashboardMetric(title: usesAccountTokens ? "account tokens" : "local tokens",
                                        value: UsageFormatters.tokenCount(accountTokens ?? localDetails?.tokens))
                            .help(usesAccountTokens ? "Daily tokens reported for your account" : "Tokens recorded in local Codex logs")
                        DashboardMetric(title: history?.isPartial == true ? "recent requests" : "requests",
                                        value: localDetails?.requests.formatted() ?? "—")
                            .help("Requests recorded locally")
                    }
                    GridRow {
                        DashboardMetric(title: "est. cost",
                                        value: estimatedCost(localDetails), info: estimateNote)
                            .help(estimateNote ?? "Estimated Standard API token cost for supported models in local logs. Your actual billed amount is unavailable here.")
                        DashboardMetric(title: "model", value: localDetails?.newestModel ?? "—")
                            .help("Last model recorded locally")
                    }
                }
            }

            if let history, let models = history.today?.models, !models.isEmpty {
                modelSection(models, isPartial: history.isPartial, date: localDate)
            }
            if let days = accountDays ?? history?.days, !days.isEmpty {
                sevenDayChart(days, usesAccountTotals: accountDays != nil)
            }
        }
    }

    private func estimatedCost(_ activity: LocalCodexActivity?) -> String {
        guard history?.isPartial == false, let estimate = activity?.estimatedCost else { return "—" }
        return estimate.formatted(.currency(code: "USD"))
    }

    private func modelSection(_ models: [LocalCodexActivity.Model], isPartial: Bool, date: Date) -> some View {
        let total = models.reduce(0.0) { $0 + Double($1.tokens) }
        let shares = models.map { total > 0 ? Double($0.tokens) / total : 0 }
        let colors = models.indices.map { style.accent.opacity(0.30 + 0.70 * pow(0.5, Double($0))) }

        return VStack(alignment: .leading, spacing: style.modelHeadingGap) {
            HStack {
                dashboardHeading("models", size: style.heading)
                Spacer()
                let period = isPartial ? "recent activity" : Calendar.current.isDateInToday(date) ? "today"
                    : UsageFormatters.shortDate.string(from: date).lowercased()
                Text("local · \(period)")
                    .font(.system(size: style.resetTiming))
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: style.modelRowGap) {
                SegmentedUsageBar(height: 8, segmentWidth: 6) { count in
                    modelSegmentColors(count: count, shares: shares, colors: colors)
                }
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(models.enumerated()), id: \.element.id) { index, model in
                        let share = shares[index]
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 1)
                                .fill(colors[index])
                                .frame(width: 7, height: 7)
                                .accessibilityHidden(true)
                            Text(model.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            let tokens = Text(UsageFormatters.tokenCount(model.tokens))
                                .foregroundColor(.usageMutedText)
                            let modelShare = Text("\(Int((share * 100).rounded()))%").bold()
                            Text("\(tokens)\u{00A0}\u{00A0}\u{00A0}\(modelShare)")
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
                .font(.system(size: style.value))
            }
        }
    }

    private func modelSegmentColors(count: Int, shares: [Double], colors: [Color]) -> [Color] {
        let visible = shares.indices.filter { shares[$0] > 0 }.prefix(count)
        var result: [Color] = []
        var cumulativeShare = 0.0

        for (rank, index) in visible.enumerated() {
            cumulativeShare += shares[index]
            let modelsAfter = visible.count - rank - 1
            let proportionalEnd = Int((cumulativeShare * Double(count)).rounded())
            // Reserve one segment for each remaining model so a small share is still visible.
            let end = modelsAfter == 0 ? count : min(count - modelsAfter, max(result.count + 1, proportionalEnd))
            result.append(contentsOf: repeatElement(colors[index], count: end - result.count))
        }
        return result
    }

    private func sevenDayChart(_ days: [LocalCodexHistory.Day], usesAccountTotals: Bool) -> some View {
        let peak = max(1, days.compactMap(\.tokens).max() ?? 0)
        let known = days.compactMap(\.tokens)
        let scope = usesAccountTotals ? "account" : "local"
        let coverage = known.count < days.count && !known.isEmpty ? " · partial" : ""
        let total = known.reduce(Int64(0)) { sum, tokens in
            let (next, overflow) = sum.addingReportingOverflow(tokens)
            return overflow ? .max : next
        }
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                dashboardHeading("7 days", size: style.heading)
                Spacer()
                let sum = Text("∑")
                    .font(.system(size: style.resetTiming * 0.8))
                    .baselineOffset(style.resetTiming * 0.12)
                Text("\(sum) \(UsageFormatters.tokenCount(known.isEmpty ? nil : total)) \(scope) tokens\(coverage)")
                    .font(.system(size: style.resetTiming).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(days) { day in
                    let today = Calendar.current.isDateInToday(day.date)
                    let share = Double(day.tokens ?? 0) / Double(peak)
                    let filled = share > 0 ? max(1, Int((share * 32).rounded())) : 0
                    VStack(spacing: 4) {
                        VStack(spacing: 2) {
                            ForEach((0..<8).reversed(), id: \.self) { row in
                                HStack(spacing: 2) {
                                    ForEach(0..<4, id: \.self) { column in
                                        let fill = today ? style.accent : .white.opacity(0.34)
                                        RoundedRectangle(cornerRadius: 1)
                                            .fill(row * 4 + column < filled ? fill : .white.opacity(0.09))
                                            .frame(width: 6, height: 6)
                                    }
                                }
                            }
                        }
                        Text(UsageFormatters.tokenCount(day.tokens)).lineLimit(1).minimumScaleFactor(0.7)
                        Text(String(UsageFormatters.resetDay(day.date).prefix(1)).lowercased())
                            .foregroundStyle(today ? style.accent : .secondary)
                    }
                    .font(.system(size: style.secondary, weight: today ? .semibold : .regular).monospacedDigit())
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(UsageFormatters.shortDate.string(from: day.date))
                    .accessibilityValue(day.tokens.map { "\(UsageFormatters.tokenCount($0)) tokens" } ?? "Unavailable")
                    .help("\(UsageFormatters.shortDate.string(from: day.date)): \(UsageFormatters.tokenCount(day.tokens)) tokens")
                }
            }
        }
    }
}

struct DashboardMetric: View {
    @Environment(\.dashboardStyle) private var style
    let title: String
    let value: String
    var info: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(title)
                .font(.system(size: style.secondary))
                .foregroundStyle(.secondary)
                .fixedSize()
            Line()
                .stroke(Color.usageLeader, style: StrokeStyle(lineWidth: 1, dash: [1, 3]))
                .frame(maxWidth: .infinity)
                .frame(height: 1)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 2 }
                .accessibilityHidden(true)
            Text(value)
                .font(.system(size: style.value))
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.middle)
                .minimumScaleFactor(0.85)
                .layoutPriority(1)
            if let info {
                Image(systemName: "info.circle")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text(info))
                    .help(info)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.midY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            }
        }
    }
}

struct CodexCLISection: View {
    @Environment(\.dashboardStyle) private var style
    @ObservedObject var store: UsageStore
    let showsCheckButton: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            let installed = store.installedCodexVersion ?? "—"
            let latest = store.latestCodexRelease?.version.description ?? (store.isCheckingCodexUpdate ? "Checking…" : "—")
            if showsCheckButton {
                DetailRow(title: "Installed", value: installed)
                DetailRow(title: "Latest stable", value: latest)
            } else {
                dashboardHeading("codex cli", size: style.heading)
                DashboardMetric(title: "installed", value: installed)
                DashboardMetric(title: "latest", value: latest)
            }

            if let update = store.availableCodexUpdate {
                HStack {
                    if store.canInstallCodexUpdate {
                        Button(store.isInstallingCodexUpdate ? "Updating…" : "Update CLI") {
                            store.installCodexUpdateManually()
                        }
                        .disabled(store.isInstallingCodexUpdate || store.isInstallingUpdate)
                        Link("View release", destination: update.url)
                    } else {
                        Link("Update instructions", destination: CodexCLIUpdateService.instructions)
                    }
                }
                .font(.caption)
            }
            if let status = store.codexUpdateStatus {
                Text(status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if showsCheckButton {
                Button(store.isCheckingCodexUpdate ? "Checking…" : "Check for CLI Updates") {
                    store.checkCodexUpdatesManually()
                }
                .disabled(store.isCheckingCodexUpdate || store.isInstallingCodexUpdate || store.isInstallingUpdate)
            }
        }
    }
}
