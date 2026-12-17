import AppKit
import CoreGraphics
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

    var badgeText: String {
        switch self {
        case .screenRecording: return "拖入即完成"
        case .accessibility:   return "拖入即完成"
        }
    }

    var idleHint: String {
        switch self {
        case .screenRecording: return "按住右侧 SkyPro.app，直接拖进上方「屏幕录制」列表"
        case .accessibility:   return "按住右侧 SkyPro.app，直接拖进上方「辅助功能」列表"
        }
    }

    var draggingHint: String {
        "松手放进上方权限列表就搞定啦 ✨"
    }

    var successText: String {
        switch self {
        case .screenRecording: return "屏幕录制已授权成功！起飞"
        case .accessibility:   return "辅助功能已授权成功！起飞"
        }
    }

    var accentColor: Color {
        switch self {
        case .screenRecording: return Color(red: 0.10, green: 0.46, blue: 0.99)
        case .accessibility:   return Color(red: 0.34, green: 0.36, blue: 0.96)
        }
    }

    var accentNSColor: NSColor {
        switch self {
        case .screenRecording: return NSColor(calibratedRed: 0.10, green: 0.46, blue: 0.99, alpha: 1.0)
        case .accessibility:   return NSColor(calibratedRed: 0.34, green: 0.36, blue: 0.96, alpha: 1.0)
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

// MARK: - Shared Observable State for Live Drag & Celebration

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

    private let timer = Timer.publish(every: 0.26, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: -3) {
            ForEach(0..<3, id: \.self) { idx in
                let order = flipDown ? idx : (2 - idx)
                let lit = (phase % 3 == order)
                Image(systemName: flipDown ? "chevron.down" : "chevron.up")
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(accent.opacity(lit ? 1.0 : (active ? 0.45 : 0.25)))
                    .scaleEffect(lit ? 1.18 : 0.92)
                    .animation(.easeInOut(duration: 0.20), value: phase)
            }
        }
        .onReceive(timer) { _ in
            phase = (phase + 1) % 3
        }
    }
}

// MARK: - Nano Banana Cartoon Mascot Sticker View (with Bobbing Animation)

private struct CartoonMascotView: View {
    let accent: Color
    let isDragging: Bool
    let isSuccess: Bool
    @State private var bobUp = false

    private static let cachedMascot: NSImage? = {
        if let resDir = Bundle.main.resourcePath {
            let p = (resDir as NSString).appendingPathComponent("mascot_drag_up.png")
            if let img = NSImage(contentsOfFile: p) { return img }
        }
        let devPath = (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent("resources/mascot_drag_up.png")
        return NSImage(contentsOfFile: devPath)
    }()

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [(isSuccess ? Color.green : accent).opacity(0.18), .clear],
                        center: .center,
                        startRadius: 4,
                        endRadius: 30
                    )
                )
                .frame(width: 58, height: 58)

            if isSuccess {
                ZStack {
                    Circle()
                        .fill(Color(red: 0.06, green: 0.72, blue: 0.46))
                        .frame(width: 44, height: 44)
                        .shadow(color: Color.green.opacity(0.32), radius: 6, x: 0, y: 3)
                    Image(systemName: "checkmark")
                        .font(.system(size: 21, weight: .heavy))
                        .foregroundStyle(.white)
                }
                .transition(.scale.combined(with: .opacity))
            } else if let mascot = Self.cachedMascot {
                Image(nsImage: mascot)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 60, height: 60)
                    .offset(y: bobUp ? -3.0 : 2.0)
                    .rotationEffect(.degrees(isDragging ? -6 : (bobUp ? -2.5 : 2.0)))
                    .shadow(color: accent.opacity(0.16), radius: 4, x: 0, y: 2)
            } else {
                Image(systemName: "airplane.circle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(accent)
                    .offset(y: bobUp ? -2.5 : 2.5)
            }
        }
        .frame(width: 60, height: 60)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.25).repeatForever(autoreverses: true)) {
                bobUp = true
            }
        }
    }
}

// MARK: - Bright Light-Mode Draggable App Sticker Chip (writes public.file-url)

final class DraggableAppChipNSView: NSView, NSDraggingSource {
    private var mouseDownEvent: NSEvent?
    private weak var state: DockHelperState?
    private let accentNSColor: NSColor
    private var isHoveredLocal = false
    private var isDraggingLocal = false

    init(frame frameRect: NSRect, state: DockHelperState, accent: NSColor) {
        self.state = state
        self.accentNSColor = accent
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 13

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

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseEntered(with event: NSEvent) {
        isHoveredLocal = true
        needsDisplay = true
        Task { @MainActor [weak state] in
            state?.isHovered = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        isHoveredLocal = false
        needsDisplay = true
        Task { @MainActor [weak state] in
            state?.isHovered = false
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        // Bright white pill with cheerful sky-blue tint on hover/drag
        let bgRect = bounds.insetBy(dx: 1.5, dy: 1.5)
        let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: 12, yRadius: 12)
        if isDraggingLocal {
            NSColor(calibratedRed: 0.87, green: 0.93, blue: 1.00, alpha: 1.0).setFill()
        } else if isHoveredLocal {
            NSColor(calibratedRed: 0.92, green: 0.96, blue: 1.00, alpha: 1.0).setFill()
        } else {
            NSColor.white.setFill()
        }
        bgPath.fill()

        // Cute dashed blue drag-me border (solid when hovered/dragged)
        accentNSColor.withAlphaComponent(isHoveredLocal || isDraggingLocal ? 0.95 : 0.65).setStroke()
        bgPath.lineWidth = (isHoveredLocal || isDraggingLocal) ? 1.8 : 1.4
        if !isHoveredLocal && !isDraggingLocal {
            let pattern: [CGFloat] = [5.0, 3.0]
            bgPath.setLineDash(pattern, count: 2, phase: 0)
        }
        bgPath.stroke()

        // Crisp rounded SkyPro app icon
        let iconRect = NSRect(x: 9, y: (bounds.height - 32) * 0.5, width: 32, height: 32)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: iconRect, xRadius: 8, yRadius: 8).addClip()
        let icon = NSApp.applicationIconImage ?? NSImage(named: NSImage.applicationIconName)
        icon?.draw(in: iconRect)
        NSGraphicsContext.restoreGraphicsState()

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .bold),
            .foregroundColor: NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.18, alpha: 1.0)
        ]
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .bold),
            .foregroundColor: accentNSColor
        ]
        ("SkyPro.app" as NSString).draw(at: NSPoint(x: 47, y: 24), withAttributes: titleAttrs)
        ("按住拖上去 ↑" as NSString).draw(at: NSPoint(x: 47, y: 8), withAttributes: subAttrs)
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
        let previewSize = NSSize(width: 54, height: 54)
        let previewImg = NSImage(size: previewSize, flipped: false) { r in
            NSBezierPath(roundedRect: r.insetBy(dx: 2, dy: 2), xRadius: 12, yRadius: 12).addClip()
            (NSApp.applicationIconImage ?? NSImage(named: NSImage.applicationIconName))?.draw(in: r.insetBy(dx: 2, dy: 2))
            return true
        }
        let localPt = convert(down.locationInWindow, from: nil)
        dragItem.setDraggingFrame(
            NSRect(x: localPt.x - 27, y: localPt.y - 27, width: 54, height: 54),
            contents: previewImg
        )
        beginDraggingSession(with: [dragItem], event: down, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link, .generic] : .copy
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        isDraggingLocal = true
        needsDisplay = true
        Task { @MainActor [weak state] in
            state?.isDragging = true
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        NSCursor.arrow.set()
        isDraggingLocal = false
        isHoveredLocal = false
        needsDisplay = true
        Task { @MainActor [weak state] in
            state?.isDragging = false
            state?.isHovered = false
        }
    }
}

private struct DraggableAppChipRepresentable: NSViewRepresentable {
    let state: DockHelperState
    let accent: NSColor

    func makeNSView(context: Context) -> DraggableAppChipNSView {
        DraggableAppChipNSView(frame: NSRect(x: 0, y: 0, width: 138, height: 48), state: state, accent: accent)
    }

    func updateNSView(_ nsView: DraggableAppChipNSView, context: Context) {}
}

// MARK: - Pointer Notch Shape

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

// MARK: - Bright, Cute Cartoon Companion Card View

private struct PermissionDockCardView: View {
    let kind: DockPermissionKind
    @ObservedObject var state: DockHelperState
    let onClose: () -> Void

    @State private var appeared = false
    @State private var chipPulse = false

    private let inkPrimary   = Color(red: 0.08, green: 0.11, blue: 0.18)
    private let inkSecondary = Color(red: 0.36, green: 0.42, blue: 0.52)

    var body: some View {
        VStack(spacing: 0) {
            if !state.dockedAbove {
                notchPointer(pointingDown: false)
            }

            HStack(spacing: 10) {
                CartoonMascotView(
                    accent: kind.accentColor,
                    isDragging: state.isDragging,
                    isSuccess: state.isGrantedSuccess
                )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(state.isGrantedSuccess ? kind.successText : kind.title)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(state.isGrantedSuccess ? Color(red: 0.05, green: 0.65, blue: 0.42) : inkPrimary)

                        if !state.isGrantedSuccess {
                            Text(state.isDragging ? "松手即可" : kind.badgeText)
                                .font(.system(size: 10.5, weight: .bold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(kind.accentColor.opacity(0.13))
                                )
                                .foregroundStyle(kind.accentColor)
                        }
                    }

                    Text(state.isGrantedSuccess
                         ? "权限已生效，小熊助手收队啦 ✨"
                         : (state.isDragging ? kind.draggingHint : kind.idleHint))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(inkSecondary)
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

                    DraggableAppChipRepresentable(state: state, accent: kind.accentNSColor)
                        .frame(width: 138, height: 48)
                        .scaleEffect(state.isDragging ? 0.96 : (state.isHovered ? 1.04 : (chipPulse ? 1.015 : 0.995)))
                        .shadow(
                            color: kind.accentColor.opacity(state.isHovered || state.isDragging ? 0.30 : 0.14),
                            radius: state.isHovered ? 10 : 5,
                            x: 0,
                            y: 2
                        )
                        .animation(.spring(response: 0.24, dampingFraction: 0.72), value: state.isHovered)
                        .animation(.spring(response: 0.24, dampingFraction: 0.72), value: state.isDragging)
                }

                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Color(red: 0.68, green: 0.73, blue: 0.80))
                }
                .buttonStyle(.plain)
                .help("关闭悬浮引导")
            }
            .padding(.leading, 10)
            .padding(.trailing, 14)
            .padding(.vertical, 10)
            .frame(width: 556, height: 74)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: state.isGrantedSuccess
                                ? [Color.white, Color(red: 0.92, green: 0.99, blue: 0.95)]
                                : [Color.white, Color(red: 0.94, green: 0.97, blue: 1.00)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(
                                (state.isGrantedSuccess ? Color(red: 0.08, green: 0.72, blue: 0.48) : kind.accentColor)
                                    .opacity(state.isDragging ? 0.90 : 0.55),
                                lineWidth: state.isDragging ? 2.2 : 1.5
                            )
                    )
            )
            .shadow(color: Color(red: 0.06, green: 0.18, blue: 0.42).opacity(0.22), radius: 18, x: 0, y: 8)

            if state.dockedAbove {
                notchPointer(pointingDown: true)
            }
        }
        .frame(width: 556, height: 84)
        .preferredColorScheme(.light)
        .scaleEffect(appeared ? 1.0 : 0.88)
        .opacity(appeared ? 1.0 : 0.0)
        .onAppear {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.74)) {
                appeared = true
            }
            withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
                chipPulse = true
            }
        }
        .animation(.spring(response: 0.30, dampingFraction: 0.78), value: state.isGrantedSuccess)
        .animation(.easeInOut(duration: 0.18), value: state.isDragging)
    }

    private func notchPointer(pointingDown: Bool) -> some View {
        DockNotchTriangle(pointingDown: pointingDown)
            .fill(state.isGrantedSuccess ? Color(red: 0.08, green: 0.72, blue: 0.48) : kind.accentColor)
            .frame(width: 20, height: 10)
            .shadow(color: kind.accentColor.opacity(0.35), radius: 3, x: 0, y: 0)
    }
}

// MARK: - 60fps Spring-Physics System Settings Dock Tracker

@MainActor
final class PermissionDockController {
    static let shared = PermissionDockController()

    private let panelW: CGFloat = 556
    private let panelH: CGFloat = 84

    private var panel: NSPanel?
    private var state = DockHelperState()
    private var trackTimer: Timer?
    private var currentKind: DockPermissionKind?
    private var onGrantedCallback: (() -> Void)?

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
        p.appearance = NSAppearance(named: .aqua)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = false
        p.alphaValue = 0.0

        let rootView = PermissionDockCardView(kind: kind, state: state) { [weak self] in
            self?.dismiss()
        }
        let host = NSHostingView(rootView: rootView)
        host.frame = NSRect(x: 0, y: 0, width: panelW, height: panelH)
        if #available(macOS 13.3, *) {
            host.safeAreaRegions = []
        }
        p.contentView = host
        panel = p

        stepSpringFollow(snapImmediately: true)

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
        panel?.orderOut(nil)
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
