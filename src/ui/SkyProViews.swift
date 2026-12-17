import AppKit
import SwiftUI

// MARK: - Bright Light-Mode Palette (Crisp & Cheerful even over dark terminals)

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
    static let coralRed      = Color(red: 0.90, green: 0.26, blue: 0.28)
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

// MARK: - Root SwiftUI Panel (Compact, Zero Empty Padding!)

struct SkyProRootView: View {
    @ObservedObject var vm: SkyProViewModel

    var body: some View {
        VStack(spacing: 12) {
            headerBar

            // STRICT GATE LOGIC:
            // Only reveal the 2 feature switches AFTER all 3 prerequisites are granted & ready!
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
        .padding(.bottom, 14)
        .frame(width: 368, height: vm.allReady ? 302 : 344, alignment: .top)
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
                    .frame(width: 38, height: 38)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: Color(red: 0.06, green: 0.16, blue: 0.40).opacity(0.18), radius: 5, x: 0, y: 2)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("SkyPro")
                        .font(.system(size: 16.5, weight: .bold))
                        .foregroundStyle(SkyTheme.inkPrimary)
                    Text("v0.0.1")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(SkyTheme.inkTertiary)
                }
                Text(vm.allReady ? "底层镜像 · 内核虚拟 HID" : "完成授权后自动开启功能开关")
                    .font(.system(size: 11.5))
                    .foregroundStyle(SkyTheme.inkSecondary)
            }

            Spacer()

            StatusPill(text: vm.allReady ? "已就绪" : "未就绪", ready: vm.allReady)
        }
    }

    // MARK: - State A: Setup Gate (NO feature switches exposed until all 3 pass)

    private var setupGateView: some View {
        VStack(spacing: 9) {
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

            HStack(spacing: 8) {
                Button(action: { vm.requestUninstallVHID() }) {
                    HStack(spacing: 4) {
                        Image(systemName: "trash")
                            .font(.system(size: 11, weight: .medium))
                        Text("一键卸载内核驱动")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(SkyTheme.inkSecondary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.white)
                            .overlay(Capsule().strokeBorder(SkyTheme.cardBorder, lineWidth: 1))
                    )
                }
                .buttonStyle(.plain)
                .disabled(vm.isDriverBusy)

                Spacer()

                Button(action: { vm.restartApp() }) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 10.5, weight: .medium))
                        Text("重启生效")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(SkyTheme.skyBlue)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(SkyTheme.skyBlue.opacity(0.10))
                            .overlay(Capsule().strokeBorder(SkyTheme.skyBlue.opacity(0.28), lineWidth: 1))
                    )
                }
                .buttonStyle(.plain)
                .help("勾选屏幕录制后点此重启即可生效")

                Button(action: { vm.manualRefresh() }) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .medium))
                        Text("刷新")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(SkyTheme.inkSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.white)
                            .overlay(Capsule().strokeBorder(SkyTheme.cardBorder, lineWidth: 1))
                    )
                }
                .buttonStyle(.plain)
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
                                .shadow(color: SkyTheme.skyBlue.opacity(0.28), radius: 4, x: 0, y: 2)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
    }

    // MARK: - State B: Unlocked Main Control Dashboard (only visible when all 3 ready)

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
                        Text(vhidSubtitle)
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

            HStack(spacing: 8) {
                quickActionButton(icon: "camera.viewfinder", title: "截屏预览", destructive: false) {
                    vm.takeScreenshotPreview()
                }
                quickActionButton(icon: "doc.on.clipboard", title: "Socket", destructive: false) {
                    vm.copyControlSocketPath()
                }
                quickActionButton(icon: "doc.text", title: "日志", destructive: false) {
                    vm.openPrivateLog()
                }
                quickActionButton(icon: "trash", title: "卸载驱动", destructive: true) {
                    vm.requestUninstallVHID()
                }
                .disabled(vm.isDriverBusy)
            }
        }
    }

    private func quickActionButton(
        icon: String,
        title: String,
        destructive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 13.5, weight: .medium))
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .foregroundStyle(destructive ? SkyTheme.coralRed : SkyTheme.inkPrimary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(destructive ? Color(red: 1.0, green: 0.95, blue: 0.95) : Color.white)
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(
                                destructive ? SkyTheme.coralRed.opacity(0.24) : SkyTheme.cardBorder,
                                lineWidth: 1
                            )
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private var mirrorSubtitle: String {
        if !vm.mirrorEnabled { return "已关闭" }
        if vm.protectedWindows > 0 {
            return "运行中 · 正镜像 \(vm.protectedWindows) 窗 · \(vm.capturedFrames) 帧"
        }
        return "已开启 · 自动扫描防截屏窗口"
    }

    private var vhidSubtitle: String {
        if !vm.vhidInputEnabled { return "已关闭" }
        if vm.vhidRelayCount > 0 {
            return "运行中 · 已转发 \(vm.vhidRelayCount) 次硬件事件"
        }
        return "原生内核硬件事件 · 零应用层改写"
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 8) {
            Text(footerStatusText)
                .font(.system(size: 11))
                .foregroundStyle(SkyTheme.inkSecondary)
                .lineLimit(1)

            Spacer()

            Menu {
                Button("截屏效果预览…") { vm.takeScreenshotPreview() }
                Button("复制随机控制 Socket 路径") { vm.copyControlSocketPath() }
                Divider()
                Button("重新安装 / 授权内核驱动…") { vm.installOrAuthorizeVHID() }
                Button("一键卸载内核驱动…") { vm.requestUninstallVHID() }
                Divider()
                Button("打开运行日志") { vm.openPrivateLog() }
                Button("查看内核 HID 文档") { vm.openGuide() }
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
        if !vm.allReady {
            return "3 项全部就绪后自动解锁保护开关"
        }
        return "镜像 \(vm.mirrorWindows) 窗 · HID \(vm.vhidRelayCount) 次"
    }
}
