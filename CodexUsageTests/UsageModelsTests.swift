import XCTest
import ServiceManagement
import SwiftUI
@testable import CodexUsage

final class WeeklyUsageLevelTests: XCTestCase {
    func testWarningThresholdsAndDepletedLabel() {
        XCTAssertEqual(WeeklyUsageLevel(remaining: 21, isStale: false), .normal)
        XCTAssertEqual(WeeklyUsageLevel(remaining: 20, isStale: false), .low)
        XCTAssertEqual(WeeklyUsageLevel(remaining: 11, isStale: false), .low)
        XCTAssertEqual(WeeklyUsageLevel(remaining: 10, isStale: false), .critical)
        XCTAssertEqual(WeeklyUsageLevel(remaining: 1, isStale: false).label, "running out")
        XCTAssertEqual(WeeklyUsageLevel(remaining: 0, isStale: false).label, "depleted")
        XCTAssertNil(WeeklyUsageLevel(remaining: 0, isStale: true).label)
    }
}

final class AccountTokenHistoryTests: XCTestCase {
    func testSparseAccountHistoryPreservesUnknownAndZeroDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let today = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-03-09T02:00:00Z"))
        let response = try JSONDecoder().decode(AccountUsageResponse.self, from: Data("""
        {"summary":{"lifetimeTokens":10000},"dailyUsageBuckets":[
            {"startDate":"2026-03-08","tokens":2400},
            {"startDate":"2026-03-02","tokens":1500},
            {"startDate":"2026-03-03","tokens":0},
            {"startDate":"2026-03-05","tokens":null},
            {"startDate":"2026-03-06","tokens":-1},
            {"startDate":"2026-03-09","tokens":500},null]}
        """.utf8))

        let days = try XCTUnwrap(response.recentTokenDays(endingAt: today, calendar: calendar))
        XCTAssertEqual(days.map { calendar.component(.day, from: $0.date) }, [2, 3, 4, 5, 6, 7, 8])
        XCTAssertEqual(days.map(\.tokens), [1500, 0, nil, nil, nil, nil, 2400])
        let cached = try JSONDecoder().decode(AccountUsageResponse.self, from: JSONEncoder().encode(response))
        XCTAssertEqual(cached.recentTokenDays(endingAt: today, calendar: calendar), days)
    }

    func testMissingAndOutOfWindowAccountBucketsAllowLocalFallback() throws {
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-16T17:00:00Z"))
        for json in [
            #"{"summary":{"lifetimeTokens":10000}}"#,
            #"{"summary":{"lifetimeTokens":10000},"dailyUsageBuckets":null}"#,
            #"{"summary":{"lifetimeTokens":10000},"dailyUsageBuckets":[]}"#,
            #"{"summary":{"lifetimeTokens":10000},"dailyUsageBuckets":[{"startDate":"2026-12-01","tokens":25}]}"#,
            #"{"summary":{"lifetimeTokens":10000},"dailyUsageBuckets":{}}"#,
            #"{"summary":{"lifetimeTokens":10000},"dailyUsageBuckets":[{"startDate":"2026-12-16","tokens":"invalid"}]}"#,
        ] {
            let response = try JSONDecoder().decode(AccountUsageResponse.self, from: Data(json.utf8))
            XCTAssertNil(response.recentTokenDays(endingAt: date))
            XCTAssertEqual(response.summary.lifetimeTokens, 10000)
        }
    }

    func testAccountMetricsIncludeReportedLifetimeStatsAndOmitUnavailableValues() throws {
        let decoder = JSONDecoder()
        let full = try decoder.decode(AccountUsageResponse.self, from: Data(
            #"{"summary":{"lifetimeTokens":144000000000,"currentStreakDays":1,"peakDailyTokens":2410000000,"longestStreakDays":80,"longestRunningTurnSec":8400}}"#.utf8
        ))
        let metrics = UsageFormatters.accountMetrics(full.summary)
        XCTAssertEqual(metrics.map(\.title), ["lifetime", "current streak", "peak day", "longest streak", "longest turn"])
        XCTAssertEqual(metrics.map(\.value), ["144B", "1 day", UsageFormatters.tokenCount(2_410_000_000), "80 days", "2h 20m"])

        let sparse = try decoder.decode(AccountUsageResponse.self, from: Data(
            #"{"summary":{"lifetimeTokens":-1,"currentStreakDays":0,"longestRunningTurnSec":43}}"#.utf8
        ))
        XCTAssertEqual(UsageFormatters.accountMetrics(sparse.summary).map(\.title), ["current streak", "longest turn"])
        XCTAssertEqual(UsageFormatters.accountMetrics(sparse.summary).map(\.value), ["0 days", "43s"])
    }
}

final class UpdateCheckServiceTests: XCTestCase {
    func testCodexCLIRejectsPrereleaseAndMalformedVersion() throws {
        let stable = Data(#"{"tag_name":"rust-v0.174.0","draft":false,"prerelease":false}"#.utf8)
        XCTAssertEqual(try CodexCLIUpdateService.release(from: stable)?.version.description, "0.174.0")
        let prerelease = Data(#"{"tag_name":"rust-v0.175.0-alpha.1","draft":false,"prerelease":true}"#.utf8)
        XCTAssertNil(try CodexCLIUpdateService.release(from: prerelease))
        let malformed = Data(#"{"tag_name":"rust-v+0.175.0","draft":false,"prerelease":false}"#.utf8)
        XCTAssertThrowsError(try CodexCLIUpdateService.release(from: malformed))
        XCTAssertEqual(CodexCLIUpdateService.versionText(from: "codex-cli 0.174.0\n"), "0.174.0")
        let bundledVersion = CodexCLIUpdateService.versionText(from: "codex-cli 0.174.0-alpha.17\n")
        XCTAssertEqual(bundledVersion, "0.174.0-alpha.17")
        XCTAssertNil(bundledVersion.flatMap(SemanticVersion.init))
        XCTAssertNil(CodexCLIUpdateService.versionText(from: "codex-cli 0.174.0\nunexpected output"))
        XCTAssertTrue(CodexCLIUpdateService.isBundled("/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"))
        XCTAssertTrue(CodexCLIUpdateService.isBundled("/Applications/Codex.app/Contents/Resources/codex"))
        XCTAssertFalse(CodexCLIUpdateService.isBundled("/opt/homebrew/bin/codex"))
    }

    func testOfficialUpdateCommandTargetsSelectedStandaloneCLI() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cli = directory.appendingPathComponent("codex")
        let fixture = """
        #!/bin/sh
        case "$*" in
          --version)
            if [ -f "${0%/*}/updated" ]; then echo "codex-cli 0.174.0"; else echo "codex-cli 0.173.0"; fi ;;
          'update --help') echo "Usage: codex update [OPTIONS]" ;;
          update) /usr/bin/touch "${0%/*}/updated" ;;
          *) exit 1 ;;
        esac
        """
        try fixture.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let installedBefore = try await CodexCLIUpdateService.installedVersion(at: cli.path)
        let supported = await CodexCLIUpdateService.supportsUpdate(at: cli.path)
        XCTAssertEqual(installedBefore?.description, "0.173.0")
        XCTAssertTrue(supported)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("updated").path))
        try await CodexCLIUpdateService.install(at: cli.path)
        let installedAfter = try await CodexCLIUpdateService.installedVersion(at: cli.path)
        XCTAssertEqual(installedAfter?.description, "0.174.0")
    }
    func testFindsNewerGitHubRelease() throws {
        let data = Data(
            #"{"tag_name":"v1.0.19","html_url":"https://github.com/asetho/ChatGPT-Usage/releases/tag/v1.0.19"}"#.utf8
        )

        let update = try UpdateCheckService.availableUpdate(from: data, currentVersion: "1.0.18")

        XCTAssertEqual(update?.version, "1.0.19")
        XCTAssertEqual(
            update?.releaseURL.absoluteString,
            "https://github.com/asetho/ChatGPT-Usage/releases/tag/v1.0.19"
        )
    }

    func testIgnoresCurrentOrOlderRelease() throws {
        let current = Data(
            #"{"tag_name":"v1.0.18","html_url":"https://github.com/asetho/ChatGPT-Usage/releases/tag/v1.0.18"}"#.utf8
        )
        let older = Data(
            #"{"tag_name":"v1.0.17","html_url":"https://github.com/asetho/ChatGPT-Usage/releases/tag/v1.0.17"}"#.utf8
        )

        XCTAssertNil(try UpdateCheckService.availableUpdate(from: current, currentVersion: "1.0.18"))
        XCTAssertNil(try UpdateCheckService.availableUpdate(from: older, currentVersion: "1.0.18"))
    }

    func testRejectsUnexpectedReleaseHost() throws {
        let data = Data(
            #"{"tag_name":"v1.0.19","html_url":"https://example.com/download"}"#.utf8
        )

        XCTAssertThrowsError(try UpdateCheckService.availableUpdate(from: data, currentVersion: "1.0.18"))
    }
}

@MainActor
final class UsageStoreTests: XCTestCase {
    func testRestoresSavedActivityAndRefreshesItWhenQuotaFails() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = UsageCache(directory: directory)
        let source = LocalCodexHistory.home.path + "\n" + TimeZone.current.identifier
        let day = Calendar.current.startOfDay(for: Date())
        let dates = (0..<7).reversed().compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: day) }
        let saved = LocalCodexHistory(today: nil, days: dates.map { .init(date: $0, tokens: 10) }, isPartial: false)
        let refreshed = LocalCodexHistory(today: nil, days: dates.map { .init(date: $0, tokens: 20) }, isPartial: false)
        cache.write(saved, name: "activity", source: source)
        let otherSource: (value: LocalCodexHistory, savedAt: Date)? = cache.read("activity", source: "other")
        XCTAssertNil(otherSource)
        let read = expectation(description: "Read local history after requesting quota")
        let store = UsageStore(cache: cache, readHistory: {
            read.fulfill()
            return refreshed
        }, fetchSnapshot: { throw CodexUsageError.timedOut })
        XCTAssertEqual(store.localHistory, saved)
        XCTAssertNotNil(store.savedHistoryAt)
        await store.refresh()?.value
        await fulfillment(of: [read], timeout: 2)
        XCTAssertEqual(store.localHistory, refreshed)
        XCTAssertNil(store.savedHistoryAt)
        XCTAssertNotNil(store.errorMessage)
    }

    func testManualUpdateCheckDistinguishesMalformedCurrentAndNewerReleases() async {
        func release(_ tag: String) -> Data {
            Data("""
                {"tag_name":"\(tag)","html_url":"https://github.com/asetho/ChatGPT-Usage/releases/tag/\(tag)"}
                """.utf8)
        }

        var response = Data("{".utf8)
        let store = UsageStore(fetchUpdate: { _ in
            try UpdateCheckService.availableUpdate(from: response, currentVersion: "1.0.18")
        })

        await store.checkForUpdatesManually()?.value
        XCTAssertFalse(store.isUpToDate)
        XCTAssertNil(store.availableUpdate)
        XCTAssertEqual(store.updateCheckStatus, "Unable to check for updates right now.")

        response = release("v1.0.18")
        await store.checkForUpdatesManually()?.value
        XCTAssertTrue(store.isUpToDate)
        XCTAssertNil(store.availableUpdate)
        XCTAssertNil(store.updateCheckStatus)

        response = release("v1.0.19")
        await store.checkForUpdatesManually()?.value
        XCTAssertFalse(store.isUpToDate)
        XCTAssertEqual(store.availableUpdate?.version, "1.0.19")
        XCTAssertEqual(store.updateCheckStatus, "Version 1.0.19 is available.")
    }

    func testFailureKeepsLastQuotaAndRecoveryClearsStaleState() async throws {
        let snapshot = makeSnapshot()
        var shouldFail = false
        let store = UsageStore {
            if shouldFail { throw CodexUsageError.timedOut }
            return snapshot
        }

        await store.refresh()?.value
        XCTAssertEqual(store.menuBarPercentage(showsUsed: false), "60%")
        XCTAssertEqual(store.menuBarPercentage(showsUsed: true), "40%")
        XCTAssertTrue(store.statusDescription(showsUsed: true).contains("40% used"))
        XCTAssertEqual(store.menuBarTooltip(showsUsed: true)?.amount, "40%")
        XCTAssertEqual(store.menuBarTooltip(showsUsed: true)?.caption, "used this week")
        XCTAssertFalse(store.isStale)

        shouldFail = true
        await store.refresh()?.value
        XCTAssertEqual(store.snapshot, snapshot)
        XCTAssertEqual(store.menuBarPercentage(showsUsed: false), "60% !")
        XCTAssertEqual(store.menuBarPercentage(showsUsed: true), "40% !")
        XCTAssertTrue(store.statusDescription(showsUsed: false).contains("Stale data"))
        XCTAssertEqual(store.menuBarTooltip(showsUsed: false)?.details.first, "Stale data")

        shouldFail = false
        await store.refresh()?.value
        XCTAssertFalse(store.isStale)
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.menuBarPercentage(showsUsed: false), "60%")
    }

    func testOldSnapshotIsStaleEvenWithoutRefreshError() async {
        let store = UsageStore { self.makeSnapshot(fetchedAt: Date().addingTimeInterval(-180)) }
        await store.refresh()?.value

        XCTAssertTrue(store.isStale)
        XCTAssertEqual(store.menuBarPercentage(showsUsed: false), "60% !")
    }

    func testCreditWarningDisappearsWhenUsageDataBecomesStale() async {
        let snapshot = makeSnapshot(
            ordinaryUsageAllowed: false,
            credits: CreditsSnapshot(hasCredits: true, unlimited: false, balance: "12.01")
        )
        var shouldFail = false
        let store = UsageStore {
            if shouldFail { throw CodexUsageError.timedOut }
            return snapshot
        }

        await store.refresh()?.value
        XCTAssertTrue(store.creditsMayBeUsed)
        XCTAssertTrue(store.statusDescription(showsUsed: false).hasPrefix("13 credits left."))
        let tooltip = store.menuBarTooltip(showsUsed: false)
        XCTAssertEqual(tooltip?.amount, "13")
        XCTAssertEqual(tooltip?.caption, "credits left")
        let updated = UsageFormatters.fullDateTime.string(from: snapshot.fetchedAt)
        XCTAssertEqual(tooltip?.details, [
            "Eligible requests may use credits.",
            "Updated \(updated)"
        ])
        shouldFail = true
        await store.refresh()?.value
        XCTAssertFalse(store.creditsMayBeUsed)
        XCTAssertFalse(store.statusDescription(showsUsed: false).contains("credits"))
    }

    func testWeeklyTooltipShowsAvailableCreditsSeparatelyFromUsage() async {
        let snapshot = makeSnapshot(
            ordinaryUsageAllowed: true,
            credits: CreditsSnapshot(hasCredits: true, unlimited: false, balance: "12.01")
        )
        let store = UsageStore(fetchSnapshot: { snapshot })

        XCTAssertNil(store.menuBarTooltip(showsUsed: false))
        await store.refresh()?.value
        let tooltip = store.menuBarTooltip(showsUsed: false)
        XCTAssertEqual(tooltip?.amount, "60%")
        XCTAssertEqual(tooltip?.caption, "left this week")
        XCTAssertEqual(tooltip?.details.last, "13 credits available")
    }

    private func makeSnapshot(fetchedAt: Date = Date(), ordinaryUsageAllowed: Bool? = nil,
                              credits: CreditsSnapshot? = nil) -> CodexUsageSnapshot {
        let limits = RateLimitSnapshot(
            limitId: "codex", limitName: nil,
            primary: RateLimitWindow(usedPercent: 40, windowDurationMins: 10_080, resetsAt: nil),
            secondary: nil, credits: credits, individualLimit: nil, planType: "pro", rateLimitReachedType: nil
        )
        return CodexUsageSnapshot(
            defaultRateLimits: limits, rateLimitsById: ["codex": limits],
            rateLimitResetCredits: nil, accountUsage: nil, fetchedAt: fetchedAt,
            ordinaryUsageAllowed: ordinaryUsageAllowed
        )
    }
}

@MainActor
final class AppSettingsTests: XCTestCase {
    func testDashboardAccentPersistsAndCanReset() async {
        let defaults = InMemoryDefaults()
        let login = FakeLoginItem()
        let settings = AppSettings(defaults: defaults, loginItem: login)
        XCTAssertEqual(settings.dashboardAccentColor, .usageAccent)

        settings.setDashboardAccentColor(Color(.sRGB, red: 0.65, green: 0.3, blue: 0.8))
        let reloaded = AppSettings(defaults: defaults, loginItem: login)
        XCTAssertEqual(reloaded.dashboardAccentColor, settings.dashboardAccentColor)
        XCTAssertNotEqual(reloaded.dashboardAccentColor, .usageAccent)

        reloaded.resetDashboardAccentColor()
        XCTAssertEqual(reloaded.dashboardAccentColor, .usageAccent)
        XCTAssertEqual(AppSettings(defaults: defaults, loginItem: login).dashboardAccentColor, .usageAccent)
    }

    func testAutomaticUpdatesAreIndependentOptInsAndTimeFormatPersists() async {
        let defaults = InMemoryDefaults()
        let login = FakeLoginItem()
        let settings = AppSettings(defaults: defaults, loginItem: login)
        XCTAssertFalse(settings.autoUpdateCodex)
        XCTAssertFalse(settings.autoUpdateApp)
        XCTAssertFalse(settings.showsWeeklyUsageUsed)
        XCTAssertFalse(settings.claimAutomaticAppUpdate(version: "1.0.39"))
        settings.autoUpdateCodex = true
        settings.uses24HourTime = true
        settings.showsWeeklyUsageUsed = true
        let reloaded = AppSettings(defaults: defaults, loginItem: login)
        XCTAssertTrue(reloaded.autoUpdateCodex)
        XCTAssertFalse(reloaded.autoUpdateApp)
        XCTAssertTrue(reloaded.uses24HourTime)
        XCTAssertTrue(reloaded.showsWeeklyUsageUsed)
        reloaded.autoUpdateCodex = false
        reloaded.autoUpdateApp = true
        let again = AppSettings(defaults: defaults, loginItem: login)
        XCTAssertFalse(again.autoUpdateCodex)
        XCTAssertTrue(again.autoUpdateApp)
        XCTAssertTrue(again.claimAutomaticAppUpdate(version: "1.0.39"))
        XCTAssertFalse(AppSettings(defaults: defaults, loginItem: login).claimAutomaticAppUpdate(version: "1.0.39"))
        XCTAssertTrue(again.claimAutomaticAppUpdate(version: "1.0.40"))
    }
    func testDetectsCodexOnPathAndRejectsDirectories() async throws {
        let directory = try makeDirectory()
        let executable = try makeExecutable(at: directory.appendingPathComponent("codex"))

        XCTAssertEqual(CodexExecutableLocator.find(
            environment: ["PATH": "relative/path:\(directory.path)"],
            applicationURLs: [], standardPaths: []
        ), executable.path)
        XCTAssertNil(CodexExecutableLocator.executable(at: directory))
        XCTAssertNil(CodexExecutableLocator.find(
            environment: ["PATH": "relative/path"], applicationURLs: [], standardPaths: []
        ))
    }

    func testDetectsCurrentAndLegacyAppBundles() async throws {
        for relativePath in ["Contents/Resources/codex-cli/bin/codex", "Contents/Resources/codex"] {
            let app = try makeDirectory().appendingPathComponent("ChatGPT.app")
            let executable = try makeExecutable(at: app.appendingPathComponent(relativePath))

            XCTAssertEqual(CodexExecutableLocator.find(
                environment: [:], applicationURLs: [app], standardPaths: []
            ), executable.path)
            XCTAssertEqual(CodexExecutableLocator.executable(at: app), executable.path)
        }
    }

    func testExecutableSelectionPersistsAndCanReturnToAutomatic() async throws {
        let defaults = InMemoryDefaults()
        let login = FakeLoginItem()
        let settings = AppSettings(defaults: defaults, loginItem: login)
        let executable = try makeExecutable(at: makeDirectory().appendingPathComponent("codex"))

        XCTAssertTrue(settings.selectExecutable(at: executable))
        let reloaded = AppSettings(defaults: defaults, loginItem: login)
        XCTAssertEqual(reloaded.codexExecutablePath, executable.path)
        XCTAssertFalse(settings.selectExecutable(at: executable.deletingLastPathComponent()))
        XCTAssertEqual(settings.codexExecutablePath, executable.path)

        settings.useAutomaticDetection()
        XCTAssertNil(settings.codexExecutablePath)
        XCTAssertNil(AppSettings(defaults: defaults, loginItem: login).codexExecutablePath)
    }

    func testLoginToggleReflectsApprovalAndSystemChanges() async {
        let login = FakeLoginItem()
        let settings = AppSettings(defaults: InMemoryDefaults(), loginItem: login)
        settings.setLaunchAtLogin(true)
        XCTAssertTrue(settings.launchAtLogin)
        XCTAssertTrue(settings.loginNeedsApproval)

        login.status = .enabled
        settings.reloadLoginStatus()
        XCTAssertFalse(settings.loginNeedsApproval)

        settings.setLaunchAtLogin(false)
        XCTAssertFalse(settings.launchAtLogin)
        XCTAssertEqual(login.status, .notRegistered)
    }

    func testFailedLoginRegistrationDoesNotShowEnabled() async {
        let login = FakeLoginItem()
        login.shouldFail = true
        let settings = AppSettings(defaults: InMemoryDefaults(), loginItem: login)
        settings.setLaunchAtLogin(true)

        XCTAssertFalse(settings.launchAtLogin)
        XCTAssertNotNil(settings.loginError)
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func makeExecutable(at url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 0\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }
}

private final class FakeLoginItem: LoginItemManaging {
    var status: SMAppService.Status = .notRegistered
    var shouldFail = false

    func register() throws {
        if shouldFail { throw CodexUsageError.launchFailed("Test registration failure") }
        status = .requiresApproval
    }

    func unregister() throws { status = .notRegistered }
}

private final class InMemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) { values.removeValue(forKey: key) }
}

final class UsageModelsTests: XCTestCase {
    func testWeeklyPaceAndThursdayLabel() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-06T12:00:00Z"))
        let reset = now.addingTimeInterval(4 * 86_400)
        let window = RateLimitWindow(usedPercent: 60, windowDurationMins: 10_080,
                                     resetsAt: Int64(reset.timeIntervalSince1970))
        let pace = try XCTUnwrap(WeeklyUsagePace(window: window, fetchedAt: now))
        XCTAssertEqual(pace.pointsAhead, 17)
        XCTAssertEqual(pace.projectedExhaustion, now.addingTimeInterval(2 * 86_400))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        XCTAssertEqual(UsageFormatters.resetDay(reset, calendar: calendar), "thur")
        XCTAssertEqual(UsageFormatters.resetDay(now, calendar: calendar), "sun")
    }

    func testLocalActivityCountsOnlyNewTokenReportsAndPricesCachedInput() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-05T12:00:00Z"))
        let context = #"{"timestamp":"2026-12-05T11:00:00Z","type":"turn_context","payload":{"model":"gpt-6.2-sol"}}"#
        let tokens = #"{"timestamp":"2026-12-05T11:10:00.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":120},"last_token_usage":{"total_tokens":120,"input_tokens":100,"cached_input_tokens":50,"output_tokens":20}}}}"#
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let start = calendar.startOfDay(for: now)
        var log = LocalCodexActivity.SessionLog()
        for line in [context, tokens, tokens] {
            log.ingest(Data(line.utf8), from: start, through: now, calendar: calendar)
        }
        let activity = try XCTUnwrap(log.days[start])
        XCTAssertEqual(activity.requests, 1)
        XCTAssertEqual(activity.models, [.init(name: "gpt-6.2-sol", tokens: 120)])
        XCTAssertEqual(try XCTUnwrap(activity.estimatedCost), 0.000305, accuracy: 0.0000001)

        let previousSol = context.replacingOccurrences(of: "gpt-6.2-sol", with: "gpt-6-sol")
        let shortReport = tokens.replacingOccurrences(of: #""total_token_usage":{"total_tokens":120}"#,
                                                        with: #""total_token_usage":{"total_tokens":240}"#)
        let longReport = #"{"timestamp":"2026-12-05T11:30:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":310240},"last_token_usage":{"total_tokens":310000,"input_tokens":300000,"cached_input_tokens":200000,"output_tokens":10000}}}}"#
        for line in [previousSol, shortReport, longReport] {
            log.ingest(Data(line.utf8), from: start, through: now, calendar: calendar)
        }
        let mixed = try XCTUnwrap(log.days[start])
        XCTAssertEqual(mixed.requests, 3)
        XCTAssertEqual(mixed.models.map(\.name), ["gpt-6-sol", "gpt-6.2-sol"])
        XCTAssertEqual(try XCTUnwrap(mixed.estimatedCost), 0.630615, accuracy: 0.0000001)

        let astra = context.replacingOccurrences(of: "gpt-6.2-sol", with: "gpt-6.3-astra")
        let astraShort = shortReport.replacingOccurrences(of: #""total_token_usage":{"total_tokens":240}"#,
                                                           with: #""total_token_usage":{"total_tokens":310360}"#)
        let astraLong = longReport.replacingOccurrences(of: #""total_token_usage":{"total_tokens":310240}"#,
                                                         with: #""total_token_usage":{"total_tokens":620360}"#)
        for line in [astra, astraShort, astraLong] {
            log.ingest(Data(line.utf8), from: start, through: now, calendar: calendar)
        }
        let withAstra = try XCTUnwrap(log.days[start])
        XCTAssertEqual(withAstra.requests, 5)
        XCTAssertEqual(try XCTUnwrap(withAstra.estimatedCost), 0.630615 + 0.00122 + 2.36, accuracy: 0.0000001)

        let terra = context.replacingOccurrences(of: "gpt-6.2-sol", with: "gpt-5.6-terra")
        let terraShort = shortReport.replacingOccurrences(of: #""total_token_usage":{"total_tokens":240}"#,
                                                           with: #""total_token_usage":{"total_tokens":620480}"#)
        let terraLong = longReport.replacingOccurrences(of: #""total_token_usage":{"total_tokens":310240}"#,
                                                         with: #""total_token_usage":{"total_tokens":930480}"#)
        for line in [terra, terraShort, terraLong] {
            log.ingest(Data(line.utf8), from: start, through: now, calendar: calendar)
        }
        let withTerra = try XCTUnwrap(log.days[start])
        XCTAssertEqual(withTerra.requests, 7)
        XCTAssertEqual(try XCTUnwrap(withTerra.estimatedCost),
                       0.630615 + 0.00122 + 2.36 + 0.00035 + 0.66, accuracy: 0.0000001)
        XCTAssertFalse(withTerra.isCostPartial)

        let unpricedContext = context.replacingOccurrences(of: "gpt-6.2-sol", with: "unpriced-model")
        let unpricedTokens = tokens.replacingOccurrences(of: #""total_token_usage":{"total_tokens":120}"#,
                                                          with: #""total_token_usage":{"total_tokens":930600}"#)
        for line in [unpricedContext, unpricedTokens] {
            log.ingest(Data(line.utf8), from: start, through: now, calendar: calendar)
        }
        let partial = try XCTUnwrap(log.days[start])
        XCTAssertEqual(partial.requests, 8)
        XCTAssertEqual(partial.estimatedCost, withTerra.estimatedCost)
        XCTAssertTrue(partial.isCostPartial)
        let restored = try JSONDecoder().decode(LocalCodexActivity.self, from: JSONEncoder().encode(partial))
        XCTAssertEqual(restored.estimatedCost, withTerra.estimatedCost)
        XCTAssertTrue(restored.isCostPartial)
    }

    func testStandardRatesForDocumentedCodexModels() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-05T12:00:00Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let day = calendar.startOfDay(for: now)
        let tokenReport = #"{"timestamp":"2026-12-05T11:10:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":120000},"last_token_usage":{"total_tokens":120000,"input_tokens":100000,"cached_input_tokens":50000,"output_tokens":20000}}}}"#
        let cases: [(String, Double)] = [
            ("gpt-6.3-astra", 1.22), ("gpt-6.2-astra", 1.22), ("gpt-6-astra", 1.55),
            ("gpt-6.2-sol", 0.305), ("gpt-6.1-sol", 0.305), ("gpt-6-sol", 0.31),
            ("gpt-6.1-terra", 0.1525), ("gpt-6-luna", 0.0155),
            ("gpt-5.6-sol", 0.875), ("gpt-5.6", 0.875), ("gpt-5.6-terra", 0.35),
            ("gpt-5.6-luna", 0.035), ("gpt-5.5", 0.875), ("gpt-5.5-2026-04-23", 0.875),
            ("gpt-5.4", 0.4375), ("gpt-5.4-2026-03-05", 0.4375),
            ("gpt-5.4-mini", 0.13125), ("gpt-5.4-mini-2026-03-17", 0.13125), ("gpt-5.3-codex", 0.37625)
        ]
        for (model, expected) in cases {
            let context = #"{"timestamp":"2026-12-05T11:00:00Z","type":"turn_context","payload":{"model":"\#(model)"}}"#
            var log = LocalCodexActivity.SessionLog()
            for line in [context, tokenReport] {
                log.ingest(Data(line.utf8), from: day, through: now, calendar: calendar)
            }
            let activity = try XCTUnwrap(log.days[day], model)
            XCTAssertEqual(try XCTUnwrap(activity.estimatedCost, model), expected, accuracy: 0.0000001, model)
            XCTAssertFalse(activity.isCostPartial, model)
        }
    }

    func testLocalHistoryIncludesResumedAndArchivedSessionsAndContinuesAnAppend() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-11T18:00:00Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let sessions = home.appendingPathComponent("sessions/2026/11/20")
        let archive = home.appendingPathComponent("archived_sessions")
        for folder in [sessions, archive] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let name = "rollout-2026-11-20T12-00-00-\(UUID().uuidString).jsonl"
        let active = sessions.appendingPathComponent(name)
        let copy = archive.appendingPathComponent(name)
        let archived = archive.appendingPathComponent("rollout-2026-11-19T12-00-00-\(UUID().uuidString).jsonl")
        let context = #"{"timestamp":"2026-12-09T23:59:00Z","type":"turn_context","payload":{"model":"gpt-6.2-sol"}}"#
        func tokens(_ date: String, _ total: Int, _ last: Int) -> String {
            #"{"timestamp":"\#(date)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\#(total)},"last_token_usage":{"total_tokens":\#(last)}}}}"#
        }
        func write(_ contents: String, to path: URL) throws {
            try Data(contents.utf8).write(to: path)
            try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: path.path)
        }
        // Thursday in UTC is still Wednesday in New York at this event's timestamp.
        let wed = tokens("2026-12-10T01:00:00Z", 100, 100)
        let thu = tokens("2026-12-10T12:00:00Z", 170, 70)
        let fri = tokens("2026-12-11T12:00:00Z", 210, 40)
        let contents = [context, wed, thu, fri].joined(separator: "\n")
        try write(contents, to: active)
        try write(contents, to: copy)
        try write(tokens("2026-12-10T16:00:00Z", 20, 20) + "\n", to: archived)

        let index = LocalCodexLogIndex()
        let initial = await index.read(home: home, now: now, calendar: calendar)
        XCTAssertEqual(initial?.days.map(\.tokens), [0, 0, 0, 0, 100, 90, 0])
        XCTAssertEqual(initial?.isPartial, false)

        let handle = try FileHandle(forWritingTo: active)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(("\n" + fri + "\n").utf8))
        try handle.close()
        let updated = await index.read(home: home, now: now, calendar: calendar)
        XCTAssertEqual(updated?.days.map(\.tokens), [0, 0, 0, 0, 100, 90, 40])
        XCTAssertEqual(updated?.today?.requests, 1)
        XCTAssertEqual(updated?.today?.models, [.init(name: "gpt-6.2-sol", tokens: 40)])
    }
    func testUpdateAgeLabelsStayCompact() {
        let now = Date()
        XCTAssertEqual(UsageFormatters.updateAgeLabel(now, now: now), "just now")
        XCTAssertEqual(UsageFormatters.updateAgeLabel(now.addingTimeInterval(-300), now: now), "5m ago")
        XCTAssertEqual(UsageFormatters.updateAgeLabel(now.addingTimeInterval(-7_200), now: now), "2h ago")
        XCTAssertEqual(UsageFormatters.updateAgeLabel(now.addingTimeInterval(-172_800), now: now), "2d ago")
    }

    func testRemainingPercentageIsClamped() {
        XCTAssertEqual(RateLimitWindow(usedPercent: 27, windowDurationMins: 300, resetsAt: nil).remainingPercent, 73)
        XCTAssertEqual(RateLimitWindow(usedPercent: -5, windowDurationMins: 300, resetsAt: nil).remainingPercent, 100)
        XCTAssertEqual(RateLimitWindow(usedPercent: 110, windowDurationMins: 300, resetsAt: nil).remainingPercent, 0)
    }

    func testSelectsFiveHourAndWeeklyWindowsByDuration() {
        let fiveHour = RateLimitWindow(usedPercent: 20, windowDurationMins: 300, resetsAt: nil)
        let weekly = RateLimitWindow(usedPercent: 40, windowDurationMins: 10_080, resetsAt: nil)
        let snapshot = RateLimitSnapshot(
            limitId: "codex",
            limitName: nil,
            primary: weekly,
            secondary: fiveHour,
            credits: nil,
            individualLimit: nil,
            planType: "pro",
            rateLimitReachedType: nil
        )

        XCTAssertEqual(snapshot.fiveHourWindow, fiveHour)
        XCTAssertEqual(snapshot.weeklyWindow, weekly)
    }

    func testDoesNotMislabelWeeklyOnlyWindowAsFiveHour() {
        let weekly = RateLimitWindow(usedPercent: 77, windowDurationMins: 10_080, resetsAt: nil)
        let snapshot = RateLimitSnapshot(
            limitId: "codex",
            limitName: nil,
            primary: weekly,
            secondary: nil,
            credits: nil,
            individualLimit: nil,
            planType: "pro",
            rateLimitReachedType: nil
        )

        XCTAssertNil(snapshot.fiveHourWindow)
        XCTAssertEqual(snapshot.weeklyWindow, weekly)
    }

    func testLunaReserveDisplayNameUsesLimitNameOrDictionaryKey() {
        let named = RateLimitSnapshot(
            limitId: nil,
            limitName: "gpt-reserve",
            primary: nil,
            secondary: nil,
            credits: nil,
            individualLimit: nil,
            planType: nil,
            rateLimitReachedType: nil
        )
        XCTAssertTrue(named.isLunaReserve)
        XCTAssertEqual(named.displayName, "Luna Reserve")

        let unnamed = RateLimitSnapshot(
            limitId: nil,
            limitName: nil,
            primary: nil,
            secondary: nil,
            credits: nil,
            individualLimit: nil,
            planType: nil,
            rateLimitReachedType: nil
        )
        let keyed = unnamed.usingLimitIdIfMissing("gpt-reserve")
        XCTAssertEqual(keyed.limitId, "gpt-reserve")
        XCTAssertTrue(keyed.isLunaReserve)
        XCTAssertEqual(keyed.displayName, "Luna Reserve")
    }

    func testDecodesCurrentRateLimitsPayload() throws {
        let json = #"""
        {
          "ordinaryUsageAllowed": true,
          "rateLimits": {
            "limitId": "codex",
            "limitName": null,
            "primary": {"usedPercent": 77, "windowDurationMins": 10080, "resetsAt": 1789808353},
            "secondary": null,
            "credits": {"hasCredits": false, "unlimited": false, "balance": "0"},
            "individualLimit": null,
            "planType": "pro",
            "rateLimitReachedType": null
          },
          "rateLimitsByLimitId": null,
          "rateLimitResetCredits": {
            "availableCount": 1,
            "credits": [
              {"expiresAt": 1791173941, "status": "available", "title": "Full reset"}
            ]
          }
        }
        """#.data(using: .utf8)!

        let response = try JSONDecoder().decode(RateLimitsResponse.self, from: json)

        XCTAssertEqual(response.ordinaryUsageAllowed, true)
        XCTAssertNil(response.rateLimits.fiveHourWindow)
        XCTAssertEqual(response.rateLimits.weeklyWindow?.remainingPercent, 23)
        XCTAssertEqual(response.rateLimits.credits?.balance, "0")
        XCTAssertEqual(response.rateLimitResetCredits?.availableCount, 1)
        XCTAssertEqual(response.rateLimitResetCredits?.nextExpiration, 1_791_173_941)
    }

    func testTokenFormattingUsesCompactUnits() {
        XCTAssertEqual(UsageFormatters.tokenCount(950), "950")
        XCTAssertEqual(UsageFormatters.tokenCount(1_500), "1.5K")
        XCTAssertEqual(UsageFormatters.tokenCount(2_000_000), "2M")
        XCTAssertEqual(UsageFormatters.tokenCount(10_200_000_000), "10.2B")
        XCTAssertEqual(UsageFormatters.tokenCount(978_400_000), "978M")
        XCTAssertEqual(UsageFormatters.tokenCount(77_550_000), "77.6M")
        XCTAssertEqual(UsageFormatters.tokenCount(1_290_000_000), "1.29B")
        XCTAssertEqual(UsageFormatters.tokenCount(2_750_000_000), "2.75B")
        XCTAssertEqual(UsageFormatters.tokenCount(11_400_000_000), "11.4B")
        XCTAssertEqual(UsageFormatters.tokenCount(999_500), "1M")
        XCTAssertEqual(UsageFormatters.tokenCount(999_499_999), "999M")
        XCTAssertEqual(UsageFormatters.tokenCount(999_500_000), "1B")
        XCTAssertEqual(UsageFormatters.tokenCount(0), "0")
        XCTAssertEqual(UsageFormatters.tokenCount(nil), "—")
    }

    func testCreditBalanceRoundsUpAndClampsToZero() {
        let locale = Locale(identifier: "en_US")
        XCTAssertEqual(UsageFormatters.creditBalance("60473.9179850000", locale: locale), "60,474")
        XCTAssertEqual(UsageFormatters.creditBalance("60473.001", locale: locale), "60,474")
        XCTAssertEqual(UsageFormatters.creditBalance("60473", locale: locale), "60,473")
        XCTAssertEqual(UsageFormatters.creditBalance("0.001", locale: locale), "1")
        XCTAssertEqual(UsageFormatters.creditBalance("0", locale: locale), "0")
        XCTAssertEqual(UsageFormatters.creditBalance("-1.25", locale: locale), "0")
        XCTAssertNil(UsageFormatters.creditBalance("invalid", locale: locale))
    }

    func testCreditWarningRequiresBackendDenialOfIncludedUsageAndPositiveBalance() {
        func snapshot(_ ordinaryUsageAllowed: Bool?, balance: String?, usedPercent: Int = 100,
                      hasCredits: Bool = true, unlimited: Bool = false) -> CodexUsageSnapshot {
            let limits = RateLimitSnapshot(
                limitId: "codex", limitName: nil,
                primary: RateLimitWindow(usedPercent: usedPercent, windowDurationMins: 300, resetsAt: nil),
                secondary: nil,
                credits: CreditsSnapshot(hasCredits: hasCredits, unlimited: unlimited, balance: balance),
                individualLimit: nil, planType: "pro", rateLimitReachedType: nil
            )
            return CodexUsageSnapshot(
                defaultRateLimits: limits, rateLimitsById: ["codex": limits],
                rateLimitResetCredits: nil, accountUsage: nil, fetchedAt: Date(),
                ordinaryUsageAllowed: ordinaryUsageAllowed
            )
        }

        XCTAssertFalse(snapshot(true, balance: "12").creditsMayBeUsed)
        XCTAssertFalse(snapshot(nil, balance: "12").creditsMayBeUsed)
        XCTAssertTrue(snapshot(false, balance: "12.5", usedPercent: 99).creditsMayBeUsed)
        XCTAssertFalse(snapshot(false, balance: "0.0").creditsMayBeUsed)
        XCTAssertFalse(snapshot(false, balance: "-1").creditsMayBeUsed)
        XCTAssertFalse(snapshot(false, balance: "invalid").creditsMayBeUsed)
        XCTAssertFalse(snapshot(false, balance: "12", hasCredits: false).creditsMayBeUsed)
        XCTAssertFalse(snapshot(false, balance: "12", unlimited: true).creditsMayBeUsed)
    }

    func testNearTermResetUsesTimeEvenAcrossMidnight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 7, day: 10, hour: 23))!
        let reset = calendar.date(byAdding: .hour, value: 2, to: now)!

        XCTAssertEqual(
            UsageFormatters.resetLabel(Int64(reset.timeIntervalSince1970), now: now),
            UsageFormatters.shortTime.string(from: reset)
        )
    }

    func testFullResetLabelIncludesDateAndTime() {
        let timestamp: Int64 = 1_789_808_353
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))

        XCTAssertEqual(
            UsageFormatters.fullResetLabel(timestamp),
            UsageFormatters.fullDateTime.string(from: date)
        )
    }

}

final class CodexUsageServiceTests: XCTestCase {
    private let validRateLimits = #"{"id":3,"result":{"rateLimits":{"limitId":"codex","limitName":null,"primary":{"usedPercent":25,"windowDurationMins":300,"resetsAt":null},"secondary":{"usedPercent":40,"windowDurationMins":10080,"resetsAt":null},"credits":{"hasCredits":false,"unlimited":false,"balance":"0"},"individualLimit":null,"planType":"pro","rateLimitReachedType":null},"rateLimitsByLimitId":null,"rateLimitResetCredits":{"availableCount":2}}}"#
    private let validUsage = #"{"id":4,"result":{"summary":{"currentStreakDays":3,"lifetimeTokens":1234},"dailyUsageBuckets":[]}}"#

    func testFetchesSnapshotFromAppServer() async throws {
        let executable = try makeServer(
            rateLimitsResponse: validRateLimits,
            usageResponse: validUsage
        )

        let snapshot = try await CodexUsageService.fetch(
            timeout: 2,
            executablePath: executable.path
        )

        XCTAssertEqual(snapshot.codexRateLimits.fiveHourWindow?.remainingPercent, 75)
        XCTAssertEqual(snapshot.codexRateLimits.weeklyWindow?.remainingPercent, 60)
        XCTAssertEqual(snapshot.rateLimitResetCredits?.availableCount, 2)
        XCTAssertEqual(snapshot.accountUsage?.summary.lifetimeTokens, 1_234)
    }

    func testTreatsUsageEndpointFailureAsOptional() async throws {
        let executable = try makeServer(
            rateLimitsResponse: validRateLimits,
            usageResponse: #"{"id":4,"error":{"message":"usage unavailable"}}"#
        )

        let snapshot = try await CodexUsageService.fetch(
            timeout: 2,
            executablePath: executable.path
        )

        XCTAssertNil(snapshot.accountUsage)
        XCTAssertEqual(snapshot.codexRateLimits.fiveHourWindow?.remainingPercent, 75)
    }

    func testRetainsQuotaWhenTokenStatisticsNeverRespond() async throws {
        let executable = try makeServer(rateLimitsResponse: validRateLimits, usageResponse: "")
        let quotaArrived = expectation(description: "Quota arrives before optional statistics")
        let snapshot = try await CodexUsageService.fetch(
            timeout: 2, executablePath: executable.path, optionalUsageTimeout: 0.05
        ) { partial in
            XCTAssertEqual(partial.codexRateLimits.weeklyWindow?.remainingPercent, 60)
            XCTAssertNil(partial.accountUsage)
            quotaArrived.fulfill()
        }
        await fulfillment(of: [quotaArrived], timeout: 1)

        XCTAssertEqual(snapshot.codexRateLimits.weeklyWindow?.remainingPercent, 60)
        XCTAssertNil(snapshot.accountUsage)
    }

    func testRetainsQuotaAtOverallDeadline() async throws {
        let executable = try makeServer(rateLimitsResponse: validRateLimits, usageResponse: "")
        let snapshot = try await CodexUsageService.fetch(
            timeout: 0.2, executablePath: executable.path, optionalUsageTimeout: 2
        )

        XCTAssertEqual(snapshot.codexRateLimits.weeklyWindow?.remainingPercent, 60)
        XCTAssertNil(snapshot.accountUsage)
    }

    func testMalformedOptionalStatisticsDoNotHideQuota() async throws {
        let executable = try makeServer(
            rateLimitsResponse: validRateLimits,
            usageResponse: #"{"id":4,"result":{"unexpected":true}}"#
        )
        let snapshot = try await CodexUsageService.fetch(timeout: 2, executablePath: executable.path)

        XCTAssertEqual(snapshot.codexRateLimits.weeklyWindow?.remainingPercent, 60)
        XCTAssertNil(snapshot.accountUsage)
    }

    func testRejectsMalformedRateLimitsResponse() async throws {
        let executable = try makeServer(
            rateLimitsResponse: #"{"id":3,"result":{"unexpected":true}}"#,
            usageResponse: validUsage
        )

        do {
            _ = try await CodexUsageService.fetch(
                timeout: 2,
                executablePath: executable.path
            )
            XCTFail("Expected an invalid response error")
        } catch CodexUsageError.invalidResponse {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testReportsProcessExitStatus() async throws {
        let executable = try makeExecutable(
            script: "#!/bin/sh\nprintf 'probe failed\\n' >&2\nexit 7\n"
        )

        do {
            _ = try await CodexUsageService.fetch(
                timeout: 2,
                executablePath: executable.path
            )
            XCTFail("Expected a process exit error")
        } catch CodexUsageError.processExited(let status, _) {
            XCTAssertEqual(status, 7)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testQuotaFailureRequiresSignInOnlyWhenCodexConfirmsIt() async throws {
        for (account, expected) in [
            (#"{"account":null,"requiresOpenaiAuth":true}"#, true),
            (#"{"account":null,"requiresOpenaiAuth":false}"#, false),
            (#"{"account":{"type":"apiKey"},"requiresOpenaiAuth":true}"#, false),
            (#"{"requiresOpenaiAuth":true}"#, false)
        ] {
            let executable = try makeServer(
                rateLimitsResponse: #"{"id":3,"error":{"message":"quota unavailable"}}"#,
                usageResponse: "",
                accountResponse: #"{"id":5,"result":\#(account)}"#
            )
            do {
                _ = try await CodexUsageService.fetch(timeout: 2, executablePath: executable.path)
                XCTFail("Expected quota fetch to fail")
            } catch CodexUsageError.signInRequired {
                XCTAssertTrue(expected, account)
            } catch CodexUsageError.server(let message) {
                XCTAssertFalse(expected, account)
                XCTAssertEqual(message, "quota unavailable")
            }
        }
    }

    func testTimesOutWhenServerDoesNotRespond() async throws {
        let executable = try makeExecutable(
            script: "#!/bin/sh\ntrap 'exit 0' TERM\nwhile IFS= read -r _; do :; done\n"
        )

        do {
            _ = try await CodexUsageService.fetch(
                timeout: 0.05,
                executablePath: executable.path
            )
            XCTFail("Expected a timeout error")
        } catch CodexUsageError.timedOut {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    private func makeServer(
        rateLimitsResponse: String,
        usageResponse: String,
        accountResponse: String = ""
    ) throws -> URL {
        try makeExecutable(
            script: """
            #!/bin/sh
            printf '%s\\n' '{"id":1,"result":{}}'
            printf '%s\\n' '\(rateLimitsResponse)'
            printf '%s\\n' '\(usageResponse)'
            while IFS= read -r request; do
                case "$request" in
                    *'"id":5'*) printf '%s\\n' '\(accountResponse)' ;;
                esac
            done
            """
        )
    }

    private func makeExecutable(script: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexUsageTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }

        let executable = directory.appendingPathComponent("fake-codex")
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: executable.path
        )
        return executable
    }
}
