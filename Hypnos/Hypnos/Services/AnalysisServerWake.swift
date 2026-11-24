import Darwin
import DebugTrace
import Foundation
import Network

/// Local IPv4 interface introspection (`getifaddrs`) used to distinguish same-LAN addresses
/// (which can be woken with WoL / TCP SYN knock) from Tailscale addresses (`100.64.0.0/10`)
/// and away-from-home addresses, matching Apparition's `LocalNetworks`.
enum AnalysisLocalNetworks {
    struct Interface: Sendable {
        let address: UInt32
        let mask: UInt32
        let broadcast: UInt32?
    }

    static func current() -> [Interface] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var out: [Interface] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = entry.pointee.ifa_flags
            guard let addr = entry.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET),
                  let mask = entry.pointee.ifa_netmask,
                  flags & UInt32(IFF_UP) != 0,
                  flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            func v4(_ ptr: UnsafeMutablePointer<sockaddr>) -> UInt32 {
                ptr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            }
            let ip = v4(addr)
            let m = v4(mask)
            let bcast: UInt32? = (flags & UInt32(IFF_BROADCAST) != 0 && m != 0xFFFF_FFFF)
                ? (ip & m) | ~m
                : nil
            out.append(Interface(address: ip, mask: m, broadcast: bcast))
        }
        return out
    }

    static func parseIPv4(_ text: String) -> UInt32? {
        var addr = in_addr()
        guard inet_pton(AF_INET, text, &addr) == 1 else { return nil }
        return UInt32(bigEndian: addr.s_addr)
    }

    static func formatIPv4(_ ip: UInt32) -> String {
        "\((ip >> 24) & 0xFF).\((ip >> 16) & 0xFF).\((ip >> 8) & 0xFF).\(ip & 0xFF)"
    }

    /// Whether `text` is a Tailscale CGNAT IPv4 address (`100.64.0.0/10`).
    static func isTailscale(_ text: String) -> Bool {
        guard let ip = parseIPv4(text) else { return false }
        return (ip & 0xFFC0_0000) == 0x6440_0000
    }

    /// Whether this device currently has an active Tailscale interface (`100.64.0.0/10`).
    static func hasTailscaleInterface() -> Bool {
        current().contains { ($0.address & 0xFFC0_0000) == 0x6440_0000 }
    }

    /// Returns the subset of `addresses` that lie on one of this device's active LAN subnets
    /// (excluding `/32` point-to-point / Tailscale interfaces).
    static func onThisNetwork(_ addresses: [String]) -> [String] {
        let interfaces = current()
        var seen = Set<String>()
        return addresses.filter { seen.insert($0).inserted }.filter { text in
            guard let ip = parseIPv4(text), !isTailscale(text) else { return false }
            return interfaces.contains { iface in
                iface.mask != 0xFFFF_FFFF && (iface.address & iface.mask) == (ip & iface.mask)
            }
        }
    }

    /// Subnet broadcast IPv4 address for the local interface reaching `targetIP`, if on-link.
    static func broadcastAddress(for targetIP: String) -> String? {
        guard let ip = parseIPv4(targetIP) else { return nil }
        for iface in current() where iface.mask != 0xFFFF_FFFF && (iface.address & iface.mask) == (ip & iface.mask) {
            if let bcast = iface.broadcast {
                return formatIPv4(bcast)
            }
        }
        return nil
    }
}

/// Wakes sleeping Compute Assist servers on the local network:
/// - **Wake-on-LAN (PCs / Ethernet hosts):** broadcasts a UDP :9 magic packet (`6×0xFF + 16×MAC`)
///   to the matching subnet broadcast address and `255.255.255.255`.
/// - **macOS Wake (`macwake` / Screen Sharing style):** opens TCP connections (SYN knock) to the
///   host's Vergence port and standard macOS wake-capable ports (`22`, `5900`, `445`). A sleeping
///   Mac with "Wake for network access" on wakes on a TCP SYN to any listening port in ~1 s.
///
/// Only addresses on this device's own LAN subnets are woken; Tailscale UDP never wakes a host.
enum AnalysisServerWake {
    /// Standard macOS wake-capable TCP ports (matches `macwake`).
    static let macWakePorts: [UInt16] = [22, 5900, 445]

    /// Parses a MAC address (`AA:BB:CC:DD:EE:FF` or `AA-BB-CC-DD-EE-FF`) into 6 bytes.
    static func parseMAC(_ text: String) -> [UInt8]? {
        let hex = text.filter(\.isHexDigit)
        guard hex.count == 12 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(6)
        var idx = hex.startIndex
        for _ in 0..<6 {
            let next = hex.index(idx, offsetBy: 2)
            guard let byte = UInt8(hex[idx..<next], radix: 16) else { return nil }
            bytes.append(byte)
            idx = next
        }
        return bytes.allSatisfy({ $0 == 0 }) ? nil : bytes
    }

    /// Sends a Wake-on-LAN magic packet for `mac` on UDP port 9 to the subnet broadcast for
    /// `targetIP` (if on-link) and `255.255.255.255`.
    @discardableResult
    static func sendMagicPacket(mac: String, targetIP: String? = nil) -> Bool {
        guard let macBytes = parseMAC(mac) else { return false }
        var packet = [UInt8](repeating: 0xFF, count: 6)
        packet.reserveCapacity(102)
        for _ in 0..<16 { packet.append(contentsOf: macBytes) }

        let sock = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard sock >= 0 else { return false }
        defer { Darwin.close(sock) }

        var broadcast: Int32 = 1
        _ = setsockopt(sock, SOL_SOCKET, SO_BROADCAST, &broadcast, socklen_t(MemoryLayout<Int32>.size))

        var destinations: [String] = []
        if let targetIP, let subnetBcast = AnalysisLocalNetworks.broadcastAddress(for: targetIP) {
            destinations.append(subnetBcast)
        }
        if !destinations.contains("255.255.255.255") {
            destinations.append("255.255.255.255")
        }

        var sentAny = false
        for dst in destinations {
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = UInt16(9).bigEndian
            guard inet_pton(AF_INET, dst, &addr.sin_addr) == 1 else { continue }
            let sent = packet.withUnsafeBytes { buf in
                withUnsafePointer(to: &addr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        sendto(sock, buf.baseAddress, buf.count, 0, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            if sent == packet.count { sentAny = true }
        }
        return sentAny
    }

    /// Attempts to wake a server on the local network using WoL magic packets (when MACs are known)
    /// and/or macOS TCP-SYN knocking, then polls `servicePort` until it accepts or `timeout` elapses.
    /// Returns the LAN IP that answered on `servicePort`, or `nil`.
    static func wakeOnLAN(
        lanAddresses: [String],
        macAddresses: [String],
        servicePort: UInt16,
        platform: String?,
        timeout: Double? = nil
    ) async -> String? {
        let onLink = AnalysisLocalNetworks.onThisNetwork(lanAddresses)
        guard !onLink.isEmpty else { return nil }
        guard let svcPort = NWEndpoint.Port(rawValue: servicePort) else { return nil }

        let hasMACs = !macAddresses.isEmpty
        let isMacOrUnknown = platform == nil || platform == "macos"
        let waitSeconds = timeout ?? (hasMACs ? 14.0 : 8.0)

        if hasMACs {
            var sent = 0
            for mac in macAddresses {
                if sendMagicPacket(mac: mac, targetIP: onLink.first) { sent += 1 }
            }
            // Second burst 150 ms later for Wi-Fi broadcast reliability.
            try? await Task.sleep(for: .milliseconds(150))
            for mac in macAddresses {
                _ = sendMagicPacket(mac: mac, targetIP: onLink.first)
            }
            AppLogger.filmPlayer.info("Analysis server wake: sent WoL magic packet (\(sent, privacy: .public) MACs) on LAN")
        }

        if isMacOrUnknown {
            // Fire initial macOS TCP-SYN knocks on standard wake-capable ports in parallel.
            let knockPorts = macWakePorts.compactMap { NWEndpoint.Port(rawValue: $0) }
            await withTaskGroup(of: Void.self) { group in
                for target in onLink {
                    for port in knockPorts {
                        group.addTask { _ = await connects(target, port, timeout: 0.8) }
                    }
                }
            }
        }

        let started = Date()
        while Date().timeIntervalSince(started) < waitSeconds {
            if Task.isCancelled { return nil }
            for target in onLink {
                if await connects(target, svcPort, timeout: 1.5) {
                    let elapsed = Int(Date().timeIntervalSince(started))
                    AppLogger.filmPlayer.info("Analysis server woke and answered after \(elapsed, privacy: .public) s")
                    return target
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        AppLogger.filmPlayer.info("Analysis server didn't wake within \(Int(waitSeconds), privacy: .public) s")
        return nil
    }

    /// Whether a TCP connection to `host`:`port` opens within `timeout` seconds.
    /// The outgoing TCP SYN also acts as a macOS wake knock.
    static func connects(_ host: String, _ port: NWEndpoint.Port, timeout: Double) async -> Bool {
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        defer { connection.cancel() }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let gate = Gate()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if gate.claim() { continuation.resume(returning: true) }
                case .failed, .waiting, .cancelled:
                    if gate.claim() { continuation.resume(returning: false) }
                default:
                    break
                }
            }
            connection.start(queue: DispatchQueue(label: "analysis-wake"))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if gate.claim() { continuation.resume(returning: false) }
            }
        }
    }

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }
}
