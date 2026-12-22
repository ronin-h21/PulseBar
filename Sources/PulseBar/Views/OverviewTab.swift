import SwiftUI

struct OverviewTab: View {
    let vm: PulseViewModel
    @State private var showNetworkDrawer = false

    private let cpuTint = Color(red: 0.31, green: 0.56, blue: 0.97)
    private let gpuTint = Color(red: 0.75, green: 0.35, blue: 0.95)
    private let netDownTint = Color(red: 0.20, green: 0.68, blue: 0.90)
    private let netUpTint = Color(red: 0.20, green: 0.80, blue: 0.62)

    var body: some View {
        VStack(spacing: 10) {
            // Row 1: CPU & Memory (Equal height, interactive tap-to-drill-down)
            HStack(spacing: 10) {
                cpuCard
                    .onTapGesture {
                        vm.processSortMode = .cpu
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            vm.selectedTab = .workloads
                        }
                    }
                memoryCard
                    .onTapGesture {
                        vm.processSortMode = .memory
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            vm.selectedTab = .workloads
                        }
                    }
            }

            // Row 2: GPU & Thermal/Battery
            HStack(spacing: 10) {
                gpuCard
                    .onTapGesture {
                        vm.processSortMode = .memory
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            vm.selectedTab = .workloads
                        }
                    }
                thermalPowerCard
            }

            // Row 3: Network & Disk Dual Strip
            networkAndDiskCard

            // Row 4: Active Services & Quick Cleanup Pulse Banner
            servicesPulseCard
        }
    }

    // MARK: - CPU Card

    private var cpuCard: some View {
        GlassCard(padding: 12, interactive: true) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 4) {
                    Image(systemName: "cpu")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(cpuTint)
                    Text("CPU")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(String(format: "负载 %.2f", vm.cpu.loadAverage1m))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .monospacedDigit()
                }

                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(String(format: "%.1f", vm.cpu.totalPercent))
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                        .monospacedDigit()
                        .lineLimit(1)
                    Text("%")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    StatusPill(text: vm.cpu.health.rawValue, color: vm.cpu.health.color)
                }

                SparklineChart(points: vm.cpuHistory, tint: cpuTint, maxValue: 100, maxPoints: vm.maxHistory, height: 28)

                PerCoreBars(coreUsages: vm.cpu.perCoreUsage, fallbackCount: vm.hardware.coreCount, tint: cpuTint)

                HStack(spacing: 4) {
                    Text(String(format: "用户 %.0f%%", vm.cpu.userPercent))
                    Text("·").foregroundStyle(.tertiary)
                    Text(String(format: "系统 %.0f%%", vm.cpu.systemPercent))
                    Spacer(minLength: 2)
                    Text("\(vm.hardware.coreCount)核")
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

    // MARK: - Memory Card

    private var memoryCard: some View {
        let memColor = vm.memory.health.color
        let total = max(1.0, Double(vm.memory.totalBytes))
        let appMem = vm.memory.usedBytes > (vm.memory.wiredBytes + vm.memory.compressedBytes)
            ? vm.memory.usedBytes - vm.memory.wiredBytes - vm.memory.compressedBytes
            : 0

        return GlassCard(padding: 12, interactive: true) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 4) {
                    Image(systemName: "memorychip")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(memColor)
                    Text("内存压力")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(vm.memory.swapUsedBytes > 0 ? "Swap \(compactBinarySize(vm.memory.swapUsedBytes))" : "0 Swap")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(vm.memory.swapUsedBytes > 512 * 1024 * 1024 ? Color.orange : Color.secondary)
                        .lineLimit(1)
                        .monospacedDigit()
                }

                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(String(format: "%.0f", vm.memory.pressurePercent))
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                        .monospacedDigit()
                        .lineLimit(1)
                    Text("%")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    StatusPill(text: vm.memory.health.rawValue, color: memColor)
                }

                SparklineChart(points: vm.memoryHistory, tint: memColor, maxValue: 100, maxPoints: vm.maxHistory, height: 28)

                VStack(spacing: 4) {
                    SegmentedBar(segments: [
                        .init(fraction: Double(vm.memory.wiredBytes) / total, color: Color.orange.opacity(0.85)),
                        .init(fraction: Double(vm.memory.compressedBytes) / total, color: Color.purple.opacity(0.85)),
                        .init(fraction: Double(appMem) / total, color: memColor)
                    ], height: 7)
                }
                .frame(height: 15, alignment: .center)

                HStack(spacing: 4) {
                    Text("已用 \(compactBinarySize(vm.memory.usedBytes))")
                    Spacer(minLength: 4)
                    Text("总计 \(compactBinarySize(vm.memory.totalBytes, decimals: 0))")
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

    // MARK: - Apple Silicon GPU & Metal VRAM Card

    private var gpuCard: some View {
        GlassCard(padding: 12, interactive: true) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(gpuTint)
                    Text("GPU")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if vm.gpu.allocatedVRAMBytes > 0 {
                        Text("显存 \(compactBinarySize(vm.gpu.allocatedVRAMBytes))")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(gpuTint)
                            .lineLimit(1)
                            .monospacedDigit()
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(String(format: "%.0f", vm.gpu.deviceUtilization))
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                        .monospacedDigit()
                        .lineLimit(1)
                    Text("%")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    StatusPill(text: vm.gpu.health.rawValue, color: vm.gpu.health.color)
                }

                SparklineChart(points: vm.gpuHistory, tint: gpuTint, maxValue: 100, maxPoints: vm.maxHistory, height: 34)

                Spacer(minLength: 0)

                HStack(spacing: 4) {
                    Text(String(format: "渲染 %.0f%%", vm.gpu.rendererUtilization))
                    Spacer(minLength: 4)
                    Text("活跃 \(compactBinarySize(vm.gpu.inUseVRAMBytes, decimals: 0))")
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

    // MARK: - Thermal, Fan & Battery Card

    private var thermalPowerCard: some View {
        let tempColor = vm.thermal.thermalHealth.color

        return GlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 4) {
                    Image(systemName: "thermometer.medium")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(tempColor)
                    Text("温控功耗")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let watts = vm.thermal.systemPowerWatts {
                        Text(String(format: "%.1fW", watts))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.orange)
                            .contentTransition(.numericText())
                            .lineLimit(1)
                            .monospacedDigit()
                    } else if vm.thermal.adapterWatts > 0 && vm.thermal.externalConnected {
                        Text("\(vm.thermal.adapterWatts)W PD")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    if vm.thermal.socPeakTempC > 0 {
                        Text(String(format: "%.1f", vm.thermal.socPeakTempC))
                            .font(.system(size: 21, weight: .bold, design: .rounded))
                            .contentTransition(.numericText())
                            .monospacedDigit()
                            .lineLimit(1)
                        Text("°C")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("--")
                            .font(.system(size: 21, weight: .bold, design: .rounded))
                    }
                    Spacer(minLength: 4)
                    if !vm.thermal.fanRPMs.isEmpty {
                        let rpm = vm.thermal.maxFanRPM
                        StatusPill(
                            text: rpm == 0 ? "静音" : "\(rpm)",
                            color: rpm == 0 ? .secondary : .cyan,
                            icon: "fan"
                        )
                    } else {
                        StatusPill(text: vm.thermal.thermalHealth.rawValue, color: tempColor)
                    }
                }

                if vm.thermal.hasBattery {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 4) {
                            Image(systemName: batteryIconName)
                                .font(.system(size: 10.5))
                                .foregroundStyle(vm.thermal.isCharging ? .green : .primary)
                            Text("\(vm.thermal.batteryPercent)%")
                                .font(.system(size: 10.5, weight: .semibold))
                                .monospacedDigit()
                            Text("· \(batteryStatusLabel)")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            if vm.batteryLimit.isEnabled && vm.batteryLimit.isAuthorized {
                                Text(vm.batteryLimit.isTopUpActive ? "满充中" : "限\(vm.batteryLimit.chargeLimit)%")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(vm.batteryLimit.isTopUpActive ? .orange : .green)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(
                                        (vm.batteryLimit.isTopUpActive ? Color.orange : Color.green).opacity(0.14),
                                        in: Capsule()
                                    )
                                    .lineLimit(1)
                            }
                        }

                        SegmentedBar(segments: [
                            .init(fraction: Double(vm.thermal.batteryPercent) / 100.0, color: vm.thermal.isCharging ? .green : Color(red: 0.25, green: 0.78, blue: 0.45))
                        ], height: 5)
                    }

                    Spacer(minLength: 0)

                    HStack(spacing: 4) {
                        Text(String(format: "健康 %.1f%%", vm.thermal.batteryHealthPercent))
                        Spacer(minLength: 4)
                        Text("\(vm.thermal.cycleCount)次循环")
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .monospacedDigit()
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 4) {
                            Image(systemName: "desktopcomputer")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            Text("交流供电")
                                .font(.system(size: 10.5, weight: .semibold))
                            Spacer(minLength: 0)
                            if vm.thermal.sensorCount > 0 {
                                Text("\(vm.thermal.sensorCount) 路传感器")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }

                        SegmentedBar(segments: [
                            .init(fraction: min(1.0, max(0.06, vm.thermal.socPeakTempC / 100.0)), color: tempColor)
                        ], height: 5)
                    }

                    Spacer(minLength: 0)

                    HStack(spacing: 4) {
                        if vm.thermal.socAvgTempC > 0 {
                            Text(String(format: "均温 %.1f°C", vm.thermal.socAvgTempC))
                        } else {
                            Text("散热正常")
                        }
                        Spacer(minLength: 4)
                        Text(vm.thermal.fanRPMs.isEmpty ? "无风扇静音" : "\(vm.thermal.fanRPMs.count) 把风扇")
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
            return String(format: "充电 %.0fW", abs(vm.thermal.batteryPowerWatts))
        } else if vm.thermal.externalConnected {
            return vm.thermal.adapterWatts > 0 ? "\(vm.thermal.adapterWatts)W 供电" : "外接供电"
        } else {
            return String(format: "放电 %.1fW", abs(vm.thermal.batteryPowerWatts))
        }
    }

    // MARK: - Network & Disk Dual Strip

    private var networkAndDiskCard: some View {
        GlassCard(padding: 12) {
            VStack(spacing: 9) {
                HStack(spacing: 14) {
                    // Network Column (with expandable LAN IP / Proxy / DNS Capsule)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 4) {
                            Image(systemName: "network")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(netDownTint)
                            Text("网络 (\(vm.network.primaryInterface))")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Button {
                                withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                                    showNetworkDrawer.toggle()
                                }
                            } label: {
                                HStack(spacing: 2.5) {
                                    if vm.network.isProxyActive {
                                        Circle()
                                            .fill(Color.green)
                                            .frame(width: 5, height: 5)
                                    }
                                    Text(showNetworkDrawer ? "收起" : "详情")
                                        .font(.system(size: 9.5, weight: .medium))
                                    Image(systemName: showNetworkDrawer ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 8, weight: .bold))
                                }
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 3) {
                                    Image(systemName: "arrow.down")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(netDownTint)
                                    Text(Formatters.speed(vm.network.downloadBytesPerSec))
                                        .font(.system(size: 11, weight: .semibold))
                                        .contentTransition(.numericText())
                                        .lineLimit(1)
                                        .monospacedDigit()
                                }
                                HStack(spacing: 3) {
                                    Image(systemName: "arrow.up")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(netUpTint)
                                    Text(Formatters.speed(vm.network.uploadBytesPerSec))
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .contentTransition(.numericText())
                                        .lineLimit(1)
                                        .monospacedDigit()
                                }
                            }
                            .frame(width: 82, alignment: .leading)

                            SparklineChart(points: vm.netDownHistory, tint: netDownTint, maxValue: 200, maxPoints: vm.maxHistory, height: 28)
                        }
                    }
                    .frame(maxWidth: .infinity)

                    Divider()
                        .frame(height: 50)

                    // Disk Column (clickable -> Cleanup tab)
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 4) {
                            Image(systemName: "internaldrive")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.blue)
                            Text("磁盘空间")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Text(String(format: "%.0f%%", vm.disk.usedPercent))
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                        }

                        SegmentedBar(segments: [
                            .init(fraction: vm.disk.usedPercent / 100.0, color: vm.disk.usedPercent > 85 ? .orange : .blue)
                        ], height: 6)

                        HStack(spacing: 4) {
                            Text("可用 \(compactDecimalSize(vm.disk.availableBytes))")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 2)
                            Text("共 \(compactDecimalSize(vm.disk.totalBytes))")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        .monospacedDigit()
                    }
                    .frame(width: 162)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            vm.selectedTab = .cleanup
                        }
                    }
                }

                // Expandable Network Diagnostic Capsule (LAN IP / Proxy / Flush DNS)
                if showNetworkDrawer {
                    Divider().opacity(0.32)
                    HStack(spacing: 7) {
                        Button {
                            vm.copyLocalIP()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 9))
                                    .foregroundStyle(netDownTint)
                                Text(vm.network.localIPv4.isEmpty ? "无内网 IP" : vm.network.localIPv4)
                                    .font(.system(size: 10, weight: .medium))
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.055), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("点击复制局域网 IP")

                        HStack(spacing: 4) {
                            Circle()
                                .fill(vm.network.isProxyActive ? Color.green : Color.secondary.opacity(0.45))
                                .frame(width: 5.5, height: 5.5)
                            Text(vm.network.proxySummary.isEmpty ? "直连" : vm.network.proxySummary)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.045), in: Capsule())

                        Spacer(minLength: 2)

                        Button {
                            vm.flushDNS()
                        } label: {
                            HStack(spacing: 3.5) {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text("清 DNS")
                                    .font(.system(size: 10, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    // MARK: - AI, Containers & Cleanup Pulse Strip

    private var servicesPulseCard: some View {
        let runningDocker = vm.dockerContainers.filter(\.isRunning).count

        return GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    HStack(spacing: 5) {
                        Image(systemName: "bolt.horizontal.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.accentColor)
                        Text("智能洞察与快捷操作")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            vm.selectedTab = .cleanup
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "sparkles")
                            Text("进入清理")
                        }
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.16), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 7) {
                    if !vm.ollamaModels.isEmpty {
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                vm.selectedTab = .workloads
                            }
                        } label: {
                            StatusPill(
                                text: "Ollama \(compactBinarySize(vm.totalOllamaVRAMBytes))",
                                color: .purple,
                                icon: "brain"
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    if runningDocker > 0 {
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                vm.selectedTab = .workloads
                            }
                        } label: {
                            StatusPill(
                                text: "Docker \(runningDocker) 运行",
                                color: .blue,
                                icon: "shippingbox"
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    if vm.totalReclaimableDiskBytes > 20 * 1024 * 1024 {
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                vm.selectedTab = .cleanup
                            }
                        } label: {
                            StatusPill(
                                text: "可清理 \(compactDecimalSize(vm.totalReclaimableDiskBytes))",
                                color: .orange,
                                icon: "trash"
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    if vm.redundantLaunchItemCount > 0 {
                        Button {
                            vm.launchItemFilter = .redundant
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                vm.selectedTab = .cleanup
                            }
                        } label: {
                            StatusPill(
                                text: "待精简 \(vm.redundantLaunchItemCount)",
                                color: .orange,
                                icon: "bolt.shield"
                            )
                        }
                        .buttonStyle(.plain)
                    } else if vm.ollamaModels.isEmpty && runningDocker == 0 && vm.totalReclaimableDiskBytes <= 20 * 1024 * 1024 {
                        StatusPill(text: "系统干净轻盈", color: .green, icon: "checkmark.seal.fill")
                    }

                    Spacer(minLength: 0)
                }
            }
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
