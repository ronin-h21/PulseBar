import Foundation
import Darwin
import CFNetwork

final class SystemMetricsCollector {
    private let cachedTotalMemoryBytes: UInt64
    private let cachedPageSize: UInt64

    private var previousPerCoreTicks: [(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)] = []
    private var currentTicksScratch: [(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)] = []
    private var previousNetIn: UInt64 = 0
    private var previousNetOut: UInt64 = 0
    private var previousNetTimestamp: CFAbsoluteTime?
    private var previousSelfCPUSeconds: Double = 0
    private var previousSelfTimestamp: CFAbsoluteTime?
    private var lastCPUPercent: Double = 0

    // Cached proxy status to avoid bridging CFNetworkCopySystemProxySettings CFDictionary every 3s idle tick
    private var cachedProxyStatus: (active: Bool, summary: String) = (false, "直连（无系统代理）")
    private var lastProxyRefreshAt: CFAbsoluteTime = 0
    private var cachedPrimaryInterface: String = "en0"
    private var cachedLocalIPv4: String = ""

    init() {
        var memSize: Int64 = 0
        var memLen = MemoryLayout<Int64>.stride
        if sysctlbyname("hw.memsize", &memSize, &memLen, nil, 0) == 0, memSize > 0 {
            self.cachedTotalMemoryBytes = UInt64(memSize)
        } else {
            self.cachedTotalMemoryBytes = ProcessInfo.processInfo.physicalMemory
        }

        var ps: vm_size_t = 0
        host_page_size(mach_host_self(), &ps)
        self.cachedPageSize = ps > 0 ? UInt64(ps) : 16_384
    }

    func readHardwareProfile() -> HardwareProfile {
        autoreleasepool {
            var profile = HardwareProfile()
            profile.chipName = sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"
            profile.coreCount = Int(sysctlInt64("hw.ncpu") ?? Int64(ProcessInfo.processInfo.processorCount))
            profile.totalMemoryBytes = cachedTotalMemoryBytes
            let os = ProcessInfo.processInfo.operatingSystemVersion
            profile.macOSVersion = "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
            return profile
        }
    }

    func readUptime() -> TimeInterval {
        var bootTime = timeval()
        var size = MemoryLayout<timeval>.stride
        var mib: (Int32, Int32) = (CTL_KERN, KERN_BOOTTIME)
        let ok = withUnsafeMutablePointer(to: &mib) { ptr in
            ptr.withMemoryRebound(to: Int32.self, capacity: 2) { mibPtr in
                sysctl(mibPtr, 2, &bootTime, &size, nil, 0) == 0
            }
        }
        if ok {
            let now = CFAbsoluteTimeGetCurrent() + kCFAbsoluteTimeIntervalSince1970
            return max(0, now - Double(bootTime.tv_sec))
        }
        return ProcessInfo.processInfo.systemUptime
    }

    // MARK: - CPU (Mach host_processor_info)

    func readCPU(includePerCore: Bool = true) -> CPUMetrics {
        var metrics = CPUMetrics()

        // Stack-allocated tuple (zero heap allocation for getloadavg)
        var loadAvg: (Double, Double, Double) = (0, 0, 0)
        let loadOK = withUnsafeMutablePointer(to: &loadAvg) { ptr in
            ptr.withMemoryRebound(to: Double.self, capacity: 3) { dPtr in
                getloadavg(dPtr, 3) == 3
            }
        }
        if loadOK {
            metrics.loadAverage1m = loadAvg.0
            metrics.loadAverage5m = loadAvg.1
            metrics.loadAverage15m = loadAvg.2
        }

        var numCPUs: natural_t = 0
        var cpuInfoPtr: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let result = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfoPtr,
            &numCPUInfo
        )

        guard result == KERN_SUCCESS, let cpuInfo = cpuInfoPtr else {
            return metrics
        }

        defer {
            let byteCount = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: cpuInfo), byteCount)
        }

        let cpuCount = Int(numCPUs)
        currentTicksScratch.removeAll(keepingCapacity: true)
        if currentTicksScratch.capacity < cpuCount {
            currentTicksScratch.reserveCapacity(cpuCount)
        }

        for i in 0..<cpuCount {
            let base = Int(CPU_STATE_MAX) * i
            let u = UInt64(UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_USER)]))
            let s = UInt64(UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_SYSTEM)]))
            let id = UInt64(UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_IDLE)]))
            let n = UInt64(UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_NICE)]))
            currentTicksScratch.append((u, s, id, n))
        }

        if previousPerCoreTicks.count == cpuCount {
            var totalUser: UInt64 = 0
            var totalSystem: UInt64 = 0
            var totalIdle: UInt64 = 0
            var perCore: [Double] = []
            if includePerCore {
                perCore.reserveCapacity(cpuCount)
            }

            for i in 0..<cpuCount {
                let prev = previousPerCoreTicks[i]
                let curr = currentTicksScratch[i]
                let dUser = curr.user >= prev.user ? curr.user - prev.user : 0
                let dSys = curr.system >= prev.system ? curr.system - prev.system : 0
                let dIdle = curr.idle >= prev.idle ? curr.idle - prev.idle : 0
                let dNice = curr.nice >= prev.nice ? curr.nice - prev.nice : 0

                if includePerCore {
                    let total = dUser + dSys + dIdle + dNice
                    if total > 0 {
                        perCore.append(Double(dUser + dSys + dNice) / Double(total) * 100.0)
                    } else {
                        perCore.append(0)
                    }
                }

                totalUser += (dUser + dNice)
                totalSystem += dSys
                totalIdle += dIdle
            }

            let grandTotal = totalUser + totalSystem + totalIdle
            if grandTotal > 0 {
                metrics.userPercent = Double(totalUser) / Double(grandTotal) * 100.0
                metrics.systemPercent = Double(totalSystem) / Double(grandTotal) * 100.0
                metrics.idlePercent = Double(totalIdle) / Double(grandTotal) * 100.0
                metrics.totalPercent = min(100.0, metrics.userPercent + metrics.systemPercent)
            }
            if includePerCore {
                metrics.perCoreUsage = perCore
            }
        }

        swap(&previousPerCoreTicks, &currentTicksScratch)
        return metrics
    }

    // MARK: - Memory (Mach host_statistics64 + sysctl swap)

    func readMemory() -> MemoryMetrics {
        var metrics = MemoryMetrics()
        let totalBytes = cachedTotalMemoryBytes
        metrics.totalBytes = totalBytes
        let ps = cachedPageSize

        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }

        if result == KERN_SUCCESS {
            let active = UInt64(vmStats.active_count) * ps
            let wired = UInt64(vmStats.wire_count) * ps
            let compressed = UInt64(vmStats.compressor_page_count) * ps
            let internalPages = UInt64(vmStats.internal_page_count) * ps
            let purgeable = UInt64(vmStats.purgeable_count) * ps
            let external = UInt64(vmStats.external_page_count) * ps
            let free = UInt64(vmStats.free_count) * ps
            let inactive = UInt64(vmStats.inactive_count) * ps

            // Activity Monitor style "Memory Used" = App Memory (internal - purgeable) + Wired + Compressed
            let appMemory = internalPages > purgeable ? (internalPages - purgeable) : internalPages
            let used = appMemory + wired + compressed

            metrics.activeBytes = active
            metrics.wiredBytes = wired
            metrics.compressedBytes = compressed
            metrics.cachedBytes = external + purgeable
            metrics.usedBytes = min(totalBytes, used)
            metrics.availableBytes = totalBytes > metrics.usedBytes ? (totalBytes - metrics.usedBytes) : (free + inactive)

            // Pressure metric: mirrors macOS memory pressure semantics (wired + compressed weigh heaviest)
            if totalBytes > 0 {
                let weighted = Double(wired) * 1.15 + Double(compressed) * 1.25 + Double(appMemory) * 0.72
                metrics.pressurePercent = min(100.0, max(1.0, (weighted / Double(totalBytes)) * 100.0))
            }
        }

        // Swap usage via sysctl vm.swapusage
        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.stride
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            metrics.swapTotalBytes = swap.xsu_total
            metrics.swapUsedBytes = swap.xsu_used
        }

        // Kernel real memory pressure level (1=Normal, 2=Warning, 4=Critical)
        var pressureLvl: Int32 = 1
        var lvlSize = MemoryLayout<Int32>.stride
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &pressureLvl, &lvlSize, nil, 0) == 0 {
            metrics.kernelPressureLevel = Int(pressureLvl)
        }

        return metrics
    }

    // MARK: - Network (BSD getifaddrs, zero subprocess, minimal allocations)

    func readNetwork(includeDetails: Bool = true) -> NetworkMetrics {
        autoreleasepool {
            var metrics = NetworkMetrics()
            var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
            guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
                return metrics
            }
            defer { freeifaddrs(ifaddrPtr) }

            var totalIn: UInt64 = 0
            var totalOut: UInt64 = 0
            var bestInterfacePtr: UnsafePointer<CChar>? = nil
            var bestTraffic: UInt64 = 0
            var ipv4ByInterface: [String: String] = [:]

            var ptr = firstAddr
            while true {
                let flags = Int32(ptr.pointee.ifa_flags)
                let isUp = (flags & IFF_UP) != 0
                let isLoopback = (flags & IFF_LOOPBACK) != 0

                if isUp && !isLoopback, let addr = ptr.pointee.ifa_addr, let namePtr = ptr.pointee.ifa_name {
                    // Check "en" prefix in raw C bytes before allocating any Swift String
                    let isEn = (namePtr[0] == 101 && namePtr[1] == 110) // 'e', 'n'
                    if isEn {
                        let family = addr.pointee.sa_family
                        if family == UInt8(AF_LINK), let dataPtr = ptr.pointee.ifa_data {
                            let data = dataPtr.assumingMemoryBound(to: if_data.self).pointee
                            let ib = UInt64(data.ifi_ibytes)
                            let ob = UInt64(data.ifi_obytes)
                            totalIn += ib
                            totalOut += ob
                            if ib + ob > bestTraffic {
                                bestTraffic = ib + ob
                                bestInterfacePtr = UnsafePointer(namePtr)
                            }
                        } else if includeDetails && family == UInt8(AF_INET) {
                            let name = String(cString: namePtr)
                            withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(NI_MAXHOST)) { buf in
                                buf.initialize(repeating: 0)
                                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), buf.baseAddress, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0,
                                   let base = buf.baseAddress {
                                    ipv4ByInterface[name] = String(cString: base)
                                }
                            }
                        }
                    }
                }

                if let next = ptr.pointee.ifa_next {
                    ptr = next
                } else {
                    break
                }
            }

            metrics.totalInBytes = totalIn
            metrics.totalOutBytes = totalOut

            if includeDetails {
                let bestInterface = bestInterfacePtr.map { String(cString: $0) } ?? "en0"
                cachedPrimaryInterface = bestInterface
                cachedLocalIPv4 = ipv4ByInterface[bestInterface] ?? ipv4ByInterface.values.first ?? ""
            }
            metrics.primaryInterface = cachedPrimaryInterface
            metrics.localIPv4 = cachedLocalIPv4

            let now = CFAbsoluteTimeGetCurrent()
            if includeDetails || lastProxyRefreshAt == 0 || (now - lastProxyRefreshAt) >= 30.0 {
                cachedProxyStatus = readSystemProxyStatus()
                lastProxyRefreshAt = now
            }
            metrics.isProxyActive = cachedProxyStatus.active
            metrics.proxySummary = cachedProxyStatus.summary

            if let prevTime = previousNetTimestamp {
                let dt = now - prevTime
                if dt > 0.1 {
                    let dIn = totalIn >= previousNetIn ? totalIn - previousNetIn : 0
                    let dOut = totalOut >= previousNetOut ? totalOut - previousNetOut : 0
                    metrics.downloadBytesPerSec = Double(dIn) / dt
                    metrics.uploadBytesPerSec = Double(dOut) / dt
                }
            }

            previousNetIn = totalIn
            previousNetOut = totalOut
            previousNetTimestamp = now

            return metrics
        }
    }

    // MARK: - Disk (URL Resource Values)

    func readDisk() -> DiskMetrics {
        autoreleasepool {
            var metrics = DiskMetrics()
            let rootURL = URL(fileURLWithPath: "/")
            if let values = try? rootURL.resourceValues(forKeys: [
                .volumeTotalCapacityKey,
                .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityKey
            ]) {
                let total = UInt64(values.volumeTotalCapacity ?? 0)
                let avail = UInt64(values.volumeAvailableCapacityForImportantUsage ?? Int64(values.volumeAvailableCapacity ?? 0))
                metrics.totalBytes = total
                metrics.availableBytes = avail
                metrics.usedBytes = total > avail ? (total - avail) : 0
            }
            return metrics
        }
    }

    // MARK: - Self Resource Footprint (Proves Ultra-Low Overhead)

    func readSelfFootprint() -> SelfFootprint {
        var footprint = SelfFootprint()

        var vmInfo = task_vm_info_data_t()
        var vmCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let vmRes = withUnsafeMutablePointer(to: &vmInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &vmCount)
            }
        }
        if vmRes == KERN_SUCCESS {
            footprint.memoryBytes = vmInfo.phys_footprint
        }

        var usage = rusage()
        if getrusage(RUSAGE_SELF, &usage) == 0 {
            let userSec = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000.0
            let sysSec = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000.0
            let totalSec = userSec + sysSec
            let now = CFAbsoluteTimeGetCurrent()
            if let prevTime = previousSelfTimestamp {
                let dt = now - prevTime
                if dt >= 1.5 {
                    let delta = max(0, totalSec - previousSelfCPUSeconds)
                    lastCPUPercent = min(100, (delta / dt) * 100.0)
                    previousSelfCPUSeconds = totalSec
                    previousSelfTimestamp = now
                }
            } else {
                previousSelfCPUSeconds = totalSec
                previousSelfTimestamp = now
                lastCPUPercent = 0
            }
        }
        footprint.cpuPercent = lastCPUPercent

        return footprint
    }

    private func readSystemProxyStatus() -> (active: Bool, summary: String) {
        autoreleasepool {
            guard let dict = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else {
                return (false, "直连")
            }
            var parts: [String] = []
            if (dict[kCFNetworkProxiesHTTPEnable as String] as? Int) == 1,
               let host = dict[kCFNetworkProxiesHTTPProxy as String] as? String,
               let port = dict[kCFNetworkProxiesHTTPPort as String] as? Int {
                parts.append("HTTP \(host):\(port)")
            }
            if (dict[kCFNetworkProxiesSOCKSEnable as String] as? Int) == 1,
               let host = dict[kCFNetworkProxiesSOCKSProxy as String] as? String,
               let port = dict[kCFNetworkProxiesSOCKSPort as String] as? Int {
                parts.append("SOCKS \(host):\(port)")
            }
            if !parts.isEmpty {
                return (true, parts.joined(separator: " · "))
            }
            if (dict[kCFNetworkProxiesProxyAutoConfigEnable as String] as? Int) == 1 {
                return (true, "PAC 自动代理")
            }
            return (false, "直连（无系统代理）")
        }
    }

    // MARK: - Sysctl Helpers

    private func sysctlString(_ name: String) -> String? {
        var size: Int = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    private func sysctlInt64(_ name: String) -> Int64? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.stride
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }
}
