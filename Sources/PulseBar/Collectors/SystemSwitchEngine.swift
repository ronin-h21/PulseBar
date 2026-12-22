import Foundation
import AppKit
import CoreAudio
import IOKit.pwr_mgt
import IOBluetooth
import Darwin

/// 100% Native Zero-Sudo System Control Engine (SkyLight, CoreBrightness, CoreDock, CoreAudio, IOKit, IOBluetooth)
final class SystemSwitchEngine {
    // Dynamic Framework Handles
    private var skyLightHandle: UnsafeMutableRawPointer?
    private var coreBrightnessHandle: UnsafeMutableRawPointer?
    private var appServicesHandle: UnsafeMutableRawPointer?
    private var loginHandle: UnsafeMutableRawPointer?

    // Function Pointers
    private typealias GetBoolFn = @convention(c) () -> Bool
    private typealias SetBoolFn = @convention(c) (Bool) -> Void
    private typealias LockScreenFn = @convention(c) () -> Void

    private var slsGetDarkMode: GetBoolFn?
    private var slsSetDarkMode: SetBoolFn?
    private var dockGetAutoHide: GetBoolFn?
    private var dockSetAutoHide: SetBoolFn?
    private var lockScreenImmediate: LockScreenFn?

    // CoreBrightness CBBlueLightClient instance
    private var blueLightClient: NSObject?

    // IOKit Keep-Awake Power Assertion
    private var displayAssertionID: IOPMAssertionID = 0
    private var systemAssertionID: IOPMAssertionID = 0
    private(set) var isKeepAwakeActive: Bool = false

    // Clean Screen Overlay Windows (one per display)
    private var cleanWindows: [NSWindow] = []
    private var cleanKeyMonitor: Any?

    init() {
        loadNativeFrameworks()
    }

    deinit {
        setKeepAwake(false)
        if let h = skyLightHandle { dlclose(h) }
        if let h = coreBrightnessHandle { dlclose(h) }
        if let h = appServicesHandle { dlclose(h) }
        if let h = loginHandle { dlclose(h) }
    }

    private func loadNativeFrameworks() {
        if let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) {
            skyLightHandle = h
            if let s = dlsym(h, "SLSGetAppearanceThemeLegacy") {
                slsGetDarkMode = unsafeBitCast(s, to: GetBoolFn.self)
            }
            if let s = dlsym(h, "SLSSetAppearanceThemeLegacy") {
                slsSetDarkMode = unsafeBitCast(s, to: SetBoolFn.self)
            }
        }

        if let h = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY) {
            coreBrightnessHandle = h
            if let cls = NSClassFromString("CBBlueLightClient") as? NSObject.Type {
                blueLightClient = cls.init()
            }
        }

        if let h = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY) {
            appServicesHandle = h
            if let s = dlsym(h, "CoreDockGetAutoHideEnabled") {
                dockGetAutoHide = unsafeBitCast(s, to: GetBoolFn.self)
            }
            if let s = dlsym(h, "CoreDockSetAutoHideEnabled") {
                dockSetAutoHide = unsafeBitCast(s, to: SetBoolFn.self)
            }
        }

        if let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY) {
            loginHandle = h
            if let s = dlsym(h, "SACLockScreenImmediate") {
                lockScreenImmediate = unsafeBitCast(s, to: LockScreenFn.self)
            }
        }
    }

    // MARK: - 1. Keep Awake (Native IOKit IOPMAssertion, Zero Subprocess)

    @discardableResult
    func setKeepAwake(_ enabled: Bool) -> Bool {
        if enabled {
            guard !isKeepAwakeActive else { return true }
            let reason = "PulseBar Keep Awake" as CFString
            let r1 = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason,
                &displayAssertionID
            )
            let r2 = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason,
                &systemAssertionID
            )
            isKeepAwakeActive = (r1 == kIOReturnSuccess || r2 == kIOReturnSuccess)
            return isKeepAwakeActive
        } else {
            if displayAssertionID != 0 {
                IOPMAssertionRelease(displayAssertionID)
                displayAssertionID = 0
            }
            if systemAssertionID != 0 {
                IOPMAssertionRelease(systemAssertionID)
                systemAssertionID = 0
            }
            isKeepAwakeActive = false
            return true
        }
    }

    // MARK: - 2. Dark Mode (Instant Zero-TCC SkyLight)

    func isDarkModeEnabled() -> Bool {
        if let get = slsGetDarkMode {
            return get()
        }
        return UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }

    func setDarkMode(_ enabled: Bool) {
        if let set = slsSetDarkMode {
            set(enabled)
        }
    }

    // MARK: - 3. Night Shift (Hardware Native CoreBrightness CBBlueLightClient)

    private struct BlueLightStatusData {
        var active: Int32 = 0
        var enabled: Int32 = 0
        var sunSchedulePermitted: Int32 = 0
        var mode: Int32 = 0
        var schedule: (Int32, Int32, Int32, Int32) = (0, 0, 0, 0)
        var disableFlags: UInt64 = 0
        var available: Int32 = 0
    }

    func isNightShiftEnabled() -> Bool {
        guard let client = blueLightClient else { return false }
        let sel = NSSelectorFromString("getBlueLightStatus:")
        guard client.responds(to: sel) else { return false }
        typealias StatusFn = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool
        guard let imp = client.method(for: sel) else { return false }
        let fn = unsafeBitCast(imp, to: StatusFn.self)
        var data = BlueLightStatusData()
        let ok = withUnsafeMutablePointer(to: &data) { ptr in
            fn(client, sel, UnsafeMutableRawPointer(ptr))
        }
        return ok && (data.enabled != 0)
    }

    func getNightShiftStrength() -> Float {
        guard let client = blueLightClient else { return 0.5 }
        let sel = NSSelectorFromString("getStrength:")
        guard client.responds(to: sel), let imp = client.method(for: sel) else { return 0.5 }
        typealias GetStrFn = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<Float>) -> Bool
        let fn = unsafeBitCast(imp, to: GetStrFn.self)
        var val: Float = 0.5
        _ = fn(client, sel, &val)
        return max(0, min(1, val))
    }

    func setNightShift(_ enabled: Bool) {
        guard let client = blueLightClient else { return }
        let sel = NSSelectorFromString("setEnabled:")
        guard client.responds(to: sel), let imp = client.method(for: sel) else { return }
        typealias SetEnFn = @convention(c) (AnyObject, Selector, Bool) -> Bool
        let fn = unsafeBitCast(imp, to: SetEnFn.self)
        _ = fn(client, sel, enabled)
    }

    func setNightShiftStrength(_ strength: Float) {
        guard let client = blueLightClient else { return }
        let sel = NSSelectorFromString("setStrength:commit:")
        guard client.responds(to: sel), let imp = client.method(for: sel) else { return }
        typealias SetStrFn = @convention(c) (AnyObject, Selector, Float, Bool) -> Bool
        let fn = unsafeBitCast(imp, to: SetStrFn.self)
        _ = fn(client, sel, max(0, min(1, strength)), true)
    }

    // MARK: - 4. Auto-Hide Dock (Zero-Blink Native CoreDock)

    func isDockAutoHideEnabled() -> Bool {
        if let get = dockGetAutoHide {
            return get()
        }
        return CFPreferencesGetAppBooleanValue("autohide" as CFString, "com.apple.dock" as CFString, nil)
    }

    func setDockAutoHide(_ enabled: Bool) {
        if let set = dockSetAutoHide {
            set(enabled)
        }
    }

    // MARK: - 5. Hide Desktop Icons & Show Hidden Files (Finder)

    func isDesktopHidden() -> Bool {
        var exists: DarwinBoolean = false
        let val = CFPreferencesGetAppBooleanValue("CreateDesktop" as CFString, "com.apple.finder" as CFString, &exists)
        if !exists.boolValue { return false }
        return !val
    }

    func setDesktopHidden(_ hidden: Bool) {
        CFPreferencesSetAppValue("CreateDesktop" as CFString, (!hidden) as CFBoolean, "com.apple.finder" as CFString)
        CFPreferencesAppSynchronize("com.apple.finder" as CFString)
        restartFinderQuietly()
    }

    func isShowHiddenFilesEnabled() -> Bool {
        CFPreferencesGetAppBooleanValue("AppleShowAllFiles" as CFString, "com.apple.finder" as CFString, nil)
    }

    func setShowHiddenFiles(_ show: Bool) {
        CFPreferencesSetAppValue("AppleShowAllFiles" as CFString, show as CFBoolean, "com.apple.finder" as CFString)
        CFPreferencesAppSynchronize("com.apple.finder" as CFString)
        restartFinderQuietly()
    }

    private func restartFinderQuietly() {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        proc.arguments = ["Finder"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
    }

    // MARK: - 6. CoreAudio Native System Mute & Mic Mute (<0.1ms)

    func isAudioMuted() -> Bool {
        guard let devID = defaultAudioDevice(isInput: false) else { return false }
        return getMuteState(deviceID: devID, isInput: false)
    }

    func setAudioMuted(_ muted: Bool) {
        guard let devID = defaultAudioDevice(isInput: false) else { return }
        setMuteState(deviceID: devID, isInput: false, muted: muted)
    }

    func isMicMuted() -> Bool {
        guard let devID = defaultAudioDevice(isInput: true) else { return false }
        return getMuteState(deviceID: devID, isInput: true)
    }

    func setMicMuted(_ muted: Bool) {
        guard let devID = defaultAudioDevice(isInput: true) else { return }
        setMuteState(deviceID: devID, isInput: true, muted: muted)
    }

    private func defaultAudioDevice(isInput: Bool) -> AudioObjectID? {
        var devID = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devID)
        return (status == noErr && devID != 0) ? devID : nil
    }

    private func getMuteState(deviceID: AudioObjectID, isInput: Bool) -> Bool {
        let scope = isInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &addr) {
            var muted: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &muted) == noErr {
                return muted != 0
            }
        }
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &volAddr) {
            var vol: Float32 = 1.0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &volAddr, 0, nil, &size, &vol) == noErr {
                return vol <= 0.001
            }
        }
        return false
    }

    private func setMuteState(deviceID: AudioObjectID, isInput: Bool, muted: Bool) {
        let scope = isInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var settable: DarwinBoolean = false
        if AudioObjectHasProperty(deviceID, &addr),
           AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr,
           settable.boolValue {
            var val: UInt32 = muted ? 1 : 0
            AudioObjectSetPropertyData(deviceID, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &val)
            return
        }
        for ch: UInt32 in [0, 1, 2] {
            var chAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: scope,
                mElement: ch
            )
            var canSet: DarwinBoolean = false
            if AudioObjectHasProperty(deviceID, &chAddr),
               AudioObjectIsPropertySettable(deviceID, &chAddr, &canSet) == noErr,
               canSet.boolValue {
                var vol: Float32 = muted ? 0.0 : 0.75
                AudioObjectSetPropertyData(deviceID, &chAddr, 0, nil, UInt32(MemoryLayout<Float32>.size), &vol)
            }
        }
    }

    // MARK: - 7. Bluetooth Audio Quick Connect (Native IOBluetooth)

    func fetchPairedAudioDevices() -> [BluetoothAudioDevice] {
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return [] }
        var list: [BluetoothAudioDevice] = []
        for dev in paired {
            let name = dev.name ?? ""
            guard !name.isEmpty else { continue }
            let majorClass = (dev.classOfDevice & 0x1F00)
            let isAudio = (majorClass == 0x0400)
            guard isAudio else { continue }
            let addr = dev.addressString ?? name
            list.append(BluetoothAudioDevice(
                id: addr,
                name: name,
                isConnected: dev.isConnected(),
                isAudio: true
            ))
        }
        return list.sorted { lhs, rhs in
            if lhs.isConnected != rhs.isConnected { return lhs.isConnected }
            return lhs.name < rhs.name
        }
    }

    func toggleBluetoothDevice(address: String, connect: Bool) -> Bool {
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice],
              let dev = paired.first(where: { ($0.addressString ?? $0.name) == address }) else {
            return false
        }
        if connect {
            return dev.openConnection() == kIOReturnSuccess
        } else {
            return dev.closeConnection() == kIOReturnSuccess
        }
    }

    // MARK: - 8. Quick Actions (Lock Screen, Screen Saver, Clear Clipboard, Clean Screen Overlay)

    func lockScreen() {
        if let lock = lockScreenImmediate {
            lock()
        }
    }

    func startScreenSaver() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app"))
    }

    func clearClipboard() {
        NSPasteboard.general.clearContents()
    }

    @MainActor
    func startCleanScreenMode(onDismiss: @escaping () -> Void) {
        stopCleanScreenMode()
        NSApp.activate(ignoringOtherApps: true)

        for (index, screen) in NSScreen.screens.enumerated() {
            let win = NSWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false,
                screen: screen
            )
            win.isReleasedWhenClosed = false
            win.level = .screenSaver
            win.backgroundColor = NSColor.black.withAlphaComponent(0.92)
            win.isOpaque = false
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

            if index == 0 {
                let container = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
                let title = NSTextField(labelWithString: "清洁模式已开启 · 可放心擦拭屏幕与键盘")
                title.font = NSFont.systemFont(ofSize: 22, weight: .semibold)
                title.textColor = NSColor.white.withAlphaComponent(0.88)
                title.alignment = .center
                title.sizeToFit()

                let sub = NSTextField(labelWithString: "双击屏幕任意位置 或 按 ESC 退出")
                sub.font = NSFont.systemFont(ofSize: 13, weight: .medium)
                sub.textColor = NSColor.white.withAlphaComponent(0.45)
                sub.alignment = .center
                sub.sizeToFit()

                let cx = screen.frame.width / 2
                let cy = screen.frame.height / 2
                title.frame.origin = NSPoint(x: cx - title.frame.width / 2, y: cy + 8)
                sub.frame.origin = NSPoint(x: cx - sub.frame.width / 2, y: cy - 22)

                let clickView = CleanOverlayClickView(frame: container.bounds) { [weak self] in
                    self?.stopCleanScreenMode()
                    onDismiss()
                }
                clickView.addSubview(title)
                clickView.addSubview(sub)
                win.contentView = clickView
            }

            win.makeKeyAndOrderFront(nil)
            cleanWindows.append(win)
        }

        cleanKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // ESC
                self?.stopCleanScreenMode()
                onDismiss()
                return nil
            }
            return nil
        }
    }

    @MainActor
    func stopCleanScreenMode() {
        if let m = cleanKeyMonitor {
            NSEvent.removeMonitor(m)
            cleanKeyMonitor = nil
        }
        for w in cleanWindows {
            w.contentView = nil
            w.orderOut(nil)
            w.close()
        }
        cleanWindows.removeAll()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            CATransaction.flush()
            malloc_zone_pressure_relief(nil, 0)
        }
    }
}

private final class CleanOverlayClickView: NSView {
    private let onDoubleClick: () -> Void
    init(frame: NSRect, onDoubleClick: @escaping () -> Void) {
        self.onDoubleClick = onDoubleClick
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 {
            onDoubleClick()
        }
    }
}
