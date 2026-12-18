import Cocoa
import CoreGraphics

// MARK: - Typed CGEventField Constants

enum EventFieldID {
    static let mouseSubtype        = CGEventField.mouseEventSubtype          // 7
    static let sourceUnixProcessID = CGEventField.eventSourceUnixProcessID   // 41
    static let sourceUserData      = CGEventField.eventSourceUserData        // 42
    static let sourceStateID       = CGEventField.eventSourceStateID         // 45
    static let hidDeviceID: CGEventField? = CGEventField(rawValue: 87)       // IOHID sender/device ID

    static func integerValue(_ cg: CGEvent, field: CGEventField?) -> Int64 {
        guard let f = field else { return 0 }
        return cg.getIntegerValueField(f)
    }
}

// MARK: - Event Verdict

enum EventVerdict: Equatable {
    case hardwarePass       // f41 == 0 && f87 != 0 && f42 == 0 -> native hardware event
    case syntheticPid       // f41 != 0 -> synthetic software event from another process
    case suspiciousNoDevice // f41 == 0 && f87 == 0 (click/key) -> missing hardware device ID
    case suspiciousUserData // f41 == 0 && f87 != 0 && f42 != 0 -> carries userData tag
    case neutralInfo        // scroll/flags/move/systemDefined with f41 == 0 && f87 == 0
    case nonEventAction     // UI control triggered without preceding CGEvent (suspected AXUIElement)

    var tag: String {
        switch self {
        case .hardwarePass:       return "✅硬件/放行"
        case .syntheticPid:       return "🚨合成/告警"
        case .suspiciousNoDevice: return "⚠️异常/无f87"
        case .suspiciousUserData: return "⚠️带f42标记"
        case .neutralInfo:        return "ℹ️常规事件"
        case .nonEventAction:     return "⚡无事件/AX"
        }
    }

    var logColor: NSColor {
        switch self {
        case .hardwarePass:       return NSColor(calibratedRed: 0.36, green: 0.90, blue: 0.54, alpha: 1.0)
        case .syntheticPid:       return NSColor(calibratedRed: 1.00, green: 0.42, blue: 0.42, alpha: 1.0)
        case .suspiciousNoDevice: return NSColor(calibratedRed: 1.00, green: 0.72, blue: 0.28, alpha: 1.0)
        case .suspiciousUserData: return NSColor(calibratedRed: 0.98, green: 0.85, blue: 0.35, alpha: 1.0)
        case .neutralInfo:        return NSColor(calibratedRed: 0.68, green: 0.82, blue: 0.98, alpha: 1.0)
        case .nonEventAction:     return NSColor(calibratedRed: 0.86, green: 0.56, blue: 1.00, alpha: 1.0)
        }
    }

    var dotColor: NSColor {
        switch self {
        case .hardwarePass:       return NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.45, alpha: 1.0)
        case .syntheticPid:       return NSColor(calibratedRed: 0.96, green: 0.28, blue: 0.28, alpha: 1.0)
        case .suspiciousNoDevice: return NSColor(calibratedRed: 0.98, green: 0.62, blue: 0.16, alpha: 1.0)
        case .suspiciousUserData: return NSColor(calibratedRed: 0.96, green: 0.80, blue: 0.20, alpha: 1.0)
        case .neutralInfo:        return NSColor(calibratedRed: 0.38, green: 0.68, blue: 0.98, alpha: 1.0)
        case .nonEventAction:     return NSColor(calibratedRed: 0.78, green: 0.40, blue: 0.98, alpha: 1.0)
        }
    }

    var bannerBgColor: NSColor {
        switch self {
        case .hardwarePass:       return NSColor(calibratedRed: 0.08, green: 0.24, blue: 0.14, alpha: 1.0)
        case .syntheticPid:       return NSColor(calibratedRed: 0.30, green: 0.09, blue: 0.09, alpha: 1.0)
        case .suspiciousNoDevice: return NSColor(calibratedRed: 0.28, green: 0.18, blue: 0.06, alpha: 1.0)
        case .suspiciousUserData: return NSColor(calibratedRed: 0.26, green: 0.22, blue: 0.07, alpha: 1.0)
        case .neutralInfo:        return NSColor(calibratedRed: 0.10, green: 0.17, blue: 0.28, alpha: 1.0)
        case .nonEventAction:     return NSColor(calibratedRed: 0.22, green: 0.11, blue: 0.30, alpha: 1.0)
        }
    }

    var bannerBorderColor: NSColor {
        switch self {
        case .hardwarePass:       return NSColor(calibratedRed: 0.24, green: 0.78, blue: 0.44, alpha: 1.0)
        case .syntheticPid:       return NSColor(calibratedRed: 0.95, green: 0.32, blue: 0.32, alpha: 1.0)
        case .suspiciousNoDevice: return NSColor(calibratedRed: 0.95, green: 0.64, blue: 0.20, alpha: 1.0)
        case .suspiciousUserData: return NSColor(calibratedRed: 0.95, green: 0.80, blue: 0.25, alpha: 1.0)
        case .neutralInfo:        return NSColor(calibratedRed: 0.36, green: 0.62, blue: 0.95, alpha: 1.0)
        case .nonEventAction:     return NSColor(calibratedRed: 0.78, green: 0.44, blue: 0.98, alpha: 1.0)
        }
    }
}

// MARK: - Pure Event Classifier

struct EventClassification: Equatable {
    let verdict: EventVerdict
    let sourceLabel: String
    let sourceVerdict: String
}

enum EventClassifier {
    static func classify(
        f41: Int64,
        f87: Int64,
        f42: Int64,
        isPrimaryEventType: Bool,
        processNameResolver: (Int64) -> String = ProcessResolver.name(for:)
    ) -> EventClassification {
        if f41 != 0 {
            let pname = processNameResolver(f41)
            return EventClassification(
                verdict: .syntheticPid,
                sourceLabel: "合成注入:\(pname)(pid=\(f41))",
                sourceVerdict: "告警(f41!=0)"
            )
        }
        if f87 == 0 {
            if isPrimaryEventType {
                return EventClassification(
                    verdict: .suspiciousNoDevice,
                    sourceLabel: "疑似伪造(f41=0,无硬件设备ID)",
                    sourceVerdict: "告警(无硬件设备ID)"
                )
            }
            return EventClassification(
                verdict: .neutralInfo,
                sourceLabel: "系统事件(f41=0,f87=0)",
                sourceVerdict: "非主检类型"
            )
        }
        if f42 != 0 {
            return EventClassification(
                verdict: .suspiciousUserData,
                sourceLabel: "硬件/含标记(f42!=0)",
                sourceVerdict: "放行但含userData"
            )
        }
        return EventClassification(
            verdict: .hardwarePass,
            sourceLabel: "硬件HID",
            sourceVerdict: "放行(硬件事件)"
        )
    }

    static func formatDeviceID(_ f87: Int64) -> String {
        String(format: "0x%llx", UInt64(bitPattern: f87))
    }

    static func formatUserData(_ f42: Int64) -> String {
        if f42 == 0 { return "0" }
        return String(format: "0x%llx", UInt64(bitPattern: f42))
    }
}

// MARK: - Event Record & Click Marker

struct EventRecord {
    let timestamp: CFAbsoluteTime
    let timeText: String
    let verdict: EventVerdict
    let eventName: String
    let cgType: UInt32
    let targetName: String
    let winPoint: NSPoint
    let screenPoint: CGPoint
    let f41: Int64
    let sourceLabel: String
    let f87: Int64
    let f45: Int64
    let f42: Int64
    let f7: Int64
    let isMouse: Bool
    let keyDesc: String
    let sourceVerdict: String
}

struct ClickMarker {
    let point: NSPoint
    let verdict: EventVerdict
    let index: Int
}
