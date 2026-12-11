import AppKit
import Combine
import SwiftUI
import UserNotifications

@main
struct CodexUsageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { appDelegate.openSettings() }
                    .keyboardShortcut(",")
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let statusFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)

    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var settingsWindowController: NSWindowController?
    private var showsDockIconForSettings = false
    private let menuBarTooltip = MenuBarTooltip()
    private var statusObservers = Set<AnyCancellable>()

#if DEBUG
    private var previewWindow: NSWindow?
#endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        UpdateInstaller.recordSuccessfulLaunch()
        UNUserNotificationCenter.current().delegate = self
        ProcessInfo.processInfo.disableAutomaticTermination("ChatGPT Usage runs in the menu bar")
#if DEBUG
        if ProcessInfo.processInfo.environment["CODEX_USAGE_PREVIEW"] == "1" {
            showPreviewWindow()
        } else {
            NSApp.setActivationPolicy(.accessory)
            configureStatusItem()
        }
#else
        NSApp.setActivationPolicy(.accessory)
        configureStatusItem()
#endif
        UsageStore.shared.start()
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusItem()
                UsageStore.shared.refresh()
            }
            .store(in: &statusObservers)
    }

    func applicationWillTerminate(_ notification: Notification) {
        UsageStore.shared.stop()
        menuBarTooltip.stopTracking()
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard showsDockIconForSettings, let window = settingsWindowController?.window else { return true }
        if sender.isHidden { sender.unhide(nil) }
        window.makeKeyAndOrderFront(nil)
        return false
    }

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.behavior = []
        item.isVisible = true

        guard let button = item.button else { return }
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) {
            item.expandedInterfaceDelegate = self
        } else {
            configureLegacyClick(button)
        }
        #else
        configureLegacyClick(button)
        #endif
        button.font = Self.statusFont
        let icon = loadChatGPTMenuBarIcon()?.copy() as? NSImage
        icon?.size = NSSize(width: 18, height: 18)
        icon?.isTemplate = true
        button.image = icon
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true

        let controller = NSHostingController(
            rootView: UsageMenuView(store: UsageStore.shared, onOpenSettings: { [weak self] in self?.openSettings() })
        )
        controller.sizingOptions = [.preferredContentSize]
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.animates = false
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.delegate = self

        statusItem = item
        updateStatusItem()
        UsageStore.shared.$snapshot.combineLatest(UsageStore.shared.$errorMessage, AppSettings.shared.$showsWeeklyUsageUsed)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusItem()
            }
            .store(in: &statusObservers)
        Timer.publish(every: 30, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.updateStatusItem() }
            .store(in: &statusObservers)
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let store = UsageStore.shared
        let showsUsed = AppSettings.shared.showsWeeklyUsageUsed

        // Let AppKit style the title and template icon together on inactive menu bars.
        button.title = store.creditsMayBeUsed ? "" : store.menuBarPercentage(showsUsed: showsUsed)
        if store.creditsMayBeUsed {
            button.attributedTitle = Self.creditWarningTitle
        }
        if let cell = button.cell {
            let bounds = NSRect(origin: .zero, size: NSSize(width: cell.cellSize.width, height: button.bounds.height))
            var contentBounds = cell.titleRect(forBounds: bounds)
            if button.image != nil {
                contentBounds = contentBounds.union(cell.imageRect(forBounds: bounds))
            }
            // Fit the drawn content without the status item's extra side margins.
            statusItem?.length = ceil(contentBounds.width)
        }
        let description = store.statusDescription(showsUsed: showsUsed)
        let tooltip = store.menuBarTooltip(showsUsed: showsUsed)
        button.toolTip = tooltip == nil ? description : nil
        button.setAccessibilityLabel(description)
        menuBarTooltip.track(button, content: popover.isShown ? nil : tooltip)
    }

    private static let creditWarningTitle: NSAttributedString = {
        let coinSize: CGFloat = 14
        let leadingGap: CGFloat = 2
        let size = NSSize(width: coinSize + leadingGap, height: coinSize)
        let coin = NSTextAttachment()
        coin.image = NSImage(size: size, flipped: false) { _ in
            creditWarningImage.draw(in: NSRect(x: leadingGap, y: 0, width: coinSize, height: coinSize))
            return true
        }
        // Align the center of the smaller coin with the center of the knot.
        coin.bounds = NSRect(origin: NSPoint(x: 0, y: -2.5), size: size)
        return NSAttributedString(attachment: coin)
    }()

    private static let creditWarningImage = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
        NSColor.labelColor.setStroke()
        let face = NSBezierPath(ovalIn: NSRect(x: 0.9, y: 0.846, width: 9.864, height: 16.308))
        face.lineWidth = 1.25
        face.stroke()

        // Rounded side-on rim scaled from the bundled coin SVG to the status bar.
        let rim = NSBezierPath()
        rim.move(to: NSPoint(x: 5.814, y: 17.154))
        rim.line(to: NSPoint(x: 11.1, y: 17.154))
        rim.curve(to: NSPoint(x: 16.14225, y: 9), controlPoint1: NSPoint(x: 13.875, y: 17.154),
                  controlPoint2: NSPoint(x: 16.14225, y: 13.8))
        rim.curve(to: NSPoint(x: 11.1, y: 0.846), controlPoint1: NSPoint(x: 16.14225, y: 4.2),
                  controlPoint2: NSPoint(x: 13.875, y: 0.846))
        rim.line(to: NSPoint(x: 5.814, y: 0.846))
        rim.move(to: NSPoint(x: 10.386, y: 12.15))
        rim.line(to: NSPoint(x: 15.675, y: 12.15))
        rim.move(to: NSPoint(x: 15.675, y: 6.237))
        rim.line(to: NSPoint(x: 10.566, y: 6.237))
        rim.lineWidth = 1.25
        rim.lineCapStyle = .round
        rim.stroke()

        NSColor.systemRed.setFill()
        NSBezierPath(ovalIn: NSRect(x: 10.5, y: 0.5, width: 7.5, height: 7.5)).fill()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: NSRect(x: 13.75, y: 3.7, width: 1, height: 2.8), xRadius: 0.5, yRadius: 0.5).fill()
        NSBezierPath(ovalIn: NSRect(x: 13.75, y: 2, width: 1, height: 1)).fill()
        return true
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            showPopover(from: sender)
        }
    }

    private func configureLegacyClick(_ button: NSStatusBarButton) {
        button.target = self
        button.action = #selector(handleStatusItemClick(_:))
        button.sendAction(on: [.leftMouseUp])
    }

    private func showPopover(from button: NSStatusBarButton) {
        menuBarTooltip.stopTracking()
        if let controller = popover.contentViewController as? NSHostingController<UsageMenuView> {
            let pointer = NSEvent.mouseLocation
            let screen = button.window?.screen
                ?? NSScreen.screens.first(where: { $0.frame.contains(pointer) })
                ?? NSScreen.main
            let height = usageMenuHeightLimit(on: screen)
            if controller.rootView.maximumHeight != height {
                controller.rootView.maximumHeight = height
            }
        }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func usageMenuHeightLimit(on screen: NSScreen?) -> CGFloat? {
        // Leave room for the popover arrow and space at the bottom of the display.
        screen.map { max(0, $0.visibleFrame.height - 24) }
    }

    func openSettings() {
        let screen = popover.contentViewController?.view.window?.screen ?? NSApp.keyWindow?.screen ?? NSScreen.main
        if popover.isShown { popover.performClose(nil) }

        if settingsWindowController == nil {
            settingsWindowController = makeSettingsWindow(on: screen)
        }
        guard let window = settingsWindowController?.window else { return }
        if !window.isVisible { UsageStore.shared.clearUpdateCheckConfirmation() }

        if NSApp.activationPolicy() == .accessory {
            showsDockIconForSettings = NSApp.setActivationPolicy(.regular)
        }
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        window.makeKeyAndOrderFront(nil)
    }

    private func makeSettingsWindow(on screen: NSScreen?) -> NSWindowController {
        let visibleFrame = screen?.visibleFrame
        let width = min(380, (visibleFrame?.width ?? 412) - 32)
        let height = min(540, (visibleFrame?.height ?? 588) - 48)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "ChatGPT Usage Settings"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let content = UsageSettingsView(settings: AppSettings.shared, store: UsageStore.shared) { [weak window] in
            window?.performClose(nil)
        }
        window.contentView = NSHostingView(rootView: content)
        if let visibleFrame {
            let origin = NSPoint(x: visibleFrame.midX - window.frame.width / 2, y: visibleFrame.midY - window.frame.height / 2)
            window.setFrameOrigin(origin)
        } else {
            window.center()
        }
        return NSWindowController(window: window)
    }

    static func openChatGPT() {
        let webFallback = URL(string: "https://chatgpt.com")!
        guard let appURL = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "com.openai.codex"
        ) else {
            NSWorkspace.shared.open(webFallback)
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(
            at: appURL,
            configuration: configuration
        ) { _, error in
            guard error != nil else { return }
            DispatchQueue.main.async {
                NSWorkspace.shared.open(webFallback)
            }
        }
    }

    private func loadChatGPTMenuBarIcon() -> NSImage? {
        guard let image = NSImage(named: "ChatGPTMenuBarIcon") else { return nil }
        image.size = NSSize(width: 18, height: 18)
        image.accessibilityDescription = "ChatGPT"
        return image
    }

#if DEBUG
    private func showPreviewWindow() {
        NSApp.setActivationPolicy(.regular)
        let previewWidth: CGFloat = 400
        let rootView = UsageMenuView(
            store: UsageStore.shared,
            maximumHeight: usageMenuHeightLimit(on: NSScreen.main),
            width: previewWidth,
            onOpenSettings: { [weak self] in self?.openSettings() }
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: previewWidth, height: 490),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "ChatGPT Usage Preview"
        window.contentView = NSHostingView(rootView: rootView)
        window.center()
        window.makeKeyAndOrderFront(nil)
        previewWindow = window
        NSApp.activate(ignoringOtherApps: true)
    }
#endif
}

extension AppDelegate: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        guard showsDockIconForSettings,
              let window = notification.object as? NSWindow,
              window === settingsWindowController?.window else { return }
        showsDockIconForSettings = false
        NSApp.setActivationPolicy(.accessory)
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard response.notification.request.identifier == "codex-cli-update",
              response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        await MainActor.run {
            if let button = statusItem?.button, !popover.isShown { showPopover(from: button) }
        }
    }
}

extension AppDelegate: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) {
            statusItem?.expandedInterfaceSession?.cancel()
        }
        #endif
        updateStatusItem()
    }
}

#if compiler(>=6.4)
@available(macOS 27.0, *)
extension AppDelegate: NSStatusItemExpandedInterfaceDelegate {
    nonisolated func statusItem(_ statusItem: NSStatusItem, didBegin session: NSStatusItemExpandedInterfaceSession) {
        MainActor.assumeIsolated {
            guard let button = statusItem.button else { return }
            showPopover(from: button)
        }
    }

    nonisolated func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) {
        MainActor.assumeIsolated {
            popover.close()
        }
    }
}
#endif

@MainActor
private final class MenuBarTooltip {
    private weak var button: NSStatusBarButton?
    private var content: MenuBarTooltipContent?
    private var hoverTimer: Timer?
    private var hoverStartedAt: ContinuousClock.Instant?
    private var displayedContent: MenuBarTooltipContent?
    private var panel: NSPanel?

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        return panel
    }

    func track(_ button: NSStatusBarButton, content: MenuBarTooltipContent?) {
        guard let content else {
            stopTracking()
            return
        }
        if self.button !== button {
            stopTracking()
            self.button = button
            // The system can host the menu bar separately from the button's backing view.
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateHover() }
            }
            RunLoop.main.add(timer, forMode: .common)
            hoverTimer = timer
        }
        self.content = content
    }

    func stopTracking() {
        endHover()
        hoverTimer?.invalidate()
        hoverTimer = nil
        button = nil
        content = nil
    }

    private func endHover() {
        hoverStartedAt = nil
        if panel?.isVisible == true { panel?.orderOut(nil) }
    }

    private func updateHover() {
        let pointer = NSEvent.mouseLocation
        guard let button, let content, let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }),
              pointer.y >= min(screen.visibleFrame.maxY, screen.frame.maxY - NSStatusBar.system.thickness) else {
            endHover()
            return
        }
        var frame = button.accessibilityFrame()
        if #available(macOS 27.0, *) {
            // The system selection highlight extends beyond the status item's accessibility bounds.
            frame = frame.insetBy(dx: -8, dy: 0)
        }
        guard frame.contains(pointer) else {
            endHover()
            return
        }
        let now = ContinuousClock.now
        let start = hoverStartedAt ?? now
        hoverStartedAt = start
        guard now - start >= .milliseconds(450) else { return }
        show(content, below: frame, on: screen)
    }

    private func show(_ tooltip: MenuBarTooltipContent, below frame: NSRect, on screen: NSScreen) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if displayedContent != tooltip {
            let content = NSHostingView(rootView: MenuBarTooltipCard(tooltip: tooltip))
            panel.contentView = content
            panel.setContentSize(content.fittingSize)
            displayedContent = tooltip
        }
        let size = panel.frame.size
        let workArea = screen.visibleFrame.insetBy(dx: 6, dy: 6)
        let x = min(max(frame.midX - size.width / 2, workArea.minX), workArea.maxX - size.width)
        let y = max(workArea.minY, min(frame.minY - 6, workArea.maxY) - size.height)
        let origin = NSPoint(x: x.rounded(), y: y.rounded())
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
}

private struct MenuBarTooltipCard: View {
    @Environment(\.dashboardStyle) private var style
    let tooltip: MenuBarTooltipContent

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(tooltip.amount)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(Color.usagePrimaryText)
                Text(tooltip.caption)
                    .font(.system(size: style.heading, weight: .medium))
                    .foregroundStyle(Color.usageMutedText)
            }
            .accessibilityElement(children: .combine)

            VStack(alignment: .leading, spacing: 2) {
                ForEach(tooltip.details, id: \.self) { detail in
                    Text(detail)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .font(.system(size: style.resetTiming))
            .foregroundStyle(Color.usageMutedText)
        }
        .monospaced()
        .frame(width: 244, alignment: .leading)
        .padding(13)
        .fixedSize()
        .background(Color(red: 0.09, green: 0.10, blue: 0.12), in: shape)
        .overlay { shape.strokeBorder(.white.opacity(0.14)) }
    }
}
