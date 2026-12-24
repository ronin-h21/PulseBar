import Foundation
import SwiftUI
import AppKit

// MARK: - Formatting Helpers

enum Formatters {
    static func bytes(_ bytes: UInt64, decimals: Int = 1) -> String {
        let kb = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0
        let tb = gb * 1024.0
        let value = Double(bytes)
        if value >= tb {
            return String(format: "%.\(decimals)f TB", value / tb)
        } else if value >= gb {
            return String(format: "%.\(decimals)f GB", value / gb)
        } else if value >= mb {
            return String(format: "%.\(decimals)f MB", value / mb)
        } else if value >= kb {
            return String(format: "%.0f KB", value / kb)
        } else {
            return "\(bytes) B"
        }
    }

    /// Decimal (base-1000) formatting matching macOS Finder for disks and storage caches
    static func diskBytes(_ bytes: UInt64, decimals: Int = 1) -> String {
        let kb = 1000.0
        let mb = kb * 1000.0
        let gb = mb * 1000.0
        let tb = gb * 1000.0
        let value = Double(bytes)
        if value >= tb {
            return String(format: "%.\(decimals)f TB", value / tb)
        } else if value >= gb {
            return String(format: "%.\(decimals)f GB", value / gb)
        } else if value >= mb {
            return String(format: "%.0f MB", value / mb)
        } else if value >= kb {
            return String(format: "%.0f KB", value / kb)
        } else {
            return "\(bytes) B"
        }
    }

    static func speed(_ bytesPerSec: Double) -> String {
        let kb = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0
        if bytesPerSec >= gb {
            return String(format: "%.1f GB/s", bytesPerSec / gb)
        } else if bytesPerSec >= mb {
            return String(format: "%.1f MB/s", bytesPerSec / mb)
        } else if bytesPerSec >= kb {
            return String(format: "%.0f KB/s", bytesPerSec / kb)
        } else {
            return "0 KB/s"
        }
    }

    static func compactSpeed(_ bytesPerSec: Double) -> String {
        let kb = 1024.0
        let mb = kb * 1024.0
        if bytesPerSec >= mb {
            return String(format: "%.1fM", bytesPerSec / mb)
        } else if bytesPerSec >= kb {
            return String(format: "%.0fK", bytesPerSec / kb)
        } else {
            return "0K"
        }
    }

    static func uptime(_ seconds: TimeInterval) -> String {
        let totalMinutes = Int(seconds) / 60
        let days = totalMinutes / (60 * 24)
        let hours = (totalMinutes % (60 * 24)) / 60
        let mins = totalMinutes % 60
        if days > 0 {
            return "\(days)天 \(hours)小时"
        } else if hours > 0 {
            return "\(hours)小时 \(mins)分"
        } else {
            return "\(mins)分钟"
        }
    }
}

// MARK: - Health Status

enum HealthLevel: String, Sendable {
    case healthy = "极佳"
    case moderate = "适中"
    case high = "偏高"

    var color: Color {
        switch self {
        case .healthy: return Color(red: 0.19, green: 0.82, blue: 0.35)
        case .moderate: return Color(red: 1.0, green: 0.62, blue: 0.04)
        case .high: return Color(red: 1.0, green: 0.27, blue: 0.23)
        }
    }

    var overallLabel: String {
        switch self {
        case .healthy: return "流畅"
        case .moderate: return "偏忙"
        case .high: return "偏卡"
        }
    }

    var loadLabel: String {
        switch self {
        case .healthy: return "轻松"
        case .moderate: return "忙碌"
        case .high: return "高载"
        }
    }

    var memoryLabel: String {
        switch self {
        case .healthy: return "充裕"
        case .moderate: return "偏紧"
        case .high: return "吃紧"
        }
    }

    var tempLabel: String {
        switch self {
        case .healthy: return "凉爽"
        case .moderate: return "温热"
        case .high: return "偏烫"
        }
    }
}

// MARK: - Core Telemetry Models

struct HardwareProfile: Sendable {
    var chipName: String = "Apple Silicon"
    var coreCount: Int = 0
    var totalMemoryBytes: UInt64 = 0
    var macOSVersion: String = ""
}

struct CPUMetrics: Sendable {
    var totalPercent: Double = 0
    var userPercent: Double = 0
    var systemPercent: Double = 0
    var idlePercent: Double = 100
    var perCoreUsage: [Double] = []
    var loadAverage1m: Double = 0
    var loadAverage5m: Double = 0
    var loadAverage15m: Double = 0

    var health: HealthLevel {
        if totalPercent >= 80 { return .high }
        if totalPercent >= 45 { return .moderate }
        return .healthy
    }
}

struct MemoryMetrics: Sendable {
    var totalBytes: UInt64 = 0
    var usedBytes: UInt64 = 0
    var activeBytes: UInt64 = 0
    var wiredBytes: UInt64 = 0
    var compressedBytes: UInt64 = 0
    var cachedBytes: UInt64 = 0
    var availableBytes: UInt64 = 0
    var swapUsedBytes: UInt64 = 0
    var swapTotalBytes: UInt64 = 0
    /// Real macOS memory pressure (0...100), weighted by wired + compressed + active vs total
    var pressurePercent: Double = 0
    /// Kernel memorystatus pressure level: 1=Normal, 2=Warn, 4=Critical
    var kernelPressureLevel: Int = 1

    var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, Double(usedBytes) / Double(totalBytes) * 100.0)
    }

    var health: HealthLevel {
        if kernelPressureLevel >= 4 || pressurePercent >= 78 || swapUsedBytes > 2 * 1024 * 1024 * 1024 { return .high }
        if kernelPressureLevel >= 2 || pressurePercent >= 55 || swapUsedBytes > 256 * 1024 * 1024 { return .moderate }
        return .healthy
    }
}

struct GPUMetrics: Sendable {
    var deviceUtilization: Double = 0
    var rendererUtilization: Double = 0
    var tilerUtilization: Double = 0
    var allocatedVRAMBytes: UInt64 = 0
    var inUseVRAMBytes: UInt64 = 0
    var available: Bool = false

    var health: HealthLevel {
        if deviceUtilization >= 85 { return .high }
        if deviceUtilization >= 50 { return .moderate }
        return .healthy
    }
}

struct ThermalAndPowerMetrics: Sendable {
    var socPeakTempC: Double = 0
    var socAvgTempC: Double = 0
    var batteryTempC: Double = 0
    var sensorCount: Int = 0
    var fanRPMs: [Int] = []
    var systemPowerWatts: Double? = nil

    // Battery
    var hasBattery: Bool = false
    var batteryPercent: Int = 0
    var batteryHealthPercent: Double = 100
    var cycleCount: Int = 0
    var isCharging: Bool = false
    var externalConnected: Bool = false
    var adapterWatts: Int = 0
    var batteryPowerWatts: Double = 0 // positive = charging, negative = discharging

    var thermalHealth: HealthLevel {
        if socPeakTempC >= 85 { return .high }
        if socPeakTempC >= 68 { return .moderate }
        return .healthy
    }

    var maxFanRPM: Int {
        fanRPMs.max() ?? 0
    }
}

struct NetworkMetrics: Sendable {
    var downloadBytesPerSec: Double = 0
    var uploadBytesPerSec: Double = 0
    var totalInBytes: UInt64 = 0
    var totalOutBytes: UInt64 = 0
    var primaryInterface: String = "en0"
    var localIPv4: String = ""
    var proxySummary: String = ""
    var isProxyActive: Bool = false
}

struct DiskMetrics: Sendable {
    var totalBytes: UInt64 = 0
    var usedBytes: UInt64 = 0
    var availableBytes: UInt64 = 0

    var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(usedBytes) / Double(totalBytes) * 100.0
    }
}

struct SelfFootprint: Sendable {
    var memoryBytes: UInt64 = 0
    var cpuPercent: Double = 0
}

// MARK: - Workloads & Cleanup Models

struct ProcessEntry: Identifiable, Equatable, Sendable {
    let id: Int32
    let name: String
    let path: String
    let cpuPercent: Double
    let rssBytes: UInt64
    let isProtected: Bool
}

struct OllamaModelEntry: Identifiable, Equatable, Sendable {
    var id: String { name }
    let name: String
    let sizeBytes: UInt64
    let vramBytes: UInt64
    let parameterSize: String
    let quantization: String
    let contextLength: Int
}

struct QuickOptimizeResult: Equatable, Sendable {
    let freedBytes: UInt64
    let dnsFlushed: Bool
    var heavyApps: [ProcessEntry]
    var ollamaModels: [OllamaModelEntry]
}

struct OverviewHeadline: Equatable, Sendable {
    let statusText: String
    let detailText: String
    let actionTitle: String
    let isUrgent: Bool
    let color: Color
}

struct DockerContainerEntry: Identifiable, Sendable {
    let id: String
    let name: String
    let image: String
    let status: String
    let isRunning: Bool
}

struct ListeningPortEntry: Identifiable, Sendable {
    var id: String { "\(pid)-\(port)" }
    let port: Int
    let pid: Int32
    let processName: String
    let address: String
    let isDevPort: Bool
}

struct CleanupTarget: Identifiable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let icon: String
    let paths: [String]
    var sizeBytes: UInt64
    let category: CleanupCategory
    var isCleaning: Bool = false
    var requiresFullDiskAccess: Bool = false
}

enum LaunchItemFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case redundant = "待精简"
    case running = "运行中"
    var id: String { rawValue }
}

enum CleanupCategory: String, Sendable {
    case trash = "废纸篓"
    case cache = "缓存"
    case devCache = "开发缓存"
    case log = "日志"
}

enum LaunchItemScope: String, Sendable {
    case userAgent = "当前用户"
    case globalAgent = "系统自启"
    case globalDaemon = "系统后台"

    var proLabel: String {
        switch self {
        case .userAgent: return "用户级"
        case .globalAgent: return "系统 Agent"
        case .globalDaemon: return "系统 Daemon"
        }
    }
}

enum LaunchItemStatus: String, Sendable {
    case running = "运行中"
    case disabled = "已禁用"
    case idle = "待命"
}

struct BackgroundLaunchItem: Identifiable, Sendable {
    var id: String { plistPath }
    let label: String
    let displayName: String
    let plistPath: String
    let scope: LaunchItemScope
    var status: LaunchItemStatus
    let isThirdParty: Bool
    let isLikelyRedundant: Bool
    let note: String
}

// MARK: - History Point for Charts

struct MetricPoint: Identifiable, Sendable {
    let id: Int
    let value: Double
}

// MARK: - Navigation & Preferences

enum DashboardTab: String, CaseIterable, Identifiable {
    case overview = "总览"
    case workloads = "进程"
    case switches = "开关"
    case cleanup = "清理"
    case settings = "设置"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.67percent"
        case .workloads: return "cpu"
        case .switches: return "switch.2"
        case .cleanup: return "sparkles"
        case .settings: return "slider.horizontal.3"
        }
    }
}

enum ProcessSortMode: String, CaseIterable, Identifiable {
    case cpu = "按 CPU"
    case memory = "按内存"
    var id: String { rawValue }
}

enum MenuBarDisplayStyle: String, CaseIterable, Identifiable {
    case balanced = "简洁"
    case pro = "完整"
    case minimal = "仅图标"
    var id: String { rawValue }

    static func fromStored(_ raw: String?) -> MenuBarDisplayStyle {
        switch raw {
        case MenuBarDisplayStyle.minimal.rawValue, "极简图标":
            return .minimal
        case MenuBarDisplayStyle.pro.rawValue, "全能单行":
            return .pro
        case MenuBarDisplayStyle.balanced.rawValue, "经典图标":
            return .balanced
        default:
            return .balanced
        }
    }
}

enum AppAppearanceMode: String, CaseIterable, Identifiable {
    case system = "跟随系统"
    case light = "浅色"
    case dark = "深色"
    var id: String { rawValue }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    var swiftUIColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

struct ToastNotice: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let icon: String
    let isError: Bool
}
