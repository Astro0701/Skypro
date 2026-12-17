import AppKit
import Foundation
import SwiftUI

enum DockPermissionKind {
    case screenRecording
    case accessibility

    var title: String {
        switch self {
        case .screenRecording: return "屏幕录制授权"
        case .accessibility:   return "辅助功能授权"
        }
    }

    var hint: String {
        switch self {
        case .screenRecording: return "把右侧 SkyPro 直接拖进上方「屏幕录制」列表"
        case .accessibility:   return "把右侧 SkyPro 直接拖进上方「辅助功能」列表"
        }
    }

    var isGranted: Bool {
        var snap = SkyProStatusSnapshot()
        sdCorePollSnapshot(&snap)
        switch self {
        case .screenRecording: return snap.screenRecordingGranted != 0
        case .accessibility:   return snap.accessibilityGranted != 0
        }
    }
}

// MARK: - Native AppKit Drag Source (writes public.file-url for Bundle.main.bundleURL)

final class DraggableAppBadgeNSView: NSView, NSDraggingSource {
    private var mouseDownEvent: NSEvent?
    private var isHovered = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 1.2
        updateAppearance()

        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func updateAppearance() {
        layer?.backgroundColor = (isHovered
            ? NSColor.controlAccentColor.withAlphaComponent(0.22)
            : NSColor.controlAccentColor.withAlphaComponent(0.13)).cgColor
        layer?.borderColor = (isHovered
            ? NSColor.controlAccentColor.withAlphaComponent(0.75)
            : NSColor.controlAccentColor.withAlphaComponent(0.45)).cgColor
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        NSCursor.openHand.push()
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        NSCursor.pop()
        updateAppearance()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let icon = NSApp.applicationIconImage ?? NSImage(named: NSImage.applicationIconName)
        icon?.draw(in: NSRect(x: 9, y: (bounds.height - 28) * 0.5, width: 28, height: 28))

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: NSColor.labelColor
        ]
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .medium),
            .foregroundColor: NSColor.controlAccentColor
        ]
        ("SkyPro.app" as NSString).draw(at: NSPoint(x: 44, y: 20), withAttributes: titleAttrs)
        ("按住拖入 ↑" as NSString).draw(at: NSPoint(x: 44, y: 6), withAttributes: subAttrs)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = mouseDownEvent else { return }
        let dx = event.locationInWindow.x - down.locationInWindow.x
        let dy = event.locationInWindow.y - down.locationInWindow.y
        guard hypot(dx, dy) >= 3.0 else { return }
        mouseDownEvent = nil

        let appURL = Bundle.main.bundleURL as NSURL
        let dragItem = NSDraggingItem(pasteboardWriter: appURL)
        let previewImg = NSApp.applicationIconImage ?? NSImage(size: NSSize(width: 48, height: 48))
        dragItem.setDraggingFrame(NSRect(x: 8, y: 0, width: 44, height: 44), contents: previewImg)
        beginDraggingSession(with: [dragItem], event: down, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link, .generic] : .copy
    }
}

struct DraggableAppBadgeRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> DraggableAppBadgeNSView {
        DraggableAppBadgeNSView(frame: NSRect(x: 0, y: 0, width: 122, height: 42))
    }

    func updateNSView(_ nsView: DraggableAppBadgeNSView, context: Context) {}
}

// MARK: - Docked Helper Card SwiftUI View

private struct PermissionDockCardView: View {
    let kind: DockPermissionKind
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.accentColor.opacity(0.16))
                    .frame(width: 36, height: 36)
                Image(systemName: kind == .screenRecording ? "rectangle.dashed.badge.record" : "hand.raised.fingers.spread.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(kind.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("拖拽即授权")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                        .foregroundStyle(Color.accentColor)
                }
                Text(kind.hint)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            DraggableAppBadgeRepresentable()
                .frame(width: 122, height: 42)

            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("关闭引导小窗")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(width: 472, height: 64)
        .background(
            ZStack {
                VisualEffectBlurView(material: .hudWindow, blendingMode: .behindWindow)
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        )
        .shadow(color: Color.black.opacity(0.24), radius: 14, x: 0, y: 6)
    }
}

// MARK: - System Settings Window Tracker & Non-Activating Floating Dock Controller

@MainActor
final class PermissionDockController {
    static let shared = PermissionDockController()

    private var panel: NSPanel?
    private var trackTimer: Timer?
    private var currentKind: DockPermissionKind?
    private var onGrantedCallback: (() -> Void)?
    private var missCount = 0

    func show(for kind: DockPermissionKind, onGranted: @escaping () -> Void) {
        dismiss()
        currentKind = kind
        onGrantedCallback = onGranted
        missCount = 0

        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 472, height: 64),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = false

        let rootView = PermissionDockCardView(kind: kind) { [weak self] in
            self?.dismiss()
        }
        let host = NSHostingView(rootView: rootView)
        host.frame = NSRect(x: 0, y: 0, width: 472, height: 64)
        p.contentView = host
        panel = p

        positionPanelOnce()
        p.orderFront(nil)

        // Track System Settings window at ~30fps using CGWindowList (works with ZERO permissions!)
        trackTimer = Timer.scheduledTimer(withTimeInterval: 0.033, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
    }

    func dismiss() {
        trackTimer?.invalidate()
        trackTimer = nil
        panel?.orderOut(nil)
        panel = nil
        currentKind = nil
        onGrantedCallback = nil
        missCount = 0
    }

    private func tick() {
        guard let kind = currentKind, let panel = panel else { return }
        if kind.isGranted {
            let cb = onGrantedCallback
            dismiss()
            cb?()
            return
        }
        positionPanelOnce()
        if !panel.isVisible && missCount == 0 {
            panel.orderFront(nil)
        }
    }

    private func positionPanelOnce() {
        guard let panel = panel else { return }
        guard let settingsRect = findSystemSettingsWindowRect() else {
            missCount += 1
            // Wait up to ~3 seconds for System Settings to launch before hiding
            if missCount > 90 {
                panel.orderOut(nil)
            }
            return
        }
        missCount = 0

        // Convert CG top-left coordinates into AppKit bottom-left coordinates using primary display height
        let primaryH = NSScreen.screens.first?.frame.height ?? 900
        let appKitX = settingsRect.origin.x
        let appKitBottomY = primaryH - (settingsRect.origin.y + settingsRect.height)

        let pw = panel.frame.width
        let ph = panel.frame.height
        var targetX = appKitX + (settingsRect.width - pw) * 0.5
        var targetY = appKitBottomY - ph - 10

        // Keep strictly inside visible screen bounds (flip above Settings if near dock/bottom)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: appKitX + 40, y: appKitBottomY + 40)) }) ?? NSScreen.main {
            let vf = screen.visibleFrame
            if targetY < vf.minY + 8 {
                targetY = appKitBottomY + settingsRect.height + 10
            }
            targetX = max(vf.minX + 12, min(targetX, vf.maxX - pw - 12))
            targetY = max(vf.minY + 8, min(targetY, vf.maxY - ph - 8))
        }

        let nextOrigin = NSPoint(x: round(targetX), y: round(targetY))
        if abs(panel.frame.origin.x - nextOrigin.x) >= 1 || abs(panel.frame.origin.y - nextOrigin.y) >= 1 {
            panel.setFrameOrigin(nextOrigin)
        }
        if !panel.isVisible {
            panel.orderFront(nil)
        }
    }

    private func findSystemSettingsWindowRect() -> CGRect? {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
        guard let settingsPid = apps.first?.processIdentifier else { return nil }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for info in list {
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32, pid == settingsPid else { continue }
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary else { continue }
            var rect = CGRect.zero
            if CGRectMakeWithDictionaryRepresentation(boundsDict, &rect),
               rect.width >= 350, rect.height >= 260 {
                return rect
            }
        }
        return nil
    }
}
