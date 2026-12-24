import Foundation
import CoreWLAN
import Network
import CFNetwork
import Darwin
import os

// MARK: - Model

struct NetworkHealthReport: Equatable, Sendable {
    let wifiRSSI: Int?
    let wifiNoise: Int?
    let wifiLinkMbps: Double?
    let wifiQualityLabel: String
    let internetLatencyMs: Int?
    let proxyActive: Bool
    let localIPv4: String?
    let tailscaleIPv4: String?
    let verdictTitle: String
    let verdictDetail: String
    let health: HealthLevel
    let checkedAt: Date
}

// MARK: - Network Diagnostic Service

final class NetworkDiagnosticService: Sendable {
    private static let probeTimeoutSeconds: Double = 2.2
    private static let probeTargets: [(host: String, port: UInt16)] = [
        ("223.5.5.5", 443),
        ("1.1.1.1", 443)
    ]

    func runQuickCheck(primaryInterface: String, proxyActive: Bool) async -> NetworkHealthReport {
        let wifiSnapshot = readWiFiSnapshot(primaryInterface: primaryInterface)
        let detectedIPs = Self.detectIPAddresses(primaryInterface: primaryInterface)
        let hasActiveLink = wifiSnapshot.isConnected || hasActiveRoutableInterface()
        let effectiveProxyActive = readLiveSystemProxyActive() ?? proxyActive

        let latencyMs: Int?
        if hasActiveLink {
            latencyMs = await measureFastestInternetLatency(timeoutSeconds: Self.probeTimeoutSeconds)
        } else {
            latencyMs = nil
        }

        let now = Date()

        // 1. Disconnected (no Wi-Fi association, no routable IP, and no connectivity)
        if !hasActiveLink && latencyMs == nil {
            return NetworkHealthReport(
                wifiRSSI: nil,
                wifiNoise: nil,
                wifiLinkMbps: nil,
                wifiQualityLabel: "未连接",
                internetLatencyMs: nil,
                proxyActive: effectiveProxyActive,
                localIPv4: detectedIPs.localIPv4,
                tailscaleIPv4: detectedIPs.tailscaleIPv4,
                verdictTitle: "未连接网络",
                verdictDetail: "当前无可用 Wi-Fi 或有线连接",
                health: .high,
                checkedAt: now
            )
        }

        let connectionPrefix: String
        if let rssi = wifiSnapshot.rssi {
            connectionPrefix = "Wi-Fi \(wifiSnapshot.qualityLabel) (\(rssi) dBm)"
        } else {
            connectionPrefix = "有线连接"
        }

        // 2. Local link present, but external TCP probe unreachable
        guard let ms = latencyMs else {
            var parts = [connectionPrefix, "外网连接超时"]
            if effectiveProxyActive {
                parts.append("代理")
            }
            return NetworkHealthReport(
                wifiRSSI: wifiSnapshot.rssi,
                wifiNoise: wifiSnapshot.noise,
                wifiLinkMbps: wifiSnapshot.linkMbps,
                wifiQualityLabel: wifiSnapshot.qualityLabel,
                internetLatencyMs: nil,
                proxyActive: effectiveProxyActive,
                localIPv4: detectedIPs.localIPv4,
                tailscaleIPv4: detectedIPs.tailscaleIPv4,
                verdictTitle: "外网不可达",
                verdictDetail: parts.joined(separator: " · "),
                health: .high,
                checkedAt: now
            )
        }

        // 3. Connected & reachable — classify quality calmly
        var detailParts = [connectionPrefix, "延迟 \(ms)ms"]
        if effectiveProxyActive {
            detailParts.append("代理")
        }
        let detail = detailParts.joined(separator: " · ")

        let verdictTitle: String
        let health: HealthLevel

        if ms >= 150 {
            verdictTitle = "外网连接偏慢"
            health = ms >= 400 ? .high : .moderate
        } else if let rssi = wifiSnapshot.rssi, rssi < -75 {
            verdictTitle = "Wi-Fi 信号偏弱"
            health = .moderate
        } else {
            verdictTitle = "网络通畅"
            health = .healthy
        }

        return NetworkHealthReport(
            wifiRSSI: wifiSnapshot.rssi,
            wifiNoise: wifiSnapshot.noise,
            wifiLinkMbps: wifiSnapshot.linkMbps,
            wifiQualityLabel: wifiSnapshot.qualityLabel,
            internetLatencyMs: ms,
            proxyActive: effectiveProxyActive,
            localIPv4: detectedIPs.localIPv4,
            tailscaleIPv4: detectedIPs.tailscaleIPv4,
            verdictTitle: verdictTitle,
            verdictDetail: detail,
            health: health,
            checkedAt: now
        )
    }

    // MARK: - Zero-Subprocess LAN & Tailscale IPv4 Detection (getifaddrs)

    static func detectIPAddresses(primaryInterface: String) -> (localIPv4: String?, tailscaleIPv4: String?) {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return (nil, nil)
        }
        defer { freeifaddrs(ifaddrPtr) }

        var primaryLocalIPv4: String? = nil
        var fallbackLocalIPv4: String? = nil
        var tailscaleIPv4: String? = nil

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            defer { ptr = current.pointee.ifa_next }

            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp && isRunning && !isLoopback,
                  let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }

            let name = String(cString: current.pointee.ifa_name)
            let sinAddr = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            let hostOrder = UInt32(bigEndian: sinAddr.s_addr)
            guard hostOrder != 0 else { continue }

            let firstOctet = (hostOrder >> 24) & 0xFF
            let secondOctet = (hostOrder >> 16) & 0xFF
            let thirdOctet = (hostOrder >> 8) & 0xFF
            let fourthOctet = hostOrder & 0xFF

            let isLoopbackAddr = (firstOctet == 127)
            let isLinkLocal = (firstOctet == 169 && secondOctet == 254)
            let isCGNAT = (firstOctet == 100) && ((secondOctet & 0xC0) == 64)
            let ip = "\(firstOctet).\(secondOctet).\(thirdOctet).\(fourthOctet)"

            if tailscaleIPv4 == nil && name.hasPrefix("utun") && isCGNAT {
                tailscaleIPv4 = ip
                continue
            }

            guard !isLoopbackAddr && !isLinkLocal && !isCGNAT else { continue }

            if !primaryInterface.isEmpty && name == primaryInterface && primaryLocalIPv4 == nil {
                primaryLocalIPv4 = ip
            } else if fallbackLocalIPv4 == nil && (name.hasPrefix("en") || name.hasPrefix("bridge")) {
                fallbackLocalIPv4 = ip
            }
        }

        return (primaryLocalIPv4 ?? fallbackLocalIPv4, tailscaleIPv4)
    }

    // MARK: - Wi-Fi Snapshot (CoreWLAN)

    private struct WiFiSnapshot: Sendable {
        let isConnected: Bool
        let rssi: Int?
        let noise: Int?
        let linkMbps: Double?
        let qualityLabel: String
    }

    private func readWiFiSnapshot(primaryInterface: String) -> WiFiSnapshot {
        let client = CWWiFiClient.shared()
        let iface: CWInterface?

        if !primaryInterface.isEmpty {
            if let matched = client.interface(withName: primaryInterface) {
                iface = matched
            } else if let defaultIface = client.interface(),
                      defaultIface.interfaceName == primaryInterface {
                iface = defaultIface
            } else {
                // Primary interface is non-Wi-Fi (e.g. USB/Thunderbolt Ethernet)
                iface = nil
            }
        } else {
            iface = client.interface()
        }

        guard let wifi = iface else {
            return WiFiSnapshot(
                isConnected: false,
                rssi: nil,
                noise: nil,
                linkMbps: nil,
                qualityLabel: "有线连接"
            )
        }

        let rssiValue = wifi.rssiValue()
        guard wifi.powerOn(), rssiValue < 0 else {
            return WiFiSnapshot(
                isConnected: false,
                rssi: nil,
                noise: nil,
                linkMbps: nil,
                qualityLabel: "未连接"
            )
        }

        let noiseRaw = wifi.noiseMeasurement()
        let noise: Int? = noiseRaw < 0 ? noiseRaw : nil
        let rateRaw = wifi.transmitRate()
        let linkMbps: Double? = rateRaw > 0 ? rateRaw : nil

        return WiFiSnapshot(
            isConnected: true,
            rssi: rssiValue,
            noise: noise,
            linkMbps: linkMbps,
            qualityLabel: classifyWiFiQuality(rssi: rssiValue)
        )
    }

    private func classifyWiFiQuality(rssi: Int) -> String {
        switch rssi {
        case (-55)...:
            return "极佳"
        case (-67)..<(-55):
            return "良好"
        case (-75)..<(-67):
            return "一般"
        default:
            return "偏弱"
        }
    }

    // MARK: - System Proxy Check (CFNetwork)

    private func readLiveSystemProxyActive() -> Bool? {
        guard let dict = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else {
            return nil
        }
        let httpEnabled = (dict[kCFNetworkProxiesHTTPEnable as String] as? Int) == 1
        let httpsEnabled = (dict[kCFNetworkProxiesHTTPSEnable as String] as? Int) == 1
        let socksEnabled = (dict[kCFNetworkProxiesSOCKSEnable as String] as? Int) == 1
        let pacEnabled = (dict[kCFNetworkProxiesProxyAutoConfigEnable as String] as? Int) == 1
        return httpEnabled || httpsEnabled || socksEnabled || pacEnabled
    }

    // MARK: - Local Active Interface Check

    private func hasActiveRoutableInterface() -> Bool {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return false
        }
        defer { freeifaddrs(ifaddrPtr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && isRunning && !isLoopback, let addr = current.pointee.ifa_addr {
                let family = addr.pointee.sa_family
                if family == UInt8(AF_INET) {
                    var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(
                        addr,
                        socklen_t(addr.pointee.sa_len),
                        &hostBuffer,
                        socklen_t(hostBuffer.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    ) == 0 {
                        let ip = String(cString: hostBuffer)
                        if !ip.hasPrefix("127.") && !ip.hasPrefix("169.254.") && !ip.isEmpty {
                            return true
                        }
                    }
                } else if family == UInt8(AF_INET6) {
                    var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(
                        addr,
                        socklen_t(addr.pointee.sa_len),
                        &hostBuffer,
                        socklen_t(hostBuffer.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    ) == 0 {
                        let ip = String(cString: hostBuffer).lowercased()
                        if !ip.hasPrefix("fe80:") && ip != "::1" && !ip.isEmpty {
                            return true
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }

        return false
    }

    // MARK: - Concurrent TCP Handshake Latency (NWConnection)

    private func measureFastestInternetLatency(timeoutSeconds: Double) async -> Int? {
        await withTaskGroup(of: Int?.self, returning: Int?.self) { group in
            for target in Self.probeTargets {
                group.addTask {
                    await self.measureTCPLatency(
                        host: target.host,
                        port: target.port,
                        timeoutSeconds: timeoutSeconds
                    )
                }
            }

            for await result in group {
                if let latencyMs = result {
                    group.cancelAll()
                    return latencyMs
                }
            }
            return nil
        }
    }

    private enum ProbePhase: Sendable {
        case idle
        case waiting(CheckedContinuation<Int?, Never>)
        case cancelledBeforeStart
        case finished
    }

    private struct ProbeBox: Sendable {
        var phase: ProbePhase = .idle
        var timeoutTask: Task<Void, Never>?
    }

    private func measureTCPLatency(host: String, port: UInt16, timeoutSeconds: Double) async -> Int? {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return nil }

        let connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: nwPort,
            using: .tcp
        )
        let queue = DispatchQueue(label: "com.pulsebar.netdiag.\(host)", qos: .userInitiated)
        let stateLock = OSAllocatedUnfairLock(initialState: ProbeBox())

        let finish: @Sendable (Int?) -> Void = { result in
            let outcome: (CheckedContinuation<Int?, Never>?, Task<Void, Never>?) = stateLock.withLock { box in
                let timeoutTask = box.timeoutTask
                box.timeoutTask = nil
                switch box.phase {
                case .waiting(let continuation):
                    box.phase = .finished
                    return (continuation, timeoutTask)
                case .idle:
                    box.phase = .cancelledBeforeStart
                    return (nil, timeoutTask)
                case .cancelledBeforeStart, .finished:
                    return (nil, timeoutTask)
                }
            }

            outcome.1?.cancel()
            connection.stateUpdateHandler = nil
            connection.cancel()
            outcome.0?.resume(returning: result)
        }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Int?, Never>) in
                let startTime = DispatchTime.now().uptimeNanoseconds
                let timeoutMs = Int((timeoutSeconds * 1000.0).rounded())

                let timeoutTask = Task {
                    try? await Task.sleep(for: .milliseconds(timeoutMs))
                    if !Task.isCancelled {
                        finish(nil)
                    }
                }

                let shouldStart: Bool = stateLock.withLock { box in
                    switch box.phase {
                    case .idle:
                        box.phase = .waiting(continuation)
                        box.timeoutTask = timeoutTask
                        return true
                    case .cancelledBeforeStart, .finished, .waiting:
                        box.phase = .finished
                        return false
                    }
                }

                guard shouldStart else {
                    timeoutTask.cancel()
                    connection.stateUpdateHandler = nil
                    connection.cancel()
                    continuation.resume(returning: nil)
                    return
                }

                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        let elapsedNs = DispatchTime.now().uptimeNanoseconds &- startTime
                        let elapsedMs = max(1, Int((Double(elapsedNs) / 1_000_000.0).rounded()))
                        finish(elapsedMs)
                    case .failed, .cancelled:
                        finish(nil)
                    default:
                        break
                    }
                }

                connection.start(queue: queue)
            }
        } onCancel: {
            finish(nil)
        }
    }
}
