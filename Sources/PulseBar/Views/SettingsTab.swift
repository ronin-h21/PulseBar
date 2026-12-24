import SwiftUI

struct SettingsTab: View {
    @Bindable var vm: PulseViewModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var showBarHiderOptions = false

    var body: some View {
        VStack(spacing: 10) {
            // Card 1: Software Update, Version, Footprint & Diagnostics (prominent at top without scrolling)
            aboutAndDiagnosticsCard

            // Card 2: Modular Menu Bar Customization + Real-Time Preview
            menuBarCustomizerCard

            // Card 3: Minimal 2-Line Menu Bar Icon Hider (~58pt)
            menuBarHiderCard

            // Card 4: Proactive Health Alerts (Compact 2-Line Card)
            healthAlertsCard

            // Card 5: Unified System Authorization (Compact 2-Line Card, Zero Daemon)
            unifiedAuthCard

            // Card 6: General Settings (Pro View, Appearance, Polling, Login)
            systemPreferencesCard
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

    // MARK: - Card 3: Proactive Health Alerts (Compact 2-Line Card)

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

    // MARK: - Card 4: Unified System Authorization (Compact 2-Line Card)

    private var unifiedAuthCard: some View {
        let helper = vm.privilegedHelper
        let authorized = helper.isAuthorized

        return GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 7) {
                // Line 1: Shield icon + title + status pill + in-place morphing capsule action
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(authorized ? Color.green : Color.secondary)

                    Text("系统统一授权")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    StatusPill(
                        text: authorized ? "已授权 · 升级免重授" : "未授权",
                        color: authorized ? .green : .secondary
                    )

                    Spacer(minLength: 4)

                    unifiedAuthControl
                }

                // Line 2: Calm single-line explanation
                Text("一次授权后，合盖不休眠与系统开机项精简永久免弹窗（0 后台常驻）")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
            }
        }
    }

    @ViewBuilder
    private var unifiedAuthControl: some View {
        let helper = vm.privilegedHelper

        Group {
            if helper.isBusy {
                HStack(spacing: 4) {
                    MiniRingSpinner(tint: Color.accentColor)
                    Text("授权中")
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 8.5)
                .frame(height: 22)
                .background(Color.accentColor.opacity(0.14), in: Capsule())
            } else if helper.isAuthorized {
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                        helper.revokeAuthorization()
                    }
                } label: {
                    Text("撤销")
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background(Color.primary.opacity(0.065), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(TactileCardButtonStyle())
                .help("撤销系统统一授权，并恢复系统默认休眠策略")
            } else {
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                        helper.requestAuthorization()
                    }
                } label: {
                    Text("一键授权")
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(TactileCardButtonStyle())
                .help("仅授权一次，升级应用无需重新授权，0 后台常驻进程")
            }
        }
        .animation(.spring(response: 0.26, dampingFraction: 0.84), value: helper.isAuthorized)
        .animation(.spring(response: 0.26, dampingFraction: 0.84), value: helper.isBusy)
    }

    // MARK: - Card 5: General Settings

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

                    inPlaceUpdateControl

                    Button {
                        vm.copyDiagnosticsReport()
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "doc.on.clipboard")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("诊断")
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(Color.primary.opacity(0.065), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(TactileCardButtonStyle())
                    .help("复制脱敏系统诊断报告到剪贴板")
                }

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

    private var inPlaceUpdateControl: some View {
        HStack(spacing: 5) {
            switch vm.updater.state {
            case .idle:
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                        vm.updater.checkForUpdates(silent: false)
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("检查更新")
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8.5)
                    .frame(height: 22)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(TactileCardButtonStyle())

            case .checking:
                HStack(spacing: 4) {
                    MiniRingSpinner(tint: Color.accentColor)
                    Text("检查中")
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 8.5)
                .frame(height: 22)
                .background(Color.accentColor.opacity(0.14), in: Capsule())

            case .upToDate(let v):
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                        vm.updater.checkForUpdates(silent: false)
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                        Text("已是最新")
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(.green)
                    .padding(.horizontal, 8.5)
                    .frame(height: 22)
                    .background(Color.green.opacity(0.15), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(TactileCardButtonStyle())
                .help("当前已是最新版本 v\(v)，点击可重新检查")

                Button {
                    vm.updater.openReleasePage()
                } label: {
                    Image(systemName: "doc.text")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Color.primary.opacity(0.065), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(TactileCardButtonStyle())
                .help("查看更新日志")

            case .available(let version, _, _, _):
                Button {
                    vm.updater.openReleasePage()
                } label: {
                    Image(systemName: "doc.text")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Color.primary.opacity(0.065), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(TactileCardButtonStyle())
                .help("查看 v\(version) 更新日志")

                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                        vm.updater.installAvailableUpdate()
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("更新 v\(version)")
                            .font(.system(size: 10, weight: .semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .frame(height: 22)
                    .background(Color.green, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(TactileCardButtonStyle())
                .help("下载并校验 SHA-256，自动安装 v\(version) 并重启")

            case .installing(let stage):
                HStack(spacing: 4) {
                    MiniRingSpinner(tint: Color.accentColor)
                    Text(shortInstallStageLabel(stage))
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 8.5)
                .frame(height: 22)
                .background(Color.accentColor.opacity(0.16), in: Capsule())
                .help(stage)

            case .failed(let message):
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                        vm.updater.checkForUpdates(silent: false)
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9, weight: .semibold))
                        Text("重试")
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8.5)
                    .frame(height: 22)
                    .background(Color.orange.opacity(0.16), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(TactileCardButtonStyle())
                .help(message)
            }
        }
        .animation(.spring(response: 0.26, dampingFraction: 0.84), value: vm.updater.state)
    }

    private func shortInstallStageLabel(_ stage: String) -> String {
        if stage.contains("下载") { return "下载中" }
        if stage.contains("校验") { return "校验中" }
        if stage.contains("重启") { return "重启中" }
        return "安装中"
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

// MARK: - Pure SwiftUI Ring Spinner (Zero AppKit NSViewRepresentable, Crisp in Light/Dark & Previews)

private struct MiniRingSpinner: View {
    let tint: Color
    @State private var isSpinning = false

    var body: some View {
        Circle()
            .trim(from: 0.14, to: 0.86)
            .stroke(tint, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            .frame(width: 9.5, height: 9.5)
            .rotationEffect(.degrees(isSpinning ? 360 : 0))
            .animation(.linear(duration: 0.85).repeatForever(autoreverses: false), value: isSpinning)
            .onAppear { isSpinning = true }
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
