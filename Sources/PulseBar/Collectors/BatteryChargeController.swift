import Foundation
import IOKit
import AppKit
import Observation
import os.log

// MARK: - Low-Level AppleSMC Charge Control (Invoked via `PulseBar --smc-charge <allow|inhibit|status>`)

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
            if let info = keyInfo(conn: conn, key: "CH0I"), info.dataSize >= 1 {
                let raw = readBytes(conn: conn, key: "CH0I", size: info.dataSize) ?? []
                let inhibited = (raw.first ?? 0) != 0
                print("CH0I:\(inhibited ? "inhibited" : "allowed")")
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
        // 1. Apple Silicon macOS 26/27+ (Tahoe / M1-M5): CHTE (4-byte ui32)
        if let info = keyInfo(conn: conn, key: "CHTE"), info.dataSize == 4 {
            let payload: [UInt8] = inhibit ? [0x01, 0x00, 0x00, 0x00] : [0x00, 0x00, 0x00, 0x00]
            if writeBytes(conn: conn, key: "CHTE", bytes: payload) {
                print("OK:CHTE:\(inhibit ? "inhibited" : "allowed")")
                return true
            }
        }

        // 2. Apple Silicon hardware 80% mode (M3/M4/M5): CHWA (1-byte flag)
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

        // 3. Intel Mac fallback: BCLM (1-byte percentage)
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

// MARK: - Zero-Daemon Battery Charge Limit Controller

@Observable
@MainActor
final class BatteryChargeController {
    private static let logger = Logger(subsystem: "com.pulsebar.app", category: "BatteryLimit")
    private static let sudoersPath = "/etc/sudoers.d/pulsebar-battery"
    nonisolated private static let installedExecPath = "/Applications/PulseBar.app/Contents/MacOS/PulseBar"

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "PulseBar.batteryLimitEnabled")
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
            lastAppliedInhibit = nil
            evaluate(thermal: lastThermal)
        }
    }

    /// Sailing Mode delta (3% / 5% / 8%): holds off recharging until battery drops below (limit - delta)
    var sailingDelta: Int {
        didSet {
            UserDefaults.standard.set(sailingDelta, forKey: "PulseBar.batterySailingDelta")
            lastAppliedInhibit = nil
            evaluate(thermal: lastThermal)
        }
    }

    /// One-click Top Up to 100% (auto-resets when battery reaches 100% or AC is unplugged)
    var isTopUpActive: Bool = false {
        didSet {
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

    private var lastAppliedInhibit: Bool? = nil
    private var nextRetryAt: Date = .distantPast
    private var lastThermal = ThermalAndPowerMetrics()

    init() {
        let savedLimit = UserDefaults.standard.integer(forKey: "PulseBar.batteryChargeLimit")
        self.chargeLimit = [75, 80, 85, 90].contains(savedLimit) ? savedLimit : 80
        let savedDelta = UserDefaults.standard.integer(forKey: "PulseBar.batterySailingDelta")
        self.sailingDelta = [3, 5, 8].contains(savedDelta) ? savedDelta : 5
        self.isEnabled = UserDefaults.standard.bool(forKey: "PulseBar.batteryLimitEnabled")
        refreshAuthorizationState()
    }

    var isInstalledInApplications: Bool {
        FileManager.default.isExecutableFile(atPath: Self.installedExecPath)
    }

    var statusLabel: String {
        if isHardwareUnsupported { return "系统原生接管" }
        if !isEnabled { return "未开启" }
        if !isAuthorized { return "需授权" }
        if isTopUpActive { return "临时充满中" }
        if isChargingInhibited { return "保护中 · \(chargeLimit)%" }
        return "充电中 · 上限 \(chargeLimit)%"
    }

    func openSystemBatterySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func refreshAuthorizationState() {
        isAuthorized = FileManager.default.fileExists(atPath: Self.sudoersPath) && isInstalledInApplications
        checkConflictingApps()
        if isAuthorized && activeSMCKey.isEmpty && !isHardwareUnsupported {
            Task.detached(priority: .utility) {
                let res = Self.runSudoSMCOutput(action: "status")
                let key = res.output.split(separator: ":").first.map(String.init) ?? ""
                await MainActor.run {
                    self.lastSMCProbeNote = res.output.isEmpty ? "exit=\(res.exitCode)" : res.output
                    if res.exitCode == 4 || key == "UNSUPPORTED" {
                        self.isHardwareUnsupported = true
                    } else if res.ok && !key.isEmpty {
                        self.activeSMCKey = key
                        self.isHardwareUnsupported = false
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

    /// Always restore default charging on app quit so the Mac is never left unable to charge.
    func restoreChargingOnQuit() {
        guard isAuthorized, (isChargingInhibited || isEnabled) else { return }
        _ = runSudoSMC(action: "allow")
    }

    // MARK: - One-Time Sudoers Authorization (Zero Resident Root Daemon)

    func requestAuthorization() {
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
        if !isEnabled { isEnabled = true }
        isTopUpActive.toggle()
        onToast?(
            isTopUpActive ? "已开启临时充满 100%，充满或拔电后自动恢复 \(chargeLimit)% 上限" : "已恢复 \(chargeLimit)% 充电上限保护",
            isTopUpActive ? "bolt.fill" : "bolt.shield.fill",
            false
        )
    }

    // MARK: - Helper Execution

    private func applySMCDecision(inhibit: Bool, force: Bool) {
        if isHardwareUnsupported { return }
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
            proc.waitUntilExit()
            let outData = pipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let outStr = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let combined = outStr.isEmpty ? errStr : outStr
            return (proc.terminationStatus == 0, proc.terminationStatus, combined)
        } catch {
            return (false, -1, error.localizedDescription)
        }
    }
}
