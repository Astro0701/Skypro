import AppKit
import CoreGraphics
import SwiftUI

@MainActor
final class SkyProAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let viewModel = SkyProViewModel()

    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var updateMenuItem: NSMenuItem?
    private var updateSepItem: NSMenuItem?
    private var statusInfoItem: NSMenuItem?
    private var mirrorMenuItem: NSMenuItem?
    private var vhidMenuItem: NSMenuItem?
    private var openMenuItem: NSMenuItem?
    private var logMenuItem: NSMenuItem?
    private var checkUpdateMenuItem: NSMenuItem?
    private var langMenuItem: NSMenuItem?
    private var langAutoItem: NSMenuItem?
    private var langZhItem: NSMenuItem?
    private var langEnItem: NSMenuItem?
    private var uninstallMenuItem: NSMenuItem?
    private var quitMenuItem: NSMenuItem?

    private var mainWindow: NSWindow?
    private var hostingView: NSHostingView<SkyProRootView>?
    private var lastWindowReadyState: Bool?
    private var workspaceObserver: NSObjectProtocol?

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
        }

        setupStatusItem()
        viewModel.start()
        showMainWindow()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let obs = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceObserver = nil
        }
        viewModel.stop()
        sdCoreShutdown()
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === mainWindow {
            viewModel.setWindowVisible(false)
        }
    }

    // MARK: - Menu Bar Icon & Menu

    private func makePilotMenuBarIcon() -> NSImage {
        let img = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { dstRect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let rect = dstRect.insetBy(dx: 0.5, dy: 0.5)
            let w = rect.width
            let h = rect.height
            let ox = rect.origin.x
            let oy = rect.origin.y
            func pt(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
                CGPoint(x: ox + (1.0 - nx) * w, y: oy + ny * h)
            }

            ctx.saveGState()
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            let lw = w * 0.048 * 1.25
            let thin = lw * 0.82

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
            ctx.addArc(center: pt(0.49, 0.675), radius: w * 0.072, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()

            ctx.beginPath()
            ctx.move(to: pt(0.485, 0.595))
            ctx.addLine(to: pt(0.475, 0.465))
            ctx.move(to: pt(0.485, 0.56))
            ctx.addLine(to: pt(0.575, 0.525))
            ctx.strokePath()

            ctx.setLineWidth(thin * 0.90)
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

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = makePilotMenuBarIcon()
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

        let mItem = NSMenuItem(title: "", action: #selector(onToggleMirrorMenu), keyEquivalent: "")
        mItem.target = self
        menu.addItem(mItem)
        mirrorMenuItem = mItem

        let vItem = NSMenuItem(title: "", action: #selector(onToggleVHIDMenu), keyEquivalent: "")
        vItem.target = self
        menu.addItem(vItem)
        vhidMenuItem = vItem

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

        statusItem?.button?.toolTip = l.s("Skypro（左键打开面板 · 右键菜单）", "Skypro (Left-click panel · Right-click menu)")

        if let newVer = vm.availableUpdateVersion {
            updateMenuItem?.title = l.s("发现新版本 v\(newVer) — 前往下载…", "Update Available v\(newVer) — Download…")
            updateMenuItem?.isHidden = false
            updateSepItem?.isHidden = false
        } else {
            updateMenuItem?.isHidden = true
            updateSepItem?.isHidden = true
        }

        statusInfoItem?.title = vm.allReady ? l.s("状态：已就绪", "Status: Ready") : l.s("状态：未就绪", "Status: Setup Required")
        mirrorMenuItem?.title = l.s("防截屏镜像", "Window Capture Mirror")
        vhidMenuItem?.title   = l.s("内核虚拟 HID", "Kernel Virtual HID")
        mirrorMenuItem?.isEnabled = vm.allReady
        vhidMenuItem?.isEnabled   = vm.allReady
        mirrorMenuItem?.state     = (vm.allReady && vm.mirrorEnabled) ? .on : .off
        vhidMenuItem?.state       = (vm.allReady && vm.vhidInputEnabled) ? .on : .off

        openMenuItem?.title        = l.s("打开 Skypro 面板", "Open Skypro Panel")
        logMenuItem?.title         = l.s("复制运行日志", "Copy Logs")
        checkUpdateMenuItem?.title = l.s("检查更新…", "Check for Updates…")
        langMenuItem?.title        = l.s("语言 / Language", "Language / 语言")
        langAutoItem?.title        = l.systemAutoLabel
        langAutoItem?.state        = (l.setting == .auto) ? .on : .off
        langZhItem?.state          = (l.setting == .zh) ? .on : .off
        langEnItem?.state          = (l.setting == .en) ? .on : .off
        uninstallMenuItem?.title   = l.s("一键卸载内核驱动…", "Uninstall Kernel Driver…")
        quitMenuItem?.title        = l.s("退出 Skypro", "Quit Skypro")

        if let w = mainWindow, lastWindowReadyState != vm.allReady {
            lastWindowReadyState = vm.allReady
            let targetH = vm.allReady ? SkyProWindowMetrics.unlockedHeight : SkyProWindowMetrics.setupHeight
            let topY = w.frame.maxY
            let nextFrame = NSRect(x: w.frame.origin.x, y: topY - targetH, width: SkyProWindowMetrics.width, height: targetH)
            w.setFrame(nextFrame, display: true, animate: true)
        }
    }

    // MARK: - Main Window Hosting SwiftUI

    private func showMainWindow() {
        if mainWindow == nil {
            let initH = viewModel.allReady ? SkyProWindowMetrics.unlockedHeight : SkyProWindowMetrics.setupHeight
            lastWindowReadyState = viewModel.allReady

            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: SkyProWindowMetrics.width, height: initH),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            w.title = "Skypro"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.appearance = NSAppearance(named: .aqua)
            w.backgroundColor = NSColor(calibratedRed: 0.965, green: 0.976, blue: 0.992, alpha: 1.0)

            let host = NSHostingView(rootView: SkyProRootView(vm: viewModel))
            host.frame = NSRect(x: 0, y: 0, width: SkyProWindowMetrics.width, height: initH)
            host.autoresizingMask = [.width, .height]
            if #available(macOS 13.3, *) {
                host.safeAreaRegions = []
            }
            w.contentView = host
            hostingView = host

            let vf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1496, height: 940)
            w.setFrameOrigin(NSPoint(x: vf.maxX - SkyProWindowMetrics.width - 18, y: vf.maxY - initH - 18))
            mainWindow = w
        }

        viewModel.setWindowVisible(true)
        viewModel.refreshNow(forceNotify: true)
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Menu Actions

    @objc private func onStatusItemClicked() {
        guard let ev = NSApp.currentEvent else { return }
        if ev.type == .rightMouseUp || ev.type == .rightMouseDown {
            viewModel.refreshNow(forceNotify: true)
            if let menu = statusMenu {
                menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            }
        } else {
            if let w = mainWindow, w.isVisible, NSApp.isActive {
                w.orderOut(nil)
                viewModel.setWindowVisible(false)
            } else {
                showMainWindow()
            }
        }
    }

    @objc private func onOpenUpdateMenu() {
        viewModel.openUpdateDownloadPage()
    }

    @objc private func onShowMainWindowMenu() {
        showMainWindow()
    }

    @objc private func onToggleMirrorMenu() {
        guard viewModel.allReady else { showMainWindow(); return }
        viewModel.setMirrorEnabled(!viewModel.mirrorEnabled)
    }

    @objc private func onToggleVHIDMenu() {
        guard viewModel.allReady else { showMainWindow(); return }
        viewModel.setVHIDInputEnabled(!viewModel.vhidInputEnabled)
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
