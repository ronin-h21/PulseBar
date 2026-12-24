import SwiftUI

enum CleanupSection: String, CaseIterable, Identifiable {
    case caches = "缓存清理"
    case uninstaller = "应用卸载"
    case startup = "开机自启"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .caches: return "sparkles"
        case .uninstaller: return "trash"
        case .startup: return "bolt.shield"
        }
    }
}

struct CleanupTab: View {
    @Bindable var vm: PulseViewModel
    @State private var activeSection: CleanupSection

    init(vm: PulseViewModel, initialSection: CleanupSection? = nil) {
        self.vm = vm
        let resolved: CleanupSection
        if let initialSection {
            resolved = initialSection
        } else {
            switch vm.selectedCleanupSectionRaw {
            case "startup": resolved = .startup
            case "uninstaller": resolved = .uninstaller
            default: resolved = .caches
            }
        }
        self._activeSection = State(initialValue: resolved)
    }

    var body: some View {
        VStack(spacing: 10) {
            // Crisp 3-Segment Section Selector
            cleanupSectionPicker

            // Calm, Focused Single-Section Deck
            switch activeSection {
            case .caches:
                VStack(spacing: 10) {
                    reclaimHeroCard

                    if !vm.ollamaModels.isEmpty {
                        ollamaQuickReclaimCard
                    }

                    diskCleanupCard
                }

            case .uninstaller:
                appUninstallerSection
                    .onAppear {
                        vm.loadInstalledAppsIfNeeded(force: false)
                    }

            case .startup:
                launchItemsAuditCard
            }
        }
    }

    // MARK: - 3-Segment Pill Selector

    private var cleanupSectionPicker: some View {
        HStack(spacing: 3) {
            ForEach(CleanupSection.allCases) { section in
                let isSelected = (activeSection == section)
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                        activeSection = section
                    }
                    if section == .uninstaller {
                        vm.loadInstalledAppsIfNeeded(force: false)
                    }
                } label: {
                    HStack(spacing: 4.5) {
                        Image(systemName: section.icon)
                            .font(.system(size: 10, weight: .semibold))
                        Text(section.rawValue)
                            .font(.system(size: 10.8, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                        if section == .startup && vm.redundantLaunchItemCount > 0 {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 5, height: 5)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                isSelected ? Color.accentColor.opacity(0.35) : Color.clear,
                                lineWidth: 0.75
                            )
                    )
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(TactileCardButtonStyle())
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                .fill(Color.primary.opacity(0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.6)
        )
    }

    // MARK: - App Uninstaller Section (Feature A)

    private var appUninstallerSection: some View {
        ZStack {
            if let selectedApp = vm.selectedUninstallApp {
                leftoverInspectionCard(for: selectedApp)
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .move(edge: .trailing).combined(with: .opacity)
                        )
                    )
            } else {
                installedAppsListCard
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .leading).combined(with: .opacity),
                            removal: .move(edge: .leading).combined(with: .opacity)
                        )
                    )
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.84), value: vm.selectedUninstallApp?.id)
    }

    private var installedAppsListCard: some View {
        GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Label("已安装应用", systemImage: "square.grid.2x2")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    if !vm.installedApps.isEmpty {
                        Text("\(vm.installedApps.count)")
                            .font(.system(size: 9.5, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                    Spacer()
                    Button {
                        vm.loadInstalledAppsIfNeeded(force: true)
                    } label: {
                        HStack(spacing: 3.5) {
                            if vm.isScanningApps {
                                ProgressView()
                                    .controlSize(.mini)
                                    .frame(width: 10, height: 10)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            Text(vm.isScanningApps ? "扫描中" : "刷新")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(TactileCardButtonStyle())
                    .disabled(vm.isScanningApps)
                }

                Text("安全排查 ~/Library 关联残留，移除时统一送入废纸篓可随时恢复")
                    .font(.system(size: 9.8))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)

                if vm.isScanningApps && vm.installedApps.isEmpty {
                    HStack(spacing: 7) {
                        Spacer()
                        ProgressView().controlSize(.small)
                        Text("正在扫描已安装应用...")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.vertical, 18)
                } else if vm.installedApps.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        Text("未发现可卸载的第三方应用")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 18)
                } else {
                    VStack(spacing: 2) {
                        ForEach(Array(vm.installedApps.enumerated()), id: \.element.id) { idx, app in
                            HStack(spacing: 9) {
                                Image(nsImage: vm.appIconForUninstaller(app.appPath))
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: 22, height: 22)
                                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

                                VStack(alignment: .leading, spacing: 1.5) {
                                    Text(app.name)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .lineLimit(1)
                                    HStack(spacing: 4) {
                                        if !app.version.isEmpty {
                                            Text("v\(app.version)")
                                            Text("·").foregroundStyle(.tertiary)
                                        }
                                        Text(Formatters.diskBytes(app.appSizeBytes))
                                            .monospacedDigit()
                                    }
                                    .font(.system(size: 9.6))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                }

                                Spacer(minLength: 4)

                                Button {
                                    withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                                        vm.selectAppForUninstall(app)
                                    }
                                } label: {
                                    Text("查看残留")
                                        .font(.system(size: 10, weight: .semibold))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.horizontal, 8.5)
                                        .padding(.vertical, 4)
                                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                                        .foregroundStyle(Color.accentColor)
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(TactileCardButtonStyle())
                            }
                            .padding(.vertical, 3.5)

                            if idx < vm.installedApps.count - 1 {
                                Divider()
                                    .opacity(0.24)
                                    .padding(.leading, 31)
                            }
                        }
                    }
                }
            }
        }
    }

    private func leftoverInspectionCard(for app: InstalledAppEntry) -> some View {
        let selectedLeftovers = vm.uninstallLeftovers.filter(\.isSelected)
        let leftoverBytes = selectedLeftovers.reduce(UInt64(0)) { $0 + $1.sizeBytes }
        let totalReclaimBytes = app.appSizeBytes + leftoverBytes

        return GlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                // Header: Back + title
                HStack(spacing: 6) {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            vm.cancelUninstallSelection()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("返回")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.primary.opacity(0.065), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(TactileCardButtonStyle())
                    .disabled(vm.isUninstallingApp)

                    Spacer()

                    Text("残留检查")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }

                // Selected App Summary Strip
                HStack(spacing: 10) {
                    Image(nsImage: vm.appIconForUninstaller(app.appPath))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 28, height: 28)
                        .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(app.name)
                                .font(.system(size: 12.5, weight: .bold))
                                .lineLimit(1)
                            if !app.version.isEmpty {
                                Text("v\(app.version)")
                                    .font(.system(size: 9.8))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Text(vm.showProMetrics && !app.bundleID.isEmpty ? app.bundleID : abbreviateHomePath(app.appPath))
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 4)

                    VStack(alignment: .trailing, spacing: 1) {
                        Text(Formatters.diskBytes(app.appSizeBytes))
                            .font(.system(size: 11.2, weight: .semibold))
                            .monospacedDigit()
                        Text("应用本体")
                            .font(.system(size: 9.2))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(9)
                .background(
                    RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                        .fill(Color.primary.opacity(0.045))
                )

                // Matched ~/Library Leftovers
                if vm.isScanningLeftovers {
                    HStack(spacing: 7) {
                        Spacer()
                        ProgressView().controlSize(.small)
                        Text("正在检索 ~/Library 关联残留...")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.vertical, 14)
                } else if vm.uninstallLeftovers.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.green)
                        Text("未发现残留，仅移除应用本体")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("关联残留（已选 \(selectedLeftovers.count)/\(vm.uninstallLeftovers.count) 项）")
                                .font(.system(size: 10.2, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(Formatters.diskBytes(leftoverBytes))
                                .font(.system(size: 10.2, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }

                        VStack(spacing: 3) {
                            ForEach(vm.uninstallLeftovers) { item in
                                Button {
                                    vm.toggleUninstallLeftover(item)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: item.isSelected ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 13))
                                            .foregroundStyle(item.isSelected ? Color.accentColor : Color.secondary.opacity(0.45))

                                        VStack(alignment: .leading, spacing: 1.5) {
                                            HStack(spacing: 5) {
                                                Text((item.path as NSString).lastPathComponent)
                                                    .font(.system(size: 10.8, weight: .medium))
                                                    .foregroundStyle(item.isSelected ? .primary : .secondary)
                                                    .lineLimit(1)
                                                    .truncationMode(.middle)
                                                Text(item.category)
                                                    .font(.system(size: 8.8, weight: .semibold))
                                                    .foregroundStyle(.secondary)
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1)
                                                    .background(Color.primary.opacity(0.07), in: Capsule())
                                                    .fixedSize(horizontal: true, vertical: false)
                                            }
                                            Text(abbreviateHomePath(item.path))
                                                .font(.system(size: 9.2))
                                                .foregroundStyle(.tertiary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }

                                        Spacer(minLength: 4)

                                        Text(Formatters.diskBytes(item.sizeBytes))
                                            .font(.system(size: 10.4, weight: .semibold))
                                            .foregroundStyle(item.isSelected ? .primary : .tertiary)
                                            .monospacedDigit()
                                            .fixedSize(horizontal: true, vertical: false)
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                            .fill(item.isSelected ? Color.primary.opacity(0.04) : Color.clear)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(vm.isUninstallingApp)
                            }
                        }
                    }
                }

                Divider().opacity(0.32)

                // Footer: Total Reclaimable Size + Trash Primary Button
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("预计释放空间")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                        Text(Formatters.diskBytes(totalReclaimBytes))
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    }

                    Spacer(minLength: 4)

                    Button {
                        vm.executeUninstallSelectedApp()
                    } label: {
                        HStack(spacing: 5) {
                            if vm.isUninstallingApp {
                                ProgressView()
                                    .controlSize(.mini)
                                    .frame(width: 11, height: 11)
                                Text("移除中...")
                            } else {
                                Image(systemName: "trash.fill")
                                    .font(.system(size: 10))
                                Text("移入废纸篓（可恢复）")
                            }
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .background(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.94, green: 0.29, blue: 0.26),
                                    Color(red: 0.84, green: 0.21, blue: 0.20)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            in: Capsule()
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(TactileCardButtonStyle())
                    .disabled(vm.isUninstallingApp || vm.isScanningLeftovers)
                    .opacity((vm.isUninstallingApp || vm.isScanningLeftovers) ? 0.55 : 1.0)
                }
            }
        }
    }

    private func abbreviateHomePath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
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
                    .buttonStyle(TactileCardButtonStyle())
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
                                HStack(spacing: 5) {
                                    Button {
                                        vm.openTrashInFinder()
                                    } label: {
                                        Text("打开废纸篓")
                                            .font(.system(size: 10, weight: .semibold))
                                            .lineLimit(1)
                                            .fixedSize(horizontal: true, vertical: false)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3.5)
                                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                                            .foregroundStyle(Color.accentColor)
                                            .contentShape(Capsule())
                                    }
                                    .buttonStyle(TactileCardButtonStyle())
                                    .help("在访达中直接打开废纸篓（免权限，升级永久可用）")

                                    Button {
                                        vm.openFullDiskAccessSettings()
                                    } label: {
                                        Text("授权")
                                            .font(.system(size: 10, weight: .medium))
                                            .lineLimit(1)
                                            .fixedSize(horizontal: true, vertical: false)
                                            .padding(.horizontal, 7.5)
                                            .padding(.vertical, 3.5)
                                            .background(Color.primary.opacity(0.065), in: Capsule())
                                            .foregroundStyle(.secondary)
                                            .contentShape(Capsule())
                                    }
                                    .buttonStyle(TactileCardButtonStyle())
                                    .help("授权完全磁盘访问后可在 PulseBar 内直接扫描与清空废纸篓")
                                }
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
                                .buttonStyle(TactileCardButtonStyle())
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
        if target.requiresFullDiskAccess { return .secondary }
        if target.sizeBytes > 100 * 1000 * 1000 { return .orange }
        return .secondary
    }

    // MARK: - Startup & Background Items Audit (Direct Native Toggle + Batch Disable)

    private var launchItemsAuditCard: some View {
        let displayed = vm.filteredLaunchItems
        let hasRedundant = vm.redundantLaunchItemCount > 0
        let hasSystemItems = vm.launchItems.contains { $0.scope == .globalAgent || $0.scope == .globalDaemon }
        let helper = vm.privilegedHelper

        return GlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 5) {
                    Label("开机与后台自启", systemImage: "bolt.shield")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    if helper.isAuthorized {
                        StatusPill(text: "免密已就绪", color: .green)
                    } else if hasSystemItems {
                        Button {
                            helper.requestAuthorization()
                        } label: {
                            HStack(spacing: 3) {
                                if helper.isBusy {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .frame(width: 9, height: 9)
                                }
                                Text(helper.isBusy ? "授权中" : "一键免密")
                            }
                            .font(.system(size: 9.2, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color.primary.opacity(0.065), in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(TactileCardButtonStyle())
                        .disabled(helper.isBusy)
                        .help("一次系统授权后，启停系统级开机项永久免弹窗")
                    }

                    Spacer(minLength: 4)

                    Button {
                        vm.openSystemLoginItemsSettings()
                    } label: {
                        Text("系统登录项")
                            .font(.system(size: 9.8, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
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
                        .buttonStyle(TactileCardButtonStyle())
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
            .help(
                isSystemScope
                    ? (vm.privilegedHelper.isAuthorized ? (isDisabled ? "免密开启此系统自启项" : "免密关闭此系统自启项") : "需要管理员密码或触控 ID 确认")
                    : (isDisabled ? "重新开启此自启项" : "关闭此自启项")
            )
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
