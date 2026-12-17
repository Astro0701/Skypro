import AppKit
import Combine
import Foundation

@MainActor
final class SkyProViewModel: ObservableObject {
    @Published var screenRecordingReady = false
    @Published var accessibilityReady = false
    @Published var vhidReady = false
    @Published var allReady = false

    @Published var vhidBridgeOnline = false
    @Published var vhidKarabinerConnected = false
    @Published var vhidVersionMismatch = false
    @Published var vhidKbdReady = false
    @Published var vhidPointingReady = false

    @Published var mirrorEnabled = true
    @Published var vhidInputEnabled = true
    @Published var tapReady = false
    @Published var mirrorWindows: Int32 = 0
    @Published var protectedWindows: Int32 = 0
    @Published var capturedFrames: UInt64 = 0
    @Published var vhidRelayCount: UInt64 = 0

    @Published var isDriverBusy = false
    @Published var toastMessage: String?

    var onSnapshotUpdated: ((SkyProViewModel) -> Void)?
    var onScreenshotReady: ((NSImage, Bool) -> Void)?

    private var pollTimer: Timer?
    private var toastClearTask: Task<Void, Never>?
    private var pollTickCount = 0
    private var screenRecAuthPending = false
    private var tccProbeInFlight = false
    private var autoRestartTriggered = false
    private let actionQueue = DispatchQueue(label: "com.skypro.ui.actions")

    func start() {
        refreshNow()
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshNow()
            }
        }
    }

    func stop() {
        pollTimer?.invalidate()
        pollTimer = nil
        toastClearTask?.cancel()
        PermissionDockController.shared.dismiss()
    }

    func refreshNow() {
        var snap = SkyProStatusSnapshot()
        sdCorePollSnapshot(&snap)

        screenRecordingReady   = (snap.screenRecordingGranted != 0)
        accessibilityReady     = (snap.accessibilityGranted != 0)
        vhidBridgeOnline       = (snap.vhidBridgeOnline != 0)
        vhidKarabinerConnected = (snap.vhidKarabinerConnected != 0)
        vhidVersionMismatch    = (snap.vhidVersionMismatch != 0)
        vhidKbdReady           = (snap.vhidKbdReady != 0)
        vhidPointingReady      = (snap.vhidPointingReady != 0)
        vhidReady              = (snap.vhidReady != 0)
        allReady               = (snap.allPrerequisitesReady != 0)

        mirrorEnabled          = (snap.mirrorEnabled != 0)
        vhidInputEnabled       = (snap.vhidInputEnabled != 0)
        tapReady               = (snap.tapReady != 0)
        mirrorWindows          = snap.mirrorWindows
        protectedWindows       = snap.protectedWindows
        capturedFrames         = snap.capturedFrames
        vhidRelayCount         = snap.vhidRelayCount

        onSnapshotUpdated?(self)

        // macOS caches CGPreflightScreenCaptureAccess()==false for the lifetime of a running process.
        // After the user clicks Authorize Screen Recording, check every ~2.4s via `--check-tcc`
        // and auto-relaunch the moment macOS grants it.
        pollTickCount += 1
        if !screenRecordingReady && screenRecAuthPending && !autoRestartTriggered && !tccProbeInFlight && (pollTickCount % 4 == 0) {
            probeFreshScreenRecordingGrant()
        }
    }

    func manualRefresh() {
        refreshNow()
        if !screenRecordingReady && !autoRestartTriggered && !tccProbeInFlight {
            probeFreshScreenRecordingGrant()
        }
    }

    private func probeFreshScreenRecordingGrant() {
        guard let execPath = Bundle.main.executablePath else { return }
        tccProbeInFlight = true
        actionQueue.async { [weak self] in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: execPath)
            p.arguments = ["--check-tcc"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            var freshSR = false
            do {
                try p.run()
                p.waitUntilExit()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                if let out = String(data: data, encoding: .utf8), out.contains("sr=1") {
                    freshSR = true
                }
            } catch {}

            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.tccProbeInFlight = false
                if freshSR && !self.screenRecordingReady && !self.autoRestartTriggered {
                    self.autoRestartTriggered = true
                    self.showToast("检测到屏幕录制已授权，正在自动重启生效…", duration: 2.0)
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    self.restartApp()
                }
            }
        }
    }

    func showToast(_ message: String, duration: TimeInterval = 4.0) {
        toastMessage = message
        sdCoreLogMessage("ui: \(message)")
        toastClearTask?.cancel()
        toastClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    // MARK: - Feature Toggles

    func setMirrorEnabled(_ enabled: Bool) {
        guard allReady else { return }
        sdCoreSetMirrorEnabled(enabled)
        refreshNow()
    }

    func setVHIDInputEnabled(_ enabled: Bool) {
        guard allReady else { return }
        sdCoreSetVHIDInputEnabled(enabled)
        refreshNow()
    }

    // MARK: - Permissions (with System Settings Docked Drag Helper)

    private func clearStaleTCCEntryIfNeeded(service: String) {
        guard let bid = Bundle.main.bundleIdentifier, !bid.isEmpty else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", service, bid]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        sdCoreLogMessage("tccutil reset \(service) \(bid) rc=\(p.terminationStatus)")
    }

    func authorizeScreenRecording() {
        screenRecAuthPending = true
        if !screenRecordingReady {
            // Clear any stale ad-hoc CDHash entry from older builds so dragging SkyPro.app in registers the current binary cleanly
            clearStaleTCCEntryIfNeeded(service: "ScreenCapture")
        }
        sdCoreRequestScreenRecordingPermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        PermissionDockController.shared.show(for: .screenRecording) { [weak self] in
            self?.refreshNow()
            self?.showToast("屏幕录制权限已就绪")
        }
        showToast("已清理旧签名缓存，请把 SkyPro 拖入上方列表并开启")
    }

    func authorizeAccessibility() {
        if !accessibilityReady {
            // Clear any stale ad-hoc CDHash entry from older builds so dragging SkyPro.app in registers the current binary cleanly
            clearStaleTCCEntryIfNeeded(service: "Accessibility")
        }
        sdCoreRequestAccessibilityPermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        PermissionDockController.shared.show(for: .accessibility) { [weak self] in
            self?.refreshNow()
            self?.showToast("辅助功能权限已就绪")
        }
        showToast("已清理旧签名缓存，请把 SkyPro 拖入上方列表并开启")
    }

    func openDriverExtensionSettings() {
        if let u1 = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"),
           NSWorkspace.shared.open(u1) {
            return
        }
        if let u2 = URL(string: "x-apple.systempreferences:com.apple.preference.security?General") {
            NSWorkspace.shared.open(u2)
        }
    }

    // MARK: - Kernel Virtual HID Install / Activate / Complete Uninstall

    var driverActionTitle: String {
        if vhidBridgeOnline && vhidKarabinerConnected && !vhidVersionMismatch {
            return "去授权"
        }
        if vhidBridgeOnline && vhidKarabinerConnected && vhidVersionMismatch {
            return "重装"
        }
        return "一键安装"
    }

    var driverSubStatus: String {
        if vhidReady { return "DriverKit 内核虚拟键鼠已就绪" }
        if vhidBridgeOnline && vhidKarabinerConnected && !vhidVersionMismatch {
            return "已安装 · 请在系统设置允许驱动程序扩展"
        }
        if vhidBridgeOnline && vhidKarabinerConnected && vhidVersionMismatch {
            return "版本不匹配 · 需重新安装 v9.0.0"
        }
        return "离线内置驱动 · 免关 SIP 一键安装"
    }

    func installOrAuthorizeVHID() {
        guard !isDriverBusy else { return }
        isDriverBusy = true

        let mgrPath = "/Applications/.Karabiner-VirtualHIDDevice-Manager.app/Contents/MacOS/Karabiner-VirtualHIDDevice-Manager"
        let mgrExists = FileManager.default.isExecutableFile(atPath: mgrPath)
        let shouldOnlyActivate = mgrExists && vhidBridgeOnline && vhidKarabinerConnected && !vhidVersionMismatch

        if shouldOnlyActivate {
            showToast("正在请求激活 DriverKit 驱动扩展…", duration: 6.0)
            actionQueue.async { [weak self] in
                _ = Self.runKarabinerManager("activate")
                usleep(700_000)
                sdCoreProbeVHIDNow()
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    self.isDriverBusy = false
                    self.refreshNow()
                    if self.vhidReady {
                        self.showToast("内核虚拟 HID 驱动已就绪")
                    } else {
                        self.openDriverExtensionSettings()
                        self.showToast("请在系统设置 → 登录项与扩展 → 驱动程序扩展中允许")
                    }
                }
            }
            return
        }

        guard let scriptPath = Self.findBundledResource("install_vhid.sh") else {
            isDriverBusy = false
            showToast("未找到内置安装脚本 install_vhid.sh")
            return
        }

        showToast("请在系统弹窗中授权安装内核驱动…", duration: 15.0)
        actionQueue.async { [weak self] in
            let (rc, errStr) = Self.runPrivilegedScript(
                scriptPath: scriptPath,
                args: "--skip-activate",
                prompt: "SkyPro 需要管理员权限安装 Karabiner 内核虚拟 HID 驱动与后台服务"
            )
            if rc != 0 {
                sdCoreLogMessage("one-click vhid install failed rc=\(rc) err=\(errStr)")
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    self.isDriverBusy = false
                    let canceled = errStr.contains("-128") || errStr.contains("User canceled")
                    self.showToast(canceled ? "已取消驱动安装" : "驱动安装失败，详见运行日志")
                }
                return
            }

            _ = Self.runKarabinerManager("activate")
            usleep(900_000)
            sdCoreProbeVHIDNow()

            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.isDriverBusy = false
                self.refreshNow()
                if self.vhidReady {
                    self.showToast("内核虚拟 HID 驱动安装并激活成功")
                } else {
                    self.openDriverExtensionSettings()
                    self.showToast("安装完成，请在系统设置允许驱动程序扩展")
                }
            }
        }
    }

    func requestUninstallVHID() {
        guard !isDriverBusy else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "确认一键卸载内核虚拟 HID 驱动？"
        alert.informativeText = """
        将完整停用并清理以下全部组件：
        • Karabiner-DriverKit-VirtualHIDDevice 系统扩展
        • 全部随机 UUID 与历史 LaunchDaemon 后台服务
        • 安装期 UUID 支持目录、桥接程序、随机 Socket 与守护日志

        卸载后 SkyPro 将锁定功能，直到重新安装内核驱动。
        """
        alert.addButton(withTitle: "确认卸载")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        guard let scriptPath = Self.findBundledResource("uninstall_vhid.sh") else {
            showToast("未找到内置卸载脚本 uninstall_vhid.sh")
            return
        }

        isDriverBusy = true
        sdCoreForceLockAndClearMirrors()
        refreshNow()
        showToast("正在停用并彻底卸载内核驱动…", duration: 15.0)

        actionQueue.async { [weak self] in
            // Cleanly deactivate DriverKit extension in user GUI session before deleting files
            _ = Self.runKarabinerManager("deactivate")
            usleep(600_000)

            let (rc, errStr) = Self.runPrivilegedScript(
                scriptPath: scriptPath,
                args: "--skip-deactivate",
                prompt: "SkyPro 需要管理员权限完整卸载内核虚拟 HID 驱动与后台服务"
            )
            sdCoreProbeVHIDNow()

            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.isDriverBusy = false
                self.refreshNow()
                if rc == 0 {
                    self.showToast("内核驱动与所有 UUID 残留已完整卸载")
                } else {
                    sdCoreLogMessage("one-click vhid uninstall failed rc=\(rc) err=\(errStr)")
                    let canceled = errStr.contains("-128") || errStr.contains("User canceled")
                    self.showToast(canceled ? "已取消卸载" : "卸载失败，详见运行日志")
                }
            }
        }
    }

    // MARK: - Utilities

    func takeScreenshotPreview() {
        let curMirror = mirrorEnabled
        showToast("正在截屏…", duration: 3.0)
        actionQueue.async { [weak self] in
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("shot-\(UUID().uuidString.lowercased()).png")
            let rc = sdCoreTakeScreenshotToPath(tempURL.path)
            let img = (rc == 0) ? NSImage(contentsOf: tempURL) : nil
            try? FileManager.default.removeItem(at: tempURL)

            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if let img = img, img.size.width > 1 {
                    self.onScreenshotReady?(img, curMirror)
                    self.showToast("截屏预览已打开")
                } else {
                    self.showToast("截屏失败，请检查屏幕录制权限")
                }
            }
        }
    }

    func copyControlSocketPath() {
        guard let cstr = sdCoreControlSocketPath(), cstr[0] != 0 else { return }
        let path = String(cString: cstr)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        showToast("已复制本次随机 Socket 路径")
    }

    func openPrivateLog() {
        guard let cstr = sdCoreLogFilePath(), cstr[0] != 0 else { return }
        let url = URL(fileURLWithPath: String(cString: cstr))
        NSWorkspace.shared.open(url)
    }

    func openGuide() {
        if let guide = Self.findBundledResource("KERNEL_VHID.md") {
            NSWorkspace.shared.open(URL(fileURLWithPath: guide))
        } else {
            showToast("未找到说明文档")
        }
    }

    func restartApp() {
        let bundlePath = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-n", bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }

    func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - Non-Main Helpers

    nonisolated static func findBundledResource(_ filename: String) -> String? {
        if let resDir = Bundle.main.resourcePath {
            let p = (resDir as NSString).appendingPathComponent(filename)
            if FileManager.default.fileExists(atPath: p) { return p }
        }
        let parent = (Bundle.main.bundlePath as NSString).deletingLastPathComponent
        let cwd = FileManager.default.currentDirectoryPath
        let candidates = [
            (parent as NSString).appendingPathComponent(filename),
            (parent as NSString).appendingPathComponent("scripts/\(filename)"),
            (parent as NSString).appendingPathComponent("docs/\(filename)"),
            (cwd as NSString).appendingPathComponent(filename),
            (cwd as NSString).appendingPathComponent("scripts/\(filename)"),
            (cwd as NSString).appendingPathComponent("docs/\(filename)")
        ]
        for c in candidates {
            let std = (c as NSString).standardizingPath
            if FileManager.default.fileExists(atPath: std) { return std }
        }
        return nil
    }

    nonisolated static func runKarabinerManager(_ arg: String) -> Int32 {
        let mgr = "/Applications/.Karabiner-VirtualHIDDevice-Manager.app/Contents/MacOS/Karabiner-VirtualHIDDevice-Manager"
        guard FileManager.default.isExecutableFile(atPath: mgr) else { return -1 }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: mgr)
        p.arguments = [arg]
        let sem = DispatchSemaphore(value: 0)
        p.terminationHandler = { proc in
            sdCoreLogMessage("karabiner manager (\(arg)) exited rc=\(proc.terminationStatus)")
            sem.signal()
        }
        do {
            try p.run()
            let waited = sem.wait(timeout: .now() + 3.0)
            return (waited == .success && !p.isRunning) ? p.terminationStatus : 0
        } catch {
            sdCoreLogMessage("karabiner manager (\(arg)) failed: \(error.localizedDescription)")
            return -1
        }
    }

    nonisolated static func runPrivilegedScript(scriptPath: String, args: String, prompt: String) -> (Int32, String) {
        let escaped = scriptPath.replacingOccurrences(of: "'", with: "'\\''")
        let shCmd = args.isEmpty ? "'\(escaped)'" : "'\(escaped)' \(args)"
        let asEscaped = shCmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let appleScript = "do shell script \"\(asEscaped)\" with administrator privileges with prompt \"\(prompt)\""

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", appleScript]
        let errPipe = Pipe()
        p.standardError = errPipe
        do {
            try p.run()
            p.waitUntilExit()
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errStr = String(data: data, encoding: .utf8) ?? ""
            return (p.terminationStatus, errStr)
        } catch {
            return (-1, error.localizedDescription)
        }
    }
}
