import Foundation
import Observation
import os.log

// MARK: - Unified One-Time Privileged Helper Manager (Zero Daemon, Zero Idle Sudo)

@Observable
@MainActor
final class PrivilegedHelperManager {
    private static let logger = Logger(subsystem: "com.pulsebar.app", category: "PrivilegedHelper")

    nonisolated static let helperDir = "/usr/local/libexec"
    nonisolated static let helperPath = "/usr/local/libexec/pulsebar-helper"
    nonisolated static let sudoersPath = "/etc/sudoers.d/pulsebar"
    nonisolated static let legacyClamshellSudoersPath = "/etc/sudoers.d/pulsebar-clamshell"

    private(set) var isAuthorized: Bool = false
    private(set) var isBusy: Bool = false

    var onToast: ((_ message: String, _ icon: String, _ isError: Bool) -> Void)? = nil
    var onAuthorizationChanged: ((Bool) -> Void)? = nil

    private var isPreviewMode: Bool = false

    init() {
        let previewLaunch = CommandLine.arguments.contains("--render-previews")
        self.isPreviewMode = previewLaunch
        if !previewLaunch {
            self.isAuthorized = Self.isInstalledOnDisk()
        }
    }

    // MARK: - Status & Preview Support

    func syncStatus() {
        guard !isPreviewMode else { return }
        let installed = Self.isInstalledOnDisk()
        if isAuthorized != installed {
            isAuthorized = installed
            onAuthorizationChanged?(installed)
        }
    }

    func applyPreviewState(isAuthorized: Bool, isBusy: Bool = false) {
        self.isPreviewMode = true
        self.isAuthorized = isAuthorized
        self.isBusy = isBusy
    }

    /// Zero-subprocess disk presence check (executable helper + sudoers drop-in).
    nonisolated static func isInstalledOnDisk() -> Bool {
        let fm = FileManager.default
        return fm.isExecutableFile(atPath: Self.helperPath)
            && fm.fileExists(atPath: Self.sudoersPath)
    }

    // MARK: - Username Validation & Hardened Helper Script

    nonisolated static func isValidUsername(_ username: String) -> Bool {
        guard !username.isEmpty, username.count <= 64 else { return false }
        return username.range(of: #"^[a-zA-Z0-9._-]+$"#, options: .regularExpression) != nil
    }

    nonisolated static func sudoersRule(for username: String) -> String {
        "\(username) ALL=(root) NOPASSWD: \(Self.helperPath) clamshell on, \(Self.helperPath) clamshell off, \(Self.helperPath) launchctl *"
    }

    /// Minimal, strictly allowlisted root helper installed at `/usr/local/libexec/pulsebar-helper` (`root:wheel`, `0755`).
    /// Never accesses `~/.Trash` or bypasses macOS TCC.
    nonisolated static let helperScriptSource: String = """
    #!/bin/sh
    # PULSEBAR_HELPER_VERSION=1
    set -eu
    PATH=/usr/bin:/bin:/usr/sbin:/sbin
    export PATH

    NL='
    '

    if [ "$#" -lt 2 ]; then
        exit 64
    fi

    case "$1" in
        clamshell)
            if [ "$#" -ne 2 ]; then
                exit 64
            fi
            case "$2" in
                on)
                    exec /usr/bin/pmset -a disablesleep 1
                    ;;
                off)
                    exec /usr/bin/pmset -a disablesleep 0
                    ;;
                *)
                    exit 64
                    ;;
            esac
            ;;
        launchctl)
            if [ "$#" -ne 5 ]; then
                exit 64
            fi
            action="$2"
            domain="$3"
            label="$4"
            plist_path="$5"

            case "$action" in
                enable|disable) ;;
                *) exit 64 ;;
            esac

            case "$domain" in
                system) ;;
                gui/*)
                    uid_part="${domain#gui/}"
                    case "$uid_part" in
                        ""|*[!0-9]*) exit 64 ;;
                    esac
                    ;;
                *) exit 64 ;;
            esac

            case "$label" in
                ""|*[!A-Za-z0-9._-]*|*..*|com.apple.*) exit 64 ;;
            esac

            case "$plist_path" in
                ""|*..*|*"$NL"*) exit 64 ;;
            esac

            real_path=$(/bin/realpath "$plist_path" 2>/dev/null) || exit 64
            [ -f "$real_path" ] || exit 64

            case "$real_path" in
                *..*|*"$NL"*|/System/*) exit 64 ;;
                /Library/LaunchAgents/*.plist|/Library/LaunchDaemons/*.plist) ;;
                *) exit 64 ;;
            esac

            plist_label=$(/usr/libexec/PlistBuddy -c "Print :Label" "$real_path" 2>/dev/null) || exit 64
            [ "$plist_label" = "$label" ] || exit 64

            if [ "$action" = "disable" ]; then
                /bin/launchctl bootout "$domain" "$real_path" 2>/dev/null || true
                /bin/launchctl disable "$domain/$label"
                exit 0
            elif [ "$action" = "enable" ]; then
                /bin/launchctl enable "$domain/$label"
                /bin/launchctl bootstrap "$domain" "$real_path" 2>/dev/null || true
                exit 0
            else
                exit 64
            fi
            ;;
        *)
            exit 64
            ;;
    esac
    """

    // MARK: - One-Time Unified Install / Revoke

    func requestAuthorization(completion: ((Bool) -> Void)? = nil) {
        guard !isPreviewMode else {
            completion?(false)
            return
        }
        if Self.isInstalledOnDisk() {
            let changed = !isAuthorized
            isAuthorized = true
            if changed {
                onAuthorizationChanged?(true)
            }
            completion?(true)
            return
        }
        guard !isBusy else {
            completion?(false)
            return
        }

        let user = NSUserName()
        guard Self.isValidUsername(user) else {
            Self.logger.error("Refusing to install unified sudoers rule: invalid username")
            onToast?("当前系统用户名不符合安全校验规则，无法写入授权", "exclamationmark.triangle.fill", true)
            completion?(false)
            return
        }

        isBusy = true

        let helperB64 = Data(Self.helperScriptSource.utf8).base64EncodedString()
        let sudoersContent = Self.sudoersRule(for: user) + "\n"
        let sudoersB64 = Data(sudoersContent.utf8).base64EncodedString()
        let helperDir = Self.helperDir
        let helperPath = Self.helperPath
        let sudoersPath = Self.sudoersPath
        let legacyPath = Self.legacyClamshellSudoersPath

        let shellCmd = """
        set -e; umask 077; \
        /usr/bin/install -d -m 0755 -o root -g wheel '\(helperDir)'; \
        tmp_h=$(/usr/bin/mktemp); tmp_s=$(/usr/bin/mktemp); \
        trap '/bin/rm -f "$tmp_h" "$tmp_s"' EXIT; \
        printf '%s' '\(helperB64)' | /usr/bin/base64 -D > "$tmp_h"; \
        /bin/sh -n "$tmp_h"; \
        /usr/bin/install -m 0755 -o root -g wheel "$tmp_h" '\(helperPath)'; \
        printf '%s' '\(sudoersB64)' | /usr/bin/base64 -D > "$tmp_s"; \
        /usr/sbin/visudo -cf "$tmp_s"; \
        [ -d '/etc/sudoers.d' ] || /usr/bin/install -d -m 0755 -o root -g wheel '/etc/sudoers.d'; \
        /usr/bin/install -m 0440 -o root -g wheel "$tmp_s" '\(sudoersPath)'; \
        /bin/rm -f '\(legacyPath)'
        """

        Task.detached(priority: .userInitiated) {
            let res = Self.runOsascriptAdmin(shellCommand: shellCmd, timeout: 90.0)
            await MainActor.run {
                self.isBusy = false
                let installed = Self.isInstalledOnDisk()
                self.isAuthorized = installed
                self.onAuthorizationChanged?(installed)

                if res.ok && installed {
                    Self.logger.info("Installed unified PulseBar privileged helper and sudoers rule")
                    self.onToast?("已完成系统统一授权（合盖不休眠与开机项永久免密）", "checkmark.shield.fill", false)
                    completion?(true)
                } else if res.cancelled {
                    self.onToast?("已取消系统统一授权", "xmark.circle.fill", true)
                    completion?(false)
                } else {
                    Self.logger.error("Unified authorization failed: \(res.stderr)")
                    self.onToast?("系统授权未完成，请重试", "exclamationmark.triangle.fill", true)
                    completion?(false)
                }
            }
        }
    }

    func revokeAuthorization(completion: ((Bool) -> Void)? = nil) {
        guard !isPreviewMode else {
            completion?(false)
            return
        }
        guard !isBusy else {
            completion?(false)
            return
        }
        isBusy = true

        let helperPath = Self.helperPath
        let sudoersPath = Self.sudoersPath
        let legacyPath = Self.legacyClamshellSudoersPath
        let removeCmd = "/bin/rm -f '\(sudoersPath)' '\(legacyPath)' '\(helperPath)'"

        Task.detached(priority: .userInitiated) {
            // Always restore disablesleep 0 first if helper is currently installed
            if Self.isInstalledOnDisk() {
                _ = Self.runHelper(["clamshell", "off"], timeout: 3.0)
            }

            let res = Self.runOsascriptAdmin(shellCommand: removeCmd, timeout: 90.0)
            await MainActor.run {
                self.isBusy = false
                let stillInstalled = Self.isInstalledOnDisk()
                self.isAuthorized = stillInstalled
                self.onAuthorizationChanged?(stillInstalled)

                if res.ok || !stillInstalled {
                    Self.logger.info("Revoked unified PulseBar privileged helper and sudoers files")
                    self.onToast?("已撤销系统统一授权并恢复默认休眠", "checkmark.circle.fill", false)
                    completion?(true)
                } else if res.cancelled {
                    self.onToast?("已取消撤销授权", "info.circle", true)
                    completion?(false)
                } else {
                    Self.logger.error("Revoke authorization failed: \(res.stderr)")
                    self.onToast?("撤销授权失败，请重试", "exclamationmark.triangle.fill", true)
                    completion?(false)
                }
            }
        }
    }

    // MARK: - Non-Interactive Helper Execution (Deadlock-Free Concurrent Pipe Drain)

    nonisolated static func runHelper(
        _ arguments: [String],
        timeout: TimeInterval = 3.0
    ) -> (ok: Bool, exitCode: Int32, stderr: String) {
        guard isInstalledOnDisk() else {
            return (false, -3, "helper not installed")
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        proc.arguments = ["-n", Self.helperPath] + arguments

        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe

        let exitSem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in
            exitSem.signal()
        }

        do {
            try proc.run()
        } catch {
            try? errPipe.fileHandleForReading.close()
            return (false, -1, error.localizedDescription)
        }

        let errBox = PipeDataBox()
        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        let waitResult = exitSem.wait(timeout: .now() + timeout)
        if waitResult == .timedOut {
            if proc.isRunning {
                proc.terminate()
            }
            _ = exitSem.wait(timeout: .now() + 0.5)
            _ = readGroup.wait(timeout: .now() + 0.5)
            return (false, -2, "timeout")
        }

        _ = readGroup.wait(timeout: .now() + 1.0)
        let errStr = String(data: errBox.data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (proc.terminationStatus == 0, proc.terminationStatus, errStr)
    }

    // MARK: - Private Admin Osascript Runner

    private final class PipeDataBox: @unchecked Sendable {
        var data = Data()
    }

    private nonisolated static func runOsascriptAdmin(
        shellCommand: String,
        timeout: TimeInterval
    ) -> (ok: Bool, cancelled: Bool, stderr: String) {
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
        proc.terminationHandler = { _ in
            exitSem.signal()
        }

        do {
            try proc.run()
        } catch {
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
            return (false, false, error.localizedDescription)
        }

        let errBox = PipeDataBox()
        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            _ = outPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        if exitSem.wait(timeout: .now() + timeout) == .timedOut {
            if proc.isRunning {
                proc.terminate()
            }
            _ = exitSem.wait(timeout: .now() + 1.0)
            _ = readGroup.wait(timeout: .now() + 1.0)
            return (false, false, "timeout")
        }

        _ = readGroup.wait(timeout: .now() + 2.0)
        let errStr = String(data: errBox.data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if proc.terminationStatus == 0 {
            return (true, false, "")
        }
        let cancelled = errStr.contains("-128") || errStr.lowercased().contains("cancel")
        return (false, cancelled, errStr)
    }
}
