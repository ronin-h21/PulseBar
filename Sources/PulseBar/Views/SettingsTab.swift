import SwiftUI

struct SettingsTab: View {
    @Bindable var vm: PulseViewModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 10) {
            // Card 1: Modular Menu Bar Customization + Real-Time CoreText Retina Preview
            menuBarCustomizerCard

            // Card 2: Native Menu Bar Icon Hider
            menuBarHiderCard

            // Card 3: Zero-TCC Global Hotkeys
            globalHotkeysCard

            // Card 4: Appearance, Polling & Power Strategy
            systemPreferencesCard

            // Card 5: Device Profile + Resource Transparency + Diagnostics
            aboutAndDiagnosticsCard
        }
    }

    // MARK: - Card 1: Modular Menu Bar Customizer

    private var menuBarCustomizerCard: some View {
        GlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Label("菜单栏定制", systemImage: "menubar.rectangle")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    liveMenuBarPreviewPill
                }

                // Quick Preset Segmented Pill
                HStack(spacing: 4) {
                    ForEach(MenuBarDisplayStyle.allCases) { style in
                        let selected = vm.menuBarStyle == style
                        Button {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                vm.menuBarStyle = style
                            }
                        } label: {
                            Text(style.rawValue)
                                .font(.system(size: 10.8, weight: selected ? .semibold : .medium))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                        .fill(selected ? Color.accentColor.opacity(0.20) : Color.clear)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                        .strokeBorder(selected ? Color.accentColor.opacity(0.38) : Color.clear, lineWidth: 0.75)
                                )
                                .foregroundStyle(selected ? Color.accentColor : .secondary)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(
                    RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )

                // Free per-metric toggle chips (mix & match any subset!)
                VStack(alignment: .leading, spacing: 6) {
                    Text("自由勾选显示指标（点击即刻生效）")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)

                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 6),
                            GridItem(.flexible(), spacing: 6),
                            GridItem(.flexible(), spacing: 6)
                        ],
                        spacing: 6
                    ) {
                        metricToggleChip(title: "CPU", icon: "cpu", isOn: $vm.showCPUInMenuBar)
                        metricToggleChip(title: "内存", icon: "memorychip", isOn: $vm.showMemInMenuBar)
                        metricToggleChip(title: "GPU", icon: "square.grid.2x2", isOn: $vm.showGPUInMenuBar)
                        metricToggleChip(title: "温度", icon: "thermometer.medium", isOn: $vm.showTempInMenuBar)
                        metricToggleChip(title: "下载网速", icon: "arrow.down", isOn: $vm.showNetInMenuBar)
                        metricToggleChip(title: "电池电量", icon: "battery.75percent", isOn: $vm.showBatInMenuBar)
                    }
                }
            }
        }
    }

    private func metricToggleChip(title: String, icon: String, isOn: Binding<Bool>) -> some View {
        let active = isOn.wrappedValue && !vm.menuBarMinimalMode
        let isNetInMinimal = (title == "下载网速" && isOn.wrappedValue && vm.menuBarMinimalMode)
        let lit = active || isNetInMinimal

        return Button {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                isOn.wrappedValue.toggle()
            }
        } label: {
            HStack(spacing: 4.5) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.5, weight: lit ? .semibold : .medium))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(lit ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(lit ? Color.accentColor.opacity(0.36) : Color.primary.opacity(0.06), lineWidth: 0.75)
            )
            .foregroundStyle(lit ? Color.accentColor : .secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Card 2: Menu Bar Icon Hider

    private var menuBarHiderCard: some View {
        GlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Label("状态栏图标收纳", systemImage: "menubar.arrow.up.rectangle")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if vm.barHiderEnabled {
                        StatusPill(
                            text: vm.barHiderIsCollapsed ? "已收起" : "已展开",
                            color: vm.barHiderIsCollapsed ? Color.accentColor : Color.green
                        )
                    } else if vm.hasSystemNativeBarHider {
                        StatusPill(text: "协同原生 «»", color: .blue)
                    }
                    Spacer(minLength: 4)
                    PulseSwitch(isOn: $vm.barHiderEnabled)
                }

                if vm.hasSystemNativeBarHider {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.blue)
                        Text("macOS 27 原生「<<」仅折叠刘海溢出项；开启后可将「│」左侧图标主动推入收纳")
                            .font(.system(size: 9.8))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .fill(Color.blue.opacity(0.12))
                    )
                }

                if vm.barHiderEnabled {
                    HStack(spacing: 6) {
                        Image(systemName: "command")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        Text("按住 ⌘ 将要隐藏的图标拖到「│」左侧，点「›」一键收起")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .fill(Color.primary.opacity(0.045))
                    )

                    HStack(spacing: 8) {
                        Button {
                            vm.toggleBarHiderCollapsed()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: vm.barHiderIsCollapsed ? "chevron.left.circle.fill" : "chevron.right.circle.fill")
                                    .font(.system(size: 11))
                                Text(vm.barHiderIsCollapsed ? "展开隐藏图标" : "立即收起图标")
                                    .font(.system(size: 11, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .foregroundStyle(Color.accentColor)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            vm.resetBarHiderPositions()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 10.5, weight: .medium))
                                Text("重置分隔线")
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .foregroundStyle(.secondary)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    HStack {
                        Text("展开后自动收起")
                            .font(.system(size: 11.2))
                            .lineLimit(1)
                        Spacer()
                        HStack(spacing: 4) {
                            ForEach([0, 5, 10, 15], id: \.self) { sec in
                                let selected = vm.barHiderAutoCollapseSec == sec
                                let label = sec == 0 ? "不自动" : "\(sec)s"
                                Button {
                                    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                        vm.barHiderAutoCollapseSec = sec
                                    }
                                } label: {
                                    Text(label)
                                        .font(.system(size: 10.2, weight: selected ? .semibold : .medium))
                                        .monospacedDigit()
                                        .lineLimit(1)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3.5)
                                        .background(
                                            Capsule().fill(selected ? Color.accentColor.opacity(0.20) : Color.primary.opacity(0.06))
                                        )
                                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    settingSwitchRow(title: "启动时自动收起已隐藏图标", isOn: $vm.barHiderStartCollapsed)
                } else {
                    Text("开启后将在菜单栏添加极简「‹ / │」收纳分隔符，零后台开销隐藏多余图标")
                        .font(.system(size: 10.2))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    // MARK: - Card 3: Zero-TCC Global Hotkeys

    private var globalHotkeysCard: some View {
        GlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Label("全局快捷键", systemImage: "command.square")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    StatusPill(text: "零辅助功能权限", color: .blue)
                    Spacer(minLength: 4)
                    PulseSwitch(isOn: $vm.globalHotkeysEnabled)
                }

                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7)],
                    spacing: 6
                ) {
                    ForEach(GlobalHotkeyAction.allCases) { action in
                        HStack(spacing: 6) {
                            Image(systemName: action.icon)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(vm.globalHotkeysEnabled ? Color.accentColor : .secondary)
                                .frame(width: 14)
                            Text(action.title)
                                .font(.system(size: 10.3, weight: .medium))
                                .foregroundStyle(vm.globalHotkeysEnabled ? .primary : .secondary)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text(action.shortcutBadge)
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(vm.globalHotkeysEnabled ? .primary : .tertiary)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(Color.primary.opacity(0.075))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
                                )
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5.5)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(0.04))
                        )
                    }
                }
                .opacity(vm.globalHotkeysEnabled ? 1.0 : 0.55)
            }
        }
    }

    // MARK: - Card 4: Appearance, Polling & Power Saving

    private var systemPreferencesCard: some View {
        GlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Label("外观与省电策略", systemImage: "bolt.batteryblock")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                HStack {
                    Text("外观主题")
                        .font(.system(size: 11.3))
                    Spacer()
                    HStack(spacing: 4) {
                        ForEach(AppAppearanceMode.allCases) { mode in
                            let selected = vm.appearanceMode == mode
                            Button {
                                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                    vm.appearanceMode = mode
                                }
                            } label: {
                                Text(mode.rawValue)
                                    .font(.system(size: 10.3, weight: selected ? .semibold : .medium))
                                    .lineLimit(1)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3.5)
                                    .background(
                                        Capsule().fill(selected ? Color.accentColor.opacity(0.20) : Color.primary.opacity(0.06))
                                    )
                                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                HStack {
                    Text("刷新间隔")
                        .font(.system(size: 11.3))
                    Spacer()
                    HStack(spacing: 4) {
                        ForEach([2.0, 3.0, 5.0], id: \.self) { sec in
                            let selected = abs(vm.refreshInterval - sec) < 0.1
                            Button {
                                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                    vm.refreshInterval = sec
                                }
                            } label: {
                                Text("\(Int(sec))s")
                                    .font(.system(size: 10.3, weight: selected ? .semibold : .medium))
                                    .monospacedDigit()
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 3.5)
                                    .background(
                                        Capsule().fill(selected ? Color.accentColor.opacity(0.20) : Color.primary.opacity(0.06))
                                    )
                                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                settingSwitchRow(title: "息屏时自动暂停采集", isOn: $vm.pauseOnSleep)
                settingSwitchRow(
                    title: "登录 macOS 时自动启动",
                    isOn: Binding(
                        get: { vm.launchAtLogin },
                        set: { vm.setLaunchAtLogin($0) }
                    )
                )

                if vm.batteryLimit.isAuthorized {
                    HStack {
                        Text("电池充电上限已授权（/etc/sudoers.d）")
                            .font(.system(size: 10.8))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Button("撤销授权") {
                            vm.batteryLimit.revokeAuthorization()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.2, weight: .semibold))
                        .foregroundStyle(.red.opacity(0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.red.opacity(0.12), in: Capsule())
                    }
                }
            }
        }
    }

    // MARK: - Card 5: Device Profile + Resource Footprint + Diagnostics

    private var aboutAndDiagnosticsCard: some View {
        GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Image(systemName: "leaf.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.green)
                        .frame(width: 24, height: 24)
                        .background(Color.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))

                    VStack(alignment: .leading, spacing: 1) {
                        Text("PulseBar v\(AppUpdateController.currentVersion) · Liquid Glass")
                            .font(.system(size: 11.2, weight: .semibold))
                        Text(String(format: "自身占用 CPU %.1f%% · %@", vm.selfFootprint.cpuPercent, Formatters.bytes(vm.selfFootprint.memoryBytes)))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }

                    Spacer(minLength: 4)

                    Button {
                        vm.updater.checkForUpdates(silent: false)
                    } label: {
                        HStack(spacing: 3.5) {
                            if case .checking = vm.updater.state {
                                ProgressView().controlSize(.mini).frame(width: 10, height: 10)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            Text(vm.updater.isBusy ? "检查中" : "检查更新")
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.updater.isBusy)

                    Button {
                        vm.copyDiagnosticsReport()
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "doc.on.clipboard")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("诊断")
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                        .background(Color.primary.opacity(0.065), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("复制脱敏系统诊断报告到剪贴板")
                }

                updateStatusBanner

                settingSwitchRow(
                    title: "启动时自动检查更新（仅访问 GitHub Release）",
                    isOn: Binding(
                        get: { vm.updater.autoCheckOnLaunch },
                        set: { vm.updater.autoCheckOnLaunch = $0 }
                    )
                )

                Divider().opacity(0.28)

                HStack {
                    Text("\(vm.hardware.chipName) · \(vm.hardware.coreCount) 核 · \(Formatters.bytes(vm.hardware.totalMemoryBytes, decimals: 0))")
                        .lineLimit(1)
                    Spacer()
                    Text(vm.hardware.macOSVersion)
                        .lineLimit(1)
                }
                .font(.system(size: 10.2))
                .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var updateStatusBanner: some View {
        switch vm.updater.state {
        case .idle, .checking:
            EmptyView()
        case .upToDate(let v):
            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.green)
                Text("当前已是最新版本 v\(v)")
                    .font(.system(size: 10.2, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("Release 页") {
                    vm.updater.openReleasePage()
                }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5.5)
            .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .available(let version, _, _, _):
            HStack(spacing: 7) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 1) {
                    Text("发现新版本 v\(version)")
                        .font(.system(size: 10.8, weight: .semibold))
                        .lineLimit(1)
                    Text("SHA-256 校验 · 免弹窗原地更新")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button("日志") {
                    vm.updater.openReleasePage()
                }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.07), in: Capsule())

                Button {
                    vm.updater.installAvailableUpdate()
                } label: {
                    Text("一键更新")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.green, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6.5)
            .background(Color.green.opacity(0.13), in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .strokeBorder(Color.green.opacity(0.30), lineWidth: 0.7)
            )
        case .installing(let stage):
            HStack(spacing: 7) {
                ProgressView().controlSize(.mini).frame(width: 12, height: 12)
                Text(stage)
                    .font(.system(size: 10.3, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .failed(let message):
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("手动下载") {
                    vm.updater.openReleasePage()
                }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5.5)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private var liveMenuBarPreviewPill: some View {
        let img = MenuBarRenderer.render(
            config: vm.menuBarConfig,
            cpuPercent: vm.cpu.totalPercent,
            memPercent: vm.memory.pressurePercent,
            gpuPercent: vm.gpu.deviceUtilization,
            gpuAvailable: vm.gpu.available,
            tempC: vm.thermal.socPeakTempC,
            downBytesPerSec: vm.network.downloadBytesPerSec,
            hasBattery: vm.thermal.hasBattery,
            batteryPercent: vm.thermal.batteryPercent,
            isCharging: vm.thermal.isCharging
        )
        return Image(nsImage: img)
            .renderingMode(.template)
            .foregroundStyle(.primary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.6)
            )
    }

    private func settingSwitchRow(title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11.3))
                .lineLimit(1)
            Spacer()
            PulseSwitch(isOn: isOn)
        }
    }
}
