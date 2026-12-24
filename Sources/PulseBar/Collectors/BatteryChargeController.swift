import Foundation
import IOKit
import AppKit
import Observation
import ObjectiveC
import Darwin
import notify
import os.log

// MARK: - Battery Charge Control Backend Tier

enum BatteryChargeBackend: String {
    case powerUI
    case legacySMC
    case unsupported
}

// MARK: - Tier 1: Native PowerUI MCL Client (macOS 26.4+ / 27.x, M1–M5, Zero Sudo)

private final class PowerUIChargeClient: @unchecked Sendable {
    private typealias AllocFn = @convention(c) (AnyObject, Selector) -> UnsafeMutableRawPointer?
    private typealias InitWithNameFn = @convention(c) (UnsafeMutableRawPointer, Selector, NSString) -> Unmanaged<AnyObject>?
    private typealias BoolNoArgFn = @convention(c) (AnyObject, Selector) -> Bool
    private typealias ArrayErrFn = @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Unmanaged<NSArray>?
    private typealias UInt64ErrFn = @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?) -> UInt64
    private typealias UInt8ErrFn = @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?) -> UInt8
    private typealias BoolErrFn = @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool
    private typealias SetLimitErrFn = @convention(c) (AnyObject, Selector, UInt8, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool

    private static let frameworkPath = "/System/Library/PrivateFrameworks/PowerUI.framework/Versions/A/PowerUI"
    private static let calibrationNotifyName = "com.apple.system.powersources.chargingtofulloverride"

    private let client: AnyObject
    private let cls: AnyClass
    private let queue = DispatchQueue(label: "com.pulsebar.powerui", qos: .userInitiated)
    private var calibrationToken: Int32 = 0
    private var hasCalibrationToken: Bool = false

    private init?(client: AnyObject, cls: AnyClass) {
        self.client = client
        self.cls = cls

        var token: Int32 = 0
        if notify_register_check(Self.calibrationNotifyName, &token) == NOTIFY_STATUS_OK {
            self.calibrationToken = token
            self.hasCalibrationToken = true
        }
    }

    deinit {
        if hasCalibrationToken {
            _ = notify_cancel(calibrationToken)
        }
    }

    static func loadIfSupported() -> PowerUIChargeClient? {
        // Keep PowerUI loaded for the process lifetime (never dlclose ObjC frameworks)
        guard dlopen(frameworkPath, RTLD_NOW) != nil else { return nil }
        guard let cls = NSClassFromString("PowerUISmartChargeClient") as? NSObject.Type else { return nil }

        let allocSel = NSSelectorFromString("alloc")
        let initSel = NSSelectorFromString("initWithClientName:")
        let supportedSel = NSSelectorFromString("isMCLSupported")

        guard class_respondsToSelector(cls, initSel),
              class_respondsToSelector(cls, supportedSel),
              let metaCls = object_getClass(cls),
              let allocImp = class_getMethodImplementation(metaCls, allocSel),
              let initImp = class_getMethodImplementation(cls, initSel),
              let supImp = class_getMethodImplementation(cls, supportedSel) else {
            return nil
        }

        let allocFn = unsafeBitCast(allocImp, to: AllocFn.self)
        let initFn = unsafeBitCast(initImp, to: InitWithNameFn.self)
        guard let rawObj = allocFn(cls, allocSel),
              let clientObj = initFn(rawObj, initSel, "PulseBar" as NSString)?.takeRetainedValue() else {
            return nil
        }

        let isSupported = unsafeBitCast(supImp, to: BoolNoArgFn.self)(clientObj, supportedSel)
        guard isSupported else { return nil }

        return PowerUIChargeClient(client: clientObj, cls: cls)
    }

    func availableLimits() -> [Int] {
        queue.sync {
            let sel = NSSelectorFromString("availableChargeLimitsWithError:")
            guard class_respondsToSelector(cls, sel),
                  let imp = class_getMethodImplementation(cls, sel) else {
                return [80, 85, 90]
            }
            var err: NSError? = nil
            let fn = unsafeBitCast(imp, to: ArrayErrFn.self)
            guard let arr = fn(client, sel, &err)?.takeUnretainedValue() else {
                return [80, 85, 90]
            }
            let nums = arr.compactMap { ($0 as? NSNumber)?.intValue }
            let filtered = nums.filter { $0 >= 75 && $0 <= 95 }.sorted()
            return filtered.isEmpty ? [80, 85, 90] : filtered
        }
    }

    func readStatus() -> (enabledState: UInt64, limit: Int, errorMessage: String?) {
        queue.sync {
            var enabledState: UInt64 = 0
            var limit: Int = 80
            var errMsg: String? = nil

            let enSel = NSSelectorFromString("isMCLCurrentlyEnabled:")
            if class_respondsToSelector(cls, enSel),
               let imp = class_getMethodImplementation(cls, enSel) {
                var err: NSError? = nil
                enabledState = unsafeBitCast(imp, to: UInt64ErrFn.self)(client, enSel, &err)
                if let err { errMsg = err.localizedDescription }
            }

            let limSel = NSSelectorFromString("getMCLLimitWithError:")
            if class_respondsToSelector(cls, limSel),
               let imp = class_getMethodImplementation(cls, limSel) {
                var err: NSError? = nil
                let rawLimit = unsafeBitCast(imp, to: UInt8ErrFn.self)(client, limSel, &err)
                if rawLimit >= 50 && rawLimit <= 100 {
                    limit = Int(rawLimit)
                }
                if let err, errMsg == nil { errMsg = err.localizedDescription }
            }

            return (enabledState, limit, errMsg)
        }
    }

    func setEnabled(_ enabled: Bool, limit: Int) -> (ok: Bool, note: String) {
        queue.sync {
            if enabled {
                let enableSel = NSSelectorFromString("enableMCL:")
                let setLimitSel = NSSelectorFromString("setMCLLimit:error:")
                guard class_respondsToSelector(cls, enableSel),
                      class_respondsToSelector(cls, setLimitSel),
                      let enableImp = class_getMethodImplementation(cls, enableSel),
                      let setLimitImp = class_getMethodImplementation(cls, setLimitSel) else {
                    return (false, "PowerUI selectors unavailable")
                }

                var enErr: NSError? = nil
                let enOK = unsafeBitCast(enableImp, to: BoolErrFn.self)(client, enableSel, &enErr)

                let clamped = UInt8(min(100, max(80, limit)))
                var limErr: NSError? = nil
                let limOK = unsafeBitCast(setLimitImp, to: SetLimitErrFn.self)(client, setLimitSel, clamped, &limErr)

                if enOK && limOK && enErr == nil && limErr == nil {
                    return (true, "PowerUI:MCL(enabled=1,limit=\(clamped))")
                }
                let msg = limErr?.localizedDescription ?? enErr?.localizedDescription ?? "en=\(enOK),lim=\(limOK)"
                return (limOK && enOK, "PowerUI:err(\(msg))")
            } else {
                let disableSel = NSSelectorFromString("disableMCL:")
                guard class_respondsToSelector(cls, disableSel),
                      let disableImp = class_getMethodImplementation(cls, disableSel) else {
                    return (false, "PowerUI disableMCL unavailable")
                }

                var err: NSError? = nil
                let ok = unsafeBitCast(disableImp, to: BoolErrFn.self)(client, disableSel, &err)
                if ok && err == nil {
                    return (true, "PowerUI:MCL(enabled=0)")
                }
                return (ok, "PowerUI:err(\(err?.localizedDescription ?? "disable failed"))")
            }
        }
    }

    func isSystemCalibrating() -> Bool {
        guard hasCalibrationToken else { return false }
        var state: UInt64 = 0
        guard notify_get_state(calibrationToken, &state) == NOTIFY_STATUS_OK else { return false }
        return state != 0
    }
}

// MARK: - Tier 2: Low-Level AppleSMC Charge Control (Invoked via `PulseBar --smc-charge <allow|inhibit|status>`)

enum SMCChargeCLI {
    // Exact 80-byte C ABI layout matching AppleSMC's SMCKeyData_t
    private struct SMCKeyData {
        var key: UInt32 = 0
        var major: UInt8 = 0; var minor: UInt8 = 0; var build: UInt8 = 0; var reserved: UInt8 = 0
        var release: UInt16 = 0; var _pad1: UInt16 = 0; var version: UInt16 = 0; var length: UInt16 = 0
        var cpuPLimit: UInt32 = 0; var gpuPLimit: UInt32 = 0; var memPLimit: UInt32 = 0
        var dataSize: UInt32 = 0; var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0; var _pad2: (UInt8, UInt8, UInt8) = (0, 0, 0)
        var result: UInt8 = 0; var status: UInt8 = 0; var data8: UInt8 = 0; var _pad3: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
    }

    static func run(action: String) -> Int32 {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard svc != 0 else {
            fputs("ERR: AppleSMC service unavailable\n", stderr)
            return 2
        }
        defer { IOObjectRelease(svc) }

        var conn: io_connect_t = 0
        guard IOServiceOpen(svc, mach_task_self_, 0, &conn) == kIOReturnSuccess else {
            fputs("ERR: Failed to open AppleSMC\n", stderr)
            return 3
        }
        defer { IOServiceClose(conn) }

        switch action {
        case "inhibit":
            return applyCharging(conn: conn, inhibit: true) ? 0 : 1
        case "allow":
            return applyCharging(conn: conn, inhibit: false) ? 0 : 1
        case "status":
            if let info = keyInfo(conn: conn, key: "CHTE"), info.dataSize >= 1 && info.dataSize <= 4 {
                let raw = readBytes(conn: conn, key: "CHTE", size: info.dataSize) ?? []
                let inhibited = (raw.first ?? 0) != 0
                print("CHTE:\(inhibited ? "inhibited" : "allowed")")
                return 0
            }
            if let info = keyInfo(conn: conn, key: "CHWA"), info.dataSize == 1 {
                let raw = readBytes(conn: conn, key: "CHWA", size: 1) ?? []
                let inhibited = (raw.first ?? 0) != 0
                print("CHWA:\(inhibited ? "inhibited" : "allowed")")
                return 0
            }
            if let info = keyInfo(conn: conn, key: "CH0B"), info.dataSize >= 1 {
                let raw = readBytes(conn: conn, key: "CH0B", size: info.dataSize) ?? []
                let inhibited = (raw.first ?? 0) != 0
                print("CH0B:\(inhibited ? "inhibited" : "allowed")")
                return 0
            }
            if let info = keyInfo(conn: conn, key: "BCLM"), info.dataSize >= 1 {
                let raw = readBytes(conn: conn, key: "BCLM", size: info.dataSize) ?? []
                print("BCLM:\(raw.first ?? 100)")
                return 0
            }
            print("UNSUPPORTED")
            return 4
        default:
            fputs("Usage: PulseBar --smc-charge <allow|inhibit|status>\n", stderr)
            return 64
        }
    }

    private static func applyCharging(conn: io_connect_t, inhibit: Bool) -> Bool {
        // 1. Apple Silicon macOS 15.7 / 26.0–26.6: CHTE (4-byte ui32)
        if let info = keyInfo(conn: conn, key: "CHTE"), info.dataSize == 4 {
            let payload: [UInt8] = inhibit ? [0x01, 0x00, 0x00, 0x00] : [0x00, 0x00, 0x00, 0x00]
            if writeBytes(conn: conn, key: "CHTE", bytes: payload) {
                print("OK:CHTE:\(inhibit ? "inhibited" : "allowed")")
                return true
            }
        }

        // 2. Apple Silicon hardware 80% mode: CHWA (1-byte flag)
        if let info = keyInfo(conn: conn, key: "CHWA"), info.dataSize == 1 {
            if writeBytes(conn: conn, key: "CHWA", bytes: [inhibit ? 0x01 : 0x00]) {
                print("OK:CHWA:\(inhibit ? "inhibited" : "allowed")")
                return true
            }
        }

        // 3. Apple Silicon macOS 14/15: CH0B + CH0C (1-byte hex_)
        var wroteLegacy = false
        if let infoB = keyInfo(conn: conn, key: "CH0B"), infoB.dataSize == 1 {
            if writeBytes(conn: conn, key: "CH0B", bytes: [inhibit ? 0x02 : 0x00]) {
                wroteLegacy = true
            }
        }
        if let infoC = keyInfo(conn: conn, key: "CH0C"), infoC.dataSize == 1 {
            if writeBytes(conn: conn, key: "CH0C", bytes: [inhibit ? 0x02 : 0x00]) {
                wroteLegacy = true
            }
        }
        if wroteLegacy {
            print("OK:CH0B:\(inhibit ? "inhibited" : "allowed")")
            return true
        }

        // 4. Intel Mac fallback: BCLM (1-byte percentage)
        if let info = keyInfo(conn: conn, key: "BCLM"), info.dataSize == 1 {
            let pct: UInt8 = inhibit ? 80 : 100
            if writeBytes(conn: conn, key: "BCLM", bytes: [pct]) {
                print("OK:BCLM:\(pct)")
                return true
            }
        }

        fputs("ERR: No writable AppleSMC charging key found (are you running as root?)\n", stderr)
        return false
    }

    private static func fourCC(_ s: String) -> UInt32 {
        s.utf8.prefix(4).reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private static func keyInfo(conn: io_connect_t, key: String) -> (dataType: UInt32, dataSize: UInt32)? {
        var inp = SMCKeyData()
        var out = SMCKeyData()
        inp.key = fourCC(key)
        inp.data8 = 9 // kSMCGetKeyInfo
        var outSize = MemoryLayout<SMCKeyData>.stride
        let res = IOConnectCallStructMethod(conn, 2, &inp, MemoryLayout<SMCKeyData>.stride, &out, &outSize)
        guard res == kIOReturnSuccess, out.result == 0, out.dataSize > 0, out.dataSize <= 32 else { return nil }
        return (out.dataType, out.dataSize)
    }

    private static func readBytes(conn: io_connect_t, key: String, size: UInt32) -> [UInt8]? {
        var inp = SMCKeyData()
        var out = SMCKeyData()
        inp.key = fourCC(key)
        inp.dataSize = size
        inp.data8 = 5 // kSMCReadKey
        var outSize = MemoryLayout<SMCKeyData>.stride
        let res = IOConnectCallStructMethod(conn, 2, &inp, MemoryLayout<SMCKeyData>.stride, &out, &outSize)
        guard res == kIOReturnSuccess, out.result == 0 else { return nil }
        return withUnsafeBytes(of: out.bytes) { Array($0.prefix(Int(size))) }
    }

    private static func writeBytes(conn: io_connect_t, key: String, bytes: [UInt8]) -> Bool {
        guard !bytes.isEmpty, bytes.count <= 32 else { return false }
        var inp = SMCKeyData()
        var out = SMCKeyData()
        inp.key = fourCC(key)
        inp.dataSize = UInt32(bytes.count)
        inp.data8 = 6 // kSMCWriteKey
        withUnsafeMutableBytes(of: &inp.bytes) { buf in
            for (i, b) in bytes.enumerated() {
                buf[i] = b
            }
        }
        var outSize = MemoryLayout<SMCKeyData>.stride
        let res = IOConnectCallStructMethod(conn, 2, &inp, MemoryLayout<SMCKeyData>.stride, &out, &outSize)
        return res == kIOReturnSuccess && out.result == 0
    }
}

// MARK: - 3-Tier Zero-Daemon Battery Charge Limit Controller

@Observable
@MainActor
final class BatteryChargeController {
    private static let logger = Logger(subsystem: "com.pulsebar.app", category: "BatteryLimit")
    private static let sudoersPath = "/etc/sudoers.d/pulsebar-battery"
    nonisolated private static let installedExecPath = "/Applications/PulseBar.app/Contents/MacOS/PulseBar"

    private(set) var backend: BatteryChargeBackend = .unsupported
    private(set) var availableLimits: [Int] = [80, 85, 90]
    private(set) var isSystemCalibrating: Bool = false

    var usesNativePowerUI: Bool { backend == .powerUI }

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "PulseBar.batteryLimitEnabled")
            guard !isSyncingFromSystem else { return }

            if backend == .powerUI {
                if !isEnabled {
                    syncFromSystem { self.isTopUpActive = false }
                    isChargingInhibited = false
                    applyPowerUIDecision(enabled: false, limit: chargeLimit)
                } else {
                    if !availableLimits.contains(chargeLimit) {
                        let fallback = availableLimits.first ?? 80
                        syncFromSystem {
                            self.chargeLimit = fallback
                            UserDefaults.standard.set(fallback, forKey: "PulseBar.batteryChargeLimit")
                        }
                    }
                    if !isTopUpActive {
                        applyPowerUIDecision(enabled: true, limit: chargeLimit)
                    }
                }
                return
            }

            if !isEnabled {
                isTopUpActive = false
                if isAuthorized {
                    applySMCDecision(inhibit: false, force: true)
                }
            } else {
                lastAppliedInhibit = nil
                evaluate(thermal: lastThermal)
            }
        }
    }

    var chargeLimit: Int {
        didSet {
            UserDefaults.standard.set(chargeLimit, forKey: "PulseBar.batteryChargeLimit")
            guard !isSyncingFromSystem else { return }

            if backend == .powerUI {
                if isEnabled && !isTopUpActive {
                    applyPowerUIDecision(enabled: true, limit: chargeLimit)
                }
                return
            }

            lastAppliedInhibit = nil
            evaluate(thermal: lastThermal)
        }
    }

    /// Sailing Mode delta (3% / 5% / 8%): holds off recharging until battery drops below (limit - delta) (Legacy SMC only)
    var sailingDelta: Int {
        didSet {
            UserDefaults.standard.set(sailingDelta, forKey: "PulseBar.batterySailingDelta")
            guard !isSyncingFromSystem, backend == .legacySMC else { return }
            lastAppliedInhibit = nil
            evaluate(thermal: lastThermal)
        }
    }

    /// One-click Top Up to 100% (auto-resets when battery reaches 99–100% or AC is unplugged)
    var isTopUpActive: Bool = false {
        didSet {
            guard !isSyncingFromSystem else { return }

            if backend == .powerUI {
                if isTopUpActive {
                    isChargingInhibited = false
                    applyPowerUIDecision(enabled: false, limit: chargeLimit)
                } else if isEnabled {
                    applyPowerUIDecision(enabled: true, limit: chargeLimit)
                }
                return
            }

            lastAppliedInhibit = nil
            evaluate(thermal: lastThermal)
        }
    }

    private(set) var isAuthorized: Bool = false
    private(set) var isChargingInhibited: Bool = false
    private(set) var activeSMCKey: String = ""
    private(set) var lastSMCProbeNote: String = ""
    private(set) var isHardwareUnsupported: Bool = false
    private(set) var isConflictingAppRunning: Bool = false
    private(set) var isBusyAuthorizing: Bool = false

    var onToast: ((_ message: String, _ icon: String, _ isError: Bool) -> Void)? = nil

    private var powerUIClient: PowerUIChargeClient? = nil
    private var isSyncingFromSystem: Bool = false
    private var lastUserMutationAt: Date = .distantPast
    private var lastPowerUISyncAt: Date = .distantPast
    private var lastAppliedInhibit: Bool? = nil
    private var nextRetryAt: Date = .distantPast
    private var lastThermal = ThermalAndPowerMetrics()

    init() {
        let savedLimit = UserDefaults.standard.integer(forKey: "PulseBar.batteryChargeLimit")
        self.chargeLimit = [75, 80, 85, 90, 95].contains(savedLimit) ? savedLimit : 80
        let savedDelta = UserDefaults.standard.integer(forKey: "PulseBar.batterySailingDelta")
        self.sailingDelta = [3, 5, 8].contains(savedDelta) ? savedDelta : 5
        self.isEnabled = UserDefaults.standard.bool(forKey: "PulseBar.batteryLimitEnabled")

        if let client = PowerUIChargeClient.loadIfSupported() {
            // Tier 1: Native macOS PowerUI MCL (zero sudo, firmware-enforced across sleep/quit)
            self.powerUIClient = client
            self.backend = .powerUI
            self.isAuthorized = true
            self.isHardwareUnsupported = false
            self.activeSMCKey = "PowerUI"
            self.availableLimits = client.availableLimits()
            self.isSystemCalibrating = client.isSystemCalibrating()

            let status = client.readStatus()
            syncFromSystem {
                self.isEnabled = (status.enabledState == 1)
                if self.availableLimits.contains(status.limit) {
                    self.chargeLimit = status.limit
                } else if !self.availableLimits.contains(self.chargeLimit) {
                    self.chargeLimit = self.availableLimits.first ?? 80
                }
                UserDefaults.standard.set(self.isEnabled, forKey: "PulseBar.batteryLimitEnabled")
                UserDefaults.standard.set(self.chargeLimit, forKey: "PulseBar.batteryChargeLimit")
            }
            self.lastPowerUISyncAt = Date()
            self.lastSMCProbeNote = status.errorMessage ?? "PowerUI:MCL(enabled=\(status.enabledState),limit=\(status.limit))"
            checkConflictingApps()
        } else {
            // Tier 2: Legacy AppleSMC (or transitions to Tier 3 unsupported on probe)
            self.backend = .legacySMC
            self.availableLimits = [75, 80, 85, 90]
            if ![75, 80, 85, 90].contains(self.chargeLimit) {
                syncFromSystem { self.chargeLimit = 80 }
            }
            refreshAuthorizationState()
        }
    }

    var isInstalledInApplications: Bool {
        FileManager.default.isExecutableFile(atPath: Self.installedExecPath)
    }

    var statusLabel: String {
        if isHardwareUnsupported || backend == .unsupported { return "系统原生接管" }
        if isSystemCalibrating { return "系统例行校准充满中" }
        if !isEnabled { return "未开启" }
        if !isAuthorized { return "需授权" }
        if isTopUpActive { return "临时充满中" }
        if isChargingInhibited { return "保护中 · \(chargeLimit)%" }
        if backend == .powerUI { return "原生保护 · 上限 \(chargeLimit)%" }
        return "充电中 · 上限 \(chargeLimit)%"
    }

    func openSystemBatterySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func refreshAuthorizationState() {
        checkConflictingApps()

        if backend == .powerUI {
            isAuthorized = true
            isHardwareUnsupported = false
            activeSMCKey = "PowerUI"
            syncPowerUIStateAsync(force: true)
            return
        }

        isAuthorized = FileManager.default.fileExists(atPath: Self.sudoersPath) && isInstalledInApplications
        if isAuthorized && activeSMCKey.isEmpty && !isHardwareUnsupported {
            Task.detached(priority: .utility) {
                let res = Self.runSudoSMCOutput(action: "status")
                let key = res.output.split(separator: ":").first.map(String.init) ?? ""
                await MainActor.run {
                    self.lastSMCProbeNote = res.output.isEmpty ? "exit=\(res.exitCode)" : res.output
                    if res.exitCode == 4 || key == "UNSUPPORTED" {
                        self.isHardwareUnsupported = true
                        self.backend = .unsupported
                    } else if res.ok && !key.isEmpty {
                        self.activeSMCKey = key
                        self.isHardwareUnsupported = false
                        self.backend = .legacySMC
                    }
                }
            }
        }
    }

    func checkConflictingApps() {
        let running = NSWorkspace.shared.runningApplications
        isConflictingAppRunning = running.contains { app in
            let name = (app.localizedName ?? "").lowercased()
            let bid = (app.bundleIdentifier ?? "").lowercased()
            return name.contains("aldente") || bid.contains("aldente") || name.contains("battery toolkit")
        }
    }

    /// Called on every telemetry update (piggybacks on existing timer: 0 extra wakeups!)
    func evaluate(thermal: ThermalAndPowerMetrics) {
        lastThermal = thermal
        guard thermal.hasBattery else { return }

        // Auto-finish Top Up when fully charged or unplugged
        if isTopUpActive && (thermal.batteryPercent >= 99 || !thermal.externalConnected) {
            isTopUpActive = false
        }

        if backend == .powerUI {
            if let client = powerUIClient {
                isSystemCalibrating = client.isSystemCalibrating()
            }
            isChargingInhibited = isEnabled && !isTopUpActive && !isSystemCalibrating
                && thermal.externalConnected && thermal.batteryPercent >= chargeLimit && !thermal.isCharging

            // Periodically reconcile with System Settings -> Battery (every 30s, never clobbering recent user edits)
            if Date().timeIntervalSince(lastPowerUISyncAt) >= 30 {
                syncPowerUIStateAsync(force: false)
            }
            return
        }

        guard isEnabled, isAuthorized, !isHardwareUnsupported else { return }
        if Date() < nextRetryAt { return }

        let shouldInhibit: Bool
        if isTopUpActive {
            shouldInhibit = false
        } else if thermal.batteryPercent >= chargeLimit {
            shouldInhibit = true
        } else if thermal.batteryPercent <= max(50, chargeLimit - sailingDelta) {
            shouldInhibit = false
        } else {
            // Inside sailing band (e.g. 75..79% for 80% limit): preserve current state
            return
        }

        applySMCDecision(inhibit: shouldInhibit, force: false)
    }

    /// Restore default charging on app quit for legacy SMC only.
    /// Native PowerUI MCL is firmware-managed and safely protects the battery even after quit.
    func restoreChargingOnQuit() {
        guard backend == .legacySMC else { return }
        guard isAuthorized, (isChargingInhibited || isEnabled) else { return }
        _ = runSudoSMC(action: "allow")
    }

    // MARK: - One-Time Sudoers Authorization (Tier 2 Legacy SMC Only)

    func requestAuthorization() {
        if backend == .powerUI {
            isAuthorized = true
            isEnabled = true
            return
        }
        guard isInstalledInApplications else {
            onToast?("请先将 PulseBar.app 移入「应用程序」文件夹后再授权", "folder.badge.exclamationmark", true)
            return
        }
        guard !isBusyAuthorizing else { return }
        isBusyAuthorizing = true

        let exec = Self.installedExecPath
        let sudoersFile = Self.sudoersPath
        let rule = "%admin ALL=(root) NOPASSWD: \(exec) --smc-charge allow, \(exec) --smc-charge inhibit, \(exec) --smc-charge status"
        let shellCmd = """
        tmp=$(mktemp) && printf '%s\\n' '\(rule)' > "$tmp" && /usr/sbin/visudo -cf "$tmp" && install -m 0440 -o root -g wheel "$tmp" '\(sudoersFile)' && rm -f "$tmp"
        """
        let escaped = shellCmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"

        Task.detached(priority: .userInitiated) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", script]
            let errPipe = Pipe()
            proc.standardError = errPipe
            proc.standardOutput = FileHandle.nullDevice
            try? proc.run()
            proc.waitUntilExit()
            let ok = (proc.terminationStatus == 0)

            await MainActor.run {
                self.isBusyAuthorizing = false
                self.refreshAuthorizationState()
                if ok && self.isAuthorized {
                    self.isEnabled = true
                    self.lastAppliedInhibit = nil
                    self.evaluate(thermal: self.lastThermal)
                    self.onToast?("已授权电池充电上限保护（零常驻进程）", "bolt.shield.fill", false)
                } else {
                    self.onToast?("未完成授权，已取消电池管控", "xmark.circle.fill", true)
                }
            }
        }
    }

    func revokeAuthorization() {
        if backend == .powerUI {
            isEnabled = false
            onToast?("已关闭电池充电上限保护", "checkmark.circle.fill", false)
            return
        }
        if isAuthorized {
            _ = runSudoSMC(action: "allow")
        }
        let sudoersFile = Self.sudoersPath
        let script = "do shell script \"rm -f '\(sudoersFile)'\" with administrator privileges"
        Task.detached(priority: .userInitiated) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", script]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try? proc.run()
            proc.waitUntilExit()
            await MainActor.run {
                self.isEnabled = false
                self.isChargingInhibited = false
                self.lastAppliedInhibit = nil
                self.refreshAuthorizationState()
                self.onToast?("已撤销电池管控授权并恢复系统默认充电", "checkmark.circle.fill", false)
            }
        }
    }

    func toggleTopUp() {
        if !isEnabled {
            if backend == .powerUI {
                syncFromSystem {
                    self.isEnabled = true
                    UserDefaults.standard.set(true, forKey: "PulseBar.batteryLimitEnabled")
                }
            } else {
                isEnabled = true
            }
        }
        isTopUpActive.toggle()
        onToast?(
            isTopUpActive ? "已开启临时充满 100%，充满或拔电后自动恢复 \(chargeLimit)% 上限" : "已恢复 \(chargeLimit)% 充电上限保护",
            isTopUpActive ? "bolt.fill" : "bolt.shield.fill",
            false
        )
    }

    // MARK: - Tier 1 PowerUI Helpers

    private func syncFromSystem(_ body: () -> Void) {
        isSyncingFromSystem = true
        defer { isSyncingFromSystem = false }
        body()
    }

    private func applyPowerUIDecision(enabled: Bool, limit: Int) {
        guard let client = powerUIClient else { return }
        lastUserMutationAt = Date()

        Task.detached(priority: .userInitiated) {
            let res = client.setEnabled(enabled, limit: limit)
            await MainActor.run {
                self.lastSMCProbeNote = res.note
                self.lastPowerUISyncAt = Date()
                if res.ok {
                    Self.logger.info("PowerUI MCL updated -> enabled=\(enabled) limit=\(limit)")
                } else {
                    Self.logger.error("PowerUI MCL update failed: \(res.note)")
                    self.onToast?("系统充电上限设置未生效，请在系统设置中确认", "exclamationmark.triangle.fill", true)
                }
            }
        }
    }

    private func syncPowerUIStateAsync(force: Bool) {
        guard let client = powerUIClient else { return }
        // Give powerd a 6-second settling window after user clicks
        if !force && Date().timeIntervalSince(lastUserMutationAt) < 6.0 { return }
        if force && Date().timeIntervalSince(lastUserMutationAt) < 2.5 { return }
        lastPowerUISyncAt = Date()

        Task.detached(priority: .utility) {
            let status = client.readStatus()
            let calibrating = client.isSystemCalibrating()
            await MainActor.run {
                if Date().timeIntervalSince(self.lastUserMutationAt) < 5.0 { return }
                self.isSystemCalibrating = calibrating
                self.lastSMCProbeNote = status.errorMessage ?? "PowerUI:MCL(enabled=\(status.enabledState),limit=\(status.limit))"
                self.syncFromSystem {
                    if !self.isTopUpActive {
                        self.isEnabled = (status.enabledState == 1)
                        UserDefaults.standard.set(self.isEnabled, forKey: "PulseBar.batteryLimitEnabled")
                    }
                    if self.availableLimits.contains(status.limit) {
                        self.chargeLimit = status.limit
                        UserDefaults.standard.set(self.chargeLimit, forKey: "PulseBar.batteryChargeLimit")
                    }
                }
            }
        }
    }

    // MARK: - Tier 2 Legacy SMC Helper Execution

    private func applySMCDecision(inhibit: Bool, force: Bool) {
        if isHardwareUnsupported || backend != .legacySMC { return }
        if !force, lastAppliedInhibit == inhibit { return }
        if !force, Date() < nextRetryAt { return }
        lastAppliedInhibit = inhibit
        let action = inhibit ? "inhibit" : "allow"

        Task.detached(priority: .utility) {
            let res = Self.runSudoSMCOutput(action: action)
            await MainActor.run {
                if res.ok {
                    self.isChargingInhibited = inhibit
                    self.nextRetryAt = .distantPast
                    let parts = res.output.split(separator: ":")
                    if parts.count >= 2 {
                        self.activeSMCKey = String(parts[1])
                    }
                    Self.logger.info("SMC battery charge state -> \(action) (\(self.activeSMCKey))")
                } else {
                    self.lastAppliedInhibit = nil
                    self.lastSMCProbeNote = res.output.isEmpty ? "exit=\(res.exitCode)" : res.output
                    if res.exitCode == 4 || res.output.contains("No writable AppleSMC") || res.output.contains("UNSUPPORTED") {
                        // Hardware/macOS locked SMC charging keys — stop spawning sudo immediately (0% CPU!)
                        self.isHardwareUnsupported = true
                        self.backend = .unsupported
                    } else {
                        // Transient failure backoff: never tight-loop sudo
                        self.nextRetryAt = Date().addingTimeInterval(60)
                    }
                    Self.logger.error("Failed to apply SMC battery state -> \(action): \(self.lastSMCProbeNote)")
                }
            }
        }
    }

    private func runSudoSMC(action: String) -> Bool {
        Self.runSudoSMCOutput(action: action).ok
    }

    private nonisolated static func runSudoSMCOutput(action: String) -> (ok: Bool, exitCode: Int32, output: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        proc.arguments = ["-n", installedExecPath, "--smc-charge", action]
        let pipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = errPipe
        do {
            try proc.run()
            var outData = Data()
            var errData = Data()
            let group = DispatchGroup()
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                outData = pipe.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
            proc.waitUntilExit()
            group.wait()
            let outStr = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let combined = outStr.isEmpty ? errStr : outStr
            return (proc.terminationStatus == 0, proc.terminationStatus, combined)
        } catch {
            return (false, -1, error.localizedDescription)
        }
    }
}
