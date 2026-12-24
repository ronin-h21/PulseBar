import SwiftUI
import AppKit

struct PopoverRootView: View {
    @Bindable var vm: PulseViewModel
    var useScrollView: Bool = true
    var initialShowNetworkDetails: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // CRITICAL PERF FIX: When the reused NSPopover is closed, render an empty placeholder
        // so background metric ticks perform ZERO SwiftUI view-graph diffs.
        if useScrollView && !vm.isPopoverOpen {
            Color.clear
                .frame(width: 448, height: 596)
        } else {
            let isDark = (vm.appearanceMode == .dark) || (vm.appearanceMode == .system && colorScheme == .dark)
            let backdropColor: Color = isDark
                ? Color(red: 0.09, green: 0.10, blue: 0.12).opacity(0.94)
                : Color(red: 0.95, green: 0.96, blue: 0.98).opacity(0.93)

            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    PopoverHeaderBar(vm: vm)
                        .padding(.horizontal, 14)
                        .padding(.top, 13)
                        .padding(.bottom, 9)

                    PopoverTabBar(vm: vm)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)

                    Divider()
                        .opacity(0.45)

                    if vm.selectedTab == .overview || !useScrollView {
                        tabContent
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    } else {
                        ScrollView(.vertical, showsIndicators: false) {
                            tabContent
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                        }
                    }

                    Divider()
                        .opacity(0.45)

                    PopoverFooterBar(vm: vm)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                }

                if let notice = vm.toast {
                    ToastBanner(notice: notice)
                        .padding(.bottom, 42)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .zIndex(10)
                }
            }
            .frame(width: 448, height: useScrollView ? 596 : nil)
            .frame(minHeight: 596, alignment: .top)
            .background(backdropColor)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isDark ? 0.22 : 0.75),
                                Color.white.opacity(isDark ? 0.06 : 0.25)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.9
                    )
            )
            .preferredColorScheme(vm.appearanceMode.swiftUIColorScheme)
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch vm.selectedTab {
        case .overview:
            OverviewTab(vm: vm, initialShowNetworkDetails: initialShowNetworkDetails)
        case .workloads:
            WorkloadsTab(vm: vm)
        case .switches:
            SwitchesTab(vm: vm)
        case .cleanup:
            CleanupTab(vm: vm)
        case .settings:
            SettingsTab(vm: vm)
        }
    }
}

// MARK: - Isolated Header Subview (prevents uptime / health ticks from invalidating active tabs)

private struct PopoverHeaderBar: View {
    let vm: PulseViewModel

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.25, green: 0.52, blue: 0.98), Color(red: 0.54, green: 0.36, blue: 0.96)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 28, height: 28)
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text("PulseBar")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                    StatusPill(text: vm.overallHealth.overallLabel, color: vm.overallHealth.color)
                    if vm.clamshellSleep.isSleepDisabledActive {
                        StatusPill(
                            text: "合盖稳跑",
                            color: Color(red: 0.36, green: 0.42, blue: 0.96),
                            icon: "laptopcomputer"
                        )
                        .help("合盖不休眠生效中")
                    }
                }
                Text("\(vm.hardware.chipName) · 已运行 \(Formatters.uptime(vm.uptime))")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if let latestVersion = vm.updater.availableVersion {
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                        vm.selectedTab = .settings
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text("v\(latestVersion)")
                            .font(.system(size: 10, weight: .semibold))
                            .monospacedDigit()
                    }
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(.green)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 4.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.green.opacity(0.15))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(Color.green.opacity(0.32), lineWidth: 0.7)
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(TactileCardButtonStyle())
                .help("发现新版本 v\(latestVersion)，点击前往设置一键更新")
            }

            if vm.barHiderEnabled {
                Button {
                    vm.toggleBarHiderCollapsed()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: vm.barHiderIsCollapsed ? "chevron.left" : "chevron.right")
                            .font(.system(size: 9.5, weight: .bold))
                        Text(vm.barHiderIsCollapsed ? "展开图标" : "收起图标")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(vm.barHiderIsCollapsed ? Color.accentColor : .secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(vm.barHiderIsCollapsed ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06))
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(TactileCardButtonStyle())
                .help(vm.barHiderIsCollapsed ? "展开被收纳的状态栏图标" : "收起「│」左侧的状态栏图标")
            }

            Button {
                vm.manualRefresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Color.primary.opacity(0.06), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(TactileCardButtonStyle())
            .help("立即刷新 (⌘R)")
            .keyboardShortcut("r", modifiers: .command)
        }
    }
}

// MARK: - Isolated Segmented Tab Bar

private struct PopoverTabBar: View {
    let vm: PulseViewModel

    var body: some View {
        HStack(spacing: 3) {
            ForEach(DashboardTab.allCases) { tab in
                let isSelected = vm.selectedTab == tab
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                        vm.selectedTab = tab
                    }
                } label: {
                    HStack(spacing: 4) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 10.5, weight: .semibold))
                            if tab == .settings && vm.updater.hasUpdateAvailable {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 5.5, height: 5.5)
                                    .offset(x: 3.5, y: -2.5)
                            }
                        }
                        Text(tab.rawValue)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                            .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                            .strokeBorder(
                                isSelected
                                    ? LinearGradient(
                                        colors: [Color.accentColor.opacity(0.45), Color.accentColor.opacity(0.18)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                    : LinearGradient(colors: [.clear, .clear], startPoint: .top, endPoint: .bottom),
                                lineWidth: 0.8
                            )
                    )
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.6)
        )
    }
}

// MARK: - Isolated Footer Subview (prevents selfFootprint ticks from invalidating active tabs)

private struct PopoverFooterBar: View {
    let vm: PulseViewModel

    var body: some View {
        HStack {
            HStack(spacing: 5) {
                Image(systemName: "leaf")
                    .font(.system(size: 10))
                    .foregroundStyle(.green)
                if vm.showProMetrics {
                    Text(String(format: "CPU %.1f%% · %@", vm.selfFootprint.cpuPercent, Formatters.bytes(vm.selfFootprint.memoryBytes)))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else {
                    Text("轻量运行 · \(Formatters.bytes(vm.selfFootprint.memoryBytes))")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            Spacer()

            Button("活动监视器") {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
            }
            .buttonStyle(.plain)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.secondary)

            Text("·")
                .foregroundStyle(.tertiary)

            Button("退出") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.secondary)
            .keyboardShortcut("q", modifiers: .command)
        }
    }
}
