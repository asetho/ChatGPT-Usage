import AppKit
import Foundation
import ServiceManagement
import SwiftUI

protocol LoginItemManaging {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemManaging { }

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private static let executableKey = "codexExecutablePath"
    private static let accentColorKey = "dashboardAccentColor"

    @Published private(set) var codexExecutablePath: String?
    @Published private(set) var launchAtLogin = false
    @Published private(set) var loginNeedsApproval = false
    @Published private(set) var loginError: String?
    @Published private(set) var executableError: String?
    @Published private(set) var dashboardAccentColor: Color
    @Published var autoUpdateCodex: Bool {
        didSet { defaults.set(autoUpdateCodex, forKey: "autoUpdateCodex") }
    }
    @Published var autoUpdateApp: Bool {
        didSet { defaults.set(autoUpdateApp, forKey: "autoUpdateApp") }
    }
    @Published var uses24HourTime: Bool {
        didSet { defaults.set(uses24HourTime, forKey: UsageFormatters.timeFormatKey) }
    }
    @Published var showsWeeklyUsageUsed: Bool {
        didSet { defaults.set(showsWeeklyUsageUsed, forKey: "showsWeeklyUsageUsed") }
    }

    private let defaults: UserDefaults
    private let loginItem: LoginItemManaging

    init(defaults: UserDefaults = .standard, loginItem: LoginItemManaging = SMAppService.mainApp) {
        self.defaults = defaults
        self.loginItem = loginItem
        codexExecutablePath = defaults.string(forKey: Self.executableKey)
        autoUpdateCodex = defaults.bool(forKey: "autoUpdateCodex")
        autoUpdateApp = defaults.bool(forKey: "autoUpdateApp")
        uses24HourTime = UsageFormatters.uses24HourTime(defaults: defaults)
        showsWeeklyUsageUsed = defaults.bool(forKey: "showsWeeklyUsageUsed")
        if let components = defaults.object(forKey: Self.accentColorKey) as? [Double],
           components.count == 3, components.allSatisfy({ (0...1).contains($0) }) {
            dashboardAccentColor = Color(.sRGB, red: components[0], green: components[1], blue: components[2])
        } else {
            dashboardAccentColor = .usageAccent
        }
        reloadLoginStatus()
    }

    func setDashboardAccentColor(_ color: Color) {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
        let components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { min(1, max(0, Double($0))) }
        dashboardAccentColor = Color(.sRGB, red: components[0], green: components[1], blue: components[2])
        defaults.set(components, forKey: Self.accentColorKey)
    }

    func resetDashboardAccentColor() {
        defaults.removeObject(forKey: Self.accentColorKey)
        dashboardAccentColor = .usageAccent
    }

    func reloadLoginStatus() {
        let status = loginItem.status
        launchAtLogin = status == .enabled || status == .requiresApproval
        loginNeedsApproval = status == .requiresApproval
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        loginError = nil
        reloadLoginStatus()
        do {
            if enabled && !launchAtLogin {
                try loginItem.register()
            } else if !enabled && launchAtLogin {
                try loginItem.unregister()
            }
        } catch {
            loginError = "Couldn’t change launch at login. \(error.localizedDescription)"
        }
        reloadLoginStatus()
    }

    func openLoginSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func claimAutomaticAppUpdate(version: String) -> Bool {
        let key = "lastAutomaticAppUpdateVersion"
        guard autoUpdateApp, defaults.string(forKey: key) != version else { return false }
        // The updater can reopen the old version after a failed install.
        defaults.set(version, forKey: key)
        return true
    }

    @discardableResult
    func selectExecutable(at url: URL) -> Bool {
        guard let path = CodexExecutableLocator.executable(at: url) else {
            executableError = "Choose a runnable Codex executable or an app that includes Codex."
            return false
        }
        defaults.set(path, forKey: Self.executableKey)
        codexExecutablePath = path
        executableError = nil
        return true
    }

    func chooseExecutable() -> Bool {
        let panel = NSOpenPanel()
        panel.title = "Choose Codex"
        panel.message = "Select the Codex executable or the ChatGPT/Codex app."
        panel.prompt = "Choose"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        return selectExecutable(at: url)
    }

    func useAutomaticDetection() {
        defaults.removeObject(forKey: Self.executableKey)
        codexExecutablePath = nil
        executableError = nil
    }
}
