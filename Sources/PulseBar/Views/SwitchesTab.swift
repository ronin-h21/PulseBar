import SwiftUI

struct SwitchesTab: View {
    @Bindable var vm: PulseViewModel
    @State private var isEditingVisible = false

    private var sw: SwitchController { vm.switches }

    var body: some View {
        VStack(spacing: 10) {
            // Row 1: 3 Reversible Scene Cards
            scenesStrip

            // Row 2: Instant Utility Actions Strip
            quickUtilitiesStrip

            // Row 3: Battery Charge Limiter & Clamshell Sleep (shown on MacBooks with battery)
            if vm.thermal.hasBattery {
                batteryLimitCard
                clamshellSleepCard
            }

            // Row 4: Silent Clipboard Privacy Auto-Clear (Zero Content Reading, Zero Disk)
            clipboardPrivacyGuardCard

            // Row 5: Common System Switches
            switchesCard

            // Row 6: Paired Bluetooth Audio Quick Connect
            if !sw.bluetoothDevices.isEmpty {
                bluetoothCard
            }
        }
    }

    // MARK: - Scenes

    private var scenesStrip: some View {
        HStack(spacing: 8) {
            ForEach(ProSceneID.allCases) { scene in
                let isActive = sw.activeScene == scene
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                        sw.triggerScene(scene)
                    }
                } label: {
                    GlassCard(padding: 10, interactive: true) {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Image(systemName: scene.icon)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(isActive ? .white : scene.color)
                                    .frame(width: 24, height: 24)
                                    .background(
                                        isActive ? scene.color : scene.color.opacity(0.14),
                                        in: RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                    )
                                Spacer(minLength: 2)
                                if isActive {
                                    Text("运行中")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(scene.color)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(scene.color.opacity(0.16), in: Capsule())
                                        .lineLimit(1)
                                }
                            }
                            Text(scene.rawValue)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(scene.subtitle)
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(isActive ? scene.color.opacity(0.55) : Color.clear, lineWidth: 1.2)
                    )
                }
                .buttonStyle(TactileCardButtonStyle())
            }
        }
    }

    // MARK: - Instant Utility Strip (Lock / Screen Saver / Clear Clipboard)

    private var quickUtilitiesStrip: some View {
        HStack(spacing: 8) {
            utilityPill(title: "立即锁屏", icon: "lock.fill", color: Color(red: 0.28, green: 0.56, blue: 0.98)) {
                sw.lockScreen()
            }
            utilityPill(title: "启动屏保", icon: "sparkles.tv", color: Color(red: 0.62, green: 0.36, blue: 0.96)) {
                sw.startScreenSaver()
            }
            utilityPill(title: "清空剪贴板", icon: "eraser.fill", color: Color(red: 0.16, green: 0.74, blue: 0.62)) {
                vm.clipboardGuard.clearNow()
            }
        }
    }

    private func utilityPill(title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            GlassCard(padding: 8, interactive: true) {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(color)
                    Text(title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(TactileCardButtonStyle())
    }

    // MARK: - Battery Charge Limiter Card (Native PowerUI + Legacy SMC Fallback)

    private var batteryLimitCard: some View {
        let bl = vm.batteryLimit
        let accent = Color(red: 0.16, green: 0.78, blue: 0.45)
        let limitOptions = bl.availableLimits.isEmpty ? [80, 85, 90] : bl.availableLimits
        let pillText: String = {
            if bl.usesNativePowerUI {
                if bl.isSystemCalibrating { return "例行校准中" }
                return bl.statusLabel
            }
            if vm.showProMetrics && !bl.activeSMCKey.isEmpty {
                return "\(bl.statusLabel) · \(bl.activeSMCKey)"
            }
            return bl.statusLabel
        }()
        let pillColor: Color = {
            if bl.usesNativePowerUI {
                if !bl.isEnabled { return .secondary }
                if bl.isSystemCalibrating || bl.isTopUpActive { return .orange }
                return accent
            }
            return bl.isEnabled ? (bl.isAuthorized ? (bl.isTopUpActive ? .orange : accent) : .orange) : .secondary
        }()

        return GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.shield.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(bl.isEnabled ? .white : accent)
                        .frame(width: 24, height: 24)
                        .background(
                            bl.isEnabled ? accent : accent.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        )

                    Text("电池充电上限")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)

                    StatusPill(text: pillText, color: pillColor)

                    Spacer(minLength: 4)

                    if !bl.isHardwareUnsupported {
                        PulseSwitch(
                            isOn: Binding(
                                get: { bl.isEnabled },
                                set: { newVal in
                                    if bl.usesNativePowerUI {
                                        bl.isEnabled = newVal
                                    } else if newVal && !bl.isAuthorized {
                                        bl.requestAuthorization()
                                    } else {
                                        bl.isEnabled = newVal
                                    }
                                }
                            ),
                            tint: accent
                        )
                    }
                }

                if bl.isConflictingAppRunning && !bl.usesNativePowerUI {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.orange)
                        Text("检测到其他电池限制工具正在运行，建议先退出避免冲突")
                            .font(.system(size: 9.8))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                }

                if bl.usesNativePowerUI {
                    // Native macOS PowerUI: zero sudo, zero sailing delta, persists even after quitting app
                    HStack(spacing: 6) {
                        Text("上限")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        HStack(spacing: 4) {
                            ForEach(limitOptions, id: \.self) { pct in
                                let selected = (bl.chargeLimit == pct)
                                Button {
                                    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                        bl.chargeLimit = pct
                                    }
                                } label: {
                                    Text("\(pct)%")
                                        .font(.system(size: 10, weight: selected ? .semibold : .medium))
                                        .monospacedDigit()
                                        .lineLimit(1)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3.5)
                                        .background(
                                            Capsule().fill(selected ? accent.opacity(0.20) : Color.primary.opacity(0.06))
                                        )
                                        .foregroundStyle(selected ? accent : .secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Spacer(minLength: 4)

                        Button {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                bl.toggleTopUp()
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: bl.isTopUpActive ? "bolt.slash.fill" : "bolt.fill")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(bl.isTopUpActive ? "取消充满" : "临时充满")
                                    .font(.system(size: 10, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8.5)
                            .padding(.vertical, 4)
                            .background(
                                Capsule().fill(bl.isTopUpActive ? Color.orange.opacity(0.18) : Color.accentColor.opacity(0.15))
                            )
                            .foregroundStyle(bl.isTopUpActive ? .orange : Color.accentColor)
                        }
                        .buttonStyle(.plain)
                    }

                    HStack(spacing: 6) {
                        if bl.isSystemCalibrating {
                            StatusPill(text: "系统例行校准充满中", color: .orange, icon: "sparkles")
                        } else {
                            Text("系统原生保护 · 退出软件后依然生效")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if let powerMeta = batteryPowerHealthSummary {
                            Spacer(minLength: 4)
                            Text(powerMeta)
                                .font(.system(size: 9.8))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                } else if bl.isHardwareUnsupported {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text("当前机型暂不支持限充，可在系统设置中管理")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.9)
                            Spacer(minLength: 4)
                            Button {
                                bl.openSystemBatterySettings()
                            } label: {
                                HStack(spacing: 3.5) {
                                    Image(systemName: "gearshape.fill")
                                        .font(.system(size: 9.5, weight: .semibold))
                                    Text("打开系统电池")
                                        .font(.system(size: 10, weight: .semibold))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(Color.accentColor.opacity(0.18), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                        }
                        if let powerMeta = batteryPowerHealthSummary {
                            Text(powerMeta)
                                .font(.system(size: 9.8))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                    }
                } else if !bl.isAuthorized {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text("首次开启需授权电池控制权限")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Button {
                                bl.requestAuthorization()
                            } label: {
                                HStack(spacing: 4) {
                                    if bl.isBusyAuthorizing {
                                        ProgressView().controlSize(.mini).frame(width: 11, height: 11)
                                    } else {
                                        Image(systemName: "key.fill")
                                            .font(.system(size: 9.5, weight: .semibold))
                                    }
                                    Text("一键授权")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(accent.opacity(0.18), in: Capsule())
                                .foregroundStyle(accent)
                            }
                            .buttonStyle(.plain)
                            .disabled(bl.isBusyAuthorizing)
                        }
                        if let powerMeta = batteryPowerHealthSummary {
                            Text(powerMeta)
                                .font(.system(size: 9.8))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                    }
                } else {
                    // Legacy SMC path
                    HStack(spacing: 6) {
                        Text("上限")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        HStack(spacing: 4) {
                            ForEach(limitOptions, id: \.self) { pct in
                                let selected = (bl.chargeLimit == pct)
                                Button {
                                    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                        bl.chargeLimit = pct
                                    }
                                } label: {
                                    Text("\(pct)%")
                                        .font(.system(size: 10, weight: selected ? .semibold : .medium))
                                        .monospacedDigit()
                                        .lineLimit(1)
                                        .padding(.horizontal, 7.5)
                                        .padding(.vertical, 3.5)
                                        .background(
                                            Capsule().fill(selected ? accent.opacity(0.20) : Color.primary.opacity(0.06))
                                        )
                                        .foregroundStyle(selected ? accent : .secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Spacer(minLength: 4)

                        Button {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                bl.toggleTopUp()
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: bl.isTopUpActive ? "bolt.slash.fill" : "bolt.fill")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(bl.isTopUpActive ? "取消充满" : "临时充满")
                                    .font(.system(size: 10, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule().fill(bl.isTopUpActive ? Color.orange.opacity(0.18) : Color.accentColor.opacity(0.15))
                            )
                            .foregroundStyle(bl.isTopUpActive ? .orange : Color.accentColor)
                        }
                        .buttonStyle(.plain)
                    }

                    // Hysteresis band (plain copy: 回充缓冲)
                    HStack(spacing: 6) {
                        Text("回充缓冲")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text("低于 \(max(50, bl.chargeLimit - bl.sailingDelta))% 开始补电")
                            .font(.system(size: 9.8))
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        HStack(spacing: 4) {
                            ForEach([3, 5, 8], id: \.self) { delta in
                                let sel = (bl.sailingDelta == delta)
                                Button {
                                    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                        bl.sailingDelta = delta
                                    }
                                } label: {
                                    Text("-\(delta)%")
                                        .font(.system(size: 9.5, weight: sel ? .semibold : .medium))
                                        .monospacedDigit()
                                        .padding(.horizontal, 6.5)
                                        .padding(.vertical, 2.5)
                                        .background(
                                            Capsule().fill(sel ? accent.opacity(0.18) : Color.primary.opacity(0.055))
                                        )
                                        .foregroundStyle(sel ? accent : .secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if let powerMeta = batteryPowerHealthSummary {
                        Text(powerMeta)
                            .font(.system(size: 9.8))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    private var batteryPowerHealthSummary: String? {
        let t = vm.thermal
        let health = t.batteryHealthPercent
        if t.externalConnected && t.adapterWatts > 0 {
            if health > 0 {
                return "\(t.adapterWatts)W 供电 · 健康度 \(Int(health.rounded()))%"
            }
            return "\(t.adapterWatts)W 供电"
        }
        if health > 0 {
            return "\(t.externalConnected ? "已接电源" : "使用电池") · 健康度 \(Int(health.rounded()))%"
        }
        return nil
    }

    // MARK: - Clamshell Sleep Prevention Card (合盖不休眠 · 支架模式)

    private var clamshellSleepCard: some View {
        let cs = vm.clamshellSleep
        let accent = Color(red: 0.36, green: 0.42, blue: 0.96)
        let pillColor: Color = {
            if cs.isSleepDisabledActive { return accent }
            if cs.isEnabled || cs.externalSystemSleepDisabled { return .orange }
            return .secondary
        }()
        let iconTint: Color = cs.isSleepDisabledActive ? accent : (cs.isEnabled ? .orange : accent)

        return GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                // Line 1: Icon + title + status pill + switch
                HStack(spacing: 6) {
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(cs.isEnabled ? .white : accent)
                        .frame(width: 24, height: 24)
                        .background(
                            cs.isEnabled ? iconTint : accent.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        )

                    Text("合盖不休眠")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)

                    StatusPill(text: cs.effectiveStatusLabel, color: pillColor)

                    Spacer(minLength: 4)

                    PulseSwitch(
                        isOn: Binding(
                            get: { cs.isEnabled },
                            set: { newVal in
                                if newVal && !cs.isAuthorized {
                                    cs.requestAuthorization(enableAfter: true)
                                } else {
                                    cs.isEnabled = newVal
                                }
                            }
                        ),
                        tint: accent
                    )
                }

                // Line 2: Context-sensitive single row
                if !cs.isEnabled {
                    if cs.externalSystemSleepDisabled {
                        HStack(spacing: 5) {
                            Image(systemName: "info.circle.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.orange)
                            Text("检测到系统已手动关闭休眠")
                                .font(.system(size: 10))
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                        }
                    } else {
                        Text("无外接屏合盖稳跑服务，拔电自动恢复休眠防发热")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else if !cs.isAuthorized {
                    HStack(spacing: 8) {
                        Text("首次开启需一次系统授权")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Button {
                            cs.requestAuthorization(enableAfter: true)
                        } label: {
                            HStack(spacing: 4) {
                                if cs.isBusyAuthorizing {
                                    ProgressView().controlSize(.mini).frame(width: 11, height: 11)
                                } else {
                                    Image(systemName: "key.fill")
                                        .font(.system(size: 9.5, weight: .semibold))
                                }
                                Text("一键授权")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .background(accent.opacity(0.18), in: Capsule())
                            .foregroundStyle(accent)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(TactileCardButtonStyle())
                        .disabled(cs.isBusyAuthorizing)
                    }
                } else {
                    HStack(spacing: 5) {
                        HStack(spacing: 4) {
                            ForEach([ClamshellMode.acOnly, ClamshellMode.always], id: \.self) { mode in
                                let selected = (cs.mode == mode)
                                Button {
                                    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                        cs.mode = mode
                                    }
                                } label: {
                                    Text(mode.shortLabel)
                                        .font(.system(size: 9.8, weight: selected ? .semibold : .medium))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.horizontal, 8.5)
                                        .padding(.vertical, 3.5)
                                        .background(
                                            Capsule().fill(selected ? accent.opacity(0.20) : Color.primary.opacity(0.06))
                                        )
                                        .foregroundStyle(selected ? accent : .secondary)
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(TactileCardButtonStyle())
                            }
                        }

                        Spacer(minLength: 4)

                        Button {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                cs.keepOnQuit.toggle()
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: cs.keepOnQuit ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 9, weight: .semibold))
                                Text("退出保持")
                                    .font(.system(size: 9.8, weight: cs.keepOnQuit ? .semibold : .medium))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule().fill(cs.keepOnQuit ? accent.opacity(0.18) : Color.primary.opacity(0.06))
                            )
                            .foregroundStyle(cs.keepOnQuit ? accent : .secondary)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(TactileCardButtonStyle())
                        .help("勾选后退出 PulseBar 仍维持合盖不休眠")

                        Button {
                            cs.revokeAuthorization()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "xmark.shield")
                                    .font(.system(size: 9, weight: .semibold))
                                Text("撤销")
                                    .font(.system(size: 9.8, weight: .medium))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 3.5)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                            .foregroundStyle(.secondary)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(TactileCardButtonStyle())
                        .help("撤销合盖休眠授权并恢复默认")
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    // MARK: - Clipboard Privacy Guard Card (Silent Auto-Clear, Zero Content Reading)

    private var clipboardPrivacyGuardCard: some View {
        let cg = vm.clipboardGuard
        let accent = Color(red: 0.22, green: 0.56, blue: 0.96)

        return GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                // Line 1: Shield icon + title + status pill + switch
                HStack(spacing: 6) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(cg.isEnabled ? .white : accent)
                        .frame(width: 24, height: 24)
                        .background(
                            cg.isEnabled ? accent : accent.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        )

                    Text("剪贴板隐私保护")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)

                    StatusPill(
                        text: cg.isEnabled ? cg.retention.badgeLabel : "已关闭",
                        color: cg.isEnabled ? accent : .secondary
                    )

                    Spacer(minLength: 4)

                    PulseSwitch(
                        isOn: Binding(
                            get: { cg.isEnabled },
                            set: { cg.isEnabled = $0 }
                        ),
                        tint: accent
                    )
                }

                // Line 2: Retention pills + clear now button (when enabled) or concise plain description
                if cg.isEnabled {
                    HStack(spacing: 5) {
                        HStack(spacing: 3.5) {
                            ForEach(ClipboardRetention.allCases) { option in
                                let selected = (cg.retention == option)
                                Button {
                                    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                        cg.retention = option
                                    }
                                } label: {
                                    Text(shortRetentionLabel(option))
                                        .font(.system(size: 9.8, weight: selected ? .semibold : .medium))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3.5)
                                        .background(
                                            Capsule().fill(selected ? accent.opacity(0.20) : Color.primary.opacity(0.06))
                                        )
                                        .foregroundStyle(selected ? accent : .secondary)
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(TactileCardButtonStyle())
                            }
                        }

                        Spacer(minLength: 4)

                        Button {
                            cg.clearNow()
                        } label: {
                            Text("立即清空")
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1)
                                .padding(.horizontal, 9.5)
                                .padding(.vertical, 3.5)
                                .background(Color.primary.opacity(0.065), in: Capsule())
                                .foregroundStyle(.secondary)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(TactileCardButtonStyle())
                        .help("立即清空系统剪贴板")
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                } else {
                    Text("息屏或超时自动清空剪贴板，不记录任何复制内容")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func shortRetentionLabel(_ retention: ClipboardRetention) -> String {
        switch retention {
        case .min5: return "5分"
        case .min15: return "15分"
        case .hour1: return "1时"
        case .lockOnly: return "锁屏"
        }
    }

    // MARK: - Core System Switches Card

    private var switchesCard: some View {
        GlassCard(padding: 11) {
            VStack(spacing: 2) {
                HStack {
                    Label("常用开关", systemImage: "switch.2")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    if sw.activeSwitchCount > 0 {
                        StatusPill(text: "\(sw.activeSwitchCount) 项开启", color: Color(red: 0.16, green: 0.78, blue: 0.56))
                    }
                    Spacer()
                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                            isEditingVisible.toggle()
                        }
                    } label: {
                        Text(isEditingVisible ? "完成" : "自定义")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(isEditingVisible ? Color.accentColor : .secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule().fill(isEditingVisible ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.bottom, 6)

                if isEditingVisible {
                    ForEach(Array(SwitchID.allCases.enumerated()), id: \.element.id) { idx, id in
                        let visible = !sw.hiddenSwitches.contains(id)
                        HStack(spacing: 10) {
                            Image(systemName: id.icon)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(id.accentColor)
                                .frame(width: 24, height: 24)
                                .background(id.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                            Text(id.title)
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                            Spacer()
                            PulseSwitch(
                                isOn: Binding(
                                    get: { visible },
                                    set: { _ in sw.toggleSwitchVisibility(id) }
                                ),
                                tint: id.accentColor
                            )
                        }
                        .padding(.vertical, 4)

                        if idx < SwitchID.allCases.count - 1 {
                            Divider().opacity(0.28).padding(.leading, 34)
                        }
                    }
                } else {
                    ForEach(Array(sw.visibleSwitches.enumerated()), id: \.element.id) { idx, id in
                        switchRow(id)
                        if idx < sw.visibleSwitches.count - 1 {
                            Divider()
                                .opacity(0.30)
                                .padding(.leading, 36)
                        }
                    }
                }
            }
        }
    }

    private func switchRow(_ id: SwitchID) -> some View {
        let on = sw.isOn(id)
        let smartHint = (vm.isOllamaReachable || !vm.ollamaModels.isEmpty)
            ? "智能防休眠（会议 / AI 模型 / 高速下载时自动开启）"
            : "智能防休眠（会议或高速下载时自动开启）"

        return VStack(spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: id.icon)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(on ? .white : id.accentColor)
                    .frame(width: 26, height: 26)
                    .background(
                        on ? id.accentColor : id.accentColor.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(id.title)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                        if id == .keepAwake && on && sw.keepAwakeEndsAt != nil {
                            Text(sw.formattedCountdown())
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(id.accentColor)
                                .monospacedDigit()
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1)
                                .background(id.accentColor.opacity(0.15), in: Capsule())
                        } else if id == .keepAwake, let reason = sw.smartKeepAwakeReason {
                            Text("智能 · \(reason)")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(id.accentColor)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1)
                                .background(id.accentColor.opacity(0.15), in: Capsule())
                                .lineLimit(1)
                        }
                    }
                    Text(plainSubtitle(for: id))
                        .font(.system(size: 9.8))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                PulseSwitch(
                    isOn: Binding(
                        get: { sw.isOn(id) },
                        set: { sw.setSwitch(id, to: $0) }
                    ),
                    tint: id.accentColor
                )
            }
            .padding(.vertical, 4)

            // Keep Awake duration pills (shown smoothly when ON)
            if id == .keepAwake && on {
                HStack(spacing: 5) {
                    Text("定时")
                        .font(.system(size: 9.8, weight: .medium))
                        .foregroundStyle(.secondary)
                    ForEach(KeepAwakeDuration.allCases) { dur in
                        let selected = (sw.keepAwakeDuration == dur)
                        Button {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                sw.selectKeepAwakeDuration(dur)
                            }
                        } label: {
                            Text(dur.label)
                                .font(.system(size: 9.8, weight: selected ? .semibold : .medium))
                                .lineLimit(1)
                                .padding(.horizontal, 8.5)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule()
                                        .fill(selected ? id.accentColor.opacity(0.22) : Color.primary.opacity(0.06))
                                )
                                .foregroundStyle(selected ? id.accentColor : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                .padding(.leading, 36)
                .padding(.bottom, 2)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            // Smart Keep Awake
            if id == .keepAwake {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(sw.smartKeepAwakeEnabled ? id.accentColor : .secondary)
                    Text(smartHint)
                        .font(.system(size: 9.8))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                            sw.smartKeepAwakeEnabled.toggle()
                        }
                    } label: {
                        Text(sw.smartKeepAwakeEnabled ? "已开启" : "未开启")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(sw.smartKeepAwakeEnabled ? id.accentColor : .secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule().fill(sw.smartKeepAwakeEnabled ? id.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.leading, 36)
                .padding(.bottom, 4)
            }

            // Night Shift warmth slider (shown smoothly when ON)
            if id == .nightShift && on {
                HStack(spacing: 8) {
                    Image(systemName: "sun.min")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { sw.nightShiftStrength },
                            set: { sw.updateNightShiftStrength($0) }
                        ),
                        in: 0.1...1.0
                    )
                    .controlSize(.mini)
                    .tint(id.accentColor)
                    Image(systemName: "flame.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(id.accentColor)
                }
                .padding(.leading, 36)
                .padding(.trailing, 4)
                .padding(.bottom, 4)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func plainSubtitle(for id: SwitchID) -> String {
        switch id {
        case .keepAwake: return "防止息屏与自动休眠"
        case .nightShift: return "调暖屏幕色温，夜间更护眼"
        default: return id.subtitle
        }
    }

    // MARK: - Paired Bluetooth Audio Quick Connect

    private var bluetoothCard: some View {
        GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("蓝牙耳机与音频", systemImage: "headphones")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    let connectedCount = sw.bluetoothDevices.filter(\.isConnected).count
                    Text(connectedCount > 0 ? "\(connectedCount) 台已连接" : "点击即连")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(connectedCount > 0 ? .green : .secondary)
                }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    ForEach(sw.bluetoothDevices.prefix(6)) { dev in
                        let isBusy = sw.busyBluetoothID == dev.id
                        Button {
                            sw.toggleBluetooth(dev)
                        } label: {
                            HStack(spacing: 6) {
                                if isBusy {
                                    ProgressView().controlSize(.mini).frame(width: 12, height: 12)
                                } else {
                                    Circle()
                                        .fill(dev.isConnected ? Color.green : Color.secondary.opacity(0.35))
                                        .frame(width: 6.5, height: 6.5)
                                }
                                Text(dev.name)
                                    .font(.system(size: 10.5, weight: dev.isConnected ? .semibold : .medium))
                                    .foregroundStyle(dev.isConnected ? .primary : .secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6.5)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(dev.isConnected ? Color.green.opacity(0.14) : Color.primary.opacity(0.05))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(dev.isConnected ? Color.green.opacity(0.35) : Color.clear, lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(sw.busyBluetoothID != nil)
                    }
                }
            }
        }
    }
}
