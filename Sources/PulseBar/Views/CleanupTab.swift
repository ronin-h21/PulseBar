import SwiftUI

struct CleanupTab: View {
    @Bindable var vm: PulseViewModel

    var body: some View {
        VStack(spacing: 10) {
            // Hero Reclaim Summary Card
            reclaimHeroCard

            // Quick Memory Reclaim (AI Models)
            if !vm.ollamaModels.isEmpty {
                ollamaQuickReclaimCard
            }

            // Disk & Cache Safe Cleanup List
            diskCleanupCard

            // Startup & Background Items Audit (Direct Native Toggle + Batch Disable)
            launchItemsAuditCard
        }
    }

    // MARK: - Hero Reclaim Card

    private var reclaimHeroCard: some View {
        GlassCard(padding: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("可清理空间")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)

                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(Formatters.diskBytes(vm.totalReclaimableDiskBytes))
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        Text("磁盘缓存")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    if vm.totalOllamaVRAMBytes > 0 {
                        Text("+ \(Formatters.bytes(vm.totalOllamaVRAMBytes)) AI 模型内存可随时释放")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.purple)
                            .lineLimit(1)
                    } else if vm.redundantLaunchItemCount > 0 {
                        Text("发现 \(vm.redundantLaunchItemCount) 个冗余后台自启项可停用")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    } else {
                        Text("缓存与后台自启项已很干净")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.green)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                VStack(spacing: 6) {
                    Button {
                        vm.cleanAllSafeTargets()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                            Text("一键清理")
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            LinearGradient(
                                colors: [Color.accentColor, Color.accentColor.opacity(0.8)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            in: Capsule()
                        )
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .opacity((vm.isScanningCleanup || vm.totalReclaimableDiskBytes == 0) ? 0.45 : 1.0)
                    .disabled(vm.isScanningCleanup || vm.totalReclaimableDiskBytes == 0)

                    Button {
                        Task { await vm.scanCleanupAndLaunchItems() }
                    } label: {
                        Text(vm.isScanningCleanup ? "扫描中..." : "重新扫描")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.isScanningCleanup)
                }
            }
        }
    }

    // MARK: - AI Models Quick Memory Free-Up

    private var ollamaQuickReclaimCard: some View {
        GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Label("释放 AI 模型内存", systemImage: "memorychip.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.purple)
                    Spacer()
                    Text("即时生效")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }

                ForEach(vm.ollamaModels) { model in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(model.name)
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                            Text("当前占内存 \(Formatters.bytes(model.vramBytes))")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            vm.unloadOllama(model)
                        } label: {
                            Text(vm.unloadingOllamaModel == model.name ? "卸载中..." : "释放内存")
                                .font(.system(size: 10.5, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(Color.purple.opacity(0.18), in: Capsule())
                                .foregroundStyle(.purple)
                        }
                        .buttonStyle(.plain)
                        .disabled(vm.unloadingOllamaModel != nil)
                    }
                }
            }
        }
    }

    // MARK: - Disk & Cache Cleanup Items

    private var diskCleanupCard: some View {
        let visibleTargets = vm.cleanupTargets.filter { target in
            if !vm.showProMetrics && (target.category == .devCache || target.title.contains("开发工具缓存")) && target.sizeBytes == 0 {
                return false
            }
            return true
        }

        return GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("安全清理项", systemImage: "folder.badge.minus")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("不删个人文件与设置")
                        .font(.system(size: 9.8))
                        .foregroundStyle(.tertiary)
                }

                if vm.isScanningCleanup && visibleTargets.isEmpty {
                    HStack {
                        Spacer()
                        ProgressView().controlSize(.small)
                        Text("正在计算缓存大小...")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.vertical, 10)
                } else {
                    ForEach(visibleTargets) { target in
                        HStack(spacing: 9) {
                            Image(systemName: target.icon)
                                .font(.system(size: 13))
                                .foregroundStyle(targetIconColor(target))
                                .frame(width: 24, height: 24)
                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                            VStack(alignment: .leading, spacing: 1.5) {
                                Text(target.title)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .lineLimit(1)
                                Text(target.subtitle)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 4)

                            if target.requiresFullDiskAccess {
                                Button {
                                    vm.openFullDiskAccessSettings()
                                } label: {
                                    Text("去授权")
                                        .font(.system(size: 10, weight: .semibold))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3.5)
                                        .background(Color.orange.opacity(0.16), in: Capsule())
                                        .foregroundStyle(.orange)
                                }
                                .buttonStyle(.plain)
                            } else {
                                Text(Formatters.diskBytes(target.sizeBytes))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(target.sizeBytes > 0 ? .primary : .tertiary)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .monospacedDigit()

                                Button {
                                    vm.cleanTarget(target)
                                } label: {
                                    if target.isCleaning {
                                        ProgressView().controlSize(.mini).frame(width: 40)
                                    } else {
                                        Text("清理")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .lineLimit(1)
                                            .fixedSize(horizontal: true, vertical: false)
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 3.5)
                                            .background(
                                                (target.sizeBytes > 0 ? Color.accentColor : Color.secondary).opacity(0.15),
                                                in: Capsule()
                                            )
                                            .foregroundStyle(target.sizeBytes > 0 ? Color.accentColor : .secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                                .disabled(target.sizeBytes == 0 || target.isCleaning)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    private func targetIconColor(_ target: CleanupTarget) -> Color {
        if target.requiresFullDiskAccess { return .orange }
        if target.sizeBytes > 100 * 1000 * 1000 { return .orange }
        return .secondary
    }

    // MARK: - Startup & Background Items Audit (Direct Native Toggle + Batch Disable)

    private var launchItemsAuditCard: some View {
        let displayed = vm.filteredLaunchItems
        let hasRedundant = vm.redundantLaunchItemCount > 0

        return GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Label("开机与后台自启", systemImage: "bolt.shield")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()

                    Button {
                        vm.openSystemLoginItemsSettings()
                    } label: {
                        Text("系统登录项")
                            .font(.system(size: 9.8, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help("打开系统设置中的登录项与扩展")

                    if hasRedundant {
                        Button {
                            vm.disableAllRedundantLaunchItems()
                        } label: {
                            HStack(spacing: 3.5) {
                                if vm.isBatchDisablingLaunchItems {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .frame(width: 10, height: 10)
                                    Text("停用中")
                                } else {
                                    Image(systemName: "bolt.slash.fill")
                                        .font(.system(size: 9))
                                    Text("一键停用冗余项")
                                }
                            }
                            .font(.system(size: 9.5, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Color.orange.opacity(0.16), in: Capsule())
                            .foregroundStyle(.orange)
                        }
                        .buttonStyle(.plain)
                        .disabled(vm.isBatchDisablingLaunchItems || vm.busyLaunchItemID != nil)
                    }
                }

                // Instant 1-click 3-way filter chips with live counts
                HStack(spacing: 4) {
                    filterChip(.all, count: vm.launchItems.count)
                    filterChip(.redundant, count: vm.redundantLaunchItemCount)
                    filterChip(.running, count: vm.runningLaunchItemCount)
                }
                .padding(2.5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )

                if displayed.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        Text(vm.launchItemFilter == .redundant ? "没有待精简的冗余自启项" : "当前筛选下暂无项目")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
                } else {
                    VStack(spacing: 4) {
                        ForEach(displayed) { item in
                            launchItemRow(item)
                        }
                    }
                    .animation(.spring(response: 0.25, dampingFraction: 0.85), value: vm.launchItemFilter)
                }
            }
        }
    }

    private func filterChip(_ filter: LaunchItemFilter, count: Int) -> some View {
        let selected = vm.launchItemFilter == filter
        return Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                vm.launchItemFilter = filter
            }
        } label: {
            HStack(spacing: 4) {
                Text(filter.rawValue)
                Text("\(count)")
                    .font(.system(size: 9.5, weight: .bold))
                    .monospacedDigit()
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 0.5)
                    .background(
                        Capsule()
                            .fill(selected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.08))
                    )
            }
            .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.18) : Color.clear)
            )
            .foregroundStyle(selected ? Color.accentColor : .secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func launchItemRow(_ item: BackgroundLaunchItem) -> some View {
        let isBusy = vm.busyLaunchItemID == item.id
        let isSystemScope = (item.scope != .userAgent)
        let isDisabled = (item.status == .disabled)
        let scopeText = vm.showProMetrics ? item.scope.proLabel : item.scope.rawValue

        return HStack(spacing: 8) {
            Circle()
                .fill(statusColor(item.status))
                .frame(width: 7, height: 7)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 4) {
                    Text(item.displayName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isDisabled ? .secondary : .primary)
                        .lineLimit(1)
                    if item.isLikelyRedundant && !isDisabled {
                        Text("待精简")
                            .font(.system(size: 8.5, weight: .semibold))
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                Text("\(scopeText) · \(item.status.rawValue) · \(item.note)")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                vm.revealInFinder(path: item.plistPath)
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("在访达中显示")

            Button {
                vm.toggleLaunchItem(item)
            } label: {
                if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 38)
                } else {
                    Text(isDisabled ? "开启" : "关闭")
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background((isDisabled ? Color.green : Color.orange).opacity(0.16), in: Capsule())
                        .foregroundStyle(isDisabled ? .green : .orange)
                }
            }
            .buttonStyle(.plain)
            .disabled(vm.busyLaunchItemID != nil || vm.isBatchDisablingLaunchItems)
            .help(isSystemScope ? "需要管理员密码或触控 ID 确认" : (isDisabled ? "重新开启此自启项" : "关闭此自启项"))
        }
        .padding(.vertical, 2)
    }

    private func statusColor(_ status: LaunchItemStatus) -> Color {
        switch status {
        case .running: return .green
        case .idle: return .blue.opacity(0.7)
        case .disabled: return .secondary.opacity(0.35)
        }
    }
}
