import Foundation
import AppKit
import Observation

// MARK: - Retention Policy

enum ClipboardRetention: Int, CaseIterable, Identifiable, Sendable {
    case min5 = 5
    case min15 = 15
    case hour1 = 60
    case lockOnly = 0

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .min5: return "5 分钟"
        case .min15: return "15 分钟"
        case .hour1: return "1 小时"
        case .lockOnly: return "仅锁屏清理"
        }
    }

    var badgeLabel: String {
        switch self {
        case .min5: return "5 分钟即焚"
        case .min15: return "15 分钟即焚"
        case .hour1: return "1 小时即焚"
        case .lockOnly: return "仅锁屏清理"
        }
    }
}

// MARK: - Silent Clipboard Auto-Clear Guard (Zero Content Reading, Zero Disk, Zero Extra Timers)

@Observable
@MainActor
final class ClipboardPrivacyGuard {
    private enum Keys {
        static let isEnabled = "PulseBar.clipboardGuard.isEnabled"
        static let retention = "PulseBar.clipboardGuard.retention"
    }

    // MARK: - Persisted Settings

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Keys.isEnabled)
            if isEnabled {
                lastObservedChangeCount = NSPasteboard.general.changeCount
                lastPasteboardChangedAt = Date()
            } else {
                lastPasteboardChangedAt = nil
            }
        }
    }

    var retention: ClipboardRetention {
        didSet {
            UserDefaults.standard.set(retention.rawValue, forKey: Keys.retention)
            if isEnabled {
                scrubIfExpired(now: Date())
            }
        }
    }

    // MARK: - Observable State

    private(set) var lastScrubbedAt: Date? = nil
    var onToast: ((_ message: String, _ icon: String, _ isError: Bool) -> Void)? = nil

    // MARK: - Internal Tracking (Never reads clipboard contents; only tracks changeCount timestamp)

    @ObservationIgnored private var lastObservedChangeCount: Int
    @ObservationIgnored private var lastPasteboardChangedAt: Date? = nil
    @ObservationIgnored private let observerBag = ClipboardObserverBag()

    init() {
        let defaults = UserDefaults.standard
        self.isEnabled = defaults.object(forKey: Keys.isEnabled) != nil
            ? defaults.bool(forKey: Keys.isEnabled)
            : false

        if defaults.object(forKey: Keys.retention) != nil,
           let savedRetention = ClipboardRetention(rawValue: defaults.integer(forKey: Keys.retention)) {
            self.retention = savedRetention
        } else {
            self.retention = .min15
        }

        self.lastObservedChangeCount = NSPasteboard.general.changeCount

        observeLockAndSleep()
    }

    // MARK: - Polling Entry Point (Piggybacks on Existing PulseViewModel Telemetry Tick)

    func pollIfNeeded() {
        guard isEnabled else { return }

        let now = Date()
        let currentCount = NSPasteboard.general.changeCount
        if currentCount != lastObservedChangeCount {
            lastObservedChangeCount = currentCount
            lastPasteboardChangedAt = now
        }

        scrubIfExpired(now: now)
    }

    // MARK: - Manual & Automatic Silent Scrub

    func clearNow(silent: Bool = false) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        lastObservedChangeCount = pasteboard.changeCount
        lastPasteboardChangedAt = nil
        lastScrubbedAt = Date()

        if !silent {
            onToast?("已清空系统剪贴板", "shield.checkered", false)
        }
    }

    private func scrubIfExpired(now: Date) {
        guard retention.rawValue > 0, let changedAt = lastPasteboardChangedAt else { return }
        let ttl = TimeInterval(retention.rawValue * 60)
        if now.timeIntervalSince(changedAt) >= ttl {
            clearNow(silent: true)
        }
    }

    // MARK: - Screen Lock & Sleep Auto-Scrub

    private func observeLockAndSleep() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter

        let willSleepToken = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isEnabled else { return }
                self.clearNow(silent: true)
            }
        }
        observerBag.add(willSleepToken, center: workspaceCenter)

        let screensSleepToken = workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isEnabled else { return }
                self.clearNow(silent: true)
            }
        }
        observerBag.add(screensSleepToken, center: workspaceCenter)

        let distributedCenter = DistributedNotificationCenter.default()
        let lockToken = distributedCenter.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isEnabled else { return }
                self.clearNow(silent: true)
            }
        }
        observerBag.add(lockToken, center: distributedCenter)
    }
}

private final class ClipboardObserverBag: @unchecked Sendable {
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
