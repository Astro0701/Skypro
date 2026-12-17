import AppKit
import Darwin
import Foundation

// Lightweight fresh-process TCC preflight helper (avoids macOS Screen Recording per-process false cache)
let args = CommandLine.arguments
if args.count >= 2 && args[1] == "--check-tcc" {
    let sr = CGPreflightScreenCaptureAccess() ? 1 : 0
    let ax = AXIsProcessTrusted() ? 1 : 0
    print("sr=\(sr) ax=\(ax)")
    exit(0)
}

// Handle standalone E2E runner mode (--e2e-test <targetPid> [outPath]) directly via C engine
if args.count >= 3 && args[1] == "--e2e-test" {
    let targetPid = pid_t(Int32(args[2]) ?? 0)
    let outPath: String? = (args.count >= 4) ? args[3] : nil
    let rc: Int32
    if let p = outPath {
        rc = p.withCString { sdRunE2ETestSuite(targetPid, $0) }
    } else {
        rc = sdRunE2ETestSuite(targetPid, nil)
    }
    exit(rc)
}

// Graceful SIGTERM / SIGINT handling on main queue so virtual HID state & randomized socket tear down cleanly
signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)
let sigTermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
sigTermSource.setEventHandler { NSApp.terminate(nil) }
sigTermSource.resume()

let sigIntSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
sigIntSource.setEventHandler { NSApp.terminate(nil) }
sigIntSource.resume()

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = SkyProAppDelegate()
    app.delegate = delegate
    app.run()
}
