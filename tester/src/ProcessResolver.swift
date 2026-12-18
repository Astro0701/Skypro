import Cocoa
import Darwin

@_silgen_name("proc_name")
private func c_proc_name(_ pid: Int32, _ buffer: UnsafeMutableRawPointer, _ buffersize: UInt32) -> Int32

@_silgen_name("proc_pidpath")
private func c_proc_pidpath(_ pid: Int32, _ buffer: UnsafeMutableRawPointer, _ buffersize: UInt32) -> Int32

enum ProcessResolver {
    static func name(for pid: Int64) -> String {
        if pid == 0 {
            return "硬件HID"
        }
        if pid < 0 {
            return "异常PID(\(pid))"
        }
        if pid == Int64(getpid()) {
            return "SkyproTester(自身模拟)"
        }
        guard let p = pid_t(exactly: pid) else {
            return "异常PID(\(pid))"
        }
        if let app = NSRunningApplication(processIdentifier: p),
           let localized = app.localizedName, !localized.isEmpty {
            return localized
        }
        var nameBuf = [CChar](repeating: 0, count: 256)
        if c_proc_name(p, &nameBuf, UInt32(nameBuf.count)) > 0 {
            let s = String(cString: nameBuf)
            if !s.isEmpty { return s }
        }
        var pathBuf = [CChar](repeating: 0, count: 4096)
        if c_proc_pidpath(p, &pathBuf, UInt32(pathBuf.count)) > 0 {
            let full = String(cString: pathBuf)
            let base = (full as NSString).lastPathComponent
            if !base.isEmpty { return base }
        }
        return "未知进程"
    }

    static func stateIDDescription(_ f45: Int64) -> String {
        switch f45 {
        case 1: return "1(HID)"
        case 0: return "0(Combined)"
        case -1: return "-1(Private)"
        default: return "\(f45)"
        }
    }
}
