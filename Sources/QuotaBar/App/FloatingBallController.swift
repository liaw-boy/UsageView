import AppKit
import Combine
import QuotaBarCore
import SwiftUI

/// Always-on-top, draggable floating ball / pill widget that frees up macOS menu bar space.
/// Left-click toggles the Dashboard popover anchored to the widget; drag repositions it and persists its origin;
/// right-click opens a quick context menu.
@MainActor
final class FloatingBallController: NSObject {
    private let store: SnapshotStore
    private let settings: SettingsStore
    private weak var statusItem: StatusItemController?
    private var panel: NSPanel?
    private var hostingView: NSHostingView<FloatingBallView>?
    private var dragView: FloatingDragContainerView?
    private var isHovering = false
    private var cancellables = Set<AnyCancellable>()

    init(store: SnapshotStore, settings: SettingsStore, statusItem: StatusItemController) {
        self.store = store
        self.settings = settings
        self.statusItem = statusItem
        super.init()

        settings.$floatingBallEnabled
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in
                self?.setVisible(enabled)
            }
            .store(in: &cancellables)

        settings.$floatingBallOpacity
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applyOpacity() }
            .store(in: &cancellables)

        settings.$floatingBallEdgeHide
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                // @Published fires before the value is stored, so read it on the next turn.
                DispatchQueue.main.async {
                    guard let self else { return }
                    if !self.settings.floatingBallEdgeHide { self.hideDashPanel() }
                    self.applyOpacity()
                    self.syncPanelSize()
                }
            }
            .store(in: &cancellables)

        store.objectWillChange
            .merge(with: settings.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncPanelSize()
            }
            .store(in: &cancellables)

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.clampPanelToVisibleScreen() }
        }

        if settings.floatingBallEnabled {
            setVisible(true)
        }
    }

    private func setVisible(_ visible: Bool) {
        if visible {
            if panel == nil {
                createPanel()
            }
            syncPanelSize()
            clampPanelToVisibleScreen()
            panel?.orderFrontRegardless()
        } else {
            // orderOut sends no mouseExited, so drop hover state here or it lingers into the next show.
            isHovering = false
            hideDashPanel()
            panel?.orderOut(nil)
        }
    }

    private func createPanel() {
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 64, height: 64),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        statusItem?.onWillShowPopover = { [weak self] in self?.hideDashPanel() }
        let rootView = FloatingBallView(store: store, settings: settings)
        let hosting = NSHostingView(rootView: rootView)
        hosting.translatesAutoresizingMaskIntoConstraints = false

        let container = FloatingDragContainerView()
        container.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: container.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])

        container.onClick = { [weak self] view in
            self?.handleLeftClick(from: view)
        }
        container.onRightClick = { [weak self] view, event in
            self?.showContextMenu(from: view, event: event)
        }
        container.allowsMenuAndDrag = { [weak self] in self?.settings.floatingBallEdgeHide != true }
        container.onHover = { [weak self] hovering in
            self?.isHovering = hovering
            self?.applyOpacity()
            if hovering, self?.settings.floatingBallEdgeHide == true { self?.showDashPanel() }
        }
        container.onDragEnded = { [weak self] origin in
            guard let self else { return }
            self.clampPanelToVisibleScreen()
            if let finalOrigin = self.panel?.frame.origin {
                self.settings.saveFloatingBallOrigin(finalOrigin)
            } else {
                self.settings.saveFloatingBallOrigin(origin)
            }
        }

        p.contentView = container
        self.panel = p
        self.hostingView = hosting
        self.dragView = container
        applyOpacity()

        // Initial placement: saved origin or top-right corner of main screen.
        let size = hosting.fittingSize
        let initialSize = NSSize(width: max(54, size.width), height: max(36, size.height))
        if let saved = settings.savedFloatingBallOrigin() {
            p.setFrame(NSRect(origin: saved, size: initialSize), display: false)
        } else if let visible = NSScreen.main?.visibleFrame {
            let origin = NSPoint(x: visible.maxX - initialSize.width - 18,
                                 y: visible.maxY - initialSize.height - 18)
            p.setFrame(NSRect(origin: origin, size: initialSize), display: false)
        }
    }

    /// Fully opaque while the pointer is over the ball, the chosen opacity otherwise. Set on the panel (not in
    /// SwiftUI) because `onHover` doesn't fire in a non-activating panel while the app is in the background.
    private func applyOpacity() {
        guard let panel else { return }
        let target = settings.floatingBallEdgeHide ? (dashTimer == nil ? 1.0 : 0.0)  // handle steps aside for the dashboard
            : isHovering ? 1.0 : settings.floatingBallOpacity
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Motion.duration(0.16)
            panel.animator().alphaValue = target
        }
    }

    private func syncPanelSize() {
        guard panel != nil, hostingView != nil, settings.floatingBallEnabled else { return }
        // objectWillChange fires before SwiftUI re-lays out (e.g. switching to "全部" widens the ball), so measure
        // now and once more after the new layout has settled.
        for delay in [0.0, 0.15] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.resizeToFit() }
        }
    }

    private func resizeToFit() {
        guard let panel, let hosting = hostingView, settings.floatingBallEnabled else { return }
        hosting.layoutSubtreeIfNeeded()
        let fit = hosting.fittingSize
        guard fit.width > 10, fit.height > 10 else { return }
        let newSize = NSSize(width: ceil(fit.width), height: ceil(fit.height))
        var frame = panel.frame
        if abs(frame.width - newSize.width) > 0.5 || abs(frame.height - newSize.height) > 0.5 {
            // Keep the right/top anchor stable when switching between orb and pill near the right edge.
            if let screen = currentScreen(of: panel),
               frame.midX > screen.visibleFrame.midX {
                frame.origin.x = frame.maxX - newSize.width
            }
            frame.origin.y = frame.maxY - newSize.height
            frame.size = newSize
            panel.setFrame(frame, display: true)
        }
        clampPanelToVisibleScreen()
    }

    private func clampPanelToVisibleScreen() {
        guard let panel, let visible = currentScreen(of: panel)?.visibleFrame else { return }
        var frame = panel.frame
        let margin: CGFloat = 6
        frame.origin.x = min(max(frame.origin.x, visible.minX + margin), max(visible.minX + margin, visible.maxX - frame.width - margin))
        frame.origin.y = min(max(frame.origin.y, visible.minY + margin), max(visible.minY + margin, visible.maxY - frame.height - margin))
        if settings.floatingBallEdgeHide {
            frame.origin.x = visible.maxX - frame.width  // only the handle is shown, flush with the edge
        }
        panel.setFrameOrigin(frame.origin)
    }

    private var dashPanel: NSPanel?
    private var dashHosting: NSView?
    private var dashSlider: NSView?
    private var dashTimer: Timer?
    private var dashOutsideTicks = 0
    /// Set while the dashboard was opened by the shortcut and the pointer has not reached it yet.
    private var dashPinMonitor: Any?

    /// For the global shortcut.
    func toggleDashboard() {
        guard let view = dragView else { return }
        guard settings.floatingBallEdgeHide else { return handleLeftClick(from: view) }
        if dashTimer != nil { return hideDashPanel() }
        showDashPanel()
        guard dashTimer != nil else { return } // no screen to show it on
        unpinDash()
        // The pointer is elsewhere, so leaving can't close it: a click in another app does, until the pointer comes in.
        dashPinMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.hideDashPanel() }
        }
    }

    private func unpinDash() {
        if let dashPinMonitor { NSEvent.removeMonitor(dashPinMonitor) }
        dashPinMonitor = nil
    }

    /// Slides the dashboard in from the right edge as its own window, level with the handle.
    private func showDashPanel() {
        guard let panel, let statusItem, let visible = currentScreen(of: panel)?.visibleFrame else { return }
        if statusItem.isPopoverShown {
            statusItem.togglePopover(relativeTo: .zero, of: panel.contentView!, preferredEdge: .minX)
        }
        let dash = dashPanel ?? makeDashPanel(statusItem)
        dashPanel = dash
        guard let hosting = dashSlider else { return }
        if let content = dashHosting, content.superview == nil {
            content.frame = hosting.bounds
            hosting.addSubview(content, positioned: .below, relativeTo: nil) // under the grip
        }
        dashOutsideTicks = 0
        if !dash.isVisible {
            // The window sits at its final frame and the content slides inside it, so the slide is clipped at the
            // screen edge and never shows up on a monitor to the right.
            dash.setFrame(dashFrame(for: dash, visible: visible), display: false)
            hosting.setFrameOrigin(NSPoint(x: dash.frame.width, y: 0))
            dash.hasShadow = false  // the window's shadow would outline the empty frame while the content slides in
            dash.orderFrontRegardless()
            statusItem.playGaugeReveal()
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Motion.duration(0.25)
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            hosting.animator().setFrameOrigin(.zero)
        }, completionHandler: { [weak self, weak dash] in
            Task { @MainActor [weak self] in
                guard self?.dashTimer != nil else { return }  // already sliding out again
                dash?.hasShadow = true
                dash?.invalidateShadow()
            }
        })
        dashTimer?.invalidate()
        dashTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.dashTick() }
        }
        applyOpacity()
    }

    private func hideDashPanel() {
        unpinDash()
        dashTimer?.invalidate()
        dashTimer = nil
        guard let dash = dashPanel, dash.isVisible, let hosting = dashSlider else { return }
        dash.hasShadow = false
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Motion.duration(0.2)
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            hosting.animator().setFrameOrigin(NSPoint(x: dash.frame.width, y: 0))
        }, completionHandler: { [weak self, weak dash] in
            // Re-shown during the slide-out (timer running again): keep it.
            Task { @MainActor [weak self] in
                guard let self, self.dashTimer == nil else { return }
                dash?.orderOut(nil)
                // In a hidden window SwiftUI still redraws every number animation; detached it stops but keeps its state.
                self.dashHosting?.removeFromSuperview()
                self.applyOpacity()  // handle comes back once the dashboard is gone
            }
        })
    }

    /// Follows the content size (settings / stats pages are taller) and closes once the pointer has been off both
    /// the handle and the dashboard for ~0.5 s, so brushing past doesn't flicker.
    private func dashTick() {
        guard let panel, let dash = dashPanel, dash.isVisible,
              let visible = currentScreen(of: panel)?.visibleFrame else { return }
        let target = dashFrame(for: dash, visible: visible)
        if target != dash.frame { dash.setFrame(target, display: true) }  // follows page height and handle drags
        let mouse = NSEvent.mouseLocation
        // A held button means a drag (e.g. the grip pushed past the screen edge), never a leave; nor is a pointer
        // over one of our own windows, such as the share picker opened from a card.
        let inside = NSEvent.pressedMouseButtons != 0
            || dash.frame.insetBy(dx: -8, dy: -8).contains(mouse) || panel.frame.insetBy(dx: -4, dy: -4).contains(mouse)
            || NSApp.window(withWindowNumber: NSWindow.windowNumber(at: mouse, belowWindowWithWindowNumber: 0)) != nil
        if inside, dash.frame.contains(mouse) { unpinDash() }
        dashOutsideTicks = inside || dashPinMonitor != nil ? 0 : dashOutsideTicks + 1
        if dashOutsideTicks >= 2 { hideDashPanel() }
    }

    /// Moves the (hidden) handle vertically and lets the dashboard follow it.
    private func dashDrag(by dy: CGFloat) {
        guard let panel, let dash = dashPanel, let visible = currentScreen(of: panel)?.visibleFrame else { return }
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: panel.frame.minY + dy))
        clampPanelToVisibleScreen()
        dash.setFrame(dashFrame(for: dash, visible: visible), display: true)
    }

    private func dashFrame(for dash: NSPanel, visible: NSRect) -> NSRect {
        guard let panel, let view = dashHosting else { return dash.frame }
        view.layoutSubtreeIfNeeded()
        let fit = view.fittingSize
        let size = NSSize(width: max(PanelSize.width, ceil(fit.width)), height: min(ceil(fit.height), visible.height - 12))
        let x = visible.maxX - size.width  // flush with the edge, covering the (hidden) handle
        let y = min(max(panel.frame.maxY - size.height, visible.minY + 6), visible.maxY - size.height - 6)
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    private func makeDashPanel(_ statusItem: StatusItemController) -> NSPanel {
        let dash = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: PanelSize.width, height: 400),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        dash.level = .floating
        dash.isOpaque = false
        dash.backgroundColor = .clear
        dash.hasShadow = true
        dash.hidesOnDeactivate = false
        dash.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let hosting = NSHostingView(rootView: statusItem.makeDashboardView())
        hosting.autoresizingMask = [.width, .height]
        // Plain clipping container: the hosting view slides inside it on show/hide.
        let clip = NSView(frame: dash.contentLayoutRect)
        clip.wantsLayer = true
        clip.layer?.cornerRadius = 12
        clip.layer?.masksToBounds = true
        let slider = NSView(frame: clip.bounds)
        slider.autoresizingMask = [.width, .height]
        hosting.frame = slider.bounds
        slider.addSubview(hosting)
        // The handle is hidden under the open dashboard, so this grip moves both up and down.
        let grip = DashGripView(frame: NSRect(x: (slider.bounds.width - 120) / 2, y: slider.bounds.height - 10, width: 120, height: 10))  // stays above the header row
        grip.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        grip.onDrag = { [weak self] dy in self?.dashDrag(by: dy) }
        grip.onDragEnded = { [weak self] in
            guard let self, let panel = self.panel else { return }
            self.settings.saveFloatingBallOrigin(panel.frame.origin)
        }
        slider.addSubview(grip)
        clip.addSubview(slider)
        dash.contentView = clip
        dashHosting = hosting
        dashSlider = slider
        return dash
    }

    /// The screen under the ball's left edge, so a widget pushed against the right edge stays on its own screen.
    private func currentScreen(of panel: NSPanel) -> NSScreen? {
        let probe = NSPoint(x: panel.frame.minX + 1, y: panel.frame.midY)
        return NSScreen.screens.first { $0.frame.contains(probe) } ?? panel.screen ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func handleLeftClick(from view: NSView) {
        guard let panel, let statusItem else { return }
        if settings.floatingBallEdgeHide {
            showDashPanel()  // hover already opened it; a click must not close it under the pointer
            return
        }
        let screen = panel.screen ?? NSScreen.main
        let preferredEdge: NSRectEdge
        if let vis = screen?.visibleFrame {
            preferredEdge = panel.frame.midY > vis.midY ? .minY : .maxY
        } else {
            preferredEdge = .minY
        }
        statusItem.togglePopover(relativeTo: view.bounds, of: view, preferredEdge: preferredEdge)
    }

    private func showContextMenu(from view: NSView, event: NSEvent) {
        let menu = NSMenu()

        let refreshItem = NSMenuItem(title: L("立即重新整理", "Refresh Now"), action: #selector(menuRefresh), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let styleTitle = settings.floatingBallStyle == .orb ? L("切換為「膠囊條」外觀", "Switch to Pill") : L("切換為「圓球」外觀", "Switch to Orb")
        let styleItem = NSMenuItem(title: styleTitle, action: #selector(menuToggleStyle), keyEquivalent: "")
        styleItem.target = self
        menu.addItem(styleItem)

        let pctTitle = settings.showRemaining ? L("切換為「已用 %」", "Switch to % Used") : L("切換為「剩餘 %」", "Switch to % Left")
        let pctItem = NSMenuItem(title: pctTitle, action: #selector(menuToggleRemaining), keyEquivalent: "")
        pctItem.target = self
        menu.addItem(pctItem)

        let edgeItem = NSMenuItem(title: L("貼右邊自動隱藏", "Hide at the Right Edge"), action: #selector(menuToggleEdgeHide), keyEquivalent: "")
        edgeItem.target = self
        edgeItem.state = settings.floatingBallEdgeHide ? .on : .off
        menu.addItem(edgeItem)

        let barItem = NSMenuItem(title: L("顯示狀態列圖示", "Show Menu Bar Icon"), action: #selector(menuToggleMenuBarIcon), keyEquivalent: "")
        barItem.target = self
        barItem.state = settings.menuBarIconEnabled ? .on : .off
        menu.addItem(barItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: L("設定…", "Settings…"), action: #selector(menuOpenSettings), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let hideBallItem = NSMenuItem(title: L("關閉懸浮球", "Hide Floating Ball"), action: #selector(menuHideBall), keyEquivalent: "")
        hideBallItem.target = self
        menu.addItem(hideBallItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: L("結束 UsageView", "Quit UsageView"), action: #selector(menuQuit), keyEquivalent: "")
        quitItem.target = self
        menu.addItem(quitItem)

        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    @objc private func menuRefresh() {
        Task { await store.refresh(manual: true) }
    }

    @objc private func menuToggleStyle() {
        settings.floatingBallStyle = settings.floatingBallStyle == .orb ? .pill : .orb
    }

    @objc private func menuToggleRemaining() {
        settings.showRemaining.toggle()
    }

    @objc private func menuToggleEdgeHide() {
        settings.floatingBallEdgeHide.toggle()
    }

    @objc private func menuToggleMenuBarIcon() {
        settings.menuBarIconEnabled.toggle()
    }

    @objc private func menuOpenSettings() {
        statusItem?.openMainWindow(.settings)
    }

    @objc private func menuHideBall() {
        settings.floatingBallEnabled = false
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }
}

/// Distinguishes click vs drag on the floating panel without stealing focus from other apps.
private final class FloatingDragContainerView: NSView {
    var onClick: ((NSView) -> Void)?
    var onRightClick: ((NSView, NSEvent) -> Void)?
    var onDragEnded: ((NSPoint) -> Void)?
    var onHover: ((Bool) -> Void)?
    /// False for the edge handle: hovering it opens the dashboard, so it needs no menu or drag.
    var allowsMenuAndDrag: () -> Bool = { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

    private var initialMouseScreen: NSPoint = .zero
    private var initialWindowOrigin: NSPoint = .zero
    private var isDragging = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            if allowsMenuAndDrag() { onRightClick?(self, event) }
            return
        }
        initialMouseScreen = NSEvent.mouseLocation
        initialWindowOrigin = window?.frame.origin ?? .zero
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, allowsMenuAndDrag() else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - initialMouseScreen.x
        let dy = current.y - initialMouseScreen.y
        if !isDragging && hypot(dx, dy) >= 4 {
            isDragging = true
        }
        if isDragging {
            window.setFrameOrigin(NSPoint(x: initialWindowOrigin.x + dx, y: initialWindowOrigin.y + dy))
        }
    }

    override func mouseUp(with event: NSEvent) {
        if isDragging {
            isDragging = false
            if let origin = window?.frame.origin {
                onDragEnded?(origin)
            }
        } else {
            onClick?(self)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if allowsMenuAndDrag() { onRightClick?(self, event) }
    }
}

// MARK: - SwiftUI Floating Ball / Pill View


private struct FloatingBallView: View {
    @ObservedObject var store: SnapshotStore
    @ObservedObject var settings: SettingsStore
    @State private var isHovered = false

    private var orbItems: [(ProviderID, ProviderSnapshot)] {
        MenuBarStripView.items(store: store, settings: settings, target: .floatingBall)
    }

    var body: some View {
        Group {
            if settings.floatingBallEdgeHide {
                edgeHandle
            } else {
                switch settings.floatingBallStyle {
                case .orb:
                    orbBody
                case .pill:
                    pillBody
                }
            }
        }
        .interfaceLanguage(settings.language)
        .onHover { hovering in
            withAnimation(Motion.quick) {
                isHovered = hovering
            }
        }
    }

    /// Light grey tab growing out of the right screen edge (square, borderless on that side); hovering it slides
    /// the dashboard out.
    private var edgeHandle: some View {
        let tab = UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 8, style: .continuous)
        return tab
            .fill(LinearGradient(colors: [Color(white: 0.92), Color(white: 0.78)], startPoint: .top, endPoint: .bottom))
            .overlay(
                Image(systemName: "chevron.compact.left")
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(Color(white: 0.25))
                    .padding(.leading, 1)
            )
            .shadow(color: .black.opacity(0.35), radius: 3, x: -1)
            .frame(width: 13, height: 64)
            .padding(.vertical, 5)
            .padding(.leading, 5)
            .accessibilityLabel(L("UsageView 面板（滑鼠移入展開）", "UsageView panel (move the pointer here to open)"))
    }

    @ViewBuilder
    private var orbBody: some View {
        let items = orbItems
        if items.isEmpty {
            orb(nil)
        } else {
            HStack(spacing: 2) {
                ForEach(items, id: \.0) { item in orb(item) }
            }
        }
    }

    private func orb(_ item: (ProviderID, ProviderSnapshot)?) -> some View {
        ZStack {
            Circle()
                .fill(Theme.adaptive(0xF1F1EF, 0x202227).opacity(0.94))
                .overlay(
                    Circle().strokeBorder(Theme.ink.opacity(isHovered ? 0.28 : 0.14), lineWidth: 1)
                )

            if let (id, snap) = item {
                if snap.lines.isEmpty {
                    VStack(spacing: 1) {
                        ProviderLogoView(provider: id, size: 13, tinted: true)
                        Text(MenuBarStripView.spendText(snap.localSpend?.todayCostUSD ?? 0))
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Theme.ink)
                    }
                } else {
                    DualRingGauge(
                        provider: id,
                        lines: snap.lines,
                        showRemaining: settings.showRemaining,
                        size: 46,
                        lineWidth: 3.4,
                        showWeekly: settings.floatingBallMetricMode == .sessionAndWeekly
                    )
                    .overlay {
                        VStack(spacing: 0.5) {
                            ProviderLogoView(provider: id, size: 11, tinted: true)
                            Text((snap.sessionPercent ?? snap.weeklyPercent)
                                .map { Theme.formattedPercent($0, showRemaining: settings.showRemaining) } ?? "—")
                                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(Theme.ink)
                        }
                        .padding(.top, 1)
                        .background(Circle().fill(Theme.adaptive(0xF1F1EF, 0x202227)).frame(width: 28, height: 28))
                    }
                }
            } else {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.ink.opacity(0.85))
            }
        }
        .frame(width: 54, height: 54)
        .padding(4)
    }

    private var pillBody: some View {
        MenuBarStripView(store: store, settings: settings, target: .floatingBall)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(Theme.adaptive(0xF1F1EF, 0x202227).opacity(0.94))
            )
            .overlay(
                Capsule()
                    .strokeBorder(Theme.ink.opacity(isHovered ? 0.28 : 0.15), lineWidth: 1)
            )
            .padding(4)
    }
}

/// Borderless panels refuse key status by default; the dashboard needs it for text fields and keyboard focus.
private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Small pill at the top of the edge dashboard; vertical drags move the dashboard and its handle.
private final class DashGripView: NSView {
    var onDrag: ((CGFloat) -> Void)?
    var onDragEnded: (() -> Void)?
    private var lastY: CGFloat = 0

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func draw(_ dirtyRect: NSRect) {
        let pill = NSRect(x: bounds.midX - 18, y: bounds.midY - 2, width: 36, height: 4)
        NSColor(white: 0.75, alpha: 0.8).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 2, yRadius: 2).fill()
    }

    override func mouseDown(with event: NSEvent) { lastY = NSEvent.mouseLocation.y; NSCursor.closedHand.set() }
    override func mouseDragged(with event: NSEvent) {
        let y = NSEvent.mouseLocation.y
        onDrag?(y - lastY)
        lastY = y
    }
    override func mouseUp(with event: NSEvent) { NSCursor.openHand.set(); onDragEnded?() }
}
