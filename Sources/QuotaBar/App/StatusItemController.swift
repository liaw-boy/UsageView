import AppKit
import Combine
import QuotaBarCore
import SwiftUI

/// AppKit status item + auto-sizing floating panel.
/// Left-click toggles the popover; right-click opens the quick context menu (Refresh / Check Updates / Settings / Quit).
@MainActor
final class StatusItemController: NSObject, ObservableObject, NSPopoverDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    /// Only in the popover while it is shown: in a closed one SwiftUI still redraws every number animation.
    private var popoverContent: NSViewController!
    private let store: SnapshotStore
    private let settings: SettingsStore
    private let updater: UpdateService
    private var cancellables = Set<AnyCancellable>()
    private var eventMonitor: Any?
    private var appearanceObservation: NSKeyValueObservation?
    @Published var showingSettings = false
    @Published var showingStats = false
    @Published var showingConversations = false
    @Published var statsProvider: ProviderID? = nil
    @Published private(set) var gaugeReveal = 1.0

    init(store: SnapshotStore, settings: SettingsStore, updater: UpdateService) {
        self.store = store
        self.settings = settings
        self.updater = updater
        super.init()

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let hosting = NSHostingController(
            rootView: DashboardView(store: store, settings: settings, updater: updater, controller: self)
        )
        // Auto-size popover height to hug the SwiftUI content with zero wasted top/bottom space!
        hosting.sizingOptions = [.preferredContentSize]
        popoverContent = hosting

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("UsageView")
            // The menu bar turns light or dark with the wallpaper, not only with the system setting.
            appearanceObservation = button.observe(\.effectiveAppearance) { [weak self] _, _ in
                DispatchQueue.main.async { self?.updateStrip() }
            }
        }

        store.objectWillChange
            .merge(with: settings.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStrip()
                self?.syncPopoverSize()
            }
            .store(in: &cancellables)

        Publishers.Merge3($showingSettings, $showingStats, $showingConversations)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncPopoverSize()
            }
            .store(in: &cancellables)

        // Also wake-refresh when the Mac wakes from sleep.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.store.systemDidWake() }
        }

        settings.$menuBarIconEnabled
            .receive(on: RunLoop.main)
            .sink { [weak self] on in self?.statusItem.isVisible = on }
            .store(in: &cancellables)

        updateStrip()
    }

    func syncPopoverSize() {
        DispatchQueue.main.async { [weak self] in self?.fitPopover() }
    }

    private func fitPopover() {
        guard let view = popover.contentViewController?.view else { return }
        view.layoutSubtreeIfNeeded()
        let fitting = view.fittingSize
        if fitting.height > 10 && fitting.width > 10 {
            let maxH = (NSScreen.main?.visibleFrame.height ?? 800) - 50
            let targetH = min(fitting.height, maxH)
            popover.contentSize = NSSize(width: max(392, fitting.width), height: targetH)
        }
    }

    private func updateStrip() {
        guard settings.menuBarIconEnabled, let button = statusItem.button else { return }
        let dark = button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let view = MenuBarStripView(store: store, settings: settings).environment(\.colorScheme, dark ? .dark : .light)
        let items = MenuBarStripView.items(store: store, settings: settings, target: .menuBar)
        let summary = items.isEmpty ? "尚無資料" : items.map { $0.1.summary(showRemaining: settings.showRemaining) }.joined(separator: "\n")
        button.setAccessibilityValue(summary)
        button.toolTip = summary
        let renderer = ImageRenderer(content: view)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2.0
        if let image = renderer.nsImage {
            image.isTemplate = false
            button.image = image
            button.title = ""
            // Lock exact status item length so carousel rotation or digit count changes never resize the button.
            statusItem.length = ceil(image.size.width) + 2
        } else {
            button.image = nil
            button.title = "◎ UsageView"
            statusItem.length = NSStatusItem.variableLength
        }
    }

    @objc private func handleClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showContextMenu(from: sender)
        } else {
            togglePopover(from: sender)
        }
    }

    private func togglePopover(from button: NSStatusBarButton) {
        togglePopover(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    /// For the global shortcut. False when the menu bar icon is off, so the floating ball should open its panel instead.
    func togglePopoverFromMenuBar() -> Bool {
        guard settings.menuBarIconEnabled, let button = statusItem.button else { return false }
        togglePopover(from: button)
        return true
    }

    /// Fills the rings and bars from empty as a dashboard opens.
    func playGaugeReveal() {
        guard !Motion.isReduced else { return }
        gaugeReveal = 0
        DispatchQueue.main.async { [weak self] in
            withAnimation(.spring(response: 0.7, dampingFraction: 0.85)) { self?.gaugeReveal = 1 }
        }
    }

    var isPopoverShown: Bool { popover.isShown }
    /// Lets the floating ball close its edge dashboard, which shares this controller's page state.
    var onWillShowPopover: (() -> Void)?

    /// A second dashboard sharing this controller's page state, for the floating ball's edge-docked panel.
    func makeDashboardView() -> DashboardView {
        DashboardView(store: store, settings: settings, updater: updater, controller: self)
    }

    func togglePopover(relativeTo rect: NSRect, of view: NSView, preferredEdge: NSRectEdge) {
        if popover.isShown {
            popover.performClose(nil)
            showingSettings = false
            showingStats = false
            showingConversations = false
            statsProvider = nil
            stopMonitoringOutsideClicks()
        } else {
            showingSettings = false
            showingStats = false
            showingConversations = false
            statsProvider = nil
            onWillShowPopover?()
            popover.contentViewController = popoverContent
            fitPopover() // before it shows, so it doesn't open at an old size and jump
            playGaugeReveal()
            popover.animates = !Motion.isReduced
            popover.show(relativeTo: rect, of: view, preferredEdge: preferredEdge)
            popover.contentViewController?.view.window?.makeKey()
            syncPopoverSize()
            startMonitoringOutsideClicks()
        }
    }

    func popoverDidClose(_ notification: Notification) {
        showingSettings = false
        showingStats = false
        showingConversations = false
        statsProvider = nil
        stopMonitoringOutsideClicks()
        if !popover.isShown { popover.contentViewController = nil } // it may have been opened again while closing
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        let refreshItem = NSMenuItem(title: "立即重新整理", action: #selector(menuRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let updateItem = NSMenuItem(title: "檢查 GitHub 更新…", action: #selector(menuCheckUpdates), keyEquivalent: "u")
        updateItem.target = self
        menu.addItem(updateItem)

        let ballItem = NSMenuItem(
            title: settings.floatingBallEnabled ? "關閉懸浮球" : "顯示懸浮球",
            action: #selector(menuToggleFloatingBall),
            keyEquivalent: "f"
        )
        ballItem.target = self
        menu.addItem(ballItem)

        let settingsItem = NSMenuItem(title: "設定…", action: #selector(menuSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let convItem = NSMenuItem(title: "對話紀錄與空間管理…", action: #selector(menuConversations), keyEquivalent: "m")
        convItem.target = self
        menu.addItem(convItem)

        let toolsItem = NSMenuItem(title: "工具管理（Skill / MCP / Plugin）…", action: #selector(menuTools), keyEquivalent: "t")
        toolsItem.target = self
        menu.addItem(toolsItem)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "結束 UsageView", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuRefresh() {
        Task { await store.refresh(manual: true) }
    }

    @objc private func menuToggleFloatingBall() {
        settings.floatingBallEnabled.toggle()
    }

    /// Opens the standalone main window on `page` and dismisses the popover.
    func openMainWindow(_ page: MainPage, statsProvider: ProviderID? = nil) {
        popover.performClose(nil)
        stopMonitoringOutsideClicks()
        MainWindowController.shared.show(page: page, statsProvider: statsProvider)
    }

    @objc private func menuCheckUpdates() {
        openMainWindow(.settings)
        Task { await updater.checkForUpdates() }
    }

    @objc private func menuSettings() { openMainWindow(.settings) }

    @objc private func menuConversations() { openMainWindow(.conversations) }

    @objc private func menuTools() { openMainWindow(.tools) }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    private func startMonitoringOutsideClicks() {
        stopMonitoringOutsideClicks()
        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.popover.performClose(nil)
                self?.showingSettings = false
                self?.showingStats = false
                self?.showingConversations = false
                self?.statsProvider = nil
                self?.stopMonitoringOutsideClicks()
            }
        }
    }

    private func stopMonitoringOutsideClicks() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }
}
