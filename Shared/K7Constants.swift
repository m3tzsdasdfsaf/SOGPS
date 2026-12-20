import Foundation

public enum K7Constants {
    public static let appBundleIdentifier = "com.k7location.app"
    public static let tunnelBundleIdentifier = "com.k7location.app.tunnel"
    public static let appGroupIdentifier = "group.com.k7location.shared"

    // MARK: - Anti-Snapback + Local Loopback Virtual Interface (K7Tunnel)
    public static let tunnelLocalIP = "10.7.0.1"
    public static let tunnelVirtualDNSIP = "10.7.0.2"
    /// Virtual loopback peer IP inside 10.7.0.0/24 routed back to the iPhone's own lockdownd/CoreDeviceProxy (port 62078+).
    public static let tunnelLoopbackPeerIP = "10.7.0.3"
    public static let lockdowndPort: UInt16 = 62078
    public static let tunnelSubnetMask = "255.255.255.0"
    public static let tunnelSubnetAddress = "10.7.0.0"
    public static let upstreamDNSPrimary = "1.1.1.1"
    public static let upstreamDNSSecondary = "8.8.8.8"
    public static let tunnelMTU = 1400

    // MARK: - Default Blocked Apple Location Verification Domains
    public static let defaultBlockedDomains: [String] = [
        "gs-loc.apple.com",
        "gs-loc-cn.apple.com",
        "wifiscan.apple.com",
        "locus.apple.com",
        "crowd-sourced-data.apple.com",
        "gsp*-ssl.ls.apple.com"
    ]

    /// Concrete hostnames pre-resolved on tunnel startup to seed IP-level blocking
    /// for wildcard rules such as `gsp*-ssl.ls.apple.com`.
    public static let wildcardResolutionProbes: [String] = [
        "gsp10-ssl.ls.apple.com",
        "gsp13-ssl.ls.apple.com",
        "gsp36-ssl.ls.apple.com",
        "gsp57-ssl.ls.apple.com",
        "gsp64-ssl.ls.apple.com",
        "gsp85-ssl.ls.apple.com"
    ]

    // MARK: - Bonjour Service Types
    public static let remotePairingBonjourType = "_remotepairing-pairable-host._tcp"
    public static let carKitIAP2BonjourType = "_k7-iap2._tcp"

    // MARK: - UserNotifications
    public static let pairingNotificationCategory = "K7_REMOTE_PAIRING_CATEGORY"
    public static let pairingNotificationActionInput = "K7_PAIRING_CODE_INPUT"

    // MARK: - Default Coordinate (Tokyo Station)
    public static let defaultLatitude: Double = 35.681236
    public static let defaultLongitude: Double = 139.767125
}
