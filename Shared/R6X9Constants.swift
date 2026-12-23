//
//  R6X9Constants.swift
//  r6x9
//

import Foundation

public enum R6X9Constants {
    public static let appBundleIdentifier = "com.r6x9.app"
    public static let tunnelBundleIdentifier = "com.r6x9.app.tunnel"
    public static let appGroupIdentifier = "group.com.r6x9.shared"

    /// Dynamically resolves the active app bundle identifier (supports UDID re-signing stores
    /// that rewrite CFBundleIdentifier at install time).
    public static var resolvedAppBundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? appBundleIdentifier
    }

    /// Dynamically resolves the embedded `r6x9Tunnel.appex` bundle identifier from `PlugIns/`,
    /// falling back to `<appBundleID>.tunnel`. Fixes tunnel profile mismatches after UDID re-signing.
    public static var resolvedTunnelBundleIdentifier: String {
        if let plugInsURL = Bundle.main.builtInPlugInsURL,
           let items = try? FileManager.default.contentsOfDirectory(
               at: plugInsURL,
               includingPropertiesForKeys: nil,
               options: [.skipsHiddenFiles]
           ) {
            for item in items where item.pathExtension.lowercased() == "appex" {
                if let extBundle = Bundle(url: item),
                   let extID = extBundle.bundleIdentifier,
                   !extID.isEmpty {
                    return extID
                }
            }
        }
        return "\(resolvedAppBundleIdentifier).tunnel"
    }

    // MARK: - Anti-Snapback + Local Loopback Virtual Interface (r6x9Tunnel)
    public static let tunnelLocalIP = "10.7.0.1"
    public static let tunnelVirtualDNSIP = "10.7.0.2"
    public static let tunnelLoopbackPeerIP = "10.7.0.3"
    public static let lockdowndPort: UInt16 = 62078
    public static let preferredPairingPort: UInt16 = 51858
    public static let tunnelSubnetMask = "255.255.255.0"
    public static let tunnelSubnetAddress = "10.7.0.0"
    public static let upstreamDNSPrimary = "8.8.8.8"
    public static let upstreamDNSSecondary = "1.1.1.1"
    public static let tunnelMTU = 1400

    /// Scoped DNS match domains so `r6x9Tunnel` intercepts ALL Apple `locationd` Wi-Fi / Cell /
    /// Telemetry DNS lookups inside `utun` without blocking `map*.apple.com` or `tile*.apple.com`.
    public static let tunnelDNSMatchDomains: [String] = [
        "gs-loc.apple.com",
        "gs-loc-cn.apple.com",
        "gs-loc-new.apple.com",
        "ls.apple.com",
        "location.apple.com",
        "cl.apple.com",
        "cl1.apple.com",
        "cl2.apple.com",
        "cl3.apple.com",
        "cl4.apple.com",
        "cl5.apple.com",
        "iphone-ld.apple.com",
        "iphone-ld.origin-apple.com.akadns.net",
        "ls-apple.com.akadns.net",
        "wifiscan.apple.com",
        "locus.apple.com",
        "locus-cn.apple.com",
        "crowd-sourced-data.apple.com",
        "crowd-sourced-data-cn.apple.com",
        "wps.apple.com",
        "wps-cn.apple.com",
        "loc.apple.com",
        "dispatcher.is.autonavi.com"
    ]

    /// Explicitly preserved map tile host patterns so MapKit renders smoothly and fast.
    public static let preservedMapTileDomains: [String] = [
        "map*.apple.com",
        "tile*.apple.com"
    ]

    // MARK: - Complete Blocked Apple Location / Cell / Wi-Fi / Telemetry Domains
    public static let defaultBlockedDomains: [String] = [
        // Priority 1: Core Apple location, cell-tower, and Wi-Fi screening endpoints
        "gs-loc.apple.com",
        "gs-loc-cn.apple.com",
        "gs-loc-new.apple.com",
        "gs-loc*.apple.com",
        "gs-loc.ls-apple.com.akadns.net",
        "ls.apple.com",
        "*.ls.apple.com",
        "location.apple.com",
        "gsp*.ls.apple.com",
        "gsp-ssl.ls.apple.com",
        "gsp-ssl.ls-apple.com.akadns.net",
        "cl*.apple.com",
        "cl1.apple.com",
        "cl2.apple.com",
        "cl3.apple.com",
        "cl4.apple.com",
        "cl5.apple.com",
        "cl.apple.com",
        "iphone-ld.apple.com",
        "iphone-ld.origin-apple.com.akadns.net",
        "wifiscan.apple.com",
        "locus.apple.com",
        "locus-cn.apple.com",
        "crowd-sourced-data.apple.com",
        "crowd-sourced-data-cn.apple.com",

        // Priority 2: Auxiliary fallback & location telemetry domains
        "wps.apple.com",
        "wps-cn.apple.com",
        "loc.apple.com",
        "gspe*.ls.apple.com",
        "gspe1-ssl.ls.apple.com",
        "gspe11-2-ssl.ls.apple.com",
        "gspe19-ssl.ls.apple.com",
        "gspe21-ssl.ls.apple.com",
        "gspe35-ssl.ls.apple.com",
        "gspe79-ssl.ls.apple.com",
        "gspe85-ssl.ls.apple.com",
        "poly.ls.apple.com",
        "dispatcher.is.autonavi.com"
    ]

    /// Concrete hostnames pre-resolved at tunnel startup to populate IPv4 `/32` routes in `utun`
    /// so direct IP connections on ports 443/80 receive immediate TCP RST / ICMP Unreachable.
    public static let wildcardResolutionProbes: [String] = [
        "gs-loc.apple.com",
        "gs-loc-cn.apple.com",
        "gs-loc-new.apple.com",
        "gs-loc.ls-apple.com.akadns.net",
        "ls.apple.com",
        "location.apple.com",
        "gsp-ssl.ls.apple.com",
        "gsp-ssl.ls-apple.com.akadns.net",
        "gsp10-ssl.ls.apple.com",
        "gsp11-ssl.ls.apple.com",
        "gsp13-ssl.ls.apple.com",
        "gsp36-ssl.ls.apple.com",
        "gsp57-ssl.ls.apple.com",
        "gsp64-ssl.ls.apple.com",
        "gsp85-ssl.ls.apple.com",
        "cl.apple.com",
        "cl1.apple.com",
        "cl2.apple.com",
        "cl3.apple.com",
        "cl4.apple.com",
        "cl5.apple.com",
        "iphone-ld.apple.com",
        "iphone-ld.origin-apple.com.akadns.net",
        "wps.apple.com",
        "wps-cn.apple.com",
        "loc.apple.com",
        "gspe1-ssl.ls.apple.com",
        "gspe11-2-ssl.ls.apple.com",
        "gspe19-ssl.ls.apple.com",
        "gspe21-ssl.ls.apple.com",
        "gspe35-ssl.ls.apple.com",
        "gspe79-ssl.ls.apple.com",
        "gspe85-ssl.ls.apple.com",
        "poly.ls.apple.com",
        "dispatcher.is.autonavi.com"
    ]

    // MARK: - Bonjour Service Types
    public static let remotePairingClientBonjourType = "_remotepairing._tcp"
    public static let remotePairingHostBonjourType = "_remotepairing-pairable-host._tcp"
    public static let remotePairingManualBonjourType = "_remotepairing-manual-pairing._tcp"
    public static let carKitIAP2BonjourType = "_r6x9-iap2._tcp"

    // MARK: - UserNotifications
    public static let pairingNotificationCategory = "R6X9_REMOTE_PAIRING_CATEGORY"
    public static let pairingNotificationActionInput = "R6X9_PAIRING_CODE_INPUT"

    // MARK: - Bundled Assets
    public static let bundledPairingResourceName = "r6x9_bundled_pairing"
    public static let bundledPairingResourceExtension = "plist"
    public static let bundledLogoResourceName = "r6x9"
    public static let bundledLogoResourceExtension = "jpg"

    // MARK: - Default Coordinate (Riyadh)
    public static let defaultLatitude: Double = 24.713552
    public static let defaultLongitude: Double = 46.675296
}
