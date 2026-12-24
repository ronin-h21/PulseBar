import Foundation
import IOKit
import IOKit.ps
import Observation
import os.log

// MARK: - Clamshell Mode

enum ClamshellMode: String, CaseIterable, Identifiable, Sendable {
    case acOnly
    case always

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .acOnly: return "仅插电"
        case .always: return "始终"
        }
    }
}

// MARK: - Event-Driven Zero-Polling Clamshell Keep-Awake Controller

@Observable
@MainActor
final class ClamshellSleepController {
    private static let logger = Logger(subsystem: "com.pulsebar.app", category: "ClamshellSleep")
    nonisolated static let sudoersPath = PrivilegedHelperManager.legacyClamshellSudoersPath

    private static let enabledKey = "PulseBar.clamshell.isEnabled"
    private static let modeKey = "PulseBar.clamshell.mode"
    private static let keepOnQuitKey = "PulseBar.clamshell.keepOnQuit"

    private let helper: PrivilegedHelperManager
    // Dedicated serial queue for ordered pmset execution (zero overlapping sudo calls)
    private let pmsetQueue = DispatchQueue(label: "com.pulsebar.clamshell.pmset", qos: .userInitiated)

    // Persisted Preferences
    var isEnabled: Bool {
        didSet {
            guard !isPreviewMode else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            guard !isSyncingInternal else { return }
            reconcile(reason: "toggle", forceAllowRetry: true)
        }
    }

    var mode: ClamshellMode {
        didSet {
            guard !isPreviewMode else { return }
            UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey)
            guard !isSyncingInternal else { return }
            reconcile(reason: "mode", forceAllowRetry: true)
        }
    }

    var keepOnQuit: Bool {
        didSet {
            guard !isPreviewMode else { return }
            UserDefaults.standard.set(keepOnQuit, forKey: Self.keepOnQuitKey)
        }
    }

    // Observable Runtime State
    private var legacyAuthorizedOnDisk: Bool = false
    private var authRejectedBySudo: Bool = false
    private var previewAuthorizedOverride: Bool? = nil

    var isAuthorized: Bool {
        if let override = previewAuthorizedOverride {
            return override
        }
        if authRejectedBySudo {
            return false
        }
        return helper.isAuthorized || legacyAuthorizedOnDisk
    }

    var isBusyAuthorizing: Bool {
        isPreviewMode ? false : helper.isBusy
    }

    private(set) var isSleepDisabledActive: Bool = false
    private(set) var externalSystemSleepDisabled: Bool = false

    var onToast: ((_ message: String, _ icon: String, _ isError: Bool) -> Void)? = nil

    private final class PowerListenerToken: @unchecked Sendable {
        private var source: CFRunLoopSource?

        init(source: CFRunLoopSource) {
            self.source = source
        }

        func invalidate() {
            if let source {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
                CFRunLoopSourceInvalidate(source)
                self.source = nil
            }
        }

        deinit {
            if let source {
                CFRunLoopSourceInvalidate(source)
            }
        }
    }

    // Power & Reconciliation Internals
    private var lastExternalConnected: Bool = true
    private var lastBatteryPercent: Int = 100
    private var lastAppliedSleepDisabled: Bool? = nil
    private var nextRetryAt: Date = .distantPast
    private var applyGeneration: UInt64 = 0
    private var isSyncingInternal: Bool = false
    private var isPreviewMode: Bool = false
    private var powerListenerToken: PowerListenerToken? = nil

    init(helper: PrivilegedHelperManager) {
        self.helper = helper
        let previewLaunch = CommandLine.arguments.contains("--render-previews")
        self.isPreviewMode = previewLaunch

        let defaults = UserDefaults.standard
        self.isEnabled = previewLaunch ? false : defaults.bool(forKey: Self.enabledKey)
        if !previewLaunch,
           let rawMode = defaults.string(forKey: Self.modeKey),
           let parsed = ClamshellMode(rawValue: rawMode) {
            self.mode = parsed
        } else {
            self.mode = .acOnly
        }
        self.keepOnQuit = previewLaunch ? false : defaults.bool(forKey: Self.keepOnQuitKey)

        guard !previewLaunch else { return }

        self.legacyAuthorizedOnDisk = FileManager.default.fileExists(atPath: Self.sudoersPath)
        let power = Self.readLivePowerSourceSnapshot()
        self.lastExternalConnected = power.externalConnected
        self.lastBatteryPercent = power.batteryPercent

        registerPowerListener()
        syncSystemState()

        if isEnabled && isAuthorized {
            reconcile(reason: "startup", forceAllowRetry: true)
        }
    }

    // MARK: - Computed Status & Diagnostics

    var effectiveStatusLabel: String {
        if !isEnabled {
            return externalSystemSleepDisabled ? "外部已开启" : "已关闭"
        }
        if !isAuthorized {
            return "待授权"
        }
        if isSleepDisabledActive {
            return mode == .acOnly ? "合盖稳跑 · 插电" : "合盖稳跑中"
        }
        if mode == .acOnly && !lastExternalConnected {
            return "拔电已暂停"
        }
        if mode == .always && !lastExternalConnected && lastBatteryPercent < 20 {
            return "低电量已恢复"
        }
        return "待生效"
    }

    var diagnosticsSummary: String {
        "enabled=\(isEnabled) auth=\(isAuthorized) mode=\(mode.rawValue) active=\(isSleepDisabledActive) external=\(externalSystemSleepDisabled) keepOnQuit=\(keepOnQuit) ac=\(lastExternalConnected) bat=\(lastBatteryPercent)%"
    }

    // MARK: - Unified Privileged Helper Authorization

    static func isValidSudoersUsername(_ username: String) -> Bool {
        PrivilegedHelperManager.isValidUsername(username)
    }

    func requestAuthorization(enableAfter: Bool = true) {
        guard !isPreviewMode else { return }
        guard !isBusyAuthorizing else { return }

        helper.requestAuthorization { [weak self] ok in
            guard let self else { return }
            self.legacyAuthorizedOnDisk = FileManager.default.fileExists(atPath: Self.sudoersPath)
            self.authRejectedBySudo = false
            self.nextRetryAt = .distantPast
            self.lastAppliedSleepDisabled = nil

            if ok && self.isAuthorized {
                let livePower = Self.readLivePowerSourceSnapshot()
                self.lastExternalConnected = livePower.externalConnected
                self.lastBatteryPercent = livePower.batteryPercent

                if enableAfter {
                    if self.isEnabled {
                        self.reconcile(reason: "authorized", forceAllowRetry: true)
                    } else {
                        self.isEnabled = true
                    }
                } else {
                    self.syncSystemState()
                }
            }
        }
    }

    func revokeAuthorization() {
        guard !isPreviewMode else { return }
        guard !isBusyAuthorizing else { return }

        let shouldRestoreLegacy = !PrivilegedHelperManager.isInstalledOnDisk()
            && FileManager.default.fileExists(atPath: Self.sudoersPath)
            && (isSleepDisabledActive || isEnabled)
        let queue = pmsetQueue

        self.isSleepDisabledActive = false
        self.lastAppliedSleepDisabled = nil
        self.withInternalSync {
            self.isEnabled = false
            UserDefaults.standard.set(false, forKey: Self.enabledKey)
        }

        if shouldRestoreLegacy {
            Task.detached(priority: .userInitiated) {
                _ = queue.sync {
                    Self.runLegacySudoPmset(disableSleep: false, timeoutSeconds: 3.0)
                }
                await MainActor.run {
                    self.helper.revokeAuthorization { [weak self] _ in
                        self?.syncSystemState()
                    }
                }
            }
        } else {
            helper.revokeAuthorization { [weak self] _ in
                self?.syncSystemState()
            }
        }
    }

    func handleUnifiedAuthorizationChanged(_ authorized: Bool) {
        guard !isPreviewMode else { return }
        legacyAuthorizedOnDisk = FileManager.default.fileExists(atPath: Self.sudoersPath)
        authRejectedBySudo = false
        nextRetryAt = .distantPast

        if !authorized && !isAuthorized {
            isSleepDisabledActive = false
            lastAppliedSleepDisabled = nil
            if isEnabled {
                withInternalSync {
                    self.isEnabled = false
                    UserDefaults.standard.set(false, forKey: Self.enabledKey)
                }
            }
        }
        syncSystemState()
    }

    // MARK: - Power State Updates & System Sync

    func updatePowerState(externalConnected: Bool, batteryPercent: Int) {
        guard !isPreviewMode else { return }
        let clampedBattery = min(100, max(0, batteryPercent))
        let changed = (lastExternalConnected != externalConnected) || (lastBatteryPercent != clampedBattery)
        lastExternalConnected = externalConnected
        lastBatteryPercent = clampedBattery

        if changed && isEnabled && isAuthorized {
            reconcile(reason: "telemetry_power", forceAllowRetry: !desiredSleepDisabled)
        }
    }

    func syncSystemState() {
        guard !isPreviewMode else { return }

        helper.syncStatus()
        legacyAuthorizedOnDisk = FileManager.default.fileExists(atPath: Self.sudoersPath)
        if helper.isAuthorized {
            authRejectedBySudo = false
        }
        let livePower = Self.readLivePowerSourceSnapshot()
        lastExternalConnected = livePower.externalConnected
        lastBatteryPercent = livePower.batteryPercent

        if let actual = Self.readSystemSleepDisabledFromIOKit() {
            applyObservedSystemSleepState(actual)
            return
        }

        // Lightweight fallback: parse `pmset -g` off main thread only if IOKit property unavailable
        Task.detached(priority: .utility) {
            let actual = Self.readSystemSleepDisabledFromPmset()
            await MainActor.run {
                self.applyObservedSystemSleepState(actual)
            }
        }
    }

    func onAppTerminate() {
        guard !isPreviewMode else { return }
        stopPowerListener()
        guard isAuthorized, !keepOnQuit, (isSleepDisabledActive || isEnabled) else { return }
        _ = Self.runPmsetDisablesleep(disableSleep: false, timeoutSeconds: 1.5)
        isSleepDisabledActive = false
        lastAppliedSleepDisabled = false
    }

    // MARK: - Preview / QA State Injection (Zero Side Effects)

    func applyPreviewState(
        isEnabled: Bool,
        mode: ClamshellMode = .acOnly,
        keepOnQuit: Bool = false,
        isAuthorized: Bool,
        isSleepDisabledActive: Bool,
        externalSystemSleepDisabled: Bool = false,
        externalConnected: Bool = true,
        batteryPercent: Int = 80
    ) {
        self.isPreviewMode = true
        self.isEnabled = isEnabled
        self.mode = mode
        self.keepOnQuit = keepOnQuit
        self.previewAuthorizedOverride = isAuthorized
        self.isSleepDisabledActive = isSleepDisabledActive
        self.externalSystemSleepDisabled = externalSystemSleepDisabled
        self.lastExternalConnected = externalConnected
        self.lastBatteryPercent = batteryPercent
    }

    // MARK: - Event-Driven IOPSNotification Power Listener (Zero Idle Polling)

    private static let powerSourceCallback: IOPowerSourceCallbackType = { context in
        guard let context else { return }
        let controller = Unmanaged<ClamshellSleepController>.fromOpaque(context).takeUnretainedValue()
        // Callback executes directly on CFRunLoopGetMain() -> zero-latency main-thread wakeup
        MainActor.assumeIsolated {
            controller.handlePowerSourceChanged()
        }
    }

    private func registerPowerListener() {
        guard powerListenerToken == nil else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let unmanagedSource = IOPSNotificationCreateRunLoopSource(Self.powerSourceCallback, context) else {
            Self.logger.error("Failed to create IOPSNotification run loop source")
            return
        }
        let source = unmanagedSource.takeRetainedValue()
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        self.powerListenerToken = PowerListenerToken(source: source)
    }

    private func stopPowerListener() {
        powerListenerToken?.invalidate()
        powerListenerToken = nil
    }

    private func handlePowerSourceChanged() {
        guard !isPreviewMode else { return }
        let livePower = Self.readLivePowerSourceSnapshot()
        let prevAC = lastExternalConnected
        let prevBat = lastBatteryPercent
        lastExternalConnected = livePower.externalConnected
        lastBatteryPercent = livePower.batteryPercent

        guard isEnabled, isAuthorized else { return }
        if prevAC != livePower.externalConnected || prevBat != livePower.batteryPercent {
            // Instant safety reconciliation on AC unplug/plug or battery level transition
            reconcile(reason: "iops_event", forceAllowRetry: !desiredSleepDisabled)
        }
    }

    // MARK: - Safety Reconciliation

    private var desiredSleepDisabled: Bool {
        guard isEnabled, isAuthorized else { return false }
        switch mode {
        case .acOnly:
            return lastExternalConnected
        case .always:
            return lastExternalConnected || lastBatteryPercent >= 20
        }
    }

    private func reconcile(reason: String, forceAllowRetry: Bool = false) {
        guard !isPreviewMode else { return }

        let desired = desiredSleepDisabled

        // If disabled and we never turned sleep off (e.g., external terminal pmset), don't clobber external setting
        if !isEnabled && lastAppliedSleepDisabled != true && !isSleepDisabledActive && reason != "toggle" {
            return
        }

        // Without authorization we cannot invoke sudo pmset
        guard isAuthorized else {
            if !desired {
                isSleepDisabledActive = false
            }
            return
        }

        // Avoid redundant subprocess spawns when state already matches
        let drifted = (isSleepDisabledActive != desired)
        if lastAppliedSleepDisabled == desired && !drifted {
            return
        }

        // Backoff protection on failures: never spin-loop sudo
        if !forceAllowRetry && Date() < nextRetryAt {
            return
        }

        applyGeneration &+= 1
        let gen = applyGeneration
        let queue = pmsetQueue

        queue.async { [weak self] in
            let res = Self.runPmsetDisablesleep(disableSleep: desired, timeoutSeconds: 5.0)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if res.ok {
                    self.nextRetryAt = .distantPast
                    self.authRejectedBySudo = false
                    if gen == self.applyGeneration {
                        self.lastAppliedSleepDisabled = desired
                        self.isSleepDisabledActive = desired
                        if !desired {
                            self.externalSystemSleepDisabled = false
                        }
                    }
                    Self.logger.info("pmset disablesleep -> \(desired ? 1 : 0) (reason=\(reason))")
                } else {
                    Self.logger.error("pmset disablesleep \(desired ? 1 : 0) failed (exit=\(res.exitCode)): \(res.output)")
                    self.lastAppliedSleepDisabled = nil
                    self.nextRetryAt = Date().addingTimeInterval(60)

                    self.helper.syncStatus()
                    self.legacyAuthorizedOnDisk = FileManager.default.fileExists(atPath: Self.sudoersPath)
                    let authRejected = res.output.localizedCaseInsensitiveContains("password is required")
                        || res.output.localizedCaseInsensitiveContains("not allowed")
                    self.authRejectedBySudo = authRejected
                    if !self.isAuthorized {
                        self.isSleepDisabledActive = false
                    }
                    if reason == "toggle" || reason == "mode" || reason == "authorized" {
                        self.onToast?("合盖不休眠生效失败，请重新授权", "exclamationmark.triangle.fill", true)
                    }
                }
            }
        }
    }

    private func applyObservedSystemSleepState(_ actualSleepDisabled: Bool) {
        if actualSleepDisabled {
            if isEnabled && isAuthorized {
                isSleepDisabledActive = true
                externalSystemSleepDisabled = false
                lastAppliedSleepDisabled = true
            } else {
                isSleepDisabledActive = false
                externalSystemSleepDisabled = true
            }
        } else {
            isSleepDisabledActive = false
            externalSystemSleepDisabled = false
            if lastAppliedSleepDisabled == true {
                lastAppliedSleepDisabled = false
            }
        }

        if isEnabled && isAuthorized && desiredSleepDisabled != actualSleepDisabled {
            reconcile(reason: "sync_drift", forceAllowRetry: false)
        }
    }

    private func withInternalSync(_ body: () -> Void) {
        isSyncingInternal = true
        defer { isSyncingInternal = false }
        body()
    }

    // MARK: - Low-Level IOKit & Process Helpers

    private nonisolated static func readLivePowerSourceSnapshot() -> (externalConnected: Bool, batteryPercent: Int) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef],
              !list.isEmpty else {
            // Desktop Mac (no internal battery) -> treat as AC powered
            return (true, 100)
        }

        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            let powerState = desc[kIOPSPowerSourceStateKey as String] as? String
            let isAC = (powerState == (kIOPSACPowerValue as String))
            let curCap = desc[kIOPSCurrentCapacityKey as String] as? Int ?? 100
            let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int ?? 100
            let pct: Int
            if maxCap > 0 {
                pct = min(100, max(0, Int((Double(curCap) / Double(maxCap) * 100.0).rounded())))
            } else {
                pct = min(100, max(0, curCap))
            }
            return (isAC, pct)
        }

        return (true, 100)
    }

    /// Zero-subprocess, zero-root check of current system SleepDisabled via IOPMrootDomain.
    private nonisolated static func readSystemSleepDisabledFromIOKit() -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        guard let prop = IORegistryEntryCreateCFProperty(
            service,
            "SleepDisabled" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() else {
            return nil
        }
        if let boolVal = prop as? Bool {
            return boolVal
        }
        if let numVal = prop as? NSNumber {
            return numVal.intValue != 0
        }
        return nil
    }

    /// Lightweight zero-root fallback via `pmset -g` parsing `SleepDisabled\s+1`.
    private nonisolated static func readSystemSleepDisabledFromPmset() -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = ["-g"]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0,
                  let text = String(data: data, encoding: .utf8) else {
                return false
            }
            return text.range(of: #"SleepDisabled\s+1"#, options: .regularExpression) != nil
        } catch {
            return false
        }
    }

    private final class LegacyPipeBox: @unchecked Sendable {
        var data = Data()
    }

    private nonisolated static func runPmsetDisablesleep(
        disableSleep: Bool,
        timeoutSeconds: Double
    ) -> (ok: Bool, exitCode: Int32, output: String) {
        if PrivilegedHelperManager.isInstalledOnDisk() {
            let res = PrivilegedHelperManager.runHelper(
                ["clamshell", disableSleep ? "on" : "off"],
                timeout: timeoutSeconds
            )
            return (res.ok, res.exitCode, res.stderr)
        }
        if FileManager.default.fileExists(atPath: Self.sudoersPath) {
            return runLegacySudoPmset(disableSleep: disableSleep, timeoutSeconds: timeoutSeconds)
        }
        return (false, -3, "not authorized")
    }

    private nonisolated static func runLegacySudoPmset(
        disableSleep: Bool,
        timeoutSeconds: Double
    ) -> (ok: Bool, exitCode: Int32, output: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        proc.arguments = ["-n", "/usr/bin/pmset", "-a", "disablesleep", disableSleep ? "1" : "0"]
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe

        let finishedSem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in
            finishedSem.signal()
        }

        do {
            try proc.run()
        } catch {
            try? errPipe.fileHandleForReading.close()
            return (false, -1, error.localizedDescription)
        }

        let errBox = LegacyPipeBox()
        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        let waitResult = finishedSem.wait(timeout: .now() + timeoutSeconds)
        if waitResult == .timedOut {
            if proc.isRunning {
                proc.terminate()
            }
            _ = finishedSem.wait(timeout: .now() + 0.5)
            _ = readGroup.wait(timeout: .now() + 0.5)
            return (false, -2, "timeout")
        }

        _ = readGroup.wait(timeout: .now() + 1.0)
        let errStr = String(data: errBox.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (proc.terminationStatus == 0, proc.terminationStatus, errStr)
    }
}
