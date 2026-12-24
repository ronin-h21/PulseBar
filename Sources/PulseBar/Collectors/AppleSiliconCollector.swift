import Foundation
import IOKit
import Darwin

// MARK: - Apple Silicon GPU, Thermal HID, Battery & SMC Collector (100% Zero-Sudo)

final class AppleSiliconCollector {
    // Dynamic IOHID private symbols loaded cleanly via dlopen
    private typealias CreateClientFn = @convention(c) (CFAllocator?) -> UnsafeMutableRawPointer?
    private typealias SetMatchingFn = @convention(c) (UnsafeMutableRawPointer, CFDictionary) -> Void
    private typealias CopyServicesFn = @convention(c) (UnsafeMutableRawPointer) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (UnsafeRawPointer, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEventFn = @convention(c) (UnsafeRawPointer, Int64, Int32, Int64) -> UnsafeMutableRawPointer?
    private typealias GetFloatValueFn = @convention(c) (UnsafeRawPointer, UInt32) -> Double

    private enum ThermalSensorKind {
        case die
        case battery
        case other
    }

    private struct CachedThermalSensor {
        let service: UnsafeRawPointer
        let productName: String
        let kind: ThermalSensorKind
    }

    private var ioKitHandle: UnsafeMutableRawPointer?
    private var hidCreateClient: CreateClientFn?
    private var hidSetMatching: SetMatchingFn?
    private var hidCopyServices: CopyServicesFn?
    private var hidCopyProperty: CopyPropertyFn?
    private var hidCopyEvent: CopyEventFn?
    private var hidGetFloatValue: GetFloatValueFn?

    // Cached HID client & filtered thermal sensor list (eliminates per-tick client creation & nand/tdev IPC)
    private let hidLock = NSLock()
    private var hidClient: UnsafeMutableRawPointer?
    private var hidServicesArray: CFArray?
    private var cachedThermalSensors: [CachedThermalSensor] = []
    private var hidCacheInitialized = false

    private var smcConnection: io_connect_t = 0
    private var smcOpened = false

    init() {
        loadHIDSymbols()
        openSMC()
    }

    deinit {
        hidLock.lock()
        cachedThermalSensors.removeAll()
        hidServicesArray = nil
        if let client = hidClient {
            Unmanaged<AnyObject>.fromOpaque(client).release()
            hidClient = nil
        }
        hidLock.unlock()

        if smcOpened {
            IOServiceClose(smcConnection)
        }
        if let handle = ioKitHandle {
            dlclose(handle)
        }
    }

    // MARK: - GPU via IOAccelerator PerformanceStatistics

    func readGPU() -> GPUMetrics {
        var metrics = GPUMetrics()
        guard let matching = IOServiceMatching("IOAccelerator") else { return metrics }

        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return metrics
        }
        defer { IOObjectRelease(iterator) }

        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }

            if let propsRef = IORegistryEntryCreateCFProperty(
                service,
                "PerformanceStatistics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any] {
                if let dev = propsRef["Device Utilization %"] as? NSNumber {
                    metrics.deviceUtilization = dev.doubleValue
                    metrics.available = true
                }
                if let ren = propsRef["Renderer Utilization %"] as? NSNumber {
                    metrics.rendererUtilization = ren.doubleValue
                }
                if let til = propsRef["Tiler Utilization %"] as? NSNumber {
                    metrics.tilerUtilization = til.doubleValue
                }
                if let alloc = propsRef["Alloc system memory"] as? NSNumber {
                    metrics.allocatedVRAMBytes = alloc.uint64Value
                }
                if let inUse = propsRef["In use system memory"] as? NSNumber {
                    metrics.inUseVRAMBytes = inUse.uint64Value
                }
                if metrics.available {
                    break
                }
            }
        }
        return metrics
    }

    // MARK: - Thermal + Battery + Fan + Power

    /// Ultra-lightweight battery-only reader (only reads AppleSmartBattery, zero HID / SMC calls).
    func readSmartBatteryOnly() -> ThermalAndPowerMetrics {
        var metrics = ThermalAndPowerMetrics()
        readSmartBattery(into: &metrics)
        return metrics
    }

    func readThermalAndPower() -> ThermalAndPowerMetrics {
        var metrics = ThermalAndPowerMetrics()

        // 1. HID Thermal Sensors (Apple Silicon PMU tdie / TP*g / gas gauge)
        readHIDTemperatures(into: &metrics)

        // 2. Battery & Adapter via AppleSmartBattery
        readSmartBattery(into: &metrics)

        // 3. Fan RPM, System Power & Intel Temperature Fallback via AppleSMC
        if smcOpened {
            metrics.fanRPMs = readSMCFans()
            if let pstr = readSMCFloat(key: "PSTR"), pstr > 1.0 && pstr < 250.0 {
                metrics.systemPowerWatts = pstr
            }
            if metrics.socPeakTempC == 0 {
                readSMCTemperatureFallback(into: &metrics)
            }
        }

        return metrics
    }

    // MARK: - Private HID Thermal Reader

    private func loadHIDSymbols() {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else {
            return
        }
        ioKitHandle = handle
        if let s = dlsym(handle, "IOHIDEventSystemClientCreate") {
            hidCreateClient = unsafeBitCast(s, to: CreateClientFn.self)
        }
        if let s = dlsym(handle, "IOHIDEventSystemClientSetMatching") {
            hidSetMatching = unsafeBitCast(s, to: SetMatchingFn.self)
        }
        if let s = dlsym(handle, "IOHIDEventSystemClientCopyServices") {
            hidCopyServices = unsafeBitCast(s, to: CopyServicesFn.self)
        }
        if let s = dlsym(handle, "IOHIDServiceClientCopyProperty") {
            hidCopyProperty = unsafeBitCast(s, to: CopyPropertyFn.self)
        }
        if let s = dlsym(handle, "IOHIDServiceClientCopyEvent") {
            hidCopyEvent = unsafeBitCast(s, to: CopyEventFn.self)
        }
        if let s = dlsym(handle, "IOHIDEventGetFloatValue") {
            hidGetFloatValue = unsafeBitCast(s, to: GetFloatValueFn.self)
        }
    }

    private func initializeHIDCacheLocked() {
        guard !hidCacheInitialized else { return }
        hidCacheInitialized = true

        guard let create = hidCreateClient,
              let setMatching = hidSetMatching,
              let copyServices = hidCopyServices,
              let copyProp = hidCopyProperty,
              let copyEvent = hidCopyEvent,
              let getFloat = hidGetFloatValue,
              let client = create(kCFAllocatorDefault) else {
            return
        }

        let matching: [String: Any] = [
            "PrimaryUsagePage": 0xFF00,
            "PrimaryUsage": 5
        ]
        setMatching(client, matching as CFDictionary)

        guard let servicesArray = copyServices(client)?.takeRetainedValue() else {
            Unmanaged<AnyObject>.fromOpaque(client).release()
            return
        }

        hidClient = client
        hidServicesArray = servicesArray

        let count = CFArrayGetCount(servicesArray)
        var dieSensors: [CachedThermalSensor] = []
        var batterySensors: [CachedThermalSensor] = []
        var otherSensors: [CachedThermalSensor] = []
        var hasLiveDieTemp = false

        for idx in 0..<count {
            guard let svc = CFArrayGetValueAtIndex(servicesArray, idx) else { continue }
            let name = (copyProp(svc, "Product" as CFString)?.takeRetainedValue() as? String) ?? ""
            let lower = name.lowercased()

            // Skip noisy/non-SoC storage & board sensors once at discovery time
            if lower.contains("nand") || lower.contains("tdev") {
                continue
            }

            if lower.contains("battery") || lower.contains("gas gauge") {
                batterySensors.append(CachedThermalSensor(service: svc, productName: name, kind: .battery))
            } else if lower.contains("tdie") || lower.contains("tp") {
                dieSensors.append(CachedThermalSensor(service: svc, productName: name, kind: .die))
                if !hasLiveDieTemp, let evt = copyEvent(svc, 15, 0, 0) {
                    let temp = getFloat(evt, 15 << 16)
                    Unmanaged<AnyObject>.fromOpaque(evt).release()
                    if temp > 15.0 && temp < 120.0 {
                        hasLiveDieTemp = true
                    }
                }
            } else {
                otherSensors.append(CachedThermalSensor(service: svc, productName: name, kind: .other))
            }
        }

        // If die sensors are live, skip querying fallback `other` sensors on every tick
        if hasLiveDieTemp {
            cachedThermalSensors = dieSensors + batterySensors
        } else {
            cachedThermalSensors = dieSensors + otherSensors + batterySensors
        }
    }

    private func readHIDTemperatures(into metrics: inout ThermalAndPowerMetrics) {
        guard let copyEvent = hidCopyEvent,
              let getFloat = hidGetFloatValue else {
            return
        }

        hidLock.lock()
        defer { hidLock.unlock() }

        initializeHIDCacheLocked()
        guard !cachedThermalSensors.isEmpty else { return }

        var dieTemps: [Double] = []
        var allSoCTemps: [Double] = []
        var batteryTemps: [Double] = []

        for sensor in cachedThermalSensors {
            guard let evt = copyEvent(sensor.service, 15, 0, 0) else { continue } // kIOHIDEventTypeTemperature = 15
            let temp = getFloat(evt, 15 << 16)
            Unmanaged<AnyObject>.fromOpaque(evt).release()

            guard temp > 15.0 && temp < 120.0 else { continue }

            switch sensor.kind {
            case .battery:
                batteryTemps.append(temp)
            case .die:
                dieTemps.append(temp)
                allSoCTemps.append(temp)
            case .other:
                allSoCTemps.append(temp)
            }
        }

        let source = dieTemps.isEmpty ? allSoCTemps : dieTemps
        metrics.sensorCount = source.count
        if !source.isEmpty {
            metrics.socPeakTempC = source.max() ?? 0
            metrics.socAvgTempC = source.reduce(0, +) / Double(source.count)
        }
        if !batteryTemps.isEmpty {
            metrics.batteryTempC = batteryTemps.reduce(0, +) / Double(batteryTemps.count)
        }
    }

    // MARK: - Smart Battery Reader

    private func readSmartBattery(into metrics: inout ThermalAndPowerMetrics) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }

        var propsUnmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsUnmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = propsUnmanaged?.takeRetainedValue() as? [String: Any] else {
            return
        }

        metrics.hasBattery = true
        metrics.batteryPercent = (props["CurrentCapacity"] as? Int) ?? 0
        metrics.cycleCount = (props["CycleCount"] as? Int) ?? 0
        metrics.isCharging = (props["IsCharging"] as? Bool) ?? false
        metrics.externalConnected = (props["ExternalConnected"] as? Bool) ?? false

        if let rawMax = props["AppleRawMaxCapacity"] as? Double,
           let design = props["DesignCapacity"] as? Double,
           design > 0 {
            metrics.batteryHealthPercent = min(100.0, (rawMax / design) * 100.0)
        }

        if let tempRaw = props["Temperature"] as? Double, tempRaw > 100 {
            let c = tempRaw / 100.0
            if metrics.batteryTempC == 0 {
                metrics.batteryTempC = c
            }
        }

        if let voltageMV = props["Voltage"] as? Double,
           let ampMA = (props["InstantAmperage"] as? NSNumber)?.int64Value {
            // InstantAmperage is signed mA (can be negative when discharging)
            metrics.batteryPowerWatts = (voltageMV * Double(ampMA)) / 1_000_000.0
        }

        if let adapter = props["AdapterDetails"] as? [String: Any],
           let watts = adapter["Watts"] as? Int {
            metrics.adapterWatts = watts
        }
    }

    // MARK: - AppleSMC Reader (Fan RPM & System Power)

    // Exact 80-byte C ABI layout matching AppleSMC's SMCKeyData_t
    private struct SMCKeyData {
        var key: UInt32 = 0                        // 0..3
        var major: UInt8 = 0                       // 4
        var minor: UInt8 = 0                       // 5
        var build: UInt8 = 0                       // 6
        var reserved: UInt8 = 0                    // 7
        var release: UInt16 = 0                    // 8..9
        var _pad1: UInt16 = 0                      // 10..11
        var version: UInt16 = 0                    // 12..13
        var length: UInt16 = 0                     // 14..15
        var cpuPLimit: UInt32 = 0                  // 16..19
        var gpuPLimit: UInt32 = 0                  // 20..23
        var memPLimit: UInt32 = 0                  // 24..27
        var dataSize: UInt32 = 0                   // 28..31
        var dataType: UInt32 = 0                   // 32..35
        var dataAttributes: UInt8 = 0              // 36
        var _pad2: (UInt8, UInt8, UInt8) = (0,0,0) // 37..39
        var result: UInt8 = 0                      // 40
        var status: UInt8 = 0                      // 41
        var data8: UInt8 = 0                       // 42
        var _pad3: UInt8 = 0                       // 43
        var data32: UInt32 = 0                     // 44..47
        var bytes: (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
    }

    private func openSMC() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        if IOServiceOpen(service, mach_task_self_, 0, &smcConnection) == kIOReturnSuccess {
            smcOpened = true
        }
    }

    private func fourCC(_ s: String) -> UInt32 {
        var val: UInt32 = 0
        for byte in s.utf8.prefix(4) {
            val = (val << 8) | UInt32(byte)
        }
        return val
    }

    private func readSMCRaw(key: String) -> (dataType: UInt32, dataSize: UInt32, bytes: [UInt8])? {
        guard smcOpened else { return nil }
        var input = SMCKeyData()
        var output = SMCKeyData()
        input.key = fourCC(key)
        input.data8 = 9 // kSMCGetKeyInfo

        var outSize = MemoryLayout<SMCKeyData>.stride
        guard IOConnectCallStructMethod(smcConnection, 2, &input, MemoryLayout<SMCKeyData>.stride, &output, &outSize) == kIOReturnSuccess else {
            return nil
        }

        let dataSize = output.dataSize
        let dataType = output.dataType
        guard dataSize > 0 && dataSize <= 32 else { return nil }

        input.dataSize = dataSize
        input.data8 = 5 // kSMCReadKey
        outSize = MemoryLayout<SMCKeyData>.stride
        guard IOConnectCallStructMethod(smcConnection, 2, &input, MemoryLayout<SMCKeyData>.stride, &output, &outSize) == kIOReturnSuccess else {
            return nil
        }

        let rawBytes = withUnsafeBytes(of: output.bytes) { Array($0.prefix(Int(dataSize))) }
        return (dataType, dataSize, rawBytes)
    }

    private func readSMCFloat(key: String) -> Double? {
        guard let (dataType, size, bytes) = readSMCRaw(key: key) else { return nil }
        let fltType = fourCC("flt ")
        let fpe2Type = fourCC("fpe2")
        let sp78Type = fourCC("sp78")
        let ui8Type = fourCC("ui8 ")

        if dataType == fltType && size == 4 {
            let bits = UInt32(bytes[0]) | (UInt32(bytes[1]) << 8) | (UInt32(bytes[2]) << 16) | (UInt32(bytes[3]) << 24)
            return Double(Float(bitPattern: bits))
        } else if dataType == fpe2Type && size == 2 {
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4.0
        } else if dataType == sp78Type && size == 2 {
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 256.0
        } else if dataType == ui8Type && size >= 1 {
            return Double(bytes[0])
        }
        return nil
    }

    /// Intel Mac fallback when Apple Silicon HID thermal sensors are unavailable.
    private func readSMCTemperatureFallback(into metrics: inout ThermalAndPowerMetrics) {
        let keys = ["TC0P", "TC0D", "TC0E", "TC0F", "TCXC", "TPCD"]
        var temps: [Double] = []
        for key in keys {
            if let t = readSMCFloat(key: key), t > 15.0 && t < 120.0 {
                temps.append(t)
            }
        }
        guard !temps.isEmpty else { return }
        metrics.sensorCount = temps.count
        metrics.socPeakTempC = temps.max() ?? 0
        metrics.socAvgTempC = temps.reduce(0, +) / Double(temps.count)
    }

    private func readSMCFans() -> [Int] {
        guard let countDouble = readSMCFloat(key: "FNum") else { return [] }
        let fanCount = min(4, max(0, Int(countDouble)))
        var rpms: [Int] = []
        for i in 0..<fanCount {
            if let rpm = readSMCFloat(key: "F\(i)Ac") {
                rpms.append(max(0, Int(rpm.rounded())))
            }
        }
        return rpms
    }
}
