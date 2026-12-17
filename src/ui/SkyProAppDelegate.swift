import AppKit
import CoreGraphics
import SwiftUI

@MainActor
final class SkyProAppDelegate: NSObject, NSApplicationDelegate {
    private let viewModel = SkyProViewModel()

    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var statusInfoItem: NSMenuItem?
    private var mirrorMenuItem: NSMenuItem?
    private var vhidMenuItem: NSMenuItem?

    private var mainWindow: NSWindow?
    private var hostingView: NSHostingView<SkyProRootView>?
    private var lastWindowReadyState: Bool?
    private var previewWindow: NSWindow?
    private var previewImageView: NSImageView?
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

        // Actively check/prompt missing OS permissions on startup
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
        viewModel.onScreenshotReady = { [weak self] img, mirrorOn in
            self?.showScreenshotPreview(img, mirrorOn: mirrorOn)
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
        item.button?.toolTip = "SkyPro（左键打开面板 · 右键菜单）"
        item.button?.target = self
        item.button?.action = #selector(onStatusItemClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item

        let menu = NSMenu()
        menu.autoenablesItems = false

        let stItem = NSMenuItem(title: "状态：未就绪", action: nil, keyEquivalent: "")
        stItem.isEnabled = false
        menu.addItem(stItem)
        statusInfoItem = stItem

        menu.addItem(.separator())

        let mItem = NSMenuItem(title: "防截屏镜像", action: #selector(onToggleMirrorMenu), keyEquivalent: "")
        mItem.target = self
        menu.addItem(mItem)
        mirrorMenuItem = mItem

        let vItem = NSMenuItem(title: "内核虚拟 HID", action: #selector(onToggleVHIDMenu), keyEquivalent: "")
        vItem.target = self
        menu.addItem(vItem)
        vhidMenuItem = vItem

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "打开 SkyPro 面板", action: #selector(onShowMainWindowMenu), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let instItem = NSMenuItem(title: "安装 / 授权内核驱动…", action: #selector(onInstallDriverMenu), keyEquivalent: "")
        instItem.target = self
        menu.addItem(instItem)

        let uninstItem = NSMenuItem(title: "一键卸载内核驱动…", action: #selector(onUninstallDriverMenu), keyEquivalent: "")
        uninstItem.target = self
        menu.addItem(uninstItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 SkyPro", action: #selector(onQuitMenu), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusMenu = menu
    }

    private func syncMenuAndWindow(_ vm: SkyProViewModel) {
        statusInfoItem?.title = vm.allReady ? "状态：已就绪" : "状态：未就绪"
        mirrorMenuItem?.isEnabled = vm.allReady
        vhidMenuItem?.isEnabled   = vm.allReady
        mirrorMenuItem?.state     = (vm.allReady && vm.mirrorEnabled) ? .on : .off
        vhidMenuItem?.state       = (vm.allReady && vm.vhidInputEnabled) ? .on : .off

        if let w = mainWindow, lastWindowReadyState != vm.allReady {
            lastWindowReadyState = vm.allReady
            let targetH: CGFloat = vm.allReady ? 302 : 344
            let topY = w.frame.maxY
            let nextFrame = NSRect(x: w.frame.origin.x, y: topY - targetH, width: 368, height: targetH)
            w.setFrame(nextFrame, display: true, animate: true)
        }
    }

    // MARK: - Main Window Hosting SwiftUI

    private func showMainWindow() {
        if mainWindow == nil {
            let initH: CGFloat = viewModel.allReady ? 302 : 344
            lastWindowReadyState = viewModel.allReady

            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 368, height: initH),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            w.title = "SkyPro"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.appearance = NSAppearance(named: .aqua)
            w.backgroundColor = NSColor(calibratedRed: 0.965, green: 0.976, blue: 0.992, alpha: 1.0)

            let host = NSHostingView(rootView: SkyProRootView(vm: viewModel))
            host.frame = NSRect(x: 0, y: 0, width: 368, height: initH)
            host.autoresizingMask = [.width, .height]
            if #available(macOS 13.3, *) {
                host.safeAreaRegions = []
            }
            w.contentView = host
            hostingView = host

            let vf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1496, height: 940)
            w.setFrameOrigin(NSPoint(x: vf.maxX - 368 - 18, y: vf.maxY - initH - 18))
            mainWindow = w
        }

        viewModel.refreshNow()
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
    }

    private func showScreenshotPreview(_ img: NSImage, mirrorOn: Bool) {
        if previewWindow == nil {
            let pw = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            pw.isReleasedWhenClosed = false
            let iv = NSImageView(frame: pw.contentView?.bounds ?? .zero)
            iv.autoresizingMask = [.width, .height]
            iv.imageScaling = .scaleProportionallyUpOrDown
            pw.contentView?.addSubview(iv)
            previewWindow = pw
            previewImageView = iv
        }
        previewImageView?.image = img
        previewWindow?.title = mirrorOn ? "截屏预览（防截屏镜像：开）" : "截屏预览（防截屏镜像：关）"
        previewWindow?.center()
        NSApp.activate(ignoringOtherApps: true)
        previewWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Menu Actions

    @objc private func onStatusItemClicked() {
        guard let ev = NSApp.currentEvent else { return }
        if ev.type == .rightMouseUp || ev.type == .rightMouseDown {
            viewModel.refreshNow()
            if let menu = statusMenu {
                menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            }
        } else {
            if let w = mainWindow, w.isVisible, NSApp.isActive {
                w.orderOut(nil)
            } else {
                showMainWindow()
            }
        }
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

    @objc private func onInstallDriverMenu() {
        showMainWindow()
        viewModel.installOrAuthorizeVHID()
    }

    @objc private func onUninstallDriverMenu() {
        viewModel.requestUninstallVHID()
    }

    @objc private func onQuitMenu() {
        NSApp.terminate(nil)
    }
}
