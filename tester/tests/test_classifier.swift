import Darwin
import Foundation

private var failures = 0

private func expect(_ cond: Bool, _ msg: String, file: String = #file, line: Int = #line) {
    if !cond {
        fputs("FAIL [\(file):\(line)] \(msg)\n", stderr)
        failures += 1
    }
}

private func runClassifierTests() {
    let fakeResolver: (Int64) -> String = { pid in
        pid < 0 ? "异常PID(\(pid))" : "FakeProc"
    }

    let hw = EventClassifier.classify(f41: 0, f87: 0x10003c65e, f42: 0, isPrimaryEventType: true, processNameResolver: fakeResolver)
    expect(hw.verdict == .hardwarePass, "Expected hardwarePass, got \(hw.verdict)")
    expect(hw.sourceVerdict == "放行(硬件事件)", "Unexpected sourceVerdict: \(hw.sourceVerdict)")

    let synPos = EventClassifier.classify(f41: 12345, f87: 0x10003c65e, f42: 0, isPrimaryEventType: true, processNameResolver: fakeResolver)
    expect(synPos.verdict == .syntheticPid, "Expected syntheticPid for positive f41")
    expect(synPos.sourceLabel.contains("FakeProc(pid=12345)"), "Unexpected sourceLabel: \(synPos.sourceLabel)")

    let synNeg = EventClassifier.classify(f41: -1, f87: 0x10003c65e, f42: 0, isPrimaryEventType: true, processNameResolver: fakeResolver)
    expect(synNeg.verdict == .syntheticPid, "Expected syntheticPid for negative f41")
    expect(synNeg.sourceLabel.contains("pid=-1"), "Unexpected negative PID sourceLabel: \(synNeg.sourceLabel)")

    let noDevPrimary = EventClassifier.classify(f41: 0, f87: 0, f42: 0, isPrimaryEventType: true, processNameResolver: fakeResolver)
    expect(noDevPrimary.verdict == .suspiciousNoDevice, "Expected suspiciousNoDevice on primary event with f87=0")
    expect(noDevPrimary.sourceVerdict.contains("无硬件设备ID"), "Expected 无硬件设备ID marker")

    let noDevNeutral = EventClassifier.classify(f41: 0, f87: 0, f42: 0, isPrimaryEventType: false, processNameResolver: fakeResolver)
    expect(noDevNeutral.verdict == .neutralInfo, "Expected neutralInfo on non-primary event with f87=0")

    let ud = EventClassifier.classify(f41: 0, f87: 0x10003c65e, f42: 0x00534B5950524F00, isPrimaryEventType: true, processNameResolver: fakeResolver)
    expect(ud.verdict == .suspiciousUserData, "Expected suspiciousUserData when f42 != 0")

    expect(EventClassifier.formatUserData(0) == "0", "formatUserData(0) must be exact '0'")
    expect(EventClassifier.formatUserData(0x00534B5950524F00) == "0x534b5950524f00", "formatUserData(non-zero) should be hex")
    expect(EventClassifier.formatDeviceID(0x10003c65e) == "0x10003c65e", "formatDeviceID should be hex")
    expect(EventClassifier.formatDeviceID(0) == "0x0", "formatDeviceID(0) should be 0x0")

    expect(ProcessResolver.name(for: 0) == "硬件HID", "PID 0 should resolve to 硬件HID")
    expect(ProcessResolver.name(for: -42).contains("-42"), "Negative PID should report 异常PID")
    expect(ProcessResolver.stateIDDescription(1) == "1(HID)", "f45=1 should format as 1(HID)")
    expect(ProcessResolver.stateIDDescription(-1) == "-1(Private)", "f45=-1 should format as -1(Private)")

    print("  [PASS] EventClassifier & ProcessResolver assertions")
}

private func runLogWriterTests() {
    let tempPath = NSTemporaryDirectory() + "skypro_tester_unit_\(UUID().uuidString).log"
    defer { try? FileManager.default.removeItem(atPath: tempPath) }

    let writer = EventLogWriter(path: tempPath)
    writer.reset()

    var st1 = stat()
    expect(stat(tempPath, &st1) == 0, "Log file should exist after reset()")

    writer.appendLine("line-1 [✅硬件/放行] f41=0 f42=0")
    writer.appendLine("line-2 unicode=测试🚀")

    let content1 = (try? String(contentsOfFile: tempPath, encoding: .utf8)) ?? ""
    expect(content1 == "line-1 [✅硬件/放行] f41=0 f42=0\nline-2 unicode=测试🚀\n", "Unexpected appended content: \(content1)")

    writer.reset()
    var st2 = stat()
    expect(stat(tempPath, &st2) == 0, "Log file should still exist after second reset()")
    expect(st1.st_ino == st2.st_ino, "reset() must preserve inode (O_TRUNC)")

    let content2 = (try? String(contentsOfFile: tempPath, encoding: .utf8)) ?? "NONEMPTY"
    expect(content2.isEmpty, "Log file must be empty after reset()")

    print("  [PASS] EventLogWriter POSIX append & in-place truncate assertions")
}

@main
struct ClassifierTestRunner {
    static func main() {
        print("Running SkyproTester unit tests...")
        runClassifierTests()
        runLogWriterTests()
        if failures > 0 {
            fputs("FAILED with \(failures) error(s)\n", stderr)
            exit(1)
        }
        print("ALL_TESTER_UNIT_TESTS_PASSED")
    }
}
