import SwiftUI

struct SettingsTab: View {
    @Bindable var vm: PulseViewModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var showBarHiderOptions = false

    var body: some View {
        VStack(spacing: 10) {
            // Card 1: Modular Menu Bar Customization + Real-Time Preview
            menuBarCustomizerCard

            // Card 2: Minimal 2-Line Menu Bar Icon Hider (~58pt)
            menuBarHiderCard

            // Card 3: Global Hotkeys
            globalHotkeysCard

            // Card 4: Proactive Health Alerts (Compact 2-Line Card)
            healthAlertsCard

            // Card 5: General Settings (Pro View, Appearance, Polling, Login)
            systemPreferencesCard

            // Card 6: Device Profile + Resource Footprint + Diagnostics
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

                // Free per-metric toggle chips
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
                        metricToggleChip(title: "显卡", icon: "square.grid.2x2", isOn: $vm.showGPUInMenuBar)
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

    // MARK: - Card 2: Minimal 2-Line Menu Bar Icon Hider (~58pt)

    private var menuBarHiderCard: some View {
        let autoCollapseLabel = vm.barHiderAutoCollapseSec == 0 ? "关" : "\(vm.barHiderAutoCollapseSec)s"

        return GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 6) {
                // Line 1: Title + optional compact collapse/expand pill + toggle
                HStack(spacing: 6) {
                    Label("状态栏图标收纳", systemImage: "menubar.arrow.up.rectangle")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if vm.barHiderEnabled {
                        Button {
                            vm.toggleBarHiderCollapsed()
                        } label: {
                            Text(vm.barHiderIsCollapsed ? "展开" : "收起")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 8.5)
                                .padding(.vertical, 3)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    PulseSwitch(isOn: $vm.barHiderEnabled)
                }

                // Line 2: Compact hint + inline auto-collapse menu & reset when enabled
                HStack(spacing: 5) {
                    Text("按住 ⌘ 拖到「│」左侧即可隐藏")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)

                    if vm.barHiderEnabled {
                        Spacer(minLength: 4)

                        Button {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                showBarHiderOptions.toggle()
                            }
                        } label: {
                            HStack(spacing: 2.5) {
                                Text("自动收起: \(autoCollapseLabel)")
                                Image(systemName: showBarHiderOptions ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 7.5, weight: .bold))
                            }
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(showBarHiderOptions ? Color.accentColor : .secondary)
                            .lineLimit(1)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Text("·")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)

                        Button("重置") {
                            vm.resetBarHiderPositions()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    }
                }

                // Pure SwiftUI expandable options row (hidden by default -> exact 2-line ~58pt layout)
                if vm.barHiderEnabled && showBarHiderOptions {
                    Divider().opacity(0.28)

                    HStack(spacing: 6) {
                        HStack(spacing: 3.5) {
                            ForEach([0, 5, 10, 15], id: \.self) { sec in
                                let selected = (vm.barHiderAutoCollapseSec == sec)
                                let label = sec == 0 ? "不自动" : "\(sec)s"
                                Button {
                                    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                        vm.barHiderAutoCollapseSec = sec
                                    }
                                } label: {
                                    Text(label)
                                        .font(.system(size: 9.8, weight: selected ? .semibold : .medium))
                                        .monospacedDigit()
                                        .lineLimit(1)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(
                                            Capsule().fill(selected ? Color.accentColor.opacity(0.20) : Color.primary.opacity(0.06))
                                        )
                                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Spacer(minLength: 4)

                        HStack(spacing: 5) {
                            Text("启动收起")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            PulseSwitch(isOn: $vm.barHiderStartCollapsed)
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    // MARK: - Card 3: Global Hotkeys

    private var globalHotkeysCard: some View {
        let allActions = Array(GlobalHotkeyAction.allCases)
        let pairedCount = (allActions.count / 2) * 2
        let pairedActions = Array(allActions.prefix(pairedCount))
        let trailingAction: GlobalHotkeyAction? = (allActions.count % 2 == 1) ? allActions.last : nil

        return GlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Label("全局快捷键", systemImage: "command.square")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    PulseSwitch(isOn: $vm.globalHotkeysEnabled)
                }

                VStack(spacing: 6) {
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7)],
                        spacing: 6
                    ) {
                        ForEach(pairedActions) { action in
                            hotkeyBadgeRow(action)
                        }
                    }

                    if let last = trailingAction {
                        hotkeyBadgeRow(last)
                    }
                }
                .opacity(vm.globalHotkeysEnabled ? 1.0 : 0.55)
            }
        }
    }

    private func hotkeyBadgeRow(_ action: GlobalHotkeyAction) -> some View {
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

    // MARK: - Card 4: Proactive Health Alerts (Compact 2-Line Card)

    private var healthAlertsCard: some View {
        let alerts = vm.healthAlerts

        return GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 7) {
                // Line 1: Bell icon + title + master switch
                HStack(spacing: 6) {
                    Label("主动健康轻提醒", systemImage: "bell.badge")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    PulseSwitch(
                        isOn: Binding(
                            get: { alerts.isEnabled },
                            set: { alerts.isEnabled = $0 }
                        )
                    )
                }

                // Line 2: 3 crisp toggle pills (when enabled) or calm description
                if alerts.isEnabled {
                    HStack(spacing: 6) {
                        healthAlertTogglePill(
                            title: "磁盘 <15G",
                            icon: "internaldrive",
                            isOn: Binding(
                                get: { alerts.lowDiskAlertEnabled },
                                set: { alerts.lowDiskAlertEnabled = $0 }
                            )
                        )
                        healthAlertTogglePill(
                            title: "机身过热",
                            icon: "thermometer.high",
                            isOn: Binding(
                                get: { alerts.highTempAlertEnabled },
                                set: { alerts.highTempAlertEnabled = $0 }
                            )
                        )
                        healthAlertTogglePill(
                            title: "内存吃紧",
                            icon: "memorychip",
                            isOn: Binding(
                                get: { alerts.highMemoryAlertEnabled },
                                set: { alerts.highMemoryAlertEnabled = $0 }
                            )
                        )
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                } else {
                    Text("仅在磁盘将满、持续过热或内存吃紧时轻提醒，带冷却防打扰")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func healthAlertTogglePill(title: String, icon: String, isOn: Binding<Bool>) -> some View {
        let active = isOn.wrappedValue
        return Button {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                isOn.wrappedValue.toggle()
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.2, weight: active ? .semibold : .medium))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5.5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(active ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        active ? Color.accentColor.opacity(0.36) : Color.primary.opacity(0.06),
                        lineWidth: 0.75
                    )
            )
            .foregroundStyle(active ? Color.accentColor : .secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(TactileCardButtonStyle())
    }

    // MARK: - Card 4: General Settings

    private var systemPreferencesCard: some View {
        GlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Label("通用设置", systemImage: "gearshape.2")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                settingSwitchRow(title: "专业视图（显示底层技术指标）", isOn: $vm.showProMetrics)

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

                if !vm.batteryLimit.usesNativePowerUI && vm.batteryLimit.isAuthorized {
                    HStack {
                        Text("电池保护权限已开启")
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

    // MARK: - Card 5: Device Profile + Isolated Resource Footprint + Diagnostics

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
                        Text("PulseBar v\(AppUpdateController.currentVersion)")
                            .font(.system(size: 11.2, weight: .semibold))
                        SettingsFootprintLine(vm: vm)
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
                    title: "启动时自动检查更新",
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
                Button("更新日志") {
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
                    Text("校验通过，点击即可自动更新")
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
        // Render with representative values so SettingsTab only redraws when menuBarConfig changes (0 CPU churn per tick)
        let img = MenuBarRenderer.render(
            config: vm.menuBarConfig,
            cpuPercent: 18,
            memPercent: 34,
            gpuPercent: 24,
            gpuAvailable: true,
            tempC: 52,
            downBytesPerSec: 1_850_000,
            hasBattery: true,
            batteryPercent: 80,
            isCharging: false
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

// MARK: - Isolated Footprint Subview (prevents SettingsTab.body & liveMenuBarPreviewPill from redrawing every tick)

private struct SettingsFootprintLine: View {
    let vm: PulseViewModel

    var body: some View {
        if vm.showProMetrics {
            Text(String(format: "自身占用 CPU %.1f%% · %@", vm.selfFootprint.cpuPercent, Formatters.bytes(vm.selfFootprint.memoryBytes)))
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
}
