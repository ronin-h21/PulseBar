import Foundation
import SwiftUI
import AppKit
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

    // Time-series history (ring buffers of 36 points)
    var cpuHistory: [MetricPoint] = []
    var memoryHistory: [MetricPoint] = []
    var gpuHistory: [MetricPoint] = []
    var netDownHistory: [MetricPoint] = []
    var netUpHistory: [MetricPoint] = []
    private var sampleCounter: Int = 0
    let maxHistory = 36

    // Workloads & Cleanup
    var processes: [ProcessEntry] = []
    var listeningPorts: [ListeningPortEntry] = []
    var isOllamaReachable: Bool = false
    var ollamaModels: [OllamaModelEntry] = []
    var dockerContainers: [DockerContainerEntry] = []
    var cleanupTargets: [CleanupTarget] = []
    var launchItems: [BackgroundLaunchItem] = []

    // Native System Switches, Battery Charge Limiter, Global Hotkeys & Native Updater (event-driven, zero daemon)
    let switches = SwitchController()
    let batteryLimit = BatteryChargeController()
    let hotkeys = GlobalHotkeyManager()
    let updater = AppUpdateController()

    var isScanningCleanup = false
    var isScanningLaunchItems = false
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
                let stale = lastCleanupScan.map { Date().timeIntervalSince($0) > 20 } ?? true
                if stale && !isScanningCleanup {
                    Task { await scanCleanupAndLaunchItems() }
                }
            } else if selectedTab == .workloads {
                Task { await refreshWorkloads() }
            } else if selectedTab == .switches {
                switches.syncAllStates(includeBluetooth: true)
                batteryLimit.refreshAuthorizationState()
            }
        }
    }
    var processSortMode: ProcessSortMode = .cpu {
        didSet { frozenProcessOrder = nil }
    }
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
                Task { await pollFastMetrics(includeGPU: true, includeThermal: showTempInMenuBar || showBatInMenuBar, includeDisk: false) }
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
                Task { await pollFastMetrics(includeGPU: false, includeThermal: true, includeDisk: false) }
            }
        }
    }
    var showBatInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(showBatInMenuBar, forKey: "PulseBar.showBatInMenuBar")
            if showBatInMenuBar && menuBarMinimalMode { menuBarMinimalMode = false }
            onStatusBarUpdate?()
            if showBatInMenuBar {
                Task { await pollFastMetrics(includeGPU: false, includeThermal: true, includeDisk: false) }
            }
        }
    }
    var globalHotkeysEnabled: Bool {
        didSet {
            UserDefaults.standard.set(globalHotkeysEnabled, forKey: "PulseBar.globalHotkeysEnabled")
            hotkeys.setEnabled(globalHotkeysEnabled)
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
    private let pollQueue = DispatchQueue(label: "com.pulsebar.app.poll", qos: .utility)
    private var dispatchTimer: DispatchSourceTimer?
    private var isSleeping = false
    private var tickCount = 0
    private var lastCleanupScan: Date? = nil
    private var isPollingMetrics = false

    // Cached App Icons by path
    private var iconCache: [String: NSImage] = [:]

    init() {
        let defaults = UserDefaults.standard
        let savedInterval = defaults.double(forKey: "PulseBar.refreshInterval")
        self.refreshInterval = savedInterval >= 1.5 ? savedInterval : 3.0

        // Migrate legacy menuBarStyle if modular keys not set yet
        let legacyStyle = defaults.string(forKey: "PulseBar.menuBarStyle")
        if defaults.object(forKey: "PulseBar.menuBarMinimalMode") != nil {
            self.menuBarMinimalMode = defaults.bool(forKey: "PulseBar.menuBarMinimalMode")
        } else {
            self.menuBarMinimalMode = (legacyStyle == MenuBarDisplayStyle.minimal.rawValue)
        }
        self.showCPUInMenuBar = defaults.object(forKey: "PulseBar.showCPUInMenuBar") != nil ? defaults.bool(forKey: "PulseBar.showCPUInMenuBar") : true
        self.showMemInMenuBar = defaults.object(forKey: "PulseBar.showMemInMenuBar") != nil ? defaults.bool(forKey: "PulseBar.showMemInMenuBar") : true
        if defaults.object(forKey: "PulseBar.showGPUInMenuBar") != nil {
            self.showGPUInMenuBar = defaults.bool(forKey: "PulseBar.showGPUInMenuBar")
        } else {
            self.showGPUInMenuBar = (legacyStyle == MenuBarDisplayStyle.pro.rawValue)
        }
        self.showNetInMenuBar = defaults.object(forKey: "PulseBar.showNetInMenuBar") != nil ? defaults.bool(forKey: "PulseBar.showNetInMenuBar") : true
        self.showTempInMenuBar = defaults.object(forKey: "PulseBar.showTempInMenuBar") != nil ? defaults.bool(forKey: "PulseBar.showTempInMenuBar") : false
        self.showBatInMenuBar = defaults.object(forKey: "PulseBar.showBatInMenuBar") != nil ? defaults.bool(forKey: "PulseBar.showBatInMenuBar") : false
        self.globalHotkeysEnabled = defaults.object(forKey: "PulseBar.globalHotkeysEnabled") != nil ? defaults.bool(forKey: "PulseBar.globalHotkeysEnabled") : true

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
        self.batteryLimit.onToast = { [weak self] msg, icon, isErr in
            self?.showToast(msg, icon: icon, isError: isErr)
        }
        self.updater.onToast = { [weak self] msg, icon, isErr in
            self?.showToast(msg, icon: icon, isError: isErr)
        }
        self.hotkeys.onTrigger = { [weak self] action in
            self?.handleGlobalHotkey(action)
        }
        if self.globalHotkeysEnabled {
            self.hotkeys.setEnabled(true)
        }

        observeSleepNotifications()
        // Prime initial ticks so first CPU/Net reading isn't zero — ZERO subprocesses on boot!
        _ = sysCollector.readCPU()
        _ = sysCollector.readNetwork()

        Task {
            try? await Task.sleep(for: .milliseconds(250))
            let needGPU = (!menuBarMinimalMode && showGPUInMenuBar)
            let needTherm = (!menuBarMinimalMode && (showTempInMenuBar || showBatInMenuBar)) || batteryLimit.isEnabled
            await pollFastMetrics(includeGPU: needGPU, includeThermal: needTherm, includeDisk: false)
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
        batteryLimit.refreshAuthorizationState()
        if selectedTab == .switches {
            switches.syncAllStates(includeBluetooth: true)
        }
        Task {
            await pollFastMetrics(includeGPU: true, includeThermal: true, includeDisk: true)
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
        isPopoverOpen = false
        frozenProcessOrder = nil
        // Immediately drop transient UI/process caches so idle RAM stays rock-bottom
        iconCache.removeAll(keepingCapacity: false)
        processes.removeAll(keepingCapacity: false)
        listeningPorts.removeAll(keepingCapacity: false)
        switches.onPopoverClosed()
    }

    func manualRefresh() {
        Task {
            await pollFastMetrics(includeGPU: true, includeThermal: true, includeDisk: true)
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

                let isOverviewVisible = self.isPopoverOpen && self.selectedTab == .overview
                let needGPU = isOverviewVisible || (!self.menuBarMinimalMode && self.showGPUInMenuBar)
                let needBatteryCheck = self.batteryLimit.isEnabled && !self.batteryLimit.isHardwareUnsupported && (self.tickCount % 10 == 0)
                let needThermal = isOverviewVisible || (!self.menuBarMinimalMode && (self.showTempInMenuBar || self.showBatInMenuBar)) || needBatteryCheck
                let needDisk = isOverviewVisible && (self.tickCount % 3 == 0)

                await self.pollFastMetrics(
                    includeGPU: needGPU,
                    includeThermal: needThermal,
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
            }
        }
        timer.resume()
        dispatchTimer = timer
    }

    private func observeSleepNotifications() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.isSleeping = true }
        }
        nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.isSleeping = false
                await self?.pollFastMetrics(includeGPU: true, includeThermal: true, includeDisk: true)
            }
        }
    }

    // MARK: - Telemetry Polling

    private func pollFastMetrics(includeGPU: Bool, includeThermal: Bool, includeDisk: Bool) async {
        guard !isPollingMetrics else { return }
        isPollingMetrics = true
        defer { isPollingMetrics = false }

        let sys = sysCollector
        let silicon = siliconCollector

        let snapshot = await Task.detached(priority: .utility) {
            autoreleasepool {
                let cpuVal = sys.readCPU()
                let memVal = sys.readMemory()
                let netVal = sys.readNetwork()
                let upVal = sys.readUptime()
                let selfVal = sys.readSelfFootprint()

                let gpuVal: GPUMetrics? = includeGPU ? silicon.readGPU() : nil
                let thermVal: ThermalAndPowerMetrics? = includeThermal ? silicon.readThermalAndPower() : nil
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
            self.thermal = t
            self.batteryLimit.evaluate(thermal: t)
        }
        if let d = snapshot.7 { self.disk = d }

        sampleCounter += 1
        appendHistory(&cpuHistory, value: cpu.totalPercent)
        appendHistory(&memoryHistory, value: memory.pressurePercent)
        appendHistory(&gpuHistory, value: gpu.deviceUtilization)
        appendHistory(&netDownHistory, value: network.downloadBytesPerSec / 1024.0)
        appendHistory(&netUpHistory, value: network.uploadBytesPerSec / 1024.0)

        onStatusBarUpdate?()
    }

    private func appendHistory(_ array: inout [MetricPoint], value: Double) {
        array.append(MetricPoint(id: sampleCounter, value: value))
        if array.count > maxHistory {
            array.removeFirst(array.count - maxHistory)
        }
    }

    func refreshWorkloads(includePorts: Bool = true) async {
        let svc = workloadService
        async let ollamaTask = svc.fetchOllamaStatus()
        let (procs, containers, ports) = await Task.detached(priority: .utility) {
            (svc.fetchProcesses(), svc.fetchDockerContainers(), includePorts ? svc.fetchListeningPorts() : [])
        }.value
        let ollama = await ollamaTask

        self.processes = procs
        self.dockerContainers = containers
        if includePorts {
            self.listeningPorts = ports
        }
        self.isOllamaReachable = ollama.isReachable
        self.ollamaModels = ollama.models
    }

    /// Lightweight overview summary refresh (skips heavy `ps` + `lsof` scans when user is just checking Overview).
    private func refreshOverviewServicesOnly() async {
        let svc = workloadService
        async let ollamaTask = svc.fetchOllamaStatus()
        let containers = await Task.detached(priority: .utility) {
            svc.fetchDockerContainers()
        }.value
        let ollama = await ollamaTask
        self.dockerContainers = containers
        self.isOllamaReachable = ollama.isReachable
        self.ollamaModels = ollama.models
    }

    // MARK: - Global Hotkeys, Ports, Network & Diagnostics Helpers

    private func handleGlobalHotkey(_ action: GlobalHotkeyAction) {
        switch action {
        case .toggleMicMute:
            switches.toggle(.muteMic)
        case .toggleKeepAwake:
            switches.toggle(.keepAwake)
        case .toggleHideDesktop:
            switches.toggle(.hideDesktop)
        case .cleanScreen:
            switches.triggerScene(.cleanScreen)
        }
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
        let ip = network.localIPv4.isEmpty ? "127.0.0.1" : network.localIPv4
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ip, forType: .string)
        showToast("已复制本机 IP：\(ip)", icon: "doc.on.clipboard")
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

    func copyDiagnosticsReport() {
        let screensDesc = NSScreen.screens.enumerated().map { idx, s in
            "Screen \(idx): frame=\(s.frame) auxRight=\(String(describing: s.auxiliaryTopRightArea))"
        }.joined(separator: "\n")
        let hiderGeo = onBarHiderDiagnosticsRequest?() ?? "n/a"
        let report = """
        PulseBar v\(AppUpdateController.currentVersion) Diagnostics
        Hardware: \(hardware.chipName) (\(hardware.coreCount) cores, \(Formatters.bytes(hardware.totalMemoryBytes, decimals: 0)))
        OS: \(hardware.macOSVersion)
        Footprint: \(Formatters.bytes(selfFootprint.memoryBytes)) | CPU \(String(format: "%.1f%%", selfFootprint.cpuPercent))
        Network: \(network.primaryInterface) IP=\(network.localIPv4) Proxy=\(network.proxySummary)
        BatteryLimit: enabled=\(batteryLimit.isEnabled) auth=\(batteryLimit.isAuthorized) unsupported=\(batteryLimit.isHardwareUnsupported) key=\(batteryLimit.activeSMCKey) probe=\(batteryLimit.lastSMCProbeNote) limit=\(batteryLimit.chargeLimit)% sailing=\(batteryLimit.sailingDelta)%
        BarHider: enabled=\(barHiderEnabled) collapsed=\(barHiderIsCollapsed) nativeMenuBarAgent=\(hasSystemNativeBarHider) \(hiderGeo)
        \(screensDesc)
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        showToast("已复制系统诊断报告到剪贴板", icon: "doc.on.clipboard.fill")
    }

    func scanCleanupAndLaunchItems() async {
        isScanningCleanup = true
        isScanningLaunchItems = true
        let svc = workloadService

        let (targets, items) = await Task.detached(priority: .utility) {
            (svc.scanCleanupTargets(), svc.scanLaunchItems())
        }.value

        self.cleanupTargets = targets
        self.launchItems = items
        self.lastCleanupScan = Date()
        self.isScanningCleanup = false
        self.isScanningLaunchItems = false
    }

    // MARK: - Interactive Actions

    func icon(for process: ProcessEntry) -> NSImage {
        if let cached = iconCache[process.path] { return cached }
        let raw: NSImage
        if let running = NSRunningApplication(processIdentifier: process.id), let appIcon = running.icon {
            raw = appIcon
        } else if let appRange = process.path.range(of: ".app") {
            let appBundlePath = String(process.path[..<appRange.upperBound])
            raw = NSWorkspace.shared.icon(forFile: appBundlePath)
        } else {
            raw = NSWorkspace.shared.icon(forFile: process.path)
        }
        // Downsample 1024x1024 .icns bitmaps to crisp 36x36px (@2x 18pt) -> cuts icon RAM from ~56 MB to ~70 KB!
        let thumb = downsampleIcon(raw, pointSize: 18)
        iconCache[process.path] = thumb
        return thumb
    }

    private func downsampleIcon(_ source: NSImage, pointSize: CGFloat) -> NSImage {
        let size = NSSize(width: pointSize, height: pointSize)
        let px = Int(pointSize * 2)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return source
        }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            source.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1.0)
        }
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: size)
        out.addRepresentation(rep)
        return out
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
                await pollFastMetrics(includeGPU: true, includeThermal: true, includeDisk: false)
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
                self.showToast("已卸载 \(model.name)，释放约 \(Formatters.bytes(model.vramBytes))", icon: "sparkles")
                try? await Task.sleep(for: .milliseconds(450))
                await self.refreshWorkloads()
                await self.pollFastMetrics(includeGPU: true, includeThermal: true, includeDisk: false)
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
            await self.pollFastMetrics(includeGPU: false, includeThermal: false, includeDisk: true)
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
            await self.pollFastMetrics(includeGPU: false, includeThermal: false, includeDisk: true)
            self.showToast("一键清理完成，共释放 \(Formatters.diskBytes(totalFreed))", icon: "sparkles")
        }
    }

    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
            showToast("请在「完全磁盘访问权限」中添加 PulseBar", icon: "lock.open.fill")
        }
    }

    func toggleLaunchItem(_ item: BackgroundLaunchItem) {
        if item.scope == .userAgent {
            let svc = workloadService
            Task {
                _ = await Task.detached(priority: .userInitiated) {
                    svc.toggleUserLaunchItem(item)
                }.value
                await self.scanCleanupAndLaunchItems()
                self.showToast(item.status == .disabled ? "已启用 \(item.displayName)" : "已禁用 \(item.displayName)", icon: "power")
            }
        } else {
            let cmd = workloadService.sudoDisableCommand(for: item)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(cmd, forType: .string)
            copiedLaunchItemID = item.id
            showToast("系统级需 sudo：已复制禁用命令，粘贴到终端即可", icon: "doc.on.clipboard")
            Task {
                try? await Task.sleep(for: .seconds(1.8))
                if self.copiedLaunchItemID == item.id {
                    self.copiedLaunchItemID = nil
                }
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
