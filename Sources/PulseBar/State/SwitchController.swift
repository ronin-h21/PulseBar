import Foundation
import SwiftUI
import AppKit
import Observation

@Observable
@MainActor
final class SwitchController {
    // Live Switch States (event-driven, zero idle polling)
    var states: [SwitchID: Bool] = [:]
    var nightShiftStrength: Double = 0.55

    // Keep Awake Countdown (zero timer when idle or indefinite)
    var keepAwakeDuration: KeepAwakeDuration = .indefinite
    var keepAwakeEndsAt: Date? = nil
    var keepAwakeRemainingSeconds: Int = 0

    // Smart Keep Awake (Auto-Caffeine when meeting/heavy-download/Ollama active; never overrides manual)
    var smartKeepAwakeEnabled: Bool {
        didSet {
            UserDefaults.standard.set(smartKeepAwakeEnabled, forKey: "PulseBar.smartKeepAwakeEnabled")
            if !smartKeepAwakeEnabled && smartKeepAwakeReason != nil {
                smartKeepAwakeReason = nil
                if !isManualKeepAwake {
                    _ = engine.setKeepAwake(false)
                    states[.keepAwake] = false
                }
            }
        }
    }
    private(set) var smartKeepAwakeReason: String? = nil
    private var isManualKeepAwake: Bool = false

    // Reversible Pro Scenes
    var activeScene: ProSceneID? = nil
    private var sceneSnapshot: [SwitchID: Bool] = [:]

    // Bluetooth Audio Devices
    var bluetoothDevices: [BluetoothAudioDevice] = []
    var busyBluetoothID: String? = nil

    // Visible Switches Customization
    var hiddenSwitches: Set<SwitchID> {
        didSet {
            UserDefaults.standard.set(hiddenSwitches.map(\.rawValue), forKey: "PulseBar.hiddenSwitches")
        }
    }

    // Bridge Callbacks to PulseViewModel / StatusBarController
    var onToast: ((_ message: String, _ icon: String, _ isError: Bool) -> Void)? = nil
    var onClosePopover: (() -> Void)? = nil

    private let engine = SystemSwitchEngine()
    private var countdownTimer: DispatchSourceTimer?

    init() {
        if let savedHidden = UserDefaults.standard.stringArray(forKey: "PulseBar.hiddenSwitches") {
            self.hiddenSwitches = Set(savedHidden.compactMap(SwitchID.init(rawValue:)))
        } else {
            self.hiddenSwitches = []
        }
        self.smartKeepAwakeEnabled = UserDefaults.standard.bool(forKey: "PulseBar.smartKeepAwakeEnabled")
        // Lightweight initial read (zero timers, zero subprocesses)
        syncAllStates(includeBluetooth: false)
    }

    var visibleSwitches: [SwitchID] {
        SwitchID.allCases.filter { !hiddenSwitches.contains($0) }
    }

    var activeSwitchCount: Int {
        SwitchID.allCases.filter { states[$0] == true }.count
    }

    var isKeepAwakeOn: Bool { states[.keepAwake] == true }

    func isOn(_ id: SwitchID) -> Bool {
        states[id] ?? false
    }

    func onPopoverClosed() {
        bluetoothDevices.removeAll(keepingCapacity: false)
    }

    func syncAllStates(includeBluetooth: Bool) {
        states[.keepAwake] = engine.isKeepAwakeActive
        states[.darkMode] = engine.isDarkModeEnabled()
        states[.nightShift] = engine.isNightShiftEnabled()
        states[.hideDesktop] = engine.isDesktopHidden()
        states[.autoHideDock] = engine.isDockAutoHideEnabled()
        states[.showHiddenFiles] = engine.isShowHiddenFilesEnabled()
        states[.muteAudio] = engine.isAudioMuted()
        states[.muteMic] = engine.isMicMuted()
        nightShiftStrength = Double(engine.getNightShiftStrength())

        if includeBluetooth {
            let eng = engine
            Task.detached(priority: .userInitiated) {
                let devs = eng.fetchPairedAudioDevices()
                await MainActor.run {
                    self.bluetoothDevices = devs
                }
            }
        }
    }

    // MARK: - Switch Toggling

    func setSwitch(_ id: SwitchID, to newValue: Bool, silent: Bool = false) {
        switch id {
        case .keepAwake:
            isManualKeepAwake = newValue
            if !newValue { smartKeepAwakeReason = nil }
            _ = engine.setKeepAwake(newValue)
            states[.keepAwake] = engine.isKeepAwakeActive
            if newValue {
                applyKeepAwakeDuration(keepAwakeDuration)
            } else {
                stopCountdownTimer()
                keepAwakeEndsAt = nil
                keepAwakeRemainingSeconds = 0
            }

        case .darkMode:
            engine.setDarkMode(newValue)
            states[.darkMode] = newValue

        case .nightShift:
            engine.setNightShift(newValue)
            states[.nightShift] = newValue

        case .hideDesktop:
            engine.setDesktopHidden(newValue)
            states[.hideDesktop] = newValue

        case .autoHideDock:
            engine.setDockAutoHide(newValue)
            states[.autoHideDock] = newValue

        case .showHiddenFiles:
            engine.setShowHiddenFiles(newValue)
            states[.showHiddenFiles] = newValue

        case .muteAudio:
            engine.setAudioMuted(newValue)
            states[.muteAudio] = newValue

        case .muteMic:
            engine.setMicMuted(newValue)
            states[.muteMic] = newValue
        }

        if !silent {
            onToast?("\(id.title)已\(newValue ? "开启" : "关闭")", id.icon, false)
        }
    }

    func toggle(_ id: SwitchID) {
        setSwitch(id, to: !isOn(id))
    }

    func updateNightShiftStrength(_ val: Double) {
        nightShiftStrength = val
        engine.setNightShiftStrength(Float(val))
    }

    // MARK: - Keep Awake Timer (Runs ONLY when timed Keep Awake is active)

    func selectKeepAwakeDuration(_ duration: KeepAwakeDuration) {
        keepAwakeDuration = duration
        if !isKeepAwakeOn {
            _ = engine.setKeepAwake(true)
            states[.keepAwake] = engine.isKeepAwakeActive
        }
        applyKeepAwakeDuration(duration)
    }

    private func applyKeepAwakeDuration(_ duration: KeepAwakeDuration) {
        stopCountdownTimer()
        if duration == .indefinite {
            keepAwakeEndsAt = nil
            keepAwakeRemainingSeconds = 0
            return
        }
        let end = Date().addingTimeInterval(TimeInterval(duration.rawValue))
        keepAwakeEndsAt = end
        keepAwakeRemainingSeconds = duration.rawValue

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0, leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, let endsAt = self.keepAwakeEndsAt else { return }
                let rem = Int(endsAt.timeIntervalSinceNow.rounded(.up))
                if rem <= 0 {
                    self.setSwitch(.keepAwake, to: false, silent: true)
                    self.onToast?("防休眠定时结束，已恢复自动休眠", "moon.zzz.fill", false)
                } else {
                    self.keepAwakeRemainingSeconds = rem
                }
            }
        }
        timer.resume()
        countdownTimer = timer
    }

    private func stopCountdownTimer() {
        countdownTimer?.cancel()
        countdownTimer = nil
    }

    func formattedCountdown() -> String {
        let s = max(0, keepAwakeRemainingSeconds)
        let h = s / 3600
        let m = (s % 3600) / 60
        let sec = s % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, sec)
        }
        return String(format: "%02d:%02d", m, sec)
    }

    /// Evaluates automatic Keep Awake triggers (piggybacks on telemetry poll — zero extra timers).
    func evaluateSmartKeepAwake(downloadBytesPerSec: Double, hasActiveOllama: Bool) {
        guard smartKeepAwakeEnabled, !isManualKeepAwake else { return }

        let detectedReason: String? = {
            if let meeting = detectRunningMeetingApp() {
                return "\(meeting) 运行中"
            }
            if hasActiveOllama {
                return "Ollama 模型加载中"
            }
            if downloadBytesPerSec >= 5 * 1024 * 1024 {
                return "高速下载中"
            }
            return nil
        }()

        if let reason = detectedReason {
            if smartKeepAwakeReason == nil {
                _ = engine.setKeepAwake(true)
                states[.keepAwake] = engine.isKeepAwakeActive
            }
            smartKeepAwakeReason = reason
        } else if smartKeepAwakeReason != nil {
            smartKeepAwakeReason = nil
            _ = engine.setKeepAwake(false)
            states[.keepAwake] = false
        }
    }

    private func detectRunningMeetingApp() -> String? {
        let known: [(match: String, label: String)] = [
            ("tencentmeeting", "腾讯会议"),
            ("wemeet", "腾讯会议"),
            ("zoom.us", "Zoom"),
            ("microsoft teams", "Teams"),
            ("webex", "Webex")
        ]
        for app in NSWorkspace.shared.runningApplications {
            let name = (app.localizedName ?? "").lowercased()
            let bid = (app.bundleIdentifier ?? "").lowercased()
            for item in known {
                if name.contains(item.match) || bid.contains(item.match) {
                    return item.label
                }
            }
        }
        return nil
    }

    // MARK: - Reversible Pro Scenes

    func triggerScene(_ scene: ProSceneID) {
        if scene == .cleanScreen {
            onClosePopover?()
            engine.startCleanScreenMode { [weak self] in
                Task { @MainActor in
                    self?.activeScene = nil
                }
            }
            return
        }

        if activeScene == scene {
            for (switchID, oldVal) in sceneSnapshot {
                setSwitch(switchID, to: oldVal, silent: true)
            }
            sceneSnapshot.removeAll()
            activeScene = nil
            onToast?("已退出「\(scene.rawValue)」并还原原状态", "arrow.uturn.backward.circle.fill", false)
            return
        }

        if activeScene != nil {
            for (switchID, oldVal) in sceneSnapshot {
                setSwitch(switchID, to: oldVal, silent: true)
            }
            sceneSnapshot.removeAll()
        }

        switch scene {
        case .presentation:
            let targets: [SwitchID] = [.hideDesktop, .keepAwake, .autoHideDock]
            for id in targets { sceneSnapshot[id] = isOn(id) }
            setSwitch(.hideDesktop, to: true, silent: true)
            setSwitch(.keepAwake, to: true, silent: true)
            setSwitch(.autoHideDock, to: true, silent: true)
            activeScene = .presentation
            onToast?("演示投屏模式已开启（再点还原）", "play.tv.fill", false)

        case .focus:
            let targets: [SwitchID] = [.darkMode, .hideDesktop, .muteAudio]
            for id in targets { sceneSnapshot[id] = isOn(id) }
            setSwitch(.darkMode, to: true, silent: true)
            setSwitch(.hideDesktop, to: true, silent: true)
            setSwitch(.muteAudio, to: true, silent: true)
            activeScene = .focus
            onToast?("专注模式已开启（再点还原）", "sparkles", false)

        case .cleanScreen:
            break
        }
    }

    // MARK: - Bluetooth Audio Quick Connect

    func toggleBluetooth(_ device: BluetoothAudioDevice) {
        guard busyBluetoothID == nil else { return }
        busyBluetoothID = device.id
        let connect = !device.isConnected
        let eng = engine
        Task.detached(priority: .userInitiated) {
            let ok = eng.toggleBluetoothDevice(address: device.id, connect: connect)
            let updated = eng.fetchPairedAudioDevices()
            await MainActor.run {
                self.busyBluetoothID = nil
                self.bluetoothDevices = updated
                if ok {
                    self.onToast?(connect ? "已连接 \(device.name)" : "已断开 \(device.name)", "headphones", false)
                } else {
                    self.onToast?(connect ? "连接 \(device.name) 失败，请确认设备已开机" : "断开失败", "exclamationmark.triangle.fill", true)
                }
            }
        }
    }

    // MARK: - Quick Actions & Customization

    func lockScreen() {
        onClosePopover?()
        engine.lockScreen()
    }

    func startScreenSaver() {
        onClosePopover?()
        engine.startScreenSaver()
    }

    func clearClipboard() {
        engine.clearClipboard()
        onToast?("已清空系统剪贴板", "doc.on.clipboard", false)
    }

    func toggleSwitchVisibility(_ id: SwitchID) {
        if hiddenSwitches.contains(id) {
            hiddenSwitches.remove(id)
        } else if visibleSwitches.count > 1 {
            hiddenSwitches.insert(id)
        }
    }
}
