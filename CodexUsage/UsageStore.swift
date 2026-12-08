import AppKit
import Foundation
import UserNotifications

struct MenuBarTooltipContent: Equatable {
    let amount: String
    let caption: String
    let details: [String]
}

@MainActor
final class UsageStore: ObservableObject {
    static let shared = UsageStore()
    private static let creditUseWarningLines = ["Included usage is unavailable.", "Eligible requests may use credits."]
    static let creditUseWarning = creditUseWarningLines.joined(separator: " ")

    @Published private(set) var snapshot: CodexUsageSnapshot?
    @Published private(set) var isRefreshing = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var availableUpdate: AvailableUpdate?
    @Published private(set) var isCheckingForUpdates = false
    @Published private(set) var isUpToDate = false
    @Published private(set) var updateCheckStatus: String?
    @Published private(set) var isInstallingUpdate = false
    @Published private(set) var updateInstallStatus: String?
    @Published private(set) var updateInstallError: String?
    @Published private(set) var installedCodexVersion: String?
    @Published private(set) var latestCodexRelease: CodexCLIRelease?
    @Published private(set) var availableCodexUpdate: CodexCLIRelease?
    @Published private(set) var isCodexBundled = false
    @Published private(set) var canInstallCodexUpdate = false
    @Published private(set) var isCheckingCodexUpdate = false
    @Published private(set) var isInstallingCodexUpdate = false
    @Published private(set) var codexUpdateStatus: String?

    private var refreshLoop: Task<Void, Never>?
    private var updateCheckLoop: Task<Void, Never>?
    private let fetchSnapshot: @MainActor () async throws -> CodexUsageSnapshot
    private let fetchUpdate: @MainActor (String) async throws -> AvailableUpdate?
    private var codexUpdatePath: String?
    private var didRequestNotificationPermission = false
    private var isNotifyingCodexUpdate = false
    private var attemptedCodexUpdate: CodexCLIRelease?

    private static let updateCheckIntervalNanoseconds: UInt64 = 12 * 60 * 60 * 1_000_000_000

    init(
        fetchUpdate: (@MainActor (String) async throws -> AvailableUpdate?)? = nil,
        fetchSnapshot: (@MainActor () async throws -> CodexUsageSnapshot)? = nil
    ) {
        self.fetchUpdate = fetchUpdate ?? { currentVersion in
            try await UpdateCheckService.fetchAvailableUpdate(currentVersion: currentVersion)
        }
        self.fetchSnapshot = fetchSnapshot ?? {
            try await CodexUsageService.fetch(executablePath: AppSettings.shared.codexExecutablePath)
        }
        updateInstallError = UpdateInstaller.takePreviousError()
    }

    var isStale: Bool {
        guard let snapshot else { return false }
        return errorMessage != nil || Date().timeIntervalSince(snapshot.fetchedAt) >= 120
    }

    func statusDescription(showsUsed: Bool) -> String {
        guard let snapshot else { return "ChatGPT usage unavailable" }
        var messages: [String] = []
        if creditsMayBeUsed {
            if let balance = creditWarningBalance {
                messages.append("\(balance) credits left.")
            }
            messages.append(Self.creditUseWarning)
        }
        if let weekly = snapshot.codexRateLimits.weeklyWindow {
            let percentage = weekly.displayedPercent(showsUsed: showsUsed)
            messages.append("ChatGPT weekly usage: \(percentage)% \(showsUsed ? "used" : "remaining").")
            if !creditsMayBeUsed, let availableCreditsText {
                messages.append("\(availableCreditsText).")
            }
        }
        guard !messages.isEmpty else { return "ChatGPT usage unavailable" }
        messages.append("Last updated \(UsageFormatters.fullDateTime.string(from: snapshot.fetchedAt)).")
        let freshness = isStale ? "Stale data. " : ""
        return freshness + messages.joined(separator: " ")
    }

    var creditsMayBeUsed: Bool {
        !isStale && snapshot?.creditsMayBeUsed == true
    }

    private var creditWarningBalance: String? {
        creditsMayBeUsed ? snapshot?.codexRateLimits.credits?.formattedBalance : nil
    }

    private var availableCreditsText: String? {
        guard !isStale, let balance = snapshot?.codexRateLimits.credits?.formattedBalance else { return nil }
        return "\(balance) credits available"
    }

    func menuBarTooltip(showsUsed: Bool) -> MenuBarTooltipContent? {
        guard let snapshot else { return nil }
        let updated = UsageFormatters.fullDateTime.string(from: snapshot.fetchedAt)
        if let balance = creditWarningBalance {
            return MenuBarTooltipContent(
                amount: balance,
                caption: "credits left",
                details: Self.creditUseWarningLines + ["Updated \(updated)"]
            )
        }
        guard let weekly = snapshot.codexRateLimits.weeklyWindow else { return nil }
        let percentage = weekly.displayedPercent(showsUsed: showsUsed)
        let details = [isStale ? "Stale data" : nil, "Updated \(updated)", availableCreditsText].compactMap { $0 }
        return MenuBarTooltipContent(
            amount: "\(percentage)%",
            caption: showsUsed ? "used this week" : "left this week",
            details: details
        )
    }

    func menuBarPercentage(showsUsed: Bool) -> String {
        guard let weekly = snapshot?.codexRateLimits.weeklyWindow else { return "--%" }
        return "\(weekly.displayedPercent(showsUsed: showsUsed))%\(isStale ? " !" : "")"
    }

    func start() {
        guard refreshLoop == nil else { return }
        refresh()
        startUpdateChecks()
        refreshLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled else { break }
                self?.refresh()
            }
        }
    }

    func stop() {
        refreshLoop?.cancel()
        refreshLoop = nil
        updateCheckLoop?.cancel()
        updateCheckLoop = nil
    }

    @discardableResult
    func refresh() -> Task<Void, Never>? {
        guard !isRefreshing, !isInstallingCodexUpdate else { return nil }
        isRefreshing = true

        return Task { [weak self] in
            do {
                guard let self else { return }
                let snapshot = try await self.fetchSnapshot()
                self.snapshot = snapshot
                self.errorMessage = nil
                self.isRefreshing = false
            } catch {
                guard let self else { return }
                self.errorMessage = error.localizedDescription
                self.isRefreshing = false
            }
        }
    }

    @discardableResult
    func checkForUpdatesManually() -> Task<Void, Never>? {
        guard !isCheckingForUpdates else { return nil }
        isUpToDate = false
        updateCheckStatus = nil
        return Task { [weak self] in
            await self?.checkForUpdates(isManual: true)
        }
    }

    func clearUpdateCheckConfirmation() {
        isUpToDate = false
    }

    func installAvailableUpdate() {
        guard !isInstallingUpdate, !isInstallingCodexUpdate,
              let update = availableUpdate, update.package != nil else { return }
        isInstallingUpdate = true
        updateInstallError = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                try await UpdateInstaller.prepareAndLaunch(update) { self.updateInstallStatus = $0 }
                NSApplication.shared.terminate(nil)
            } catch {
                self.updateInstallError = error.localizedDescription
                self.updateInstallStatus = nil
                self.isInstallingUpdate = false
            }
        }
    }

    func checkCodexUpdatesManually() {
        Task { await checkCodexUpdate(isManual: true) }
    }

    func codexExecutableDidChange() {
        codexUpdateStatus = nil
        availableCodexUpdate = nil
        installedCodexVersion = nil
        latestCodexRelease = nil
        canInstallCodexUpdate = false
        isCodexBundled = codexExecutable.map(CodexCLIUpdateService.isBundled) == true
        refresh()
        Task {
            while isCheckingCodexUpdate { try? await Task.sleep(nanoseconds: 100_000_000) }
            await checkCodexUpdate(isManual: false)
        }
    }

    func installCodexUpdateManually() {
        Task { await installCodexUpdate(automatically: false) }
    }

    private var codexExecutable: String? {
        AppSettings.shared.codexExecutablePath ?? CodexExecutableLocator.find()
    }

    private func checkCodexUpdate(isManual: Bool) async {
        guard !isCheckingCodexUpdate, !isInstallingCodexUpdate, !isInstallingUpdate else { return }
        isCheckingCodexUpdate = true
        defer { isCheckingCodexUpdate = false }
        if isManual { codexUpdateStatus = nil }
        let executable = codexExecutable
        if executable != codexUpdatePath {
            codexUpdateStatus = nil
            availableCodexUpdate = nil
            installedCodexVersion = nil
            latestCodexRelease = nil
            canInstallCodexUpdate = false
            attemptedCodexUpdate = nil
            codexUpdatePath = executable
        }
        let isBundled = executable.map(CodexCLIUpdateService.isBundled) == true
        isCodexBundled = isBundled
        guard let executable else {
            if isManual { codexUpdateStatus = "Codex CLI was not found." }
            return
        }

        if isBundled {
            availableCodexUpdate = nil
            latestCodexRelease = nil
            canInstallCodexUpdate = false
            codexUpdateStatus = "The desktop app manages this copy of Codex."
        }
        do {
            let versionText = try await CodexCLIUpdateService.installedVersionText(at: executable)
            guard executable == codexExecutable, !Task.isCancelled else { return }
            installedCodexVersion = versionText
            guard !isBundled else { return }
            guard let version = versionText.flatMap(SemanticVersion.init) else {
                availableCodexUpdate = nil
                canInstallCodexUpdate = false
                if isManual { codexUpdateStatus = "Update checks require a stable Codex CLI version." }
                return
            }
            let latest = try await CodexCLIUpdateService.latestRelease()
            guard executable == codexExecutable, !Task.isCancelled else { return }
            latestCodexRelease = latest
            guard let latest, latest.version > version else {
                availableCodexUpdate = nil
                canInstallCodexUpdate = false
                if isManual { codexUpdateStatus = "Codex CLI is up to date." }
                return
            }
            let supported = await CodexCLIUpdateService.supportsUpdate(at: executable)
            guard executable == codexExecutable, !Task.isCancelled else { return }
            canInstallCodexUpdate = supported
            availableCodexUpdate = latest
            if AppSettings.shared.autoUpdateCodex, supported, attemptedCodexUpdate != latest {
                await installCodexUpdate(automatically: true)
            }
            if availableCodexUpdate == latest, !Task.isCancelled {
                Task { await notifyCodexUpdate(latest) }
            }
        } catch {
            if isManual, !isBundled { codexUpdateStatus = "Unable to check for Codex CLI updates right now." }
        }
    }

    private func installCodexUpdate(automatically: Bool) async {
        guard canInstallCodexUpdate, !isInstallingCodexUpdate, !isInstallingUpdate,
              let update = availableCodexUpdate, let path = codexUpdatePath,
              path == codexExecutable else { return }
        isInstallingCodexUpdate = true
        defer {
            isInstallingCodexUpdate = false
            refresh()
        }
        while isRefreshing {
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { return }
        }
        guard !Task.isCancelled, path == codexExecutable,
              !automatically || AppSettings.shared.autoUpdateCodex else { return }
        if automatically { attemptedCodexUpdate = update }
        codexUpdateStatus = "Updating Codex CLI…"
        do {
            if let installed = try await CodexCLIUpdateService.installedVersion(at: path), installed < update.version {
                guard !Task.isCancelled, path == codexExecutable,
                      !automatically || AppSettings.shared.autoUpdateCodex else {
                    codexUpdateStatus = nil
                    return
                }
                try await CodexCLIUpdateService.install(at: path)
            }
            guard let installed = try await CodexCLIUpdateService.installedVersion(at: path),
                  installed >= update.version else { throw URLError(.cannotOpenFile) }
            installedCodexVersion = installed.description
            availableCodexUpdate = nil
            codexUpdateStatus = "Codex CLI \(installed) is installed."
        } catch {
            codexUpdateStatus = "Couldn’t update Codex CLI. Try again or use the update instructions."
        }
    }

    private func notifyCodexUpdate(_ update: CodexCLIRelease) async {
        let version = update.version.description
        let key = "lastNotifiedCodexVersion"
        guard !isNotifyingCodexUpdate, UserDefaults.standard.string(forKey: key) != version else { return }
        isNotifyingCodexUpdate = true
        defer { isNotifyingCodexUpdate = false }
        let center = UNUserNotificationCenter.current()
        let permission = await center.notificationSettings().authorizationStatus
        if permission == .notDetermined && !didRequestNotificationPermission {
            didRequestNotificationPermission = true
            _ = try? await center.requestAuthorization(options: [.alert])
        }
        let status = await center.notificationSettings().authorizationStatus
        guard availableCodexUpdate == update, status == .authorized || status == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = "Codex CLI update available"
        content.body = "Version \(version) is available. Open ChatGPT Usage for update options."
        do {
            try await center.add(UNNotificationRequest(identifier: "codex-cli-update", content: content, trigger: nil))
            UserDefaults.standard.set(version, forKey: key)
        } catch {
            // The update remains available in the popup when notifications are unavailable.
        }
    }

    private func startUpdateChecks() {
        guard updateCheckLoop == nil else { return }

        let currentVersion = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? "0.0.0"

        updateCheckLoop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkCodexUpdate(isManual: false)
                await self?.checkForUpdates(currentVersion: currentVersion, isManual: false)

                do {
                    try await Task.sleep(nanoseconds: Self.updateCheckIntervalNanoseconds)
                } catch {
                    break
                }
            }
        }
    }


    private func checkForUpdates(
        currentVersion: String? = nil,
        isManual: Bool
    ) async {
        guard !isCheckingForUpdates, !isInstallingUpdate else { return }
        isCheckingForUpdates = true
        isUpToDate = false
        defer { isCheckingForUpdates = false }

        let installedVersion = currentVersion ?? (Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? "0.0.0")

        do {
            let update = try await fetchUpdate(installedVersion)
            guard !Task.isCancelled, !isInstallingUpdate else { return }
            availableUpdate = update
            if isManual {
                isUpToDate = update == nil
                updateCheckStatus = update.map { "Version \($0.version) is available." }
            } else if let update, update.package != nil, !isInstallingCodexUpdate,
                      AppSettings.shared.claimAutomaticAppUpdate(version: update.version) {
                installAvailableUpdate()
            }
        } catch {
            if isManual {
                updateCheckStatus = "Unable to check for updates right now."
            }
            // Automatic update checks never interfere with usage refreshes.
        }
    }
}
