import AppKit
import SwiftUI

// MARK: - Bright Minimal Light-Mode Palette

private enum SkyTheme {
    static let canvasTop     = Color(red: 0.985, green: 0.990, blue: 1.000)
    static let canvasBottom  = Color(red: 0.945, green: 0.968, blue: 0.998)
    static let cardFill      = Color.white
    static let cardBorder    = Color(red: 0.87, green: 0.91, blue: 0.96)
    static let inkPrimary    = Color(red: 0.08, green: 0.11, blue: 0.18)
    static let inkSecondary  = Color(red: 0.42, green: 0.47, blue: 0.56)
    static let inkTertiary   = Color(red: 0.56, green: 0.61, blue: 0.69)
    static let skyBlue       = Color(red: 0.10, green: 0.46, blue: 0.99)
    static let emerald       = Color(red: 0.05, green: 0.68, blue: 0.45)
    static let indigo        = Color(red: 0.36, green: 0.38, blue: 0.96)
}

enum SkyProWindowMetrics {
    static let width: CGFloat          = 368
    static let unlockedHeight: CGFloat = 236
    static let setupHeight: CGFloat    = 316
}

// MARK: - Reusable Light-Mode Components

private struct StatusPill: View {
    let text: String
    let ready: Bool

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(ready ? SkyTheme.emerald : Color(red: 0.94, green: 0.58, blue: 0.14))
                .frame(width: 6.5, height: 6.5)
            Text(text)
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(ready ? SkyTheme.emerald : Color(red: 0.76, green: 0.44, blue: 0.06))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4.5)
        .background(
            Capsule(style: .continuous)
                .fill(ready
                      ? SkyTheme.emerald.opacity(0.12)
                      : Color(red: 0.99, green: 0.94, blue: 0.85))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            ready
                                ? SkyTheme.emerald.opacity(0.30)
                                : Color(red: 0.94, green: 0.72, blue: 0.36).opacity(0.45),
                            lineWidth: 0.9
                        )
                )
        )
    }
}

private struct BrightCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(SkyTheme.cardFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(SkyTheme.cardBorder, lineWidth: 1)
                    )
            )
            .shadow(color: Color(red: 0.12, green: 0.24, blue: 0.48).opacity(0.06), radius: 8, x: 0, y: 3)
    }
}

// MARK: - Root SwiftUI Panel (Ultra-Clean, Zero Clutter)

struct SkyProRootView: View {
    @ObservedObject var vm: SkyProViewModel

    var body: some View {
        VStack(spacing: 12) {
            headerBar

            // STRICT GATE LOGIC:
            // Only reveal the 2 switches AFTER all 3 prerequisites pass.
            if vm.allReady {
                unlockedDashboard
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            } else {
                setupGateView
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }

            footerBar
        }
        .padding(.top, 26)
        .padding(.horizontal, 16)
        .padding(.bottom, 13)
        .frame(
            width: SkyProWindowMetrics.width,
            height: vm.allReady ? SkyProWindowMetrics.unlockedHeight : SkyProWindowMetrics.setupHeight,
            alignment: .top
        )
        .background(
            LinearGradient(
                colors: [SkyTheme.canvasTop, SkyTheme.canvasBottom],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .preferredColorScheme(.light)
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: vm.allReady)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 10) {
            if let appIcon = NSApp.applicationIconImage {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                    .shadow(color: Color(red: 0.06, green: 0.16, blue: 0.40).opacity(0.16), radius: 4, x: 0, y: 2)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("SkyPro")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(SkyTheme.inkPrimary)
                    Text("v0.0.1")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(SkyTheme.inkTertiary)
                }
                Text(vm.allReady ? "底层镜像 · 内核虚拟 HID" : "完成授权后自动解锁开关")
                    .font(.system(size: 11.5))
                    .foregroundStyle(SkyTheme.inkSecondary)
            }

            Spacer()

            StatusPill(text: vm.allReady ? "已就绪" : "未就绪", ready: vm.allReady)
        }
    }

    // MARK: - State A: Setup Gate (NO switches exposed until all 3 pass)

    private var setupGateView: some View {
        BrightCard {
            VStack(spacing: 0) {
                prerequisiteRow(
                    symbol: "rectangle.dashed.badge.record",
                    tint: SkyTheme.skyBlue,
                    title: "屏幕录制",
                    subtitle: vm.screenRecordingReady ? "已就绪" : "点右侧授权，可把图标直接拖进列表",
                    ready: vm.screenRecordingReady,
                    buttonTitle: "去授权",
                    busy: false,
                    action: { vm.authorizeScreenRecording() }
                )

                Divider().padding(.horizontal, 14).opacity(0.55)

                prerequisiteRow(
                    symbol: "hand.raised.fingers.spread.fill",
                    tint: SkyTheme.indigo,
                    title: "辅助功能",
                    subtitle: vm.accessibilityReady ? "已就绪" : "点右侧授权，可把图标直接拖进列表",
                    ready: vm.accessibilityReady,
                    buttonTitle: "去授权",
                    busy: false,
                    action: { vm.authorizeAccessibility() }
                )

                Divider().padding(.horizontal, 14).opacity(0.55)

                prerequisiteRow(
                    symbol: "cpu.fill",
                    tint: SkyTheme.emerald,
                    title: "内核虚拟 HID 驱动",
                    subtitle: vm.driverSubStatus,
                    ready: vm.vhidReady,
                    buttonTitle: vm.driverActionTitle,
                    busy: vm.isDriverBusy,
                    action: { vm.installOrAuthorizeVHID() }
                )
            }
        }
    }

    private func prerequisiteRow(
        symbol: String,
        tint: Color,
        title: String,
        subtitle: String,
        ready: Bool,
        buttonTitle: String,
        busy: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill((ready ? SkyTheme.emerald : tint).opacity(0.13))
                    .frame(width: 34, height: 34)
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(ready ? SkyTheme.emerald : tint)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SkyTheme.inkPrimary)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(ready ? SkyTheme.emerald : SkyTheme.inkSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            if ready {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13.5))
                    Text("已就绪")
                        .font(.system(size: 12, weight: .bold))
                }
                .foregroundStyle(SkyTheme.emerald)
            } else if busy {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 64)
            } else {
                Button(action: action) {
                    Text(buttonTitle)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(SkyTheme.skyBlue)
                                .shadow(color: SkyTheme.skyBlue.opacity(0.26), radius: 4, x: 0, y: 2)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
    }

    // MARK: - State B: Unlocked Minimal Control Dashboard (2 switches ONLY, zero clutter)

    private var unlockedDashboard: some View {
        VStack(spacing: 9) {
            BrightCard {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(vm.mirrorEnabled ? SkyTheme.skyBlue.opacity(0.14) : Color(red: 0.94, green: 0.95, blue: 0.97))
                            .frame(width: 36, height: 36)
                        Image(systemName: "rectangle.on.rectangle")
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(vm.mirrorEnabled ? SkyTheme.skyBlue : SkyTheme.inkSecondary)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("防截屏窗口镜像")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(SkyTheme.inkPrimary)
                        Text(mirrorSubtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(SkyTheme.inkSecondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Toggle("", isOn: Binding(
                        get: { vm.mirrorEnabled },
                        set: { vm.setMirrorEnabled($0) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(SkyTheme.skyBlue)
                    .labelsHidden()
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 11)
            }

            BrightCard {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(vm.vhidInputEnabled ? SkyTheme.emerald.opacity(0.14) : Color(red: 0.94, green: 0.95, blue: 0.97))
                            .frame(width: 36, height: 36)
                        Image(systemName: "cpu.fill")
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(vm.vhidInputEnabled ? SkyTheme.emerald : SkyTheme.inkSecondary)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text("内核虚拟 HID")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(SkyTheme.inkPrimary)
                            Text("IOHID")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(SkyTheme.emerald.opacity(0.13)))
                                .foregroundStyle(SkyTheme.emerald)
                        }
                        Text(vm.vhidInputEnabled ? "运行中 · 原生内核硬件事件" : "已关闭")
                            .font(.system(size: 11))
                            .foregroundStyle(SkyTheme.inkSecondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Toggle("", isOn: Binding(
                        get: { vm.vhidInputEnabled },
                        set: { vm.setVHIDInputEnabled($0) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(SkyTheme.emerald)
                    .labelsHidden()
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 11)
            }
        }
    }

    private var mirrorSubtitle: String {
        if !vm.mirrorEnabled { return "已关闭" }
        if vm.protectedWindows > 0 {
            return "运行中 · 已保护 \(vm.protectedWindows) 个窗口"
        }
        return "已开启 · 自动发现防截屏窗口"
    }

    // MARK: - Minimal Footer (Copy Log + Compact Menu)

    private var footerBar: some View {
        HStack(spacing: 8) {
            Text(footerStatusText)
                .font(.system(size: 11))
                .foregroundStyle(SkyTheme.inkSecondary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if !vm.allReady && !vm.screenRecordingReady {
                Button(action: { vm.restartApp() }) {
                    Text("重启生效")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(SkyTheme.skyBlue)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(SkyTheme.skyBlue.opacity(0.10))
                        )
                }
                .buttonStyle(.plain)
            }

            Button(action: { vm.copyRecentLogs() }) {
                HStack(spacing: 4) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10.5, weight: .medium))
                    Text("复制日志")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(SkyTheme.inkSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.white)
                        .overlay(Capsule().strokeBorder(SkyTheme.cardBorder, lineWidth: 1))
                )
            }
            .buttonStyle(.plain)

            Menu {
                if !vm.allReady {
                    Button("刷新状态") { vm.manualRefresh() }
                    Divider()
                }
                Button("复制运行日志") { vm.copyRecentLogs() }
                Button("打开日志文件") { vm.openPrivateLog() }
                Divider()
                Button("一键卸载内核驱动…") { vm.requestUninstallVHID() }
                    .disabled(vm.isDriverBusy)
                Divider()
                Button("重启 SkyPro") { vm.restartApp() }
                Button("退出 SkyPro") { vm.quitApp() }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(SkyTheme.inkSecondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 2)
    }

    private var footerStatusText: String {
        if let toast = vm.toastMessage, !toast.isEmpty {
            return toast
        }
        return vm.allReady ? "运行正常" : "3 项就绪后自动解锁"
    }
}
