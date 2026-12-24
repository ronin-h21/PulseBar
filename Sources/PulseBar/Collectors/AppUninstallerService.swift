import Foundation
import AppKit

// MARK: - Models

struct InstalledAppEntry: Identifiable, Hashable, Sendable {
    var id: String { appPath }
    let name: String
    let bundleID: String
    let version: String
    let appPath: String
    let appSizeBytes: UInt64
}

struct AppLeftoverItem: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String
    let category: String
    let sizeBytes: UInt64
    var isSelected: Bool = true
}

// MARK: - App Uninstaller Service

final class AppUninstallerService: Sendable {
    private static let selfBundleID = "com.pulsebar.app"

    private static let safeLibraryRoots: [(subpath: String, category: String)] = [
        ("Application Support", "应用数据"),
        ("Caches", "缓存"),
        ("Preferences", "偏好设置"),
        ("Logs", "日志"),
        ("Containers", "容器数据"),
        ("Saved Application State", "缓存"),
        ("HTTPStorages", "缓存"),
        ("WebKit", "缓存"),
        ("Group Containers", "容器数据")
    ]

    private static let genericAppNames: Set<String> = [
        "app", "apps", "helper", "mac", "macos", "apple", "system", "data",
        "cache", "caches", "logs", "temp", "test", "demo", "tool", "tools",
        "util", "utils", "utility", "client", "server", "agent", "daemon",
        "service", "services", "sync", "cloud", "drive", "mail", "music",
        "notes", "photos", "videos", "books", "store", "home", "work",
        "code", "docs", "files", "chat", "meet", "play", "game", "games",
        "studio", "viewer", "player", "editor", "reader", "writer", "finder",
        "launch", "launcher", "update", "updater", "installer", "uninstaller",
        "manager", "monitor", "cleaner", "desktop", "mobile", "pro", "lite",
        "plus", "free", "beta", "alpha", "preview", "default", "common",
        "shared", "public", "private", "local", "global", "user", "users",
        "core", "base", "main", "pulsebar"
    ]

    private static let protectedLibraryEntryNames: Set<String> = [
        "apple", "cloudkit", "familycircle", "geoservices", "mobilesync",
        "syncservices", "crashreporter", "diagnosticreports", "dock",
        "finder", "spotlight", "webkit", "pulsebar", "com.pulsebar.app"
    ]

    // MARK: - Scan Installed Apps

    func scanInstalledApps() -> [InstalledAppEntry] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let searchRoots = [
            "/Applications",
            (home as NSString).appendingPathComponent("Applications")
        ]
        let selfBundlePath = URL(fileURLWithPath: Bundle.main.bundlePath).standardizedFileURL.path

        var entries: [InstalledAppEntry] = []
        var seenPaths = Set<String>()

        for root in searchRoots {
            guard let children = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for child in children {
                guard child.lowercased().hasSuffix(".app"), !child.hasPrefix(".") else { continue }

                let rawPath = (root as NSString).appendingPathComponent(child)
                let appURL = URL(fileURLWithPath: rawPath).standardizedFileURL
                let appPath = appURL.path

                guard seenPaths.insert(appPath).inserted else { continue }
                guard !appPath.hasPrefix("/System/"), appPath != selfBundlePath else { continue }

                // Skip symlinks pointing into /System/ or non-directories
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: appPath, isDirectory: &isDir), isDir.boolValue else { continue }
                let resolvedPath = appURL.resolvingSymlinksInPath().path
                guard !resolvedPath.hasPrefix("/System/"), resolvedPath != selfBundlePath else { continue }

                let entry: InstalledAppEntry? = autoreleasepool {
                    let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
                    let plist: [String: Any]
                    if let data = try? Data(contentsOf: plistURL),
                       let parsed = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] {
                        plist = parsed
                    } else {
                        plist = [:]
                    }

                    let bundleID = (plist["CFBundleIdentifier"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let lowerBundleID = bundleID.lowercased()
                    if lowerBundleID.hasPrefix("com.apple.") || lowerBundleID == Self.selfBundleID {
                        return nil
                    }

                    let fallbackName = (child as NSString).deletingPathExtension
                    let displayName = nonEmptyString(plist["CFBundleDisplayName"])
                        ?? nonEmptyString(plist["CFBundleName"])
                        ?? fallbackName
                    let cleanName = displayName.hasSuffix(".app")
                        ? String(displayName.dropLast(4))
                        : displayName

                    if lowerBundleID.isEmpty && cleanName.lowercased() == "pulsebar" {
                        return nil
                    }

                    let version = nonEmptyString(plist["CFBundleShortVersionString"])
                        ?? nonEmptyString(plist["CFBundleVersion"])
                        ?? ""

                    let sizeBytes = computeItemSize(atPath: appPath)

                    return InstalledAppEntry(
                        name: cleanName,
                        bundleID: bundleID,
                        version: version,
                        appPath: appPath,
                        appSizeBytes: sizeBytes
                    )
                }

                if let entry {
                    entries.append(entry)
                }
            }
        }

        return entries.sorted { lhs, rhs in
            if lhs.appSizeBytes != rhs.appSizeBytes {
                return lhs.appSizeBytes > rhs.appSizeBytes
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    // MARK: - Scan Leftovers

    func scanLeftovers(for app: InstalledAppEntry) -> [AppLeftoverItem] {
        let lowerBundleID = app.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowerBundleID.hasPrefix("com.apple.") || lowerBundleID == Self.selfBundleID {
            return []
        }

        let fm = FileManager.default
        let libraryRoot = URL(fileURLWithPath: fm.homeDirectoryForCurrentUser.path)
            .appendingPathComponent("Library", isDirectory: true)
            .standardizedFileURL

        let validBundleID: String? = lowerBundleID.count >= 6 ? lowerBundleID : nil
        let nameCandidates = buildSafeNameCandidates(for: app)

        guard validBundleID != nil || !nameCandidates.isEmpty else {
            return []
        }

        var results: [AppLeftoverItem] = []
        var seenPaths = Set<String>()
        let canInspectContainers = hasFullDiskAccess()

        for (subpath, category) in Self.safeLibraryRoots {
            let dirURL = libraryRoot.appendingPathComponent(subpath, isDirectory: true).standardizedFileURL
            guard let children = try? fm.contentsOfDirectory(atPath: dirURL.path) else { continue }
            let isTCCProtectedContainer = (subpath == "Containers" || subpath == "Group Containers")

            for child in children {
                guard !child.hasPrefix(".") else { continue }
                let lowerChild = child.lowercased()

                if isProtectedEntryName(lowerChild) {
                    continue
                }

                guard matchesLeftover(
                    itemName: child,
                    lowerItemName: lowerChild,
                    subpath: subpath,
                    bundleIDLower: validBundleID,
                    nameCandidates: nameCandidates
                ) else {
                    continue
                }

                let fullURL = dirURL.appendingPathComponent(child).standardizedFileURL
                let fullPath = fullURL.path

                guard isStrictSafeLeftoverPath(fullPath, libraryRootPath: libraryRoot.path) else {
                    continue
                }
                guard seenPaths.insert(fullPath).inserted else { continue }

                // Avoid triggering blocking macOS App Data TCC prompts when inspecting other apps' containers without Full Disk Access
                let sizeBytes: UInt64
                if isTCCProtectedContainer && !canInspectContainers {
                    sizeBytes = 0
                } else {
                    sizeBytes = autoreleasepool {
                        computeItemSize(atPath: fullPath)
                    }
                }

                results.append(AppLeftoverItem(
                    path: fullPath,
                    category: category,
                    sizeBytes: sizeBytes,
                    isSelected: true
                ))
            }
        }

        return results.sorted { lhs, rhs in
            if lhs.sizeBytes != rhs.sizeBytes {
                return lhs.sizeBytes > rhs.sizeBytes
            }
            return lhs.path.localizedCaseInsensitiveCompare(rhs.path) == .orderedAscending
        }
    }

    // MARK: - Uninstall to Trash (100% Reversible)

    func uninstallToTrash(
        app: InstalledAppEntry,
        leftovers: [AppLeftoverItem]
    ) -> (ok: Bool, movedCount: Int, freedBytes: UInt64, errorMessage: String?) {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let appURL = URL(fileURLWithPath: app.appPath).standardizedFileURL
        let appPath = appURL.path
        let selfBundlePath = URL(fileURLWithPath: Bundle.main.bundlePath).standardizedFileURL.path

        guard isSafeAppPathToTrash(appPath, home: home, selfBundlePath: selfBundlePath, bundleID: app.bundleID) else {
            return (false, 0, 0, "安全校验未通过，已拒绝移除受保护应用")
        }

        guard fm.fileExists(atPath: appPath) else {
            return (false, 0, 0, "应用文件不存在或已被移除")
        }

        // Gracefully terminate running instances before trashing
        terminateRunningInstances(bundleID: app.bundleID, appPath: appPath, timeoutSeconds: 1.5)

        var movedCount = 0
        var freedBytes: UInt64 = 0

        let appBytes = app.appSizeBytes > 0 ? app.appSizeBytes : computeItemSize(atPath: appPath)
        do {
            try fm.trashItem(at: appURL, resultingItemURL: nil)
            movedCount += 1
            freedBytes += appBytes
        } catch {
            return (false, 0, 0, "无法将应用移入废纸篓：\(error.localizedDescription)")
        }

        let libraryRootPath = URL(fileURLWithPath: home)
            .appendingPathComponent("Library", isDirectory: true)
            .standardizedFileURL.path

        var failedLeftoverCount = 0
        for item in leftovers where item.isSelected {
            let itemURL = URL(fileURLWithPath: item.path).standardizedFileURL
            let itemPath = itemURL.path
            guard isStrictSafeLeftoverPath(itemPath, libraryRootPath: libraryRootPath) else {
                continue
            }
            guard fm.fileExists(atPath: itemPath) else { continue }

            let isContainer = itemPath.hasPrefix("\(libraryRootPath)/Containers/")
                || itemPath.hasPrefix("\(libraryRootPath)/Group Containers/")
            let itemBytes: UInt64
            if item.sizeBytes > 0 {
                itemBytes = item.sizeBytes
            } else if isContainer && !hasFullDiskAccess() {
                itemBytes = 0
            } else {
                itemBytes = computeItemSize(atPath: itemPath)
            }
            do {
                try fm.trashItem(at: itemURL, resultingItemURL: nil)
                movedCount += 1
                freedBytes += itemBytes
            } catch {
                failedLeftoverCount += 1
            }
        }

        let warning: String? = failedLeftoverCount > 0
            ? "应用已移入废纸篓，另有 \(failedLeftoverCount) 项残留因权限限制未能移入"
            : nil

        return (true, movedCount, freedBytes, warning)
    }

    // MARK: - Downsampled 36x36px Icon (18pt @2x)

    func appIcon(for appPath: String) -> NSImage {
        let pointSize = NSSize(width: 18, height: 18)
        let pixelDimension = 36

        return autoreleasepool {
            let sourceIcon = NSWorkspace.shared.icon(forFile: appPath)

            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelDimension,
                pixelsHigh: pixelDimension,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else {
                let fallback = NSImage(size: pointSize)
                return fallback
            }

            rep.size = pointSize

            if let context = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                context.imageInterpolation = .high
                sourceIcon.draw(
                    in: NSRect(origin: .zero, size: pointSize),
                    from: .zero,
                    operation: .copy,
                    fraction: 1.0
                )
                context.flushGraphics()
                NSGraphicsContext.restoreGraphicsState()
            }

            let downsampled = NSImage(size: pointSize)
            downsampled.addRepresentation(rep)
            return downsampled
        }
    }

    // MARK: - Matching & Safety Helpers

    private func buildSafeNameCandidates(for app: InstalledAppEntry) -> [String] {
        var candidates: [String] = []
        let rawNames = [
            app.name,
            ((app.appPath as NSString).lastPathComponent as NSString).deletingPathExtension
        ]

        for raw in rawNames {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let stripped = trimmed.lowercased().hasSuffix(".app")
                ? String(trimmed.dropLast(4))
                : trimmed
            let lower = stripped.lowercased()
            guard lower.count >= 4,
                  !Self.genericAppNames.contains(lower),
                  !lower.hasPrefix("com.apple."),
                  !lower.contains("/") else {
                continue
            }
            if !candidates.contains(lower) {
                candidates.append(lower)
            }
        }
        return candidates
    }

    private func isProtectedEntryName(_ lowerName: String) -> Bool {
        if lowerName.hasPrefix("com.apple.")
            || lowerName.hasPrefix("apple.")
            || lowerName.hasPrefix("group.com.apple.")
            || lowerName.contains(".com.apple.")
            || lowerName == Self.selfBundleID
            || lowerName.hasPrefix(Self.selfBundleID + ".") {
            return true
        }
        return Self.protectedLibraryEntryNames.contains(lowerName)
    }

    private func matchesLeftover(
        itemName: String,
        lowerItemName: String,
        subpath: String,
        bundleIDLower: String?,
        nameCandidates: [String]
    ) -> Bool {
        if let bid = bundleIDLower {
            if matchesBundleID(lowerItemName, bundleIDLower: bid, rawItemName: itemName, isGroupContainer: subpath == "Group Containers") {
                return true
            }
        }

        for candidate in nameCandidates {
            if lowerItemName == candidate {
                return true
            }
            if subpath == "Preferences" && lowerItemName == "\(candidate).plist" {
                return true
            }
            if subpath == "Logs" && (lowerItemName == "\(candidate).log" || lowerItemName == "\(candidate).txt") {
                return true
            }
            if subpath == "Saved Application State" && lowerItemName == "\(candidate).savedstate" {
                return true
            }
        }

        return false
    }

    private func matchesBundleID(
        _ lowerItem: String,
        bundleIDLower: String,
        rawItemName: String,
        isGroupContainer: Bool
    ) -> Bool {
        if lowerItem == bundleIDLower
            || lowerItem.hasPrefix(bundleIDLower + ".")
            || lowerItem.hasPrefix(bundleIDLower + "-")
            || lowerItem.hasPrefix(bundleIDLower + "_") {
            return true
        }

        if isGroupContainer {
            let groupPrefix = "group.\(bundleIDLower)"
            if lowerItem == groupPrefix || lowerItem.hasPrefix(groupPrefix + ".") {
                return true
            }
            // Match Apple Team-ID prefixed group containers (e.g. "AB12CD34EF.com.vendor.app")
            if let dotIndex = rawItemName.firstIndex(of: ".") {
                let teamPrefix = rawItemName[..<dotIndex]
                if teamPrefix.count == 10 && teamPrefix.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) {
                    let remainder = String(rawItemName[rawItemName.index(after: dotIndex)...]).lowercased()
                    if remainder == bundleIDLower || remainder.hasPrefix(bundleIDLower + ".") {
                        return true
                    }
                }
            }
        }

        return false
    }

    private func isSafeAppPathToTrash(
        _ standardizedPath: String,
        home: String,
        selfBundlePath: String,
        bundleID: String
    ) -> Bool {
        let lowerBundleID = bundleID.lowercased()
        guard !lowerBundleID.hasPrefix("com.apple."),
              lowerBundleID != Self.selfBundleID,
              standardizedPath != selfBundlePath,
              !standardizedPath.hasPrefix("/System/"),
              standardizedPath.lowercased().hasSuffix(".app") else {
            return false
        }

        let userAppsPrefix = URL(fileURLWithPath: home)
            .appendingPathComponent("Applications", isDirectory: true)
            .standardizedFileURL.path + "/"

        let isDirectInSystemApps = standardizedPath.hasPrefix("/Applications/")
            && !standardizedPath.dropFirst("/Applications/".count).contains("/")
        let isDirectInUserApps = standardizedPath.hasPrefix(userAppsPrefix)
            && !standardizedPath.dropFirst(userAppsPrefix.count).contains("/")

        guard isDirectInSystemApps || isDirectInUserApps else {
            return false
        }

        let resolvedPath = URL(fileURLWithPath: standardizedPath).resolvingSymlinksInPath().path
        return !resolvedPath.hasPrefix("/System/") && resolvedPath != selfBundlePath
    }

    private func isStrictSafeLeftoverPath(_ standardizedPath: String, libraryRootPath: String) -> Bool {
        guard !standardizedPath.hasPrefix("/System/"),
              !standardizedPath.hasPrefix("/Library/"),
              !standardizedPath.contains("/../") else {
            return false
        }

        for (subpath, _) in Self.safeLibraryRoots {
            let allowedPrefix = "\(libraryRootPath)/\(subpath)/"
            if standardizedPath.hasPrefix(allowedPrefix) {
                let relative = String(standardizedPath.dropFirst(allowedPrefix.count))
                guard !relative.isEmpty,
                      !relative.contains("/"),
                      !relative.hasPrefix("."),
                      !isProtectedEntryName(relative.lowercased()) else {
                    return false
                }
                return true
            }
        }

        return false
    }

    // MARK: - Process Termination & Size Calculation

    private func terminateRunningInstances(bundleID: String, appPath: String, timeoutSeconds: TimeInterval) {
        var targets: [NSRunningApplication] = []
        if !bundleID.isEmpty {
            targets = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        }
        if targets.isEmpty {
            targets = NSWorkspace.shared.runningApplications.filter {
                $0.bundleURL?.standardizedFileURL.path == appPath
            }
        }

        let myPID = ProcessInfo.processInfo.processIdentifier
        targets = targets.filter { $0.processIdentifier != myPID && !$0.isTerminated }
        guard !targets.isEmpty else { return }

        for running in targets {
            _ = running.terminate()
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if targets.allSatisfy({ $0.isTerminated }) {
                return
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    private func computeItemSize(atPath path: String) -> UInt64 {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: path)

        if let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey]) {
            if values.isSymbolicLink == true {
                return UInt64(values.fileSize ?? 0)
            }
            if values.isDirectory != true {
                return UInt64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
            }
        }

        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey],
            options: []
        ) else {
            return 0
        }

        var total: UInt64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey]) else {
                continue
            }
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            guard values.isRegularFile == true else { continue }
            total += UInt64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }

    private func hasFullDiskAccess() -> Bool {
        let fd = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if fd >= 0 {
            close(fd)
            return true
        }
        return false
    }

    private func nonEmptyString(_ raw: Any?) -> String? {
        guard let str = raw as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
