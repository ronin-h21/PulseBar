import SwiftUI
import AppKit
import Darwin

// MARK: - Ultra-Light Pure AppKit Entry Point (Zero Idle SwiftUI Scene / Metal Overhead)

@main
enum PulseBarMain {
    static func main() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--smc-charge"), idx + 1 < args.count {
            let code = SMCChargeCLI.run(action: args[idx + 1])
            exit(code)
        }
        if let idx = args.firstIndex(of: "--render-previews"), idx + 1 < args.count {
            let outDir = args[idx + 1]
            MainActor.assumeIsolated {
                _ = NSApplication.shared
                PreviewDumper.dumpAll(to: outDir)
            }
            exit(0)
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = StatusBarController()
        app.delegate = delegate
        app.run()
    }
}

// MARK: - Key-Capable Borderless Floating Card NSPanel (Replaces NSPopover to avoid macOS 27 Liquid Glass graphics bloat)

private final class FloatingCardPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // ESC
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }
}

// MARK: - Status Bar Controller (Borderless Floating Card NSPanel + Zero-Leak Memory Relief)

@MainActor
final class StatusBarController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private static let cardSize = NSSize(width: 448, height: 596)

    private var statusItem: NSStatusItem!
    private var barHider: MenuBarHiderController!
    private var cardPanel: FloatingCardPanel?
    private var vm: PulseViewModel!
    private var eventMonitor: Any?
    private var isClosingCard: Bool = false
    private var lastRenderSignature: MenuBarRenderer.RenderSignature?
    private var postCloseReliefWorkItem: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        vm = PulseViewModel()

        // 1) Main PulseBar monitor status item (created & rendered FIRST so macOS reserves its width on the right)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "PulseBar.main"
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleStatusBarClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
        }
        refreshStatusBarImage()

        // 2) Native Menu Bar Icon Hider (created AFTER main item has its real width)
        barHider = MenuBarHiderController()
        let hasUsedHiderBefore = UserDefaults.standard.bool(forKey: "PulseBar.barHiderUsedBefore")
        let initialCollapsed = hasUsedHiderBefore ? vm.barHiderStartCollapsed : false
        barHider.onStateChanged = { [weak self] collapsed in
            self?.vm.barHiderIsCollapsed = collapsed
            if collapsed {
                UserDefaults.standard.set(true, forKey: "PulseBar.barHiderUsedBefore")
            }
        }
        barHider.onAutoCollapseChanged = { [weak self] sec in
            guard let self else { return }
            if self.vm.barHiderAutoCollapseSec != sec {
                self.vm.barHiderAutoCollapseSec = sec
            }
        }
        barHider.onDisableRequested = { [weak self] in
            self?.vm.barHiderEnabled = false
        }
        barHider.onOpenSettingsRequested = { [weak self] in
            guard let self, let btn = self.statusItem.button else { return }
            self.vm.selectedTab = .settings
            self.openCard(relativeTo: btn)
        }
        barHider.onNotice = { [weak self] msg, icon, isErr in
            self?.vm.showToast(msg, icon: icon, isError: isErr)
        }
        barHider.configure(
            enabled: vm.barHiderEnabled,
            startCollapsed: initialCollapsed,
            autoCollapseSeconds: vm.barHiderAutoCollapseSec,
            mainStatusItem: statusItem
        )

        vm.onStatusBarUpdate = { [weak self] in
            self?.refreshStatusBarImage()
        }
        vm.onAppearanceChange = { [weak self] mode in
            self?.cardPanel?.appearance = mode.nsAppearance
        }
        vm.onBarHiderConfigChange = { [weak self] enabled, autoSec in
            guard let self else { return }
            self.barHider.autoCollapseSeconds = autoSec
            if enabled && !self.barHider.isEnabled {
                // Start expanded when freshly enabled so user immediately sees │ and ›
                self.barHider.enable(startCollapsed: false)
            } else if !enabled && self.barHider.isEnabled {
                self.barHider.disable()
            }
        }
        vm.onBarHiderToggleRequest = { [weak self] in
            self?.barHider.toggle()
        }
        vm.onBarHiderResetRequest = { [weak self] in
            self?.barHider.resetPositions()
        }
        vm.onBarHiderDiagnosticsRequest = { [weak self] in
            self?.barHider.diagnosticSummary ?? "nil"
        }
        vm.onClosePopover = { [weak self] in
            self?.closeCard()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        closeCard(immediate: true)
        vm?.clamshellSleep.onAppTerminate()
        vm?.batteryLimit.restoreChargingOnQuit()
    }

    // Zero-allocation value-type dirty check: 0 CoreGraphics draws & 0 NSImage allocations if unchanged
    private func refreshStatusBarImage() {
        let cfg = vm.menuBarConfig
        let scale = statusItem.button?.window?.backingScaleFactor
            ?? NSScreen.main?.backingScaleFactor
            ?? 2.0
        let effectiveName = statusItem.button?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        let isDark = (effectiveName == .darkAqua)

        let signature = MenuBarRenderer.RenderSignature(
            config: cfg,
            cpuPercent: vm.cpu.totalPercent,
            memPercent: vm.memory.pressurePercent,
            gpuPercent: vm.gpu.deviceUtilization,
            gpuAvailable: vm.gpu.available,
            tempC: vm.thermal.socPeakTempC,
            downBytesPerSec: vm.network.downloadBytesPerSec,
            hasBattery: vm.thermal.hasBattery,
            batteryPercent: vm.thermal.batteryPercent,
            isCharging: vm.thermal.isCharging,
            scale: scale,
            isDarkAppearance: isDark
        )

        guard signature != lastRenderSignature else { return }
        lastRenderSignature = signature

        autoreleasepool {
            let img = MenuBarRenderer.render(
                config: cfg,
                cpuPercent: vm.cpu.totalPercent,
                memPercent: vm.memory.pressurePercent,
                gpuPercent: vm.gpu.deviceUtilization,
                gpuAvailable: vm.gpu.available,
                tempC: vm.thermal.socPeakTempC,
                downBytesPerSec: vm.network.downloadBytesPerSec,
                hasBattery: vm.thermal.hasBattery,
                batteryPercent: vm.thermal.batteryPercent,
                isCharging: vm.thermal.isCharging,
                scale: scale,
                isDarkAppearance: isDark
            )
            let oldW = statusItem.button?.image?.size.width ?? 0
            let widthChanged = abs(oldW - img.size.width) > 2.0
            if widthChanged, let hider = barHider {
                hider.performWhileYieldingSpacer {
                    self.statusItem.button?.image = img
                }
            } else {
                statusItem.button?.image = img
            }
        }
    }

    @objc private func handleStatusBarClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            toggleCard(relativeTo: sender)
            return
        }
        if event.type == .rightMouseUp {
            showContextMenu(relativeTo: sender)
        } else {
            toggleCard(relativeTo: sender)
        }
    }

    private func toggleCard(relativeTo button: NSStatusBarButton) {
        if let existing = cardPanel, existing.isVisible, !isClosingCard {
            closeCard()
        } else {
            openCard(relativeTo: button)
        }
    }

    private func computeCardTargetFrame(relativeTo button: NSStatusBarButton) -> NSRect {
        let size = Self.cardSize
        guard let buttonWindow = button.window else {
            let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let x = visible.maxX - size.width - 10
            let y = visible.maxY - size.height - 6
            return NSRect(x: round(x), y: round(y), width: size.width, height: size.height)
        }

        let rectInWindow = button.convert(button.bounds, to: nil)
        let buttonFrame = buttonWindow.convertToScreen(rectInWindow)
        let screen = buttonWindow.screen
            ?? NSScreen.screens.first(where: { $0.frame.intersects(buttonFrame) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let minX = visible.minX + 10
        let maxX = max(minX, visible.maxX - size.width - 10)
        let idealX = buttonFrame.midX - size.width * 0.5
        let clampedX = min(max(idealX, minX), maxX)

        let idealY = buttonFrame.minY - 6 - size.height
        let clampedY = max(visible.minY + 10, idealY)

        return NSRect(x: round(clampedX), y: round(clampedY), width: size.width, height: size.height)
    }

    private func statusButtonScreenFrame() -> NSRect? {
        guard let button = statusItem.button, let win = button.window else { return nil }
        return win.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func openCard(relativeTo button: NSStatusBarButton) {
        postCloseReliefWorkItem?.cancel()
        postCloseReliefWorkItem = nil

        if cardPanel != nil {
            closeCard(immediate: true)
        }

        let targetFrame = computeCardTargetFrame(relativeTo: button)
        let startFrame = NSRect(
            x: targetFrame.origin.x,
            y: targetFrame.origin.y + 6,
            width: targetFrame.width,
            height: targetFrame.height
        )

        let panel = FloatingCardPanel(
            contentRect: startFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.appearance = vm.appearanceMode.nsAppearance
        panel.delegate = self
        panel.alphaValue = 0.0
        panel.onEscape = { [weak self] in
            self?.closeCard()
        }

        vm.onPopoverOpened()

        let hosting = NSHostingController(rootView: PopoverRootView(vm: vm))
        hosting.sizingOptions = []
        hosting.view.frame = NSRect(origin: .zero, size: Self.cardSize)
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentViewController = hosting
        panel.setFrame(startFrame, display: false)
        panel.invalidateShadow()

        self.cardPanel = panel
        self.isClosingCard = false

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)

        // Tactile Card Draw-In Animation (alpha 0 -> 1, y: targetY + 6 -> targetY)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1.0
            panel.animator().setFrame(targetFrame, display: true)
        }

        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let btnFrame = self.statusButtonScreenFrame(),
                   NSMouseInRect(NSEvent.mouseLocation, btnFrame, false) {
                    return
                }
                self.closeCard()
            }
        }
    }

    private func closeCard(immediate: Bool = false) {
        guard let panel = cardPanel else { return }
        if isClosingCard && !immediate { return }
        isClosingCard = true

        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }

        panel.delegate = nil
        panel.onEscape = nil
        vm.onPopoverClosed()

        let teardown: @MainActor () -> Void = { [weak self] in
            autoreleasepool {
                panel.orderOut(nil)
                panel.contentViewController = nil
                panel.contentView = nil
                panel.close()
            }
            if self?.cardPanel === panel {
                self?.cardPanel = nil
                self?.isClosingCard = false
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                CATransaction.flush()
                malloc_zone_pressure_relief(nil, 0)
            }

            // Second-pass relief catches deferred SwiftUI AttributeGraph / CoreAnimation frees
            self?.postCloseReliefWorkItem?.cancel()
            let secondSweep = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.cardPanel == nil else { return }
                    CATransaction.flush()
                    malloc_zone_pressure_relief(nil, 0)
                }
            }
            self?.postCloseReliefWorkItem = secondSweep
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: secondSweep)
        }

        if immediate {
            teardown()
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.12
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                panel.animator().alphaValue = 0.0
            }, completionHandler: {
                Task { @MainActor in
                    teardown()
                }
            })
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let resigned = notification.object as? NSWindow, resigned === cardPanel else { return }
        closeCard()
    }

    // MARK: - Right-Click Context Menu

    private func showContextMenu(relativeTo button: NSStatusBarButton) {
        closeCard(immediate: true)
        vm.switches.syncAllStates(includeBluetooth: false)
        vm.clamshellSleep.syncSystemState()
        let menu = NSMenu()

        let refreshItem = NSMenuItem(title: "立即刷新指标", action: #selector(menuRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        if vm.barHiderEnabled {
            let hiderTitle = vm.barHiderIsCollapsed ? "展开隐藏的状态栏图标" : "收起隐藏的状态栏图标"
            let hiderItem = NSMenuItem(title: hiderTitle, action: #selector(menuToggleBarHider), keyEquivalent: "")
            hiderItem.target = self
            menu.addItem(hiderItem)
        } else {
            let enableHiderItem = NSMenuItem(title: "开启状态栏图标收纳", action: #selector(menuEnableBarHider), keyEquivalent: "")
            enableHiderItem.target = self
            menu.addItem(enableHiderItem)
        }

        menu.addItem(.separator())

        // Quick Native Switches & Scenes (Zero-Click Popover Access)
        let keepAwakeItem = NSMenuItem(title: "防休眠", action: #selector(menuToggleSwitch(_:)), keyEquivalent: "")
        keepAwakeItem.target = self
        keepAwakeItem.representedObject = SwitchID.keepAwake.rawValue
        keepAwakeItem.state = vm.switches.isOn(.keepAwake) ? .on : .off
        menu.addItem(keepAwakeItem)

        if vm.thermal.hasBattery {
            let clamshellItem = NSMenuItem(title: "合盖不休眠", action: #selector(menuToggleClamshellSleep), keyEquivalent: "")
            clamshellItem.target = self
            clamshellItem.state = vm.clamshellSleep.isEnabled ? .on : .off
            menu.addItem(clamshellItem)
        }

        let darkItem = NSMenuItem(title: "深色模式", action: #selector(menuToggleSwitch(_:)), keyEquivalent: "")
        darkItem.target = self
        darkItem.representedObject = SwitchID.darkMode.rawValue
        darkItem.state = vm.switches.isOn(.darkMode) ? .on : .off
        menu.addItem(darkItem)

        let presentItem = NSMenuItem(title: "演示投屏模式", action: #selector(menuTriggerPresentation), keyEquivalent: "")
        presentItem.target = self
        presentItem.state = (vm.switches.activeScene == .presentation) ? .on : .off
        menu.addItem(presentItem)

        let cleanScreenItem = NSMenuItem(title: "清洁锁屏模式", action: #selector(menuTriggerCleanScreen), keyEquivalent: "")
        cleanScreenItem.target = self
        menu.addItem(cleanScreenItem)

        let clipboardGuardItem = NSMenuItem(title: "剪贴板隐私保护", action: #selector(menuToggleClipboardGuard), keyEquivalent: "")
        clipboardGuardItem.target = self
        clipboardGuardItem.state = vm.clipboardGuard.isEnabled ? .on : .off
        menu.addItem(clipboardGuardItem)

        let lockItem = NSMenuItem(title: "立即锁屏", action: #selector(menuLockScreen), keyEquivalent: "")
        lockItem.target = self
        menu.addItem(lockItem)

        menu.addItem(.separator())

        for style in MenuBarDisplayStyle.allCases {
            let item = NSMenuItem(title: "风格：\(style.rawValue)", action: #selector(menuSelectStyle(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = style.rawValue
            item.state = (vm.menuBarStyle == style) ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let updateItem = NSMenuItem(title: "检查更新…", action: #selector(menuCheckForUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        let amItem = NSMenuItem(title: "打开活动监视器", action: #selector(menuOpenActivityMonitor), keyEquivalent: "")
        amItem.target = self
        menu.addItem(amItem)

        let quitItem = NSMenuItem(title: "退出 PulseBar", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuRefresh() { vm.manualRefresh() }
    @objc private func menuToggleBarHider() { barHider.toggle() }
    @objc private func menuEnableBarHider() { vm.barHiderEnabled = true }
    @objc private func menuToggleSwitch(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let id = SwitchID(rawValue: raw) {
            vm.switches.toggle(id)
        }
    }
    @objc private func menuTriggerPresentation() { vm.switches.triggerScene(.presentation) }
    @objc private func menuTriggerCleanScreen() { vm.switches.triggerScene(.cleanScreen) }
    @objc private func menuToggleClipboardGuard() { vm.clipboardGuard.isEnabled.toggle() }
    @objc private func menuToggleClamshellSleep() {
        if vm.clamshellSleep.isEnabled {
            vm.clamshellSleep.isEnabled = false
        } else if !vm.clamshellSleep.isAuthorized {
            vm.clamshellSleep.requestAuthorization(enableAfter: true)
        } else {
            vm.clamshellSleep.isEnabled = true
        }
    }
    @objc private func menuLockScreen() { vm.switches.lockScreen() }
    @objc private func menuCheckForUpdates() {
        if let btn = statusItem.button {
            vm.selectedTab = .settings
            openCard(relativeTo: btn)
        }
        vm.updater.checkForUpdates(silent: false)
    }
    @objc private func menuOpenActivityMonitor() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }
    @objc private func menuQuit() { NSApp.terminate(nil) }
    @objc private func menuSelectStyle(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String {
            vm.menuBarStyle = MenuBarDisplayStyle.fromStored(raw)
        }
    }
}

// MARK: - Offscreen Preview Dumper (for automated Dark + Light visual QA)

@MainActor
private enum PreviewDumper {
    static func dumpAll(to dir: String) {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)

        let vm = PulseViewModel()
        vm.isPopoverOpen = true
        vm.showProMetrics = false
        vm.cachedCleanableBytes = 4_178_000_000
        vm.hardware = HardwareProfile(chipName: "Apple M2 Max", coreCount: 12, totalMemoryBytes: 96 * 1024 * 1024 * 1024, macOSVersion: "macOS 26.7.5")
        vm.uptime = 253_800.0
        vm.cpu = CPUMetrics(totalPercent: 18.4, userPercent: 11.2, systemPercent: 7.2, idlePercent: 81.6, perCoreUsage: [24, 18, 35, 12, 8, 42, 16, 20, 6, 14, 10, 28], loadAverage1m: 2.38, loadAverage5m: 3.12, loadAverage15m: 3.45)
        vm.memory = MemoryMetrics(totalBytes: 96 * 1024 * 1024 * 1024, usedBytes: 34_800_000_000, activeBytes: 24_000_000_000, wiredBytes: 4_200_000_000, compressedBytes: 600_000_000, cachedBytes: 18_000_000_000, availableBytes: 61_200_000_000, swapUsedBytes: 0, swapTotalBytes: 0, pressurePercent: 29)
        vm.gpu = GPUMetrics(deviceUtilization: 24, rendererUtilization: 22, tilerUtilization: 18, allocatedVRAMBytes: 25_612_255_232, inUseVRAMBytes: 861_356_032, available: true)
        vm.thermal = ThermalAndPowerMetrics(socPeakTempC: 52.8, socAvgTempC: 49.4, batteryTempC: 30.4, sensorCount: 64, fanRPMs: [2309, 2494], systemPowerWatts: 39.8, hasBattery: true, batteryPercent: 80, batteryHealthPercent: 84.7, cycleCount: 167, isCharging: false, externalConnected: true, adapterWatts: 65, batteryPowerWatts: 0)
        vm.network = NetworkMetrics(
            downloadBytesPerSec: 1_850_000,
            uploadBytesPerSec: 340_000,
            totalInBytes: 0,
            totalOutBytes: 0,
            primaryInterface: "en0",
            localIPv4: "192.168.1.24",
            proxySummary: "HTTP 127.0.0.1:7890",
            isProxyActive: true
        )
        vm.setPreviewIPAddresses(localIPv4: "192.168.1.24", tailscaleIPv4: "100.88.12.5")
        vm.listeningPorts = [
            ListeningPortEntry(port: 11434, pid: 50126, processName: "ollama", address: "127.0.0.1", isDevPort: true),
            ListeningPortEntry(port: 3000, pid: 41200, processName: "node", address: "127.0.0.1", isDevPort: true),
            ListeningPortEntry(port: 5173, pid: 41288, processName: "vite", address: "127.0.0.1", isDevPort: true)
        ]
        vm.disk = DiskMetrics(totalBytes: 1_995_000_000_000, usedBytes: 315_000_000_000, availableBytes: 1_680_000_000_000)
        vm.selfFootprint = SelfFootprint(memoryBytes: 24_800_000, cpuPercent: 0.0)

        vm.cpuHistory = RingBuffer(capacity: 36, initialValues: (0..<36).map { 12 + sin(Double($0) * 0.45) * 9 + Double($0 % 5) })
        vm.memoryHistory = RingBuffer(capacity: 36, initialValues: (0..<36).map { 26 + cos(Double($0) * 0.25) * 4 })
        vm.gpuHistory = RingBuffer(capacity: 36, initialValues: (0..<36).map { 15 + sin(Double($0) * 0.6) * 12 + 4 })
        vm.netDownHistory = RingBuffer(capacity: 36, initialValues: (0..<36).map { 80 + sin(Double($0) * 0.5) * 60 + 30 })

        vm.isOllamaReachable = true
        vm.ollamaModels = [
            OllamaModelEntry(name: "qwen4:35b-a3b", sizeBytes: 21_518_908_127, vramBytes: 21_518_908_127, parameterSize: "56.4B", quantization: "Q4_K_M", contextLength: 32768)
        ]
        vm.dockerContainers = [
            DockerContainerEntry(id: "1", name: "open-webui", image: "open-webui", status: "Up 2 days (healthy)", isRunning: true),
            DockerContainerEntry(id: "2", name: "redis-cache", image: "redis:7-alpine", status: "Up 2 days", isRunning: true),
            DockerContainerEntry(id: "3", name: "postgres-db", image: "postgres:16", status: "Up 2 days", isRunning: true),
            DockerContainerEntry(id: "4", name: "searxng", image: "searxng", status: "Up 2 days", isRunning: true)
        ]
        vm.cleanupTargets = [
            CleanupTarget(id: "app_caches", title: "第三方应用缓存", subtitle: "跳过 Apple 系统缓存，安全清理应用临时缓存", icon: "internaldrive", paths: [], sizeBytes: 1_240_000_000, category: .cache),
            CleanupTarget(id: "dev_caches", title: "开发与包管理缓存", subtitle: "Homebrew / pip / npm / SwiftPM / DerivedData", icon: "hammer", paths: [], sizeBytes: 2_890_000_000, category: .devCache),
            CleanupTarget(id: "user_logs", title: "应用与服务日志", subtitle: "清理 ~/Library/Logs 中的应用与后台累积日志", icon: "doc.text", paths: [], sizeBytes: 48_000_000, category: .log),
            CleanupTarget(id: "trash", title: "系统废纸篓", subtitle: "点右侧在访达快速清空，或授权后直接扫描大小", icon: "trash", paths: [], sizeBytes: 0, category: .trash, requiresFullDiskAccess: true)
        ]
        vm.launchItems = [
            BackgroundLaunchItem(label: "com.tencent.LemonDaemon", displayName: "腾讯柠檬清理 (LemonDaemon)", plistPath: "/Library/LaunchDaemons/com.tencent.Lemon.plist", scope: .globalDaemon, status: .running, isThirdParty: true, isLikelyRedundant: true, note: "常驻后台/清理守护进程，不常用建议禁用"),
            BackgroundLaunchItem(label: "com.google.keystone.daemon", displayName: "Google 自动更新 (keystone.daemon)", plistPath: "/Library/LaunchDaemons/com.google.keystone.daemon.plist", scope: .globalDaemon, status: .idle, isThirdParty: true, isLikelyRedundant: true, note: "Chrome 后台静默更新服务"),
            BackgroundLaunchItem(label: "com.adobe.ARMDC", displayName: "Adobe 后台更新 (ARMDC)", plistPath: "/Library/LaunchDaemons/com.adobe.ARMDC.Communicator.plist", scope: .globalDaemon, status: .disabled, isThirdParty: true, isLikelyRedundant: true, note: "Adobe Acrobat 自动更新与特权助手"),
            BackgroundLaunchItem(label: "com.docker.helper", displayName: "Docker 系统助手 (docker.helper)", plistPath: "/Library/LaunchDaemons/com.docker.helper.plist", scope: .globalDaemon, status: .running, isThirdParty: true, isLikelyRedundant: false, note: "Docker / OrbStack 网络与 Socket 依赖")
        ]
        vm.processes = [
            ProcessEntry(id: 88342, name: "UTM", path: "/Applications/UTM.app", cpuPercent: 14.6, rssBytes: 6_215_568_000, isProtected: false),
            ProcessEntry(id: 50126, name: "llama-server", path: "/opt/homebrew/bin/ollama", cpuPercent: 0.1, rssBytes: 28_147_328_000, isProtected: false),
            ProcessEntry(id: 3998, name: "Docker", path: "/Applications/Docker.app", cpuPercent: 3.9, rssBytes: 4_768_768_000, isProtected: false),
            ProcessEntry(id: 609, name: "WindowServer", path: "/System/Library/PrivateFrameworks/SkyLight", cpuPercent: 21.3, rssBytes: 412_384_000, isProtected: true)
        ]

        vm.switches.states = [
            .keepAwake: true,
            .darkMode: true,
            .nightShift: true,
            .hideDesktop: false,
            .autoHideDock: true,
            .showHiddenFiles: false,
            .muteAudio: false,
            .muteMic: false
        ]
        vm.switches.keepAwakeDuration = .hour1
        vm.switches.keepAwakeEndsAt = Date().addingTimeInterval(2742)
        vm.switches.keepAwakeRemainingSeconds = 2742
        vm.switches.nightShiftStrength = 0.65
        vm.switches.bluetoothDevices = [
            BluetoothAudioDevice(id: "aa:bb:cc", name: "AirPods Pro", isConnected: true, isAudio: true),
            BluetoothAudioDevice(id: "dd:ee:ff", name: "WH-1000XM5", isConnected: false, isAudio: true)
        ]
        vm.networkHealthReport = NetworkHealthReport(
            wifiRSSI: -46,
            wifiNoise: -91,
            wifiLinkMbps: 866,
            wifiQualityLabel: "极佳",
            internetLatencyMs: 14,
            proxyActive: true,
            localIPv4: "192.168.1.24",
            tailscaleIPv4: "100.88.12.5",
            verdictTitle: "网络通畅",
            verdictDetail: "Wi-Fi 极佳 (-46 dBm) · 延迟 14ms · 代理",
            health: .healthy,
            checkedAt: Date()
        )
        vm.installedApps = [
            InstalledAppEntry(name: "Docker", bundleID: "com.docker.docker", version: "4.36.0", appPath: "/Applications/Docker.app", appSizeBytes: 1_920_000_000),
            InstalledAppEntry(name: "UTM", bundleID: "com.utmapp.UTM", version: "4.6.3", appPath: "/Applications/UTM.app", appSizeBytes: 842_000_000),
            InstalledAppEntry(name: "Telegram", bundleID: "ru.keepcoder.Telegram", version: "11.5", appPath: "/Applications/Telegram.app", appSizeBytes: 318_000_000),
            InstalledAppEntry(name: "Arc", bundleID: "company.thebrowser.Browser", version: "1.72.0", appPath: "/Applications/Arc.app", appSizeBytes: 512_000_000)
        ]

        // Standard mode (showProMetrics = false) across all 5 tabs in dark mode
        // Preserve user's real ClipboardPrivacyGuard defaults while rendering representative enabled state
        let defaults = UserDefaults.standard
        let savedClipboardEnabled = defaults.object(forKey: "PulseBar.clipboardGuard.isEnabled")
        let savedClipboardRetention = defaults.object(forKey: "PulseBar.clipboardGuard.retention")
        vm.clipboardGuard.isEnabled = true
        vm.clipboardGuard.retention = .min15
        vm.privilegedHelper.applyPreviewState(isAuthorized: true)
        vm.clamshellSleep.applyPreviewState(
            isEnabled: true,
            mode: .acOnly,
            keepOnQuit: false,
            isAuthorized: true,
            isSleepDisabledActive: true,
            externalSystemSleepDisabled: false,
            externalConnected: true,
            batteryPercent: 80
        )

        vm.showProMetrics = false
        vm.appearanceMode = .dark
        for tab in DashboardTab.allCases {
            vm.selectedTab = tab
            let darkView = PopoverRootView(vm: vm, useScrollView: false)
                .environment(\.colorScheme, .dark)
                .background(Color(red: 0.12, green: 0.13, blue: 0.16))
            saveView(darkView, to: "\(dir)/v2_dark_\(tab.rawValue).png")
        }

        // Menu Bar styles preview (CoreText optical baseline alignment verification)
        let previewRows: [(String, MenuBarRenderer.Config, Double, Double, Double, Double, Double)] = [
            (MenuBarDisplayStyle.balanced.rawValue, .init(minimalMode: false, showCPU: true, showMemory: true, showGPU: false, showTemp: true, showNet: true, showBattery: false), 18, 29, 24, 53, 1_850_000),
            (MenuBarDisplayStyle.pro.rawValue, .init(minimalMode: false, showCPU: true, showMemory: true, showGPU: true, showTemp: true, showNet: true, showBattery: true), 15, 69, 42, 53, 1_850_000),
            (MenuBarDisplayStyle.minimal.rawValue, .init(minimalMode: true, showCPU: true, showMemory: true, showGPU: false, showTemp: false, showNet: true, showBattery: false), 18, 29, 24, 53, 1_850_000),
            ("闲置网速", .init(minimalMode: false, showCPU: true, showMemory: true, showGPU: false, showTemp: false, showNet: true, showBattery: false), 12, 31, 8, 46, 0),
            ("极值压力", .init(minimalMode: false, showCPU: true, showMemory: true, showGPU: true, showTemp: true, showNet: true, showBattery: false), 100, 98, 100, 102, 999_000)
        ]
        let menuBarPreview = VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(previewRows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 12) {
                    Text(row.0)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: 60, alignment: .trailing)
                    let img = MenuBarRenderer.render(
                        config: row.1,
                        cpuPercent: row.2,
                        memPercent: row.3,
                        gpuPercent: row.4,
                        gpuAvailable: true,
                        tempC: row.5,
                        downBytesPerSec: row.6,
                        hasBattery: true,
                        batteryPercent: 80,
                        isCharging: true
                    )
                    Image(nsImage: img)
                        .renderingMode(.template)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
        .padding(18)
        .background(Color(red: 0.11, green: 0.12, blue: 0.15))
        saveView(menuBarPreview, to: "\(dir)/v7_menubar_optical.png")

        // Standard vs Pro Mode previews for Overview & Settings (Dark + Light)
        for (modeName, isPro) in [("std", false), ("pro", true)] {
            vm.showProMetrics = isPro

            vm.selectedTab = .overview
            vm.appearanceMode = .dark
            let ovDark = PopoverRootView(vm: vm, useScrollView: false)
                .environment(\.colorScheme, .dark)
                .background(Color(red: 0.12, green: 0.13, blue: 0.16))
            saveView(ovDark, to: "\(dir)/v23_\(modeName)_dark_overview.png")

            vm.appearanceMode = .light
            let ovLight = PopoverRootView(vm: vm, useScrollView: false)
                .environment(\.colorScheme, .light)
                .background(Color(red: 0.93, green: 0.94, blue: 0.96))
            saveView(ovLight, to: "\(dir)/v23_\(modeName)_light_overview.png")

            vm.selectedTab = .settings
            vm.appearanceMode = .dark
            let setDark = PopoverRootView(vm: vm, useScrollView: false)
                .environment(\.colorScheme, .dark)
                .background(Color(red: 0.12, green: 0.13, blue: 0.16))
            saveView(setDark, to: "\(dir)/v23_\(modeName)_dark_settings.png")

            vm.appearanceMode = .light
            let setLight = PopoverRootView(vm: vm, useScrollView: false)
                .environment(\.colorScheme, .light)
                .background(Color(red: 0.93, green: 0.94, blue: 0.96))
            saveView(setLight, to: "\(dir)/v23_\(modeName)_light_settings.png")
        }

        // Quick Optimize result overlay preview (Dark)
        vm.showProMetrics = false
        vm.selectedTab = .overview
        vm.appearanceMode = .dark
        vm.quickOptimizeResult = QuickOptimizeResult(
            freedBytes: 3_240_000_000,
            dnsFlushed: true,
            heavyApps: [
                ProcessEntry(id: 88342, name: "Google Chrome", path: "/Applications/Google Chrome.app", cpuPercent: 14.6, rssBytes: 4_820_000_000, isProtected: false),
                ProcessEntry(id: 3998, name: "Slack", path: "/Applications/Slack.app", cpuPercent: 3.9, rssBytes: 2_310_000_000, isProtected: false)
            ],
            ollamaModels: vm.ollamaModels
        )
        let quickOptView = PopoverRootView(vm: vm, useScrollView: false)
            .environment(\.colorScheme, .dark)
            .background(Color(red: 0.12, green: 0.13, blue: 0.16))
        saveView(quickOptView, to: "\(dir)/v23_quick_optimize_overlay.png")
        vm.quickOptimizeResult = nil

        // Legacy named Light + Dark Mode QA snapshots
        vm.selectedTab = .overview
        vm.appearanceMode = .light
        let lightOverview = PopoverRootView(vm: vm, useScrollView: false)
            .environment(\.colorScheme, .light)
            .background(Color(red: 0.93, green: 0.94, blue: 0.96))
        saveView(lightOverview, to: "\(dir)/v3_light_总览.png")

        vm.selectedTab = .settings
        vm.appearanceMode = .dark
        let darkOverWhite = PopoverRootView(vm: vm, useScrollView: false)
            .environment(\.colorScheme, .dark)
            .background(Color.white)
        saveView(darkOverWhite, to: "\(dir)/v8_dark_over_white_设置.png")

        vm.appearanceMode = .light
        let lightSettings = PopoverRootView(vm: vm, useScrollView: false)
            .environment(\.colorScheme, .light)
            .background(Color(red: 0.93, green: 0.94, blue: 0.96))
        saveView(lightSettings, to: "\(dir)/v3_light_设置.png")

        vm.selectedTab = .switches
        vm.appearanceMode = .dark
        let darkSwitches = PopoverRootView(vm: vm, useScrollView: false)
            .environment(\.colorScheme, .dark)
            .background(Color.white)
        saveView(darkSwitches, to: "\(dir)/v4_dark_开关.png")

        vm.appearanceMode = .light
        let lightSwitches = PopoverRootView(vm: vm, useScrollView: false)
            .environment(\.colorScheme, .light)
            .background(Color(red: 0.93, green: 0.94, blue: 0.96))
        saveView(lightSwitches, to: "\(dir)/v4_light_开关.png")

        // v2.4.2 SettingsTab top-mounted Update card (Dark + Light) & Update-Available header/tab indicator
        vm.selectedTab = .settings
        vm.updater.state = .idle
        vm.appearanceMode = .dark
        let settingsDark242 = PopoverRootView(vm: vm, useScrollView: false)
            .environment(\.colorScheme, .dark)
            .background(Color(red: 0.12, green: 0.13, blue: 0.16))
        saveView(settingsDark242, to: "\(dir)/v242_settings_dark.png")

        vm.appearanceMode = .light
        let settingsLight242 = PopoverRootView(vm: vm, useScrollView: false)
            .environment(\.colorScheme, .light)
            .background(Color(red: 0.93, green: 0.94, blue: 0.96))
        saveView(settingsLight242, to: "\(dir)/v242_settings_light.png")

        let sampleTagURL = URL(string: "https://github.com/ronin-h21/PulseBar/releases/tag/v2.4.3")!
        vm.updater.state = .available(version: "2.4.3", releaseURL: sampleTagURL, zipURL: sampleTagURL, sumsURL: sampleTagURL)
        vm.appearanceMode = .dark
        let updateAvailDark = PopoverRootView(vm: vm, useScrollView: false)
            .environment(\.colorScheme, .dark)
            .background(Color(red: 0.12, green: 0.13, blue: 0.16))
        saveView(updateAvailDark, to: "\(dir)/v242_update_available_dark.png")
        vm.updater.state = .idle

        // v2.5.0 Previews: Overview (normal + flipped network IP copy card) & Switches (Clamshell enabled/disabled/unauth + 65W battery)
        vm.showProMetrics = false
        vm.selectedTab = .overview
        vm.clamshellSleep.applyPreviewState(
            isEnabled: true,
            mode: .acOnly,
            keepOnQuit: false,
            isAuthorized: true,
            isSleepDisabledActive: true,
            externalConnected: true,
            batteryPercent: 80
        )
        vm.appearanceMode = .dark
        saveView(
            PopoverRootView(vm: vm, useScrollView: false)
                .environment(\.colorScheme, .dark)
                .background(Color(red: 0.12, green: 0.13, blue: 0.16)),
            to: "\(dir)/v250_overview_dark.png"
        )
        vm.appearanceMode = .light
        saveView(
            PopoverRootView(vm: vm, useScrollView: false)
                .environment(\.colorScheme, .light)
                .background(Color(red: 0.93, green: 0.94, blue: 0.96)),
            to: "\(dir)/v250_overview_light.png"
        )

        vm.appearanceMode = .dark
        saveView(
            PopoverRootView(vm: vm, useScrollView: false, initialShowNetworkDetails: true)
                .environment(\.colorScheme, .dark)
                .background(Color(red: 0.12, green: 0.13, blue: 0.16)),
            to: "\(dir)/v250_overview_netflip_dark.png"
        )
        vm.appearanceMode = .light
        saveView(
            PopoverRootView(vm: vm, useScrollView: false, initialShowNetworkDetails: true)
                .environment(\.colorScheme, .light)
                .background(Color(red: 0.93, green: 0.94, blue: 0.96)),
            to: "\(dir)/v250_overview_netflip_light.png"
        )

        vm.selectedTab = .switches
        // 1) Enabled + Authorized + Active
        vm.clamshellSleep.applyPreviewState(
            isEnabled: true,
            mode: .acOnly,
            keepOnQuit: false,
            isAuthorized: true,
            isSleepDisabledActive: true,
            externalConnected: true,
            batteryPercent: 80
        )
        vm.appearanceMode = .dark
        saveView(
            PopoverRootView(vm: vm, useScrollView: false)
                .environment(\.colorScheme, .dark)
                .background(Color(red: 0.12, green: 0.13, blue: 0.16)),
            to: "\(dir)/v250_switches_enabled_dark.png"
        )
        vm.appearanceMode = .light
        saveView(
            PopoverRootView(vm: vm, useScrollView: false)
                .environment(\.colorScheme, .light)
                .background(Color(red: 0.93, green: 0.94, blue: 0.96)),
            to: "\(dir)/v250_switches_enabled_light.png"
        )

        // 2) Disabled
        vm.clamshellSleep.applyPreviewState(
            isEnabled: false,
            mode: .acOnly,
            keepOnQuit: false,
            isAuthorized: true,
            isSleepDisabledActive: false,
            externalConnected: true,
            batteryPercent: 80
        )
        vm.appearanceMode = .dark
        saveView(
            PopoverRootView(vm: vm, useScrollView: false)
                .environment(\.colorScheme, .dark)
                .background(Color(red: 0.12, green: 0.13, blue: 0.16)),
            to: "\(dir)/v250_switches_disabled_dark.png"
        )
        vm.appearanceMode = .light
        saveView(
            PopoverRootView(vm: vm, useScrollView: false)
                .environment(\.colorScheme, .light)
                .background(Color(red: 0.93, green: 0.94, blue: 0.96)),
            to: "\(dir)/v250_switches_disabled_light.png"
        )

        // 3) Unauthorized (Enabled pending auth)
        vm.clamshellSleep.applyPreviewState(
            isEnabled: true,
            mode: .acOnly,
            keepOnQuit: false,
            isAuthorized: false,
            isSleepDisabledActive: false,
            externalConnected: true,
            batteryPercent: 80
        )
        vm.appearanceMode = .dark
        saveView(
            PopoverRootView(vm: vm, useScrollView: false)
                .environment(\.colorScheme, .dark)
                .background(Color(red: 0.12, green: 0.13, blue: 0.16)),
            to: "\(dir)/v250_switches_unauth_dark.png"
        )
        vm.appearanceMode = .light
        saveView(
            PopoverRootView(vm: vm, useScrollView: false)
                .environment(\.colorScheme, .light)
                .background(Color(red: 0.93, green: 0.94, blue: 0.96)),
            to: "\(dir)/v250_switches_unauth_light.png"
        )

        // v2.5.0 SettingsTab in-place morphing update button states (zero layout shift check)
        vm.selectedTab = .settings
        let sampleV251URL = URL(string: "https://github.com/ronin-h21/PulseBar/releases/tag/v2.5.1")!
        let updaterStates: [(String, AppUpdateState)] = [
            ("idle", .idle),
            ("uptodate", .upToDate(version: "2.5.0")),
            ("available", .available(version: "2.5.1", releaseURL: sampleV251URL, zipURL: sampleV251URL, sumsURL: sampleV251URL)),
            ("installing", .installing(stage: "下载中")),
            ("failed", .failed(message: "检查更新超时，请稍后重试"))
        ]
        for (stateName, st) in updaterStates {
            vm.updater.state = st
            vm.appearanceMode = .dark
            saveView(
                PopoverRootView(vm: vm, useScrollView: false)
                    .environment(\.colorScheme, .dark)
                    .background(Color(red: 0.12, green: 0.13, blue: 0.16)),
                to: "\(dir)/v250_settings_\(stateName)_dark.png"
            )
            if stateName == "idle" || stateName == "available" {
                vm.appearanceMode = .light
                saveView(
                    PopoverRootView(vm: vm, useScrollView: false)
                        .environment(\.colorScheme, .light)
                        .background(Color(red: 0.93, green: 0.94, blue: 0.96)),
                    to: "\(dir)/v250_settings_\(stateName)_light.png"
                )
            }
        }
        vm.updater.state = .idle

        // v2.6.0 Previews: Unified Auth Settings (auth/unauth, Dark/Light), Cleanup Caches & Startup (auth/unauth, Dark/Light), Switches Enabled Dark
        vm.showProMetrics = false
        vm.updater.state = .idle

        for (authLabel, isAuth) in [("auth", true), ("unauth", false)] {
            vm.privilegedHelper.applyPreviewState(isAuthorized: isAuth)

            vm.selectedTab = .settings
            vm.appearanceMode = .dark
            saveView(
                PopoverRootView(vm: vm, useScrollView: false)
                    .environment(\.colorScheme, .dark)
                    .background(Color(red: 0.12, green: 0.13, blue: 0.16)),
                to: "\(dir)/v260_settings_\(authLabel)_dark.png"
            )
            vm.appearanceMode = .light
            saveView(
                PopoverRootView(vm: vm, useScrollView: false)
                    .environment(\.colorScheme, .light)
                    .background(Color(red: 0.93, green: 0.94, blue: 0.96)),
                to: "\(dir)/v260_settings_\(authLabel)_light.png"
            )

            vm.selectedTab = .cleanup
            vm.selectedCleanupSectionRaw = "startup"
            vm.appearanceMode = .dark
            saveView(
                PopoverRootView(vm: vm, useScrollView: false)
                    .environment(\.colorScheme, .dark)
                    .background(Color(red: 0.12, green: 0.13, blue: 0.16)),
                to: "\(dir)/v260_cleanup_startup_\(authLabel)_dark.png"
            )
            vm.appearanceMode = .light
            saveView(
                PopoverRootView(vm: vm, useScrollView: false)
                    .environment(\.colorScheme, .light)
                    .background(Color(red: 0.93, green: 0.94, blue: 0.96)),
                to: "\(dir)/v260_cleanup_startup_\(authLabel)_light.png"
            )
        }

        vm.privilegedHelper.applyPreviewState(isAuthorized: true)
        vm.selectedTab = .cleanup
        vm.selectedCleanupSectionRaw = "caches"
        vm.appearanceMode = .dark
        saveView(
            PopoverRootView(vm: vm, useScrollView: false)
                .environment(\.colorScheme, .dark)
                .background(Color(red: 0.12, green: 0.13, blue: 0.16)),
            to: "\(dir)/v260_cleanup_caches_dark.png"
        )
        vm.appearanceMode = .light
        saveView(
            PopoverRootView(vm: vm, useScrollView: false)
                .environment(\.colorScheme, .light)
                .background(Color(red: 0.93, green: 0.94, blue: 0.96)),
            to: "\(dir)/v260_cleanup_caches_light.png"
        )

        vm.selectedTab = .switches
        vm.clamshellSleep.applyPreviewState(
            isEnabled: true,
            mode: .acOnly,
            keepOnQuit: false,
            isAuthorized: true,
            isSleepDisabledActive: true,
            externalConnected: true,
            batteryPercent: 80
        )
        vm.appearanceMode = .dark
        saveView(
            PopoverRootView(vm: vm, useScrollView: false)
                .environment(\.colorScheme, .dark)
                .background(Color(red: 0.12, green: 0.13, blue: 0.16)),
            to: "\(dir)/v260_switches_enabled_dark.png"
        )

        // Restore user's real ClipboardPrivacyGuard defaults
        if let v = savedClipboardEnabled {
            defaults.set(v, forKey: "PulseBar.clipboardGuard.isEnabled")
        } else {
            defaults.removeObject(forKey: "PulseBar.clipboardGuard.isEnabled")
        }
        if let v = savedClipboardRetention {
            defaults.set(v, forKey: "PulseBar.clipboardGuard.retention")
        } else {
            defaults.removeObject(forKey: "PulseBar.clipboardGuard.retention")
        }
    }

    private static func saveView<V: View>(_ view: V, to path: String) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2.0
        if let nsImg = renderer.nsImage,
           let tiff = nsImg.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
    }
}
