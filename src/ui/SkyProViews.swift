import AppKit
import SwiftUI

// MARK: - Native macOS Vibrancy Wrapper

struct VisualEffectBlurView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blendingMode
        v.state = .active
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

// MARK: - Reusable Glass Components

private struct StatusPill: View {
    let text: String
    let ready: Bool

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(ready ? Color.green : Color.secondary.opacity(0.65))
                .frame(width: 6.5, height: 6.5)
                .shadow(color: ready ? Color.green.opacity(0.6) : .clear, radius: 3)
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(ready ? Color.green : Color.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4.5)
        .background(
            Capsule(style: .continuous)
                .fill(ready ? Color.green.opacity(0.14) : Color.primary.opacity(0.06))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(ready ? Color.green.opacity(0.32) : Color.primary.opacity(0.10), lineWidth: 0.8)
                )
        )
    }
}

private struct GlassCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.55))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.9)
                    )
            )
            .shadow(color: Color.black.opacity(0.06), radius: 6, x: 0, y: 2)
    }
}

// MARK: - Root SwiftUI Panel

struct SkyProRootView: View {
    @ObservedObject var vm: SkyProViewModel

    var body: some View {
        ZStack {
            VisualEffectBlurView(material: .popover, blendingMode: .behindWindow)
                .ignoresSafeArea()

            VStack(spacing: 14) {
                headerBar

                // STRICT GATE LOGIC:
                // Only show the 2 feature switches AFTER all 3 prerequisites are granted & ready!
                if vm.allReady {
                    unlockedDashboard
                        .transition(.opacity.combined(with: .scale(scale: 0.98)))
                } else {
                    setupGateView
                        .transition(.opacity.combined(with: .scale(scale: 0.98)))
                }

                footerBar
            }
            .padding(.top, 30)
            .padding(.horizontal, 18)
            .padding(.bottom, 14)
        }
        .frame(width: 376)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: vm.allReady)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 11) {
            if let appIcon = NSApp.applicationIconImage {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: Color.black.opacity(0.18), radius: 4, x: 0, y: 2)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("SkyPro")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.primary)
                    Text("v0.0.1")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                Text(vm.allReady ? "底层镜像 · 内核虚拟 HID" : "完成以下授权后自动启用功能")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            StatusPill(text: vm.allReady ? "已就绪" : "未就绪", ready: vm.allReady)
        }
    }

    // MARK: - State A: Setup Gate (NO switches exposed before all 3 items are ready)

    private var setupGateView: some View {
        VStack(spacing: 10) {
            GlassCard {
                VStack(spacing: 0) {
                    prerequisiteRow(
                        symbol: "rectangle.dashed.badge.record",
                        tint: .blue,
                        title: "屏幕录制",
                        subtitle: vm.screenRecordingReady ? "已就绪" : "未就绪 · 支持直接拖入设置列表",
                        ready: vm.screenRecordingReady,
                        buttonTitle: "去授权",
                        busy: false,
                        action: { vm.authorizeScreenRecording() }
                    )

                    Divider().padding(.horizontal, 14).opacity(0.5)

                    prerequisiteRow(
                        symbol: "hand.raised.fingers.spread.fill",
                        tint: .indigo,
                        title: "辅助功能",
                        subtitle: vm.accessibilityReady ? "已就绪" : "未就绪 · 支持直接拖入设置列表",
                        ready: vm.accessibilityReady,
                        buttonTitle: "去授权",
                        busy: false,
                        action: { vm.authorizeAccessibility() }
                    )

                    Divider().padding(.horizontal, 14).opacity(0.5)

                    prerequisiteRow(
                        symbol: "cpu.fill",
                        tint: .teal,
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
                    HStack(spacing: 5) {
                        Image(systemName: "trash")
                            .font(.system(size: 11, weight: .medium))
                        Text("一键卸载内核驱动")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                    )
                }
                .buttonStyle(.plain)
                .disabled(vm.isDriverBusy)

                Spacer()

                Button(action: { vm.refreshNow() }) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .medium))
                        Text("刷新状态")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.primary.opacity(0.05))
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
        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill((ready ? Color.green : tint).opacity(0.14))
                    .frame(width: 34, height: 34)
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(ready ? Color.green : tint)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(ready ? Color.green : .secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            if ready {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13.5))
                    Text("已就绪")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(Color.green)
            } else if busy {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 68)
            } else {
                Button(action: action) {
                    Text(buttonTitle)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.accentColor)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    // MARK: - State B: Unlocked Main Control Dashboard (only shown when all 3 items are ready)

    private var unlockedDashboard: some View {
        VStack(spacing: 10) {
            // Card 1: Window Mirroring
            GlassCard {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(vm.mirrorEnabled ? Color.blue.opacity(0.16) : Color.primary.opacity(0.06))
                            .frame(width: 38, height: 38)
                        Image(systemName: "rectangle.on.rectangle")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(vm.mirrorEnabled ? Color.blue : .secondary)
                    }

                    VStack(alignment: .leading, spacing: 2.5) {
                        Text("防截屏窗口镜像")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(mirrorSubtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Toggle("", isOn: Binding(
                        get: { vm.mirrorEnabled },
                        set: { vm.setMirrorEnabled($0) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(.blue)
                    .labelsHidden()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
            }

            // Card 2: Pure Kernel Virtual HID
            GlassCard {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(vm.vhidInputEnabled ? Color.teal.opacity(0.16) : Color.primary.opacity(0.06))
                            .frame(width: 38, height: 38)
                        Image(systemName: "cpu.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(vm.vhidInputEnabled ? Color.teal : .secondary)
                    }

                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 6) {
                            Text("内核虚拟 HID")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(.primary)
                            Text("IOHID")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.teal.opacity(0.15)))
                                .foregroundStyle(Color.teal)
                        }
                        Text(vhidSubtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Toggle("", isOn: Binding(
                        get: { vm.vhidInputEnabled },
                        set: { vm.setVHIDInputEnabled($0) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(.teal)
                    .labelsHidden()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
            }

            // Quick Action Strip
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
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(destructive ? Color.red.opacity(0.88) : .primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(destructive
                          ? Color.red.opacity(0.08)
                          : Color(nsColor: .controlBackgroundColor).opacity(0.55))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(
                                destructive ? Color.red.opacity(0.20) : Color.primary.opacity(0.07),
                                lineWidth: 0.8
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
                .foregroundStyle(.secondary)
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
                    .foregroundStyle(.secondary)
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
            return "全部 3 项就绪后自动解锁保护开关"
        }
        return "镜像 \(vm.mirrorWindows) 窗 · HID \(vm.vhidRelayCount) 次"
    }
}
