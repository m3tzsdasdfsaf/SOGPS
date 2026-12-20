import Foundation
import Network
import NetworkExtension
import os

/// Engine C: Local on-device Anti-Snapback `NEPacketTunnelProvider` (`K7Tunnel`).
///
/// - Configures local virtual interface `10.7.0.1` / `255.255.255.0`.
/// - Pre-resolves Apple location verification domains into `blockedIPs` & `blockedSubnets`.
/// - Uses split-tunnel targeted routing (virtual DNS `10.7.0.2` + resolved blocked IP routes)
///   so DNS queries and blocked location endpoints enter `packetFlow` while all other
///   device internet traffic flows natively without any external VPN server.
public final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let packetQueue = DispatchQueue(label: "com.k7location.tunnel.packets", qos: .userInitiated)
    private let statsLock = NSLock()
    private let logger = Logger(subsystem: K7Constants.tunnelBundleIdentifier, category: "K7Tunnel")

    private let matcher = K7DomainMatcher()
    private var upstreamDNSSession: NWUDPSession?
    private var pendingDNSQueries: [UInt16: Data] = [:]
    private let pendingLock = NSLock()

    private var dnsBlockedCount: Int = 0
    private var ipBlockedCount: Int = 0
    private var dnsForwardedCount: Int = 0
    private var resolvedBlockedIPCount: Int = 0
    private var isStopping: Bool = false
    private var loggedLoopbackHandshake: Bool = false

    private let localTunnelIP: UInt32 = K7DNSPacketCodec.ipv4HostOrder(from: K7Constants.tunnelLocalIP)
    private let loopbackPeerIP: UInt32 = K7DNSPacketCodec.ipv4HostOrder(from: K7Constants.tunnelLoopbackPeerIP)

    public override func startTunnel(
        options: [String: NSObject]?,
        completionHandler: @escaping (Error?) -> Void
    ) {
        isStopping = false

        // 1. Load blocked domain rules synced via App Group shared defaults
        let domains = K7SharedDefaults.shared.blockedDomains
        matcher.updatePatterns(domains)

        // 2. Pre-resolve Apple location verification domains on background queue
        packetQueue.async { [weak self] in
            guard let self else {
                completionHandler(nil)
                return
            }

            let resolved = self.matcher.preResolveBlockedDomains()
            self.statsLock.lock()
            self.resolvedBlockedIPCount = resolved.ips.count
            self.dnsBlockedCount = 0
            self.ipBlockedCount = 0
            self.dnsForwardedCount = 0
            self.statsLock.unlock()

            self.logger.info("Pre-resolved \(resolved.ips.count) blocked IPs across \(resolved.subnets.count) subnets.")

            // 3. Configure local virtual interface 10.7.0.1 / 255.255.255.0
            let settings = self.buildTunnelNetworkSettings(blockedSubnets: resolved.subnets)
            self.setTunnelNetworkSettings(settings) { [weak self] error in
                guard let self else {
                    completionHandler(error)
                    return
                }
                if let error {
                    self.logger.error("setTunnelNetworkSettings failed: \(error.localizedDescription)")
                    completionHandler(error)
                    return
                }

                self.setupUpstreamDNSSession()
                self.publishStats(isRunning: true)
                K7SharedDefaults.shared.appendTunnelLog(
                    action: "TUNNEL UP",
                    target: "\(K7Constants.tunnelLocalIP)/24 (\(resolved.ips.count) IPs cached)"
                )

                // 4. Begin real-time packet filtering loop
                self.readLoop()
                completionHandler(nil)
            }
        }
    }

    public override func stopTunnel(
        with reason: NEProviderStopReason,
        completionHandler: @escaping () -> Void
    ) {
        isStopping = true
        upstreamDNSSession?.cancel()
        upstreamDNSSession = nil

        pendingLock.lock()
        pendingDNSQueries.removeAll()
        pendingLock.unlock()

        publishStats(isRunning: false)
        K7SharedDefaults.shared.appendTunnelLog(action: "TUNNEL DOWN", target: "Reason \(reason.rawValue)")
        completionHandler()
    }

    public override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        // Reload blocked domains dynamically when the main app updates the list
        if let command = String(data: messageData, encoding: .utf8), command == "RELOAD_RULES" {
            matcher.updatePatterns(K7SharedDefaults.shared.blockedDomains)
            packetQueue.async { [weak self] in
                guard let self else { return }
                let resolved = self.matcher.preResolveBlockedDomains()
                self.statsLock.lock()
                self.resolvedBlockedIPCount = resolved.ips.count
                self.statsLock.unlock()
                self.publishStats(isRunning: true)
            }
            completionHandler?(Data("OK".utf8))
            return
        }
        completionHandler?(nil)
    }

    // MARK: - Virtual Interface & Split-Tunnel Routing

    private func buildTunnelNetworkSettings(blockedSubnets: [K7IPv4Subnet]) -> NEPacketTunnelNetworkSettings {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: K7Constants.tunnelLocalIP)
        settings.mtu = NSNumber(value: K7Constants.tunnelMTU)

        let ipv4 = NEIPv4Settings(
            addresses: [K7Constants.tunnelLocalIP],
            subnetMasks: [K7Constants.tunnelSubnetMask]
        )

        // Route ONLY the local virtual DNS subnet (10.7.0.0/24) and pre-resolved Apple location
        // endpoints into packetFlow so all other device internet traffic flows natively.
        var includedRoutes: [NEIPv4Route] = [
            NEIPv4Route(
                destinationAddress: K7Constants.tunnelSubnetAddress,
                subnetMask: K7Constants.tunnelSubnetMask
            )
        ]

        for subnet in blockedSubnets {
            includedRoutes.append(
                NEIPv4Route(
                    destinationAddress: subnet.networkAddressString,
                    subnetMask: subnet.subnetMaskString
                )
            )
        }

        ipv4.includedRoutes = includedRoutes
        settings.ipv4Settings = ipv4

        // Route all device DNS queries to our virtual DNS listener IP (10.7.0.2) inside the tunnel
        let dns = NEDNSSettings(servers: [K7Constants.tunnelVirtualDNSIP])
        dns.matchDomains = [""]
        settings.dnsSettings = dns

        return settings
    }

    // MARK: - Real-Time Packet Loop (`readLoop` -> `handlePacket`)

    private func readLoop() {
        packetFlow.readPackets { [weak self] packets, protocols in
            guard let self, !self.isStopping else { return }

            self.packetQueue.async {
                for idx in 0..<packets.count {
                    let proto = idx < protocols.count ? protocols[idx] : NSNumber(value: AF_INET)
                    self.handlePacket(packets[idx], protocolFamily: proto)
                }
            }

            self.readLoop()
        }
    }

    private func handlePacket(_ packet: Data, protocolFamily: NSNumber) {
        // Only inspect IPv4 packets here
        guard protocolFamily.int32Value == AF_INET,
              let parsed = K7DNSPacketCodec.parseIPv4(packet) else {
            return
        }

        // 0. On-Device Loopback Reflection (10.7.0.1 <-> 10.7.0.3):
        // Reflects TCP/UDP packets back into the iPhone's own network stack so K7Location's
        // native `idevice` CoreDeviceProxy/RSD engine can connect to lockdownd (62078+) on-device.
        let isLoopbackForward = (parsed.sourceIP == localTunnelIP && parsed.destinationIP == loopbackPeerIP)
        let isLoopbackReturn = (parsed.sourceIP == loopbackPeerIP && parsed.destinationIP == localTunnelIP)
        if isLoopbackForward || isLoopbackReturn {
            if let reflected = K7DNSPacketCodec.swapLoopbackIPs(packet) {
                packetFlow.writePackets([reflected], withProtocols: [NSNumber(value: AF_INET)])
                if isLoopbackForward && !loggedLoopbackHandshake {
                    loggedLoopbackHandshake = true
                    K7SharedDefaults.shared.appendTunnelLog(
                        action: "LOOPBACK",
                        target: "\(K7Constants.tunnelLoopbackPeerIP) <-> lockdownd/RSD"
                    )
                }
            }
            return
        }

        // 1. IP-Level Blocking: drop any packet destined for cached `blockedIPs` or `blockedSubnets`
        if matcher.isIPBlocked(parsed.destinationIP) {
            let ipStr = K7DomainMatcher.ipv4String(from: parsed.destinationIP)
            recordIPBlocked(ipStr)
            logger.debug("IP BLOCKED: \(ipStr, privacy: .public)")
            return
        }

        // 2. DNS-Level Inspection: outgoing UDP port 53 queries
        if parsed.protocolNumber == K7DNSPacketCodec.protoUDP,
           parsed.destinationPort == K7DNSPacketCodec.dnsPort,
           let dnsPayload = parsed.udpPayload,
           dnsPayload.count >= 12 {

            if let domain = K7DNSPacketCodec.extractQueryDomain(from: dnsPayload),
               matcher.isDomainBlocked(domain) {
                // Construct immediate synthetic blocked reply + swapped IPv4/UDP packet
                if let blockedDNS = K7DNSPacketCodec.blockedReply(for: dnsPayload),
                   let responsePacket = K7DNSPacketCodec.swapResponse(
                       originalPacket: packet,
                       dnsResponsePayload: blockedDNS
                   ) {
                    packetFlow.writePackets([responsePacket], withProtocols: [NSNumber(value: AF_INET)])
                    recordDNSBlocked(domain)
                    logger.info("DNS BLOCKED: \(domain, privacy: .public)")
                }
                return
            }

            // Forward legitimate DNS query upstream via NWUDPSession
            forwardDNSUpstream(originalPacket: packet, dnsPayload: dnsPayload)
        }
    }

    // MARK: - Upstream DNS Forwarding via NWUDPSession

    private func setupUpstreamDNSSession() {
        upstreamDNSSession?.cancel()
        let endpoint = NWHostEndpoint(hostname: K7Constants.upstreamDNSPrimary, port: "53")
        let session = createUDPSession(to: endpoint, from: nil)
        session.setReadHandler({ [weak self] datagrams, error in
            guard let self, error == nil, let datagrams else { return }
            self.packetQueue.async {
                for dnsReply in datagrams {
                    self.deliverUpstreamDNSReply(dnsReply)
                }
            }
        }, maxDatagrams: 32)
        upstreamDNSSession = session
    }

    private func forwardDNSUpstream(originalPacket: Data, dnsPayload: Data) {
        guard dnsPayload.count >= 2 else { return }
        let txID = (UInt16(dnsPayload[dnsPayload.startIndex]) << 8) | UInt16(dnsPayload[dnsPayload.startIndex + 1])

        pendingLock.lock()
        // Cap pending table to avoid unbounded growth if an upstream packet drops
        if pendingDNSQueries.count > 256 {
            pendingDNSQueries.removeAll()
        }
        pendingDNSQueries[txID] = originalPacket
        pendingLock.unlock()

        if upstreamDNSSession == nil || upstreamDNSSession?.state == .failed || upstreamDNSSession?.state == .cancelled {
            setupUpstreamDNSSession()
        }

        upstreamDNSSession?.writeDatagram(dnsPayload) { [weak self] error in
            if let error {
                self?.logger.debug("Upstream DNS write error: \(error.localizedDescription)")
            }
        }

        statsLock.lock()
        dnsForwardedCount += 1
        let shouldPublish = (dnsForwardedCount % 10 == 0)
        statsLock.unlock()
        if shouldPublish {
            publishStats(isRunning: true)
        }
    }

    private func deliverUpstreamDNSReply(_ dnsReply: Data) {
        guard dnsReply.count >= 2 else { return }
        let txID = (UInt16(dnsReply[dnsReply.startIndex]) << 8) | UInt16(dnsReply[dnsReply.startIndex + 1])

        pendingLock.lock()
        let originalPacket = pendingDNSQueries.removeValue(forKey: txID)
        pendingLock.unlock()

        guard let originalPacket,
              let responsePacket = K7DNSPacketCodec.swapResponse(
                  originalPacket: originalPacket,
                  dnsResponsePayload: dnsReply
              ) else {
            return
        }

        packetFlow.writePackets([responsePacket], withProtocols: [NSNumber(value: AF_INET)])
    }

    // MARK: - Telemetry & Shared Defaults Sync

    private func recordDNSBlocked(_ domain: String) {
        statsLock.lock()
        dnsBlockedCount += 1
        statsLock.unlock()
        K7SharedDefaults.shared.appendTunnelLog(action: "DNS BLOCKED", target: domain)
        publishStats(isRunning: true)
    }

    private func recordIPBlocked(_ ip: String) {
        statsLock.lock()
        ipBlockedCount += 1
        statsLock.unlock()
        K7SharedDefaults.shared.appendTunnelLog(action: "IP BLOCKED", target: ip)
        publishStats(isRunning: true)
    }

    private func publishStats(isRunning: Bool) {
        statsLock.lock()
        let snapshot = K7TunnelStats(
            isRunning: isRunning,
            dnsBlockedCount: dnsBlockedCount,
            ipBlockedCount: ipBlockedCount,
            dnsForwardedCount: dnsForwardedCount,
            resolvedBlockedIPCount: resolvedBlockedIPCount,
            lastUpdated: Date()
        )
        statsLock.unlock()
        K7SharedDefaults.shared.tunnelStats = snapshot
    }
}
