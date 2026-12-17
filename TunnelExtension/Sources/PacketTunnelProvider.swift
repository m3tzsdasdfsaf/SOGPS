import Foundation
import NetworkExtension
import Network

/// NEPacketTunnelProvider for SOGPS / R6X9 temporary Connect -> Set Location -> Disconnect flow.
/// Establishes a split-tunnel virtual interface routed to the VPS / WireGuard gateway so
/// pymobiledevice3 on the VPS can reach the device's RSD interface, then shuts down cleanly
/// when the host app invokes `stopVPNTunnel()`.
final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let tunnelQueue = DispatchQueue(label: "com.mjro7.sogps.tunnel.queue", qos: .userInitiated)
    private var uplinkConnection: NWConnection?
    private var isTunnelActive = false

    override func startTunnel(
        options: [String: NSObject]?,
        completionHandler: @escaping (Error?) -> Void
    ) {
        let protoConfig = (protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration ?? [:]

        let remoteHost = (options?["serverHost"] as? String)
            ?? (protoConfig["serverHost"] as? String)
            ?? "185.227.69.163"
        let tunnelPortValue = (options?["tunnelPort"] as? Int)
            ?? (protoConfig["tunnelPort"] as? Int)
            ?? 51820
        let localTunnelIP = (protoConfig["tunnelLocalIP"] as? String) ?? "10.66.66.2"
        let subnetMask = (protoConfig["tunnelSubnetMask"] as? String) ?? "255.255.255.0"
        let dnsServer = (protoConfig["dnsServer"] as? String) ?? "1.1.1.1"
        let mtuValue = (protoConfig["mtu"] as? Int) ?? 1280

        let networkSettings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: remoteHost)
        networkSettings.mtu = NSNumber(value: mtuValue)

        let ipv4Settings = NEIPv4Settings(addresses: [localTunnelIP], subnetMasks: [subnetMask])
        // Split-tunnel route: route VPN subnet + VPS host through the tunnel so RSD traffic reaches VPS cleanly
        var includedRoutes: [NEIPv4Route] = [
            NEIPv4Route(destinationAddress: "10.66.66.0", subnetMask: subnetMask)
        ]
        if isIPv4Address(remoteHost) {
            includedRoutes.append(NEIPv4Route(destinationAddress: remoteHost, subnetMask: "255.255.255.255"))
        }
        ipv4Settings.includedRoutes = includedRoutes
        networkSettings.ipv4Settings = ipv4Settings

        let dnsSettings = NEDNSSettings(servers: [dnsServer])
        networkSettings.dnsSettings = dnsSettings

        setTunnelNetworkSettings(networkSettings) { [weak self] error in
            guard let self = self else {
                completionHandler(error)
                return
            }
            if let error = error {
                completionHandler(error)
                return
            }

            self.isTunnelActive = true
            self.startUplinkChannel(host: remoteHost, port: UInt16(max(1, min(65535, tunnelPortValue))))
            self.startPacketReadLoop()
            completionHandler(nil)
        }
    }

    override func stopTunnel(
        with reason: NEProviderStopReason,
        completionHandler: @escaping () -> Void
    ) {
        isTunnelActive = false
        uplinkConnection?.stateUpdateHandler = nil
        uplinkConnection?.cancel()
        uplinkConnection = nil
        completionHandler()
    }

    override func handleAppMessage(
        _ messageData: Data,
        completionHandler: ((Data?) -> Void)?
    ) {
        let message = String(data: messageData, encoding: .utf8) ?? ""
        if message == "STATUS" {
            let reply = isTunnelActive ? "CONNECTED" : "DISCONNECTED"
            completionHandler?(Data(reply.utf8))
            return
        }
        completionHandler?(Data("OK".utf8))
    }

    // MARK: - Uplink UDP Channel (WireGuard / Tunnel Gateway Relay)

    private func startUplinkChannel(host: String, port: UInt16) {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .udp)
        uplinkConnection = conn

        conn.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                self?.startUplinkReceiveLoop(on: conn)
            }
        }

        conn.start(queue: tunnelQueue)
    }

    private func startPacketReadLoop() {
        packetFlow.readPackets { [weak self] packets, _ in
            guard let self = self, self.isTunnelActive else { return }
            if let conn = self.uplinkConnection, case .ready = conn.state {
                for packet in packets {
                    conn.send(content: packet, completion: .idempotent)
                }
            }
            self.startPacketReadLoop()
        }
    }

    private func startUplinkReceiveLoop(on conn: NWConnection) {
        conn.receiveMessage { [weak self] data, _, _, error in
            guard let self = self, self.isTunnelActive else { return }
            if let payload = data, !payload.isEmpty {
                let ipVersion: NSNumber = (payload[0] >> 4) == 6 ? NSNumber(value: AF_INET6) : NSNumber(value: AF_INET)
                self.packetFlow.writePackets([payload], withProtocols: [ipVersion])
            }
            if error == nil {
                self.startUplinkReceiveLoop(on: conn)
            }
        }
    }

    private func isIPv4Address(_ value: String) -> Bool {
        var addr = in_addr()
        return value.withCString { inet_pton(AF_INET, $0, &addr) == 1 }
    }
}
