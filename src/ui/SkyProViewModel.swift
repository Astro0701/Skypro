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

    @Published var mirrorEnabled = true
    @Published var vhidInputEnabled = true
    @Published var protectedWindows: Int32 = 0

    @Published var isDriverBusy = false
    @Published var toastMessage: String?

    var onSnapshotUpdated: ((SkyProViewModel) -> Void)?

    private var pollTimer: Timer?
    private var currentPollInterval: TimeInterval = 0
    private var isWindowVisible = true
    private var toastClearTask: Task<Void, Never>?
    private var pollTickCount = 0
    private var screenRecAuthPending = false
    private var tccProbeInFlight = false
    private var autoRestartTriggered = false
    private var hasNotifiedObserverOnce = false
    private let actionQueue = DispatchQueue(label: "com.skypro.ui.actions", qos: .userInitiated)

    func start() {
        refreshNow(forceNotify: true)
        reschedulePollTimerIfNeeded()
    }

    func stop() {
        pollTimer?.invalidate()
        pollTimer = nil
        currentPollInterval = 0
        toastClearTask?.cancel()
        PermissionDockController.shared.dismiss()
    }

    func setWindowVisible(_ visible: Bool) {
        guard isWindowVisible != visible else { return }
        isWindowVisible = visible
        if visible {
            refreshNow(forceNotify: true)
        }
        reschedulePollTimerIfNeeded()
    }

    private func desiredPollInterval() -> TimeInterval {
        if !isWindowVisible {
            return 5.0 // Ultra-low-power background watchdog (0 SwiftUI updates when steady)
        }
        return allReady ? 1.5 : 0.6
    }

    private func reschedulePollTimerIfNeeded() {
        let target = desiredPollInterval()
        if pollTimer != nil && abs(currentPollInterval - target) < 0.05 {
            return
        }
        pollTimer?.invalidate()
        currentPollInterval = target
        let t = Timer.scheduledTimer(withTimeInterval: target, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshNow()
            }
        }
        // Allow macOS timer coalescing to save battery/CPU wakeups
        t.tolerance = target * 0.25
        pollTimer = t
    }

    func refreshNow(forceNotify: Bool = false) {
        var snap = SkyProStatusSnapshot()
        sdCorePollSnapshot(&snap)

        let nextSR     = (snap.screenRecordingGranted != 0)
        let nextAX     = (snap.accessibilityGranted != 0)
        let nextOnline = (snap.vhidBridgeOnline != 0)
        let nextConn   = (snap.vhidKarabinerConnected != 0)
        let nextMis    = (snap.vhidVersionMismatch != 0)
        let nextVHID   = (snap.vhidReady != 0)
        let nextAll    = (snap.allPrerequisitesReady != 0)
        let nextMirror = (snap.mirrorEnabled != 0)
        let nextInput  = (snap.vhidInputEnabled != 0)
        let nextProt   = snap.protectedWindows

        var chromeChanged = false

        // Diff-before-publish: NEVER trigger SwiftUI objectWillChange unless value actually changed!
        if screenRecordingReady   != nextSR     { screenRecordingReady   = nextSR }
        if accessibilityReady     != nextAX     { accessibilityReady     = nextAX }
        if vhidBridgeOnline       != nextOnline { vhidBridgeOnline       = nextOnline }
        if vhidKarabinerConnected != nextConn   { vhidKarabinerConnected = nextConn }
        if vhidVersionMismatch    != nextMis    { vhidVersionMismatch    = nextMis }
        if vhidReady              != nextVHID   { vhidReady              = nextVHID }
        if allReady               != nextAll    { allReady               = nextAll;    chromeChanged = true }
        if mirrorEnabled          != nextMirror { mirrorEnabled          = nextMirror; chromeChanged = true }
        if vhidInputEnabled       != nextInput  { vhidInputEnabled       = nextInput;  chromeChanged = true }
        if protectedWindows       != nextProt   { protectedWindows       = nextProt }

        if chromeChanged {
            reschedulePollTimerIfNeeded()
        }
        if forceNotify || chromeChanged || !hasNotifiedObserverOnce {
            hasNotifiedObserverOnce = true
            onSnapshotUpdated?(self)
        }

        // macOS caches CGPreflightScreenCaptureAccess()==false for the lifetime of a running process.
        // Only while the user is actively authorizing Screen Recording, probe `--check-tcc` every ~2.4s
        // and auto-relaunch the moment macOS records the grant.
        pollTickCount += 1
        if !screenRecordingReady && screenRecAuthPending && !autoRestartTriggered && !tccProbeInFlight && (pollTickCount % 4 == 0) {
            probeFreshScreenRecordingGrant()
        }
    }

    func manualRefresh() {
        refreshNow(forceNotify: true)
        if !screenRecordingReady && !autoRestartTriggered && !tccProbeInFlight {
            probeFreshScreenRecordingGrant()
        }
    }

    private nonisolated static func checkFreshScreenRecordingSync() -> Bool {
        guard let execPath = Bundle.main.executablePath else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: execPath)
        p.arguments = ["--check-tcc"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            if let out = String(data: data, encoding: .utf8), out.contains("sr=1") {
                return true
            }
        } catch {}
        return false
    }

    private func probeFreshScreenRecordingGrant() {
        tccProbeInFlight = true
        actionQueue.async { [weak self] in
            let freshSR = Self.checkFreshScreenRecordingSync()
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.tccProbeInFlight = false
                if freshSR && !self.screenRecordingReady && !self.autoRestartTriggered {
                    self.autoRestartTriggered = true
                    self.showToast("检测到屏幕录制已授权，正在自动重启生效…", duration: 2.0)
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    self.restartApp()
                }
            }
        }
    }

    func showToast(_ message: String, duration: TimeInterval = 3.5) {
        if toastMessage != message {
            toastMessage = message
        }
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
        refreshNow(forceNotify: true)
    }

    func setVHIDInputEnabled(_ enabled: Bool) {
        guard allReady else { return }
        sdCoreSetVHIDInputEnabled(enabled)
        refreshNow(forceNotify: true)
    }

    // MARK: - Permissions (with System Settings Docked Drag Helper)

    private func clearStaleTCCEntry(service: String) {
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
            // Check fresh TCC first so clicking again after granting restarts immediately instead of wiping!
            if Self.checkFreshScreenRecordingSync() {
                autoRestartTriggered = true
                showToast("屏幕录制已授权，正在重启生效…", duration: 2.0)
                restartApp()
                return
            }
            clearStaleTCCEntry(service: "ScreenCapture")
        }
        sdCoreRequestScreenRecordingPermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        PermissionDockController.shared.show(for: .screenRecording) { [weak self] in
            self?.refreshNow(forceNotify: true)
            self?.showToast("屏幕录制权限已就绪")
        }
        showToast("请把 SkyPro 拖入上方列表并开启")
    }

    func authorizeAccessibility() {
        if !accessibilityReady {
            clearStaleTCCEntry(service: "Accessibility")
        }
        sdCoreRequestAccessibilityPermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        PermissionDockController.shared.show(for: .accessibility) { [weak self] in
            self?.refreshNow(forceNotify: true)
            self?.showToast("辅助功能权限已就绪")
        }
        showToast("请把 SkyPro 拖入上方列表并开启")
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
                    self.refreshNow(forceNotify: true)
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
                    self.showToast(canceled ? "已取消驱动安装" : "驱动安装失败，可复制日志排查")
                }
                return
            }

            _ = Self.runKarabinerManager("activate")
            usleep(900_000)
            sdCoreProbeVHIDNow()

            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.isDriverBusy = false
                self.refreshNow(forceNotify: true)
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
        • 安装期 UUID 支持目录、桥接程序、Socket 与守护日志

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
        refreshNow(forceNotify: true)
        showToast("正在停用并彻底卸载内核驱动…", duration: 15.0)

        actionQueue.async { [weak self] in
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
                self.refreshNow(forceNotify: true)
                if rc == 0 {
                    self.showToast("内核驱动与全部残留已完整卸载")
                } else {
                    sdCoreLogMessage("one-click vhid uninstall failed rc=\(rc) err=\(errStr)")
                    let canceled = errStr.contains("-128") || errStr.contains("User canceled")
                    self.showToast(canceled ? "已取消卸载" : "卸载失败，可复制日志排查")
                }
            }
        }
    }

    // MARK: - Logs & App Lifecycle

    func copyRecentLogs() {
        guard let cstr = sdCoreLogFilePath(), cstr[0] != 0 else {
            showToast("暂无运行日志")
            return
        }
        let logPath = String(cString: cstr)
        actionQueue.async { [weak self] in
            let url = URL(fileURLWithPath: logPath)
            var text = ""
            if let handle = try? FileHandle(forReadingFrom: url) {
                defer { try? handle.close() }
                let size = (try? handle.seekToEnd()) ?? 0
                let maxBytes: UInt64 = 64 * 1024
                let offset = size > maxBytes ? (size - maxBytes) : 0
                try? handle.seek(toOffset: offset)
                if let data = try? handle.readToEnd(),
                   let str = String(data: data, encoding: .utf8) {
                    if offset > 0, let nl = str.firstIndex(of: "\n") {
                        text = String(str[str.index(after: nl)...])
                    } else {
                        text = str
                    }
                }
            }

            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.showToast("当前日志为空")
                } else {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    self.showToast("已复制运行日志到剪贴板")
                }
            }
        }
    }

    func openPrivateLog() {
        guard let cstr = sdCoreLogFilePath(), cstr[0] != 0 else { return }
        let url = URL(fileURLWithPath: String(cString: cstr))
        NSWorkspace.shared.open(url)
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
            (cwd as NSString).appendingPathComponent(filename),
            (cwd as NSString).appendingPathComponent("scripts/\(filename)")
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
