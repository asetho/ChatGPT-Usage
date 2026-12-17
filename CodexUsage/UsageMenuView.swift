import AppKit
import SwiftUI

struct UsageMenuView: View {
    @Environment(\.dashboardStyle) private var style
    @ObservedObject var store: UsageStore
    var maximumHeight: CGFloat? = nil
    var width: CGFloat = 400
    var onOpenSettings: () -> Void
    @ObservedObject private var settings = AppSettings.shared
    @State private var isAdditionalLimitsExpanded = false
    @State private var overviewHeight: CGFloat?

    private let usageDashboardURL = URL(string: "https://chatgpt.com/settings/usage?tab=overview")!
    private let weeklyCardOuterInset: CGFloat = 10
    private var horizontalInset: CGFloat { style.sideMargin }

    private var accentStyle: DashboardStyle {
        var result = style
        result.accent = settings.dashboardAccentColor
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            Divider()

            ScrollView { dashboardContent }
                .frame(maxHeight: overviewHeight)

            Divider()
            footer
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: width)
        .frame(maxHeight: maximumHeight, alignment: .top)
        .background {
            ZStack {
                ActiveDarkGlassBackground()
                Color.black.opacity(0.58)
            }
        }
        .monospaced()
        .foregroundStyle(Color.usagePrimaryText)
        .environment(\.dashboardStyle, accentStyle)
        .preferredColorScheme(.dark)
        .fixedSize(horizontal: false, vertical: true)
        .onPreferenceChange(OverviewHeightKey.self) { overviewHeight = $0 }
    }

    private var dashboardContent: some View {
        VStack(spacing: 0) {
            dashboardOverview
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: OverviewHeightKey.self, value: proxy.size.height)
                    }
                }

            let accountMetrics = store.snapshot?.accountUsage.map { UsageFormatters.accountMetrics($0.summary) } ?? []
            if !accountMetrics.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    dashboardHeading("lifetime/streak", size: style.heading)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible())], spacing: 5) {
                        ForEach(accountMetrics, id: \.title) { metric in
                            DashboardMetric(title: metric.title, value: metric.value)
                        }
                    }
                }
                .padding(.horizontal, horizontalInset)
                .padding(.vertical, 11)
            }

            Divider()
            CodexCLISection(store: store, showsCheckButton: false)
                .padding(.horizontal, horizontalInset)
                .padding(.vertical, 10)
        }
    }

    private var dashboardOverview: some View {
        VStack(spacing: 0) {
            if let error = store.errorMessage, let snapshot = store.snapshot {
                errorBanner(error, fetchedAt: snapshot.fetchedAt)
                Divider()
            }
            if let snapshot = store.snapshot {
                usageContent(snapshot)
            } else if store.isRefreshing {
                loadingContent
            } else {
                unavailableContent
            }
            if store.snapshot == nil, store.localHistory != nil {
                localActivityContent
            }
            if let update = store.availableUpdate {
                Divider()
                updateBanner(update)
            }
        }
    }

    private struct OverviewHeightKey: PreferenceKey {
        static let defaultValue: CGFloat? = nil

        static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
            value = nextValue() ?? value
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image("UsageGauge")
                .resizable()
                .scaledToFit()
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text("Usage").font(.system(size: style.title, weight: .semibold))
                    dashboardHeading("codex", size: style.heading, tint: settings.dashboardAccentColor)
                    if let plan = store.snapshot?.codexRateLimits.planType, !plan.isEmpty {
                        Text(plan.replacingOccurrences(of: "_", with: " ").lowercased())
                            .font(.system(size: style.secondary))
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityElement(children: .combine)

                if store.errorMessage == nil, let fetchedAt = store.snapshot?.fetchedAt {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        HStack(spacing: 3) {
                            if store.isStale {
                                LucideIcon("Warning", size: 12)
                            }
                            let prefix = store.showingSavedQuota ? "Saved · updated" : store.isStale ? "Stale · updated" : "Updated"
                            Text("\(prefix) \(UsageFormatters.updateAgeLabel(fetchedAt, now: context.date))")
                        }
                        .font(.system(size: style.resetTiming))
                        .foregroundStyle(store.isStale ? .orange : .secondary)
                        .lineLimit(1)
                        .help("Last successful update: \(UsageFormatters.fullDateTime.string(from: fetchedAt))")
                    }
                }
            }

            Spacer()

            if store.isRefreshing {
                ProgressView()
                    .controlSize(.small)
            }

            Button(action: onOpenSettings) {
                LucideIcon("Settings", size: 18)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .help("Settings")
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, horizontalInset)
        .padding(.top, style.headerTopPadding)
        .padding(.bottom, style.headerBottomPadding)
    }

    @ViewBuilder
    private func usageContent(_ snapshot: CodexUsageSnapshot) -> some View {
        VStack(spacing: 0) {
            if let weekly = snapshot.codexRateLimits.weeklyWindow {
                WeeklyUsageCard(
                    window: weekly,
                    fetchedAt: snapshot.fetchedAt,
                    isStale: store.isStale,
                    uses24HourTime: settings.uses24HourTime,
                    showsUsed: settings.showsWeeklyUsageUsed
                )
                .padding(.horizontal, horizontalInset)
                .padding(.vertical, weeklyCardOuterInset)
            } else {
                UsageWindowRow(title: dashboardHeading("weekly", size: style.heading), window: nil, showsFullResetDate: true)
                    .padding(.horizontal, horizontalInset)
                    .padding(.vertical, 8)
            }

            if store.creditsMayBeUsed {
                statusWarning(UsageStore.creditUseWarning)
            } else if snapshot.codexRateLimits.rateLimitReachedType != nil {
                statusWarning("A usage limit has been reached.")
            }

            let resetCount = snapshot.rateLimitResetCredits?.availableCount ?? 0
            let creditBalance = snapshot.codexRateLimits.credits?.formattedBalance
            if resetCount > 0 || creditBalance != nil {
                let followsWeeklyCard = snapshot.codexRateLimits.weeklyWindow != nil
                    && !store.creditsMayBeUsed && snapshot.codexRateLimits.rateLimitReachedType == nil
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if resetCount > 0 {
                        Button(action: openUsageDashboard) {
                            Label {
                                let resetCaption = resetCount == 1 ? "reset available" : "resets available"
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(String(resetCount))
                                        .font(.system(size: style.resetCount))
                                        .monospacedDigit()
                                        .minimumScaleFactor(0.8)
                                    usageSummaryLabel(resetCaption)
                                        .layoutPriority(1)
                                }
                                .accessibilityElement(children: .combine)
                            } icon: {
                                LucideIcon("ExternalLink", size: 13)
                                    .foregroundStyle(.secondary)
                            }
                            .labelStyle(ResetLinkLabelStyle())
                        }
                        .buttonStyle(.plain)
                        .help(resetExpirationTitle(snapshot) ?? "Open usage settings")
                        .accessibilityHint(resetExpirationTitle(snapshot) ?? "Opens usage settings")
                    }
                    Spacer(minLength: 0)
                    if let creditBalance {
                        usageSummaryLabel("credits")
                        Text(creditBalance)
                            .font(.system(size: style.resetCount))
                            .monospacedDigit()
                    }
                }
                .lineLimit(1)
                .padding(.horizontal, horizontalInset)
                .padding(.top, followsWeeklyCard ? max(0, style.weeklySummaryGap - weeklyCardOuterInset) : 7)
                .padding(.bottom, 7)
            }

            localActivityContent

            if !snapshot.additionalRateLimits.isEmpty {
                Divider()
                ExpandableSection("Additional limits", isExpanded: $isAdditionalLimitsExpanded) {
                    additionalLimitsList(snapshot.additionalRateLimits)
                }
                .padding(.horizontal, horizontalInset)
                .padding(.vertical, 11)
            }
        }
    }

    private var localActivityContent: some View {
        VStack(spacing: 0) {
            Divider()
            UsageActivityView(history: store.localHistory, accountUsage: store.snapshot?.accountUsage,
                              isLoading: !store.hasLoadedLocalHistory,
                              savedAt: store.savedHistoryAt)
                .padding(.horizontal, horizontalInset)
                .padding(.vertical, 12)
        }
    }

    private func additionalLimitsList(_ limits: [RateLimitSnapshot]) -> some View {
        VStack(spacing: 8) {
            ForEach(limits) { limit in
                AdditionalLimitView(limit: limit)
            }
        }
    }

    private var loadingContent: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("Reading usage from ChatGPT…")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, horizontalInset)
        .padding(.vertical, 28)
    }

    private var unavailableContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label { Text("Usage unavailable") } icon: { LucideIcon("Warning") }
                .font(.headline)
            Text(store.errorMessage ?? "ChatGPT has not returned usage data yet.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Try Again") { store.refresh() }
                Button("Choose Codex…") {
                    if settings.chooseExecutable() { store.codexExecutableDidChange() }
                }
            }
            .disabled(store.isSigningInToCodex)
            if let error = settings.executableError {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, horizontalInset)
        .padding(.vertical, 16)
    }

    private func statusWarning(_ message: String) -> some View {
        Label {
            Text(message).fixedSize(horizontal: false, vertical: true)
        } icon: {
            LucideIcon("LimitReached")
        }
            .font(.system(size: style.secondary))
            .foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, horizontalInset)
            .padding(.bottom, 8)
    }

    private func errorBanner(_ message: String, fetchedAt: Date) -> some View {
        HStack(alignment: .top, spacing: 8) {
            LucideIcon("Warning", size: 14)
                .foregroundStyle(.orange)
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text("Stale · updated \(UsageFormatters.updateAgeLabel(fetchedAt, now: context.date)). \(message)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, horizontalInset)
        .padding(.vertical, 12)
    }

    private func updateBanner(_ update: AvailableUpdate) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                LucideIcon("Download", size: 16)
                    .font(.system(size: 18))
                    .foregroundStyle(.blue)

                VStack(alignment: .leading, spacing: 2) {
                    Text(store.isInstallingUpdate ? "Updating…" : "Update available")
                        .font(.callout.weight(.semibold))
                    Text(store.updateInstallStatus ?? "Version \(update.version)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if store.isInstallingUpdate { ProgressView().controlSize(.small) }
            }
            HStack(spacing: 14) {
                if update.package != nil {
                    Button("Update now") { store.installAvailableUpdate() }
                        .disabled(store.isInstallingUpdate)
                        .accessibilityHint("Downloads the update, installs it, and reopens the app")
                }
                Link("View release", destination: update.releaseURL)
            }.font(.caption)
        }
        .padding(.horizontal, horizontalInset)
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = store.updateInstallError {
                Text(error).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Button(action: AppDelegate.openChatGPT) {
                    Label { Text("open ChatGPT") } icon: { LucideIcon("ExternalLink", size: 12) }
                }
                .help("Open the ChatGPT app or chatgpt.com")

                Spacer(minLength: 0)

                HStack(spacing: 14) {
                    Button(action: { store.refresh() }) {
                        Label { Text("refresh") } icon: { LucideIcon("Refresh", size: 12) }
                    }
                    .disabled(store.isRefreshing)
                    .help("Refresh usage")

                    Button("quit") { NSApplication.shared.terminate(nil) }
                }
                .fixedSize()
            }
            .buttonStyle(.plain)
            .font(.system(size: style.resetTiming))
            .foregroundStyle(Color.usageMutedText)
        }
        .padding(.horizontal, horizontalInset)
        .padding(.top, style.footerTopPadding)
        .padding(.bottom, style.footerBottomPadding)
    }

    private func usageSummaryLabel(_ title: String) -> Text {
        Text(title)
            .font(.system(size: style.balanceCaption))
            .foregroundColor(.secondary)
    }

    private func resetExpirationTitle(_ snapshot: CodexUsageSnapshot) -> String? {
        guard let expiration = snapshot.rateLimitResetCredits?.nextExpiration else { return nil }
        return "Expires \(UsageFormatters.fullResetLabel(expiration))"
    }

    private func openUsageDashboard() {
        NSWorkspace.shared.open(usageDashboardURL)
    }

    private struct ResetLinkLabelStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 5) {
                configuration.title
                configuration.icon
            }
        }
    }
}

struct UsageSettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var store: UsageStore
    var onClose: () -> Void
    @State private var cliDetailsExpanded = false

    private let repositoryURL = URL(string: "https://github.com/asetho/ChatGPT-Usage")!

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
    }

    var body: some View {
        ScrollView { controls.padding(14) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .monospaced(false)
            .preferredColorScheme(.dark)
            .onAppear { settings.reloadLoginStatus() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                settings.reloadLoginStatus()
            }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            generalSettings
            Divider()
            cliSettings
            Divider()
            updateSettings
        }
    }

    private var generalSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading("General")
            Toggle("Launch at login", isOn: Binding(
                get: { settings.launchAtLogin },
                set: { settings.setLaunchAtLogin($0) }
            ))
            .toggleStyle(.checkbox)

            if settings.loginNeedsApproval {
                Text("Allow ChatGPT Usage in Login Items to finish enabling launch at login.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = settings.loginError {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
            if settings.loginNeedsApproval || settings.loginError != nil {
                Button("Open Login Items") { settings.openLoginSettings() }
            }

            Picker("Time format", selection: $settings.uses24HourTime) {
                Text("12-hour").tag(false)
                Text("24-hour").tag(true)
            }
            .pickerStyle(.segmented)

            Picker("Weekly percentage", selection: $settings.showsWeeklyUsageUsed) {
                Text("Left").tag(false)
                Text("Used").tag(true)
            }
            .pickerStyle(.segmented)

            HStack(spacing: 8) {
                ColorPicker("Accent color", selection: Binding(
                    get: { settings.dashboardAccentColor },
                    set: { settings.setDashboardAccentColor($0) }
                ), supportsOpacity: false)
                Button("Reset") { settings.resetDashboardAccentColor() }
                    .accessibilityLabel("Reset accent color")
            }
        }
    }

    private var cliSettings: some View {
        let path = settings.codexExecutablePath ?? CodexExecutableLocator.find()
        return VStack(alignment: .leading, spacing: 8) {
            sectionHeading("Codex CLI")
            if store.isSigningInToCodex {
                Text("Finish signing in in your browser.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if store.codexNeedsSignIn {
                Button("Sign in with ChatGPT") { store.signInToCodex() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!store.canSignInToCodex)
                if let message = store.codexSignInMessage {
                    Text(message).font(.caption).foregroundStyle(.orange)
                }
            }
            if path == nil {
                Text("Codex was not found. Choose an executable in CLI details.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            CodexCLISection(store: store, showsCheckButton: true)
            if path != nil, !store.isCodexBundled {
                Text(settings.codexExecutablePath == nil ? "Detected automatically" : "Selected manually")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !store.isCodexBundled {
                Toggle("Automatically update Codex CLI", isOn: $settings.autoUpdateCodex)
                    .toggleStyle(.checkbox)
                    .help("Updates the selected standalone Codex CLI.")
            }
            ExpandableSection("CLI details", isExpanded: $cliDetailsExpanded) {
                VStack(alignment: .leading, spacing: 6) {
                    if let path {
                        Text(path)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Button("Choose executable…") {
                            if settings.chooseExecutable() { store.codexExecutableDidChange() }
                        }
                        if settings.codexExecutablePath != nil {
                            Button("Use Automatic") {
                                settings.useAutomaticDetection()
                                store.codexExecutableDidChange()
                            }
                        }
                    }
                    .disabled(store.isSigningInToCodex)
                    if let error = settings.executableError {
                        Text(error).foregroundStyle(.orange)
                    }
                }
                .font(.caption)
            }
        }
    }

    private var updateSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading("Updates & About")
            HStack(spacing: 12) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 3) {
                    Text("ChatGPT Usage").font(.subheadline.weight(.semibold))
                    Text("Version \(version)")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("© 2026 asetho™")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Spacer()

                Link(destination: repositoryURL) {
                    Image("GitHubMark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 20, height: 20)
                        .foregroundStyle(.primary)
                        .padding(6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open ChatGPT Usage on GitHub")
                .accessibilityLabel("Open ChatGPT Usage on GitHub")
            }

            Toggle("Automatically update ChatGPT Usage", isOn: $settings.autoUpdateApp)
                .toggleStyle(.checkbox)

            if let status = store.updateCheckStatus {
                Text(status)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let update = store.availableUpdate {
                HStack {
                    if update.package != nil {
                        Button(store.isInstallingUpdate ? "Updating…" : "Update now") { store.installAvailableUpdate() }
                            .disabled(store.isInstallingUpdate)
                    }
                    Link("View version \(update.version)", destination: update.releaseURL)
                }.font(.caption)
            }
            if let error = store.updateInstallError {
                Text(error).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if store.isInstallingUpdate, let status = store.updateInstallStatus {
                Text(status).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button {
                    store.checkForUpdatesManually()
                } label: {
                    Label {
                        Text("Check for Updates")
                    } icon: {
                        ZStack {
                            UpToDateCheckbox(isChecked: store.isUpToDate && !store.isCheckingForUpdates)
                            if store.isCheckingForUpdates {
                                UpdateCheckSpinner()
                            } else if !store.isUpToDate {
                                LucideIcon("Refresh", size: 14)
                                    .font(.system(size: 12, weight: .medium))
                                    .frame(width: 14, height: 14)
                            }
                        }
                        .frame(width: 14, height: 14)
                    }
                }
                .disabled(store.isCheckingForUpdates)
                .accessibilityLabel("Check for Updates")
                .accessibilityValue(store.isCheckingForUpdates ? "Checking" : store.isUpToDate ? "Up to date" : "")

                Spacer()
                Button("Done", action: onClose)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func sectionHeading(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }
}

private struct UpdateCheckSpinner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSpinning = false

    var body: some View {
        LucideIcon("Refresh", size: 14)
            .font(.system(size: 12, weight: .medium))
            .frame(width: 14, height: 14)
            .rotationEffect(.degrees(isSpinning ? 360 : 0))
            .animation(reduceMotion ? nil : .linear(duration: 0.8).repeatForever(autoreverses: false), value: isSpinning)
            .help("Checking for updates…")
            .accessibilityLabel("Checking for updates")
            .onAppear { isSpinning = !reduceMotion }
            .onChange(of: reduceMotion) { isSpinning = !$0 }
    }
}

private struct UpToDateCheckbox: View {
    let isChecked: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var checkProgress: CGFloat = 0

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 2.5).fill(.green)
            LucideIcon("Check", size: 12)
                .foregroundStyle(.black)
                .mask(alignment: .leading) {
                    Rectangle().scaleEffect(x: checkProgress, anchor: .leading)
                }
        }
        .frame(width: 14, height: 14)
        .opacity(isChecked ? 1 : 0)
        .help("You’re up to date.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Up to date")
        .accessibilityHidden(!isChecked)
        .onAppear { checkProgress = isChecked ? 1 : 0 }
        .onChange(of: isChecked) { checked in
            if checked {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.4)) {
                    checkProgress = 1
                }
            } else {
                checkProgress = 0
            }
        }
    }
}

private struct LucideIcon: View {
    let name: String
    var size: CGFloat = 14

    init(_ name: String, size: CGFloat = 14) {
        self.name = name
        self.size = size
    }

    var body: some View {
        Image("Lucide" + name)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private struct ExpandableSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    @Binding private var isExpanded: Bool

    init(_ title: String, isExpanded: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self._isExpanded = isExpanded
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    LucideIcon(isExpanded ? "ChevronDown" : "ChevronRight", size: 12)
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 10)
                    Text(title)
                        .font(.system(size: 13))
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint("Shows or hides details")

            if isExpanded {
                content()
                    .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ActiveDarkGlassBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        configure(view)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        configure(nsView)
    }

    private func configure(_ view: NSVisualEffectView) {
        view.appearance = NSAppearance(named: .darkAqua)
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = true
    }
}

private struct UsageWindowRow: View {
    let title: Text
    let window: RateLimitWindow?
    var showsFullResetDate = false
    var fontSize: CGFloat = 15

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 12) {
                title

                Spacer()

                if let window {
                    if !showsFullResetDate {
                        Text(UsageFormatters.resetLabel(window.resetsAt))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 70, alignment: .trailing)
                    }
                    Text("\(window.remainingPercent)%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44, alignment: .trailing)
                } else {
                    Text("—")
                        .foregroundStyle(.secondary)
                }
            }

            if showsFullResetDate, let resetsAt = window?.resetsAt {
                Text("Resets \(UsageFormatters.fullResetLabel(resetsAt))")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            } else if showsFullResetDate, window == nil {
                Text("Usage unavailable")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: fontSize))
    }
}

private struct AdditionalLimitView: View {
    let limit: RateLimitSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text(limit.displayName)
                if limit.isLunaReserve {
                    Link(destination: URL(string: "https://help-lb.openai.com/en/articles/20001499-luna-reserve-in-codex-and-chatgpt-work")!) {
                        LucideIcon("Help", size: 14)
                    }
                    .help("Read the Luna Reserve guide")
                    .accessibilityLabel("Read the Luna Reserve guide")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if let fiveHourWindow = limit.fiveHourWindow {
                UsageWindowRow(title: Text("5h"), window: fiveHourWindow, fontSize: 14)
            }
            if let weeklyWindow = limit.weeklyWindow {
                UsageWindowRow(
                    title: Text("Weekly"),
                    window: weeklyWindow,
                    showsFullResetDate: true,
                    fontSize: 14
                )
            }
        }
    }
}

struct DetailRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .monospacedDigit()
        }
        .font(.system(size: 13))
    }
}
