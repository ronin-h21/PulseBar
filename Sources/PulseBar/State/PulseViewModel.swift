import Foundation
import SwiftUI
import AppKit
import Darwin
import ServiceManagement
import Observation

@Observable
@MainActor
final class PulseViewModel {
    // Hardware & Core Metrics
    var hardware = HardwareProfile()
    var uptime: TimeInterval = 0
    var cpu = CPUMetrics()
    var memory = MemoryMetrics()
    var gpu = GPUMetrics()
    var thermal = ThermalAndPowerMetrics()
    var network = NetworkMetrics()
    var disk = DiskMetrics()
    var selfFootprint = SelfFootprint()

    // Fixed-capacity value-type ring buffers (36 points, zero heap reallocations or shifts)
    let maxHistory = 36
    var cpuHistory = RingBuffer<Double>(capacity: 36)
    var memoryHistory = RingBuffer<Double>(capacity: 36)
    var gpuHistory = RingBuffer<Double>(capacity: 36)
    var netDownHistory = RingBuffer<Double>(capacity: 36)
    var netUpHistory = RingBuffer<Double>(capacity: 36)

    // Workloads & Cleanup
    var processes: [ProcessEntry] = []
    var listeningPorts: [ListeningPortEntry] = []
    var isOllamaReachable: Bool = false
    var ollamaModels: [OllamaModelEntry] = []
    var dockerContainers: [DockerContainerEntry] = []
    var cleanupTargets: [CleanupTarget] = []
    var launchItems: [BackgroundLaunchItem] = []

    // Native System Switches, Unified Privileged Helper, Battery Charge Limiter, Clamshell Sleep, Native Updater, Health Alerts & Clipboard Guard (event-driven, zero daemon)
    let switches = SwitchController()
    let privilegedHelper = PrivilegedHelperManager()
    let batteryLimit = BatteryChargeController()
    let clamshellSleep: ClamshellSleepController
    let updater = AppUpdateController()
    let healthAlerts = HealthAlertManager()
    let clipboardGuard = ClipboardPrivacyGuard()

    // Feature C: 1-Second Network Quick Check + Quick Copyable LAN / Tailscale IPv4
    var networkHealthReport: NetworkHealthReport? = nil
    var networkDiagnosticReport: NetworkHealthReport? { networkHealthReport }
    var isCheckingNetwork: Bool = false
    private(set) var localIPv4: String? = nil
    private(set) var tailscaleIPv4: String? = nil

    // Feature A: App Uninstaller (with reversible Trash move)
    var installedApps: [InstalledAppEntry] = []
    var isScanningApps: Bool = false
    var selectedUninstallApp: InstalledAppEntry? = nil
    var uninstallLeftovers: [AppLeftoverItem] = []
    var isScanningLeftovers: Bool = false
    var isUninstallingApp: Bool = false

    var isScanningCleanup = false
    var isScanningLaunchItems = false
    var isLoadingWorkloads = false
    var isOptimizing = false
    var quickOptimizeResult: QuickOptimizeResult? = nil
    var cachedCleanableBytes: UInt64 = 0
    var busyLaunchItemID: String? = nil
    var isBatchDisablingLaunchItems = false
    var unloadingOllamaModel: String? = nil
    var busyContainerID: String? = nil
    var copiedLaunchItemID: String? = nil
    var batchCopiedAllSudo: Bool = false

    // Hover-freeze process list ordering so rows never jump under cursor
    var frozenProcessOrder: [Int32]? = nil

    // UI State
    var selectedTab: DashboardTab = .overview {
        didSet {
            if selectedTab == .cleanup {
                privilegedHelper.syncStatus()
                let stale = lastCleanupScan.map { Date().timeIntervalSince($0) > 20 } ?? true
                if (cleanupTargets.isEmpty || stale) && !isScanningCleanup {
                    Task { await scanCleanupAndLaunchItems() }
                }
            } else if selectedTab == .workloads {
                Task { await refreshWorkloads() }
            } else if selectedTab == .switches {
                switches.syncAllStates(includeBluetooth: true)
                batteryLimit.refreshAuthorizationState()
                privilegedHelper.syncStatus()
                clamshellSleep.syncSystemState()
            } else if selectedTab == .settings {
                privilegedHelper.syncStatus()
            }
        }
    }
    var processSortMode: ProcessSortMode = .cpu {
        didSet { frozenProcessOrder = nil }
    }
    var selectedCleanupSectionRaw: String = "caches"
    var launchItemFilter: LaunchItemFilter = .all
    var isPopoverOpen: Bool = false
    var toast: ToastNotice? = nil

    // Preferences (persisted)
    var refreshInterval: Double {
        didSet {
            UserDefaults.standard.set(refreshInterval, forKey: "PulseBar.refreshInterval")
            restartTimer()
        }
    }
    var menuBarMinimalMode: Bool {
        didSet {
            UserDefaults.standard.set(menuBarMinimalMode, forKey: "PulseBar.menuBarMinimalMode")
            onStatusBarUpdate?()
        }
    }
    var showCPUInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(showCPUInMenuBar, forKey: "PulseBar.showCPUInMenuBar")
            if showCPUInMenuBar && menuBarMinimalMode { menuBarMinimalMode = false }
            onStatusBarUpdate?()
        }
    }
    var showMemInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(showMemInMenuBar, forKey: "PulseBar.showMemInMenuBar")
            if showMemInMenuBar && menuBarMinimalMode { menuBarMinimalMode = false }
            onStatusBarUpdate?()
        }
    }
    var showGPUInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(showGPUInMenuBar, forKey: "PulseBar.showGPUInMenuBar")
            if showGPUInMenuBar && menuBarMinimalMode { menuBarMinimalMode = false }
            onStatusBarUpdate?()
            if showGPUInMenuBar {
                Task {
                    await pollFastMetrics(
                        includeGPU: true,
                        includeThermalSensors: showTempInMenuBar,
                        includeBatteryOnly: !showTempInMenuBar && showBatInMenuBar,
                        includeDisk: false
                    )
                }
            }
        }
    }
    var showNetInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(showNetInMenuBar, forKey: "PulseBar.showNetInMenuBar")
            onStatusBarUpdate?()
        }
    }
    var showTempInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(showTempInMenuBar, forKey: "PulseBar.showTempInMenuBar")
            if showTempInMenuBar && menuBarMinimalMode { menuBarMinimalMode = false }
            onStatusBarUpdate?()
            if showTempInMenuBar {
                Task {
                    await pollFastMetrics(
                        includeGPU: false,
                        includeThermalSensors: true,
                        includeBatteryOnly: false,
                        includeDisk: false
                    )
                }
            }
        }
    }
    var showBatInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(showBatInMenuBar, forKey: "PulseBar.showBatInMenuBar")
            if showBatInMenuBar && menuBarMinimalMode { menuBarMinimalMode = false }
            onStatusBarUpdate?()
            if showBatInMenuBar {
                Task {
                    await pollFastMetrics(
                        includeGPU: false,
                        includeThermalSensors: false,
                        includeBatteryOnly: true,
                        includeDisk: false
                    )
                }
            }
        }
    }
    var showProMetrics: Bool {
        didSet {
            UserDefaults.standard.set(showProMetrics, forKey: "PulseBar.showProMetrics")
        }
    }
    var menuBarConfig: MenuBarRenderer.Config {
        MenuBarRenderer.Config(
            minimalMode: menuBarMinimalMode,
            showCPU: showCPUInMenuBar,
            showMemory: showMemInMenuBar,
            showGPU: showGPUInMenuBar,
            showTemp: showTempInMenuBar,
            showNet: showNetInMenuBar,
            showBattery: showBatInMenuBar
        )
    }
    var menuBarStyle: MenuBarDisplayStyle {
        get {
            if menuBarMinimalMode { return .minimal }
            if showGPUInMenuBar { return .pro }
            return .balanced
        }
        set {
            switch newValue {
            case .minimal:
                menuBarMinimalMode = true
            case .balanced:
                menuBarMinimalMode = false
                showCPUInMenuBar = true
                showMemInMenuBar = true
                showGPUInMenuBar = false
            case .pro:
                menuBarMinimalMode = false
                showCPUInMenuBar = true
                showMemInMenuBar = true
                showGPUInMenuBar = true
            }
            UserDefaults.standard.set(newValue.rawValue, forKey: "PulseBar.menuBarStyle")
            onStatusBarUpdate?()
        }
    }
    var pauseOnSleep: Bool {
        didSet { UserDefaults.standard.set(pauseOnSleep, forKey: "PulseBar.pauseOnSleep") }
    }
    var appearanceMode: AppAppearanceMode {
        didSet {
            UserDefaults.standard.set(appearanceMode.rawValue, forKey: "PulseBar.appearanceMode")
            NSApp.appearance = appearanceMode.nsAppearance
            onAppearanceChange?(appearanceMode)
        }
    }
    var launchAtLogin: Bool = false

    // Menu Bar Icon Hider (Native Hidden Bar / Ice mechanism)
    var barHiderEnabled: Bool {
        didSet {
            UserDefaults.standard.set(barHiderEnabled, forKey: "PulseBar.barHiderEnabled")
            onBarHiderConfigChange?(barHiderEnabled, barHiderAutoCollapseSec)
        }
    }
    var barHiderAutoCollapseSec: Int {
        didSet {
            UserDefaults.standard.set(barHiderAutoCollapseSec, forKey: "PulseBar.barHiderAutoCollapseSec")
            onBarHiderConfigChange?(barHiderEnabled, barHiderAutoCollapseSec)
        }
    }
    var barHiderStartCollapsed: Bool {
        didSet {
            UserDefaults.standard.set(barHiderStartCollapsed, forKey: "PulseBar.barHiderStartCollapsed")
        }
    }
    var barHiderIsCollapsed: Bool = false
    let hasSystemNativeBarHider: Bool = MenuBarHiderController.hasNativeSystemMenuBarAgent()

    // Status bar direct callbacks (zero SwiftUI MenuBarExtra idle overhead)
    var onStatusBarUpdate: (() -> Void)? = nil
    var onAppearanceChange: ((AppAppearanceMode) -> Void)? = nil
    var onBarHiderConfigChange: ((Bool, Int) -> Void)? = nil
    var onBarHiderToggleRequest: (() -> Void)? = nil
    var onBarHiderResetRequest: (() -> Void)? = nil
    var onBarHiderDiagnosticsRequest: (() -> String)? = nil
    var onClosePopover: (() -> Void)? = nil {
        didSet { switches.onClosePopover = onClosePopover }
    }

    // Internal Collectors
    private let sysCollector = SystemMetricsCollector()
    private let siliconCollector = AppleSiliconCollector()
    private let workloadService = WorkloadsAndCleanupService()
    private let uninstallerService = AppUninstallerService()
    private let networkDiagnostic = NetworkDiagnosticService()
    private let pollQueue = DispatchQueue(label: "com.pulsebar.app.poll", qos: .utility)
    private var dispatchTimer: DispatchSourceTimer?
    private var isSleeping = false
    private var tickCount = 0
    private var popoverSessionID = 0
    private var lastCleanupScan: Date? = nil
    private var isPollingMetrics = false
    private var isRefreshingWorkloads = false

    // Cached App Icons by path (single-rep 36x36px @2x CGImage-backed NSImage, capped at 64 entries)
    private static let maxIconCacheEntries = 64
    private static let iconColorSpace = CGColorSpaceCreateDeviceRGB()
    private var iconCache: [String: NSImage] = [:]
    private var iconCacheOrder: [String] = []
    @ObservationIgnored private let workspaceObserverBag = WorkspaceObserverBag()

    init() {
        self.clamshellSleep = ClamshellSleepController(helper: self.privilegedHelper)
        let defaults = UserDefaults.standard
        let savedInterval = defaults.double(forKey: "PulseBar.refreshInterval")
        self.refreshInterval = savedInterval >= 1.5 ? savedInterval : 3.0

        // Migrate legacy menuBarStyle if modular keys not set yet
        let storedStyle = MenuBarDisplayStyle.fromStored(defaults.string(forKey: "PulseBar.menuBarStyle"))
        if defaults.object(forKey: "PulseBar.menuBarMinimalMode") != nil {
            self.menuBarMinimalMode = defaults.bool(forKey: "PulseBar.menuBarMinimalMode")
        } else {
            self.menuBarMinimalMode = (storedStyle == .minimal)
        }
        self.showCPUInMenuBar = defaults.object(forKey: "PulseBar.showCPUInMenuBar") != nil ? defaults.bool(forKey: "PulseBar.showCPUInMenuBar") : true
        self.showMemInMenuBar = defaults.object(forKey: "PulseBar.showMemInMenuBar") != nil ? defaults.bool(forKey: "PulseBar.showMemInMenuBar") : true
        if defaults.object(forKey: "PulseBar.showGPUInMenuBar") != nil {
            self.showGPUInMenuBar = defaults.bool(forKey: "PulseBar.showGPUInMenuBar")
        } else {
            self.showGPUInMenuBar = (storedStyle == .pro)
        }
        self.showNetInMenuBar = defaults.object(forKey: "PulseBar.showNetInMenuBar") != nil ? defaults.bool(forKey: "PulseBar.showNetInMenuBar") : true
        self.showTempInMenuBar = defaults.object(forKey: "PulseBar.showTempInMenuBar") != nil ? defaults.bool(forKey: "PulseBar.showTempInMenuBar") : false
        self.showBatInMenuBar = defaults.object(forKey: "PulseBar.showBatInMenuBar") != nil ? defaults.bool(forKey: "PulseBar.showBatInMenuBar") : false
        self.showProMetrics = defaults.object(forKey: "PulseBar.showProMetrics") != nil ? defaults.bool(forKey: "PulseBar.showProMetrics") : false

        if UserDefaults.standard.object(forKey: "PulseBar.pauseOnSleep") != nil {
            self.pauseOnSleep = UserDefaults.standard.bool(forKey: "PulseBar.pauseOnSleep")
        } else {
            self.pauseOnSleep = true
        }

        if let rawApp = UserDefaults.standard.string(forKey: "PulseBar.appearanceMode"),
           let mode = AppAppearanceMode(rawValue: rawApp) {
            self.appearanceMode = mode
        } else {
            self.appearanceMode = .system
        }

        if UserDefaults.standard.object(forKey: "PulseBar.barHiderEnabled") != nil {
            self.barHiderEnabled = UserDefaults.standard.bool(forKey: "PulseBar.barHiderEnabled")
        } else {
            self.barHiderEnabled = false
        }

        if UserDefaults.standard.object(forKey: "PulseBar.barHiderAutoCollapseSec") != nil {
            self.barHiderAutoCollapseSec = UserDefaults.standard.integer(forKey: "PulseBar.barHiderAutoCollapseSec")
        } else {
            self.barHiderAutoCollapseSec = 0
        }

        if UserDefaults.standard.object(forKey: "PulseBar.barHiderStartCollapsed") != nil {
            self.barHiderStartCollapsed = UserDefaults.standard.bool(forKey: "PulseBar.barHiderStartCollapsed")
        } else {
            self.barHiderStartCollapsed = true
        }

        NSApp.appearance = self.appearanceMode.nsAppearance
        self.hardware = sysCollector.readHardwareProfile()
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        self.switches.onToast = { [weak self] msg, icon, isErr in
            self?.showToast(msg, icon: icon, isError: isErr)
        }
        self.privilegedHelper.onToast = { [weak self] msg, icon, isErr in
            self?.showToast(msg, icon: icon, isError: isErr)
        }
        self.privilegedHelper.onAuthorizationChanged = { [weak self] authorized in
            self?.clamshellSleep.handleUnifiedAuthorizationChanged(authorized)
        }
        self.batteryLimit.onToast = { [weak self] msg, icon, isErr in
            self?.showToast(msg, icon: icon, isError: isErr)
        }
        self.clamshellSleep.onToast = { [weak self] msg, icon, isErr in
            self?.showToast(msg, icon: icon, isError: isErr)
        }
        self.updater.onToast = { [weak self] msg, icon, isErr in
            self?.showToast(msg, icon: icon, isError: isErr)
        }
        self.clipboardGuard.onToast = { [weak self] msg, icon, isErr in
            self?.showToast(msg, icon: icon, isError: isErr)
        }

        observeSleepNotifications()
        // Prime initial ticks so first CPU/Net reading isn't zero — ZERO subprocesses on boot!
        _ = sysCollector.readCPU()
        _ = sysCollector.readNetwork()

        Task {
            try? await Task.sleep(for: .milliseconds(250))
            let needGPU = (!menuBarMinimalMode && showGPUInMenuBar)
            let needThermalSensors = (!menuBarMinimalMode && showTempInMenuBar)
            let needBatteryOnly = !needThermalSensors && ((!menuBarMinimalMode && showBatInMenuBar) || batteryLimit.isEnabled)
            await pollFastMetrics(
                includeGPU: needGPU,
                includeThermalSensors: needThermalSensors,
                includeBatteryOnly: needBatteryOnly,
                includeDisk: false
            )
            restartTimer()
        }

        if updater.autoCheckOnLaunch {
            Task {
                try? await Task.sleep(for: .seconds(8))
                self.updater.checkForUpdates(silent: true)
            }
        }
    }

    // MARK: - Computed Summaries

    var overallHealth: HealthLevel {
        if cpu.health == .high || memory.health == .high || thermal.thermalHealth == .high {
            return .high
        }
        if cpu.health == .moderate || memory.health == .moderate || thermal.thermalHealth == .moderate {
            return .moderate
        }
        return .healthy
    }

    var overviewHeadline: OverviewHeadline {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
        let bgApps = processes.filter { !$0.isProtected && $0.id != myPID && $0.id != frontmostPID }
        let topMemHog = bgApps.max(by: { $0.rssBytes < $1.rssBytes })
        let topCPUHog = bgApps.max(by: { $0.cpuPercent < $1.cpuPercent })
        let topOllama = ollamaModels.max(by: { $0.vramBytes < $1.vramBytes })
        let cleanable = cleanupTargets.isEmpty ? cachedCleanableBytes : totalReclaimableDiskBytes

        // 1. Tight memory
        if memory.health == .high || memory.health == .moderate {
            let status = memory.health == .high ? "内存吃紧" : "内存偏紧"
            if let hog = topMemHog, hog.rssBytes >= 1_500_000_000,
               (topOllama == nil || hog.rssBytes >= (topOllama?.vramBytes ?? 0)) {
                return OverviewHeadline(
                    statusText: status,
                    detailText: "\(hog.name) 占了 \(Formatters.bytes(hog.rssBytes))，建议释放",
                    actionTitle: "一键提速",
                    isUrgent: true,
                    color: memory.health.color
                )
            }
            if let model = topOllama, model.vramBytes >= 1_500_000_000 {
                return OverviewHeadline(
                    statusText: status,
                    detailText: "\(model.name) 占了 \(Formatters.bytes(model.vramBytes))，可一键卸载",
                    actionTitle: "一键提速",
                    isUrgent: true,
                    color: memory.health.color
                )
            }
            return OverviewHeadline(
                statusText: status,
                detailText: "剩余可用 \(Formatters.bytes(memory.availableBytes))，建议清理释放",
                actionTitle: "一键提速",
                isUrgent: true,
                color: memory.health.color
            )
        }

        // 2. Large Ollama model resident even if memory still healthy
        if let model = topOllama, model.vramBytes >= 8_000_000_000, memory.pressurePercent >= 45 {
            return OverviewHeadline(
                statusText: "AI 模型占用较高",
                detailText: "\(model.name) 占了 \(Formatters.bytes(model.vramBytes))，不用时可一键卸载",
                actionTitle: "一键优化",
                isUrgent: false,
                color: HealthLevel.moderate.color
            )
        }

        // 3. High CPU hog
        if cpu.health == .high || cpu.health == .moderate {
            let status = cpu.health == .high ? "电脑负载较高" : "电脑较忙"
            if let hog = topCPUHog, hog.cpuPercent >= 40 {
                return OverviewHeadline(
                    statusText: status,
                    detailText: "\(hog.name) 正在高负载运行",
                    actionTitle: "一键提速",
                    isUrgent: cpu.health == .high,
                    color: cpu.health.color
                )
            }
            return OverviewHeadline(
                statusText: status,
                detailText: "当前处理器占用 \(Int(cpu.totalPercent.rounded()))%",
                actionTitle: "一键优化",
                isUrgent: cpu.health == .high,
                color: cpu.health.color
            )
        }

        // 4. High thermal
        if thermal.thermalHealth == .high {
            return OverviewHeadline(
                statusText: "机身偏烫",
                detailText: "芯片温度 \(Int(thermal.socPeakTempC.rounded()))°C，建议减少后台负载",
                actionTitle: "一键优化",
                isUrgent: true,
                color: thermal.thermalHealth.color
            )
        }

        // 5. Low disk (< 20 GB)
        if disk.totalBytes > 0 && disk.availableBytes < 20_000_000_000 {
            let detail = cleanable > 100_000_000
                ? "仅剩 \(Formatters.diskBytes(disk.availableBytes))，可清理 \(Formatters.diskBytes(cleanable)) 缓存"
                : "磁盘仅剩 \(Formatters.diskBytes(disk.availableBytes))，建议清理"
            return OverviewHeadline(
                statusText: "空间不足",
                detailText: detail,
                actionTitle: "一键清理",
                isUrgent: true,
                color: HealthLevel.high.color
            )
        }

        // 6. Cleanable cache > 200 MB
        if cleanable > 200_000_000 {
            return OverviewHeadline(
                statusText: "电脑很流畅",
                detailText: "有 \(Formatters.diskBytes(cleanable)) 缓存可清理",
                actionTitle: "一键优化",
                isUrgent: false,
                color: HealthLevel.healthy.color
            )
        }

        // 7. Healthy default
        let healthyDetail = disk.totalBytes > 0
            ? "内存\(memory.health.memoryLabel) · 磁盘剩余 \(Formatters.diskBytes(disk.availableBytes))"
            : "内存\(memory.health.memoryLabel) · 运行状态良好"
        return OverviewHeadline(
            statusText: "电脑很流畅",
            detailText: healthyDetail,
            actionTitle: "一键优化",
            isUrgent: false,
            color: HealthLevel.healthy.color
        )
    }

    var sortedProcesses: [ProcessEntry] {
        let byPID = Dictionary(uniqueKeysWithValues: processes.map { ($0.id, $0) })
        if let frozen = frozenProcessOrder {
            let preserved = frozen.compactMap { byPID[$0] }
            if !preserved.isEmpty {
                return preserved
            }
        }
        switch processSortMode {
        case .cpu:
            return Array(processes.sorted { $0.cpuPercent > $1.cpuPercent }.prefix(14))
        case .memory:
            return Array(processes.sorted { $0.rssBytes > $1.rssBytes }.prefix(14))
        }
    }

    func setProcessListHovered(_ hovered: Bool) {
        if hovered {
            if frozenProcessOrder == nil {
                frozenProcessOrder = sortedProcesses.map(\.id)
            }
        } else {
            frozenProcessOrder = nil
        }
    }

    var totalReclaimableDiskBytes: UInt64 {
        cleanupTargets.reduce(0) { $0 + $1.sizeBytes }
    }

    var totalOllamaVRAMBytes: UInt64 {
        ollamaModels.reduce(0) { $0 + $1.vramBytes }
    }

    var actionableRedundantLaunchItems: [BackgroundLaunchItem] {
        launchItems.filter { $0.isLikelyRedundant && $0.status != .disabled }
    }

    var redundantLaunchItemCount: Int {
        actionableRedundantLaunchItems.count
    }

    var runningLaunchItemCount: Int {
        launchItems.filter { $0.status == .running }.count
    }

    var filteredLaunchItems: [BackgroundLaunchItem] {
        switch launchItemFilter {
        case .all:
            return launchItems
        case .redundant:
            return actionableRedundantLaunchItems
        case .running:
            return launchItems.filter { $0.status == .running }
        }
    }

    // MARK: - Lifecycle & Adaptive Polling

    func onPopoverOpened() {
        isPopoverOpen = true
        privilegedHelper.syncStatus()
        batteryLimit.refreshAuthorizationState()
        clamshellSleep.syncSystemState()
        refreshQuickIPAddresses()
        if selectedTab == .switches {
            switches.syncAllStates(includeBluetooth: true)
        }
        Task {
            await pollFastMetrics(includeGPU: true, includeThermalSensors: true, includeBatteryOnly: false, includeDisk: true)
            if selectedTab == .workloads {
                await refreshWorkloads(includePorts: true)
            } else if selectedTab == .overview {
                await refreshOverviewServicesOnly()
            }
            let stale = lastCleanupScan.map { Date().timeIntervalSince($0) > 60 } ?? true
            if selectedTab == .cleanup && (cleanupTargets.isEmpty || stale) {
                await scanCleanupAndLaunchItems()
            }
        }
    }

    func onPopoverClosed() {
        popoverSessionID &+= 1
        isPopoverOpen = false
        frozenProcessOrder = nil
        quickOptimizeResult = nil
        selectedUninstallApp = nil
        isScanningLeftovers = false
        networkHealthReport = nil
        // Immediately drop transient UI/process/cleanup/uninstaller/icon caches so idle RAM stays rock-bottom
        iconCache.removeAll(keepingCapacity: false)
        iconCacheOrder.removeAll(keepingCapacity: false)
        installedApps.removeAll(keepingCapacity: false)
        uninstallLeftovers.removeAll(keepingCapacity: false)
        processes.removeAll(keepingCapacity: false)
        listeningPorts.removeAll(keepingCapacity: false)
        dockerContainers.removeAll(keepingCapacity: false)
        cleanupTargets.removeAll(keepingCapacity: false)
        launchItems.removeAll(keepingCapacity: false)
        cpu.perCoreUsage.removeAll(keepingCapacity: false)
        switches.onPopoverClosed()
        malloc_zone_pressure_relief(nil, 0)
    }

    func manualRefresh() {
        Task {
            await pollFastMetrics(includeGPU: true, includeThermalSensors: true, includeBatteryOnly: false, includeDisk: true)
            await refreshWorkloads()
            if selectedTab == .cleanup {
                await scanCleanupAndLaunchItems()
            }
            showToast("数据已实时刷新", icon: "arrow.clockwise")
        }
    }

    private func restartTimer() {
        dispatchTimer?.cancel()
        dispatchTimer = nil

        let interval = max(1.5, refreshInterval)
        let timer = DispatchSource.makeTimerSource(flags: [], queue: pollQueue)
        // 500ms leeway allows macOS Timer Coalescing to bundle wakeups with kernel timers -> ultra-low energy
        timer.schedule(
            deadline: .now() + interval,
            repeating: interval,
            leeway: .milliseconds(500)
        )
        timer.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isSleeping && self.pauseOnSleep { return }
                self.tickCount += 1

                // Zero extra timers: piggyback clipboard privacy guard polling on the telemetry tick
                self.clipboardGuard.pollIfNeeded()

                let isOverviewVisible = self.isPopoverOpen && self.selectedTab == .overview
                let needGPU = isOverviewVisible || (!self.menuBarMinimalMode && self.showGPUInMenuBar)
                let needThermalSensors = isOverviewVisible || (!self.menuBarMinimalMode && self.showTempInMenuBar)
                let needBatteryCheck = self.batteryLimit.isEnabled && !self.batteryLimit.isHardwareUnsupported && (self.tickCount % 10 == 0)
                let needBatteryOnly = !needThermalSensors && ((!self.menuBarMinimalMode && self.showBatInMenuBar) || needBatteryCheck)
                let needPeriodicLowDiskCheck = self.healthAlerts.isEnabled && self.healthAlerts.lowDiskAlertEnabled && (self.tickCount % 60 == 0)
                let needDisk = (isOverviewVisible && (self.tickCount % 3 == 0)) || needPeriodicLowDiskCheck

                await self.pollFastMetrics(
                    includeGPU: needGPU,
                    includeThermalSensors: needThermalSensors,
                    includeBatteryOnly: needBatteryOnly,
                    includeDisk: needDisk
                )

                if self.switches.smartKeepAwakeEnabled && (self.tickCount % 5 == 0) {
                    self.switches.evaluateSmartKeepAwake(
                        downloadBytesPerSec: self.network.downloadBytesPerSec,
                        hasActiveOllama: !self.ollamaModels.isEmpty
                    )
                }

                if self.isPopoverOpen && self.selectedTab == .workloads && (self.tickCount % 2 == 0) {
                    await self.refreshWorkloads(includePorts: true)
                }

                // Periodic idle MALLOC_SMALL magazine relief (~once per 60s when closed) prevents long-run heap fragmentation
                if !self.isPopoverOpen && (self.tickCount % 20 == 0) {
                    malloc_zone_pressure_relief(nil, 0)
                }
            }
        }
        timer.resume()
        dispatchTimer = timer
    }

    private func observeSleepNotifications() {
        let nc = NSWorkspace.shared.notificationCenter
        let sleepToken = nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.isSleeping = true }
        }
        workspaceObserverBag.add(sleepToken, center: nc)

        let wakeToken = nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSleeping = false
                let isOverviewVisible = self.isPopoverOpen && self.selectedTab == .overview
                let needGPU = isOverviewVisible || (!self.menuBarMinimalMode && self.showGPUInMenuBar)
                let needThermalSensors = isOverviewVisible || (!self.menuBarMinimalMode && self.showTempInMenuBar)
                let needBatteryOnly = !needThermalSensors && ((!self.menuBarMinimalMode && self.showBatInMenuBar) || self.batteryLimit.isEnabled)
                await self.pollFastMetrics(
                    includeGPU: needGPU,
                    includeThermalSensors: needThermalSensors,
                    includeBatteryOnly: needBatteryOnly,
                    includeDisk: isOverviewVisible
                )
            }
        }
        workspaceObserverBag.add(wakeToken, center: nc)
    }

    // MARK: - Telemetry Polling

    private func pollFastMetrics(
        includeGPU: Bool,
        includeThermalSensors: Bool,
        includeBatteryOnly: Bool = false,
        includeDisk: Bool
    ) async {
        guard !isPollingMetrics else { return }
        isPollingMetrics = true
        defer { isPollingMetrics = false }

        let sys = sysCollector
        let silicon = siliconCollector
        let includeDetailedTelemetry = isPopoverOpen && selectedTab == .overview

        let snapshot = await Task.detached(priority: .utility) {
            autoreleasepool {
                let cpuVal = sys.readCPU(includePerCore: includeDetailedTelemetry)
                let memVal = sys.readMemory()
                let netVal = sys.readNetwork(includeDetails: includeDetailedTelemetry)
                let upVal = sys.readUptime()
                let selfVal = sys.readSelfFootprint()

                let gpuVal: GPUMetrics? = includeGPU ? silicon.readGPU() : nil
                let thermVal: ThermalAndPowerMetrics?
                if includeThermalSensors {
                    thermVal = silicon.readThermalAndPower()
                } else if includeBatteryOnly {
                    thermVal = silicon.readSmartBatteryOnly()
                } else {
                    thermVal = nil
                }
                let diskVal: DiskMetrics? = includeDisk ? sys.readDisk() : nil

                return (cpuVal, memVal, netVal, upVal, selfVal, gpuVal, thermVal, diskVal)
            }
        }.value

        self.cpu = snapshot.0
        self.memory = snapshot.1
        self.network = snapshot.2
        self.uptime = snapshot.3
        self.selfFootprint = snapshot.4

        if let g = snapshot.5 { self.gpu = g }
        if let t = snapshot.6 {
            if includeThermalSensors {
                self.thermal = t
            } else {
                var merged = self.thermal
                merged.hasBattery = t.hasBattery
                merged.batteryPercent = t.batteryPercent
                merged.batteryHealthPercent = t.batteryHealthPercent
                merged.cycleCount = t.cycleCount
                merged.isCharging = t.isCharging
                merged.externalConnected = t.externalConnected
                merged.adapterWatts = t.adapterWatts
                merged.batteryPowerWatts = t.batteryPowerWatts
                if t.batteryTempC > 0 {
                    merged.batteryTempC = t.batteryTempC
                }
                self.thermal = merged
            }
            self.batteryLimit.evaluate(thermal: self.thermal)
            if self.thermal.hasBattery {
                self.clamshellSleep.updatePowerState(
                    externalConnected: self.thermal.externalConnected,
                    batteryPercent: self.thermal.batteryPercent
                )
            }
        }
        if let d = snapshot.7 { self.disk = d }

        // Evaluate proactive health alerts with freshly read metrics (avoid stale thermal/disk readings)
        let thermalForAlert = includeThermalSensors ? self.thermal : ThermalAndPowerMetrics()
        let diskForAlert = (snapshot.7 != nil) ? self.disk : DiskMetrics()
        self.healthAlerts.evaluate(memory: self.memory, thermal: thermalForAlert, disk: diskForAlert)

        cpuHistory.append(cpu.totalPercent)
        memoryHistory.append(memory.pressurePercent)
        gpuHistory.append(gpu.deviceUtilization)
        netDownHistory.append(network.downloadBytesPerSec / 1024.0)
        netUpHistory.append(network.uploadBytesPerSec / 1024.0)

        onStatusBarUpdate?()
    }

    func refreshWorkloads(includePorts: Bool = true) async {
        guard !isRefreshingWorkloads else { return }
        isRefreshingWorkloads = true
        if processes.isEmpty {
            isLoadingWorkloads = true
        }
        defer {
            isRefreshingWorkloads = false
            isLoadingWorkloads = false
        }

        let svc = workloadService
        async let procsTask = Task.detached(priority: .utility) { autoreleasepool { svc.fetchProcesses() } }.value
        async let containersTask = Task.detached(priority: .utility) { autoreleasepool { svc.fetchDockerContainers() } }.value
        async let portsTask = Task.detached(priority: .utility) { autoreleasepool { includePorts ? svc.fetchListeningPorts() : [] } }.value
        async let ollamaTask = svc.fetchOllamaStatus()

        let (procs, containers, ports, ollama) = await (procsTask, containersTask, portsTask, ollamaTask)

        self.processes = procs
        self.dockerContainers = containers
        if includePorts {
            self.listeningPorts = ports
        }
        self.isOllamaReachable = ollama.isReachable
        self.ollamaModels = ollama.models
    }

    /// Lightweight overview summary refresh (only scans processes when memory/CPU is elevated so headline can name the top app).
    private func refreshOverviewServicesOnly() async {
        let svc = workloadService
        let needProcessesForHeadline = (memory.health != .healthy || cpu.health != .healthy) && processes.isEmpty
        async let ollamaTask = svc.fetchOllamaStatus()
        async let containersTask = Task.detached(priority: .utility) { autoreleasepool { svc.fetchDockerContainers() } }.value
        async let procsTask: [ProcessEntry]? = needProcessesForHeadline
            ? Task.detached(priority: .utility) { autoreleasepool { svc.fetchProcesses() } }.value
            : nil

        let (ollama, containers, procs) = await (ollamaTask, containersTask, procsTask)
        self.dockerContainers = containers
        self.isOllamaReachable = ollama.isReachable
        self.ollamaModels = ollama.models
        if let procs {
            self.processes = procs
        }
    }

    // MARK: - Honest 2-Phase Quick Optimize

    func runQuickOptimize() {
        guard !isOptimizing else { return }
        isOptimizing = true
        let svc = workloadService
        let myPID = ProcessInfo.processInfo.processIdentifier
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1

        Task {
            // Phase A: Scan & clean safe whitelisted caches/logs (skip trash if requiresFullDiskAccess) + flush DNS
            let (freedBytes, dnsFlushed, remainingCleanable, rescannedTargets) = await Task.detached(priority: .userInitiated) {
                autoreleasepool {
                    let targets = svc.scanCleanupTargets()
                    let safeTargets = targets.filter { !$0.requiresFullDiskAccess && $0.sizeBytes > 0 }
                    let freed = safeTargets.reduce(UInt64(0)) { $0 + svc.cleanTarget($1) }
                    let dnsOK = svc.flushDNSCache()
                    let afterTargets = svc.scanCleanupTargets()
                    let remaining = afterTargets.filter { !$0.requiresFullDiskAccess }.reduce(UInt64(0)) { $0 + $1.sizeBytes }
                    return (freed, dnsOK, remaining, afterTargets)
                }
            }.value

            // Phase B: Fresh processes & Ollama status concurrently for honest memory release options
            async let procsTask = Task.detached(priority: .userInitiated) { autoreleasepool { svc.fetchProcesses() } }.value
            async let ollamaTask = svc.fetchOllamaStatus()
            let (freshProcs, ollama) = await (procsTask, ollamaTask)

            self.processes = freshProcs
            self.isOllamaReachable = ollama.isReachable
            self.ollamaModels = ollama.models
            self.cleanupTargets = rescannedTargets
            self.cachedCleanableBytes = remainingCleanable
            self.lastCleanupScan = Date()

            let heavyApps = Array(
                freshProcs
                    .filter {
                        $0.id != myPID
                            && $0.id != frontmostPID
                            && $0.rssBytes >= 1_200_000_000
                            && self.isSafeQuickOptimizeQuitCandidate($0)
                    }
                    .sorted { $0.rssBytes > $1.rssBytes }
                    .prefix(3)
            )

            self.quickOptimizeResult = QuickOptimizeResult(
                freedBytes: freedBytes,
                dnsFlushed: dnsFlushed,
                heavyApps: heavyApps,
                ollamaModels: ollama.models
            )
            self.isOptimizing = false

            await self.pollFastMetrics(
                includeGPU: true,
                includeThermalSensors: true,
                includeBatteryOnly: false,
                includeDisk: true
            )

            if freedBytes > 0 {
                let dnsSuffix = dnsFlushed ? " · 已刷新网络缓存" : ""
                self.showToast("已释放 \(Formatters.diskBytes(freedBytes)) 空间\(dnsSuffix)", icon: "sparkles")
            } else if dnsFlushed {
                self.showToast("缓存已很干净 · 已刷新网络缓存", icon: "checkmark.circle.fill")
            } else {
                self.showToast("系统优化完成", icon: "checkmark.circle.fill")
            }
        }
    }

    func dismissQuickOptimizeResult() {
        withAnimation(.easeOut(duration: 0.2)) {
            quickOptimizeResult = nil
        }
    }

    private static let protectedInfraKeywords: [String] = [
        "docker", "orbstack", "colima", "podman",
        "utm", "qemu", "virtualization", "parallels", "vmware",
        "tailscale", "ollama",
        "homeassistant", "home assistant", "haos", "homebridge",
        "go2rtc", "frigate", "mosquitto", "cloudflared", "nginx", "caddy",
        "terminal", "iterm", "warp"
    ]

    private func isSafeQuickOptimizeQuitCandidate(_ entry: ProcessEntry) -> Bool {
        guard !entry.isProtected else { return false }
        guard let app = NSRunningApplication(processIdentifier: entry.id),
              app.activationPolicy == .regular else {
            return false
        }
        let haystacks = [
            entry.name.lowercased(),
            entry.path.lowercased(),
            app.bundleIdentifier?.lowercased() ?? "",
            app.localizedName?.lowercased() ?? ""
        ]
        for keyword in Self.protectedInfraKeywords {
            if haystacks.contains(where: { $0.contains(keyword) }) {
                return false
            }
        }
        return true
    }

    func quitHeavyAppFromOptimize(_ entry: ProcessEntry) {
        guard isSafeQuickOptimizeQuitCandidate(entry),
              let app = NSRunningApplication(processIdentifier: entry.id),
              app.activationPolicy == .regular else {
            showToast("后台服务受保护，请前往进程页手动管理", icon: "shield.lefthalf.filled", isError: true)
            return
        }
        let ok = app.terminate()
        if ok {
            frozenProcessOrder = nil
            quickOptimizeResult?.heavyApps.removeAll { $0.id == entry.id }
            showToast("已安全关闭 \(entry.name)，释放约 \(Formatters.bytes(entry.rssBytes))", icon: "checkmark.circle.fill")
            Task {
                try? await Task.sleep(for: .milliseconds(650))
                await refreshWorkloads(includePorts: selectedTab == .workloads)
                await pollFastMetrics(includeGPU: true, includeThermalSensors: true, includeBatteryOnly: false, includeDisk: false)
            }
        } else {
            showToast("无法关闭 \(entry.name)（可能需要手动退出）", icon: "exclamationmark.triangle.fill", isError: true)
        }
    }

    // MARK: - Feature C: 1-Second Network Quick Check & Quick IP Addresses

    func refreshQuickIPAddresses() {
        let ips = NetworkDiagnosticService.detectIPAddresses(primaryInterface: network.primaryInterface)
        self.localIPv4 = ips.localIPv4
        self.tailscaleIPv4 = ips.tailscaleIPv4
    }

    func setPreviewIPAddresses(localIPv4: String?, tailscaleIPv4: String?) {
        self.localIPv4 = localIPv4
        self.tailscaleIPv4 = tailscaleIPv4
    }

    func copyToClipboard(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast("已复制\(label)", icon: "doc.on.doc.fill")
    }

    func runNetworkQuickCheck() {
        guard !isCheckingNetwork else { return }
        isCheckingNetwork = true
        let diag = networkDiagnostic
        let iface = network.primaryInterface
        let proxy = network.isProxyActive
        let session = popoverSessionID
        Task {
            let report = await diag.runQuickCheck(primaryInterface: iface, proxyActive: proxy)
            if self.popoverSessionID == session {
                self.networkHealthReport = report
                self.localIPv4 = report.localIPv4
                self.tailscaleIPv4 = report.tailscaleIPv4
            }
            self.isCheckingNetwork = false
        }
    }

    // MARK: - Feature A: App Uninstaller (Reversible Trash Move)

    func loadInstalledAppsIfNeeded(force: Bool = false) {
        guard !isScanningApps else { return }
        if !force && !installedApps.isEmpty { return }
        isScanningApps = true
        let svc = uninstallerService
        let session = popoverSessionID
        Task {
            let apps = await Task.detached(priority: .utility) {
                autoreleasepool { svc.scanInstalledApps() }
            }.value
            if self.popoverSessionID == session {
                self.installedApps = apps
            }
            self.isScanningApps = false
        }
    }

    func selectAppForUninstall(_ app: InstalledAppEntry) {
        selectedUninstallApp = app
        uninstallLeftovers = []
        isScanningLeftovers = true
        let svc = uninstallerService
        let targetID = app.id
        Task {
            let items = await Task.detached(priority: .userInitiated) {
                autoreleasepool { svc.scanLeftovers(for: app) }
            }.value
            if self.selectedUninstallApp?.id == targetID {
                self.uninstallLeftovers = items
                self.isScanningLeftovers = false
            }
        }
    }

    func toggleUninstallLeftover(_ item: AppLeftoverItem) {
        guard let idx = uninstallLeftovers.firstIndex(where: { $0.id == item.id }) else { return }
        uninstallLeftovers[idx].isSelected.toggle()
    }

    func cancelUninstallSelection() {
        selectedUninstallApp = nil
        uninstallLeftovers.removeAll(keepingCapacity: false)
        isScanningLeftovers = false
    }

    func executeUninstallSelectedApp() {
        guard !isUninstallingApp, let app = selectedUninstallApp else { return }
        isUninstallingApp = true
        let svc = uninstallerService
        let leftoversSnapshot = uninstallLeftovers
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                svc.uninstallToTrash(app: app, leftovers: leftoversSnapshot)
            }.value
            self.isUninstallingApp = false
            if result.ok {
                self.installedApps.removeAll { $0.id == app.id }
                self.evictCachedIcon(forKey: app.appPath)
                self.selectedUninstallApp = nil
                self.uninstallLeftovers.removeAll(keepingCapacity: false)
                self.isScanningLeftovers = false
                if let warning = result.errorMessage, !warning.isEmpty {
                    self.showToast("已移入废纸篓，释放 \(Formatters.bytes(result.freedBytes))（部分残留受权限保护）", icon: "trash.fill")
                } else {
                    self.showToast("已移入废纸篓，释放 \(Formatters.bytes(result.freedBytes))", icon: "trash.fill")
                }
                await self.pollFastMetrics(includeGPU: false, includeThermalSensors: false, includeBatteryOnly: false, includeDisk: true)
            } else {
                let msg = result.errorMessage ?? "卸载失败，请检查应用权限"
                self.showToast(msg, icon: "exclamationmark.triangle.fill", isError: true)
            }
        }
    }

    func appIconForUninstaller(_ appPath: String) -> NSImage {
        if let cached = iconCache[appPath] {
            return cached
        }
        let thumb: NSImage = autoreleasepool {
            let raw = uninstallerService.appIcon(for: appPath)
            return downsampleIcon(raw, pointSize: 18)
        }
        storeCachedIcon(thumb, forKey: appPath)
        return thumb
    }

    func openPortInBrowser(_ port: ListeningPortEntry) {
        if let url = URL(string: "http://127.0.0.1:\(port.port)") {
            NSWorkspace.shared.open(url)
            showToast("已在浏览器打开 localhost:\(port.port)", icon: "safari")
        }
    }

    func killPortProcess(_ port: ListeningPortEntry) {
        let ok = workloadService.terminateProcess(pid: port.pid, force: false)
        if ok {
            showToast("已释放端口 :\(port.port)（\(port.processName)）", icon: "checkmark.circle.fill")
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                await refreshWorkloads()
            }
        } else {
            showToast("无法结束 \(port.processName)（可能需要管理员权限）", icon: "exclamationmark.triangle.fill", isError: true)
        }
    }

    func copyLocalIP() {
        let ip = localIPv4 ?? (network.localIPv4.isEmpty ? "127.0.0.1" : network.localIPv4)
        copyToClipboard(ip, label: "内网 IP")
    }

    func flushDNS() {
        let svc = workloadService
        Task {
            let ok = await Task.detached(priority: .userInitiated) {
                svc.flushDNSCache()
            }.value
            if ok {
                showToast("已刷新本地 DNS 缓存", icon: "network")
            } else {
                showToast("DNS 刷新失败", icon: "exclamationmark.triangle.fill", isError: true)
            }
        }
    }

    func diagnosticsReport() -> String {
        let screensDesc = NSScreen.screens.enumerated().map { idx, s in
            "Screen \(idx): frame=\(s.frame) auxRight=\(String(describing: s.auxiliaryTopRightArea))"
        }.joined(separator: "\n")
        let hiderGeo = onBarHiderDiagnosticsRequest?() ?? "n/a"
        let lanIP = localIPv4 ?? network.localIPv4
        let tsIP = tailscaleIPv4 ?? "none"
        return """
        PulseBar v\(AppUpdateController.currentVersion) Diagnostics
        Hardware: \(hardware.chipName) (\(hardware.coreCount) cores, \(Formatters.bytes(hardware.totalMemoryBytes, decimals: 0)))
        OS: \(hardware.macOSVersion)
        Footprint: \(Formatters.bytes(selfFootprint.memoryBytes)) | CPU \(String(format: "%.1f%%", selfFootprint.cpuPercent))
        Network: \(network.primaryInterface) IP=\(lanIP) Tailscale=\(tsIP) Proxy=\(network.proxySummary)
        UnifiedAuth: installed=\(privilegedHelper.isAuthorized)
        BatteryLimit: backend=\(batteryLimit.backend.rawValue) enabled=\(batteryLimit.isEnabled) auth=\(batteryLimit.isAuthorized) unsupported=\(batteryLimit.isHardwareUnsupported) key=\(batteryLimit.activeSMCKey) probe=\(batteryLimit.lastSMCProbeNote) limit=\(batteryLimit.chargeLimit)% sailing=\(batteryLimit.sailingDelta)%
        ClamshellSleep: \(clamshellSleep.diagnosticsSummary)
        BarHider: enabled=\(barHiderEnabled) collapsed=\(barHiderIsCollapsed) nativeMenuBarAgent=\(hasSystemNativeBarHider) \(hiderGeo)
        \(screensDesc)
        """
    }

    func copyDiagnosticsReport() {
        let report = diagnosticsReport()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        showToast("已复制系统诊断报告到剪贴板", icon: "doc.on.clipboard.fill")
    }

    func scanCleanupAndLaunchItems() async {
        isScanningCleanup = true
        isScanningLaunchItems = true
        let svc = workloadService

        let (targets, items) = await Task.detached(priority: .utility) {
            autoreleasepool {
                (svc.scanCleanupTargets(), svc.scanLaunchItems())
            }
        }.value

        self.cleanupTargets = targets
        self.cachedCleanableBytes = targets.filter { !$0.requiresFullDiskAccess }.reduce(0) { $0 + $1.sizeBytes }
        self.launchItems = items
        self.lastCleanupScan = Date()
        self.isScanningCleanup = false
        self.isScanningLaunchItems = false
    }

    // MARK: - Interactive Actions

    func icon(for process: ProcessEntry) -> NSImage {
        if let cached = iconCache[process.path] { return cached }
        let thumb: NSImage = autoreleasepool {
            let raw: NSImage
            if let running = NSRunningApplication(processIdentifier: process.id), let appIcon = running.icon {
                raw = appIcon
            } else if let appRange = process.path.range(of: ".app") {
                let appBundlePath = String(process.path[..<appRange.upperBound])
                raw = NSWorkspace.shared.icon(forFile: appBundlePath)
            } else {
                raw = NSWorkspace.shared.icon(forFile: process.path)
            }
            // Downsample multi-rep 1024x1024 .icns bitmaps immediately to a single 36x36px (@2x 18pt) CGImage (~5 KB)
            return downsampleIcon(raw, pointSize: 18)
        }
        storeCachedIcon(thumb, forKey: process.path)
        return thumb
    }

    private func storeCachedIcon(_ image: NSImage, forKey key: String) {
        if iconCache[key] == nil {
            while iconCache.count >= Self.maxIconCacheEntries, !iconCacheOrder.isEmpty {
                let oldest = iconCacheOrder.removeFirst()
                iconCache.removeValue(forKey: oldest)
            }
            iconCacheOrder.append(key)
        }
        iconCache[key] = image
    }

    private func evictCachedIcon(forKey key: String) {
        iconCache.removeValue(forKey: key)
        iconCacheOrder.removeAll { $0 == key }
    }

    private func downsampleIcon(_ source: NSImage, pointSize: CGFloat) -> NSImage {
        autoreleasepool {
            let size = NSSize(width: pointSize, height: pointSize)
            let px = max(1, Int((pointSize * 2.0).rounded()))
            guard let ctx = CGContext(
                data: nil,
                width: px,
                height: px,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: Self.iconColorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return source
            }
            ctx.scaleBy(x: 2.0, y: 2.0)
            ctx.interpolationQuality = .high

            NSGraphicsContext.saveGraphicsState()
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.current = nsCtx
            source.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1.0)
            NSGraphicsContext.restoreGraphicsState()

            guard let cgImage = ctx.makeImage() else {
                return source
            }
            return NSImage(cgImage: cgImage, size: size)
        }
    }

    func quitProcess(_ entry: ProcessEntry, force: Bool = false) {
        guard !entry.isProtected else {
            showToast("系统关键进程受保护，无法结束", icon: "shield.lefthalf.filled", isError: true)
            return
        }
        let ok = workloadService.terminateProcess(pid: entry.id, force: force)
        if ok {
            frozenProcessOrder = nil
            showToast(force ? "已强制结束 \(entry.name)" : "已请求退出 \(entry.name)", icon: "checkmark.circle.fill")
            Task {
                try? await Task.sleep(for: .milliseconds(650))
                await refreshWorkloads()
                await pollFastMetrics(includeGPU: true, includeThermalSensors: true, includeBatteryOnly: false, includeDisk: false)
            }
        } else {
            showToast("无法结束 \(entry.name)（可能需要管理员权限）", icon: "exclamationmark.triangle.fill", isError: true)
        }
    }

    func unloadOllama(_ model: OllamaModelEntry) {
        unloadingOllamaModel = model.name
        let svc = workloadService
        Task {
            let ok = await svc.unloadOllamaModel(name: model.name)
            self.unloadingOllamaModel = nil
            if ok {
                self.quickOptimizeResult?.ollamaModels.removeAll { $0.name == model.name }
                self.showToast("已卸载 \(model.name)，释放约 \(Formatters.bytes(model.vramBytes))", icon: "sparkles")
                try? await Task.sleep(for: .milliseconds(450))
                await self.refreshWorkloads()
                await self.pollFastMetrics(includeGPU: true, includeThermalSensors: true, includeBatteryOnly: false, includeDisk: false)
            } else {
                self.showToast("卸载模型失败，请确认 Ollama 正在运行", icon: "xmark.circle.fill", isError: true)
            }
        }
    }

    func dockerAction(_ container: DockerContainerEntry, action: String) {
        busyContainerID = container.id
        let svc = workloadService
        Task {
            let ok = await Task.detached(priority: .userInitiated) {
                svc.dockerContainerAction(id: container.id, action: action)
            }.value
            self.busyContainerID = nil
            if ok {
                let verb = action == "stop" ? "已停止" : (action == "start" ? "已启动" : "已重启")
                self.showToast("\(verb)容器 \(container.name)", icon: "shippingbox.fill")
                await self.refreshWorkloads()
            } else {
                self.showToast("容器操作失败", icon: "xmark.circle.fill", isError: true)
            }
        }
    }

    func cleanTarget(_ target: CleanupTarget) {
        if target.requiresFullDiskAccess {
            openFullDiskAccessSettings()
            return
        }
        guard let idx = cleanupTargets.firstIndex(where: { $0.id == target.id }) else { return }
        cleanupTargets[idx].isCleaning = true
        let svc = workloadService
        Task {
            let freed = await Task.detached(priority: .userInitiated) {
                svc.cleanTarget(target)
            }.value
            await self.scanCleanupAndLaunchItems()
            await self.pollFastMetrics(includeGPU: false, includeThermalSensors: false, includeBatteryOnly: false, includeDisk: true)
            if freed > 0 {
                self.showToast("已清理「\(target.title)」，释放 \(Formatters.diskBytes(freed))", icon: "sparkles")
            } else {
                self.showToast("「\(target.title)」已很干净", icon: "checkmark.circle.fill")
            }
        }
    }

    func cleanAllSafeTargets() {
        let targets = cleanupTargets.filter { !$0.requiresFullDiskAccess && $0.sizeBytes > 0 }
        guard !targets.isEmpty else {
            showToast("暂无可清理缓存", icon: "checkmark.circle.fill")
            return
        }
        isScanningCleanup = true
        let svc = workloadService
        Task {
            let totalFreed = await Task.detached(priority: .userInitiated) {
                targets.reduce(UInt64(0)) { $0 + svc.cleanTarget($1) }
            }.value
            await self.scanCleanupAndLaunchItems()
            await self.pollFastMetrics(includeGPU: false, includeThermalSensors: false, includeBatteryOnly: false, includeDisk: true)
            self.showToast("一键清理完成，共释放 \(Formatters.diskBytes(totalFreed))", icon: "sparkles")
        }
    }

    func openTrashInFinder() {
        let trashURL = URL(fileURLWithPath: NSHomeDirectory() + "/.Trash")
        NSWorkspace.shared.open(trashURL)
        showToast("已在访达打开废纸篓", icon: "trash")
    }

    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
            showToast("请在「完全磁盘访问权限」中添加 PulseBar", icon: "lock.open.fill")
        }
    }

    func openSystemLoginItemsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
            showToast("已打开系统登录项设置", icon: "gearshape")
        }
    }

    private func ensureUnifiedAuthorization() async -> Bool {
        privilegedHelper.syncStatus()
        if privilegedHelper.isAuthorized {
            return true
        }
        return await withCheckedContinuation { continuation in
            privilegedHelper.requestAuthorization { ok in
                continuation.resume(returning: ok)
            }
        }
    }

    func toggleLaunchItem(_ item: BackgroundLaunchItem) {
        guard busyLaunchItemID == nil else { return }
        busyLaunchItemID = item.id
        let svc = workloadService
        let enable = (item.status == .disabled)

        if item.scope == .userAgent {
            Task {
                let ok = await Task.detached(priority: .userInitiated) {
                    svc.toggleUserLaunchItem(item)
                }.value
                await self.scanCleanupAndLaunchItems()
                self.busyLaunchItemID = nil
                if ok {
                    self.showToast(enable ? "已开启 \(item.displayName)" : "已关闭 \(item.displayName)", icon: "power")
                } else {
                    self.showToast("操作 \(item.displayName) 失败", icon: "exclamationmark.triangle.fill", isError: true)
                }
            }
        } else {
            Task {
                if !self.privilegedHelper.isAuthorized {
                    let authorized = await self.ensureUnifiedAuthorization()
                    guard authorized else {
                        self.busyLaunchItemID = nil
                        return
                    }
                }
                let result = await Task.detached(priority: .userInitiated) {
                    svc.setSystemLaunchItemEnabled(item, enable: enable)
                }.value
                if result.ok {
                    await self.scanCleanupAndLaunchItems()
                    self.busyLaunchItemID = nil
                    self.showToast(enable ? "已开启 \(item.displayName)" : "已关闭 \(item.displayName)", icon: "checkmark.circle.fill")
                } else {
                    self.busyLaunchItemID = nil
                    let msg = result.message.isEmpty ? "操作已取消或未获管理员授权" : result.message
                    self.showToast(msg, icon: "exclamationmark.triangle.fill", isError: true)
                }
            }
        }
    }

    func disableAllRedundantLaunchItems() {
        guard !isBatchDisablingLaunchItems else { return }
        let redundant = actionableRedundantLaunchItems
        guard !redundant.isEmpty else {
            showToast("没有待精简的后台自启项", icon: "checkmark.circle.fill")
            return
        }

        isBatchDisablingLaunchItems = true
        let userItems = redundant.filter { $0.scope == .userAgent }
        let systemItems = redundant.filter { $0.scope != .userAgent }
        let svc = workloadService

        Task {
            var disabledUserCount = 0
            if !userItems.isEmpty {
                disabledUserCount = await Task.detached(priority: .userInitiated) {
                    userItems.reduce(0) { acc, item in
                        acc + (svc.toggleUserLaunchItem(item) ? 1 : 0)
                    }
                }.value
            }

            var sysResult: (ok: Bool, count: Int, message: String) = (true, 0, "")
            var skippedSystemDueToAuth = false
            if !systemItems.isEmpty {
                if !self.privilegedHelper.isAuthorized {
                    let authorized = await self.ensureUnifiedAuthorization()
                    if !authorized {
                        skippedSystemDueToAuth = true
                    }
                }
                if !skippedSystemDueToAuth {
                    sysResult = await Task.detached(priority: .userInitiated) {
                        svc.disableSystemLaunchItemsBatch(systemItems)
                    }.value
                }
            }

            await self.scanCleanupAndLaunchItems()
            self.isBatchDisablingLaunchItems = false

            let totalDisabled = disabledUserCount + (sysResult.ok ? sysResult.count : 0)
            if totalDisabled > 0 {
                self.showToast("已一键停用 \(totalDisabled) 个冗余后台项", icon: "checkmark.circle.fill")
            } else if skippedSystemDueToAuth {
                // Toast already displayed by privilegedHelper.requestAuthorization
            } else if !sysResult.ok {
                let msg = sysResult.message.isEmpty ? "已取消管理员授权" : sysResult.message
                self.showToast(msg, icon: "exclamationmark.triangle.fill", isError: true)
            } else {
                self.showToast("未发现可停用的冗余项", icon: "info.circle")
            }
        }
    }

    func copyAllRedundantSudoCommands() {
        let sysItems = actionableRedundantLaunchItems.filter { $0.scope != .userAgent }
        guard !sysItems.isEmpty else {
            showToast("没有待清理的系统级冗余项", icon: "checkmark.circle.fill")
            return
        }
        let cmd = workloadService.batchSudoDisableCommand(for: sysItems)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        batchCopiedAllSudo = true
        showToast("已复制全部 \(sysItems.count) 条系统级禁用命令到剪贴板", icon: "doc.on.clipboard.fill")
        Task {
            try? await Task.sleep(for: .seconds(2.0))
            self.batchCopiedAllSudo = false
        }
    }

    func revealInFinder(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = enabled
            showToast(enabled ? "已开启开机自启" : "已关闭开机自启", icon: "checkmark.circle.fill")
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            showToast("请将 PulseBar.app 移入「应用程序」后再开启开机自启", icon: "info.circle", isError: true)
        }
    }

    func toggleBarHiderCollapsed() {
        onBarHiderToggleRequest?()
    }

    func resetBarHiderPositions() {
        onBarHiderResetRequest?()
    }

    func showToast(_ message: String, icon: String, isError: Bool = false) {
        let notice = ToastNotice(message: message, icon: icon, isError: isError)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            toast = notice
        }
        Task {
            try? await Task.sleep(for: .seconds(2.8))
            if toast == notice {
                withAnimation(.easeOut(duration: 0.25)) {
                    toast = nil
                }
            }
        }
    }
}

private final class WorkspaceObserverBag: @unchecked Sendable {
    private var entries: [(token: NSObjectProtocol, center: NotificationCenter)] = []

    func add(_ token: NSObjectProtocol, center: NotificationCenter) {
        entries.append((token, center))
    }

    deinit {
        for entry in entries {
            entry.center.removeObserver(entry.token)
        }
    }
}
