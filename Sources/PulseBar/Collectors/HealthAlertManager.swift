import Foundation
import Observation
@preconcurrency import UserNotifications

/// Restrained, anti-spam proactive health notifications.
/// Piggybacks on PulseBar's existing telemetry ticks (zero extra timers, zero idle overhead).
@Observable
@MainActor
final class HealthAlertManager {
    // MARK: - Persisted Preferences

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Keys.isEnabled)
            if !isEnabled {
                highTempSince = nil
                highMemorySince = nil
            }
        }
    }

    var lowDiskAlertEnabled: Bool {
        didSet {
            UserDefaults.standard.set(lowDiskAlertEnabled, forKey: Keys.lowDisk)
        }
    }

    var highTempAlertEnabled: Bool {
        didSet {
            UserDefaults.standard.set(highTempAlertEnabled, forKey: Keys.highTemp)
            if !highTempAlertEnabled {
                highTempSince = nil
            }
        }
    }

    var highMemoryAlertEnabled: Bool {
        didSet {
            UserDefaults.standard.set(highMemoryAlertEnabled, forKey: Keys.highMemory)
            if !highMemoryAlertEnabled {
                highMemorySince = nil
            }
        }
    }

    private(set) var lastAlertAt: Date? = nil

    // MARK: - Thresholds & Cooldowns

    private static let lowDiskThresholdBytes: UInt64 = 15_000_000_000 // 15 GB (decimal, matches Finder)
    private static let lowDiskCooldown: TimeInterval = 24 * 3600      // 24 hours

    private static let highTempThresholdC: Double = 90.0              // >= 90°C
    private static let highTempSustainedSeconds: TimeInterval = 15.0  // >= 15s sustained
    private static let highTempCooldown: TimeInterval = 4 * 3600      // 4 hours

    private static let highMemoryThresholdPercent: Double = 88.0      // >= 88% pressure
    private static let highMemorySustainedSeconds: TimeInterval = 15.0 // >= 15s sustained
    private static let highMemoryCooldown: TimeInterval = 4 * 3600    // 4 hours

    private static let maxTickGapBeforeReset: TimeInterval = 30.0

    private enum Keys {
        static let isEnabled = "PulseBar.healthAlert.isEnabled"
        static let lowDisk = "PulseBar.healthAlert.lowDisk"
        static let highTemp = "PulseBar.healthAlert.highTemp"
        static let highMemory = "PulseBar.healthAlert.highMemory"
        static let lastDiskAlertAt = "PulseBar.healthAlert.lastDiskAlertAt"
        static let lastTempAlertAt = "PulseBar.healthAlert.lastTempAlertAt"
        static let lastMemoryAlertAt = "PulseBar.healthAlert.lastMemoryAlertAt"
    }

    // MARK: - Internal State

    @ObservationIgnored private var lastEvaluateAt: Date? = nil
    @ObservationIgnored private var highTempSince: Date? = nil
    @ObservationIgnored private var highMemorySince: Date? = nil

    @ObservationIgnored private var lastDiskAlertAt: Date? = nil
    @ObservationIgnored private var lastTempAlertAt: Date? = nil
    @ObservationIgnored private var lastMemoryAlertAt: Date? = nil
    @ObservationIgnored private var isRequestingAuth = false

    init() {
        let defaults = UserDefaults.standard
        self.isEnabled = defaults.object(forKey: Keys.isEnabled) != nil
            ? defaults.bool(forKey: Keys.isEnabled)
            : true
        self.lowDiskAlertEnabled = defaults.object(forKey: Keys.lowDisk) != nil
            ? defaults.bool(forKey: Keys.lowDisk)
            : true
        self.highTempAlertEnabled = defaults.object(forKey: Keys.highTemp) != nil
            ? defaults.bool(forKey: Keys.highTemp)
            : true
        self.highMemoryAlertEnabled = defaults.object(forKey: Keys.highMemory) != nil
            ? defaults.bool(forKey: Keys.highMemory)
            : true

        self.lastDiskAlertAt = Self.readDate(forKey: Keys.lastDiskAlertAt, from: defaults)
        self.lastTempAlertAt = Self.readDate(forKey: Keys.lastTempAlertAt, from: defaults)
        self.lastMemoryAlertAt = Self.readDate(forKey: Keys.lastMemoryAlertAt, from: defaults)
        self.lastAlertAt = [lastDiskAlertAt, lastTempAlertAt, lastMemoryAlertAt].compactMap { $0 }.max()
    }

    // MARK: - Public Evaluation Entry Point (Zero Extra Timers)

    func evaluate(memory: MemoryMetrics, thermal: ThermalAndPowerMetrics, disk: DiskMetrics) {
        guard isEnabled else { return }

        let now = Date()
        if let prev = lastEvaluateAt, now.timeIntervalSince(prev) > Self.maxTickGapBeforeReset {
            // Reset sustained windows across sleep / wake or long pauses
            highTempSince = nil
            highMemorySince = nil
        }
        lastEvaluateAt = now

        evaluateLowDisk(disk: disk, now: now)
        evaluateHighTemp(thermal: thermal, now: now)
        evaluateHighMemory(memory: memory, now: now)
    }

    // MARK: - Individual Health Rules

    private func evaluateLowDisk(disk: DiskMetrics, now: Date) {
        guard lowDiskAlertEnabled,
              disk.totalBytes > 0,
              disk.availableBytes < Self.lowDiskThresholdBytes else {
            return
        }
        guard hasCooldownElapsed(since: lastDiskAlertAt, cooldown: Self.lowDiskCooldown, now: now) else {
            return
        }

        lastDiskAlertAt = now
        lastAlertAt = now
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Keys.lastDiskAlertAt)

        sendNotification(
            identifier: "com.pulsebar.alert.lowDisk",
            title: "磁盘空间偏紧",
            body: "剩余空间不足 15 GB（当前仅剩 \(Formatters.diskBytes(disk.availableBytes))），点开 PulseBar 可一键安全清理缓存"
        )
    }

    private func evaluateHighTemp(thermal: ThermalAndPowerMetrics, now: Date) {
        guard highTempAlertEnabled else {
            highTempSince = nil
            return
        }
        guard thermal.socPeakTempC > 0 else { return }

        if thermal.socPeakTempC >= Self.highTempThresholdC {
            if let start = highTempSince {
                if now.timeIntervalSince(start) >= Self.highTempSustainedSeconds,
                   hasCooldownElapsed(since: lastTempAlertAt, cooldown: Self.highTempCooldown, now: now) {
                    lastTempAlertAt = now
                    lastAlertAt = now
                    highTempSince = nil
                    UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Keys.lastTempAlertAt)

                    let tempInt = Int(thermal.socPeakTempC.rounded())
                    sendNotification(
                        identifier: "com.pulsebar.alert.highTemp",
                        title: "芯片温度偏高",
                        body: "核心温度持续达到 \(tempInt)°C，建议留意高负载应用或稍作散热"
                    )
                }
            } else {
                highTempSince = now
            }
        } else {
            highTempSince = nil
        }
    }

    private func evaluateHighMemory(memory: MemoryMetrics, now: Date) {
        guard highMemoryAlertEnabled else {
            highMemorySince = nil
            return
        }
        guard memory.totalBytes > 0 else { return }

        if memory.pressurePercent >= Self.highMemoryThresholdPercent {
            if let start = highMemorySince {
                if now.timeIntervalSince(start) >= Self.highMemorySustainedSeconds,
                   hasCooldownElapsed(since: lastMemoryAlertAt, cooldown: Self.highMemoryCooldown, now: now) {
                    lastMemoryAlertAt = now
                    lastAlertAt = now
                    highMemorySince = nil
                    UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Keys.lastMemoryAlertAt)

                    let pct = Int(memory.pressurePercent.rounded())
                    sendNotification(
                        identifier: "com.pulsebar.alert.highMemory",
                        title: "内存压力偏高",
                        body: "内存压力持续达到 \(pct)%，点开 PulseBar 可一键释放闲置占用"
                    )
                }
            } else {
                highMemorySince = now
            }
        } else {
            highMemorySince = nil
        }
    }

    // MARK: - Safe UserNotifications Delivery

    private static var canUseUserNotifications: Bool {
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else {
            return false
        }
        return Bundle.main.bundleURL.pathExtension == "app"
    }

    private func sendNotification(identifier: String, title: String, body: String) {
        guard Self.canUseUserNotifications else { return }

        Task { @MainActor [weak self] in
            guard let self else { return }
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()

            switch settings.authorizationStatus {
            case .authorized, .provisional:
                await Self.deliver(center: center, identifier: identifier, title: title, body: body)

            case .notDetermined:
                guard !self.isRequestingAuth else { return }
                self.isRequestingAuth = true
                defer { self.isRequestingAuth = false }
                let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
                if granted {
                    await Self.deliver(center: center, identifier: identifier, title: title, body: body)
                }

            default:
                // User denied notifications — respect silently, never nag
                return
            }
        }
    }

    private static func deliver(
        center: UNUserNotificationCenter,
        identifier: String,
        title: String,
        body: String
    ) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        try? await center.add(request)
    }

    // MARK: - Helpers

    private func hasCooldownElapsed(since lastDate: Date?, cooldown: TimeInterval, now: Date) -> Bool {
        guard let lastDate else { return true }
        return now.timeIntervalSince(lastDate) >= cooldown
    }

    private static func readDate(forKey key: String, from defaults: UserDefaults) -> Date? {
        let ts = defaults.double(forKey: key)
        return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
    }
}
