import SwiftUI

struct CleanupTab: View {
    @Bindable var vm: PulseViewModel

    var body: some View {
        VStack(spacing: 10) {
            // Hero Reclaim Summary Card
            reclaimHeroCard

            // Quick Memory Reclaim (Ollama Models)
            if !vm.ollamaModels.isEmpty {
                ollamaQuickReclaimCard
            }

            // Disk & Cache Safe Cleanup List
            diskCleanupCard

            // Background & Startup Items Audit (3-way filter + instant counts + batch sudo copy)
            launchItemsAuditCard
        }
    }

    // MARK: - Hero Reclaim Card

    private var reclaimHeroCard: some View {
        GlassCard(padding: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("可直观释放空间")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)

                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(Formatters.diskBytes(vm.totalReclaimableDiskBytes))
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .contentTransition(.numericText())
                            .monospacedDigit()
                        Text("磁盘缓存")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    if vm.totalOllamaVRAMBytes > 0 {
                        Text("+ \(Formatters.bytes(vm.totalOllamaVRAMBytes)) Ollama 常驻显存可随时卸载")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.purple)
                            .lineLimit(1)
                    } else if vm.redundantLaunchItemCount > 0 {
                        Text("发现 \(vm.redundantLaunchItemCount) 个活跃的冗余后台自启项可精简")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    } else {
                        Text("缓存与后台自启项已处于最佳状态")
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

    // MARK: - Ollama Quick Memory Free-Up

    private var ollamaQuickReclaimCard: some View {
        GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Label("一键释放统一内存", systemImage: "memorychip.fill")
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
                            Text("Ollama · \(model.name)")
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                            Text("当前常驻占用 \(Formatters.bytes(model.vramBytes))")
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
        GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("安全清理项（不删配置与个人数据）", systemImage: "folder.badge.minus")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                if vm.isScanningCleanup && vm.cleanupTargets.isEmpty {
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
                    ForEach(vm.cleanupTargets) { target in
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

    // MARK: - Background LaunchItems Audit (3-Way Filter + Batch Sudo Copy)

    private var launchItemsAuditCard: some View {
        let displayed = vm.filteredLaunchItems
        let sysRedundantCount = vm.actionableRedundantLaunchItems.filter { $0.scope != .userAgent }.count

        return GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Label("后台与自启项排查", systemImage: "bolt.shield")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()

                    if sysRedundantCount > 0 {
                        Button {
                            vm.copyAllRedundantSudoCommands()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: vm.batchCopiedAllSudo ? "checkmark" : "terminal")
                                Text(vm.batchCopiedAllSudo ? "已复制命令" : "一键复制清理命令")
                            }
                            .font(.system(size: 9.5, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(
                                (vm.batchCopiedAllSudo ? Color.green : Color.orange).opacity(0.16),
                                in: Capsule()
                            )
                            .foregroundStyle(vm.batchCopiedAllSudo ? .green : .orange)
                        }
                        .buttonStyle(.plain)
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
                        Text(vm.launchItemFilter == .redundant ? "太棒了，没有待精简的活跃冗余项！" : "当前筛选下暂无项目")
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
        let isCopied = vm.copiedLaunchItemID == item.id
        return HStack(spacing: 8) {
            Circle()
                .fill(statusColor(item.status))
                .frame(width: 7, height: 7)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 4) {
                    Text(item.displayName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(item.status == .disabled ? .secondary : .primary)
                        .lineLimit(1)
                    if item.isLikelyRedundant && item.status != .disabled {
                        Text("待精简")
                            .font(.system(size: 8.5, weight: .semibold))
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                Text("\(item.scope.rawValue) · \(item.status.rawValue) · \(item.note)")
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
            .help("在访达中定位 plist")

            if item.scope == .userAgent || item.status != .disabled {
                Button {
                    vm.toggleLaunchItem(item)
                } label: {
                    Text(isCopied ? "已复制 ✓" : actionButtonTitle(for: item))
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background((isCopied ? Color.green : actionButtonColor(for: item)).opacity(0.16), in: Capsule())
                        .foregroundStyle(isCopied ? .green : actionButtonColor(for: item))
                }
                .buttonStyle(.plain)
            } else {
                Text("已禁用")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 6)
            }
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

    private func actionButtonTitle(for item: BackgroundLaunchItem) -> String {
        if item.scope == .userAgent {
            return item.status == .disabled ? "启用" : "禁用"
        } else {
            return "复制禁用"
        }
    }

    private func actionButtonColor(for item: BackgroundLaunchItem) -> Color {
        if item.scope == .userAgent {
            return item.status == .disabled ? .green : .orange
        }
        return .secondary
    }
}
