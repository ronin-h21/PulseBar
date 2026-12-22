import Foundation
import SwiftUI

enum SwitchID: String, CaseIterable, Identifiable, Codable {
    case keepAwake = "keepAwake"
    case darkMode = "darkMode"
    case nightShift = "nightShift"
    case hideDesktop = "hideDesktop"
    case autoHideDock = "autoHideDock"
    case showHiddenFiles = "showHiddenFiles"
    case muteAudio = "muteAudio"
    case muteMic = "muteMic"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .keepAwake: return "防休眠"
        case .darkMode: return "深色模式"
        case .nightShift: return "夜览护眼"
        case .hideDesktop: return "隐藏桌面图标"
        case .autoHideDock: return "自动隐藏程序坞"
        case .showHiddenFiles: return "显示隐藏文件"
        case .muteAudio: return "系统静音"
        case .muteMic: return "麦克风静音"
        }
    }

    var subtitle: String {
        switch self {
        case .keepAwake: return "阻止屏幕与系统休眠（IOKit 原生）"
        case .darkMode: return "瞬切浅色 / 深色系统外观"
        case .nightShift: return "硬件级暖色温护眼调节"
        case .hideDesktop: return "一键清净桌面，投屏防尴尬"
        case .autoHideDock: return "无闪烁瞬切程序坞显隐"
        case .showHiddenFiles: return "访达显示以 . 开头的隐藏文件"
        case .muteAudio: return "静音当前默认音频输出"
        case .muteMic: return "开会防误开麦，一键静音输入"
        }
    }

    var icon: String {
        switch self {
        case .keepAwake: return "cup.and.saucer.fill"
        case .darkMode: return "moon.stars.fill"
        case .nightShift: return "sun.haze.fill"
        case .hideDesktop: return "macwindow"
        case .autoHideDock: return "dock.rectangle"
        case .showHiddenFiles: return "eye.fill"
        case .muteAudio: return "speaker.slash.fill"
        case .muteMic: return "mic.slash.fill"
        }
    }

    var accentColor: Color {
        switch self {
        case .keepAwake: return Color(red: 1.0, green: 0.62, blue: 0.04)
        case .darkMode: return Color(red: 0.37, green: 0.36, blue: 0.90)
        case .nightShift: return Color(red: 1.0, green: 0.45, blue: 0.18)
        case .hideDesktop: return Color(red: 0.20, green: 0.68, blue: 0.90)
        case .autoHideDock: return Color(red: 0.22, green: 0.52, blue: 0.96)
        case .showHiddenFiles: return Color(red: 0.68, green: 0.32, blue: 0.87)
        case .muteAudio: return Color(red: 0.96, green: 0.31, blue: 0.36)
        case .muteMic: return Color(red: 1.0, green: 0.27, blue: 0.23)
        }
    }
}

enum KeepAwakeDuration: Int, CaseIterable, Identifiable {
    case indefinite = 0
    case min30 = 1800
    case hour1 = 3600
    case hour2 = 7200
    case hour4 = 14400

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .indefinite: return "持续"
        case .min30: return "30分"
        case .hour1: return "1h"
        case .hour2: return "2h"
        case .hour4: return "4h"
        }
    }
}

enum ProSceneID: String, CaseIterable, Identifiable {
    case presentation = "演示投屏"
    case focus = "专注模式"
    case cleanScreen = "清洁锁屏"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .presentation: return "play.tv.fill"
        case .focus: return "sparkles"
        case .cleanScreen: return "hand.raised.fingers.spread.fill"
        }
    }

    var subtitle: String {
        switch self {
        case .presentation: return "隐桌面+防休眠+隐坞"
        case .focus: return "深色+隐桌面+静音"
        case .cleanScreen: return "防误触擦拭屏幕"
        }
    }

    var color: Color {
        switch self {
        case .presentation: return Color(red: 0.20, green: 0.56, blue: 0.98)
        case .focus: return Color(red: 0.56, green: 0.34, blue: 0.96)
        case .cleanScreen: return Color(red: 0.16, green: 0.78, blue: 0.62)
        }
    }
}

struct BluetoothAudioDevice: Identifiable, Sendable {
    let id: String // address string
    let name: String
    var isConnected: Bool
    var isAudio: Bool
}
