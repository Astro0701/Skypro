import AppKit
import CoreGraphics
import SwiftUI

enum DockPermissionKind {
    case screenRecording
    case accessibility

    var title: String {
        switch self {
        case .screenRecording: return "屏幕录制权限"
        case .accessibility:   return "辅助功能权限"
        }
    }

    var badgeText: String {
        switch self {
        case .screenRecording: return "第 1 步"
        case .accessibility:   return "第 2 步"
        }
    }

    var idleHint: String {
        switch self {
        case .screenRecording: return "抓住右边小飞机，直接拖进上方「屏幕录制」列表"
        case .accessibility:   return "抓住右边小飞机，直接拖进上方「辅助功能」列表"
        }
    }

    var draggingHint: String {
        "松手放进上方权限列表就搞定啦 ✨"
    }

    var successText: String {
        switch self {
        case .screenRecording: return "屏幕录制已就绪！准备起飞"
        case .accessibility:   return "辅助功能已就绪！准备起飞"
        }
    }

    var accentColor: Color {
        switch self {
        case .screenRecording: return Color(red: 0.14, green: 0.50, blue: 1.00)
        case .accessibility:   return Color(red: 0.36, green: 0.38, blue: 0.98)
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

// MARK: - Shared Observable State for Live Drag & Celebration Animations

@MainActor
final class DockHelperState: ObservableObject {
    @Published var isHovered = false
    @Published var isDragging = false
    @Published var isGrantedSuccess = false
    @Published var dockedAbove = false
}

// MARK: - Cute Animated Upward Chevron Trail

private struct RipplingUpArrowsView: View {
    let accent: Color
    let active: Bool
    let flipDown: Bool
    @State private var phase: Int = 0

    private let timer = Timer.publish(every: 0.28, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: -3) {
            ForEach(0..<3, id: \.self) { idx in
                let order = flipDown ? idx : (2 - idx)
                let lit = (phase % 3 == order)
                Image(systemName: flipDown ? "chevron.down" : "chevron.up")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(accent.opacity(lit ? 0.95 : (active ? 0.40 : 0.22)))
                    .scaleEffect(lit ? 1.16 : 0.94)
                    .animation(.easeInOut(duration: 0.22), value: phase)
            }
        }
        .onReceive(timer) { _ in
            phase = (phase + 1) % 3
        }
    }
}

// MARK: - Cute Bobbing Co-Pilot Mascot Badge

private struct CutePilotMascotView: View {
    let accent: Color
    let isDragging: Bool
    let isSuccess: Bool
    @State private var floatUp = false
    @State private var sparklePulse = false

    var body: some View {
        ZStack {
            // Soft breathing halo
            Circle()
                .fill(
                    RadialGradient(
                        colors: [(isSuccess ? Color.green : accent).opacity(0.32), .clear],
                        center: .center,
                        startRadius: 2,
                        endRadius: 26
                    )
                )
                .frame(width: 48, height: 48)
                .scaleEffect(sparklePulse ? 1.12 : 0.92)

            // Rounded cute icon badge
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: isSuccess
                            ? [Color(red: 0.12, green: 0.78, blue: 0.45), Color(red: 0.04, green: 0.58, blue: 0.36)]
                            : [accent, accent.opacity(0.75)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 40, height: 40)
                .shadow(color: (isSuccess ? Color.green : accent).opacity(0.38), radius: 7, x: 0, y: 3)

            if isSuccess {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white)
                    .transition(.scale.combined(with: .opacity))
            } else {
                Image(systemName: isDragging ? "paperplane.fill" : "airplane")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .rotationEffect(.degrees(isDragging ? -12 : (floatUp ? -32 : -24)))
                    .offset(y: floatUp ? -2.2 : 2.2)
            }

            // Tiny twinkling star sparkle
            Image(systemName: "sparkle")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(isSuccess ? Color.yellow : Color.white.opacity(0.92))
                .offset(x: 15, y: -15)
                .scaleEffect(sparklePulse ? 1.25 : 0.7)
                .opacity(sparklePulse ? 1.0 : 0.45)
        }
        .frame(width: 46, height: 46)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.35).repeatForever(autoreverses: true)) {
                floatUp = true
            }
            withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: true)) {
                sparklePulse = true
            }
        }
    }
}

// MARK: - Native AppKit Drag Source (writes public.file-url for SkyPro.app directly)

final class DraggableAppChipNSView: NSView, NSDraggingSource {
    private var mouseDownEvent: NSEvent?
    private weak var state: DockHelperState?
    private let accentNSColor: NSColor

    init(frame frameRect: NSRect, state: DockHelperState, accent: NSColor) {
        self.state = state
        self.accentNSColor = accent
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.borderWidth = 1.4
        updateAppearance(hovered: false, dragging: false)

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

    private func updateAppearance(hovered: Bool, dragging: Bool) {
        if dragging {
            layer?.backgroundColor = accentNSColor.withAlphaComponent(0.28).cgColor
            layer?.borderColor = accentNSColor.withAlphaComponent(0.92).cgColor
        } else if hovered {
            layer?.backgroundColor = accentNSColor.withAlphaComponent(0.20).cgColor
            layer?.borderColor = accentNSColor.withAlphaComponent(0.75).cgColor
        } else {
            layer?.backgroundColor = accentNSColor.withAlphaComponent(0.11).cgColor
            layer?.borderColor = accentNSColor.withAlphaComponent(0.45).cgColor
        }
        needsDisplay = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseEntered(with event: NSEvent) {
        updateAppearance(hovered: true, dragging: false)
        Task { @MainActor [weak state] in
            state?.isHovered = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        updateAppearance(hovered: false, dragging: false)
        Task { @MainActor [weak state] in
            state?.isHovered = false
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        // Draw crisp rounded SkyPro app icon
        let iconRect = NSRect(x: 9, y: (bounds.height - 30) * 0.5, width: 30, height: 30)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: iconRect, xRadius: 7, yRadius: 7).addClip()
        let icon = NSApp.applicationIconImage ?? NSImage(named: NSImage.applicationIconName)
        icon?.draw(in: iconRect)
        NSGraphicsContext.restoreGraphicsState()

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .bold),
            .foregroundColor: NSColor.labelColor
        ]
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: accentNSColor
        ]
        ("SkyPro.app" as NSString).draw(at: NSPoint(x: 45, y: 23), withAttributes: titleAttrs)
        ("抓我拖入 ↑" as NSString).draw(at: NSPoint(x: 45, y: 7), withAttributes: subAttrs)
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        NSCursor.closedHand.set()
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownEvent = nil
        NSCursor.openHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = mouseDownEvent else { return }
        let dx = event.locationInWindow.x - down.locationInWindow.x
        let dy = event.locationInWindow.y - down.locationInWindow.y
        guard hypot(dx, dy) >= 2.5 else { return }
        mouseDownEvent = nil

        let appURL = Bundle.main.bundleURL as NSURL
        let dragItem = NSDraggingItem(pasteboardWriter: appURL)
        let previewSize = NSSize(width: 52, height: 52)
        let previewImg = NSImage(size: previewSize, flipped: false) { r in
            NSBezierPath(roundedRect: r.insetBy(dx: 2, dy: 2), xRadius: 12, yRadius: 12).addClip()
            (NSApp.applicationIconImage ?? NSImage(named: NSImage.applicationIconName))?.draw(in: r.insetBy(dx: 2, dy: 2))
            return true
        }
        let localPt = convert(down.locationInWindow, from: nil)
        dragItem.setDraggingFrame(
            NSRect(x: localPt.x - 26, y: localPt.y - 26, width: 52, height: 52),
            contents: previewImg
        )
        beginDraggingSession(with: [dragItem], event: down, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link, .generic] : .copy
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        updateAppearance(hovered: true, dragging: true)
        Task { @MainActor [weak state] in
            state?.isDragging = true
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        NSCursor.arrow.set()
        updateAppearance(hovered: false, dragging: false)
        Task { @MainActor [weak state] in
            state?.isDragging = false
        }
    }
}

private struct DraggableAppChipRepresentable: NSViewRepresentable {
    let state: DockHelperState
    let accent: NSColor

    func makeNSView(context: Context) -> DraggableAppChipNSView {
        DraggableAppChipNSView(frame: NSRect(x: 0, y: 0, width: 132, height: 46), state: state, accent: accent)
    }

    func updateNSView(_ nsView: DraggableAppChipNSView, context: Context) {}
}

// MARK: - Pointer Notch Shape (Cute Speech-Bubble Connector Facing System Settings)

private struct DockNotchTriangle: Shape {
    let pointingDown: Bool

    func path(in rect: CGRect) -> Path {
        var p = Path()
        if pointingDown {
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        } else {
            p.move(to: CGPoint(x: rect.midX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        }
        p.closeSubpath()
        return p
    }
}

// MARK: - Cute Docked Companion Card View

private struct PermissionDockCardView: View {
    let kind: DockPermissionKind
    @ObservedObject var state: DockHelperState
    let onClose: () -> Void

    @State private var appeared = false
    @State private var chipPulse = false

    private var accentNSColor: NSColor {
        kind == .screenRecording
            ? NSColor(calibratedRed: 0.14, green: 0.50, blue: 1.00, alpha: 1.0)
            : NSColor(calibratedRed: 0.36, green: 0.38, blue: 0.98, alpha: 1.0)
    }

    var body: some View {
        VStack(spacing: 0) {
            if !state.dockedAbove {
                notchPointer(pointingDown: false)
            }

            HStack(spacing: 12) {
                CutePilotMascotView(
                    accent: kind.accentColor,
                    isDragging: state.isDragging,
                    isSuccess: state.isGrantedSuccess
                )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(state.isGrantedSuccess ? kind.successText : kind.title)
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(state.isGrantedSuccess ? Color.green : .primary)

                        if !state.isGrantedSuccess {
                            Text(state.isDragging ? "拖拽中…" : kind.badgeText)
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(kind.accentColor.opacity(state.isDragging ? 0.26 : 0.14))
                                )
                                .foregroundStyle(kind.accentColor)
                        }
                    }

                    Text(state.isGrantedSuccess
                         ? "授权已生效，小窗即将自动收起 ✨"
                         : (state.isDragging ? kind.draggingHint : kind.idleHint))
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if !state.isGrantedSuccess {
                    RipplingUpArrowsView(
                        accent: kind.accentColor,
                        active: state.isHovered || state.isDragging,
                        flipDown: state.dockedAbove
                    )
                    .padding(.trailing, 2)

                    DraggableAppChipRepresentable(state: state, accent: accentNSColor)
                        .frame(width: 132, height: 46)
                        .scaleEffect(state.isDragging ? 0.96 : (state.isHovered ? 1.04 : (chipPulse ? 1.015 : 0.995)))
                        .shadow(
                            color: kind.accentColor.opacity(state.isHovered || state.isDragging ? 0.35 : 0.15),
                            radius: state.isHovered ? 10 : 5,
                            x: 0,
                            y: 2
                        )
                        .animation(.spring(response: 0.25, dampingFraction: 0.72), value: state.isHovered)
                        .animation(.spring(response: 0.25, dampingFraction: 0.72), value: state.isDragging)
                }

                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15.5))
                        .foregroundStyle(.secondary.opacity(0.75))
                }
                .buttonStyle(.plain)
                .help("关闭悬浮引导")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(width: 520, height: 70)
            .background(
                ZStack {
                    VisualEffectBlurView(material: .hudWindow, blendingMode: .behindWindow)
                    LinearGradient(
                        colors: [
                            (state.isGrantedSuccess ? Color.green : kind.accentColor).opacity(0.09),
                            Color.clear
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    (state.isGrantedSuccess ? Color.green : kind.accentColor).opacity(state.isDragging ? 0.80 : 0.42),
                                    Color.primary.opacity(0.12)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: state.isDragging ? 1.8 : 1.15
                        )
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            )
            .shadow(color: Color.black.opacity(0.24), radius: 16, x: 0, y: 7)

            if state.dockedAbove {
                notchPointer(pointingDown: true)
            }
        }
        .frame(width: 520, height: 80)
        .scaleEffect(appeared ? 1.0 : 0.88)
        .opacity(appeared ? 1.0 : 0.0)
        .onAppear {
            withAnimation(.spring(response: 0.36, dampingFraction: 0.74)) {
                appeared = true
            }
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
                chipPulse = true
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.78), value: state.isGrantedSuccess)
        .animation(.easeInOut(duration: 0.18), value: state.isDragging)
    }

    private func notchPointer(pointingDown: Bool) -> some View {
        DockNotchTriangle(pointingDown: pointingDown)
            .fill((state.isGrantedSuccess ? Color.green : kind.accentColor).opacity(0.70))
            .frame(width: 18, height: 9)
            .shadow(color: (state.isGrantedSuccess ? Color.green : kind.accentColor).opacity(0.45), radius: 4, x: 0, y: 0)
    }
}

// MARK: - Spring-Physics 60fps System Settings Dock Tracker

@MainActor
final class PermissionDockController {
    static let shared = PermissionDockController()

    private let panelW: CGFloat = 520
    private let panelH: CGFloat = 80

    private var panel: NSPanel?
    private var state = DockHelperState()
    private var trackTimer: Timer?
    private var currentKind: DockPermissionKind?
    private var onGrantedCallback: (() -> Void)?

    // Spring-physics tracking state (for cute smooth magnetic follow!)
    private var hasInitialPosition = false
    private var curX: CGFloat = 0
    private var curY: CGFloat = 0
    private var velX: CGFloat = 0
    private var velY: CGFloat = 0
    private var missFrames = 0
    private var celebrating = false

    func show(for kind: DockPermissionKind, onGranted: @escaping () -> Void) {
        dismiss()
        currentKind = kind
        onGrantedCallback = onGranted
        state = DockHelperState()
        hasInitialPosition = false
        velX = 0
        velY = 0
        missFrames = 0
        celebrating = false

        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelW, height: panelH),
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
        p.alphaValue = 0.0

        let rootView = PermissionDockCardView(kind: kind, state: state) { [weak self] in
            self?.dismiss()
        }
        let host = NSHostingView(rootView: rootView)
        host.frame = NSRect(x: 0, y: 0, width: panelW, height: panelH)
        p.contentView = host
        panel = p

        stepSpringFollow(snapImmediately: true)

        // 60fps silky spring tracking of System Settings window (zero permissions required!)
        trackTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
        if let timer = trackTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    func dismiss() {
        trackTimer?.invalidate()
        trackTimer = nil
        if let p = panel {
            p.orderOut(nil)
        }
        panel = nil
        currentKind = nil
        onGrantedCallback = nil
        hasInitialPosition = false
        celebrating = false
        missFrames = 0
    }

    private func tick() {
        guard let kind = currentKind else { return }

        if !celebrating && kind.isGranted {
            celebrating = true
            state.isGrantedSuccess = true
            let cb = onGrantedCallback
            onGrantedCallback = nil
            cb?()

            // Show adorable celebration animation for 1.1s before gracefully fading away
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_100_000_000)
                guard let self = self, self.celebrating else { return }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.25
                    self.panel?.animator().alphaValue = 0.0
                }, completionHandler: {
                    Task { @MainActor [weak self] in
                        self?.dismiss()
                    }
                })
            }
        }

        stepSpringFollow(snapImmediately: !hasInitialPosition)
    }

    private func stepSpringFollow(snapImmediately: Bool) {
        guard let panel = panel else { return }
        guard let settingsRect = findSystemSettingsWindowRect() else {
            missFrames += 1
            // Wait up to 3.5s for System Settings to finish opening; if minimized/closed later, hide softly
            if hasInitialPosition && missFrames > 15 {
                if panel.alphaValue > 0.05 {
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0.16
                        panel.animator().alphaValue = 0.0
                    }
                }
            }
            return
        }
        missFrames = 0

        // Convert CG top-left coordinates to AppKit bottom-left using the true primary display (origin == .zero)
        let primaryScreen = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.screens.first
        let primaryH = primaryScreen?.frame.height ?? 900
        let appKitX = settingsRect.origin.x
        let appKitBottomY = primaryH - (settingsRect.origin.y + settingsRect.height)

        var targetX = appKitX + (settingsRect.width - panelW) * 0.5
        var targetY = appKitBottomY - panelH - 2
        var isAbove = false

        let anchorPt = NSPoint(x: appKitX + settingsRect.width * 0.5, y: appKitBottomY + settingsRect.height * 0.5)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(anchorPt) }) ?? NSScreen.main
        if let vf = screen?.visibleFrame {
            if targetY < vf.minY + 6 {
                targetY = appKitBottomY + settingsRect.height + 2
                isAbove = true
            }
            targetX = max(vf.minX + 12, min(targetX, vf.maxX - panelW - 12))
            targetY = max(vf.minY + 6, min(targetY, vf.maxY - panelH - 6))
        }

        if state.dockedAbove != isAbove {
            state.dockedAbove = isAbove
        }

        if snapImmediately || !hasInitialPosition {
            curX = targetX
            curY = targetY
            velX = 0
            velY = 0
            hasInitialPosition = true
            panel.setFrameOrigin(NSPoint(x: round(curX), y: round(curY)))
            panel.orderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                panel.animator().alphaValue = 1.0
            }
            return
        }

        // Critically-damped cute magnetic spring integration (dt = 1/60s)
        let dt: CGFloat = 1.0 / 60.0
        let stiffness: CGFloat = 290.0
        let damping: CGFloat   = 26.0

        let ax = (targetX - curX) * stiffness - velX * damping
        let ay = (targetY - curY) * stiffness - velY * damping
        velX += ax * dt
        velY += ay * dt
        curX += velX * dt
        curY += velY * dt

        if abs(targetX - curX) < 0.35 && abs(velX) < 1.0 { curX = targetX; velX = 0 }
        if abs(targetY - curY) < 0.35 && abs(velY) < 1.0 { curY = targetY; velY = 0 }

        let nextPt = NSPoint(x: round(curX), y: round(curY))
        if abs(panel.frame.origin.x - nextPt.x) >= 0.5 || abs(panel.frame.origin.y - nextPt.y) >= 0.5 {
            panel.setFrameOrigin(nextPt)
        }

        if !panel.isVisible {
            panel.orderFront(nil)
        }
        if !celebrating && panel.alphaValue < 0.99 {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                panel.animator().alphaValue = 1.0
            }
        }
    }

    private func findSystemSettingsWindowRect() -> CGRect? {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
        guard let app = apps.first, !app.isHidden else { return nil }
        let settingsPid = app.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        var bestRect: CGRect?
        var bestArea: CGFloat = 0
        for info in list {
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32, pid == settingsPid else { continue }
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary else { continue }
            var rect = CGRect.zero
            if CGRectMakeWithDictionaryRepresentation(boundsDict, &rect),
               rect.width >= 360, rect.height >= 260 {
                let area = rect.width * rect.height
                if area > bestArea {
                    bestArea = area
                    bestRect = rect
                }
            }
        }
        return bestRect
    }
}
