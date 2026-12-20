import Combine
import Foundation
import SwiftUI

public enum R6X9Language: String, CaseIterable, Identifiable, Sendable {
    case ar = "ar"
    case en = "en"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ar: return "العربية"
        case .en: return "English"
        }
    }

    public var shortCode: String {
        switch self {
        case .ar: return "AR"
        case .en: return "EN"
        }
    }

    public var layoutDirection: LayoutDirection {
        switch self {
        case .ar: return .rightToLeft
        case .en: return .leftToRight
        }
    }
}

public enum R6X9TextKey {
    // First-launch language screen
    case chooseLanguageTitle
    case chooseLanguageSubtitle

    // Top bar & status
    case vpnOn
    case vpnOff
    case vpnStarting
    case paired
    case unpaired
    case languageToggle

    // Search
    case searchPlaceholder
    case searching
    case noSearchResults
    case googleLinkError
    case coordinatesDetected
    case clearSearch

    // Map & Dock
    case targetPin
    case activeLocation
    case startSimulation
    case stopSimulation
    case saveLocation
    case savedLocations
    case centerOnPin
    case mapStyle
    case simulatedPinLabel
    case targetPinLabel
    case vpnRequiredHint

    // Save Location dialog
    case saveDialogTitle
    case saveDialogMessage
    case saveNamePlaceholder
    case saveAction
    case cancelAction
    case locationSavedBanner

    // Saved Locations sheet
    case savedSheetTitle
    case savedEmptyTitle
    case savedEmptySubtitle
    case deleteAction
    case doneAction

    // Settings / Info sheet (simple)
    case settingsTitle
    case pairingStatusLabel
    case pairingRecordLabel
    case pairingBundledReady
    case pairingMissingHint
    case importPairingButton
    case tunnelSectionTitle
    case tunnelEnable
    case tunnelDisconnect
    case tunnelInterfaceLabel
    case dnsBlocked
    case ipBlocked
    case dnsForwarded
    case cachedIPs
    case blockedDomainsTitle
    case resetDefaults
    case addDomainPlaceholder
    case addAction
    case languageSectionTitle
    case clearLogs
    case noTunnelLogs
    case filterLogTitle
    case modesTitle
    case modeStatic
    case modeRoute
    case modeJitter
    case modeSchedule
    case routeWaypointsToggle
}

@MainActor
public final class R6X9Localization: ObservableObject {
    private enum StorageKeys {
        static let language = "r6x9.selectedLanguage"
        static let hasChosen = "r6x9.hasSelectedLanguage"
    }

    @Published public private(set) var language: R6X9Language
    @Published public private(set) var hasSelectedLanguage: Bool

    public var layoutDirection: LayoutDirection {
        language.layoutDirection
    }

    public init() {
        let savedRaw = UserDefaults.standard.string(forKey: StorageKeys.language)
        self.language = R6X9Language(rawValue: savedRaw ?? "") ?? .ar
        self.hasSelectedLanguage = UserDefaults.standard.bool(forKey: StorageKeys.hasChosen)
    }

    public func select(_ newLanguage: R6X9Language) {
        language = newLanguage
        hasSelectedLanguage = true
        UserDefaults.standard.set(newLanguage.rawValue, forKey: StorageKeys.language)
        UserDefaults.standard.set(true, forKey: StorageKeys.hasChosen)
        R6X9DiscordLogger.shared.log(.ui, "Language selected: \(newLanguage.rawValue)")
    }

    public func toggleLanguage() {
        select(language == .ar ? .en : .ar)
    }

    public func t(_ key: R6X9TextKey) -> String {
        switch language {
        case .ar: return arabic(key)
        case .en: return english(key)
        }
    }

    private func arabic(_ key: R6X9TextKey) -> String {
        switch key {
        case .chooseLanguageTitle: return "اختر اللغة"
        case .chooseLanguageSubtitle: return "يمكنك تغيير اللغة في أي وقت من داخل التطبيق"
        case .vpnOn: return "متصل"
        case .vpnOff: return "متوقف"
        case .vpnStarting: return "جارٍ الاتصال"
        case .paired: return "مقترن"
        case .unpaired: return "غير مقترن"
        case .languageToggle: return "EN"
        case .searchPlaceholder: return "ابحث عن مدينة، مكان، إحداثيات أو رابط قوقل ماب"
        case .searching: return "جارٍ البحث..."
        case .noSearchResults: return "لم يتم العثور على نتائج"
        case .googleLinkError: return "تعذّر استخراج الإحداثيات من الرابط"
        case .coordinatesDetected: return "الانتقال إلى الإحداثيات"
        case .clearSearch: return "مسح"
        case .targetPin: return "الموقع المحدد"
        case .activeLocation: return "الموقع النشط"
        case .startSimulation: return "تشغيل الموقع"
        case .stopSimulation: return "إيقاف الموقع"
        case .saveLocation: return "حفظ"
        case .savedLocations: return "المحفوظ"
        case .centerOnPin: return "توسيط"
        case .mapStyle: return "نمط الخريطة"
        case .simulatedPinLabel: return "نشط"
        case .targetPinLabel: return "الهدف"
        case .vpnRequiredHint: return "شغّل الـ VPN ثم اضغط «تشغيل الموقع»"
        case .saveDialogTitle: return "حفظ الموقع"
        case .saveDialogMessage: return "اكتب اسماً للموقع للرجوع إليه لاحقاً"
        case .saveNamePlaceholder: return "مثال: البيت، الدوام، جدة..."
        case .saveAction: return "حفظ"
        case .cancelAction: return "إلغاء"
        case .locationSavedBanner: return "تم حفظ الموقع"
        case .savedSheetTitle: return "المواقع المحفوظة"
        case .savedEmptyTitle: return "لا توجد مواقع محفوظة"
        case .savedEmptySubtitle: return "حدد أي نقطة على الخريطة واضغط «حفظ» لإضافتها هنا."
        case .deleteAction: return "حذف"
        case .doneAction: return "تم"
        case .settingsTitle: return "الإعدادات والنفق"
        case .pairingStatusLabel: return "حالة الاقتران"
        case .pairingRecordLabel: return "ملف الاقتران"
        case .pairingBundledReady: return "ملف الاقتران مفعّل تلقائياً وجاهز للتشغيل"
        case .pairingMissingHint: return "لم يتم العثور على ملف اقتران محقون. احقنه بأداة r6x9 أو استورده يدوياً."
        case .importPairingButton: return "استيراد ملف اقتران يدوياً"
        case .tunnelSectionTitle: return "نفق الحماية r6x9Tunnel (VPN)"
        case .tunnelEnable: return "تشغيل VPN"
        case .tunnelDisconnect: return "إيقاف VPN"
        case .tunnelInterfaceLabel: return "الواجهة الافتراضية"
        case .dnsBlocked: return "DNS محظور"
        case .ipBlocked: return "IP محظور"
        case .dnsForwarded: return "DNS مُمرّر"
        case .cachedIPs: return "عناوين محفوظة"
        case .blockedDomainsTitle: return "النطاقات المحظورة"
        case .resetDefaults: return "استعادة الافتراضي"
        case .addDomainPlaceholder: return "أضف نطاقاً (مثال: gs-loc.apple.com)"
        case .addAction: return "إضافة"
        case .languageSectionTitle: return "اللغة / Language"
        case .clearLogs: return "مسح"
        case .noTunnelLogs: return "لا توجد سجلات بعد"
        case .filterLogTitle: return "سجل الفلتر"
        case .modesTitle: return "أوضاع الحركة"
        case .modeStatic: return "ثابت"
        case .modeRoute: return "مسار"
        case .modeJitter: return "حركة عشوائية"
        case .modeSchedule: return "مجدول"
        case .routeWaypointsToggle: return "اضغط الخريطة لإضافة نقاط المسار"
        }
    }

    private func english(_ key: R6X9TextKey) -> String {
        switch key {
        case .chooseLanguageTitle: return "Choose Language"
        case .chooseLanguageSubtitle: return "You can switch languages anytime inside the app"
        case .vpnOn: return "VPN On"
        case .vpnOff: return "VPN Off"
        case .vpnStarting: return "Connecting"
        case .paired: return "Paired"
        case .unpaired: return "Not Paired"
        case .languageToggle: return "عربي"
        case .searchPlaceholder: return "Search city, place, coordinates, or Google Maps link"
        case .searching: return "Searching..."
        case .noSearchResults: return "No places found"
        case .googleLinkError: return "Could not extract coordinates from link"
        case .coordinatesDetected: return "Jump to coordinates"
        case .clearSearch: return "Clear"
        case .targetPin: return "SELECTED PIN"
        case .activeLocation: return "ACTIVE LOCATION"
        case .startSimulation: return "Start Location"
        case .stopSimulation: return "Stop Location"
        case .saveLocation: return "Save"
        case .savedLocations: return "Saved"
        case .centerOnPin: return "Center"
        case .mapStyle: return "Map Style"
        case .simulatedPinLabel: return "Active"
        case .targetPinLabel: return "Target"
        case .vpnRequiredHint: return "Turn on VPN, then tap Start Location"
        case .saveDialogTitle: return "Save Location"
        case .saveDialogMessage: return "Enter a name for this location"
        case .saveNamePlaceholder: return "e.g. Home, Office, Jeddah..."
        case .saveAction: return "Save"
        case .cancelAction: return "Cancel"
        case .locationSavedBanner: return "Location saved"
        case .savedSheetTitle: return "Saved Locations"
        case .savedEmptyTitle: return "No Saved Locations"
        case .savedEmptySubtitle: return "Drop a pin on the map and tap Save to add it here."
        case .deleteAction: return "Delete"
        case .doneAction: return "Done"
        case .settingsTitle: return "Settings & VPN"
        case .pairingStatusLabel: return "Pairing Status"
        case .pairingRecordLabel: return "Pairing Record"
        case .pairingBundledReady: return "Bundled pairing file loaded automatically and ready"
        case .pairingMissingHint: return "No bundled pairing file found. Inject via r6x9 tool or import manually."
        case .importPairingButton: return "Import Pairing File Manually"
        case .tunnelSectionTitle: return "r6x9Tunnel VPN"
        case .tunnelEnable: return "Enable VPN"
        case .tunnelDisconnect: return "Disconnect VPN"
        case .tunnelInterfaceLabel: return "Virtual Interface"
        case .dnsBlocked: return "DNS Blocked"
        case .ipBlocked: return "IP Blocked"
        case .dnsForwarded: return "DNS Forwarded"
        case .cachedIPs: return "Cached IPs"
        case .blockedDomainsTitle: return "Blocked Domains"
        case .resetDefaults: return "Reset"
        case .addDomainPlaceholder: return "Add domain (e.g. gs-loc.apple.com)"
        case .addAction: return "Add"
        case .languageSectionTitle: return "Language / اللغة"
        case .clearLogs: return "Clear"
        case .noTunnelLogs: return "No tunnel logs yet"
        case .filterLogTitle: return "Filter Log"
        case .modesTitle: return "Movement Modes"
        case .modeStatic: return "Static"
        case .modeRoute: return "Route"
        case .modeJitter: return "Jitter"
        case .modeSchedule: return "Schedule"
        case .routeWaypointsToggle: return "Tap map to add route waypoints"
        }
    }
}
