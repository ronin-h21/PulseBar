import SwiftUI

struct OverviewTab: View {
    let vm: PulseViewModel
    @State private var showNetworkDetails: Bool
    @State private var copiedIPKind: String? = nil
    @State private var copiedResetTask: Task<Void, Never>? = nil
    @Environment(\.colorScheme) private var colorScheme

    init(vm: PulseViewModel, initialShowNetworkDetails: Bool = false) {
        self.vm = vm
        self._showNetworkDetails = State(initialValue: initialShowNetworkDetails)
    }

    private let cpuTint = Color(red: 0.31, green: 0.56, blue: 0.97)
    private let gpuTint = Color(red: 0.75, green: 0.35, blue: 0.95)
    private let netDownTint = Color(red: 0.20, green: 0.68, blue: 0.90)
    private let netUpTint = Color(red: 0.20, green: 0.80, blue: 0.62)

    // Strict single-screen 440pt content budget (+ 24pt outer vertical padding = 464pt <= 470pt viewport)
    var body: some View {
        ZStack {
            VStack(spacing: 10) {
                // Row 1: Health Headline + One-Click Optimize (68pt)
                healthHeadlineCard
                    .frame(height: 68)

                // Row 2: CPU & Memory (138pt)
                HStack(spacing: 10) {
                    Button {
                        vm.processSortMode = .cpu
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            vm.selectedTab = .workloads
                        }
                    } label: {
                        cpuCard
                    }
                    .buttonStyle(TactileCardButtonStyle())

                    Button {
                        vm.processSortMode = .memory
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            vm.selectedTab = .workloads
                        }
                    } label: {
                        memoryCard
                    }
                    .buttonStyle(TactileCardButtonStyle())
                }
                .frame(height: 138)

                // Row 3: GPU & Thermal/Battery (124pt)
                HStack(spacing: 10) {
                    Button {
                        vm.processSortMode = .memory
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            vm.selectedTab = .workloads
                        }
                    } label: {
                        gpuCard
                    }
                    .buttonStyle(TactileCardButtonStyle())

                    thermalPowerCard
                }
                .frame(height: 124)

                // Row 4: Network (3D card flip) & Disk (80pt)
                networkAndDiskRow
                    .frame(height: 80)
            }

            if let result = vm.quickOptimizeResult {
                quickOptimizeOverlay(result)
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .bottom)
                                .combined(with: .scale(scale: 0.96))
                                .combined(with: .opacity),
                            removal: .move(edge: .bottom)
                                .combined(with: .opacity)
                        )
                    )
                    .zIndex(5)
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: vm.quickOptimizeResult != nil)
        .frame(height: 440, alignment: .top)
    }

    // MARK: - Row 1: Health Headline & Quick Optimize (68pt)

    private var healthHeadlineCard: some View {
        let headline = vm.overviewHeadline

        return GlassCard(padding: 11) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(headline.color)
                            .frame(width: 7, height: 7)
                        Text(headline.statusText)
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }

                    Text(headline.detailText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                Button {
                    vm.runQuickOptimize()
                } label: {
                    HStack(spacing: 4.5) {
                        if vm.isOptimizing {
                            ProgressView()
                                .controlSize(.mini)
                                .frame(width: 11, height: 11)
                            Text("优化中")
                                .font(.system(size: 11, weight: .semibold))
                        } else {
                            Image(systemName: headline.isUrgent ? "bolt.fill" : "sparkles")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(headline.actionTitle)
                                .font(.system(size: 11, weight: .semibold))
                        }
                    }
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        Group {
                            if headline.isUrgent {
                                Capsule().fill(
                                    LinearGradient(
                                        colors: [Color.accentColor, Color.accentColor.opacity(0.82)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                            } else {
                                Capsule().fill(Color.accentColor.opacity(0.16))
                            }
                        }
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                headline.isUrgent ? Color.white.opacity(0.18) : Color.accentColor.opacity(0.28),
                                lineWidth: 0.7
                            )
                    )
                    .foregroundStyle(headline.isUrgent ? Color.white : Color.accentColor)
                    .contentShape(Capsule())
                }
                .buttonStyle(TactileCardButtonStyle())
                .disabled(vm.isOptimizing)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    // MARK: - Row 2 Left: CPU Card (138pt)

    private var cpuCard: some View {
        let idlePercent = max(0, Int((100.0 - vm.cpu.totalPercent).rounded()))

        return GlassCard(padding: 11, interactive: true) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "cpu")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(cpuTint)
                    Text("CPU")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if vm.showProMetrics {
                        Text(String(format: "负载 %.2f", vm.cpu.loadAverage1m))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .monospacedDigit()
                    } else {
                        Text("\(vm.hardware.coreCount)核")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .monospacedDigit()
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(String(format: vm.showProMetrics ? "%.1f" : "%.0f", vm.cpu.totalPercent))
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                    Text("%")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    StatusPill(text: vm.cpu.health.loadLabel, color: vm.cpu.health.color)
                }

                SparklineChart(points: vm.cpuHistory, tint: cpuTint, maxValue: 100, maxPoints: vm.maxHistory, height: 26)

                PerCoreBars(coreUsages: vm.cpu.perCoreUsage, fallbackCount: vm.hardware.coreCount, tint: cpuTint, height: 13)

                HStack(spacing: 4) {
                    if vm.showProMetrics {
                        Text(String(format: "用户 %.0f%%", vm.cpu.userPercent))
                        Text("·").foregroundStyle(.tertiary)
                        Text(String(format: "系统 %.0f%%", vm.cpu.systemPercent))
                        Spacer(minLength: 2)
                        Text("\(vm.hardware.coreCount)核")
                    } else {
                        Text("空闲 \(idlePercent)%")
                        Spacer(minLength: 2)
                        Text("查看占用 ›")
                            .foregroundStyle(.tertiary)
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .monospacedDigit()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Row 2 Right: Memory Card (138pt)

    private var memoryCard: some View {
        let memColor = vm.memory.health.color
        let total = max(1.0, Double(vm.memory.totalBytes))
        let appMem = vm.memory.usedBytes > (vm.memory.wiredBytes + vm.memory.compressedBytes)
            ? vm.memory.usedBytes - vm.memory.wiredBytes - vm.memory.compressedBytes
            : 0
        let highSwap = vm.memory.swapUsedBytes > 512 * 1024 * 1024
        let displayPercent = vm.showProMetrics ? vm.memory.pressurePercent : vm.memory.usedPercent

        return GlassCard(padding: 11, interactive: true) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "memorychip")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(memColor)
                    Text(vm.showProMetrics ? "内存压力" : "内存")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if vm.showProMetrics {
                        Text(vm.memory.swapUsedBytes > 0 ? "Swap \(compactBinarySize(vm.memory.swapUsedBytes))" : "0 Swap")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(highSwap ? Color.orange : Color.secondary)
                            .lineLimit(1)
                            .monospacedDigit()
                    } else if highSwap {
                        Text("虚拟内存 \(compactBinarySize(vm.memory.swapUsedBytes))")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                            .monospacedDigit()
                    } else {
                        Text("余 \(compactBinarySize(vm.memory.availableBytes))")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .monospacedDigit()
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(String(format: "%.0f", displayPercent))
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                    Text("%")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    StatusPill(text: vm.memory.health.memoryLabel, color: memColor)
                }

                SparklineChart(points: vm.memoryHistory, tint: memColor, maxValue: 100, maxPoints: vm.maxHistory, height: 26)

                SegmentedBar(segments: [
                    .init(id: "wired", fraction: Double(vm.memory.wiredBytes) / total, color: Color.orange.opacity(0.85)),
                    .init(id: "compressed", fraction: Double(vm.memory.compressedBytes) / total, color: Color.purple.opacity(0.85)),
                    .init(id: "app", fraction: Double(appMem) / total, color: memColor)
                ], height: 6)
                .frame(height: 13, alignment: .center)

                HStack(spacing: 4) {
                    Text("已用 \(compactBinarySize(vm.memory.usedBytes))")
                    Spacer(minLength: 4)
                    Text("共 \(compactBinarySize(vm.memory.totalBytes, decimals: 0))")
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .monospacedDigit()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Row 3 Left: GPU Card (124pt)

    private var gpuCard: some View {
        GlassCard(padding: 11, interactive: true) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(gpuTint)
                    Text(vm.showProMetrics ? "GPU" : "显卡")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if vm.showProMetrics && vm.gpu.allocatedVRAMBytes > 0 {
                        Text("显存 \(compactBinarySize(vm.gpu.allocatedVRAMBytes))")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(gpuTint)
                            .lineLimit(1)
                            .monospacedDigit()
                    } else if !vm.showProMetrics && vm.totalOllamaVRAMBytes > 0 {
                        Text("AI \(compactBinarySize(vm.totalOllamaVRAMBytes))")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.purple)
                            .lineLimit(1)
                            .monospacedDigit()
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(String(format: "%.0f", vm.gpu.deviceUtilization))
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                    Text("%")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    StatusPill(text: vm.gpu.health.loadLabel, color: vm.gpu.health.color)
                }

                SparklineChart(points: vm.gpuHistory, tint: gpuTint, maxValue: 100, maxPoints: vm.maxHistory, height: 28)

                HStack(spacing: 4) {
                    if vm.showProMetrics {
                        Text(String(format: "渲染 %.0f%%", vm.gpu.rendererUtilization))
                        Spacer(minLength: 4)
                        Text("活跃 \(compactBinarySize(vm.gpu.inUseVRAMBytes, decimals: 0))")
                    } else if vm.totalOllamaVRAMBytes > 0 {
                        Text("AI 模型占 \(compactBinarySize(vm.totalOllamaVRAMBytes))")
                            .foregroundStyle(.purple)
                        Spacer(minLength: 4)
                        Text("管理 ›")
                            .foregroundStyle(.tertiary)
                    } else {
                        Text("图形负载\(vm.gpu.health.loadLabel)")
                        Spacer(minLength: 4)
                        Text("查看 ›")
                            .foregroundStyle(.tertiary)
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .monospacedDigit()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Row 3 Right: Thermal & Battery Card (124pt)

    private var thermalPowerCard: some View {
        let tempColor = vm.thermal.thermalHealth.color
        let bl = vm.batteryLimit
        let showBatteryLimitBadge = bl.isEnabled && (bl.usesNativePowerUI || bl.isAuthorized)

        return GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "thermometer.medium")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(tempColor)
                    Text(vm.showProMetrics ? "温控功耗" : (vm.thermal.hasBattery ? "温度与电池" : "温度与散热"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if vm.showProMetrics, let watts = vm.thermal.systemPowerWatts {
                        Text(String(format: "%.1fW", watts))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                            .monospacedDigit()
                    } else if vm.thermal.adapterWatts > 0 && vm.thermal.externalConnected {
                        Text("\(vm.thermal.adapterWatts)W 供电")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    if vm.thermal.socPeakTempC > 0 {
                        Text(String(format: "%.1f", vm.thermal.socPeakTempC))
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                        Text("°C")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("--")
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                    }
                    Spacer(minLength: 4)
                    if vm.showProMetrics && !vm.thermal.fanRPMs.isEmpty {
                        let rpm = vm.thermal.maxFanRPM
                        StatusPill(
                            text: rpm == 0 ? "静音" : "\(rpm)",
                            color: rpm == 0 ? .secondary : .cyan,
                            icon: "fan"
                        )
                    } else {
                        StatusPill(text: vm.thermal.thermalHealth.tempLabel, color: tempColor)
                    }
                }

                if vm.thermal.hasBattery {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Image(systemName: batteryIconName)
                                .font(.system(size: 10))
                                .foregroundStyle(vm.thermal.isCharging ? .green : .primary)
                            Text("电池 \(vm.thermal.batteryPercent)%")
                                .font(.system(size: 10.5, weight: .semibold))
                                .monospacedDigit()
                            if !showBatteryLimitBadge {
                                Text("· \(batteryStatusLabel)")
                                    .font(.system(size: 9.8))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            if showBatteryLimitBadge {
                                let badgeText: String = bl.isSystemCalibrating
                                    ? "校准中"
                                    : (bl.isTopUpActive ? "满充中" : "限\(bl.chargeLimit)%")
                                let badgeColor: Color = (bl.isSystemCalibrating || bl.isTopUpActive) ? .orange : .green
                                Text(badgeText)
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(badgeColor)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(badgeColor.opacity(0.14), in: Capsule())
                                    .lineLimit(1)
                            }
                        }

                        SegmentedBar(segments: [
                            .init(
                                id: "battery",
                                fraction: Double(vm.thermal.batteryPercent) / 100.0,
                                color: vm.thermal.isCharging ? .green : Color(red: 0.25, green: 0.78, blue: 0.45)
                            )
                        ], height: 5)
                    }

                    HStack(spacing: 4) {
                        Text(String(format: "健康 %.0f%%", vm.thermal.batteryHealthPercent))
                        Spacer(minLength: 4)
                        Text("\(vm.thermal.cycleCount)次循环")
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .monospacedDigit()
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Image(systemName: "desktopcomputer")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                            Text("交流供电")
                                .font(.system(size: 10.5, weight: .semibold))
                            Spacer(minLength: 0)
                            if vm.showProMetrics && vm.thermal.sensorCount > 0 {
                                Text("\(vm.thermal.sensorCount) 路传感器")
                                    .font(.system(size: 9.8))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }

                        SegmentedBar(segments: [
                            .init(
                                id: "temp",
                                fraction: min(1.0, max(0.06, vm.thermal.socPeakTempC / 100.0)),
                                color: tempColor
                            )
                        ], height: 5)
                    }

                    HStack(spacing: 4) {
                        if vm.thermal.socAvgTempC > 0 {
                            Text(String(format: "均温 %.1f°C", vm.thermal.socAvgTempC))
                        } else {
                            Text("散热正常")
                        }
                        Spacer(minLength: 4)
                        Text(vm.thermal.fanRPMs.isEmpty ? "静音运行" : "\(vm.thermal.fanRPMs.count) 把风扇")
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .monospacedDigit()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity)
    }

    private var batteryIconName: String {
        if vm.thermal.isCharging { return "battery.100percent.bolt" }
        if vm.thermal.externalConnected { return "bolt.fill" }
        if vm.thermal.batteryPercent >= 75 { return "battery.100percent" }
        if vm.thermal.batteryPercent >= 50 { return "battery.75percent" }
        if vm.thermal.batteryPercent >= 25 { return "battery.50percent" }
        return "battery.25percent"
    }

    private var batteryStatusLabel: String {
        if vm.thermal.isCharging {
            return vm.showProMetrics ? String(format: "充电 %.0fW", abs(vm.thermal.batteryPowerWatts)) : "充电中"
        } else if vm.thermal.externalConnected {
            return "已接电源"
        } else {
            return vm.showProMetrics ? String(format: "放电 %.1fW", abs(vm.thermal.batteryPowerWatts)) : "使用电池"
        }
    }

    // MARK: - Row 4: Network (3D Physical Card Flip) & Disk (80pt)

    private var networkAndDiskRow: some View {
        HStack(spacing: 10) {
            // Left: 3D Flippable Network Card
            ZStack {
                networkFrontCard
                    .opacity(showNetworkDetails ? 0 : 1)
                    .allowsHitTesting(!showNetworkDetails)

                networkBackCard
                    .rotation3DEffect(.degrees(180), axis: (x: 0, y: 1, z: 0))
                    .opacity(showNetworkDetails ? 1 : 0)
                    .allowsHitTesting(showNetworkDetails)
            }
            .rotation3DEffect(
                .degrees(showNetworkDetails ? 180 : 0),
                axis: (x: 0, y: 1, z: 0),
                perspective: 0.45
            )
            .animation(.spring(response: 0.36, dampingFraction: 0.82), value: showNetworkDetails)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Right: Disk Card (clickable -> Cleanup tab)
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                    vm.selectedTab = .cleanup
                }
            } label: {
                GlassCard(padding: 10, interactive: true) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 4) {
                            Image(systemName: "internaldrive")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.blue)
                            Text("磁盘空间")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text(String(format: "%.0f%%", vm.disk.usedPercent))
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                        }

                        SegmentedBar(segments: [
                            .init(id: "disk", fraction: vm.disk.usedPercent / 100.0, color: vm.disk.usedPercent > 85 ? .orange : .blue)
                        ], height: 6)

                        HStack(spacing: 4) {
                            Text("可用 \(compactDecimalSize(vm.disk.availableBytes))")
                                .font(.system(size: 10.2, weight: .medium))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 2)
                            Text("共 \(compactDecimalSize(vm.disk.totalBytes))")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        .monospacedDigit()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
            }
            .buttonStyle(TactileCardButtonStyle())
            .frame(width: 156)
        }
    }

    private var networkFrontCard: some View {
        GlassCard(padding: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "network")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(netDownTint)
                    Text(vm.showProMetrics ? "网络 (\(vm.network.primaryInterface))" : "网络")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Button {
                        showNetworkDetails = true
                        vm.runNetworkQuickCheck()
                    } label: {
                        HStack(spacing: 3.5) {
                            if vm.network.isProxyActive {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 5, height: 5)
                            } else {
                                Image(systemName: "waveform.path.ecg")
                                    .font(.system(size: 8.5, weight: .semibold))
                            }
                            Text("体检")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(TactileCardButtonStyle())
                    .help("1 秒检测 Wi-Fi 信号、代理与外网延迟")
                }

                HStack(alignment: .center, spacing: 7) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(netDownTint)
                            Text(Formatters.speed(vm.network.downloadBytesPerSec))
                                .font(.system(size: 10.6, weight: .semibold))
                                .lineLimit(1)
                                .monospacedDigit()
                        }
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(netUpTint)
                            Text(Formatters.speed(vm.network.uploadBytesPerSec))
                                .font(.system(size: 10.2, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .monospacedDigit()
                        }
                    }
                    .frame(width: 74, alignment: .leading)

                    SparklineChart(points: vm.netDownHistory, tint: netDownTint, maxValue: 200, maxPoints: vm.maxHistory, height: 26)
                }
                .frame(height: 36, alignment: .center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }

    private var networkBackCard: some View {
        let localIP = vm.networkDiagnosticReport?.localIPv4 ?? vm.localIPv4
        let tailscaleIP = vm.networkDiagnosticReport?.tailscaleIPv4 ?? vm.tailscaleIPv4
        let hasIPs = (localIP != nil) || (tailscaleIP != nil)

        return GlassCard(padding: 8) {
            VStack(alignment: .leading, spacing: hasIPs ? 4 : 8) {
                // Line 1: 1-Second Network Check verdict
                HStack(spacing: 5) {
                    if vm.isCheckingNetwork {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 10, height: 10)
                        Text("正在体检信号与外网延迟...")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if let report = vm.networkHealthReport {
                        Circle()
                            .fill(report.health.color)
                            .frame(width: 6, height: 6)
                        Text(report.verdictDetail)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.86)
                            .help("\(report.verdictTitle) · \(report.verdictDetail)")
                    } else {
                        Circle()
                            .fill(Color.secondary.opacity(0.45))
                            .frame(width: 6, height: 6)
                        Text("点击重测检查 Wi-Fi 与外网状态")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .frame(height: 15, alignment: .leading)

                // Line 2: 1-Click Copy LAN IP & Tailscale IP pills
                if hasIPs {
                    HStack(spacing: 4) {
                        if let ip = localIP {
                            ipCopyPill(
                                kind: "lan",
                                prefix: "内网",
                                ip: ip,
                                tint: netDownTint,
                                copyLabel: "内网 IP"
                            )
                        }
                        if let tsIP = tailscaleIP {
                            ipCopyPill(
                                kind: "tailscale",
                                prefix: "Tailscale",
                                ip: tsIP,
                                tint: Color(red: 0.44, green: 0.48, blue: 0.96),
                                copyLabel: "Tailscale IP"
                            )
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(height: 18, alignment: .leading)
                }

                // Line 3: Compact pill actions
                HStack(spacing: 5) {
                    networkActionPill("刷新网络", tint: nil) {
                        vm.flushDNS()
                    }
                    .help("刷新系统 DNS 缓存")

                    networkActionPill("重测", tint: Color.accentColor) {
                        vm.runNetworkQuickCheck()
                    }
                    .disabled(vm.isCheckingNetwork)
                    .opacity(vm.isCheckingNetwork ? 0.5 : 1.0)

                    Spacer(minLength: 0)

                    networkActionPill("返回", tint: nil) {
                        showNetworkDetails = false
                    }
                }
                .frame(height: 20, alignment: .center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }

    private func ipCopyPill(kind: String, prefix: String, ip: String, tint: Color, copyLabel: String) -> some View {
        let isCopied = (copiedIPKind == kind)
        let activeColor: Color = isCopied ? .green : tint

        return Button {
            vm.copyToClipboard(ip, label: copyLabel)
            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                copiedIPKind = kind
            }
            copiedResetTask?.cancel()
            copiedResetTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1200))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    if copiedIPKind == kind {
                        copiedIPKind = nil
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text("\(prefix) \(ip)")
                    .font(.system(size: 8.6, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 7.5, weight: .bold))
            }
            .foregroundStyle(isCopied ? .green : .primary.opacity(0.86))
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(
                Capsule().fill(isCopied ? Color.green.opacity(0.16) : activeColor.opacity(0.12))
            )
            .overlay(
                Capsule().strokeBorder(isCopied ? Color.green.opacity(0.35) : activeColor.opacity(0.22), lineWidth: 0.5)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(TactileCardButtonStyle())
        .help("点击复制\(copyLabel): \(ip)")
    }

    private func networkActionPill(_ title: String, tint: Color?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.3, weight: .semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(tint ?? .secondary)
                .padding(.horizontal, 7.5)
                .padding(.vertical, 2.5)
                .background(
                    Capsule().fill(tint != nil ? tint!.opacity(0.15) : Color.primary.opacity(0.065))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(TactileCardButtonStyle())
    }

    // MARK: - Quick Optimize Smoked-Glass Overlay Sheet (Preserves 440pt Height)

    private func quickOptimizeOverlay(_ result: QuickOptimizeResult) -> some View {
        let isDark = (colorScheme == .dark)
        let sheetTop: Color = isDark
            ? Color(red: 0.16, green: 0.17, blue: 0.21).opacity(0.98)
            : Color.white.opacity(0.98)
        let sheetBottom: Color = isDark
            ? Color(red: 0.12, green: 0.13, blue: 0.16).opacity(0.98)
            : Color(red: 0.96, green: 0.97, blue: 0.99).opacity(0.98)

        return ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black.opacity(isDark ? 0.54 : 0.26))
                .onTapGesture {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        vm.dismissQuickOptimizeResult()
                    }
                }

            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.green)
                    Text("优化完成")
                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    Spacer()
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            vm.dismissQuickOptimizeResult()
                        }
                    } label: {
                        Text("完成")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Color.accentColor, in: Capsule())
                    }
                    .buttonStyle(TactileCardButtonStyle())
                }

                HStack(spacing: 6) {
                    StatusPill(
                        text: result.freedBytes > 0 ? "释放 \(Formatters.diskBytes(result.freedBytes)) 空间" : "磁盘缓存已干净",
                        color: .green,
                        icon: "sparkles"
                    )
                    if result.dnsFlushed {
                        StatusPill(text: "已刷新网络缓存", color: netDownTint, icon: "network")
                    }
                }

                if !result.heavyApps.isEmpty || !result.ollamaModels.isEmpty {
                    Divider().opacity(0.35)

                    VStack(alignment: .leading, spacing: 7) {
                        Text("可进一步释放内存（安全退出，不丢失未保存文档）")
                            .font(.system(size: 10.2, weight: .medium))
                            .foregroundStyle(.secondary)

                        ForEach(result.heavyApps.prefix(3)) { app in
                            HStack(spacing: 8) {
                                Image(nsImage: vm.icon(for: app))
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: 18, height: 18)

                                Text(app.name)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .lineLimit(1)

                                Spacer(minLength: 4)

                                Text(Formatters.bytes(app.rssBytes))
                                    .font(.system(size: 10.8, weight: .semibold))
                                    .foregroundStyle(.orange)
                                    .monospacedDigit()

                                Button {
                                    vm.quitHeavyAppFromOptimize(app)
                                } label: {
                                    Text("安全关闭")
                                        .font(.system(size: 10, weight: .semibold))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.horizontal, 8.5)
                                        .padding(.vertical, 3.5)
                                        .background(Color.orange.opacity(0.18), in: Capsule())
                                        .foregroundStyle(.orange)
                                }
                                .buttonStyle(TactileCardButtonStyle())
                            }
                        }

                        ForEach(result.ollamaModels.prefix(2)) { model in
                            HStack(spacing: 8) {
                                Image(systemName: "brain")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.purple)
                                    .frame(width: 18, height: 18)

                                Text(model.name)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .lineLimit(1)

                                Spacer(minLength: 4)

                                Text(Formatters.bytes(model.vramBytes))
                                    .font(.system(size: 10.8, weight: .semibold))
                                    .foregroundStyle(.purple)
                                    .monospacedDigit()

                                Button {
                                    vm.unloadOllama(model)
                                } label: {
                                    Text(vm.unloadingOllamaModel == model.name ? "卸载中" : "卸载释放")
                                        .font(.system(size: 10, weight: .semibold))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.horizontal, 8.5)
                                        .padding(.vertical, 3.5)
                                        .background(Color.purple.opacity(0.18), in: Capsule())
                                        .foregroundStyle(.purple)
                                }
                                .buttonStyle(TactileCardButtonStyle())
                                .disabled(vm.unloadingOllamaModel != nil)
                            }
                        }
                    }
                } else {
                    Text("当前后台内存占用充裕，无需关闭应用。")
                        .font(.system(size: 10.8))
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
            }
            .padding(14)
            .frame(maxWidth: 376)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [sheetTop, sheetBottom],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .shadow(color: .black.opacity(isDark ? 0.45 : 0.16), radius: 18, y: 8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isDark ? Color.white.opacity(0.22) : Color.black.opacity(0.10),
                        lineWidth: 0.9
                    )
            )
            .padding(.horizontal, 14)
        }
    }

    private func compactBinarySize(_ bytes: UInt64, decimals: Int = 1) -> String {
        let kb = 1024.0, mb = kb * 1024.0, gb = mb * 1024.0, tb = gb * 1024.0
        let v = Double(bytes)
        if v >= tb { return String(format: "%.\(decimals)fT", v / tb) }
        if v >= gb { return String(format: "%.\(decimals)fG", v / gb) }
        if v >= mb { return String(format: "%.0fM", v / mb) }
        if v >= kb { return String(format: "%.0fK", v / kb) }
        return "\(bytes)B"
    }

    private func compactDecimalSize(_ bytes: UInt64, decimals: Int = 1) -> String {
        let kb = 1000.0, mb = kb * 1000.0, gb = mb * 1000.0, tb = gb * 1000.0
        let v = Double(bytes)
        if v >= tb { return String(format: "%.\(decimals)fT", v / tb) }
        if v >= gb { return String(format: "%.\(decimals)fG", v / gb) }
        if v >= mb { return String(format: "%.0fM", v / mb) }
        if v >= kb { return String(format: "%.0fK", v / kb) }
        return "\(bytes)B"
    }
}
