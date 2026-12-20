import Foundation

public struct K7ParsedIPv4Packet: Sendable {
    public let headerLength: Int
    public let protocolNumber: UInt8
    public let sourceIP: UInt32
    public let destinationIP: UInt32
    public let sourcePort: UInt16
    public let destinationPort: UInt16
    public let udpPayload: Data?
}

/// Low-level IPv4 / UDP / DNS packet parser and synthetic response builder
/// (`blockedReply` + `swapResponse`) with exact RFC 1071 / RFC 768 checksums.
public enum K7DNSPacketCodec {
    public static let protoTCP: UInt8 = 6
    public static let protoUDP: UInt8 = 17
    public static let dnsPort: UInt16 = 53

    /// Parses dotted IPv4 string (e.g. `"10.7.0.3"`) into host-order `UInt32`.
    public static func ipv4HostOrder(from string: String) -> UInt32 {
        let parts = string.split(separator: ".").compactMap { UInt32($0) }
        guard parts.count == 4 else { return 0 }
        return (parts[0] << 24) | (parts[1] << 16) | (parts[2] << 8) | parts[3]
    }

    /// Swaps source and destination IPv4 addresses in-place for LocalDevVPN/StosVPN-style
    /// loopback packet reflection (10.7.0.1 <-> 10.7.0.3), preserving TCP/UDP ports and recomputing
    /// the IPv4 header checksum. Because `srcIP + dstIP == dstIP + srcIP` in one's-complement math,
    /// the L4 TCP/UDP pseudo-header checksum remains valid.
    public static func swapLoopbackIPs(_ packet: Data) -> Data? {
        guard packet.count >= 20 else { return nil }
        let version = packet[packet.startIndex] >> 4
        guard version == 4 else { return nil }
        let ihl = Int(packet[packet.startIndex] & 0x0F) * 4
        guard ihl >= 20, packet.count >= ihl else { return nil }

        var out = Data(packet)
        let src = out[12..<16]
        let dst = out[16..<20]
        let srcBytes = Array(src)
        let dstBytes = Array(dst)
        out.replaceSubrange(12..<16, with: dstBytes)
        out.replaceSubrange(16..<20, with: srcBytes)

        // Zero and recompute IPv4 header checksum
        out[10] = 0
        out[11] = 0
        let ipChecksum = internetChecksum(out.subdata(in: 0..<ihl))
        writeUInt16BE(&out, offset: 10, value: ipChecksum)
        return out
    }

    /// Parses an IPv4 packet from `NEPacketTunnelFlow`.
    public static func parseIPv4(_ packet: Data) -> K7ParsedIPv4Packet? {
        guard packet.count >= 20 else { return nil }
        let version = packet[packet.startIndex] >> 4
        guard version == 4 else { return nil }

        let ihl = Int(packet[packet.startIndex] & 0x0F) * 4
        guard ihl >= 20, packet.count >= ihl else { return nil }

        let proto = packet[packet.startIndex + 9]
        let srcIP = readUInt32BE(packet, offset: 12)
        let dstIP = readUInt32BE(packet, offset: 16)

        if proto == protoUDP, packet.count >= ihl + 8 {
            let srcPort = readUInt16BE(packet, offset: ihl)
            let dstPort = readUInt16BE(packet, offset: ihl + 2)
            let udpLen = Int(readUInt16BE(packet, offset: ihl + 4))
            let payloadStart = packet.startIndex + ihl + 8
            let payloadEnd = min(packet.endIndex, packet.startIndex + ihl + max(8, udpLen))
            let payload = payloadEnd > payloadStart ? packet.subdata(in: payloadStart..<payloadEnd) : Data()

            return K7ParsedIPv4Packet(
                headerLength: ihl,
                protocolNumber: proto,
                sourceIP: srcIP,
                destinationIP: dstIP,
                sourcePort: srcPort,
                destinationPort: dstPort,
                udpPayload: payload
            )
        }

        return K7ParsedIPv4Packet(
            headerLength: ihl,
            protocolNumber: proto,
            sourceIP: srcIP,
            destinationIP: dstIP,
            sourcePort: 0,
            destinationPort: 0,
            udpPayload: nil
        )
    }

    /// Extracts the first queried domain name (QNAME) from a raw DNS query payload.
    public static func extractQueryDomain(from dnsPayload: Data) -> String? {
        guard dnsPayload.count > 12 else { return nil }
        // QR bit (MSB of byte 2) must be 0 for a DNS query
        guard (dnsPayload[dnsPayload.startIndex + 2] & 0x80) == 0 else { return nil }

        var offset = dnsPayload.startIndex + 12
        var labels: [String] = []

        while offset < dnsPayload.endIndex {
            let length = Int(dnsPayload[offset])
            if length == 0 {
                break
            }
            // Reject compression pointers in question label parsing
            if (length & 0xC0) != 0 {
                return nil
            }
            offset += 1
            guard offset + length <= dnsPayload.endIndex else { return nil }
            let slice = dnsPayload[offset..<(offset + length)]
            guard let label = String(bytes: slice, encoding: .utf8) else { return nil }
            labels.append(label)
            offset += length
        }

        guard !labels.isEmpty else { return nil }
        return labels.joined(separator: ".").lowercased()
    }

    /// Builds an immediate synthetic DNS NXDOMAIN blocked reply (`RCODE = 3`) for a DNS query payload.
    public static func blockedReply(for queryPayload: Data) -> Data? {
        guard queryPayload.count >= 12 else { return nil }

        // Locate the end of the Question section (QNAME + 0x00 + QTYPE(2) + QCLASS(2))
        var offset = queryPayload.startIndex + 12
        while offset < queryPayload.endIndex {
            let len = Int(queryPayload[offset])
            if len == 0 {
                offset += 1
                break
            }
            if (len & 0xC0) != 0 {
                offset += 2
                break
            }
            offset += 1 + len
        }
        let questionEnd = offset + 4
        guard questionEnd <= queryPayload.endIndex else { return nil }

        var reply = Data()
        reply.reserveCapacity(questionEnd - queryPayload.startIndex)

        // Transaction ID
        reply.append(queryPayload[queryPayload.startIndex])
        reply.append(queryPayload[queryPayload.startIndex + 1])
        // Flags: QR=1, Opcode=0, AA=0, TC=0, RD=1 | RA=1, Z=0, RCODE=3 (NXDOMAIN)
        reply.append(0x81)
        reply.append(0x83)
        // QDCOUNT = 1
        reply.append(0x00)
        reply.append(0x01)
        // ANCOUNT = 0, NSCOUNT = 0, ARCOUNT = 0
        reply.append(contentsOf: [0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        // Original Question section
        reply.append(queryPayload[(queryPayload.startIndex + 12)..<questionEnd])

        return reply
    }

    /// Wraps a DNS response payload into a complete IPv4+UDP packet addressed back to the
    /// original requester (swapping src/dst IP and src/dst UDP ports) with valid checksums.
    public static func swapResponse(originalPacket: Data, dnsResponsePayload: Data) -> Data? {
        guard let parsed = parseIPv4(originalPacket), parsed.protocolNumber == protoUDP else {
            return nil
        }

        let ipHeaderLen = 20
        let udpHeaderLen = 8
        let totalLen = ipHeaderLen + udpHeaderLen + dnsResponsePayload.count
        guard totalLen <= Int(UInt16.max) else { return nil }

        var out = Data(count: totalLen)

        // IPv4 Header (20 bytes)
        out[0] = 0x45 // Version 4, IHL 5
        out[1] = 0x00
        writeUInt16BE(&out, offset: 2, value: UInt16(totalLen))
        out[4] = originalPacket[originalPacket.startIndex + 4]
        out[5] = originalPacket[originalPacket.startIndex + 5]
        out[6] = 0x40 // Don't Fragment
        out[7] = 0x00
        out[8] = 64   // TTL
        out[9] = protoUDP
        out[10] = 0x00
        out[11] = 0x00
        // Swapped IPv4 addresses
        writeUInt32BE(&out, offset: 12, value: parsed.destinationIP)
        writeUInt32BE(&out, offset: 16, value: parsed.sourceIP)

        // Compute IPv4 header checksum
        let ipChecksum = internetChecksum(out.subdata(in: 0..<20))
        writeUInt16BE(&out, offset: 10, value: ipChecksum)

        // UDP Header (8 bytes) — swapped ports
        let udpLength = UInt16(udpHeaderLen + dnsResponsePayload.count)
        writeUInt16BE(&out, offset: 20, value: parsed.destinationPort)
        writeUInt16BE(&out, offset: 22, value: parsed.sourcePort)
        writeUInt16BE(&out, offset: 24, value: udpLength)
        writeUInt16BE(&out, offset: 26, value: 0)

        // Copy DNS payload
        out.replaceSubrange(28..<totalLen, with: dnsResponsePayload)

        // Compute UDP checksum over IPv4 pseudo-header + UDP header + payload
        let udpChecksum = computeUDPChecksum(
            srcIP: parsed.destinationIP,
            dstIP: parsed.sourceIP,
            udpSegment: out.subdata(in: 20..<totalLen)
        )
        writeUInt16BE(&out, offset: 26, value: udpChecksum == 0 ? 0xFFFF : udpChecksum)

        return out
    }

    // MARK: - Byte & Checksum Utilities

    private static func readUInt16BE(_ data: Data, offset: Int) -> UInt16 {
        let base = data.startIndex + offset
        return (UInt16(data[base]) << 8) | UInt16(data[base + 1])
    }

    private static func readUInt32BE(_ data: Data, offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return (UInt32(data[base]) << 24)
            | (UInt32(data[base + 1]) << 16)
            | (UInt32(data[base + 2]) << 8)
            | UInt32(data[base + 3])
    }

    private static func writeUInt16BE(_ data: inout Data, offset: Int, value: UInt16) {
        data[offset] = UInt8((value >> 8) & 0xFF)
        data[offset + 1] = UInt8(value & 0xFF)
    }

    private static func writeUInt32BE(_ data: inout Data, offset: Int, value: UInt32) {
        data[offset] = UInt8((value >> 24) & 0xFF)
        data[offset + 1] = UInt8((value >> 16) & 0xFF)
        data[offset + 2] = UInt8((value >> 8) & 0xFF)
        data[offset + 3] = UInt8(value & 0xFF)
    }

    private static func internetChecksum(_ data: Data) -> UInt16 {
        var sum: UInt32 = 0
        var i = data.startIndex
        while i + 1 < data.endIndex {
            let word = (UInt32(data[i]) << 8) | UInt32(data[i + 1])
            sum &+= word
            i += 2
        }
        if i < data.endIndex {
            sum &+= UInt32(data[i]) << 8
        }
        while (sum >> 16) != 0 {
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        return ~UInt16(sum & 0xFFFF)
    }

    private static func computeUDPChecksum(srcIP: UInt32, dstIP: UInt32, udpSegment: Data) -> UInt16 {
        var pseudo = Data(capacity: 12 + udpSegment.count)
        var s = srcIP.bigEndian
        var d = dstIP.bigEndian
        withUnsafeBytes(of: &s) { pseudo.append(contentsOf: $0) }
        withUnsafeBytes(of: &d) { pseudo.append(contentsOf: $0) }
        pseudo.append(0x00)
        pseudo.append(protoUDP)
        var len = UInt16(udpSegment.count).bigEndian
        withUnsafeBytes(of: &len) { pseudo.append(contentsOf: $0) }
        pseudo.append(udpSegment)
        return internetChecksum(pseudo)
    }
}
