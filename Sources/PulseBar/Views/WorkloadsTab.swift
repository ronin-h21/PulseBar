import SwiftUI

struct WorkloadsTab: View {
    @Bindable var vm: PulseViewModel
    @State private var hoveredPID: Int32?
    @State private var confirmForcePID: Int32?

    var body: some View {
        VStack(spacing: 10) {
            // Ollama Local AI Spotlight
            if !vm.ollamaModels.isEmpty || vm.isOllamaReachable {
                ollamaCard
            }

            // Docker Containers Card
            if !vm.dockerContainers.isEmpty {
                dockerCard
            }

            // Local Dev & Service Listening Ports Card
            if !vm.listeningPorts.isEmpty {
                portsCard
            }

            // Top Processes Card
            processesCard
        }
    }

    // MARK: - Ollama Models Spotlight

    private var ollamaCard: some View {
        GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Ollama 本地模型", systemImage: "brain")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.purple)
                    Spacer()
                    if !vm.ollamaModels.isEmpty {
                        Text("共占 \(Formatters.bytes(vm.totalOllamaVRAMBytes)) 统一内存")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } else {
                        StatusPill(text: "服务运行中 · 显存空闲", color: .green)
                    }
                }

                ForEach(vm.ollamaModels) { model in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.name)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                if !model.parameterSize.isEmpty { Text(model.parameterSize) }
                                if !model.quantization.isEmpty { Text(model.quantization) }
                                if model.contextLength > 0 { Text("\(model.contextLength / 1024)K ctx") }
                            }
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Text(Formatters.bytes(model.vramBytes))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.purple)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .monospacedDigit()

                        Button {
                            vm.unloadOllama(model)
                        } label: {
                            if vm.unloadingOllamaModel == model.name {
                                ProgressView()
                                    .controlSize(.mini)
                                    .frame(width: 52)
                            } else {
                                Text("卸载释放")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(Color.purple.opacity(0.18), in: Capsule())
                                    .foregroundStyle(.purple)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(vm.unloadingOllamaModel != nil)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    // MARK: - Docker Containers Card

    private var dockerCard: some View {
        let runningCount = vm.dockerContainers.filter(\.isRunning).count
        return GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Label("Docker 容器", systemImage: "shippingbox")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.blue)
                    Spacer()
                    Text("\(runningCount)/\(vm.dockerContainers.count) 运行中")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                ForEach(vm.dockerContainers.prefix(6)) { container in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(container.isRunning ? Color.green : Color.secondary.opacity(0.4))
                            .frame(width: 7, height: 7)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(container.name)
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                            Text(container.status)
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        if vm.busyContainerID == container.id {
                            ProgressView()
                                .controlSize(.mini)
                                .frame(width: 48)
                        } else {
                            HStack(spacing: 5) {
                                if container.isRunning {
                                    Button {
                                        vm.dockerAction(container, action: "restart")
                                    } label: {
                                        Image(systemName: "arrow.clockwise")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 22, height: 22)
                                            .background(Color.primary.opacity(0.06), in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .help("重启容器")
                                }

                                Button {
                                    vm.dockerAction(container, action: container.isRunning ? "stop" : "start")
                                } label: {
                                    Text(container.isRunning ? "停止" : "启动")
                                        .font(.system(size: 10, weight: .semibold))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 3.5)
                                        .background(
                                            (container.isRunning ? Color.orange : Color.green).opacity(0.16),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(container.isRunning ? .orange : .green)
                                }
                                .buttonStyle(.plain)
                            }
                            .disabled(vm.busyContainerID != nil)
                        }
                    }
                    .padding(.vertical, 1.5)
                }
            }
        }
    }

    // MARK: - Local Listening Ports Card (On-Demand Dev Port Monitor)

    private var portsCard: some View {
        GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Label("本地监听端口", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.16, green: 0.74, blue: 0.62))
                    Spacer()
                    Text("\(vm.listeningPorts.count) 个活跃")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                ForEach(vm.listeningPorts.prefix(6)) { entry in
                    HStack(spacing: 8) {
                        Text(":\(String(entry.port))")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(entry.isDevPort ? Color(red: 0.16, green: 0.74, blue: 0.62) : .secondary)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2.5)
                            .background(
                                (entry.isDevPort ? Color(red: 0.16, green: 0.74, blue: 0.62) : Color.primary).opacity(0.11),
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.processName)
                                .font(.system(size: 11.5, weight: .semibold))
                                .lineLimit(1)
                            Text("PID \(String(entry.pid)) · \(entry.address)")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .monospacedDigit()
                        }

                        Spacer(minLength: 4)

                        Button {
                            vm.openPortInBrowser(entry)
                        } label: {
                            Image(systemName: "safari")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 22)
                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("在浏览器打开 http://127.0.0.1:\(entry.port)")

                        Button {
                            vm.killPortProcess(entry)
                        } label: {
                            Text("释放")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.red.opacity(0.88))
                                .padding(.horizontal, 7.5)
                                .padding(.vertical, 3.5)
                                .background(Color.red.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("结束监听此端口的进程")
                    }
                    .padding(.vertical, 1)
                }
            }
        }
    }

    // MARK: - Top Processes List (Hover-Frozen Ordering + Safe Force Quit)

    private var processesCard: some View {
        GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("高耗资源进程", systemImage: "list.bullet.rectangle.portrait")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)

                    if vm.frozenProcessOrder != nil {
                        Text("已锁定排序")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.tertiary)
                    }

                    Spacer()

                    // Pure SwiftUI instant 1-click sort pills
                    HStack(spacing: 3) {
                        ForEach(ProcessSortMode.allCases) { mode in
                            let selected = vm.processSortMode == mode
                            Button {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    vm.processSortMode = mode
                                }
                            } label: {
                                Text(mode.rawValue)
                                    .font(.system(size: 10, weight: selected ? .semibold : .medium))
                                    .lineLimit(1)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(
                                        Capsule()
                                            .fill(selected ? Color.accentColor.opacity(0.20) : Color.clear)
                                    )
                                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                }

                VStack(spacing: 2) {
                    ForEach(vm.sortedProcesses) { proc in
                        processRow(proc)
                    }
                }
                .onHover { hovering in
                    vm.setProcessListHovered(hovering)
                    if !hovering {
                        hoveredPID = nil
                        confirmForcePID = nil
                    }
                }
            }
        }
    }

    private func processRow(_ proc: ProcessEntry) -> some View {
        let isHovered = hoveredPID == proc.id
        let isConfirmingForce = confirmForcePID == proc.id

        return HStack(spacing: 8) {
            Image(nsImage: vm.icon(for: proc))
                .resizable()
                .interpolation(.high)
                .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(proc.name)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    if proc.isProtected {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.tertiary)
                    }
                }
                Text("PID \(proc.id)")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }

            Spacer(minLength: 4)

            if isHovered && !proc.isProtected {
                HStack(spacing: 5) {
                    if isConfirmingForce {
                        Button {
                            confirmForcePID = nil
                            vm.quitProcess(proc, force: true)
                        } label: {
                            Text("确认强退")
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.red.opacity(0.85), in: Capsule())
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)

                        Button {
                            confirmForcePID = nil
                        } label: {
                            Text("取消")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            vm.quitProcess(proc, force: false)
                        } label: {
                            Text("退出")
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.orange.opacity(0.18), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                        .buttonStyle(.plain)

                        Button {
                            withAnimation(.easeOut(duration: 0.15)) {
                                confirmForcePID = proc.id
                            }
                        } label: {
                            Text("强退")
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.red.opacity(0.15), in: Capsule())
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                HStack(spacing: 10) {
                    Text(String(format: "%.1f%%", proc.cpuPercent))
                        .font(.system(size: 11, weight: vm.processSortMode == .cpu ? .semibold : .regular))
                        .foregroundStyle(proc.cpuPercent >= 25 ? .orange : .primary)
                        .frame(width: 46, alignment: .trailing)

                    Text(Formatters.bytes(proc.rssBytes))
                        .font(.system(size: 11, weight: vm.processSortMode == .memory ? .semibold : .regular))
                        .foregroundStyle(proc.rssBytes > 4 * 1024 * 1024 * 1024 ? .purple : .secondary)
                        .frame(width: 62, alignment: .trailing)
                }
                .monospacedDigit()
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4.5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovered ? Color.primary.opacity(0.06) : Color.clear)
        )
        .onHover { inside in
            if inside {
                hoveredPID = proc.id
            } else if hoveredPID == proc.id {
                hoveredPID = nil
                if confirmForcePID == proc.id { confirmForcePID = nil }
            }
        }
    }
}
