import Foundation
import Darwin
import AppKit

/// Zero-subprocess Darwin kernel process scanner, TCP listening port scanner,
/// and APFS `getattrlistbulk` fast directory sizer.
enum KernelProcessScanner {

    // MARK: - Models

    struct KernelProcessInfo: Sendable {
        let pid: Int32
        let path: String
        let executableName: String
        let cpuPercent: Double
        let memoryBytes: UInt64
    }

    struct KernelListeningPort: Sendable {
        let pid: Int32
        let port: Int
        let address: String
        let executableName: String
        let processName: String
    }

    // MARK: - Mach Timebase & CPU Delta Snapshot State

    private struct CPUSample: Sendable {
        let cpuNs: UInt64
        let startSec: UInt64
        let startUsec: UInt64
    }

    private struct SnapshotState {
        var timestampNs: UInt64 = 0
        var samples: [Int32: CPUSample] = [:]
        var lastCPUPercent: [Int32: Double] = [:]
    }

    private static let snapshotLock = NSLock()
    private static var snapshotState = SnapshotState()

    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), max(1, UInt64(info.denom)))
    }()

    @inline(__always)
    private static func machTicksToNanos(_ ticks: UInt64) -> UInt64 {
        let (numer, denom) = timebase
        if numer == denom { return ticks }
        let quotient = ticks / denom
        let remainder = ticks % denom
        return quotient &* numer &+ (remainder &* numer) / denom
    }

    // MARK: - PID Enumeration

    /// Enumerates all live PIDs using `proc_listallpids` with zero subprocesses.
    static func listAllPIDs() -> [pid_t] {
        let estimated = proc_listallpids(nil, 0)
        guard estimated > 0 else { return [] }

        var capacity = Int(estimated) + 128
        for _ in 0..<2 {
            var pids = [pid_t](repeating: 0, count: capacity)
            let byteSize = Int32(capacity * MemoryLayout<pid_t>.stride)
            let count = pids.withUnsafeMutableBytes { buf in
                proc_listallpids(buf.baseAddress, byteSize)
            }
            if count <= 0 { return [] }
            let actualCount = Int(count)
            if actualCount < capacity {
                if actualCount < pids.count {
                    pids.removeSubrange(actualCount..<pids.count)
                }
                return pids
            }
            capacity = actualCount + 256
        }

        return []
    }

    // MARK: - Zero-Subprocess Process Scanner

    private struct RawProcessSample {
        let pid: Int32
        let path: String
        let executableName: String
        let cpuNs: UInt64
        let startSec: UInt64
        let startUsec: UInt64
        let hasTaskInfo: Bool
        let memoryBytes: UInt64
    }

    /// Scans all accessible processes directly via `proc_listallpids`, `proc_pidinfo`,
    /// `proc_pid_rusage`, and `proc_pidpath`, computing live Activity-Monitor-style `%CPU`.
    static func fetchKernelProcesses() -> [KernelProcessInfo] {
        // Check if we already have a baseline snapshot without holding the lock during syscalls
        snapshotLock.lock()
        let hadPriorSnapshot = snapshotState.timestampNs > 0
        snapshotLock.unlock()

        if !hadPriorSnapshot {
            // Cold first scan: collect baseline, sleep 120ms, then take second scan (~3ms)
            // so the very first UI render immediately displays real live %CPU.
            let t1 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let baselineRaw = captureRawProcessPass(needMemoryAndPath: false)
            var baseMap = Dictionary<Int32, CPUSample>(minimumCapacity: baselineRaw.count)
            for item in baselineRaw where item.hasTaskInfo {
                baseMap[item.pid] = CPUSample(
                    cpuNs: item.cpuNs,
                    startSec: item.startSec,
                    startUsec: item.startUsec
                )
            }

            usleep(120_000)

            let t2 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let secondRaw = captureRawProcessPass(needMemoryAndPath: true)
            let dtNs = t2 > t1 ? (t2 - t1) : 0

            var nextSamples = Dictionary<Int32, CPUSample>(minimumCapacity: secondRaw.count)
            var nextCPU = Dictionary<Int32, Double>(minimumCapacity: secondRaw.count)
            var results: [KernelProcessInfo] = []
            results.reserveCapacity(secondRaw.count)

            for item in secondRaw {
                var cpuPercent = 0.0
                if item.hasTaskInfo {
                    nextSamples[item.pid] = CPUSample(
                        cpuNs: item.cpuNs,
                        startSec: item.startSec,
                        startUsec: item.startUsec
                    )
                    if dtNs > 0,
                       let prev = baseMap[item.pid],
                       prev.startSec == item.startSec,
                       prev.startUsec == item.startUsec,
                       item.cpuNs >= prev.cpuNs {
                        cpuPercent = Double(item.cpuNs - prev.cpuNs) / Double(dtNs) * 100.0
                    }
                    nextCPU[item.pid] = cpuPercent
                }
                results.append(KernelProcessInfo(
                    pid: item.pid,
                    path: item.path,
                    executableName: item.executableName,
                    cpuPercent: cpuPercent,
                    memoryBytes: item.memoryBytes
                ))
            }

            snapshotLock.lock()
            if t2 > snapshotState.timestampNs {
                snapshotState.timestampNs = t2
                snapshotState.samples = nextSamples
                snapshotState.lastCPUPercent = nextCPU
            }
            snapshotLock.unlock()

            return results
        }

        // Warm scan: single kernel pass, ~2-4ms total
        let nowNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let currentRaw = captureRawProcessPass(needMemoryAndPath: true)

        snapshotLock.lock()
        let prevTimestamp = snapshotState.timestampNs
        let prevSamples = snapshotState.samples
        let prevCPUCache = snapshotState.lastCPUPercent
        snapshotLock.unlock()

        let dtNs = nowNs > prevTimestamp ? (nowNs - prevTimestamp) : 0
        let shouldCommitSnapshot = dtNs >= 150_000_000

        var nextSamples = shouldCommitSnapshot ? Dictionary<Int32, CPUSample>(minimumCapacity: currentRaw.count) : [:]
        var nextCPU = shouldCommitSnapshot ? Dictionary<Int32, Double>(minimumCapacity: currentRaw.count) : [:]
        var results: [KernelProcessInfo] = []
        results.reserveCapacity(currentRaw.count)

        for item in currentRaw {
            var cpuPercent = 0.0
            if item.hasTaskInfo {
                if shouldCommitSnapshot {
                    nextSamples[item.pid] = CPUSample(
                        cpuNs: item.cpuNs,
                        startSec: item.startSec,
                        startUsec: item.startUsec
                    )
                    if let prev = prevSamples[item.pid],
                       prev.startSec == item.startSec,
                       prev.startUsec == item.startUsec,
                       item.cpuNs >= prev.cpuNs {
                        cpuPercent = Double(item.cpuNs - prev.cpuNs) / Double(dtNs) * 100.0
                    }
                    nextCPU[item.pid] = cpuPercent
                } else if let cached = prevCPUCache[item.pid] {
                    cpuPercent = cached
                } else if dtNs >= 50_000_000,
                          let prev = prevSamples[item.pid],
                          prev.startSec == item.startSec,
                          prev.startUsec == item.startUsec,
                          item.cpuNs >= prev.cpuNs {
                    cpuPercent = Double(item.cpuNs - prev.cpuNs) / Double(dtNs) * 100.0
                }
            }

            results.append(KernelProcessInfo(
                pid: item.pid,
                path: item.path,
                executableName: item.executableName,
                cpuPercent: cpuPercent,
                memoryBytes: item.memoryBytes
            ))
        }

        if shouldCommitSnapshot {
            snapshotLock.lock()
            if nowNs > snapshotState.timestampNs {
                snapshotState.timestampNs = nowNs
                snapshotState.samples = nextSamples
                snapshotState.lastCPUPercent = nextCPU
            }
            snapshotLock.unlock()
        }

        return results
    }

    private static func captureRawProcessPass(needMemoryAndPath: Bool) -> [RawProcessSample] {
        let pids = listAllPIDs()
        guard !pids.isEmpty else { return [] }

        let taskAllSize = Int32(MemoryLayout<proc_taskallinfo>.stride)
        let pathBufCapacity = Int(MAXPATHLEN) * 4 // 4096 bytes (PROC_PIDPATHINFO_MAXSIZE)
        var pathBuffer = [CChar](repeating: 0, count: pathBufCapacity)

        var results: [RawProcessSample] = []
        results.reserveCapacity(pids.count)

        for pid in pids where pid > 0 {
            var taskAll = proc_taskallinfo()
            let taskRet = proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &taskAll, taskAllSize)
            // Root/restricted system daemons without task-info permission return <= 0; skip cleanly
            // (PROC_PIDTBSDINFO enforces the same credential check, so skipping avoids wasted syscalls).
            guard taskRet == taskAllSize else { continue }

            let pbsd = taskAll.pbsd
            let totalTicks = taskAll.ptinfo.pti_total_user &+ taskAll.ptinfo.pti_total_system
            let cpuNs = machTicksToNanos(totalTicks)
            let residentFallback = taskAll.ptinfo.pti_resident_size

            if !needMemoryAndPath {
                results.append(RawProcessSample(
                    pid: pid,
                    path: "",
                    executableName: "",
                    cpuNs: cpuNs,
                    startSec: pbsd.pbi_start_tvsec,
                    startUsec: pbsd.pbi_start_tvusec,
                    hasTaskInfo: true,
                    memoryBytes: 0
                ))
                continue
            }

            // Resolve exact UTF-8 executable path via proc_pidpath (zero strvis mojibake)
            let pathLen = proc_pidpath(pid, &pathBuffer, UInt32(pathBufCapacity))
            let resolvedPath: String
            let execName: String
            if pathLen > 0 {
                let pathStr = String(cString: pathBuffer)
                if !pathStr.isEmpty {
                    resolvedPath = pathStr
                    execName = lastPathComponentFast(pathStr)
                } else {
                    let fallback = fallbackName(from: pbsd)
                    resolvedPath = fallback
                    execName = fallback
                }
            } else {
                let fallback = fallbackName(from: pbsd)
                resolvedPath = fallback
                execName = fallback
            }

            guard !resolvedPath.isEmpty else { continue }

            // Exact Activity Monitor memory (`ri_phys_footprint`), falling back to `pti_resident_size`
            let memBytes = processPhysicalFootprint(pid: pid) ?? residentFallback

            results.append(RawProcessSample(
                pid: pid,
                path: resolvedPath,
                executableName: execName,
                cpuNs: cpuNs,
                startSec: pbsd.pbi_start_tvsec,
                startUsec: pbsd.pbi_start_tvusec,
                hasTaskInfo: true,
                memoryBytes: memBytes
            ))
        }

        return results
    }

    /// Returns the set of running executable names (including root daemons) using zero subprocesses.
    static func runningExecutableNames() -> Set<String> {
        let pids = listAllPIDs()
        guard !pids.isEmpty else { return [] }

        let pathBufCapacity = Int(MAXPATHLEN) * 4
        var pathBuffer = [CChar](repeating: 0, count: pathBufCapacity)
        let shortBsdSize = Int32(MemoryLayout<proc_bsdshortinfo>.stride)

        var names = Set<String>()
        names.reserveCapacity(pids.count)

        for pid in pids where pid > 0 {
            let pathLen = proc_pidpath(pid, &pathBuffer, UInt32(pathBufCapacity))
            if pathLen > 0 {
                let pathStr = String(cString: pathBuffer)
                if !pathStr.isEmpty {
                    let base = lastPathComponentFast(pathStr)
                    if !base.isEmpty {
                        names.insert(base)
                    }
                    continue
                }
            }

            var shortInfo = proc_bsdshortinfo()
            if proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &shortInfo, shortBsdSize) == shortBsdSize {
                let comm = cStringFromTuple(shortInfo.pbsi_comm)
                if !comm.isEmpty { names.insert(comm) }
            }
        }

        return names
    }

    /// Resolves exact UTF-8 executable path for a PID using `proc_pidpath`.
    static func executablePath(for pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard len > 0 else { return nil }
        let path = String(cString: buffer)
        return path.isEmpty ? nil : path
    }

    @inline(__always)
    static func processPhysicalFootprint(pid: Int32) -> UInt64? {
        var rinfo = rusage_info_v4()
        let res = withUnsafeMutablePointer(to: &rinfo) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rptr in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rptr)
            }
        }
        return (res == 0 && rinfo.ri_phys_footprint > 0) ? rinfo.ri_phys_footprint : nil
    }

    // MARK: - Zero-Subprocess TCP Listening Port Scanner

    /// Enumerates TCP listening sockets across all accessible PIDs directly via
    /// `proc_listallpids` + `proc_pidinfo(PROC_PIDLISTFDS)` + `proc_pidfdinfo(PROC_PIDFDSOCKETINFO)`.
    /// Deduplicates by `(pid, port, address)`.
    static func fetchListeningPorts(runningAppNames: [Int32: String]? = nil) -> [KernelListeningPort] {
        let pids = listAllPIDs()
        guard !pids.isEmpty else { return [] }

        let appNameMap: [Int32: String] = runningAppNames ?? {
            var map: [Int32: String] = [:]
            for app in NSWorkspace.shared.runningApplications {
                let pid = app.processIdentifier
                guard pid > 0 else { continue }
                if let name = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    map[pid] = name
                }
            }
            return map
        }()

        let fdStride = MemoryLayout<proc_fdinfo>.stride
        let sockInfoSize = Int32(MemoryLayout<socket_fdinfo>.stride)
        let pathBufCapacity = Int(MAXPATHLEN) * 4

        // Single reusable scratch buffers to avoid heap churn across hundreds of PIDs
        var fdBuffer = [UInt8](repeating: 0, count: 2048 * fdStride)
        var pathBuffer = [CChar](repeating: 0, count: pathBufCapacity)
        var addrBuffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))

        struct PortKey: Hashable {
            let pid: Int32
            let port: Int
            let address: String
        }

        var seen = Set<PortKey>()
        var results: [KernelListeningPort] = []

        for pid in pids where pid > 1 {
            var bytesReturned = fdBuffer.withUnsafeMutableBytes { buf in
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buf.baseAddress, Int32(buf.count))
            }
            if bytesReturned <= 0 { continue }

            // If buffer may have truncated the FD list, query exact size and grow scratch buffer
            if Int(bytesReturned) > fdBuffer.count - fdStride {
                let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
                if needed > Int32(fdBuffer.count) {
                    fdBuffer = [UInt8](repeating: 0, count: Int(needed) + 128 * fdStride)
                    bytesReturned = fdBuffer.withUnsafeMutableBytes { buf in
                        proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buf.baseAddress, Int32(buf.count))
                    }
                    if bytesReturned <= 0 { continue }
                }
            }

            let fdCount = Int(bytesReturned) / fdStride
            var cachedExecName: String?
            var cachedDisplayName: String?

            fdBuffer.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                let fdInfos = base.bindMemory(to: proc_fdinfo.self, capacity: fdCount)

                for i in 0..<fdCount {
                    let fdInfo = fdInfos[i]
                    guard fdInfo.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { continue }

                    var sockInfo = socket_fdinfo()
                    let ret = proc_pidfdinfo(pid, fdInfo.proc_fd, PROC_PIDFDSOCKETINFO, &sockInfo, sockInfoSize)
                    guard ret == sockInfoSize else { continue }

                    let psi = sockInfo.psi
                    guard psi.soi_kind == SOCKINFO_TCP else { continue }
                    guard psi.soi_family == AF_INET || psi.soi_family == AF_INET6 else { continue }

                    let tcpInfo = psi.soi_proto.pri_tcp
                    guard tcpInfo.tcpsi_state == TSI_S_LISTEN else { continue }

                    let insi = tcpInfo.tcpsi_ini
                    let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: insi.insi_lport)))
                    guard port > 0 else { continue }

                    let bindAddr = formatBindAddress(insi: insi, family: psi.soi_family, addrBuffer: &addrBuffer)
                    let key = PortKey(pid: pid, port: port, address: bindAddr)
                    guard seen.insert(key).inserted else { continue }

                    // Lazily resolve process names only for PIDs that actually have listening sockets
                    if cachedExecName == nil {
                        let (exec, display) = resolvePortProcessNames(
                            pid: pid,
                            runningAppNames: appNameMap,
                            pathBuffer: &pathBuffer
                        )
                        cachedExecName = exec
                        cachedDisplayName = display
                    }

                    results.append(KernelListeningPort(
                        pid: pid,
                        port: port,
                        address: bindAddr,
                        executableName: cachedExecName ?? "",
                        processName: cachedDisplayName ?? cachedExecName ?? "PID \(pid)"
                    ))
                }
            }
        }

        return results
    }

    private static func formatBindAddress(
        insi: in_sockinfo,
        family: Int32,
        addrBuffer: inout [CChar]
    ) -> String {
        let isV4 = (insi.insi_vflag & UInt8(INI_IPV4)) != 0
        let isV6 = (insi.insi_vflag & UInt8(INI_IPV6)) != 0

        if isV4 || (!isV6 && family == AF_INET) {
            var addr4 = insi.insi_laddr.ina_46.i46a_addr4
            if inet_ntop(AF_INET, &addr4, &addrBuffer, socklen_t(INET_ADDRSTRLEN)) != nil {
                let ip = String(cString: addrBuffer)
                return ip == "0.0.0.0" ? "*" : ip
            }
            return "*"
        }

        if isV6 || family == AF_INET6 {
            var addr6 = insi.insi_laddr.ina_6
            if inet_ntop(AF_INET6, &addr6, &addrBuffer, socklen_t(INET6_ADDRSTRLEN)) != nil {
                let ip = String(cString: addrBuffer)
                if ip == "::" || ip == "::0" {
                    return "*"
                }
                return "[\(ip)]"
            }
            return "*"
        }

        return "*"
    }

    private static func resolvePortProcessNames(
        pid: Int32,
        runningAppNames: [Int32: String],
        pathBuffer: inout [CChar]
    ) -> (executableName: String, displayName: String) {
        var execName = ""
        let pathLen = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        if pathLen > 0 {
            let pathStr = String(cString: pathBuffer)
            if !pathStr.isEmpty {
                execName = lastPathComponentFast(pathStr)
            }
        }

        if execName.isEmpty {
            var bsdInfo = proc_bsdinfo()
            let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, bsdSize) == bsdSize {
                execName = fallbackName(from: bsdInfo)
            }
        }

        if let localized = runningAppNames[pid] {
            let clean = localized.precomposedStringWithCanonicalMapping
            return (execName.isEmpty ? clean : execName, clean)
        }

        let cleanExec = execName.precomposedStringWithCanonicalMapping
        return (cleanExec, cleanExec)
    }

    // MARK: - APFS Fast Bulk Directory Sizer (`getattrlistbulk`)

    /// Recursively computes exact allocated disk size for a directory (including `.app` bundles)
    /// or single file using APFS `getattrlistbulk(2)` with a single 32 KB reusable buffer.
    /// Never follows symlinks (`VLNK`) and never double-counts hardlinks (`linkCount > 1`).
    /// Falls back cleanly to `lstat` (for files/symlinks) or POSIX `readdir`+`fstatat` (`ENOTSUP`).
    static func fastDirectorySize(atPath path: String) -> UInt64 {
        guard !path.isEmpty else { return 0 }

        let rootFD = path.withCString { cPath in
            open(cPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        }

        if rootFD < 0 {
            // Single file, symlink, or unreadable path -> lstat fallback
            var st = stat()
            let res = path.withCString { cPath in lstat(cPath, &st) }
            guard res == 0 else { return 0 }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFLNK {
                return UInt64(max(0, st.st_size))
            }
            if mode == S_IFREG {
                return st.st_blocks > 0 ? UInt64(st.st_blocks) * 512 : UInt64(max(0, st.st_size))
            }
            return 0
        }

        let bufSize = 32 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 8)
        defer { buffer.deallocate() }

        var attrList = attrlist()
        attrList.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attrList.commonattr = attrgroup_t(
            UInt32(ATTR_CMN_RETURNED_ATTRS)
                | UInt32(ATTR_CMN_ERROR)
                | UInt32(ATTR_CMN_NAME)
                | UInt32(ATTR_CMN_OBJTYPE)
                | UInt32(ATTR_CMN_FILEID)
        )
        attrList.fileattr = attrgroup_t(
            UInt32(ATTR_FILE_LINKCOUNT)
                | UInt32(ATTR_FILE_TOTALSIZE)
                | UInt32(ATTR_FILE_ALLOCSIZE)
        )

        var seenHardlinks = Set<UInt64>()
        var deepFallbackPaths: [String] = []
        // Reusable scratch arena for child directory C-string names across all recursion levels (zero per-dir heap allocs)
        var subdirArena = [UInt8]()
        subdirArena.reserveCapacity(8192)
        var subdirOffsets = [Int]()
        subdirOffsets.reserveCapacity(256)

        var total = scanDirectoryFD(
            fd: rootFD,
            depth: 0,
            attrList: &attrList,
            buffer: buffer,
            bufSize: bufSize,
            seenHardlinks: &seenHardlinks,
            subdirArena: &subdirArena,
            subdirOffsets: &subdirOffsets,
            deepFallbackPaths: &deepFallbackPaths
        )
        close(rootFD)

        // Drain any ultra-deep subdirectories (> 64 levels) iteratively with at most 1 open FD
        while let nextPath = deepFallbackPaths.popLast() {
            let subFD = nextPath.withCString { cPath in
                open(cPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            }
            guard subFD >= 0 else { continue }
            total &+= scanDirectoryFD(
                fd: subFD,
                depth: maxOpenAtDepth,
                attrList: &attrList,
                buffer: buffer,
                bufSize: bufSize,
                seenHardlinks: &seenHardlinks,
                subdirArena: &subdirArena,
                subdirOffsets: &subdirOffsets,
                deepFallbackPaths: &deepFallbackPaths
            )
            close(subFD)
        }

        return total
    }

    private static let maxOpenAtDepth = 64

    private static func pathFromFD(_ fd: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buf) == 0 else { return nil }
        let path = String(cString: buf)
        return path.isEmpty ? nil : path
    }

    private static func scanDirectoryFD(
        fd: Int32,
        depth: Int,
        attrList: inout attrlist,
        buffer: UnsafeMutableRawPointer,
        bufSize: Int,
        seenHardlinks: inout Set<UInt64>,
        subdirArena: inout [UInt8],
        subdirOffsets: inout [Int],
        deepFallbackPaths: inout [String]
    ) -> UInt64 {
        var total: UInt64 = 0
        let arenaMark = subdirArena.count
        let offsetMark = subdirOffsets.count
        defer {
            subdirArena.removeSubrange(arenaMark..<subdirArena.count)
            subdirOffsets.removeSubrange(offsetMark..<subdirOffsets.count)
        }

        let vregType = fsobj_type_t(VREG.rawValue)
        let vdirType = fsobj_type_t(VDIR.rawValue)

        let cmnErrorBit = UInt32(ATTR_CMN_ERROR)
        let cmnNameBit = UInt32(ATTR_CMN_NAME)
        let cmnObjTypeBit = UInt32(ATTR_CMN_OBJTYPE)
        let cmnFileIDBit = UInt32(ATTR_CMN_FILEID)
        let fileLinkCountBit = UInt32(ATTR_FILE_LINKCOUNT)
        let fileTotalSizeBit = UInt32(ATTR_FILE_TOTALSIZE)
        let fileAllocSizeBit = UInt32(ATTR_FILE_ALLOCSIZE)

        while true {
            let count = getattrlistbulk(fd, &attrList, buffer, bufSize, 0)
            if count == 0 {
                break
            }
            if count < 0 {
                let err = errno
                if err == ENOTSUP || err == EINVAL {
                    // Non-APFS / virtual filesystem fallback (POSIX readdir + fstatat)
                    return scanDirectoryPOSIXFallback(
                        fd: fd,
                        depth: depth,
                        seenHardlinks: &seenHardlinks,
                        deepFallbackPaths: &deepFallbackPaths
                    )
                }
                break
            }

            var entryPtr = UnsafeRawPointer(buffer)
            let bufEnd = entryPtr.advanced(by: bufSize)

            for _ in 0..<count {
                guard entryPtr.advanced(by: MemoryLayout<UInt32>.size) <= bufEnd else { break }
                let entryLength = entryPtr.loadUnaligned(as: UInt32.self)
                guard entryLength >= UInt32(MemoryLayout<UInt32>.size + MemoryLayout<attribute_set_t>.size) else { break }
                let nextEntryPtr = entryPtr.advanced(by: Int(entryLength))
                guard nextEntryPtr <= bufEnd else { break }

                var fieldPtr = entryPtr.advanced(by: MemoryLayout<UInt32>.size)
                let returned = fieldPtr.loadUnaligned(as: attribute_set_t.self)
                fieldPtr = fieldPtr.advanced(by: MemoryLayout<attribute_set_t>.size)

                // ATTR_CMN_ERROR is always packed immediately after ATTR_CMN_RETURNED_ATTRS
                var entryError: UInt32 = 0
                if (returned.commonattr & cmnErrorBit) != 0 {
                    entryError = fieldPtr.loadUnaligned(as: UInt32.self)
                    fieldPtr = fieldPtr.advanced(by: MemoryLayout<UInt32>.size)
                }

                // ATTR_CMN_NAME (0x00000001)
                var namePtr: UnsafeRawPointer?
                var nameLen: Int = 0
                if (returned.commonattr & cmnNameBit) != 0 {
                    let refBase = fieldPtr
                    let nameRef = fieldPtr.loadUnaligned(as: attrreference_t.self)
                    fieldPtr = fieldPtr.advanced(by: MemoryLayout<attrreference_t>.size)
                    let dataPtr = refBase.advanced(by: Int(nameRef.attr_dataoffset))
                    let dataLen = Int(nameRef.attr_length)
                    if dataPtr >= entryPtr && dataPtr.advanced(by: dataLen) <= nextEntryPtr {
                        namePtr = dataPtr
                        nameLen = dataLen
                    }
                }

                if entryError != 0 {
                    entryPtr = nextEntryPtr
                    continue
                }

                // ATTR_CMN_OBJTYPE (0x00000008)
                var objType: fsobj_type_t = 0
                if (returned.commonattr & cmnObjTypeBit) != 0 {
                    objType = fieldPtr.loadUnaligned(as: fsobj_type_t.self)
                    fieldPtr = fieldPtr.advanced(by: MemoryLayout<fsobj_type_t>.size)
                }

                // ATTR_CMN_FILEID (0x02000000)
                var fileID: UInt64 = 0
                if (returned.commonattr & cmnFileIDBit) != 0 {
                    fileID = fieldPtr.loadUnaligned(as: UInt64.self)
                    fieldPtr = fieldPtr.advanced(by: MemoryLayout<UInt64>.size)
                }

                if objType == vregType {
                    // File attributes in ascending bit order: LINKCOUNT -> TOTALSIZE -> ALLOCSIZE
                    var linkCount: UInt32 = 1
                    if (returned.fileattr & fileLinkCountBit) != 0 {
                        linkCount = fieldPtr.loadUnaligned(as: UInt32.self)
                        fieldPtr = fieldPtr.advanced(by: MemoryLayout<UInt32>.size)
                    }

                    var totalSize: Int64 = 0
                    var hasTotalSize = false
                    if (returned.fileattr & fileTotalSizeBit) != 0 {
                        totalSize = fieldPtr.loadUnaligned(as: Int64.self)
                        hasTotalSize = true
                        fieldPtr = fieldPtr.advanced(by: MemoryLayout<Int64>.size)
                    }

                    var allocSize: Int64 = 0
                    var hasAllocSize = false
                    if (returned.fileattr & fileAllocSizeBit) != 0 {
                        allocSize = fieldPtr.loadUnaligned(as: Int64.self)
                        hasAllocSize = true
                    }

                    // Deduplicate hardlinks without allocating Set entries for normal single-link files
                    if linkCount > 1 && fileID != 0 {
                        if !seenHardlinks.insert(fileID).inserted {
                            entryPtr = nextEntryPtr
                            continue
                        }
                    }

                    if hasAllocSize && allocSize >= 0 {
                        total &+= UInt64(allocSize)
                    } else if hasTotalSize && totalSize > 0 {
                        total &+= UInt64(totalSize)
                    }
                } else if objType == vdirType, let nPtr = namePtr, nameLen > 0 {
                    // Guard against "." and ".." defensively
                    let bytes = UnsafeBufferPointer(
                        start: nPtr.assumingMemoryBound(to: UInt8.self),
                        count: nameLen
                    )
                    // Trim trailing NULs to find exact C-string length
                    var actualLen = nameLen
                    while actualLen > 0 && bytes[actualLen - 1] == 0 {
                        actualLen -= 1
                    }
                    let isDot = (actualLen == 1 && bytes[0] == 0x2E)
                    let isDotDot = (actualLen == 2 && bytes[0] == 0x2E && bytes[1] == 0x2E)
                    if actualLen > 0 && !isDot && !isDotDot {
                        subdirOffsets.append(subdirArena.count)
                        subdirArena.append(contentsOf: bytes[0..<actualLen])
                        subdirArena.append(0)
                    }
                }
                // VLNK and special files (VSOCK, VFIFO, etc.) are intentionally skipped!

                entryPtr = nextEntryPtr
            }
        }

        // Now `buffer` is completely free and can be safely reused by every recursive call!
        let endOffsets = subdirOffsets.count
        if endOffsets > offsetMark {
            let lazyBasePath: String? = (depth >= maxOpenAtDepth) ? pathFromFD(fd) : nil
            for idx in offsetMark..<endOffsets {
                let offset = subdirOffsets[idx]
                if depth < maxOpenAtDepth {
                    let childFD: Int32 = subdirArena.withUnsafeBufferPointer { bytesBuf in
                        guard let base = bytesBuf.baseAddress else { return -1 }
                        let cNamePtr = UnsafeRawPointer(base.advanced(by: offset)).assumingMemoryBound(to: CChar.self)
                        return openat(fd, cNamePtr, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                    }
                    if childFD >= 0 {
                        total &+= scanDirectoryFD(
                            fd: childFD,
                            depth: depth + 1,
                            attrList: &attrList,
                            buffer: buffer,
                            bufSize: bufSize,
                            seenHardlinks: &seenHardlinks,
                            subdirArena: &subdirArena,
                            subdirOffsets: &subdirOffsets,
                            deepFallbackPaths: &deepFallbackPaths
                        )
                        close(childFD)
                    }
                } else if let basePath = lazyBasePath {
                    let childName: String = subdirArena.withUnsafeBufferPointer { bytesBuf in
                        guard let base = bytesBuf.baseAddress else { return "" }
                        let cNamePtr = UnsafeRawPointer(base.advanced(by: offset)).assumingMemoryBound(to: CChar.self)
                        return String(cString: cNamePtr)
                    }
                    if !childName.isEmpty {
                        deepFallbackPaths.append("\(basePath)/\(childName)")
                    }
                }
            }
        }

        return total
    }

    private static func scanDirectoryPOSIXFallback(
        fd: Int32,
        depth: Int,
        seenHardlinks: inout Set<UInt64>,
        deepFallbackPaths: inout [String]
    ) -> UInt64 {
        let dupFD = dup(fd)
        guard dupFD >= 0 else { return 0 }
        guard let dir = fdopendir(dupFD) else {
            close(dupFD)
            return 0
        }
        defer { closedir(dir) }

        var total: UInt64 = 0
        var subdirs: [String] = []

        while let ent = readdir(dir) {
            let name = withUnsafePointer(to: &ent.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }

            var st = stat()
            guard name.withCString({ fstatat(fd, $0, &st, AT_SYMLINK_NOFOLLOW) }) == 0 else { continue }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFREG {
                if st.st_nlink > 1 && st.st_ino != 0 {
                    if !seenHardlinks.insert(st.st_ino).inserted { continue }
                }
                total &+= st.st_blocks > 0 ? UInt64(st.st_blocks) * 512 : UInt64(max(0, st.st_size))
            } else if mode == S_IFDIR {
                subdirs.append(name)
            }
        }

        let lazyBasePath: String? = (depth >= maxOpenAtDepth) ? pathFromFD(fd) : nil
        for child in subdirs {
            if depth < maxOpenAtDepth {
                let childFD = child.withCString { openat(fd, $0, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW) }
                if childFD >= 0 {
                    total &+= scanDirectoryPOSIXFallback(
                        fd: childFD,
                        depth: depth + 1,
                        seenHardlinks: &seenHardlinks,
                        deepFallbackPaths: &deepFallbackPaths
                    )
                    close(childFD)
                }
            } else if let basePath = lazyBasePath {
                deepFallbackPaths.append("\(basePath)/\(child)")
            }
        }

        return total
    }

    // MARK: - Low-Level String Utilities

    @inline(__always)
    private static func lastPathComponentFast(_ path: String) -> String {
        if let idx = path.lastIndex(of: "/") {
            let next = path.index(after: idx)
            if next < path.endIndex {
                return String(path[next...])
            }
        }
        return path
    }

    private static func fallbackName(from pbsd: proc_bsdinfo) -> String {
        let name = cStringFromTuple(pbsd.pbi_name)
        if !name.isEmpty { return name }
        return cStringFromTuple(pbsd.pbi_comm)
    }

    private static func cStringFromTuple<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var len = 0
            while len < bytes.count && bytes[len] != 0 {
                len += 1
            }
            guard len > 0 else { return "" }
            return String(decoding: bytes[0..<len], as: UTF8.self)
        }
    }
}
