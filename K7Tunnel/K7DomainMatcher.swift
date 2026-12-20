import Darwin
import Foundation

public struct K7IPv4Subnet: Hashable, Sendable {
    public let network: UInt32
    public let mask: UInt32
    public let prefixLength: Int

    public init(ip: UInt32, prefixLength: Int) {
        let clamped = max(0, min(32, prefixLength))
        self.prefixLength = clamped
        let computedMask: UInt32 = clamped == 0 ? 0 : (UInt32.max << (32 - clamped))
        self.mask = computedMask
        self.network = ip & computedMask
    }

    public func contains(_ ip: UInt32) -> Bool {
        (ip & mask) == network
    }

    public var networkAddressString: String {
        K7DomainMatcher.ipv4String(from: network)
    }

    public var subnetMaskString: String {
        K7DomainMatcher.ipv4String(from: mask)
    }
}

/// Manages exact + wildcard domain matching (`gsp*-ssl.ls.apple.com`) as well as
/// pre-resolved IPv4 address & subnet caches (`blockedIPs`, `blockedSubnets`).
public final class K7DomainMatcher: @unchecked Sendable {
    private let lock = NSLock()
    private var domainPatterns: [String] = []
    public private(set) var blockedIPs: Set<UInt32> = []
    public private(set) var blockedSubnets: [K7IPv4Subnet] = []

    public init(patterns: [String] = K7Constants.defaultBlockedDomains) {
        updatePatterns(patterns)
    }

    public func updatePatterns(_ patterns: [String]) {
        lock.lock()
        defer { lock.unlock() }
        domainPatterns = patterns
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    /// Checks exact matches, subdomain matches, and glob wildcards (`*`), e.g. `gsp*-ssl.ls.apple.com`.
    public func isDomainBlocked(_ rawDomain: String) -> Bool {
        let domain = rawDomain
            .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\r\n"))
            .lowercased()
        guard !domain.isEmpty else { return false }

        lock.lock()
        let patterns = domainPatterns
        lock.unlock()

        for pattern in patterns {
            if pattern.contains("*") {
                if Self.matchesWildcard(domain: domain, pattern: pattern) {
                    return true
                }
            } else if domain == pattern || domain.hasSuffix("." + pattern) {
                return true
            }
        }
        return false
    }

    public func isIPBlocked(_ ipv4HostOrder: UInt32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if blockedIPs.contains(ipv4HostOrder) {
            return true
        }
        for subnet in blockedSubnets {
            if subnet.contains(ipv4HostOrder) {
                return true
            }
        }
        return false
    }

    /// Pre-resolves all configured non-wildcard domains plus wildcard probe hosts
    /// using POSIX `getaddrinfo` and populates `blockedIPs` and `blockedSubnets`.
    public func preResolveBlockedDomains() -> (ips: Set<UInt32>, subnets: [K7IPv4Subnet]) {
        lock.lock()
        let patterns = domainPatterns
        lock.unlock()

        var hostsToResolve = Set<String>()
        for pattern in patterns {
            if pattern.contains("*") {
                for probe in K7Constants.wildcardResolutionProbes {
                    if Self.matchesWildcard(domain: probe, pattern: pattern) {
                        hostsToResolve.insert(probe)
                    }
                }
            } else {
                hostsToResolve.insert(pattern)
            }
        }

        var resolvedIPs = Set<UInt32>()
        for host in hostsToResolve {
            let addrs = Self.resolveIPv4Addresses(for: host)
            resolvedIPs.formUnion(addrs)
        }

        // Build /32 exact entries and optional /24 grouping for dense Apple location clusters
        var subnets: [K7IPv4Subnet] = []
        var seenSubnets = Set<K7IPv4Subnet>()
        for ip in resolvedIPs {
            // Skip loopback / RFC1918 / virtual tunnel subnet to avoid accidental self-blocking
            let firstOctet = (ip >> 24) & 0xFF
            if firstOctet == 10 || firstOctet == 127 || firstOctet == 192 {
                continue
            }
            let exactSubnet = K7IPv4Subnet(ip: ip, prefixLength: 32)
            if seenSubnets.insert(exactSubnet).inserted {
                subnets.append(exactSubnet)
            }
        }

        lock.lock()
        blockedIPs = resolvedIPs
        blockedSubnets = subnets
        lock.unlock()

        return (resolvedIPs, subnets)
    }

    public func recordResolvedIP(_ ipv4HostOrder: UInt32) {
        let firstOctet = (ipv4HostOrder >> 24) & 0xFF
        guard firstOctet != 10 && firstOctet != 127 else { return }
        lock.lock()
        blockedIPs.insert(ipv4HostOrder)
        let subnet = K7IPv4Subnet(ip: ipv4HostOrder, prefixLength: 32)
        if !blockedSubnets.contains(subnet) {
            blockedSubnets.append(subnet)
        }
        lock.unlock()
    }

    // MARK: - Wildcard & DNS Resolution Helpers

    public static func matchesWildcard(domain: String, pattern: String) -> Bool {
        let parts = pattern.split(separator: "*", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 1 else { return domain == pattern }

        var cursor = domain.startIndex
        for (index, part) in parts.enumerated() {
            if part.isEmpty { continue }
            if index == 0 {
                guard domain.hasPrefix(part) else { return false }
                cursor = domain.index(domain.startIndex, offsetBy: part.count)
            } else if index == parts.count - 1 {
                guard domain[cursor...].hasSuffix(part) else { return false }
                return true
            } else {
                guard let range = domain[cursor...].range(of: part) else { return false }
                cursor = range.upperBound
            }
        }
        return true
    }

    public static func resolveIPv4Addresses(for host: String) -> [UInt32] {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        hints.ai_protocol = IPPROTO_UDP
        var resultList: UnsafeMutablePointer<addrinfo>?
        let status = host.withCString { cHost in
            getaddrinfo(cHost, nil, &hints, &resultList)
        }
        guard status == 0, let first = resultList else { return [] }
        defer { freeaddrinfo(first) }

        var ips: [UInt32] = []
        var pointer: UnsafeMutablePointer<addrinfo>? = first
        while let current = pointer {
            if current.pointee.ai_family == AF_INET, let sa = current.pointee.ai_addr {
                let sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                let hostOrder = UInt32(bigEndian: sin.sin_addr.s_addr)
                ips.append(hostOrder)
            }
            pointer = current.pointee.ai_next
        }
        return ips
    }

    public static func ipv4String(from hostOrder: UInt32) -> String {
        let a = (hostOrder >> 24) & 0xFF
        let b = (hostOrder >> 16) & 0xFF
        let c = (hostOrder >> 8) & 0xFF
        let d = hostOrder & 0xFF
        return "\(a).\(b).\(c).\(d)"
    }
}
