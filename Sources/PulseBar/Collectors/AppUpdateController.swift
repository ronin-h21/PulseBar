import AppKit
import CryptoKit
import Foundation
import Observation
import os.log

enum AppUpdateState: Equatable {
    case idle
    case checking
    case upToDate(version: String)
    case available(version: String, releaseURL: URL, zipURL: URL, sumsURL: URL)
    case installing(stage: String)
    case failed(message: String)
}

/// Zero-dependency, zero-idle-overhead native GitHub Releases updater.
/// Resolves latest version via github.com redirect (avoids api.github.com 403 rate limits),
/// verifies SHA-256 with CryptoKit, swaps the app bundle cleanly, clears quarantine, and relaunches.
@Observable
@MainActor
final class AppUpdateController {
    private static let logger = Logger(subsystem: "com.pulsebar.app", category: "Updater")
    nonisolated private static let repoSlug = "ronin-h21/PulseBar"
    nonisolated private static let latestRedirectURL = URL(string: "https://github.com/ronin-h21/PulseBar/releases/latest")!

    var state: AppUpdateState = .idle
    var lastCheckedAt: Date? = nil
    var autoCheckOnLaunch: Bool {
        didSet {
            UserDefaults.standard.set(autoCheckOnLaunch, forKey: "PulseBar.autoCheckUpdates")
        }
    }

    var onToast: ((_ message: String, _ icon: String, _ isError: Bool) -> Void)? = nil

    init() {
        self.autoCheckOnLaunch = UserDefaults.standard.bool(forKey: "PulseBar.autoCheckUpdates")
    }

    nonisolated static var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.4.2"
    }

    var hasUpdateAvailable: Bool {
        if case .available = state { return true }
        return false
    }

    var isBusy: Bool {
        switch state {
        case .checking, .installing:
            return true
        default:
            return false
        }
    }

    var availableVersion: String? {
        if case .available(let v, _, _, _) = state { return v }
        return nil
    }

    // MARK: - Check for Updates (Redirect-Based, Zero API Rate Limit)

    func checkForUpdates(silent: Bool = false) {
        guard !isBusy else { return }
        state = .checking

        let current = Self.currentVersion
        Task.detached(priority: .utility) {
            let result = await Self.resolveLatestRelease()
            await MainActor.run {
                self.lastCheckedAt = Date()
                switch result {
                case .success(let latestVersion):
                    if Self.isVersion(latestVersion, newerThan: current) {
                        let tag = "v\(latestVersion)"
                        let releaseURL = URL(string: "https://github.com/\(Self.repoSlug)/releases/tag/\(tag)")!
                        let zipURL = URL(string: "https://github.com/\(Self.repoSlug)/releases/download/\(tag)/PulseBar-\(latestVersion)-arm64.zip")!
                        let sumsURL = URL(string: "https://github.com/\(Self.repoSlug)/releases/download/\(tag)/SHA256SUMS.txt")!
                        self.state = .available(version: latestVersion, releaseURL: releaseURL, zipURL: zipURL, sumsURL: sumsURL)
                        Self.logger.info("Update available: v\(latestVersion) (current v\(current))")
                        if !silent {
                            self.onToast?("发现新版本 v\(latestVersion)，可一键更新并重启", "arrow.down.circle.fill", false)
                        }
                    } else {
                        self.state = .upToDate(version: current)
                        Self.logger.info("Up to date: v\(current) (latest v\(latestVersion))")
                        if !silent {
                            self.onToast?("当前已是最新版本 v\(current)", "checkmark.circle.fill", false)
                        }
                    }
                case .failure(let error):
                    let msg = error.localizedDescription
                    self.state = .failed(message: msg)
                    Self.logger.error("Update check failed: \(msg)")
                    if !silent {
                        self.onToast?("检查更新失败：\(msg)", "exclamationmark.triangle.fill", true)
                    }
                }
            }
        }
    }

    func openReleasePage() {
        switch state {
        case .available(_, let releaseURL, _, _):
            NSWorkspace.shared.open(releaseURL)
        default:
            NSWorkspace.shared.open(Self.latestRedirectURL)
        }
    }

    // MARK: - One-Click SHA-256 Verified Download, Swap & Relaunch

    func installAvailableUpdate() {
        guard case .available(let version, let releaseURL, let zipURL, let sumsURL) = state else { return }

        let targetAppPath: String
        if Bundle.main.bundlePath.hasSuffix(".app") {
            targetAppPath = Bundle.main.bundlePath
        } else {
            targetAppPath = "/Applications/PulseBar.app"
        }

        let parentDir = (targetAppPath as NSString).deletingLastPathComponent
        guard FileManager.default.isWritableFile(atPath: parentDir) else {
            onToast?("当前安装目录无写权限，已为你打开下载页", "folder.badge.exclamationmark", true)
            NSWorkspace.shared.open(releaseURL)
            return
        }

        state = .installing(stage: "正在下载 v\(version)…")
        let zipFileName = "PulseBar-\(version)-arm64.zip"
        let currentPID = ProcessInfo.processInfo.processIdentifier

        Task.detached(priority: .userInitiated) {
            do {
                let cfg = URLSessionConfiguration.ephemeral
                cfg.timeoutIntervalForRequest = 25
                cfg.timeoutIntervalForResource = 120
                let session = URLSession(configuration: cfg)
                defer { session.invalidateAndCancel() }

                // 1. Fetch SHA256SUMS.txt
                let (sumsData, sumsResp) = try await session.data(from: sumsURL)
                guard let sumsHTTP = sumsResp as? HTTPURLResponse, (200...299).contains(sumsHTTP.statusCode),
                      let sumsText = String(data: sumsData, encoding: .utf8) else {
                    throw UpdateError.networkFailed("无法获取 SHA256SUMS 校验文件")
                }

                let expectedHash = Self.extractExpectedSHA256(from: sumsText, filename: zipFileName)
                guard let expectedHash, expectedHash.count == 64 else {
                    throw UpdateError.verificationFailed("SHA256SUMS 中未找到 \(zipFileName) 校验值")
                }

                // 2. Download ZIP archive
                let (zipData, zipResp) = try await session.data(from: zipURL)
                guard let zipHTTP = zipResp as? HTTPURLResponse, (200...299).contains(zipHTTP.statusCode),
                      zipData.count > 200_000 else {
                    throw UpdateError.networkFailed("安装包下载失败或文件不完整")
                }

                // 3. Strict CryptoKit SHA-256 verification
                await MainActor.run {
                    self.state = .installing(stage: "正在校验 SHA-256…")
                }
                let digest = SHA256.hash(data: zipData)
                let actualHash = digest.map { String(format: "%02x", $0) }.joined()
                guard actualHash.lowercased() == expectedHash.lowercased() else {
                    throw UpdateError.verificationFailed("SHA-256 校验不匹配，已中止安装")
                }

                // 4. Write & extract to temp directory via ditto
                await MainActor.run {
                    self.state = .installing(stage: "正在解压并替换应用…")
                }
                let tempDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("PulseBar-update-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

                let zipPath = tempDir.appendingPathComponent(zipFileName)
                try zipData.write(to: zipPath, options: .atomic)

                let extractDir = tempDir.appendingPathComponent("extracted", isDirectory: true)
                try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

                let ditto = Process()
                ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                ditto.arguments = ["-xk", zipPath.path, extractDir.path]
                try ditto.run()
                ditto.waitUntilExit()
                guard ditto.terminationStatus == 0 else {
                    throw UpdateError.installFailed("解压安装包失败 (ditto=\(ditto.terminationStatus))")
                }

                let newAppPath = extractDir.appendingPathComponent("PulseBar.app").path
                let newExecPath = "\(newAppPath)/Contents/MacOS/PulseBar"
                guard FileManager.default.isExecutableFile(atPath: newExecPath) else {
                    throw UpdateError.installFailed("解压结果中缺少 PulseBar.app")
                }

                // 5. Launch detached handoff script that waits for exit, swaps bundle, clears quarantine & relaunches
                let scriptURL = tempDir.appendingPathComponent("apply_update.sh")
                let scriptBody = """
                #!/bin/sh
                PID=\(currentPID)
                NEW_APP=\(Self.shellQuote(newAppPath))
                TARGET_APP=\(Self.shellQuote(targetAppPath))
                TMP_ROOT=\(Self.shellQuote(tempDir.path))
                i=0
                while kill -0 "$PID" 2>/dev/null && [ $i -lt 50 ]; do
                  sleep 0.2
                  i=$((i + 1))
                done
                rm -rf "$TARGET_APP"
                mv "$NEW_APP" "$TARGET_APP"
                /usr/bin/xattr -cr "$TARGET_APP" 2>/dev/null || true
                /usr/bin/open "$TARGET_APP"
                rm -rf "$TMP_ROOT"
                """
                try scriptBody.write(to: scriptURL, atomically: true, encoding: .utf8)

                let launcher = Process()
                launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
                launcher.arguments = [scriptURL.path]
                launcher.standardInput = FileHandle.nullDevice
                launcher.standardOutput = FileHandle.nullDevice
                launcher.standardError = FileHandle.nullDevice
                try launcher.run()

                await MainActor.run {
                    self.state = .installing(stage: "正在重启至 v\(version)…")
                    NSApp.terminate(nil)
                }
            } catch {
                await MainActor.run {
                    let msg = error.localizedDescription
                    self.state = .failed(message: msg)
                    self.onToast?("更新失败：\(msg)", "exclamationmark.triangle.fill", true)
                }
            }
        }
    }

    // MARK: - Helpers

    private enum UpdateError: LocalizedError {
        case networkFailed(String)
        case verificationFailed(String)
        case installFailed(String)

        var errorDescription: String? {
            switch self {
            case .networkFailed(let s), .verificationFailed(let s), .installFailed(let s):
                return s
            }
        }
    }

    private nonisolated static func resolveLatestRelease() async -> Result<String, Error> {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 15
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        var req = URLRequest(url: latestRedirectURL)
        req.httpMethod = "HEAD"
        req.setValue("PulseBar/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (_, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse, (200...399).contains(http.statusCode),
               let tag = extractVersion(from: http.url) {
                return .success(tag)
            }
            // Fallback to GET if proxy blocks HEAD
            var getReq = URLRequest(url: latestRedirectURL)
            getReq.httpMethod = "GET"
            getReq.setValue("PulseBar/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            let (_, getResp) = try await session.data(for: getReq)
            if let http = getResp as? HTTPURLResponse, (200...399).contains(http.statusCode),
               let tag = extractVersion(from: http.url) {
                return .success(tag)
            }
            return .failure(UpdateError.networkFailed("无法解析最新版本号"))
        } catch {
            return .failure(UpdateError.networkFailed("网络不可达或连接超时"))
        }
    }

    private nonisolated static func extractVersion(from finalURL: URL?) -> String? {
        guard let url = finalURL else { return nil }
        let last = url.lastPathComponent
        guard last.hasPrefix("v") else { return nil }
        let stripped = String(last.dropFirst())
        let parts = stripped.split(separator: ".")
        guard parts.count >= 2, parts.allSatisfy({ Int($0) != nil }) else { return nil }
        return stripped
    }

    nonisolated static func isVersion(_ lhs: String, newerThan rhs: String) -> Bool {
        let a = lhs.split(separator: ".").compactMap { Int($0) }
        let b = rhs.split(separator: ".").compactMap { Int($0) }
        let count = max(a.count, b.count)
        for i in 0..<count {
            let va = i < a.count ? a[i] : 0
            let vb = i < b.count ? b[i] : 0
            if va != vb { return va > vb }
        }
        return false
    }

    private nonisolated static func extractExpectedSHA256(from text: String, filename: String) -> String? {
        for rawLine in text.split(separator: "\n") {
            let parts = rawLine.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.count >= 2 {
                let candidateFile = (String(parts[1]) as NSString).lastPathComponent
                if candidateFile == filename {
                    return String(parts[0])
                }
            }
        }
        return nil
    }

    private nonisolated static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
