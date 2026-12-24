import Foundation
import Carbon.HIToolbox

enum GlobalHotkeyAction: UInt32, CaseIterable, Identifiable {
    case toggleMicMute = 1
    case toggleKeepAwake = 2
    case toggleHideDesktop = 3
    case cleanScreen = 4
    case clipboardGuard = 5

    var id: UInt32 { rawValue }

    var title: String {
        switch self {
        case .toggleMicMute: return "麦克风一键静音"
        case .toggleKeepAwake: return "切换防休眠"
        case .toggleHideDesktop: return "隐藏/显示桌面图标"
        case .cleanScreen: return "进入清洁锁屏"
        case .clipboardGuard: return "剪贴板保护"
        }
    }

    var shortcutBadge: String {
        switch self {
        case .toggleMicMute: return "⌃⌥M"
        case .toggleKeepAwake: return "⌃⌥K"
        case .toggleHideDesktop: return "⌃⌥D"
        case .cleanScreen: return "⌃⌥C"
        case .clipboardGuard: return "⌃⌥V"
        }
    }

    var icon: String {
        switch self {
        case .toggleMicMute: return "mic.slash.fill"
        case .toggleKeepAwake: return "cup.and.saucer.fill"
        case .toggleHideDesktop: return "macwindow"
        case .cleanScreen: return "hand.raised.fingers.spread.fill"
        case .clipboardGuard: return "shield.lefthalf.filled"
        }
    }

    fileprivate var keyCode: UInt32 {
        switch self {
        case .toggleMicMute: return UInt32(kVK_ANSI_M)
        case .toggleKeepAwake: return UInt32(kVK_ANSI_K)
        case .toggleHideDesktop: return UInt32(kVK_ANSI_D)
        case .cleanScreen: return UInt32(kVK_ANSI_C)
        case .clipboardGuard: return UInt32(kVK_ANSI_V)
        }
    }
}

/// Zero-TCC, zero-CPU native Carbon global hotkey manager (`RegisterEventHotKey`).
/// Requires NO Accessibility permission and zero polling.
@MainActor
final class GlobalHotkeyManager {
    private static let signature: OSType = 0x5042484B // "PBHK"
    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [GlobalHotkeyAction: EventHotKeyRef] = [:]
    private(set) var isEnabled: Bool = false

    var onTrigger: ((GlobalHotkeyAction) -> Void)?

    deinit {
        // Cleanup is handled explicitly on disable/terminate
    }

    func setEnabled(_ enabled: Bool) {
        if enabled {
            registerAll()
        } else {
            unregisterAll()
        }
    }

    private func registerAll() {
        guard !isEnabled else { return }
        installHandlerIfNeeded()

        let modifiers = UInt32(controlKey | optionKey)
        for action in GlobalHotkeyAction.allCases {
            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: Self.signature, id: action.rawValue)
            let status = RegisterEventHotKey(
                action.keyCode,
                modifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                hotKeyRefs[action] = ref
            }
        }
        isEnabled = true
    }

    func unregisterAll() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
        isEnabled = false
    }

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData -> OSStatus in
                guard let eventRef, let userData else { return noErr }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr,
                      hotKeyID.signature == GlobalHotkeyManager.signature,
                      let action = GlobalHotkeyAction(rawValue: hotKeyID.id) else {
                    return noErr
                }
                let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    manager.onTrigger?(action)
                }
                return noErr
            },
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
    }
}
