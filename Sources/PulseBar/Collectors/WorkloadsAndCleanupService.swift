import Foundation
import AppKit

final class WorkloadsAndCleanupService {
    private let protectedExactNames: Set<String> = [
        "kernel_task", "launchd", "WindowServer", "loginwindow",
        "PulseBar", "SystemUIServer", "Dock", "Finder", "ControlCenter",
        "mds", "mds_stores", "logd", "runningboardd", "opendirectoryd", "notifyd"
    ]

    // MARK: - Top Processes

    func fetchProcesses() -> [ProcessEntry] {
        guard let output = runSubprocess("/bin/ps", arguments: ["-axo", "pid,%cpu,rss,comm"], timeout: 3.0) else {
            return []
        }

        let myPID = ProcessInfo.processInfo.processIdentifier
        let runningAppNames = buildRunningAppNameMap()
        var bundleExecutableCache: [String: String?] = [:]
        var entries: [ProcessEntry] = []
        let lines = output.split(separator: "\n").dropFirst()

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count == 4,
                  let pid = Int32(parts[0]),
                  let cpu = Double(parts[1]),
                  let rssKB = UInt64(parts[2]) else { continue }

            let commPath = String(parts[3])
            let resolvedPath = resolvedExecutablePath(for: pid) ?? commPath
            let rawExecName = (resolvedPath as NSString).lastPathComponent
            let displayName = resolveDisplayName(
                pid: pid,
                resolvedPath: resolvedPath,
                runningAppNames: runningAppNames,
                bundleExecutableCache: &bundleExecutableCache
            )
            // Use exact Activity Monitor phys_footprint when permitted, fallback to RSS for root daemons
            let memBytes = processPhysicalFootprint(pid: pid) ?? (rssKB * 1024)
            let isProtected = pid == myPID ||
                pid <= 1 ||
                protectedExactNames.contains(displayName) ||
                protectedExactNames.contains(rawExecName) ||
                resolvedPath.hasPrefix("/System/") ||
                resolvedPath.hasPrefix("/usr/libexec/") ||
                resolvedPath.hasPrefix("/usr/sbin/") ||
                resolvedPath.hasPrefix("/sbin/")

            entries.append(ProcessEntry(
                id: pid,
                name: displayName,
                path: resolvedPath,
                cpuPercent: cpu,
                rssBytes: memBytes,
                isProtected: isProtected
            ))
        }

        return entries
    }

    private func resolvedExecutablePath(for pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard len > 0 else { return nil }
        let path = String(cString: buffer)
        return path.isEmpty ? nil : path
    }

    private func buildRunningAppNameMap() -> [Int32: String] {
        var map: [Int32: String] = [:]
        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            guard pid > 0 else { continue }
            if let name = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                map[pid] = name
            }
        }
        return map
    }

    private func resolveDisplayName(
        pid: Int32,
        resolvedPath: String,
        runningAppNames: [Int32: String],
        bundleExecutableCache: inout [String: String?]
    ) -> String {
        if let localized = runningAppNames[pid] {
            return localized.precomposedStringWithCanonicalMapping
        }
        return cleanProcessName(from: resolvedPath, bundleExecutableCache: &bundleExecutableCache)
            .precomposedStringWithCanonicalMapping
    }

    private func processPhysicalFootprint(pid: Int32) -> UInt64? {
        var rinfo = rusage_info_v4()
        let res = withUnsafeMutablePointer(to: &rinfo) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rptr in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rptr)
            }
        }
        return (res == 0 && rinfo.ri_phys_footprint > 0) ? rinfo.ri_phys_footprint : nil
    }

    func terminateProcess(pid: Int32, force: Bool = false) -> Bool {
        if let app = NSRunningApplication(processIdentifier: pid) {
            return force ? app.forceTerminate() : app.terminate()
        }
        let sig: Int32 = force ? SIGKILL : SIGTERM
        return kill(pid, sig) == 0
    }

    private func cleanProcessName(from path: String, bundleExecutableCache: inout [String: String?]) -> String {
        let last = (path as NSString).lastPathComponent
        let marker = ".app/Contents/MacOS/"
        if let range = path.range(of: marker) {
            let prefix = String(path[..<range.lowerBound])
            let execName = String(path[range.upperBound...])
            // Map to localized .app display name ONLY for direct main .app executables;
            // keep clean UTF-8 executable name for nested Helper/XPC/PlugIn sub-processes and sidecars.
            if !prefix.contains(".app/"),
               !execName.contains("/"),
               !execName.isEmpty,
               !execName.contains("Helper"),
               !execName.contains("XPC") {
                let appBundlePath = prefix + ".app"
                let mainExec: String?
                if let cached = bundleExecutableCache[appBundlePath] {
                    mainExec = cached
                } else {
                    let loaded = Bundle(path: appBundlePath)?.object(forInfoDictionaryKey: "CFBundleExecutable") as? String
                    bundleExecutableCache[appBundlePath] = loaded
                    mainExec = loaded
                }
                if mainExec == execName {
                    let display = FileManager.default.displayName(atPath: appBundlePath)
                    let stripped = display.hasSuffix(".app") ? String(display.dropLast(4)) : display
                    if !stripped.isEmpty {
                        return stripped
                    }
                    let appName = (prefix as NSString).lastPathComponent
                    if !appName.isEmpty {
                        return appName
                    }
                }
            }
        }
        return last.isEmpty ? path : last
    }

    // MARK: - Ollama API

    private struct OllamaPSResponse: Decodable {
        struct Model: Decodable {
            struct Details: Decodable {
                let parameter_size: String?
                let quantization_level: String?
            }
            let name: String
            let size: UInt64?
            let size_vram: UInt64?
            let context_length: Int?
            let details: Details?
        }
        let models: [Model]?
    }

    func fetchOllamaStatus() async -> (isReachable: Bool, models: [OllamaModelEntry]) {
        guard let url = URL(string: "http://127.0.0.1:11434/api/ps") else { return (false, []) }
        var req = URLRequest(url: url, timeoutInterval: 1.5)
        req.httpMethod = "GET"

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return (false, []) }
            let decoded = try JSONDecoder().decode(OllamaPSResponse.self, from: data)
            let models = (decoded.models ?? []).map { m in
                OllamaModelEntry(
                    name: m.name,
                    sizeBytes: m.size ?? 0,
                    vramBytes: m.size_vram ?? m.size ?? 0,
                    parameterSize: m.details?.parameter_size ?? "",
                    quantization: m.details?.quantization_level ?? "",
                    contextLength: m.context_length ?? 0
                )
            }
            return (true, models)
        } catch {
            return (false, [])
        }
    }

    func unloadOllamaModel(name: String) async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:11434/api/generate") else { return false }
        var req = URLRequest(url: url, timeoutInterval: 5.0)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = ["model": name, "keep_alive": 0]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    // MARK: - Docker Containers

    private func resolveDockerPath() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "/usr/local/bin/docker",
            "/opt/homebrew/bin/docker",
            "/Applications/Docker.app/Contents/Resources/bin/docker",
            "/Applications/OrbStack.app/Contents/MacOS/xbin/docker",
            "\(home)/.orbstack/bin/docker",
            "\(home)/.rd/bin/docker",
            "/Applications/Rancher Desktop.app/Contents/Resources/resources/darwin/bin/docker"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func fetchDockerContainers() -> [DockerContainerEntry] {
        guard let dockerPath = resolveDockerPath() else { return [] }
        guard let output = runSubprocess(
            dockerPath,
            arguments: ["ps", "-a", "--format", "{{.ID}}\t{{.Names}}\t{{.Image}}\t{{.Status}}\t{{.State}}"],
            timeout: 2.5
        ) else {
            return []
        }

        var result: [DockerContainerEntry] = []
        for line in output.split(separator: "\n") {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 5 else { continue }
            result.append(DockerContainerEntry(
                id: cols[0],
                name: cols[1],
                image: cols[2],
                status: cols[3],
                isRunning: cols[4].lowercased() == "running"
            ))
        }
        return result.sorted { $0.isRunning && !$1.isRunning }
    }

    func dockerContainerAction(id: String, action: String) -> Bool {
        guard let dockerPath = resolveDockerPath() else { return false }
        return runSubprocess(dockerPath, arguments: [action, id], timeout: 10.0) != nil
    }

    // MARK: - Local Listening Ports (On-Demand Dev Port Monitor, Zero Idle Overhead)

    func fetchListeningPorts() -> [ListeningPortEntry] {
        guard let output = runSubprocess("/usr/sbin/lsof", arguments: ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pcn"], timeout: 2.5) else {
            return []
        }

        let devPriorityPorts: Set<Int> = [
            3000, 3001, 4000, 4200, 5000, 5173, 5174, 5432, 6379,
            7860, 8000, 8080, 8081, 8888, 9000, 9090, 11434, 27017
        ]

        let runningAppNames = buildRunningAppNameMap()
        var currentPID: Int32 = 0
        var currentCmd: String = ""
        var seen = Set<String>()
        var results: [ListeningPortEntry] = []

        for rawLine in output.split(separator: "\n") {
            guard let first = rawLine.first else { continue }
            let val = String(rawLine.dropFirst())
            switch first {
            case "p":
                currentPID = Int32(val) ?? 0
            case "c":
                currentCmd = val.replacingOccurrences(of: "\\x20", with: " ")
            case "n":
                // Examples: "*:3000", "127.0.0.1:11434", "[::1]:5173"
                guard let colonIdx = val.lastIndex(of: ":") else { continue }
                let portStr = String(val[val.index(after: colonIdx)...])
                guard let port = Int(portStr), port > 0, currentPID > 1 else { continue }
                let addr = String(val[..<colonIdx])
                let key = "\(currentPID)-\(port)"
                guard !seen.contains(key) else { continue }
                seen.insert(key)

                // Skip internal Apple system daemons
                let lower = currentCmd.lowercased()
                if lower == "controlce" || lower == "rapportd" || lower == "airplayxp" || lower == "mDNSResponder".lowercased() {
                    continue
                }

                let resolvedName: String
                if let appName = runningAppNames[currentPID] {
                    resolvedName = appName.precomposedStringWithCanonicalMapping
                } else if let execPath = resolvedExecutablePath(for: currentPID) {
                    let execLast = (execPath as NSString).lastPathComponent
                    resolvedName = execLast.isEmpty ? currentCmd : execLast.precomposedStringWithCanonicalMapping
                } else {
                    resolvedName = currentCmd
                }

                let isDev = devPriorityPorts.contains(port) || (port >= 3000 && port <= 12000)
                results.append(ListeningPortEntry(
                    port: port,
                    pid: currentPID,
                    processName: resolvedName,
                    address: addr == "*" ? "0.0.0.0" : addr,
                    isDevPort: isDev
                ))
            default:
                break
            }
        }

        return results.sorted { lhs, rhs in
            if lhs.isDevPort != rhs.isDevPort { return lhs.isDevPort }
            return lhs.port < rhs.port
        }
    }

    func flushDNSCache() -> Bool {
        runSubprocess("/usr/bin/dscacheutil", arguments: ["-flushcache"], timeout: 3.0) != nil
    }

    // MARK: - Cleanup Scanner & Safe Cleaner

    func scanCleanupTargets() -> [CleanupTarget] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let fm = FileManager.default
        var targets: [CleanupTarget] = []

        // Detect Trash macOS TCC / Full Disk Access cleanly
        let trashPath = "\(home)/.Trash"
        var trashNeedsFDA = false
        var trashSize: UInt64 = 0
        do {
            _ = try fm.contentsOfDirectory(atPath: trashPath)
            trashSize = directorySize(atPath: trashPath)
        } catch {
            trashNeedsFDA = true
        }
        let trashTarget = CleanupTarget(
            id: "trash",
            title: "系统废纸篓",
            subtitle: trashNeedsFDA ? "点右侧在访达快速清空，或授权后直接扫描大小" : "清空 ~/.Trash 中已删除文件",
            icon: "trash",
            paths: [trashPath],
            sizeBytes: trashSize,
            category: .trash,
            requiresFullDiskAccess: trashNeedsFDA
        )

        // When FDA is granted, keep Trash at top as before; otherwise put zero-auth targets first
        if !trashNeedsFDA {
            targets.append(trashTarget)
        }

        // Third-party User App Caches (skip com.apple.* & critical system caches)
        let cachesRoot = "\(home)/Library/Caches"
        let safeCachePaths = safeThirdPartyCachePaths(in: cachesRoot)
        let safeCacheSize = safeCachePaths.reduce(UInt64(0)) { $0 + directorySize(atPath: $1) }
        targets.append(CleanupTarget(
            id: "app_caches",
            title: "第三方应用缓存",
            subtitle: "跳过 Apple 系统缓存，安全清理应用临时缓存",
            icon: "internaldrive",
            paths: safeCachePaths,
            sizeBytes: safeCacheSize,
            category: .cache
        ))

        // Developer & Package Manager Caches
        let devCandidates = [
            "\(home)/Library/Caches/Homebrew",
            "\(home)/Library/Caches/pip",
            "\(home)/Library/Caches/uv",
            "\(home)/.npm/_cacache",
            "\(home)/Library/Caches/org.swift.swiftpm",
            "\(home)/Library/Developer/Xcode/DerivedData"
        ].filter { fm.fileExists(atPath: $0) }
        let devSize = devCandidates.reduce(UInt64(0)) { $0 + directorySize(atPath: $1) }
        targets.append(CleanupTarget(
            id: "dev_caches",
            title: "开发与包管理缓存",
            subtitle: "Homebrew / pip / npm / SwiftPM / DerivedData",
            icon: "hammer",
            paths: devCandidates,
            sizeBytes: devSize,
            category: .devCache
        ))

        // User Logs
        var logPaths: [String] = []
        let userLogs = "\(home)/Library/Logs"
        if fm.fileExists(atPath: userLogs) {
            logPaths.append(userLogs)
        }
        let logSize = logPaths.reduce(UInt64(0)) { $0 + directorySize(atPath: $1) }
        targets.append(CleanupTarget(
            id: "user_logs",
            title: "应用与服务日志",
            subtitle: "清理 ~/Library/Logs 中的应用与后台累积日志",
            icon: "doc.text",
            paths: logPaths,
            sizeBytes: logSize,
            category: .log
        ))

        if trashNeedsFDA {
            targets.append(trashTarget)
        }

        return targets
    }

    func cleanTarget(_ target: CleanupTarget) -> UInt64 {
        let fm = FileManager.default
        var freed: UInt64 = 0

        for path in target.paths {
            guard !isProtectedRuntimeFile(path) else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir) else { continue }

            if target.category == .log && !isDir.boolValue {
                // Safely truncate active log files so running daemons keep writing smoothly
                let before = fileSize(atPath: path)
                if truncate(path, 0) == 0 {
                    freed += before
                }
                continue
            }

            if isDir.boolValue {
                // Clean contents inside folder while keeping folder itself and preserving .sock/.pid/.lock files
                if let children = try? fm.contentsOfDirectory(atPath: path) {
                    for child in children {
                        let childPath = (path as NSString).appendingPathComponent(child)
                        freed += removeSafelyPreservingRuntimeFiles(atPath: childPath)
                    }
                }
            } else {
                let sz = fileSize(atPath: path)
                if (try? fm.removeItem(atPath: path)) != nil {
                    freed += sz
                }
            }
        }

        return freed
    }

    private func isProtectedRuntimeFile(_ path: String) -> Bool {
        let lower = (path as NSString).lastPathComponent.lowercased()
        if lower.hasSuffix(".sock") || lower.hasSuffix(".pid") || lower.hasSuffix(".lock") {
            return true
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
           let type = attrs[.type] as? FileAttributeType,
           type == .typeSocket {
            return true
        }
        return false
    }

    private func containsProtectedRuntimeFile(atPath dirPath: String) -> Bool {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(atPath: dirPath) else { return false }
        while let rel = enumerator.nextObject() as? String {
            let full = (dirPath as NSString).appendingPathComponent(rel)
            if isProtectedRuntimeFile(full) {
                return true
            }
        }
        return false
    }

    private func removeSafelyPreservingRuntimeFiles(atPath path: String) -> UInt64 {
        guard !isProtectedRuntimeFile(path) else { return 0 }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return 0 }

        if isDir.boolValue {
            if containsProtectedRuntimeFile(atPath: path) {
                var freed: UInt64 = 0
                if let children = try? fm.contentsOfDirectory(atPath: path) {
                    for child in children {
                        let childPath = (path as NSString).appendingPathComponent(child)
                        freed += removeSafelyPreservingRuntimeFiles(atPath: childPath)
                    }
                }
                return freed
            } else {
                let sz = directorySize(atPath: path)
                if (try? fm.removeItem(atPath: path)) != nil {
                    return sz
                }
                return 0
            }
        } else {
            let sz = fileSize(atPath: path)
            if (try? fm.removeItem(atPath: path)) != nil {
                return sz
            }
            return 0
        }
    }

    private func safeThirdPartyCachePaths(in root: String) -> [String] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: root) else { return [] }
        let excludedPrefixes = [
            "com.apple.", "CloudKit", "FamilyCircle", "GeoServices",
            "Homebrew", "pip", "uv", "org.swift.swiftpm", "PulseBar"
        ]
        let excludedInfraSubstrings = [
            "docker", "orbstack", "utm", "qemu", "tailscale", "ollama",
            "homeassistant", "homebridge", "go2rtc", "frigate", "parallels", "vmware"
        ]
        return items.compactMap { name in
            if name.hasPrefix(".") { return nil }
            for prefix in excludedPrefixes where name.hasPrefix(prefix) || name == prefix {
                return nil
            }
            let lower = name.lowercased()
            for keyword in excludedInfraSubstrings where lower.contains(keyword) {
                return nil
            }
            return (root as NSString).appendingPathComponent(name)
        }
    }

    private func fileSize(atPath path: String) -> UInt64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? UInt64 else { return 0 }
        return size
    }

    private func directorySize(atPath path: String) -> UInt64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return fileSize(atPath: path)
        }
        guard let enumerator = fm.enumerator(
            at: URL(fileURLWithPath: path),
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey],
            options: [.skipsPackageDescendants]
        ) else { return 0 }

        var total: UInt64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            total += UInt64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }

    // MARK: - Background LaunchItems Auditor

    func scanLaunchItems() -> [BackgroundLaunchItem] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let uid = getuid()

        // Parse user/<uid>, gui/<uid>, and system disabled overrides (all work without sudo!)
        let userDisabled = parseDisabledLabels(
            from: runSubprocess("/bin/launchctl", arguments: ["print-disabled", "user/\(uid)"], timeout: 2.0) ?? ""
        ).union(
            parseDisabledLabels(
                from: runSubprocess("/bin/launchctl", arguments: ["print-disabled", "gui/\(uid)"], timeout: 2.0) ?? ""
            )
        )
        let systemDisabled = parseDisabledLabels(
            from: runSubprocess("/bin/launchctl", arguments: ["print-disabled", "system"], timeout: 2.0) ?? ""
        )

        let launchListOutput = runSubprocess("/bin/launchctl", arguments: ["list"], timeout: 2.0) ?? ""
        var runningLabels = Set<String>()
        for line in launchListOutput.split(separator: "\n") {
            let cols = line.split(separator: "\t")
            if cols.count >= 3, cols[0] != "-" {
                runningLabels.insert(String(cols[2]))
            }
        }

        let psOutput = runSubprocess("/bin/ps", arguments: ["-axo", "comm"], timeout: 2.0) ?? ""

        let locations: [(String, LaunchItemScope)] = [
            ("\(home)/Library/LaunchAgents", .userAgent),
            ("/Library/LaunchAgents", .globalAgent),
            ("/Library/LaunchDaemons", .globalDaemon)
        ]

        var items: [BackgroundLaunchItem] = []
        let fm = FileManager.default

        for (dir, scope) in locations {
            guard let files = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for file in files where file.hasSuffix(".plist") {
                let fullPath = (dir as NSString).appendingPathComponent(file)
                guard let data = fm.contents(atPath: fullPath),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                    continue
                }
                // Skip completely empty inert stub plists (e.g. Chrome migration empty <dict/> files that cannot run anything)
                let hasLaunchKeys = plist["Label"] != nil
                    || plist["Program"] != nil
                    || plist["ProgramArguments"] != nil
                    || plist["MachServices"] != nil
                    || plist["BundleProgram"] != nil
                guard !plist.isEmpty && hasLaunchKeys else { continue }

                let label = (plist["Label"] as? String) ?? file.replacingOccurrences(of: ".plist", with: "")
                let isThirdParty = !label.hasPrefix("com.apple.")
                guard isThirdParty else { continue }

                var prog = (plist["Program"] as? String) ?? ""
                if prog.isEmpty, let args = plist["ProgramArguments"] as? [String], let first = args.first {
                    prog = first
                }

                let domainDisabled = (scope == .globalDaemon) ? systemDisabled : userDisabled
                let isDisabled = domainDisabled.contains(label) || (plist["Disabled"] as? Bool == true)
                let isRunning: Bool = {
                    if isDisabled { return false }
                    if runningLabels.contains(label) { return true }
                    if !prog.isEmpty && psOutput.contains((prog as NSString).lastPathComponent) {
                        return true
                    }
                    return false
                }()

                let status: LaunchItemStatus = isDisabled ? .disabled : (isRunning ? .running : .idle)
                let (friendly, redundant, note) = classifyLaunchItem(label: label)

                items.append(BackgroundLaunchItem(
                    label: label,
                    displayName: friendly,
                    plistPath: fullPath,
                    scope: scope,
                    status: status,
                    isThirdParty: true,
                    isLikelyRedundant: redundant,
                    note: note
                ))
            }
        }

        return items.sorted { lhs, rhs in
            let lActionable = lhs.isLikelyRedundant && lhs.status != .disabled
            let rActionable = rhs.isLikelyRedundant && rhs.status != .disabled
            if lActionable != rActionable { return lActionable }
            if lhs.status == .running && rhs.status != .running { return true }
            if lhs.status != .running && rhs.status == .running { return false }
            if lhs.status != .disabled && rhs.status == .disabled { return true }
            if lhs.status == .disabled && rhs.status != .disabled { return false }
            return lhs.displayName < rhs.displayName
        }
    }

    private func parseDisabledLabels(from output: String) -> Set<String> {
        var result = Set<String>()
        for line in output.split(separator: "\n") where line.contains("=> disabled") {
            if let firstQuote = line.firstIndex(of: "\"") {
                let rest = line[line.index(after: firstQuote)...]
                if let endQuote = rest.firstIndex(of: "\"") {
                    result.insert(String(rest[..<endQuote]))
                }
            }
        }
        return result
    }

    func batchSudoDisableCommand(for items: [BackgroundLaunchItem]) -> String {
        items.map { sudoDisableCommand(for: $0) }.joined(separator: "\n")
    }

    func toggleUserLaunchItem(_ item: BackgroundLaunchItem) -> Bool {
        guard item.scope == .userAgent else { return false }
        let uid = getuid()
        if item.status == .disabled {
            _ = runSubprocess("/bin/launchctl", arguments: ["enable", "gui/\(uid)/\(item.label)"], timeout: 3.0)
            _ = runSubprocess("/bin/launchctl", arguments: ["bootstrap", "gui/\(uid)", item.plistPath], timeout: 3.0)
            return true
        } else {
            _ = runSubprocess("/bin/launchctl", arguments: ["bootout", "gui/\(uid)", item.plistPath], timeout: 3.0)
            _ = runSubprocess("/bin/launchctl", arguments: ["disable", "gui/\(uid)/\(item.label)"], timeout: 3.0)
            return true
        }
    }

    func sudoDisableCommand(for item: BackgroundLaunchItem) -> String {
        let domain = item.scope == .globalDaemon ? "system" : "gui/\(getuid())"
        return "sudo launchctl bootout \(domain) '\(item.plistPath)' 2>/dev/null; sudo launchctl disable \(domain)/\(item.label)"
    }

    /// Toggle a single system-level launch item via unified zero-prompt helper when installed,
    /// falling back to native macOS administrator elevation otherwise.
    func setSystemLaunchItemEnabled(_ item: BackgroundLaunchItem, enable: Bool) -> (ok: Bool, message: String) {
        guard item.scope == .globalAgent || item.scope == .globalDaemon else {
            return (false, "仅支持系统级启动项")
        }
        guard isValidSystemLaunchItem(item) else {
            return (false, "启动项路径校验未通过，已拒绝操作")
        }

        if PrivilegedHelperManager.isInstalledOnDisk() && isHelperCompatibleLabel(item.label) {
            let domain = (item.scope == .globalDaemon) ? "system" : "gui/\(getuid())"
            let action = enable ? "enable" : "disable"
            let res = PrivilegedHelperManager.runHelper(
                ["launchctl", action, domain, item.label, item.plistPath],
                timeout: 5.0
            )
            if res.ok {
                return (true, enable ? "已开启 \(item.displayName)" : "已关闭 \(item.displayName)")
            }
            let detail = res.stderr.isEmpty ? "退出码 \(res.exitCode)" : res.stderr
            return (false, "操作失败：\(detail)")
        }

        let cmd = systemLaunchctlCommand(for: item, enable: enable)
        let res = runAdminShellScript(cmd)
        if res.ok {
            return (true, enable ? "已开启 \(item.displayName)" : "已关闭 \(item.displayName)")
        }
        return (false, res.message)
    }

    /// Batch-disable multiple system-level launch items via unified zero-prompt helper when installed,
    /// falling back to a single native administrator prompt otherwise.
    func disableSystemLaunchItemsBatch(_ items: [BackgroundLaunchItem]) -> (ok: Bool, count: Int, message: String) {
        let validItems = items.filter {
            ($0.scope == .globalAgent || $0.scope == .globalDaemon) && isValidSystemLaunchItem($0)
        }
        guard !validItems.isEmpty else {
            return (false, 0, "没有可停用的系统级后台项")
        }

        if PrivilegedHelperManager.isInstalledOnDisk() {
            var succeeded = 0
            var fallbackItems: [BackgroundLaunchItem] = []
            var lastErr = ""
            let uid = getuid()

            for item in validItems {
                guard isHelperCompatibleLabel(item.label) else {
                    fallbackItems.append(item)
                    continue
                }
                let domain = (item.scope == .globalDaemon) ? "system" : "gui/\(uid)"
                let res = PrivilegedHelperManager.runHelper(
                    ["launchctl", "disable", domain, item.label, item.plistPath],
                    timeout: 5.0
                )
                if res.ok {
                    succeeded += 1
                } else {
                    lastErr = res.stderr.isEmpty ? "退出码 \(res.exitCode)" : res.stderr
                }
            }

            if !fallbackItems.isEmpty {
                let fallbackCmd = fallbackItems
                    .map { systemLaunchctlCommand(for: $0, enable: false) }
                    .joined(separator: "; ")
                let fallbackRes = runAdminShellScript(fallbackCmd)
                if fallbackRes.ok {
                    succeeded += fallbackItems.count
                } else if !fallbackRes.message.isEmpty {
                    lastErr = fallbackRes.message
                }
            }

            if succeeded > 0 {
                return (true, succeeded, "已停用 \(succeeded) 个系统级后台项")
            }
            return (false, 0, lastErr.isEmpty ? "停用系统级后台项失败" : "操作失败：\(lastErr)")
        }

        let combinedCmd = validItems
            .map { systemLaunchctlCommand(for: $0, enable: false) }
            .joined(separator: "; ")

        let res = runAdminShellScript(combinedCmd)
        if res.ok {
            return (true, validItems.count, "已停用 \(validItems.count) 个系统级后台项")
        }
        return (false, 0, res.message)
    }

    private func isHelperCompatibleLabel(_ label: String) -> Bool {
        label.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil
    }

    private func isValidSystemLaunchItem(_ item: BackgroundLaunchItem) -> Bool {
        let path = item.plistPath
        // Never touch Apple system launch items
        guard !path.hasPrefix("/System/Library/") else { return false }
        let parentDir = (path as NSString).deletingLastPathComponent
        guard parentDir == "/Library/LaunchAgents" || parentDir == "/Library/LaunchDaemons" else {
            return false
        }
        guard path.hasSuffix(".plist") else { return false }
        guard !path.contains("..") else { return false }

        let forbiddenChars = CharacterSet(charactersIn: "'\"`$\\\n\r;&|")
        guard path.rangeOfCharacter(from: forbiddenChars) == nil else { return false }

        // Ensure canonical path matches and exists on disk
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard standardized == path, FileManager.default.fileExists(atPath: path) else { return false }

        // Strictly validate launchd label before interpolating into shell command
        guard !item.label.isEmpty,
              !item.label.hasPrefix("com.apple."),
              !item.label.contains(".."),
              item.label.rangeOfCharacter(from: forbiddenChars) == nil else {
            return false
        }
        let allowedLabelChars = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-@+")
        guard item.label.unicodeScalars.allSatisfy({ allowedLabelChars.contains($0) }) else {
            return false
        }

        return true
    }

    private func systemLaunchctlCommand(for item: BackgroundLaunchItem, enable: Bool) -> String {
        let domain = (item.scope == .globalDaemon) ? "system" : "gui/\(getuid())"
        if enable {
            return "/bin/launchctl enable \(domain)/\(item.label) && (/bin/launchctl bootstrap \(domain) '\(item.plistPath)' 2>/dev/null || true)"
        } else {
            return "(/bin/launchctl bootout \(domain) '\(item.plistPath)' 2>/dev/null || true); /bin/launchctl disable \(domain)/\(item.label)"
        }
    }

    private func runAdminShellScript(_ shellCommand: String) -> (ok: Bool, message: String) {
        let escaped = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let exitSem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in exitSem.signal() }

        do {
            try proc.run()
        } catch {
            return (false, "无法调用系统管理员授权")
        }

        var errData = Data()
        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            _ = outPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        if exitSem.wait(timeout: .now() + 90.0) == .timedOut {
            if proc.isRunning { proc.terminate() }
            _ = exitSem.wait(timeout: .now() + 1.0)
            _ = readGroup.wait(timeout: .now() + 1.0)
            return (false, "管理员授权超时")
        }
        _ = readGroup.wait(timeout: .now() + 2.0)

        if proc.terminationStatus == 0 {
            return (true, "操作成功")
        }
        let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if errStr.contains("-128") || errStr.lowercased().contains("cancel") {
            return (false, "已取消管理员授权")
        }
        return (false, errStr.isEmpty ? "系统操作失败" : "操作失败：\(errStr)")
    }

    private func classifyLaunchItem(label: String) -> (name: String, redundant: Bool, note: String) {
        let l = label.lowercased()
        if l.contains("lemon") {
            return ("腾讯柠檬清理 (\(shortLabel(label)))", true, "常驻后台/清理守护进程，不常用建议禁用")
        }
        if l.contains("adobe") {
            return ("Adobe 后台更新 (\(shortLabel(label)))", true, "Adobe Acrobat 自动更新与特权助手")
        }
        if l.contains("google") || l.contains("keystone") {
            return ("Google 自动更新 (\(shortLabel(label)))", true, "Chrome 后台静默更新服务")
        }
        if l.contains("steam") {
            return ("Steam 清理助手", true, "Steam 后台自启清理工具")
        }
        if l.contains("docker") || l.contains("orbstack") {
            return ("容器服务助手 (\(shortLabel(label)))", false, "Docker / OrbStack 网络与 Socket 依赖")
        }
        if l.contains("aldente") {
            return ("AlDente 电池助手", false, "电池充电上限控制（80% 保护依赖）")
        }
        if l.contains("clash") {
            return ("ClashX 代理助手", false, "系统代理配置辅助进程")
        }
        return (shortLabel(label), false, label)
    }

    private func shortLabel(_ label: String) -> String {
        let parts = label.split(separator: ".")
        if parts.count >= 2 {
            return parts.suffix(2).joined(separator: ".")
        }
        return label
    }

    // MARK: - Subprocess Helper (Deadlock-Free Concurrent Pipe Drain + DispatchSemaphore Timeout)

    private func runSubprocess(_ executable: String, arguments: [String], timeout: TimeInterval) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "LC_ALL")
        env["LANG"] = "en_US.UTF-8"
        env["LC_CTYPE"] = "UTF-8"
        env["LC_NUMERIC"] = "C"
        proc.environment = env

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice

        let exitSemaphore = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in
            exitSemaphore.signal()
        }

        do {
            try proc.run()
        } catch {
            return nil
        }

        // Drain stdout concurrently BEFORE waiting for exit so >64 KB outputs (e.g. `ps`) never deadlock
        var outputData = Data()
        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            outputData = pipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        let waitResult = exitSemaphore.wait(timeout: .now() + timeout)
        if waitResult == .timedOut {
            if proc.isRunning {
                proc.terminate()
            }
            _ = exitSemaphore.wait(timeout: .now() + 0.5)
            _ = readGroup.wait(timeout: .now() + 0.5)
            return nil
        }

        _ = readGroup.wait(timeout: .now() + 2.0)
        return String(data: outputData, encoding: .utf8)
    }
}
