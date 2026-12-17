import AppKit
import CoreGraphics
import SwiftUI

// Borderless NSPanel anchored directly under the macOS menu bar status icon
private final class SkyproPopoverPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

@MainActor
final class SkyProAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let viewModel = SkyProViewModel()

    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var updateMenuItem: NSMenuItem?
    private var updateSepItem: NSMenuItem?
    private var statusInfoItem: NSMenuItem?
    private var toggleAllMenuItem: NSMenuItem?
    private var openMenuItem: NSMenuItem?
    private var logMenuItem: NSMenuItem?
    private var checkUpdateMenuItem: NSMenuItem?
    private var langMenuItem: NSMenuItem?
    private var langAutoItem: NSMenuItem?
    private var langZhItem: NSMenuItem?
    private var langEnItem: NSMenuItem?
    private var uninstallMenuItem: NSMenuItem?
    private var quitMenuItem: NSMenuItem?

    private var mainPanel: SkyproPopoverPanel?
    private var hostingView: NSHostingView<SkyProRootView>?
    private var lastPanelReadyState: Bool?
    private var workspaceObserver: NSObjectProtocol?
    private var statusWinMoveObserver: NSObjectProtocol?
    private var screenChangeObserver: NSObjectProtocol?
    private var outsideClickMonitor: Any?
    private var lastPanelShownTime: TimeInterval = 0
    private var lastPanelHiddenTime: TimeInterval = 0

    // Menu bar icon assets: hollow outline (inactive) + solid black filled (active), zero timers!
    private var idleMenuBarIcon: NSImage?
    private var activeSolidMenuBarIcon: NSImage?

    func applicationDidFinishLaunching(_ notification: Notification) {
        sdCoreBootstrap()

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                sdCoreSetFrontmostPid(app.processIdentifier)
            }
        }

        // Actively request missing OS permissions on startup
        var snap = SkyProStatusSnapshot()
        sdCorePollSnapshot(&snap)
        if snap.screenRecordingGranted == 0 {
            sdCoreRequestScreenRecordingPermission()
        }
        if snap.accessibilityGranted == 0 {
            sdCoreRequestAccessibilityPermission()
        }

        viewModel.onSnapshotUpdated = { [weak self] vm in
            self?.syncMenuAndWindow(vm)
        }
        L10n.shared.onChanged = { [weak self] in
            guard let self = self else { return }
            self.syncMenuAndWindow(self.viewModel)
            self.reanchorPanel(animate: false)
        }

        setupMainAppMenu()
        setupStatusItem()
        viewModel.start()

        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                if self?.mainPanel?.isVisible == true {
                    self?.reanchorPanel(animate: false)
                }
            }
        }

        // macOS places NSStatusItem windows asynchronously after launch; show immediately
        // near top-right and snap cleanly under the status icon as soon as its frame settles.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.showAnchoredPanel()
            self?.observeStatusItemWindow()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
            self?.observeStatusItemWindow()
            if self?.mainPanel?.isVisible == true {
                self?.reanchorPanel(animate: false)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Clicking the Dock icon behaves just like clicking the status bar icon:
        // opens anchored right beneath the status bar icon (or toggles closed if already open).
        let now = ProcessInfo.processInfo.systemUptime
        if let p = mainPanel, p.isVisible {
            if (now - lastPanelShownTime) > 0.35 {
                hideAnchoredPanel()
            }
        } else if (now - lastPanelHiddenTime) > 0.35 {
            showAnchoredPanel()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        removeOutsideClickMonitor()
        if let obs = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceObserver = nil
        }
        if let obs = statusWinMoveObserver {
            NotificationCenter.default.removeObserver(obs)
            statusWinMoveObserver = nil
        }
        if let obs = screenChangeObserver {
            NotificationCenter.default.removeObserver(obs)
            screenChangeObserver = nil
        }
        viewModel.stop()
        sdCoreShutdown()
    }

    private func observeStatusItemWindow() {
        guard statusWinMoveObserver == nil, let btnWin = statusItem?.button?.window else { return }
        statusWinMoveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: btnWin,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, self.mainPanel?.isVisible == true else { return }
                self.reanchorPanel(animate: false)
            }
        }
    }

    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, let p = self.mainPanel, p.isVisible else { return }
                guard self.viewModel.allReady && !self.viewModel.isDriverBusy else { return }
                let mouseLoc = NSEvent.mouseLocation
                if p.frame.contains(mouseLoc) { return }
                if let btn = self.statusItem?.button, let bw = btn.window {
                    let btnScreen = bw.convertToScreen(btn.convert(btn.bounds, to: nil))
                    if btnScreen.insetBy(dx: -4, dy: -4).contains(mouseLoc) { return }
                }
                self.hideAnchoredPanel()
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let mon = outsideClickMonitor {
            NSEvent.removeMonitor(mon)
            outsideClickMonitor = nil
        }
    }

    // MARK: - App Menu (for Dock / Cmd+Q / Cmd+W)

    private func setupMainAppMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)

        let appMenu = NSMenu(title: "Skypro")
        let hideItem = NSMenuItem(title: "Hide Panel", action: #selector(onHidePanelShortcut), keyEquivalent: "w")
        hideItem.target = self
        appMenu.addItem(hideItem)
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit Skypro", action: #selector(onQuitMenu), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu

        NSApp.mainMenu = mainMenu
    }

    @objc private func onHidePanelShortcut() {
        hideAnchoredPanel()
    }

    // MARK: - Menu Bar Icon (Larger Crisp Hollow Outline Idle / Solid Black Filled Active)

    private func drawPilotPlaneIcon(solidFilled: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 26, height: 20), flipped: false) { dstRect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let rect = dstRect.insetBy(dx: 0.5, dy: 0.5)
            let w = rect.width
            let h = rect.height
            let ox = rect.origin.x
            let oy = rect.origin.y

            // Remap original vector bounds ([0.08..0.91] x [0.14..0.77]) to fill the menu bar canvas boldly
            func pt(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
                let ux = (nx - 0.07) / 0.86
                let uy = (ny - 0.13) / 0.66
                return CGPoint(x: ox + (1.0 - ux) * w, y: oy + uy * h)
            }

            ctx.saveGState()
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.setStrokeColor(NSColor.black.cgColor)

            let lw: CGFloat   = 1.45
            let thin: CGFloat = 1.25

            if solidFilled {
                // 1) Solid filled fuselage
                ctx.beginPath()
                ctx.move(to: pt(0.60, 0.50))
                ctx.addLine(to: pt(0.74, 0.49))
                ctx.addCurve(to: pt(0.75, 0.30), control1: pt(0.845, 0.475), control2: pt(0.845, 0.315))
                ctx.addCurve(to: pt(0.16, 0.37), control1: pt(0.55, 0.285), control2: pt(0.32, 0.31))
                ctx.addLine(to: pt(0.10, 0.55))
                ctx.addQuadCurve(to: pt(0.20, 0.56), control: pt(0.125, 0.615))
                ctx.addLine(to: pt(0.27, 0.46))
                ctx.addLine(to: pt(0.37, 0.47))
                ctx.closePath()
                ctx.fillPath()

                // 2) Solid filled lower wing
                ctx.beginPath()
                ctx.move(to: pt(0.56, 0.30))
                ctx.addLine(to: pt(0.41, 0.16))
                ctx.addQuadCurve(to: pt(0.35, 0.21), control: pt(0.34, 0.16))
                ctx.addLine(to: pt(0.42, 0.31))
                ctx.closePath()
                ctx.fillPath()

                // 3) Solid filled pilot head
                ctx.beginPath()
                ctx.addArc(center: pt(0.49, 0.675), radius: 2.35, startAngle: 0, endAngle: .pi * 2, clockwise: false)
                ctx.fillPath()
            }

            // Crisp outer line-art strokes (fuselage, wing, propeller, pilot, scarf)
            ctx.setLineWidth(lw)
            ctx.beginPath()
            ctx.move(to: pt(0.60, 0.50))
            ctx.addLine(to: pt(0.74, 0.49))
            ctx.addCurve(to: pt(0.75, 0.30), control1: pt(0.845, 0.475), control2: pt(0.845, 0.315))
            ctx.addCurve(to: pt(0.16, 0.37), control1: pt(0.55, 0.285), control2: pt(0.32, 0.31))
            ctx.addLine(to: pt(0.10, 0.55))
            ctx.addQuadCurve(to: pt(0.20, 0.56), control: pt(0.125, 0.615))
            ctx.addLine(to: pt(0.27, 0.46))
            ctx.addLine(to: pt(0.37, 0.47))
            ctx.strokePath()

            ctx.beginPath()
            ctx.move(to: pt(0.56, 0.30))
            ctx.addLine(to: pt(0.41, 0.16))
            ctx.addQuadCurve(to: pt(0.35, 0.21), control: pt(0.34, 0.16))
            ctx.addLine(to: pt(0.42, 0.31))
            ctx.strokePath()

            ctx.setLineWidth(thin)
            ctx.beginPath()
            ctx.move(to: pt(0.83, 0.395))
            ctx.addLine(to: pt(0.885, 0.395))
            ctx.move(to: pt(0.895, 0.235))
            ctx.addLine(to: pt(0.895, 0.555))
            ctx.strokePath()

            ctx.setLineWidth(lw * 0.92)
            ctx.beginPath()
            ctx.addArc(center: pt(0.49, 0.675), radius: 2.15, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()

            ctx.beginPath()
            ctx.move(to: pt(0.485, 0.595))
            ctx.addLine(to: pt(0.475, 0.465))
            ctx.move(to: pt(0.485, 0.56))
            ctx.addLine(to: pt(0.575, 0.525))
            ctx.strokePath()

            ctx.setLineWidth(thin * 0.95)
            ctx.beginPath()
            ctx.move(to: pt(0.44, 0.595))
            ctx.addCurve(to: pt(0.255, 0.655), control1: pt(0.375, 0.63), control2: pt(0.32, 0.61))
            ctx.strokePath()

            ctx.restoreGState()
            return true
        }
        img.isTemplate = true
        return img
    }

    private func prepareMenuBarIcons() {
        idleMenuBarIcon = drawPilotPlaneIcon(solidFilled: false)
        activeSolidMenuBarIcon = drawPilotPlaneIcon(solidFilled: true)
    }

    private func updateMenuBarIconState(active: Bool) {
        let target = active ? activeSolidMenuBarIcon : idleMenuBarIcon
        if statusItem?.button?.image !== target {
            statusItem?.button?.image = target
        }
    }

    private func setupStatusItem() {
        prepareMenuBarIcons()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = idleMenuBarIcon
        item.button?.target = self
        item.button?.action = #selector(onStatusItemClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item

        let menu = NSMenu()
        menu.autoenablesItems = false

        let updItem = NSMenuItem(title: "", action: #selector(onOpenUpdateMenu), keyEquivalent: "")
        updItem.target = self
        updItem.isHidden = true
        menu.addItem(updItem)
        updateMenuItem = updItem

        let updSep = NSMenuItem.separator()
        updSep.isHidden = true
        menu.addItem(updSep)
        updateSepItem = updSep

        let stItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        stItem.isEnabled = false
        menu.addItem(stItem)
        statusInfoItem = stItem

        menu.addItem(.separator())

        let toggleItem = NSMenuItem(title: "", action: #selector(onToggleAllMenu), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)
        toggleAllMenuItem = toggleItem

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "", action: #selector(onShowMainWindowMenu), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)
        openMenuItem = openItem

        let logItem = NSMenuItem(title: "", action: #selector(onCopyLogMenu), keyEquivalent: "")
        logItem.target = self
        menu.addItem(logItem)
        logMenuItem = logItem

        let chkItem = NSMenuItem(title: "", action: #selector(onCheckUpdatesMenu), keyEquivalent: "")
        chkItem.target = self
        menu.addItem(chkItem)
        checkUpdateMenuItem = chkItem

        let langItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        let langSub = NSMenu()
        let lAuto = NSMenuItem(title: "", action: #selector(onLangAutoMenu), keyEquivalent: "")
        lAuto.target = self
        langSub.addItem(lAuto)
        langAutoItem = lAuto

        let lZh = NSMenuItem(title: "简体中文", action: #selector(onLangZhMenu), keyEquivalent: "")
        lZh.target = self
        langSub.addItem(lZh)
        langZhItem = lZh

        let lEn = NSMenuItem(title: "English", action: #selector(onLangEnMenu), keyEquivalent: "")
        lEn.target = self
        langSub.addItem(lEn)
        langEnItem = lEn

        langItem.submenu = langSub
        menu.addItem(langItem)
        langMenuItem = langItem

        let uninstItem = NSMenuItem(title: "", action: #selector(onUninstallDriverMenu), keyEquivalent: "")
        uninstItem.target = self
        menu.addItem(uninstItem)
        uninstallMenuItem = uninstItem

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "", action: #selector(onQuitMenu), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        quitMenuItem = quitItem

        statusMenu = menu
    }

    private func syncMenuAndWindow(_ vm: SkyProViewModel) {
        let l = L10n.shared

        let protectionActive = vm.isProtectionActive
        updateMenuBarIconState(active: protectionActive)

        statusItem?.button?.toolTip = protectionActive
            ? l.s("Skypro 运行保护中（左键展开 · 右键菜单）", "Skypro Active (Left-click panel · Right-click menu)")
            : l.s("Skypro（左键打开面板 · 右键菜单）", "Skypro (Left-click panel · Right-click menu)")

        if let newVer = vm.availableUpdateVersion {
            updateMenuItem?.title = l.s("发现新版本 v\(newVer) — 前往下载…", "Update Available v\(newVer) — Download…")
            updateMenuItem?.isHidden = false
            updateSepItem?.isHidden = false
        } else {
            updateMenuItem?.isHidden = true
            updateSepItem?.isHidden = true
        }

        if !vm.allReady {
            statusInfoItem?.title = l.s("状态：未就绪", "Status: Setup Required")
        } else if protectionActive {
            statusInfoItem?.title = l.s("状态：保护中", "Status: Active")
        } else {
            statusInfoItem?.title = l.s("状态：已暂停", "Status: Paused")
        }

        toggleAllMenuItem?.title = protectionActive
            ? l.s("关闭全部保护", "Turn Off Protection")
            : l.s("一键开启保护", "Turn On Protection")
        toggleAllMenuItem?.isEnabled = vm.allReady
        toggleAllMenuItem?.state     = protectionActive ? .on : .off

        openMenuItem?.title        = l.s("打开面板", "Open Panel")
        logMenuItem?.title         = l.s("复制日志", "Copy Logs")
        checkUpdateMenuItem?.title = l.s("检查更新…", "Check for Updates…")
        langMenuItem?.title        = l.s("语言 / Language", "Language / 语言")
        langAutoItem?.title        = l.systemAutoLabel
        langAutoItem?.state        = (l.setting == .auto) ? .on : .off
        langZhItem?.state          = (l.setting == .zh) ? .on : .off
        langEnItem?.state          = (l.setting == .en) ? .on : .off
        uninstallMenuItem?.title   = l.s("卸载驱动…", "Uninstall Driver…")
        quitMenuItem?.title        = l.s("退出 Skypro", "Quit Skypro")

        if let p = mainPanel, p.isVisible {
            let stateChanged = (lastPanelReadyState != vm.allReady)
            lastPanelReadyState = vm.allReady
            DispatchQueue.main.async { [weak self] in
                self?.reanchorPanel(animate: stateChanged)
            }
        } else {
            lastPanelReadyState = vm.allReady
        }
    }

    // MARK: - Status-Bar Anchored Panel

    private func ensurePanel() -> SkyproPopoverPanel {
        if let p = mainPanel {
            return p
        }
        lastPanelReadyState = viewModel.allReady

        let p = SkyproPopoverPanel(
            contentRect: NSRect(x: 0, y: 0, width: SkyProWindowMetrics.width, height: 260),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.appearance = NSAppearance(named: .aqua)
        p.delegate = self
        p.onEscape = { [weak self] in
            self?.hideAnchoredPanel()
        }

        let host = NSHostingView(rootView: SkyProRootView(vm: viewModel))
        if #available(macOS 13.3, *) {
            host.safeAreaRegions = []
        }
        host.layoutSubtreeIfNeeded()
        let fit = host.fittingSize
        let h = max(140, ceil(fit.height))
        host.frame = NSRect(x: 0, y: 0, width: SkyProWindowMetrics.width, height: h)
        host.autoresizingMask = [.width, .height]
        p.contentView = host
        hostingView = host
        mainPanel = p
        return p
    }

    private func computeAnchoredFrame(forWidth w: CGFloat, height h: CGFloat) -> NSRect {
        let edgeMargin: CGFloat = 10
        let barGap: CGFloat = 6

        if let btn = statusItem?.button, let btnWin = btn.window {
            let btnRectInWin = btn.convert(btn.bounds, to: nil)
            let btnScreen = btnWin.convertToScreen(btnRectInWin)
            let screen = btnWin.screen
                ?? NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: btnScreen.midX, y: btnScreen.midY)) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
            let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1496, height: 940)
            let fullFrame = screen?.frame ?? vf

            // Guard against uninitialized (0, 0) status-item frame before macOS finishes menu bar layout
            let inMenuBarBand = btnScreen.width >= 8 &&
                                btnScreen.height >= 8 &&
                                btnScreen.maxY >= vf.maxY - 4 &&
                                btnScreen.minY >= vf.maxY - 64 &&
                                btnScreen.minX >= fullFrame.minX &&
                                btnScreen.maxX <= fullFrame.maxX + 4

            if inMenuBarBand {
                // Align cleanly under the status icon (like macOS Wi-Fi button):
                // center under icon by default, and shift smoothly left/right if near either screen edge
                // so the entire panel is ALWAYS 100% visible on screen.
                var x = btnScreen.midX - w * 0.5
                if x + w > vf.maxX - edgeMargin {
                    x = vf.maxX - w - edgeMargin
                }
                if x < vf.minX + edgeMargin {
                    x = vf.minX + edgeMargin
                }
                let topAnchor = min(btnScreen.minY, vf.maxY) - barGap
                let y = max(vf.minY + edgeMargin, topAnchor - h)
                return NSRect(x: round(x), y: round(y), width: w, height: h)
            }
        }

        // Clean top-right menu-bar fallback before statusItem window finishes initial placement
        let vf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1496, height: 940)
        return NSRect(
            x: round(vf.maxX - w - edgeMargin),
            y: round(vf.maxY - h - barGap),
            width: w,
            height: h
        )
    }

    private func reanchorPanel(animate: Bool) {
        guard let p = mainPanel, let host = hostingView else { return }
        host.layoutSubtreeIfNeeded()
        let h = max(140, ceil(host.fittingSize.height))
        let targetFrame = computeAnchoredFrame(forWidth: SkyProWindowMetrics.width, height: h)
        if abs(p.frame.origin.x - targetFrame.origin.x) > 0.5 ||
           abs(p.frame.origin.y - targetFrame.origin.y) > 0.5 ||
           abs(p.frame.size.height - targetFrame.size.height) > 0.5 {
            p.setFrame(targetFrame, display: true, animate: animate)
            host.frame = NSRect(x: 0, y: 0, width: SkyProWindowMetrics.width, height: h)
        }
    }

    private func showAnchoredPanel() {
        let p = ensurePanel()
        lastPanelShownTime = ProcessInfo.processInfo.systemUptime
        viewModel.setWindowVisible(true)
        viewModel.refreshNow(forceNotify: true)
        reanchorPanel(animate: false)
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        installOutsideClickMonitor()
    }

    private func hideAnchoredPanel() {
        removeOutsideClickMonitor()
        lastPanelHiddenTime = ProcessInfo.processInfo.systemUptime
        mainPanel?.orderOut(nil)
        viewModel.setWindowVisible(false)
    }

    // MARK: - Menu Actions

    @objc private func onStatusItemClicked() {
        guard let ev = NSApp.currentEvent else { return }
        if ev.type == .rightMouseUp || ev.type == .rightMouseDown {
            hideAnchoredPanel()
            viewModel.refreshNow(forceNotify: true)
            if let menu = statusMenu {
                menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            }
        } else {
            if let p = mainPanel, p.isVisible {
                hideAnchoredPanel()
            } else {
                showAnchoredPanel()
            }
        }
    }

    @objc private func onOpenUpdateMenu() {
        viewModel.openUpdateDownloadPage()
    }

    @objc private func onShowMainWindowMenu() {
        showAnchoredPanel()
    }

    @objc private func onToggleAllMenu() {
        guard viewModel.allReady else { showAnchoredPanel(); return }
        viewModel.toggleAllProtection()
    }

    @objc private func onCopyLogMenu() {
        viewModel.copyRecentLogs()
    }

    @objc private func onCheckUpdatesMenu() {
        viewModel.checkForUpdates(userInitiated: true)
    }

    @objc private func onLangAutoMenu() {
        L10n.shared.setLanguage(.auto)
    }

    @objc private func onLangZhMenu() {
        L10n.shared.setLanguage(.zh)
    }

    @objc private func onLangEnMenu() {
        L10n.shared.setLanguage(.en)
    }

    @objc private func onUninstallDriverMenu() {
        viewModel.requestUninstallVHID()
    }

    @objc private func onQuitMenu() {
        NSApp.terminate(nil)
    }
}
