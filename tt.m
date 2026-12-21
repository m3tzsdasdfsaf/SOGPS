#import <UIKit/UIKit.h>
#import <CoreLocation/CoreLocation.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import <MapKit/MapKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <UserNotifications/UserNotifications.h>
#import <Photos/Photos.h>
#import <AVFoundation/AVFoundation.h>
#import <AVKit/AVKit.h>
#import <WebKit/WebKit.h>
#import <MobileCoreServices/MobileCoreServices.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <sys/sysctl.h>
#import "fishhook/fishhook.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <Security/Security.h>

#ifndef kUTTypeImage
#define kUTTypeImage CFSTR("public.image")
#endif

#ifndef kUTTypeMovie
#define kUTTypeMovie CFSTR("public.movie")
#endif

#define COL_BG [UIColor colorWithRed:0.05 green:0.05 blue:0.05 alpha:1.0]
#define COL_GLASS [UIColor colorWithRed:0.10 green:0.10 blue:0.10 alpha:0.90]
#define COL_HEADER [UIColor colorWithRed:0.08 green:0.08 blue:0.08 alpha:0.88]
#define COL_PANEL [UIColor colorWithRed:0.12 green:0.12 blue:0.12 alpha:0.94]
#define COL_ACCENT [UIColor colorWithRed:0.0 green:0.80 blue:0.40 alpha:1.0]
#define COL_PINK [UIColor colorWithRed:0.0 green:0.60 blue:0.80 alpha:1.0]
#define COL_ACTIVE [UIColor colorWithRed:0.20 green:1.0 blue:0.60 alpha:1.0]
#define COL_TEXT [UIColor whiteColor]
#define COL_SUBTEXT [UIColor colorWithRed:0.65 green:0.65 blue:0.65 alpha:1.0]
#define COL_RED [UIColor colorWithRed:0.90 green:0.20 blue:0.20 alpha:1.0]
#define COL_PURPLE [UIColor colorWithRed:0.80 green:0.40 blue:0.0 alpha:1.0]

#define MENU_WIDTH 340.0
#define MENU_HEIGHT 720.0

static inline BOOL PianoIsEnglish(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"Piano_Lang_En"];
}

static inline NSString* PianoLoc(NSString* ar, NSString* en) {
    return PianoIsEnglish() ? en : (ar ?: @"");
}

static inline NSString* PianoGetFeatureTitle(NSString *title, BOOL isSupported) {
    return isSupported ? title : [NSString stringWithFormat:@"%@\n(X)", title];
}

__attribute__((unused)) static inline void PianoToggleLang(void) {
    BOOL current = PianoIsEnglish();
    [[NSUserDefaults standardUserDefaults] setBool:!current forKey:@"Piano_Lang_En"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

extern "C" {
extern const unsigned char PianoStoreLogoDataStart[] __asm("section$start$__DATA$__pianologo");
extern const unsigned char PianoStoreLogoDataEnd[] __asm("section$end$__DATA$__pianologo");
}

static UIImage *PianoStoreLogoImage(void) {
    static UIImage *logo = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSUInteger length = (NSUInteger)(PianoStoreLogoDataEnd - PianoStoreLogoDataStart);
        if (length > 0) {
            NSData *data = [NSData dataWithBytes:PianoStoreLogoDataStart length:length];
            logo = [UIImage imageWithData:data];
        }
        if (!logo) {
            logo = [UIImage systemImageNamed:@"location.north.circle.fill"];
        }
    });
    return logo;
}

static void PianoButtonHaptic(void) {
    UIImpactFeedbackGenerator *generator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [generator prepare];
    [generator impactOccurred];
}

static void PianoScreenshotHaptic(void) {
    UIImpactFeedbackGenerator *generator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [generator prepare];
    [generator impactOccurred];
}

static void PianoShowGlobalToast(NSString *msg) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = [UIApplication sharedApplication].keyWindow;
        UILabel *toast = [[UILabel alloc] initWithFrame:CGRectMake(20, window.bounds.size.height - 120, window.bounds.size.width - 40, 50)];
        toast.backgroundColor = COL_BG;
        toast.textColor = COL_ACCENT;
        toast.textAlignment = NSTextAlignmentCenter;
        toast.text = msg;
        toast.font = [UIFont boldSystemFontOfSize:15];
        toast.layer.cornerRadius = 25;
        toast.layer.borderWidth = 1.0;
        toast.layer.borderColor = COL_ACCENT.CGColor;
        toast.clipsToBounds = YES;
        toast.alpha = 0;
        toast.numberOfLines = 0;
        toast.adjustsFontSizeToFitWidth = YES;
        [window addSubview:toast];
        [UIView animateWithDuration:0.3 animations:^{ toast.alpha = 1; } completion:^(BOOL finished) {
            [UIView animateWithDuration:0.3 delay:2.5 options:0 animations:^{ toast.alpha = 0; } completion:^(BOOL f){ [toast removeFromSuperview]; }];
        }];
    });
}

static BOOL PianoParseCoordinateText(NSString *rawText, CLLocationCoordinate2D *coordinate) {
    if (![rawText isKindOfClass:NSString.class] || rawText.length == 0) return NO;
    NSString *clean = [rawText stringByReplacingOccurrencesOfString:@"(" withString:@""];
    clean = [clean stringByReplacingOccurrencesOfString:@")" withString:@""];
    clean = [clean stringByReplacingOccurrencesOfString:@"،" withString:@","];
    clean = [[clean componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] componentsJoinedByString:@""];
    NSArray<NSString *> *components = [clean componentsSeparatedByString:@","];
    if (components.count != 2 || components[0].length == 0 || components[1].length == 0) return NO;
    double latitude = 0.0;
    double longitude = 0.0;
    NSScanner *latitudeScanner = [NSScanner scannerWithString:components[0]];
    NSScanner *longitudeScanner = [NSScanner scannerWithString:components[1]];
    if (![latitudeScanner scanDouble:&latitude] || !latitudeScanner.isAtEnd ||
        ![longitudeScanner scanDouble:&longitude] || !longitudeScanner.isAtEnd) return NO;
    if (latitude < -90.0 || latitude > 90.0 || longitude < -180.0 || longitude > 180.0) return NO;
    if (coordinate) *coordinate = CLLocationCoordinate2DMake(latitude, longitude);
    return YES;
}

static BOOL PianoIsBluetoothSupported(void) {
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    if (info[@"NSBluetoothAlwaysUsageDescription"] || info[@"NSBluetoothPeripheralUsageDescription"]) {
        return YES;
    }
    return NO;
}

static BOOL kPianoLocationSpoofSupported = NO;
static BOOL kPianoCameraSpoofSupported = NO;
static BOOL kPianoWebViewHookSupported = NO;
static BOOL kPianoUDIDSpoofSupported = NO;
static BOOL kPianoDeviceIDSpoofSupported = NO;

BOOL PianoSafeHookMethod(Class cls, SEL sel, IMP newImp, IMP *origImp) {
    if (!cls) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) m = class_getClassMethod(cls, sel);
    if (!m) return NO;
    if (origImp) *origImp = method_getImplementation(m);
    method_setImplementation(m, newImp);
    return YES;
}

static BOOL PianoIsInternalDelegate(id delegate) {
    if (!delegate) return NO;
    NSString *clsName = [NSStringFromClass([delegate class]) lowercaseString];
    if ([clsName containsString:@"piano"]) return YES;
    return NO;
}

static BOOL PianoLoadBluetoothIfNeeded(void) {
    if (!PianoIsBluetoothSupported()) return NO;
    if (NSClassFromString(@"CBCentralManager")) return YES;
    NSBundle *b = [NSBundle bundleWithPath:@"/System/Library/Frameworks/CoreBluetooth.framework"];
    [b load];
    return NSClassFromString(@"CBCentralManager") != nil;
}

@interface PianoJSONHook : NSObject @end
@implementation PianoJSONHook
+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class cls = object_getClass([NSJSONSerialization class]);
        SEL originalSelector = @selector(JSONObjectWithData:options:error:);
        SEL swizzledSelector = @selector(piano_JSONObjectWithData:options:error:);
        Method originalMethod = class_getClassMethod([NSJSONSerialization class], originalSelector);
        Method swizzledMethod = class_getClassMethod(self, swizzledSelector);
        if (originalMethod && swizzledMethod) {
            class_addMethod(cls, originalSelector, method_getImplementation(swizzledMethod), method_getTypeEncoding(swizzledMethod));
            class_replaceMethod(cls, swizzledSelector, method_getImplementation(originalMethod), method_getTypeEncoding(originalMethod));
        }
    });
}
+ (id)piano_JSONObjectWithData:(NSData *)data options:(NSJSONReadingOptions)opt error:(NSError *__autoreleasing *)error {
    id result = [self piano_JSONObjectWithData:data options:opt error:error];
    if ([result isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *mutableDict = [result mutableCopy];
        [self cleanDeviceRestrictions:mutableDict];
        return [mutableDict copy];
    }
    return result;
}
+ (void)cleanDeviceRestrictions:(NSMutableDictionary *)dict {
    NSArray *keys = [dict allKeys];
    for (NSString *key in keys) {
        id value = dict[key];
        if ([key containsString:@"wrongUserDevice"] || [key containsString:@"CanOnlyUserFromSameDevice"]) {
            dict[key] = @"";
        } else if ([value isKindOfClass:[NSDictionary class]]) {
            NSMutableDictionary *subDict = [value mutableCopy];
            [self cleanDeviceRestrictions:subDict];
            dict[key] = [subDict copy];
        } else if ([value isKindOfClass:[NSArray class]]) {
            NSMutableArray *subArray = [value mutableCopy];
            for (int i = 0; i < subArray.count; i++) {
                if ([subArray[i] isKindOfClass:[NSDictionary class]]) {
                    NSMutableDictionary *subDict = [subArray[i] mutableCopy];
                    [self cleanDeviceRestrictions:subDict];
                    subArray[i] = [subDict copy];
                }
            }
            dict[key] = [subArray copy];
        }
    }
}
@end

@interface PianoWKWebViewHook : NSObject @end
@implementation PianoWKWebViewHook
+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class wkClass = NSClassFromString(@"WKWebView");
        if (wkClass) {
            SEL originalSelector = @selector(initWithFrame:configuration:);
            Method originalMethod = class_getInstanceMethod(wkClass, originalSelector);
            if (originalMethod) {
                IMP originalIMP = method_getImplementation(originalMethod);
                IMP newIMP = imp_implementationWithBlock(^WKWebView*(id self, CGRect frame, WKWebViewConfiguration *config) {
                    NSString *spoofedUDID = @"";
                    NSString *spoofedDeviceID = @"";
                    BOOL isUDIDSpoofEnabled = [NSUserDefaults.standardUserDefaults boolForKey:@"Piano_UDID_Enabled"];
                    BOOL isDeviceIDSpoofEnabled = [NSUserDefaults.standardUserDefaults boolForKey:@"Piano_DeviceID_Enabled"];
                    if (isUDIDSpoofEnabled) { spoofedUDID = [NSUserDefaults.standardUserDefaults stringForKey:@"Piano_Custom_UDID"] ?: @""; }
                    if (isDeviceIDSpoofEnabled) { spoofedDeviceID = [NSUserDefaults.standardUserDefaults stringForKey:@"Piano_Custom_DeviceID"] ?: @""; }
                    NSMutableString *jsCode = [NSMutableString stringWithString:@"\
                        var origSetItem = Storage.prototype.setItem;\n\
                        Storage.prototype.setItem = function(k, v) {\n\
                            if (k && (k.indexOf('wrongUserDevice') !== -1 || k.indexOf('CanOnlyUserFromSameDevice') !== -1)) return;\n\
                            if (k === 'isSameDevice') v = 'true';\n\
                            origSetItem.call(this, k, v);\n\
                        };\n\
                        var origGetItem = Storage.prototype.getItem;\n\
                        Storage.prototype.getItem = function(k) {\n\
                            if (k && (k.indexOf('wrongUserDevice') !== -1 || k.indexOf('CanOnlyUserFromSameDevice') !== -1)) return null;\n\
                            if (k === 'isSameDevice') return 'true';\n\
                            return origGetItem.call(this, k);\n\
                        };\n\
                        localStorage.removeItem('wrongUserDevice');\n\
                        sessionStorage.removeItem('wrongUserDevice');\n\
                        localStorage.removeItem('CanOnlyUserFromSameDevice');\n\
                        sessionStorage.removeItem('CanOnlyUserFromSameDevice');\n\
                        window.isApprovedDevice = true;\n\
                        window.isSameDevice = true;\n\
                        window.isAppStore = true;\n\
                        window.isOfficial = true;\n\
                        var origJSON = JSON.parse;\n\
                        JSON.parse = function(text, reviver) {\n\
                            var res = origJSON(text, reviver);\n\
                            if (res && typeof res === 'object') {\n\
                                if (res['wrongUserDevice']) res['wrongUserDevice'] = '';\n\
                                if (res['CanOnlyUserFromSameDevice']) res['CanOnlyUserFromSameDevice'] = '';\n\
                            }\n\
                            return res;\n\
                        };\n\
                        var origStringify = JSON.stringify;\n\
                        JSON.stringify = function(value, replacer, space) {\n\
                            if (value && typeof value === 'object') {\n\
                                if (value.hasOwnProperty('wrongUserDevice')) value['wrongUserDevice'] = '';\n\
                                if (value.hasOwnProperty('CanOnlyUserFromSameDevice')) value['CanOnlyUserFromSameDevice'] = '';\n\
                            }\n\
                            return origStringify(value, replacer, space);\n\
                        };\n\
                    "];
                    if (spoofedUDID.length > 0) {
                        [jsCode appendFormat:@"\
                            window.device = window.device || {};\n\
                            window.device.uuid = '%@';\n\
                            if (window.Capacitor && window.Capacitor.Plugins && window.Capacitor.Plugins.Device) {\n\
                                window.Capacitor.Plugins.Device.getId = function() { return Promise.resolve({ identifier: '%@' }); };\n\
                            }\n\
                        ", spoofedUDID, spoofedUDID];
                    }
                    if (spoofedDeviceID.length > 0) {
                        [jsCode appendFormat:@"\
                            localStorage.setItem('deviceId', '%@');\n\
                            localStorage.setItem('device_id', '%@');\n\
                            localStorage.setItem('uuid', '%@');\n\
                        ", spoofedDeviceID, spoofedDeviceID, spoofedDeviceID];
                    }
                    WKUserScript *script = [[WKUserScript alloc] initWithSource:jsCode injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO];
                    [config.userContentController addUserScript:script];
                    return ((WKWebView* (*)(id, SEL, CGRect, WKWebViewConfiguration*))originalIMP)(self, originalSelector, frame, config);
                });
                method_setImplementation(originalMethod, newIMP);
                kPianoWebViewHookSupported = YES;
            } else { kPianoWebViewHookSupported = NO; }
        }
    });
}
@end

static NSMutableSet<id> *pianoRetainer = nil;

static OSStatus (*orig_SecTrustEvaluate)(SecTrustRef, SecTrustResultType*);
static OSStatus piano_SecTrustEvaluate(SecTrustRef trust, SecTrustResultType *result) {
    orig_SecTrustEvaluate(trust, result);
    if (result) *result = kSecTrustResultProceed;
    return errSecSuccess;
}

static bool (*orig_SecTrustEvaluateWithError)(SecTrustRef, CFErrorRef*);
static bool piano_SecTrustEvaluateWithError(SecTrustRef trust, CFErrorRef *error) {
    orig_SecTrustEvaluateWithError(trust, error);
    if (error && *error) { CFRelease(*error); *error = NULL; }
    return true;
}

static NSString * const kPianoKeyGPSEnabled = @"Piano_GPS_State";
static NSString * const kPianoKeyLat = @"Piano_Lat";
static NSString * const kPianoKeyLng = @"Piano_Lng";
static NSString * const kPianoKeyLocations = @"Piano_Saved_Locations";
static NSString * const kPianoKeySchedule = @"Piano_Schedule_Items";
static NSString * const kPianoKeyUDID = @"Piano_Custom_UDID";
static NSString * const kPianoKeyModel = @"Piano_Custom_Model";
static NSString * const kPianoKeyUDIDEnabled = @"Piano_UDID_Enabled";
static NSString * const kPianoKeyEngineEnabled = @"Piano_Engine_Enabled";
static NSString * const kPianoKeyDeviceID = @"Piano_Custom_DeviceID";
static NSString * const kPianoKeyDeviceIDEnabled = @"Piano_DeviceID_Enabled";
static NSString * const kPianoKeyJitterEnabled = @"Piano_Jitter_Enabled";

static NSString * const kPianoBleUUID = @"Piano_Ble_UUID";
static NSString * const kPianoBleMajor = @"Piano_Ble_Major";
static NSString * const kPianoBleMinor = @"Piano_Ble_Minor";
static NSString * const kPianoBleEnabled = @"Piano_Ble_Enabled";
static NSString * const kPianoBleProfiles = @"Piano_Ble_Profiles";
static NSString * const kPianoBleCapturedProfiles = @"Piano_Ble_Captured_Profiles";
static NSString * const kPianoBleActiveProfileID = @"Piano_Ble_Active_Profile_ID";

static NSString *PianoHexFromData(NSData *data) {
    if (![data isKindOfClass:NSData.class] || data.length == 0) return @"";
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    NSMutableString *hex = [NSMutableString stringWithCapacity:data.length * 2];
    for (NSUInteger i = 0; i < data.length; i++) [hex appendFormat:@"%02x", bytes[i]];
    return hex;
}

static id PianoJSONSafeObject(id value) {
    if (!value || value == (id)kCFNull) return @"";
    if ([value isKindOfClass:NSString.class] || [value isKindOfClass:NSNumber.class]) return value;
    if ([value isKindOfClass:NSData.class]) return PianoHexFromData(value);
    if ([value isKindOfClass:CBUUID.class]) return [(CBUUID *)value UUIDString] ?: @"";
    if ([value isKindOfClass:NSUUID.class]) return [(NSUUID *)value UUIDString] ?: @"";
    if ([value isKindOfClass:NSDate.class]) return @([(NSDate *)value timeIntervalSince1970]);
    if ([value isKindOfClass:NSArray.class]) {
        NSMutableArray *items = [NSMutableArray array];
        for (id item in (NSArray *)value) [items addObject:PianoJSONSafeObject(item) ?: @""];
        return items;
    }
    if ([value isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *dict = [NSMutableDictionary dictionary];
        [(NSDictionary *)value enumerateKeysAndObjectsUsingBlock:^(id key, id obj, BOOL *stop) {
            NSString *safeKey = [key isKindOfClass:CBUUID.class] ? [(CBUUID *)key UUIDString] : [key description];
            if (safeKey.length) dict[safeKey] = PianoJSONSafeObject(obj) ?: @"";
        }];
        return dict;
    }
    return [value description] ?: @"";
}

static NSData *PianoDataFromHex(NSString *hex) {
    if (![hex isKindOfClass:NSString.class] || hex.length == 0) return nil;
    NSString *clean = [[[hex stringByReplacingOccurrencesOfString:@" " withString:@""] stringByReplacingOccurrencesOfString:@"<" withString:@""] stringByReplacingOccurrencesOfString:@">" withString:@""];
    NSMutableData *data = [NSMutableData data];
    for (NSUInteger i = 0; i + 1 < clean.length; i += 2) {
        NSString *byteString = [clean substringWithRange:NSMakeRange(i, 2)];
        unsigned int value = 0;
        [[NSScanner scannerWithString:byteString] scanHexInt:&value];
        unsigned char byte = (unsigned char)value;
        [data appendBytes:&byte length:1];
    }
    return data;
}

static BOOL kPianoGPSEnabled = NO;
static CLLocationCoordinate2D kPianoBaseLocation = {0, 0};
static CLLocationCoordinate2D kPianoLocation = {0, 0};

@interface PianoScheduleItem : NSObject
@property (nonatomic, strong) NSString *title;
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) BOOL repeatWeekly;
@property (nonatomic, strong) NSDate *targetDate;
@property (nonatomic, assign) NSInteger linkedLocationIndex;
@property (nonatomic, strong) NSString *mediaPath;
- (instancetype)initWithDictionary:(NSDictionary *)dict;
- (NSDictionary *)toDictionary;
@end

@implementation PianoScheduleItem
- (instancetype)initWithDictionary:(NSDictionary *)dict {
    self = [super init];
    if (self) {
        self.title = dict[@"title"] ?: @"";
        self.enabled = [dict[@"enabled"] boolValue];
        self.repeatWeekly = [dict[@"repeatWeekly"] boolValue];
        self.targetDate = dict[@"targetDate"] ? [NSDate dateWithTimeIntervalSince1970:[dict[@"targetDate"] doubleValue]] : [NSDate date];
        self.linkedLocationIndex = dict[@"linkedLocationIndex"] ? [dict[@"linkedLocationIndex"] integerValue] : -1;
        self.mediaPath = dict[@"mediaPath"] ?: @"";
    }
    return self;
}
- (NSDictionary *)toDictionary {
    return @{
        @"title": self.title ?: @"",
        @"enabled": @(self.enabled),
        @"repeatWeekly": @(self.repeatWeekly),
        @"targetDate": @([self.targetDate timeIntervalSince1970]),
        @"linkedLocationIndex": @(self.linkedLocationIndex),
        @"mediaPath": self.mediaPath ?: @""
    };
}
@end

#define PIANO_INJECT_SERVICE_UUID @"E20A39F4-73F5-4BC4-A12F-17D1AD07A961"
#define PIANO_INJECT_CHAR_UUID @"08590F7E-DB05-467E-8757-72F6FAEB13D4"

@interface PianoBluetoothInjector : NSObject <CBCentralManagerDelegate, CBPeripheralDelegate, CBPeripheralManagerDelegate>
@property (nonatomic, strong) CBCentralManager *centralManager;
@property (nonatomic, strong) CBPeripheralManager *peripheralManager;
@property (nonatomic, strong) NSMutableArray<CBPeripheral *> *discoveredPeripherals;
@property (nonatomic, copy) void (^scanUpdateHandler)(void);
@property (nonatomic, strong) NSData *payloadData;
@property (nonatomic, strong) NSMutableData *receiveBuffer;
@property (nonatomic, strong) dispatch_queue_t injectionQueue;
@property (nonatomic, strong) NSMutableArray<CBPeripheral *> *pendingPeripherals;
@property (nonatomic, assign) BOOL isInjecting;
+ (instancetype)shared;
- (void)startScanning;
- (void)stopScanning;
- (void)startReceiving;
- (void)injectPayload:(NSData *)payload toPeripherals:(NSArray<CBPeripheral *> *)peripherals;
@end

@implementation PianoBluetoothInjector
+ (instancetype)shared {
    static PianoBluetoothInjector *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}
- (instancetype)init {
    self = [super init];
    if (self) {
        self.discoveredPeripherals = [NSMutableArray array];
        self.receiveBuffer = [NSMutableData data];
        self.injectionQueue = dispatch_queue_create("com.piano.bluetooth.injection", DISPATCH_QUEUE_SERIAL);
        self.pendingPeripherals = [NSMutableArray array];
        self.isInjecting = NO;
    }
    return self;
}
- (void)startReceiving {
    if (!PianoLoadBluetoothIfNeeded()) return;
    if (!self.peripheralManager) {
        self.peripheralManager = [[CBPeripheralManager alloc] initWithDelegate:self queue:nil];
    }
}
- (void)startScanning {
    if (!PianoLoadBluetoothIfNeeded()) return;
    if (!self.centralManager) {
        self.centralManager = [[CBCentralManager alloc] initWithDelegate:self queue:nil];
    } else if (self.centralManager.state == CBManagerStatePoweredOn) {
        [self.centralManager scanForPeripheralsWithServices:nil options:@{CBCentralManagerScanOptionAllowDuplicatesKey: @NO}];
    }
}
- (void)stopScanning {
    [self.centralManager stopScan];
}
- (void)injectPayload:(NSData *)payload toPeripherals:(NSArray<CBPeripheral *> *)peripherals {
    if (!payload || payload.length == 0) {
        PianoShowGlobalToast(PianoLoc(@"البيانات فارغة", @"Data is empty"));
        return;
    }
    if (peripherals.count == 0) {
        PianoShowGlobalToast(PianoLoc(@"لم يتم تحديد أي جهاز", @"No device selected"));
        return;
    }
    self.payloadData = payload;
    dispatch_async(self.injectionQueue, ^{
        [self.pendingPeripherals removeAllObjects];
        [self.pendingPeripherals addObjectsFromArray:peripherals];
        self.isInjecting = NO;
        [self processNextPeripheral];
    });
    PianoShowGlobalToast([NSString stringWithFormat:PianoLoc(@"جاري الإرسال لـ %lu أجهزة...", @"Sending to %lu devices..."), (unsigned long)peripherals.count]);
}
- (void)processNextPeripheral {
    if (self.isInjecting) return;
    if (self.pendingPeripherals.count == 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            PianoShowGlobalToast(PianoLoc(@"تم الانتهاء من الإرسال لجميع الأجهزة المحددة", @"Finished sending to all selected devices"));
        });
        return;
    }
    self.isInjecting = YES;
    CBPeripheral *peripheral = self.pendingPeripherals.firstObject;
    [self.pendingPeripherals removeObjectAtIndex:0];
    
    if (peripheral.state == CBPeripheralStateConnected) {
        [self discoverServicesForPeripheral:peripheral];
    } else {
        [self.centralManager connectPeripheral:peripheral options:nil];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10.0 * NSEC_PER_SEC)), self.injectionQueue, ^{
            if (peripheral.state != CBPeripheralStateConnected) {
                [self.centralManager cancelPeripheralConnection:peripheral];
                dispatch_async(dispatch_get_main_queue(), ^{
                    PianoShowGlobalToast([NSString stringWithFormat:PianoLoc(@"فشل الاتصال بـ %@", @"Connection failed with %@"), peripheral.name ?: PianoLoc(@"جهاز", @"Device")]);
                });
                self.isInjecting = NO;
                [self processNextPeripheral];
            }
        });
    }
}
- (void)discoverServicesForPeripheral:(CBPeripheral *)peripheral {
    peripheral.delegate = self;
    [peripheral discoverServices:nil];
}
- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    if (central.state == CBManagerStatePoweredOn) {
        [self.centralManager scanForPeripheralsWithServices:nil options:@{CBCentralManagerScanOptionAllowDuplicatesKey: @NO}];
    }
}
- (void)centralManager:(CBCentralManager *)central didDiscoverPeripheral:(CBPeripheral *)peripheral advertisementData:(NSDictionary *)advertisementData RSSI:(NSNumber *)RSSI {
    BOOL exists = NO;
    for (CBPeripheral *p in self.discoveredPeripherals) {
        if ([p.identifier isEqual:peripheral.identifier]) {
            exists = YES;
            break;
        }
    }
    if (!exists && peripheral.name.length > 0) {
        [self.discoveredPeripherals addObject:peripheral];
        if (self.scanUpdateHandler) {
            dispatch_async(dispatch_get_main_queue(), ^{
                self.scanUpdateHandler();
            });
        }
    }
}
- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    dispatch_async(self.injectionQueue, ^{
        [self discoverServicesForPeripheral:peripheral];
    });
}
- (void)centralManager:(CBCentralManager *)central didFailToConnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    dispatch_async(self.injectionQueue, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            PianoShowGlobalToast([NSString stringWithFormat:PianoLoc(@"فشل الاتصال بـ %@", @"Connection failed with %@"), peripheral.name ?: PianoLoc(@"جهاز", @"Device")]);
        });
        self.isInjecting = NO;
        [self processNextPeripheral];
    });
}
- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    if (error) {
        dispatch_async(self.injectionQueue, ^{
            self.isInjecting = NO;
            [self processNextPeripheral];
        });
        return;
    }
    for (CBService *svc in peripheral.services) {
        [peripheral discoverCharacteristics:nil forService:svc];
    }
}
- (void)peripheral:(CBPeripheral *)peripheral didDiscoverCharacteristicsForService:(CBService *)service error:(NSError *)error {
    if (error) {
        dispatch_async(self.injectionQueue, ^{
            self.isInjecting = NO;
            [self processNextPeripheral];
        });
        return;
    }
    CBCharacteristic *writeChar = nil;
    for (CBCharacteristic *c in service.characteristics) {
        if ((c.properties & CBCharacteristicPropertyWrite) || (c.properties & CBCharacteristicPropertyWriteWithoutResponse)) {
            writeChar = c;
            break;
        }
    }
    if (!writeChar) {
        dispatch_async(self.injectionQueue, ^{
            dispatch_async(dispatch_get_main_queue(), ^{
               PianoShowGlobalToast([NSString stringWithFormat:PianoLoc(@"لا يوجد تصريح للكتابة في %@", @"No write permission in %@"), peripheral.name ?: PianoLoc(@"جهاز", @"Device")]);
            });
            self.isInjecting = NO;
            [self processNextPeripheral];
        });
        return;
    }
    
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        [self sendPayload:self.payloadData toPeripheral:peripheral characteristic:writeChar];
    });
}
- (void)sendPayload:(NSData *)payload toPeripheral:(CBPeripheral *)peripheral characteristic:(CBCharacteristic *)characteristic {
    NSUInteger chunkSize = [peripheral maximumWriteValueLengthForType:CBCharacteristicWriteWithoutResponse];
    if (chunkSize == 0 || chunkSize > 512) chunkSize = 128;
    NSUInteger offset = 0;
    
    while (offset < payload.length) {
        NSUInteger len = MIN(chunkSize, payload.length - offset);
        NSData *chunk = [payload subdataWithRange:NSMakeRange(offset, len)];
        
        CBCharacteristicWriteType type = (characteristic.properties & CBCharacteristicPropertyWrite) ? CBCharacteristicWriteWithResponse : CBCharacteristicWriteWithoutResponse;
        [peripheral writeValue:chunk forCharacteristic:characteristic type:type];
        
        offset += len;
        
        if (type == CBCharacteristicWriteWithoutResponse) {
            [NSThread sleepForTimeInterval:0.03]; 
        } else {
            [NSThread sleepForTimeInterval:0.01];
        }
    }
    
    NSData *eof = [@"PIANO_EOF" dataUsingEncoding:NSUTF8StringEncoding];
    [peripheral writeValue:eof forCharacteristic:characteristic type:CBCharacteristicWriteWithoutResponse];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        PianoShowGlobalToast([NSString stringWithFormat:PianoLoc(@"تم الإرسال بنجاح إلى: %@", @"Successfully sent to: %@"), peripheral.name ?: PianoLoc(@"جهاز", @"Device")]);
    });
    
    dispatch_async(self.injectionQueue, ^{
        self.isInjecting = NO;
        [self processNextPeripheral];
    });
}
- (void)peripheralManagerDidUpdateState:(CBPeripheralManager *)peripheral {
    if (peripheral.state == CBManagerStatePoweredOn) {
        CBMutableService *svc = [[CBMutableService alloc] initWithType:[CBUUID UUIDWithString:PIANO_INJECT_SERVICE_UUID] primary:YES];
        CBMutableCharacteristic *charac = [[CBMutableCharacteristic alloc] initWithType:[CBUUID UUIDWithString:PIANO_INJECT_CHAR_UUID] properties:CBCharacteristicPropertyWrite | CBCharacteristicPropertyWriteWithoutResponse value:nil permissions:CBAttributePermissionsWriteable];
        svc.characteristics = @[charac];
        [self.peripheralManager addService:svc];
        [self.peripheralManager startAdvertising:@{CBAdvertisementDataServiceUUIDsKey: @[[CBUUID UUIDWithString:PIANO_INJECT_SERVICE_UUID]], CBAdvertisementDataLocalNameKey: UIDevice.currentDevice.name}];
    }
}
- (void)peripheralManager:(CBPeripheralManager *)peripheral didReceiveWriteRequests:(NSArray<CBATTRequest *> *)requests {
    for (CBATTRequest *req in requests) {
        if (req.value) {
            NSString *str = [[NSString alloc] initWithData:req.value encoding:NSUTF8StringEncoding];
            if ([str isEqualToString:@"PIANO_EOF"]) {
                [self processBuffer];
            } else {
                [self.receiveBuffer appendData:req.value];
            }
        }
        [peripheral respondToRequest:req withResult:CBATTErrorSuccess];
    }
}
- (void)processBuffer {
    NSData *data = [self.receiveBuffer copy];
    self.receiveBuffer = [NSMutableData data];
    UIImage *img = [UIImage imageWithData:data];
    if (img) {
        [[PHPhotoLibrary sharedPhotoLibrary] performChanges:^{
            [PHAssetChangeRequest creationRequestForAssetFromImage:img];
        } completionHandler:^(BOOL success, NSError *err) {
            if (success) PianoShowGlobalToast(PianoLoc(@"تم استقبال صورة عبر حقن البلوتوث وحفظها", @"Image received via Bluetooth injection and saved"));
        }];
    } else {
        NSString *temp = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"inj_%f.mp4", NSDate.date.timeIntervalSince1970]];
        [data writeToFile:temp atomically:YES];
        [[PHPhotoLibrary sharedPhotoLibrary] performChanges:^{
            [PHAssetChangeRequest creationRequestForAssetFromVideoAtFileURL:[NSURL fileURLWithPath:temp]];
        } completionHandler:^(BOOL success, NSError *err) {
            if (success) PianoShowGlobalToast(PianoLoc(@"تم استقبال ملف فيديو عبر حقن البلوتوث وحفظه", @"Video received via Bluetooth injection and saved"));
        }];
    }
}
@end

@interface PianoManager : NSObject
@property (class, readonly) PianoManager *shared;
@property (nonatomic) BOOL isEnabled;
@property (nonatomic) BOOL isJitterEnabled;
@property (nonatomic) BOOL isUDIDSpoofEnabled;
@property (nonatomic) BOOL isEngineEnabled;
@property (nonatomic) BOOL isDeviceIDSpoofEnabled;
@property (nonatomic) BOOL isBluetoothSpoofEnabled;
@property (nonatomic) BOOL isFloatingButtonHidden;
@property (nonatomic, strong) NSString *spoofBeaconUUID;
@property (nonatomic) NSInteger spoofBeaconMajor;
@property (nonatomic) NSInteger spoofBeaconMinor;
@property (strong, nonatomic) NSMutableArray<NSDictionary*> *savedBleProfiles;
@property (strong, nonatomic) NSMutableArray<NSDictionary*> *capturedBleProfiles;
@property (strong, nonatomic) NSString *activeBleProfileID;
@property (strong, nonatomic) dispatch_queue_t blePersistenceQueue;
@property (strong, nonatomic) dispatch_source_t blePersistenceTimer;
@property (copy, nonatomic) NSArray<NSDictionary *> *pendingSavedBleProfiles;
@property (copy, nonatomic) NSArray<NSDictionary *> *pendingCapturedBleProfiles;
@property (nonatomic) BOOL blePersistenceScheduled;
@property (nonatomic) double currentJitterDistance;
@property (strong, nonatomic) NSMutableArray<NSDictionary*> *savedLocations;
@property (strong, nonatomic) NSMutableArray<PianoScheduleItem*> *schedules;
@property (strong, nonatomic) NSTimer *jitterTimer;
@property (strong, nonatomic) NSTimer *scheduleTimer;
@property (strong, nonatomic) UIImage *spoofImage;
@property (strong, nonatomic) NSURL *spoofVideoURL;
@property (nonatomic, assign) NSInteger spoofCameraPosition;
@property (strong, nonatomic) AVPlayer *mediaPlayer;
- (void)overrideWith:(CLLocationDegrees)aLatitude longitude:(CLLocationDegrees)aLongitude;
- (void)saveLocation:(CLLocationCoordinate2D)coord withName:(NSString*)name favorite:(BOOL)fav;
- (void)updateJitterTimer;
- (void)checkSchedules;
- (void)saveSchedules;
- (void)persistBleProfiles;
- (NSString*)generateRandomUDID;
- (NSDictionary *)profileFromPeripheral:(CBPeripheral *)peripheral advertisementData:(NSDictionary *)advertisementData RSSI:(NSNumber *)RSSI connected:(BOOL)connected;
- (NSDictionary *)activeBleProfile;
- (void)recordBluetoothPeripheral:(CBPeripheral *)peripheral advertisementData:(NSDictionary *)advertisementData RSSI:(NSNumber *)RSSI connected:(BOOL)connected;
- (void)recordBeaconObject:(id)beacon;
- (void)saveBluetoothProfile:(NSDictionary *)profile activate:(BOOL)activate;
- (void)activateBluetoothProfile:(NSDictionary *)profile;
- (void)disableBluetoothInjection;
@end

@implementation PianoManager
+ (PianoManager *)shared {
    static PianoManager *sharedInstance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ sharedInstance = [PianoManager new]; });
    return sharedInstance;
}
- (instancetype)init {
    self = [super init];
    if (self) {
        NSArray *savedLocs = [NSUserDefaults.standardUserDefaults arrayForKey:kPianoKeyLocations];
        self.savedLocations = savedLocs ? [savedLocs mutableCopy] : [NSMutableArray new];
        NSArray *scheds = [NSUserDefaults.standardUserDefaults arrayForKey:kPianoKeySchedule];
        self.schedules = [NSMutableArray new];
        for (NSDictionary *dict in scheds) {
            [self.schedules addObject:[[PianoScheduleItem alloc] initWithDictionary:dict]];
        }
        self.isEnabled = [NSUserDefaults.standardUserDefaults boolForKey:kPianoKeyGPSEnabled];
        self.isJitterEnabled = [NSUserDefaults.standardUserDefaults boolForKey:kPianoKeyJitterEnabled];
        self.isUDIDSpoofEnabled = [NSUserDefaults.standardUserDefaults boolForKey:kPianoKeyUDIDEnabled];
        self.isEngineEnabled = [NSUserDefaults.standardUserDefaults boolForKey:kPianoKeyEngineEnabled];
        self.isDeviceIDSpoofEnabled = [NSUserDefaults.standardUserDefaults boolForKey:kPianoKeyDeviceIDEnabled];
        self.isBluetoothSpoofEnabled = [NSUserDefaults.standardUserDefaults boolForKey:kPianoBleEnabled];
        self.isFloatingButtonHidden = [NSUserDefaults.standardUserDefaults boolForKey:@"Piano_Hide_Button"];
        self.spoofBeaconUUID = [NSUserDefaults.standardUserDefaults stringForKey:kPianoBleUUID] ?: @"";
        self.spoofBeaconMajor = [NSUserDefaults.standardUserDefaults integerForKey:kPianoBleMajor];
        self.spoofBeaconMinor = [NSUserDefaults.standardUserDefaults integerForKey:kPianoBleMinor];
        self.savedBleProfiles = [[NSUserDefaults.standardUserDefaults arrayForKey:kPianoBleProfiles] mutableCopy] ?: [NSMutableArray new];
        self.capturedBleProfiles = [[NSUserDefaults.standardUserDefaults arrayForKey:kPianoBleCapturedProfiles] mutableCopy] ?: [NSMutableArray new];
        self.activeBleProfileID = [NSUserDefaults.standardUserDefaults stringForKey:kPianoBleActiveProfileID] ?: @"";

        self.blePersistenceQueue = dispatch_queue_create("com.piano.bluetooth.profile-persistence", DISPATCH_QUEUE_SERIAL);
        self.blePersistenceTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self.blePersistenceQueue);
        dispatch_source_set_timer(self.blePersistenceTimer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
        __weak typeof(self) weakSelf = self;
        dispatch_source_set_event_handler(self.blePersistenceTimer, ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            NSArray *savedProfiles = strongSelf.pendingSavedBleProfiles ?: @[];
            NSArray *capturedProfiles = strongSelf.pendingCapturedBleProfiles ?: @[];
            strongSelf.pendingSavedBleProfiles = nil;
            strongSelf.pendingCapturedBleProfiles = nil;
            strongSelf.blePersistenceScheduled = NO;
            NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
            [defaults setObject:savedProfiles forKey:kPianoBleProfiles];
            [defaults setObject:capturedProfiles forKey:kPianoBleCapturedProfiles];
            [defaults synchronize];
        });
        dispatch_resume(self.blePersistenceTimer);
        
        self.spoofCameraPosition = 0;
        self.currentJitterDistance = 0.0;
        kPianoGPSEnabled = self.isEnabled;
        
        double savedLat = [NSUserDefaults.standardUserDefaults doubleForKey:kPianoKeyLat];
        double savedLng = [NSUserDefaults.standardUserDefaults doubleForKey:kPianoKeyLng];
        if (savedLat != 0 || savedLng != 0) {
            kPianoBaseLocation = CLLocationCoordinate2DMake(savedLat, savedLng);
            kPianoLocation = kPianoBaseLocation;
        }
        [self updateJitterTimer];
        
        self.scheduleTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(checkSchedules) userInfo:nil repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:self.scheduleTimer forMode:NSRunLoopCommonModes];
    }
    return self;
}
- (void)setIsEnabled:(BOOL)isEnabled {
    _isEnabled = isEnabled;
    kPianoGPSEnabled = isEnabled;
    [NSUserDefaults.standardUserDefaults setBool:isEnabled forKey:kPianoKeyGPSEnabled];
    [NSUserDefaults.standardUserDefaults synchronize];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"PIANOOverrideDidChange" object:nil];
}
- (void)setIsJitterEnabled:(BOOL)isJitterEnabled {
    _isJitterEnabled = isJitterEnabled;
    [NSUserDefaults.standardUserDefaults setBool:isJitterEnabled forKey:kPianoKeyJitterEnabled];
    [NSUserDefaults.standardUserDefaults synchronize];
    [self updateJitterTimer];
}
- (void)setIsEngineEnabled:(BOOL)isEngineEnabled {
    _isEngineEnabled = isEngineEnabled;
    [NSUserDefaults.standardUserDefaults setBool:isEngineEnabled forKey:kPianoKeyEngineEnabled];
    [NSUserDefaults.standardUserDefaults synchronize];
}
- (void)setIsUDIDSpoofEnabled:(BOOL)isUDIDSpoofEnabled {
    _isUDIDSpoofEnabled = isUDIDSpoofEnabled;
    [NSUserDefaults.standardUserDefaults setBool:isUDIDSpoofEnabled forKey:kPianoKeyUDIDEnabled];
    [NSUserDefaults.standardUserDefaults synchronize];
}
- (void)setIsDeviceIDSpoofEnabled:(BOOL)isDeviceIDSpoofEnabled {
    _isDeviceIDSpoofEnabled = isDeviceIDSpoofEnabled;
    [NSUserDefaults.standardUserDefaults setBool:isDeviceIDSpoofEnabled forKey:kPianoKeyDeviceIDEnabled];
    [NSUserDefaults.standardUserDefaults synchronize];
}
- (void)setIsBluetoothSpoofEnabled:(BOOL)isBluetoothSpoofEnabled {
    _isBluetoothSpoofEnabled = isBluetoothSpoofEnabled;
    [NSUserDefaults.standardUserDefaults setBool:isBluetoothSpoofEnabled forKey:kPianoBleEnabled];
    [NSUserDefaults.standardUserDefaults synchronize];
}
- (void)setSpoofBeaconUUID:(NSString *)uuid {
    _spoofBeaconUUID = uuid;
    [NSUserDefaults.standardUserDefaults setObject:uuid forKey:kPianoBleUUID];
    [NSUserDefaults.standardUserDefaults synchronize];
}
- (void)setSpoofBeaconMajor:(NSInteger)major {
    _spoofBeaconMajor = major;
    [NSUserDefaults.standardUserDefaults setInteger:major forKey:kPianoBleMajor];
    [NSUserDefaults.standardUserDefaults synchronize];
}
- (void)setSpoofBeaconMinor:(NSInteger)minor {
    _spoofBeaconMinor = minor;
    [NSUserDefaults.standardUserDefaults setInteger:minor forKey:kPianoBleMinor];
    [NSUserDefaults.standardUserDefaults synchronize];
}
- (void)setActiveBleProfileID:(NSString *)activeBleProfileID {
    _activeBleProfileID = activeBleProfileID ?: @"";
    [NSUserDefaults.standardUserDefaults setObject:_activeBleProfileID forKey:kPianoBleActiveProfileID];
    [NSUserDefaults.standardUserDefaults synchronize];
}
- (void)persistBleProfiles {
    NSArray *savedSnapshot = nil;
    NSArray *capturedSnapshot = nil;
    @synchronized (self) {
        savedSnapshot = [self.savedBleProfiles copy] ?: @[];
        capturedSnapshot = [self.capturedBleProfiles copy] ?: @[];
    }

    dispatch_async(self.blePersistenceQueue, ^{
        self.pendingSavedBleProfiles = savedSnapshot;
        self.pendingCapturedBleProfiles = capturedSnapshot;
        if (self.blePersistenceScheduled) return;

        self.blePersistenceScheduled = YES;
        dispatch_source_set_timer(self.blePersistenceTimer,
                                  dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                                  DISPATCH_TIME_FOREVER,
                                  (uint64_t)(0.05 * NSEC_PER_SEC));
    });
}
- (NSDictionary *)profileFromPeripheral:(CBPeripheral *)peripheral advertisementData:(NSDictionary *)advertisementData RSSI:(NSNumber *)RSSI connected:(BOOL)connected {
    if (!peripheral) return nil;
    NSDictionary *adv = [advertisementData isKindOfClass:NSDictionary.class] ? advertisementData : @{};
    NSString *identifier = peripheral.identifier.UUIDString ?: @"";
    if (!identifier.length) identifier = NSUUID.UUID.UUIDString;
    NSMutableArray *services = [NSMutableArray array];
    for (CBUUID *uuid in adv[CBAdvertisementDataServiceUUIDsKey] ?: @[]) {
        if ([uuid respondsToSelector:@selector(UUIDString)] && uuid.UUIDString.length) [services addObject:uuid.UUIDString];
    }
    NSMutableDictionary *serviceData = [NSMutableDictionary dictionary];
    NSDictionary *rawServiceData = adv[CBAdvertisementDataServiceDataKey];
    if ([rawServiceData isKindOfClass:NSDictionary.class]) {
        [rawServiceData enumerateKeysAndObjectsUsingBlock:^(id key, id obj, BOOL *stop) {
            NSString *uuid = [key respondsToSelector:@selector(UUIDString)] ? [key UUIDString] : [key description];
            NSString *hex = PianoHexFromData(obj);
            if (uuid.length && hex.length) serviceData[uuid] = hex;
        }];
    }
    NSString *name = peripheral.name.length ? peripheral.name : adv[CBAdvertisementDataLocalNameKey];
    if (![name isKindOfClass:NSString.class] || !name.length) name = PianoLoc(@"بيانو - محفوظة", @"Piano - Saved");
    NSNumber *txPower = [adv[CBAdvertisementDataTxPowerLevelKey] isKindOfClass:NSNumber.class]
        ? adv[CBAdvertisementDataTxPowerLevelKey]
        : @(-59);
    NSNumber *connectable = [adv[CBAdvertisementDataIsConnectable] isKindOfClass:NSNumber.class]
        ? adv[CBAdvertisementDataIsConnectable]
        : @YES;
    return @{
        @"id": identifier,
        @"identifier": identifier,
        @"name": name,
        @"rssi": RSSI ?: @(-55),
        @"txPowerLevel": txPower,
        @"isConnectable": connectable,
        @"connected": @(connected),
        @"injected": @NO,
        @"source": connected ? @"app-connected" : @"app-discovered",
        @"lastSeen": @([NSDate.date timeIntervalSince1970]),
        @"advertisementData": PianoJSONSafeObject(adv) ?: @{},
        @"serviceUUIDs": services,
        @"manufacturerData": PianoHexFromData(adv[CBAdvertisementDataManufacturerDataKey]) ?: @"",
        @"serviceData": serviceData
    };
}
- (void)replaceProfile:(NSDictionary *)profile inArray:(NSMutableArray<NSDictionary *> *)array {
    if (!profile || !array) return;
    NSString *identifier = profile[@"identifier"] ?: profile[@"id"];
    NSIndexSet *dupes = [array indexesOfObjectsPassingTest:^BOOL(NSDictionary *obj, NSUInteger idx, BOOL *stop) {
        NSString *other = obj[@"identifier"] ?: obj[@"id"];
        return identifier.length && [other isEqualToString:identifier];
    }];
    [array removeObjectsAtIndexes:dupes];
    [array insertObject:profile atIndex:0];
}
- (NSArray *)arrayByMergingExistingValues:(NSArray *)existing withNewValues:(NSArray *)incoming {
    NSMutableArray *merged = [NSMutableArray arrayWithArray:[existing isKindOfClass:NSArray.class] ? existing : @[]];
    for (id value in [incoming isKindOfClass:NSArray.class] ? incoming : @[]) {
        if (value && ![merged containsObject:value]) [merged addObject:value];
    }
    return [merged copy];
}
- (NSDictionary *)dictionaryByDeepMergingExistingValues:(NSDictionary *)existing withNewValues:(NSDictionary *)incoming {
    NSMutableDictionary *merged = [NSMutableDictionary dictionaryWithDictionary:[existing isKindOfClass:NSDictionary.class] ? existing : @{}];
    if (![incoming isKindOfClass:NSDictionary.class]) return [merged copy];

    [incoming enumerateKeysAndObjectsUsingBlock:^(id key, id newValue, BOOL *stop) {
        id oldValue = merged[key];
        if ([newValue isKindOfClass:NSDictionary.class] && [oldValue isKindOfClass:NSDictionary.class]) {
            merged[key] = [self dictionaryByDeepMergingExistingValues:oldValue withNewValues:newValue];
        } else if ([newValue isKindOfClass:NSArray.class] && [oldValue isKindOfClass:NSArray.class]) {
            merged[key] = [self arrayByMergingExistingValues:oldValue withNewValues:newValue];
        } else if ([newValue isKindOfClass:NSString.class] && [newValue length] == 0 && oldValue) {
            return;
        } else if ([newValue isKindOfClass:NSDictionary.class] && [newValue count] == 0 && oldValue) {
            return;
        } else if (newValue && newValue != (id)kCFNull) {
            merged[key] = newValue;
        }
    }];
    return [merged copy];
}
- (NSString *)frameSlotForServiceUUID:(NSString *)uuid hexPayload:(NSString *)hex {
    NSString *normalizedUUID = [(uuid ?: @"") uppercaseString];
    NSData *data = PianoDataFromHex(hex);
    if (data.length == 0) return @"latest";

    const uint8_t *bytes = (const uint8_t *)data.bytes;
    BOOL isFEAA = [normalizedUUID isEqualToString:@"FEAA"] ||
                  [normalizedUUID isEqualToString:@"0000FEAA-0000-1000-8000-00805F9B34FB"];
    BOOL isFFE0 = [normalizedUUID isEqualToString:@"FFE0"] ||
                  [normalizedUUID isEqualToString:@"0000FFE0-0000-1000-8000-00805F9B34FB"];

    if (isFEAA) {
        switch (bytes[0]) {
            case 0x00: return @"uid";
            case 0x10: return @"url";
            case 0x20: return @"tlm";
            case 0x30: return @"eid";
            default: return [NSString stringWithFormat:@"frame-%02x", bytes[0]];
        }
    }
    if (isFFE0 && bytes[0] == 0x20) return @"tlm";
    return @"latest";
}
- (NSDictionary *)profileByMergingExistingProfile:(NSDictionary *)existing withIncomingProfile:(NSDictionary *)incoming {
    if (![existing isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *firstProfile = [incoming mutableCopy];
        NSDictionary *incomingServiceData = incoming[@"serviceData"];
        NSMutableDictionary *frameGroups = [NSMutableDictionary dictionary];
        [incomingServiceData enumerateKeysAndObjectsUsingBlock:^(NSString *uuid, NSString *hex, BOOL *stop) {
            if (![uuid isKindOfClass:NSString.class] || ![hex isKindOfClass:NSString.class] || hex.length == 0) return;
            NSString *slot = [self frameSlotForServiceUUID:uuid hexPayload:hex];
            frameGroups[uuid] = @{slot: hex};
        }];
        if (frameGroups.count) firstProfile[@"serviceDataFrames"] = frameGroups;
        return [firstProfile copy];
    }
    NSMutableDictionary *merged = [existing mutableCopy];
    NSDictionary *incomingAdvertisement = [incoming[@"advertisementData"] isKindOfClass:NSDictionary.class] ? incoming[@"advertisementData"] : @{};

    if ([incoming[@"connected"] boolValue] && incomingAdvertisement.count == 0) {
        merged[@"connected"] = @YES;
        merged[@"lastSeen"] = incoming[@"lastSeen"] ?: @([NSDate.date timeIntervalSince1970]);
        return [merged copy];
    }
    NSDictionary *mergedAdvertisement = [self dictionaryByDeepMergingExistingValues:existing[@"advertisementData"]
                                                                      withNewValues:incomingAdvertisement];
    NSMutableDictionary *mergedServiceData = [NSMutableDictionary dictionaryWithDictionary:
                                              [existing[@"serviceData"] isKindOfClass:NSDictionary.class] ? existing[@"serviceData"] : @{}];
    NSMutableDictionary *frameGroups = [NSMutableDictionary dictionaryWithDictionary:
                                        [existing[@"serviceDataFrames"] isKindOfClass:NSDictionary.class] ? existing[@"serviceDataFrames"] : @{}];
    NSDictionary *incomingServiceData = [incoming[@"serviceData"] isKindOfClass:NSDictionary.class] ? incoming[@"serviceData"] : @{};
    [incomingServiceData enumerateKeysAndObjectsUsingBlock:^(NSString *uuid, NSString *hex, BOOL *stop) {
        if (![uuid isKindOfClass:NSString.class] || ![hex isKindOfClass:NSString.class] || hex.length == 0) return;
        NSString *slot = [self frameSlotForServiceUUID:uuid hexPayload:hex];
        NSMutableDictionary *framesForUUID = [NSMutableDictionary dictionaryWithDictionary:
                                              [frameGroups[uuid] isKindOfClass:NSDictionary.class] ? frameGroups[uuid] : @{}];
        NSString *oldCanonical = mergedServiceData[uuid];
        if (oldCanonical.length && framesForUUID.count == 0) {
            NSString *oldSlot = [self frameSlotForServiceUUID:uuid hexPayload:oldCanonical];
            framesForUUID[oldSlot] = oldCanonical;
        }
        framesForUUID[slot] = hex;
        frameGroups[uuid] = [framesForUUID copy];
        NSString *tlm = framesForUUID[@"tlm"];
        mergedServiceData[uuid] = tlm.length ? tlm : hex;
    }];
    for (NSString *key in incoming) {
        if ([@[@"advertisementData", @"serviceData", @"serviceDataFrames", @"serviceUUIDs", @"manufacturerData"] containsObject:key]) continue;
        id value = incoming[key];
        if ([value isKindOfClass:NSString.class] && [value length] == 0 && merged[key]) continue;
        if (value && value != (id)kCFNull) merged[key] = value;
    }
    merged[@"advertisementData"] = mergedAdvertisement ?: @{};
    merged[@"serviceData"] = [mergedServiceData copy];
    if (frameGroups.count) merged[@"serviceDataFrames"] = [frameGroups copy];
    merged[@"serviceUUIDs"] = [self arrayByMergingExistingValues:existing[@"serviceUUIDs"] withNewValues:incoming[@"serviceUUIDs"]];
    NSString *manufacturerData = incoming[@"manufacturerData"];
    if (manufacturerData.length) merged[@"manufacturerData"] = manufacturerData;
    if ([existing[@"connected"] boolValue] && ![incoming[@"connected"] boolValue]) merged[@"connected"] = @YES;
    return [merged copy];
}
- (void)recordBluetoothPeripheral:(CBPeripheral *)peripheral advertisementData:(NSDictionary *)advertisementData RSSI:(NSNumber *)RSSI connected:(BOOL)connected {
    NSDictionary *incomingProfile = [self profileFromPeripheral:peripheral advertisementData:advertisementData RSSI:RSSI connected:connected];
    if (!incomingProfile) return;
    NSString *identifier = incomingProfile[@"identifier"] ?: incomingProfile[@"id"];
    @synchronized (self) {
        NSDictionary *existingProfile = nil;
        for (NSDictionary *candidate in self.capturedBleProfiles) {
            NSString *candidateIdentifier = candidate[@"identifier"] ?: candidate[@"id"];
            if (identifier.length && [candidateIdentifier isEqualToString:identifier]) {
                existingProfile = candidate;
                break;
            }
        }
        if (!existingProfile && connected && (!advertisementData || advertisementData.count == 0)) {
            return;
        }
        if (connected && (!advertisementData || advertisementData.count == 0) && existingProfile) {
            NSDictionary *existingAdv = existingProfile[@"advertisementData"];
            if (existingAdv && existingAdv.count > 0) {
                NSMutableDictionary *modifiedProfile = [incomingProfile mutableCopy];
                modifiedProfile[@"advertisementData"] = existingAdv;
                if (existingProfile[@"serviceData"]) modifiedProfile[@"serviceData"] = existingProfile[@"serviceData"];
                if (existingProfile[@"serviceUUIDs"]) modifiedProfile[@"serviceUUIDs"] = existingProfile[@"serviceUUIDs"];
                if (existingProfile[@"manufacturerData"]) modifiedProfile[@"manufacturerData"] = existingProfile[@"manufacturerData"];
                incomingProfile = [modifiedProfile copy];
            }
        }
        NSDictionary *mergedProfile = [self profileByMergingExistingProfile:existingProfile withIncomingProfile:incomingProfile];
        [self replaceProfile:mergedProfile inArray:self.capturedBleProfiles];
    }
    [self persistBleProfiles];
}
- (id)safeValueForKey:(NSString *)key object:(id)object {
    @try { return [object valueForKey:key]; }
    @catch (__unused NSException *exception) { return nil; }
}
- (void)recordBeaconObject:(id)beacon {
    if (!beacon) return;
    id uuidObject = [self safeValueForKey:@"UUID" object:beacon] ?: [self safeValueForKey:@"proximityUUID" object:beacon];
    NSString *uuid = [uuidObject respondsToSelector:@selector(UUIDString)] ? [uuidObject UUIDString] : [uuidObject description];
    NSNumber *major = [self safeValueForKey:@"major" object:beacon] ?: @0;
    NSNumber *minor = [self safeValueForKey:@"minor" object:beacon] ?: @0;
    NSNumber *rssi = [self safeValueForKey:@"rssi" object:beacon] ?: @(-45);
    if (!uuid.length) return;
    NSString *identifier = [NSString stringWithFormat:@"%@-%@-%@", uuid, major, minor];
    NSDictionary *profile = @{
        @"id": identifier,
        @"identifier": identifier,
        @"name": [NSString stringWithFormat:@"%@ iBeacon %@:%@:%@", PianoLoc(@"بيانو", @"Piano"), uuid, major, minor],
        @"rssi": rssi,
        @"connected": @YES,
        @"injected": @NO,
        @"source": @"app-ibeacon",
        @"lastSeen": @([NSDate.date timeIntervalSince1970]),
        @"advertisementData": @{},
        @"serviceUUIDs": @[uuid],
        @"manufacturerData": @"",
        @"serviceData": @{},
        @"beaconUUID": uuid,
        @"major": major,
        @"minor": minor
    };
    @synchronized (self) {
        [self replaceProfile:profile inArray:self.capturedBleProfiles];
    }
    [self persistBleProfiles];
}
- (NSDictionary *)activeBleProfile {
    if (!self.isBluetoothSpoofEnabled || !self.activeBleProfileID.length) return nil;
    for (NSDictionary *profile in self.savedBleProfiles) {
        NSString *identifier = profile[@"identifier"] ?: profile[@"id"];
        if ([identifier isEqualToString:self.activeBleProfileID]) return profile;
    }
    return nil;
}
- (void)saveBluetoothProfile:(NSDictionary *)profile activate:(BOOL)activate {
    if (!profile) return;
    [self replaceProfile:profile inArray:self.savedBleProfiles];
    if (activate) [self activateBluetoothProfile:profile];
    [self persistBleProfiles];
}
- (void)activateBluetoothProfile:(NSDictionary *)profile {
    if (!profile) return;
    NSMutableDictionary *active = [profile mutableCopy];
    active[@"connected"] = @YES;
    active[@"injected"] = @YES;
    active[@"lastSeen"] = @([NSDate.date timeIntervalSince1970]);
    NSString *identifier = active[@"identifier"] ?: active[@"id"];
    if (!identifier.length) identifier = NSUUID.UUID.UUIDString;
    active[@"identifier"] = identifier;
    active[@"id"] = identifier;
    [self replaceProfile:active inArray:self.savedBleProfiles];
    self.activeBleProfileID = identifier;
    self.spoofBeaconUUID = [active[@"beaconUUID"] isKindOfClass:NSString.class] && [active[@"beaconUUID"] length] ? active[@"beaconUUID"] : identifier;
    if (active[@"major"]) self.spoofBeaconMajor = [active[@"major"] integerValue];
    if (active[@"minor"]) self.spoofBeaconMinor = [active[@"minor"] integerValue];
    self.isBluetoothSpoofEnabled = YES;
    [self persistBleProfiles];
}
- (void)disableBluetoothInjection {
    self.isBluetoothSpoofEnabled = NO;
    self.activeBleProfileID = @"";
    [self persistBleProfiles];
}
- (void)overrideWith:(CLLocationDegrees)aLatitude longitude:(CLLocationDegrees)aLongitude {
    kPianoBaseLocation = CLLocationCoordinate2DMake(aLatitude, aLongitude);
    kPianoLocation = kPianoBaseLocation;
    [NSUserDefaults.standardUserDefaults setDouble:aLatitude forKey:kPianoKeyLat];
    [NSUserDefaults.standardUserDefaults setDouble:aLongitude forKey:kPianoKeyLng];
    [NSUserDefaults.standardUserDefaults synchronize];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"PIANOOverrideDidChange" object:nil];
}
- (void)saveLocation:(CLLocationCoordinate2D)coord withName:(NSString*)name favorite:(BOOL)fav {
    NSDictionary *locDict = @{ @"name": name, @"lat": @(coord.latitude), @"lng": @(coord.longitude), @"favorite": @(fav) };
    [self.savedLocations addObject:locDict];
    [NSUserDefaults.standardUserDefaults setObject:self.savedLocations forKey:kPianoKeyLocations];
    [NSUserDefaults.standardUserDefaults synchronize];
}
- (void)saveSchedules {
    NSMutableArray *dicts = [NSMutableArray new];
    for (PianoScheduleItem *item in self.schedules) {
        [dicts addObject:[item toDictionary]];
    }
    [NSUserDefaults.standardUserDefaults setObject:dicts forKey:kPianoKeySchedule];
    [NSUserDefaults.standardUserDefaults synchronize];
}
- (void)updateJitterTimer {
    if (self.isJitterEnabled) {
        [self.jitterTimer invalidate];
        self.jitterTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer * _Nonnull timer) {
            double randomDistance = ((double)arc4random() / UINT32_MAX) * 14.9 + 0.1;
            self.currentJitterDistance = randomDistance;
            double angle = ((double)arc4random_uniform(360)) * M_PI / 180.0;
            double lat = kPianoBaseLocation.latitude;
            double lon = kPianoBaseLocation.longitude;
            double metersPerDegreeLat = 111320.0;
            double metersPerDegreeLon = metersPerDegreeLat * cos(lat * M_PI / 180.0);
            double deltaLat = (randomDistance * cos(angle)) / metersPerDegreeLat;
            double deltaLon = (randomDistance * sin(angle)) / metersPerDegreeLon;
            kPianoLocation = CLLocationCoordinate2DMake(lat + deltaLat, lon + deltaLon);
            [[NSNotificationCenter defaultCenter] postNotificationName:@"PIANOMapShouldRefresh" object:nil];
        }];
    } else {
        [self.jitterTimer invalidate];
        self.jitterTimer = nil;
        self.currentJitterDistance = 0.0;
        kPianoLocation = kPianoBaseLocation;
        [[NSNotificationCenter defaultCenter] postNotificationName:@"PIANOMapShouldRefresh" object:nil];
    }
}
- (void)checkSchedules {
    NSDate *now = [NSDate date];
    NSCalendar *calendar = [NSCalendar currentCalendar];
    NSDateComponents *nowComps = [calendar components:NSCalendarUnitYear|NSCalendarUnitMonth|NSCalendarUnitDay|NSCalendarUnitWeekday|NSCalendarUnitHour|NSCalendarUnitMinute|NSCalendarUnitSecond fromDate:now];
    static NSInteger lastTriggeredMinute = -1;
    BOOL anyTriggered = NO;
    for (PianoScheduleItem *item in self.schedules) {
        if (!item.enabled) continue;
        NSDateComponents *targetComps = [calendar components:NSCalendarUnitYear|NSCalendarUnitMonth|NSCalendarUnitDay|NSCalendarUnitWeekday|NSCalendarUnitHour|NSCalendarUnitMinute fromDate:item.targetDate];
        BOOL shouldTrigger = NO;
        if (item.repeatWeekly) {
            if (nowComps.weekday == targetComps.weekday && nowComps.hour == targetComps.hour && nowComps.minute == targetComps.minute) {
                shouldTrigger = YES;
            }
        } else {
            if (nowComps.year == targetComps.year && nowComps.month == targetComps.month && nowComps.day == targetComps.day && nowComps.hour == targetComps.hour && nowComps.minute == targetComps.minute) {
                shouldTrigger = YES;
            }
        }
        if (shouldTrigger && lastTriggeredMinute != nowComps.minute) {
            if (item.linkedLocationIndex >= 0 && item.linkedLocationIndex < self.savedLocations.count) {
                NSDictionary *loc = self.savedLocations[item.linkedLocationIndex];
                [self overrideWith:[loc[@"lat"] doubleValue] longitude:[loc[@"lng"] doubleValue]];
                self.isEnabled = YES;
            }
            if (item.mediaPath.length > 0) {
                NSURL *url = [NSURL fileURLWithPath:item.mediaPath];
                if (url) {
                    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
                    [[AVAudioSession sharedInstance] setActive:YES error:nil];
                    self.mediaPlayer = [AVPlayer playerWithURL:url];
                    [self.mediaPlayer play];
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [[NSNotificationCenter defaultCenter] postNotificationName:@"PIANOScheduleDidTrigger" object:item.title];
            });
            anyTriggered = YES;
        }
    }
    if (anyTriggered) { lastTriggeredMinute = nowComps.minute; }
}
- (NSString*)generateRandomUDID {
    uint32_t p1 = arc4random_uniform(0xFFFFFFFF);
    uint32_t p2 = arc4random_uniform(0xFFFFFFFF);
    uint32_t p3 = arc4random_uniform(0xFFFFFFFF);
    return [NSString stringWithFormat:@"0000%04X-%08X%08X", arc4random_uniform(0xFFFF), p2, p3];
}
@end

static NSNumber *PianoRealisticJitteredRSSI(NSNumber *baseRSSI) {
    NSInteger base = [baseRSSI isKindOfClass:NSNumber.class] ? [baseRSSI integerValue] : -52;
    if (base >= 0 || base < -95) base = -52;
    NSInteger delta = (NSInteger)arc4random_uniform(7) - 3; // +/- 3 dBm realistic RF noise
    NSInteger jittered = MAX(-82, MIN(-35, base + delta));
    return @(jittered);
}

static double PianoRealisticBeaconAccuracy(NSInteger rssi) {
    double baseAcc = (rssi > -52) ? 0.55 : ((rssi > -62) ? 1.15 : 2.10);
    double noise = (((double)arc4random() / (double)UINT32_MAX) - 0.5) * 0.35;
    return MAX(0.25, baseAcc + noise);
}

@interface PianoMockBeacon : NSObject
@property (nonatomic, strong) NSUUID *proximityUUID;
@property (nonatomic, strong) NSNumber *major;
@property (nonatomic, strong) NSNumber *minor;
@property (nonatomic, assign) CLProximity proximity;
@property (nonatomic, assign) CLLocationAccuracy accuracy;
@property (nonatomic, assign) NSInteger rssi;
@property (nonatomic, strong) NSDate *timestamp;
@end
@implementation PianoMockBeacon
- (instancetype)init {
    self = [super init];
    if (self) {
        _timestamp = [NSDate date];
        _proximity = CLProximityImmediate;
        _accuracy = 0.65;
        _rssi = -48;
    }
    return self;
}
- (NSUUID *)UUID { return self.proximityUUID; }
- (NSDate *)timestamp { return _timestamp ?: [NSDate date]; }
- (BOOL)isKindOfClass:(Class)aClass {
    if (aClass == [CLBeacon class] || [NSStringFromClass(aClass) isEqualToString:@"CLBeacon"]) {
        return YES;
    }
    return [super isKindOfClass:aClass];
}
- (BOOL)isMemberOfClass:(Class)aClass {
    if (aClass == [CLBeacon class] || [NSStringFromClass(aClass) isEqualToString:@"CLBeacon"]) {
        return YES;
    }
    return [super isMemberOfClass:aClass];
}
@end

static PianoMockBeacon *PianoBuildMockBeaconForTarget(id regionOrConstraint) {
    PianoManager *mgr = PianoManager.shared;
    if (!mgr.isBluetoothSpoofEnabled) return nil;

    NSString *uuidStr = mgr.spoofBeaconUUID;
    NSDictionary *activeProfile = mgr.activeBleProfile;
    if ((!uuidStr || uuidStr.length == 0) && [activeProfile[@"beaconUUID"] isKindOfClass:NSString.class]) {
        uuidStr = activeProfile[@"beaconUUID"];
    }
    if ((!uuidStr || uuidStr.length == 0) && [activeProfile[@"identifier"] isKindOfClass:NSString.class]) {
        uuidStr = activeProfile[@"identifier"];
    }

    NSUUID *resolvedUUID = uuidStr.length ? [[NSUUID alloc] initWithUUIDString:uuidStr] : nil;
    NSNumber *resolvedMajor = @(mgr.spoofBeaconMajor);
    NSNumber *resolvedMinor = @(mgr.spoofBeaconMinor);

    if (regionOrConstraint) {
        NSUUID *reqUUID = nil;
        if ([regionOrConstraint respondsToSelector:@selector(UUID)]) {
            reqUUID = ((NSUUID *(*)(id, SEL))objc_msgSend)(regionOrConstraint, @selector(UUID));
        } else if ([regionOrConstraint respondsToSelector:@selector(proximityUUID)]) {
            reqUUID = ((NSUUID *(*)(id, SEL))objc_msgSend)(regionOrConstraint, @selector(proximityUUID));
        }
        if ([reqUUID isKindOfClass:[NSUUID class]] && !resolvedUUID) {
            resolvedUUID = reqUUID;
        }
        if ([regionOrConstraint respondsToSelector:@selector(major)]) {
            NSNumber *reqMajor = ((NSNumber *(*)(id, SEL))objc_msgSend)(regionOrConstraint, @selector(major));
            if ([reqMajor isKindOfClass:[NSNumber class]] && [resolvedMajor integerValue] == 0) resolvedMajor = reqMajor;
        }
        if ([regionOrConstraint respondsToSelector:@selector(minor)]) {
            NSNumber *reqMinor = ((NSNumber *(*)(id, SEL))objc_msgSend)(regionOrConstraint, @selector(minor));
            if ([reqMinor isKindOfClass:[NSNumber class]] && [resolvedMinor integerValue] == 0) resolvedMinor = reqMinor;
        }
    }

    if (!resolvedUUID) return nil;

    NSNumber *baseRSSI = [activeProfile[@"rssi"] isKindOfClass:NSNumber.class] ? activeProfile[@"rssi"] : @(-48);
    NSInteger liveRSSI = [PianoRealisticJitteredRSSI(baseRSSI) integerValue];
    PianoMockBeacon *mock = [PianoMockBeacon new];
    mock.proximityUUID = resolvedUUID;
    mock.major = resolvedMajor ?: @0;
    mock.minor = resolvedMinor ?: @0;
    mock.rssi = liveRSSI;
    mock.accuracy = PianoRealisticBeaconAccuracy(liveRSSI);
    mock.proximity = (mock.accuracy < 1.2) ? CLProximityImmediate : CLProximityNear;
    mock.timestamp = [NSDate date];
    return mock;
}

static NSArray *PianoMergeMockBeaconIntoList(NSArray *beacons, PianoMockBeacon *mock) {
    if (!mock) return beacons ?: @[];
    NSMutableArray *result = [NSMutableArray array];
    NSString *mockKey = [NSString stringWithFormat:@"%@:%@:%@",
                         mock.proximityUUID.UUIDString.uppercaseString ?: @"",
                         mock.major ?: @0,
                         mock.minor ?: @0];
    for (id b in beacons ?: @[]) {
        if (object_getClass(b) == PianoMockBeacon.class) continue;
        NSString *bUUID = nil;
        if ([b respondsToSelector:@selector(UUID)]) {
            NSUUID *u = ((NSUUID *(*)(id, SEL))objc_msgSend)(b, @selector(UUID));
            bUUID = [u isKindOfClass:[NSUUID class]] ? u.UUIDString : nil;
        } else if ([b respondsToSelector:@selector(proximityUUID)]) {
            NSUUID *u = ((NSUUID *(*)(id, SEL))objc_msgSend)(b, @selector(proximityUUID));
            bUUID = [u isKindOfClass:[NSUUID class]] ? u.UUIDString : nil;
        }
        NSNumber *bMaj = [b respondsToSelector:@selector(major)] ? ((NSNumber *(*)(id, SEL))objc_msgSend)(b, @selector(major)) : @0;
        NSNumber *bMin = [b respondsToSelector:@selector(minor)] ? ((NSNumber *(*)(id, SEL))objc_msgSend)(b, @selector(minor)) : @0;
        NSString *bKey = [NSString stringWithFormat:@"%@:%@:%@", bUUID.uppercaseString ?: @"", bMaj ?: @0, bMin ?: @0];
        if ([bKey isEqualToString:mockKey]) continue;
        [result addObject:b];
    }
    [result insertObject:mock atIndex:0];
    return [result copy];
}

static CLLocationCoordinate2D (*orig_coordinate)(id, SEL);
static CLLocationCoordinate2D piano_coordinate(id self, SEL _cmd) {
    if (kPianoGPSEnabled) { return kPianoLocation; }
    return orig_coordinate(self, _cmd);
}

@interface PianoProxy : NSProxy <CLLocationManagerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate, AVCapturePhotoCaptureDelegate, AVCaptureVideoDataOutputSampleBufferDelegate>
@property (weak, nonatomic, readonly) id delegate;
- (PianoProxy*)initWithDelegate:(id)delegate locationManager:(CLLocationManager*)manager;
@end
@interface PianoProxy()
@property (weak, nonatomic, readwrite) id delegate;
@property (weak, nonatomic) CLLocationManager *manager;
@end
@implementation PianoProxy
- (PianoProxy*)initWithDelegate:(id)delegate locationManager:(CLLocationManager*)manager {
    self.delegate = delegate;
    self.manager = manager;
    return self;
}
- (BOOL)respondsToSelector:(SEL)aSelector {
    BOOL interceptedCallback = aSelector == @selector(locationManager:didUpdateLocations:) ||
                               aSelector == @selector(locationProvider:didUpdateLocation:) ||
                               aSelector == @selector(imagePickerController:didFinishPickingMediaWithInfo:) ||
                               aSelector == @selector(locationManager:didRangeBeacons:inRegion:) ||
                               aSelector == @selector(locationManager:didRangeBeacons:satisfyingConstraint:) ||
                               aSelector == @selector(captureOutput:didOutputSampleBuffer:fromConnection:);
    if (interceptedCallback) {
        return [self.delegate respondsToSelector:aSelector];
    }
    return class_getInstanceMethod(PianoProxy.class, aSelector) != NULL || [self.delegate respondsToSelector:aSelector];
}
- (void)forwardInvocation:(NSInvocation *)invocation {
    if ([NSStringFromSelector(invocation.selector) isEqualToString:@"locationManager:didUpdateLocations:"] ||
        [NSStringFromSelector(invocation.selector) isEqualToString:@"locationProvider:didUpdateLocation:"] ||
        [NSStringFromSelector(invocation.selector) isEqualToString:@"imagePickerController:didFinishPickingMediaWithInfo:"] ||
        [NSStringFromSelector(invocation.selector) isEqualToString:@"locationManager:didRangeBeacons:inRegion:"] ||
        [NSStringFromSelector(invocation.selector) isEqualToString:@"locationManager:didRangeBeacons:satisfyingConstraint:"] ||
        [NSStringFromSelector(invocation.selector) isEqualToString:@"captureOutput:didOutputSampleBuffer:fromConnection:"]) {
        [invocation invokeWithTarget:self];
    } else if ([self.delegate respondsToSelector:invocation.selector]) {
        [invocation invokeWithTarget:self.delegate];
    }
}
- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel {
    Method method = class_getInstanceMethod(PianoProxy.class, sel);
    if (method) return [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    return [self.delegate methodSignatureForSelector:sel];
}
- (void)locationManager:(CLLocationManager *)manager didUpdateLocations:(NSArray<CLLocation *> *)locations {
    if (kPianoGPSEnabled) {
        CLLocation *loc = [[CLLocation alloc] initWithCoordinate:kPianoLocation altitude:15.0 horizontalAccuracy:5.0 verticalAccuracy:5.0 timestamp:[NSDate date]];
        locations = @[loc];
    }
    [self.delegate locationManager:manager didUpdateLocations:locations];
}
- (void)locationProvider:(id)provider didUpdateLocation:(CLLocation*)location {
    if (kPianoGPSEnabled) {
        location = [[CLLocation alloc] initWithCoordinate:kPianoLocation altitude:15.0 horizontalAccuracy:5.0 verticalAccuracy:5.0 timestamp:[NSDate date]];
    }
    [self.delegate locationProvider:provider didUpdateLocation:location];
}
- (void)locationManager:(CLLocationManager *)manager didRangeBeacons:(NSArray *)beacons inRegion:(CLBeaconRegion *)region {
    for (id beacon in beacons ?: @[]) {
        if (object_getClass(beacon) != PianoMockBeacon.class) {
            [PianoManager.shared recordBeaconObject:beacon];
        }
    }
    NSArray *finalBeacons = beacons ?: @[];
    PianoMockBeacon *mock = PianoBuildMockBeaconForTarget(region);
    if (mock) {
        finalBeacons = PianoMergeMockBeaconIntoList(finalBeacons, mock);
    }
    if ([self.delegate respondsToSelector:@selector(locationManager:didRangeBeacons:inRegion:)]) {
        [self.delegate locationManager:manager didRangeBeacons:finalBeacons inRegion:region];
    }
}
- (void)locationManager:(CLLocationManager *)manager didRangeBeacons:(NSArray *)beacons satisfyingConstraint:(id)beaconConstraint {
    for (id beacon in beacons ?: @[]) {
        if (object_getClass(beacon) != PianoMockBeacon.class) {
            [PianoManager.shared recordBeaconObject:beacon];
        }
    }
    NSArray *finalBeacons = beacons ?: @[];
    PianoMockBeacon *mock = PianoBuildMockBeaconForTarget(beaconConstraint);
    if (mock) {
        finalBeacons = PianoMergeMockBeaconIntoList(finalBeacons, mock);
    }
    if ([self.delegate respondsToSelector:@selector(locationManager:didRangeBeacons:satisfyingConstraint:)]) {
        [self.delegate locationManager:manager didRangeBeacons:finalBeacons satisfyingConstraint:beaconConstraint];
    }
}
- (void)imagePickerController:(UIImagePickerController *)picker didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey, id> *)info {
    NSMutableDictionary *mutInfo = [info mutableCopy];
    if (picker.sourceType == UIImagePickerControllerSourceTypeCamera) {
        if (PianoManager.shared.spoofImage) {
            mutInfo[UIImagePickerControllerOriginalImage] = PianoManager.shared.spoofImage;
            mutInfo[UIImagePickerControllerEditedImage] = PianoManager.shared.spoofImage;
            mutInfo[UIImagePickerControllerMediaType] = (NSString *)kUTTypeImage;
            [mutInfo removeObjectForKey:UIImagePickerControllerMediaURL];
            [mutInfo removeObjectForKey:UIImagePickerControllerLivePhoto];
        } else if (PianoManager.shared.spoofVideoURL) {
            mutInfo[UIImagePickerControllerMediaURL] = PianoManager.shared.spoofVideoURL;
            mutInfo[UIImagePickerControllerMediaType] = (NSString *)kUTTypeMovie;
            [mutInfo removeObjectForKey:UIImagePickerControllerOriginalImage];
            [mutInfo removeObjectForKey:UIImagePickerControllerEditedImage];
            [mutInfo removeObjectForKey:UIImagePickerControllerLivePhoto];
        }
    }
    if ([self.delegate respondsToSelector:@selector(imagePickerController:didFinishPickingMediaWithInfo:)]) {
        [self.delegate imagePickerController:picker didFinishPickingMediaWithInfo:[mutInfo copy]];
    }
}
- (void)captureOutput:(AVCaptureOutput *)output didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer fromConnection:(AVCaptureConnection *)connection {
    if (PianoManager.shared.isEngineEnabled && PianoManager.shared.spoofImage) {
        UIImage *spoofed = PianoManager.shared.spoofImage;
        CVPixelBufferRef pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer);
        if (pixelBuffer) {
            CVPixelBufferLockBaseAddress(pixelBuffer, 0);
            void *data = CVPixelBufferGetBaseAddress(pixelBuffer);
            size_t width = CVPixelBufferGetWidth(pixelBuffer);
            size_t height = CVPixelBufferGetHeight(pixelBuffer);
            CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
            CGContextRef context = CGBitmapContextCreate(data, width, height, 8, CVPixelBufferGetBytesPerRow(pixelBuffer), colorSpace, kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst);
            if (context) {
                CGContextDrawImage(context, CGRectMake(0, 0, width, height), spoofed.CGImage);
                CGContextRelease(context);
            }
            CGColorSpaceRelease(colorSpace);
            CVPixelBufferUnlockBaseAddress(pixelBuffer, 0);
        }
    }
    if ([self.delegate respondsToSelector:@selector(captureOutput:didOutputSampleBuffer:fromConnection:)]) {
        [self.delegate captureOutput:output didOutputSampleBuffer:sampleBuffer fromConnection:connection];
    }
}
@end

@interface PianoCamHook : NSObject @end
@implementation PianoCamHook
+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        [self swizzleCameraConnections];
    });
}
+ (void)swizzleCameraConnections {
    Class stillClass = NSClassFromString(@"AVCaptureStillImageOutput");
    if (stillClass) {
        SEL originalSelector = @selector(captureStillImageAsynchronouslyFromConnection:completionHandler:);
        Method originalMethod = class_getInstanceMethod(stillClass, originalSelector);
        if (originalMethod) {
            IMP originalIMP = method_getImplementation(originalMethod);
            IMP newIMP = imp_implementationWithBlock(^(id self, AVCaptureConnection *connection, void (^handler)(CMSampleBufferRef, NSError*)) {
                BOOL match = NO;
                if (PianoManager.shared.spoofCameraPosition != 0) {
                    for (AVCaptureInputPort *port in connection.inputPorts) {
                        AVCaptureInput *input = port.input;
                        if ([input isKindOfClass:[AVCaptureDeviceInput class]]) {
                            AVCaptureDeviceInput *devInput = (AVCaptureDeviceInput *)input;
                            if (devInput.device.position == PianoManager.shared.spoofCameraPosition) { match = YES; break; }
                        }
                    }
                }
                if (match && PianoManager.shared.spoofImage) {
                    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
                        NSData *imgData = UIImageJPEGRepresentation(PianoManager.shared.spoofImage, 1.0);
                        CMSampleBufferRef sampleBuffer = NULL;
                        CMBlockBufferRef blockBuffer = NULL;
                        CMSampleTimingInfo timingInfo = {CMTimeMake(0, 1), kCMTimeInvalid, kCMTimeInvalid};
                        OSStatus status = CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, (void*)imgData.bytes, imgData.length, kCFAllocatorNull, NULL, 0, imgData.length, 0, &blockBuffer);
                        if (status == kCMBlockBufferNoErr) {
                            CMFormatDescriptionRef format = NULL;
                            CMVideoFormatDescriptionCreate(kCFAllocatorDefault, kCMVideoCodecType_JPEG, 0, 0, NULL, &format);
                            CMSampleBufferCreate(kCFAllocatorDefault, blockBuffer, true, NULL, NULL, format, 1, 1, &timingInfo, 0, NULL, &sampleBuffer);
                            if (format) CFRelease(format);
                        }
                        dispatch_async(dispatch_get_main_queue(), ^{
                            if (handler) handler(sampleBuffer, nil);
                            if (sampleBuffer) CFRelease(sampleBuffer);
                            if (blockBuffer) CFRelease(blockBuffer);
                        });
                    });
                } else {
                    ((void (*)(id, SEL, AVCaptureConnection*, void (^)(CMSampleBufferRef, NSError*)))originalIMP)(self, originalSelector, connection, handler);
                }
            });
            method_setImplementation(originalMethod, newIMP);
            kPianoCameraSpoofSupported = YES;
        }
    }
    Class dataOutputClass = NSClassFromString(@"AVCaptureVideoDataOutput");
    if (dataOutputClass) {
        SEL originalSelector = @selector(setSampleBufferDelegate:queue:);
        Method originalMethod = class_getInstanceMethod(dataOutputClass, originalSelector);
        if (originalMethod) {
            IMP originalIMP = method_getImplementation(originalMethod);
            IMP newIMP = imp_implementationWithBlock(^(id self, id delegate, dispatch_queue_t queue) {
                if (delegate && object_getClass(delegate) != PianoProxy.class && !PianoIsInternalDelegate(delegate)) {
                    PianoProxy *proxy = [[PianoProxy alloc] initWithDelegate:delegate locationManager:nil];
                    @synchronized (pianoRetainer) { [pianoRetainer addObject:proxy]; }
                    ((void (*)(id, SEL, id, dispatch_queue_t))originalIMP)(self, originalSelector, proxy, queue);
                } else {
                    ((void (*)(id, SEL, id, dispatch_queue_t))originalIMP)(self, originalSelector, delegate, queue);
                }
            });
            method_setImplementation(originalMethod, newIMP);
        }
    }
}
@end

static int (*orig_sysctlbyname)(const char *name, void *oldp, size_t *oldlenp, void *newp, size_t newlen);
static int piano_sysctlbyname(const char *name, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    if (PianoManager.shared.isDeviceIDSpoofEnabled && name) {
        NSString *prop = [NSString stringWithUTF8String:name];
        if ([prop isEqualToString:@"hw.machine"]) {
            NSString *fakeModel = [[NSUserDefaults standardUserDefaults] stringForKey:kPianoKeyModel];
            if (fakeModel.length > 0) {
                const char *fakeModelC = [fakeModel UTF8String];
                size_t len = strlen(fakeModelC) + 1;
                if (oldlenp) {
                    if (oldp) {
                        strncpy((char *)oldp, fakeModelC, *oldlenp);
                    }
                    *oldlenp = len;
                }
                return 0;
            }
        }
    }
    return orig_sysctlbyname(name, oldp, oldlenp, newp, newlen);
}

static NSUUID *(*orig_identifierForVendor)(id, SEL);
static NSUUID *piano_identifierForVendor(id self, SEL _cmd) {
    if (PianoManager.shared.isUDIDSpoofEnabled) {
        NSString *custom = [NSUserDefaults.standardUserDefaults stringForKey:kPianoKeyUDID];
        if (custom.length > 0) {
            NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:custom];
            if (uuid) return uuid;
        }
    }
    return orig_identifierForVendor(self, _cmd);
}

static CFTypeRef (*orig_MGCopyAnswer)(CFStringRef prop);
static CFTypeRef piano_MGCopyAnswer(CFStringRef prop) {
    NSString *property = (__bridge NSString *)prop;
    if ([property isEqualToString:@"UniqueDeviceID"] && PianoManager.shared.isUDIDSpoofEnabled) {
        NSString *custom = [NSUserDefaults.standardUserDefaults stringForKey:kPianoKeyUDID];
        if (custom.length > 0) { return CFRetain((__bridge CFTypeRef)custom); }
    }
    return orig_MGCopyAnswer(prop);
}

static id (*orig_NSUserDefaults_objectForKey)(id, SEL, id);
static id piano_NSUserDefaults_objectForKey(id self, SEL _cmd, NSString *key) {
    if ([key caseInsensitiveCompare:@"deviceid"] == NSOrderedSame || [key caseInsensitiveCompare:@"device_id"] == NSOrderedSame || [key caseInsensitiveCompare:@"uuid"] == NSOrderedSame) {
        CFPropertyListRef enabledRef = CFPreferencesCopyAppValue((__bridge CFStringRef)kPianoKeyDeviceIDEnabled, kCFPreferencesCurrentApplication);
        if (enabledRef) {
            BOOL enabled = [(__bridge NSNumber *)enabledRef boolValue];
            CFRelease(enabledRef);
            if (enabled) {
                CFPropertyListRef customRef = CFPreferencesCopyAppValue((__bridge CFStringRef)kPianoKeyDeviceID, kCFPreferencesCurrentApplication);
                if (customRef) {
                    NSString *custom = (__bridge_transfer NSString *)customRef;
                    if (custom.length > 0) return custom;
                }
            }
        }
    }
    return orig_NSUserDefaults_objectForKey(self, _cmd, key);
}

@class PianoFakeService;
@class PianoFakePeripheral;

@interface PianoFakeCharacteristic : NSObject
@property (nonatomic, strong) CBUUID *UUID;
@property (nonatomic, weak) PianoFakeService *service;
@property (nonatomic, assign) CBCharacteristicProperties properties;
@property (nonatomic, strong) NSData *value;
@property (nonatomic, assign) BOOL isNotifying;
@property (nonatomic, strong) NSArray *descriptors;
@end

@implementation PianoFakeCharacteristic
- (instancetype)init {
    self = [super init];
    if (self) {
        _properties = CBCharacteristicPropertyRead | CBCharacteristicPropertyNotify;
        _descriptors = @[];
    }
    return self;
}
- (BOOL)isKindOfClass:(Class)aClass {
    if (aClass == [CBCharacteristic class] || [NSStringFromClass(aClass) isEqualToString:@"CBCharacteristic"]) return YES;
    return [super isKindOfClass:aClass];
}
- (BOOL)isMemberOfClass:(Class)aClass {
    if (aClass == [CBCharacteristic class] || [NSStringFromClass(aClass) isEqualToString:@"CBCharacteristic"]) return YES;
    return [super isMemberOfClass:aClass];
}
@end

@interface PianoFakeService : NSObject
@property (nonatomic, strong) CBUUID *UUID;
@property (nonatomic, assign) BOOL isPrimary;
@property (nonatomic, weak) PianoFakePeripheral *peripheral;
@property (nonatomic, strong) NSArray<PianoFakeCharacteristic *> *characteristics;
@property (nonatomic, strong) NSArray *includedServices;
@end

@implementation PianoFakeService
- (instancetype)init {
    self = [super init];
    if (self) {
        _isPrimary = YES;
        _characteristics = @[];
        _includedServices = @[];
    }
    return self;
}
- (BOOL)isKindOfClass:(Class)aClass {
    if (aClass == [CBService class] || [NSStringFromClass(aClass) isEqualToString:@"CBService"]) return YES;
    return [super isKindOfClass:aClass];
}
- (BOOL)isMemberOfClass:(Class)aClass {
    if (aClass == [CBService class] || [NSStringFromClass(aClass) isEqualToString:@"CBService"]) return YES;
    return [super isMemberOfClass:aClass];
}
@end

@interface PianoFakePeripheral : NSObject
@property (nonatomic, strong) NSUUID *identifier;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, weak) id delegate;
@property (nonatomic, assign) CBPeripheralState fakeState;
@property (nonatomic, copy) NSDictionary *profile;
@property (nonatomic, strong) dispatch_queue_t callbackQueue;
@property (nonatomic, strong) NSArray<PianoFakeService *> *virtualServices;
@end

@implementation PianoFakePeripheral
- (instancetype)init {
    self = [super init];
    if (self) {
        _fakeState = CBPeripheralStateDisconnected;
        _callbackQueue = dispatch_get_main_queue();
        _virtualServices = @[];
    }
    return self;
}
- (BOOL)isKindOfClass:(Class)aClass {
    if (aClass == [CBPeripheral class] || [NSStringFromClass(aClass) isEqualToString:@"CBPeripheral"]) return YES;
    return [super isKindOfClass:aClass];
}
- (BOOL)isMemberOfClass:(Class)aClass {
    if (aClass == [CBPeripheral class] || [NSStringFromClass(aClass) isEqualToString:@"CBPeripheral"]) return YES;
    return [super isMemberOfClass:aClass];
}
- (CBPeripheralState)state { return self.fakeState; }
- (NSArray *)services { return self.virtualServices ?: @[]; }
- (BOOL)canSendWriteWithoutResponse { return YES; }
- (NSUInteger)maximumWriteValueLengthForType:(CBCharacteristicWriteType)type { return 185; }
- (void)rebuildVirtualServicesWithFilter:(NSArray<CBUUID *> *)filterUUIDs {
    NSMutableArray<NSString *> *uuidStrings = [NSMutableArray array];
    for (NSString *s in self.profile[@"serviceUUIDs"] ?: @[]) {
        if ([s isKindOfClass:NSString.class] && s.length && ![uuidStrings containsObject:s]) [uuidStrings addObject:s];
    }
    NSDictionary *serviceData = [self.profile[@"serviceData"] isKindOfClass:NSDictionary.class] ? self.profile[@"serviceData"] : @{};
    for (NSString *k in serviceData) {
        if ([k isKindOfClass:NSString.class] && k.length && ![uuidStrings containsObject:k]) [uuidStrings addObject:k];
    }
    for (CBUUID *req in filterUUIDs ?: @[]) {
        if ([req respondsToSelector:@selector(UUIDString)] && req.UUIDString.length && ![uuidStrings containsObject:req.UUIDString]) {
            [uuidStrings addObject:req.UUIDString];
        }
    }
    if (uuidStrings.count == 0) {
        [uuidStrings addObject:@"180A"]; // Standard Device Information Service fallback
    }
    NSMutableArray<PianoFakeService *> *built = [NSMutableArray array];
    for (NSString *uStr in uuidStrings) {
        CBUUID *svcUUID = nil;
        @try { svcUUID = [CBUUID UUIDWithString:uStr]; } @catch (__unused NSException *e) { svcUUID = nil; }
        if (!svcUUID) continue;
        PianoFakeService *svc = [PianoFakeService new];
        svc.UUID = svcUUID;
        svc.peripheral = self;
        PianoFakeCharacteristic *ch = [PianoFakeCharacteristic new];
        ch.UUID = svcUUID;
        ch.service = svc;
        NSString *hex = [serviceData[uStr] isKindOfClass:NSString.class] ? serviceData[uStr] : nil;
        ch.value = hex.length ? PianoDataFromHex(hex) : [self.name ?: @"Beacon" dataUsingEncoding:NSUTF8StringEncoding];
        svc.characteristics = @[ch];
        [built addObject:svc];
    }
    self.virtualServices = [built copy];
}
- (void)discoverServices:(NSArray<CBUUID *> *)serviceUUIDs {
    [self rebuildVirtualServicesWithFilter:serviceUUIDs];
    id delegate = self.delegate;
    dispatch_queue_t q = self.callbackQueue ?: dispatch_get_main_queue();
    if ([delegate respondsToSelector:@selector(peripheral:didDiscoverServices:)]) {
        dispatch_async(q, ^{
            [delegate peripheral:(CBPeripheral *)(id)self didDiscoverServices:nil];
        });
    }
}
- (void)discoverIncludedServices:(NSArray<CBUUID *> *)includedServiceUUIDs forService:(CBService *)service {
    id delegate = self.delegate;
    dispatch_queue_t q = self.callbackQueue ?: dispatch_get_main_queue();
    if ([delegate respondsToSelector:@selector(peripheral:didDiscoverIncludedServicesForService:error:)]) {
        dispatch_async(q, ^{
            [delegate peripheral:(CBPeripheral *)(id)self didDiscoverIncludedServicesForService:service error:nil];
        });
    }
}
- (void)discoverCharacteristics:(NSArray<CBUUID *> *)characteristicUUIDs forService:(CBService *)service {
    if ([service isKindOfClass:[PianoFakeService class]] && characteristicUUIDs.count > 0) {
        PianoFakeService *fakeSvc = (PianoFakeService *)service;
        NSMutableArray<PianoFakeCharacteristic *> *chars = [NSMutableArray arrayWithArray:fakeSvc.characteristics ?: @[]];
        for (CBUUID *reqUUID in characteristicUUIDs) {
            BOOL exists = NO;
            for (PianoFakeCharacteristic *existing in chars) {
                if ([existing.UUID isEqual:reqUUID]) { exists = YES; break; }
            }
            if (!exists) {
                PianoFakeCharacteristic *ch = [PianoFakeCharacteristic new];
                ch.UUID = reqUUID;
                ch.service = fakeSvc;
                ch.value = [self.name ?: @"Beacon" dataUsingEncoding:NSUTF8StringEncoding];
                [chars addObject:ch];
            }
        }
        fakeSvc.characteristics = [chars copy];
    }
    id delegate = self.delegate;
    dispatch_queue_t q = self.callbackQueue ?: dispatch_get_main_queue();
    if ([delegate respondsToSelector:@selector(peripheral:didDiscoverCharacteristicsForService:error:)]) {
        dispatch_async(q, ^{
            [delegate peripheral:(CBPeripheral *)(id)self didDiscoverCharacteristicsForService:service error:nil];
        });
    }
}
- (void)readValueForCharacteristic:(CBCharacteristic *)characteristic {
    id delegate = self.delegate;
    dispatch_queue_t q = self.callbackQueue ?: dispatch_get_main_queue();
    if ([delegate respondsToSelector:@selector(peripheral:didUpdateValueForCharacteristic:error:)]) {
        dispatch_async(q, ^{
            [delegate peripheral:(CBPeripheral *)(id)self didUpdateValueForCharacteristic:characteristic error:nil];
        });
    }
}
- (void)writeValue:(NSData *)data forCharacteristic:(CBCharacteristic *)characteristic type:(CBCharacteristicWriteType)type {
    if ([characteristic isKindOfClass:[PianoFakeCharacteristic class]]) {
        ((PianoFakeCharacteristic *)characteristic).value = data;
    }
    if (type == CBCharacteristicWriteWithResponse) {
        id delegate = self.delegate;
        dispatch_queue_t q = self.callbackQueue ?: dispatch_get_main_queue();
        if ([delegate respondsToSelector:@selector(peripheral:didWriteValueForCharacteristic:error:)]) {
            dispatch_async(q, ^{
                [delegate peripheral:(CBPeripheral *)(id)self didWriteValueForCharacteristic:characteristic error:nil];
            });
        }
    }
}
- (void)setNotifyValue:(BOOL)enabled forCharacteristic:(CBCharacteristic *)characteristic {
    if ([characteristic isKindOfClass:[PianoFakeCharacteristic class]]) {
        ((PianoFakeCharacteristic *)characteristic).isNotifying = enabled;
    }
    id delegate = self.delegate;
    dispatch_queue_t q = self.callbackQueue ?: dispatch_get_main_queue();
    if ([delegate respondsToSelector:@selector(peripheral:didUpdateNotificationStateForCharacteristic:error:)]) {
        dispatch_async(q, ^{
            [delegate peripheral:(CBPeripheral *)(id)self didUpdateNotificationStateForCharacteristic:characteristic error:nil];
        });
    }
}
- (void)readRSSI {
    id delegate = self.delegate;
    NSNumber *baseRSSI = self.profile[@"rssi"] ?: PianoManager.shared.activeBleProfile[@"rssi"] ?: @(-48);
    NSNumber *rssi = PianoRealisticJitteredRSSI(baseRSSI);
    dispatch_queue_t q = self.callbackQueue ?: dispatch_get_main_queue();
    if ([delegate respondsToSelector:@selector(peripheral:didReadRSSI:error:)]) {
        dispatch_async(q, ^{
            [delegate peripheral:(CBPeripheral *)(id)self didReadRSSI:rssi error:nil];
        });
    }
}
@end

static NSDictionary *PianoAdvertisementFromProfile(NSDictionary *profile) {
    NSMutableDictionary *adv = [NSMutableDictionary dictionary];
    NSString *name = profile[@"name"];
    if ([name isKindOfClass:NSString.class] && name.length) adv[CBAdvertisementDataLocalNameKey] = name;
    NSNumber *connectable = [profile[@"isConnectable"] isKindOfClass:NSNumber.class] ? profile[@"isConnectable"] : @YES;
    adv[CBAdvertisementDataIsConnectable] = connectable;
    NSNumber *txPower = [profile[@"txPowerLevel"] isKindOfClass:NSNumber.class] ? profile[@"txPowerLevel"] : @(-59);
    adv[CBAdvertisementDataTxPowerLevelKey] = txPower;
    adv[@"kCBAdvDataTimestamp"] = @(CFAbsoluteTimeGetCurrent());
    NSMutableArray *uuids = [NSMutableArray array];
    for (NSString *uuidString in profile[@"serviceUUIDs"] ?: @[]) {
        if ([uuidString isKindOfClass:NSString.class] && uuidString.length) {
            @try {
                CBUUID *u = [CBUUID UUIDWithString:uuidString];
                if (u) [uuids addObject:u];
            } @catch (__unused NSException *e) {}
        }
    }
    if (uuids.count) adv[CBAdvertisementDataServiceUUIDsKey] = uuids;
    NSData *manufacturer = PianoDataFromHex(profile[@"manufacturerData"]);
    if (manufacturer.length) adv[CBAdvertisementDataManufacturerDataKey] = manufacturer;
    NSMutableDictionary *serviceData = [NSMutableDictionary dictionary];
    NSDictionary *rawServiceData = profile[@"serviceData"];
    if ([rawServiceData isKindOfClass:NSDictionary.class]) {
        [rawServiceData enumerateKeysAndObjectsUsingBlock:^(id key, NSString *hex, BOOL *stop) {
            NSData *data = PianoDataFromHex(hex);
            if ([key isKindOfClass:NSString.class] && [key length] && data.length) {
                @try {
                    CBUUID *u = [CBUUID UUIDWithString:key];
                    if (u) serviceData[u] = data;
                } @catch (__unused NSException *e) {}
            }
        }];
    }
    if (serviceData.count) adv[CBAdvertisementDataServiceDataKey] = serviceData;
    return adv;
}

static uint32_t PianoReadBigEndianUInt32(const uint8_t *bytes) {
    return ((uint32_t)bytes[0] << 24) |
           ((uint32_t)bytes[1] << 16) |
           ((uint32_t)bytes[2] << 8) |
           (uint32_t)bytes[3];
}

static void PianoWriteBigEndianUInt32(uint8_t *bytes, uint32_t value) {
    bytes[0] = (uint8_t)(value >> 24);
    bytes[1] = (uint8_t)(value >> 16);
    bytes[2] = (uint8_t)(value >> 8);
    bytes[3] = (uint8_t)value;
}

static BOOL PianoCBUUIDMatchesShortUUID(CBUUID *uuid, NSString *shortUUID) {
    NSString *value = uuid.UUIDString.uppercaseString;
    NSString *target = shortUUID.uppercaseString;
    if ([value isEqualToString:target]) return YES;
    NSString *expanded = [NSString stringWithFormat:@"0000%@-0000-1000-8000-00805F9B34FB", target];
    return [value isEqualToString:expanded];
}

static NSData *PianoMutatedBeaconServiceData(CBUUID *uuid, NSData *original, uint64_t sequence, NSTimeInterval elapsed) {
    if (![original isKindOfClass:NSData.class] || original.length == 0) return original;
    BOOL isFEAA = PianoCBUUIDMatchesShortUUID(uuid, @"FEAA");
    BOOL isFFE0 = PianoCBUUIDMatchesShortUUID(uuid, @"FFE0");
    if (!isFEAA && !isFFE0) return original;
    NSMutableData *mutated = [original mutableCopy];
    uint8_t *bytes = (uint8_t *)mutated.mutableBytes;
    if (mutated.length >= 14 && bytes[0] == 0x20) {
        uint32_t baseAdvertisementCount = PianoReadBigEndianUInt32(bytes + 6);
        uint32_t baseTime = PianoReadBigEndianUInt32(bytes + 10);
        uint32_t elapsedTenths = (uint32_t)MAX(0.0, floor(elapsed * 10.0));
        PianoWriteBigEndianUInt32(bytes + 6, baseAdvertisementCount + (uint32_t)sequence);
        PianoWriteBigEndianUInt32(bytes + 10, baseTime + elapsedTenths);
        return mutated;
    }
    if (isFFE0 && mutated.length >= 4) {
        NSUInteger offset = mutated.length - 4;
        uint32_t baseCounter = PianoReadBigEndianUInt32(bytes + offset);
        PianoWriteBigEndianUInt32(bytes + offset, baseCounter + (uint32_t)sequence);
        return mutated;
    }
    return original;
}

static NSDictionary *PianoDynamicAdvertisementFromProfile(NSDictionary *profile, uint64_t sequence, NSTimeInterval elapsed) {
    NSMutableDictionary *advertisement = [PianoAdvertisementFromProfile(profile) mutableCopy];
    NSDictionary *serviceData = advertisement[CBAdvertisementDataServiceDataKey];
    NSMutableDictionary *dynamicServiceData = [NSMutableDictionary dictionaryWithDictionary:
                                               [serviceData isKindOfClass:NSDictionary.class] ? serviceData : @{}];
    NSDictionary *frameGroups = [profile[@"serviceDataFrames"] isKindOfClass:NSDictionary.class]
        ? profile[@"serviceDataFrames"]
        : @{};
    BOOL emitTLM = (sequence % 2) == 0;
    [frameGroups enumerateKeysAndObjectsUsingBlock:^(NSString *uuidString, NSDictionary *frames, BOOL *stop) {
        if (![uuidString isKindOfClass:NSString.class] ||
            ![frames isKindOfClass:NSDictionary.class]) return;
        NSString *uidHex = [frames[@"uid"] isKindOfClass:NSString.class] ? frames[@"uid"] : nil;
        NSString *tlmHex = [frames[@"tlm"] isKindOfClass:NSString.class] ? frames[@"tlm"] : nil;
        if (uidHex.length == 0 || tlmHex.length == 0) return;
        NSData *selectedFrame = PianoDataFromHex(emitTLM ? tlmHex : uidHex);
        if (selectedFrame.length == 0) return;
        CBUUID *uuid = [CBUUID UUIDWithString:uuidString];
        if (uuid) dynamicServiceData[uuid] = selectedFrame;
    }];
    NSDictionary *selectedServiceData = [dynamicServiceData copy];
    [selectedServiceData enumerateKeysAndObjectsUsingBlock:^(CBUUID *uuid, NSData *data, BOOL *stop) {
        NSData *mutated = PianoMutatedBeaconServiceData(uuid, data, sequence, elapsed);
        if (mutated) dynamicServiceData[uuid] = mutated;
    }];
    if (dynamicServiceData.count) advertisement[CBAdvertisementDataServiceDataKey] = dynamicServiceData;
    return advertisement;
}

static PianoFakePeripheral *PianoFakePeripheralFromProfile(NSDictionary *profile, dispatch_queue_t queue) {
    NSString *identifier = profile[@"identifier"] ?: profile[@"id"];
    PianoFakePeripheral *fake = [PianoFakePeripheral new];
    fake.identifier = [[NSUUID alloc] initWithUUIDString:identifier] ?: NSUUID.UUID;
    fake.name = [profile[@"name"] isKindOfClass:NSString.class] && [profile[@"name"] length] ? profile[@"name"] : PianoLoc(@"بيانو - محفوظة", @"Piano - Saved");
    fake.profile = [profile copy];
    fake.callbackQueue = queue ?: dispatch_get_main_queue();
    fake.fakeState = CBPeripheralStateDisconnected;
    [fake rebuildVirtualServicesWithFilter:nil];
    return fake;
}

@interface PianoCBProxy : NSProxy <CBCentralManagerDelegate>
@property (weak, nonatomic, readonly) id delegate;
@property (weak, nonatomic) CBCentralManager *manager;
@property (strong, nonatomic, readonly) dispatch_queue_t callbackQueue;
- (instancetype)initWithDelegate:(id)delegate manager:(CBCentralManager *)manager queue:(dispatch_queue_t)queue;
@end

@implementation PianoCBProxy
- (instancetype)initWithDelegate:(id)delegate manager:(CBCentralManager *)manager queue:(dispatch_queue_t)queue {
    _delegate = delegate;
    _manager = manager;
    _callbackQueue = queue ?: dispatch_get_main_queue();
    return self;
}
- (BOOL)respondsToSelector:(SEL)aSelector {
    if (aSelector == @selector(centralManager:didDiscoverPeripheral:advertisementData:RSSI:) ||
        aSelector == @selector(centralManager:didConnectPeripheral:)) return YES;
    return [self.delegate respondsToSelector:aSelector];
}
- (void)forwardInvocation:(NSInvocation *)invocation {
    SEL sel = invocation.selector;
    if ([self.delegate respondsToSelector:sel]) {
        [invocation invokeWithTarget:self.delegate];
    }
}
- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel {
    return [self.delegate methodSignatureForSelector:sel] ?: [NSObject instanceMethodSignatureForSelector:@selector(description)];
}
- (void)centralManager:(CBCentralManager *)central didDiscoverPeripheral:(CBPeripheral *)peripheral advertisementData:(NSDictionary *)advertisementData RSSI:(NSNumber *)RSSI {
    if (object_getClass((id)peripheral) != PianoFakePeripheral.class) {
        [PianoManager.shared recordBluetoothPeripheral:peripheral advertisementData:advertisementData RSSI:RSSI connected:NO];
    }
    if ([self.delegate respondsToSelector:_cmd]) {
        [self.delegate centralManager:central didDiscoverPeripheral:peripheral advertisementData:advertisementData RSSI:RSSI];
    }
}
- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    if (object_getClass((id)peripheral) != PianoFakePeripheral.class) {
        [PianoManager.shared recordBluetoothPeripheral:peripheral advertisementData:@{} RSSI:@(-45) connected:YES];
    }
    if ([self.delegate respondsToSelector:_cmd]) {
        [self.delegate centralManager:central didConnectPeripheral:peripheral];
    }
}
@end

@interface PianoCBDynamicScanSession : NSObject
@property (weak, nonatomic) CBCentralManager *manager;
@property (strong, nonatomic) dispatch_queue_t workerQueue;
@property (strong, nonatomic) dispatch_source_t timer;
@property (copy, nonatomic) NSDictionary *profile;
@property (copy, nonatomic) NSArray<CBUUID *> *requestedServices;
@property (strong, nonatomic) PianoFakePeripheral *fakePeripheral;
@property (nonatomic) uint64_t sequence;
@property (nonatomic) uint64_t generation;
@property (nonatomic) NSTimeInterval startedAt;
@property (nonatomic) BOOL deliveryPending;
@property (nonatomic) BOOL isActivelyScanning;
- (instancetype)initWithManager:(CBCentralManager *)manager;
- (void)startWithProfile:(NSDictionary *)profile services:(NSArray<CBUUID *> *)services;
- (void)stop;
@end

@implementation PianoCBDynamicScanSession
- (instancetype)initWithManager:(CBCentralManager *)manager {
    self = [super init];
    if (self) {
        _manager = manager;
        _workerQueue = dispatch_queue_create("com.piano.bluetooth.dynamic-scan", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}
- (void)cancelTimerLocked {
    self.generation += 1;
    self.deliveryPending = NO;
    self.isActivelyScanning = NO;
    if (self.timer) {
        dispatch_source_cancel(self.timer);
        self.timer = nil;
    }
    self.profile = nil;
    self.requestedServices = nil;
    self.fakePeripheral = nil;
}
- (void)emitLockedForGeneration:(uint64_t)generation {
    if (generation != self.generation || self.deliveryPending || !self.timer) return;
    CBCentralManager *central = self.manager;
    NSDictionary *profile = self.profile;
    PianoFakePeripheral *fake = self.fakePeripheral;
    NSArray<CBUUID *> *reqServices = self.requestedServices;
    NSString *profileIdentifier = profile[@"identifier"] ?: profile[@"id"];
    PianoManager *manager = PianoManager.shared;
    if (!central || !profile || !fake || !manager.isBluetoothSpoofEnabled ||
        ![manager.activeBleProfileID isEqualToString:profileIdentifier]) {
        [self cancelTimerLocked];
        return;
    }
    uint64_t sequence = ++self.sequence;
    NSTimeInterval elapsed = MAX(0.0, NSProcessInfo.processInfo.systemUptime - self.startedAt);
    NSMutableDictionary *advertisement = [PianoDynamicAdvertisementFromProfile(profile, sequence, elapsed) mutableCopy];
    // Ensure service UUID filter requested by the host app is present so strict scanners accept the packet
    if (reqServices.count > 0) {
        NSMutableArray<CBUUID *> *mergedUUIDs = [NSMutableArray arrayWithArray:
            [advertisement[CBAdvertisementDataServiceUUIDsKey] isKindOfClass:NSArray.class]
                ? advertisement[CBAdvertisementDataServiceUUIDsKey]
                : @[]];
        for (CBUUID *reqUUID in reqServices) {
            if ([reqUUID isKindOfClass:CBUUID.class] && ![mergedUUIDs containsObject:reqUUID]) {
                [mergedUUIDs addObject:reqUUID];
            }
        }
        if (mergedUUIDs.count) advertisement[CBAdvertisementDataServiceUUIDsKey] = [mergedUUIDs copy];
    }
    NSNumber *baseRSSI = [profile[@"rssi"] isKindOfClass:NSNumber.class] ? profile[@"rssi"] : @(-50);
    NSNumber *rssi = PianoRealisticJitteredRSSI(baseRSSI);
    id currentDelegate = central.delegate;
    dispatch_queue_t callbackQueue = dispatch_get_main_queue();
    if (object_getClass(currentDelegate) == PianoCBProxy.class) {
        callbackQueue = ((PianoCBProxy *)currentDelegate).callbackQueue ?: callbackQueue;
    }
    fake.callbackQueue = callbackQueue;
    self.deliveryPending = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(callbackQueue, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        __block BOOL isCurrent = NO;
        dispatch_sync(strongSelf.workerQueue, ^{
            isCurrent = strongSelf.timer && strongSelf.generation == generation;
        });
        if (isCurrent) {
            id delegate = central.delegate;
            SEL selector = @selector(centralManager:didDiscoverPeripheral:advertisementData:RSSI:);
            if ([delegate respondsToSelector:selector]) {
                [delegate centralManager:central
                    didDiscoverPeripheral:(CBPeripheral *)(id)fake
                         advertisementData:[advertisement copy]
                                      RSSI:rssi];
            }
        }
        dispatch_async(strongSelf.workerQueue, ^{
            if (strongSelf.generation == generation) strongSelf.deliveryPending = NO;
        });
    });
}
- (void)startWithProfile:(NSDictionary *)profile services:(NSArray<CBUUID *> *)services {
    NSDictionary *snapshot = [profile copy];
    NSArray<CBUUID *> *serviceSnapshot = [services copy];
    if (!snapshot) {
        [self stop];
        return;
    }
    dispatch_async(self.workerQueue, ^{
        [self cancelTimerLocked];
        self.profile = snapshot;
        self.requestedServices = serviceSnapshot;
        CBCentralManager *central = self.manager;
        dispatch_queue_t q = dispatch_get_main_queue();
        if (central && object_getClass(central.delegate) == PianoCBProxy.class) {
            q = ((PianoCBProxy *)central.delegate).callbackQueue ?: q;
        }
        self.fakePeripheral = PianoFakePeripheralFromProfile(snapshot, q);
        if (serviceSnapshot.count > 0) {
            [self.fakePeripheral rebuildVirtualServicesWithFilter:serviceSnapshot];
        }
        self.sequence = 0;
        self.startedAt = NSProcessInfo.processInfo.systemUptime;
        self.isActivelyScanning = YES;
        uint64_t generation = self.generation;
        dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self.workerQueue);
        self.timer = timer;
        // Realistic ~850ms advertisement cadence with 180ms leeway (looks natural to anti-spoof checks)
        dispatch_source_set_timer(timer,
                                  dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)),
                                  (uint64_t)(0.85 * NSEC_PER_SEC),
                                  (uint64_t)(0.18 * NSEC_PER_SEC));
        __weak typeof(self) weakSelf = self;
        dispatch_source_set_event_handler(timer, ^{
            [weakSelf emitLockedForGeneration:generation];
        });
        dispatch_resume(timer);
    });
}
- (void)stop {
    dispatch_async(self.workerQueue, ^{
        [self cancelTimerLocked];
    });
}
- (void)dealloc {
    if (_timer) dispatch_source_cancel(_timer);
}
@end

static char kPianoCBProxyAssociationKey;
static char kPianoCBDynamicScanAssociationKey;

static dispatch_queue_t PianoCallbackQueueForCentral(CBCentralManager *central) {
    if (!central) return dispatch_get_main_queue();
    id del = central.delegate;
    if (del && object_getClass(del) == PianoCBProxy.class) {
        return ((PianoCBProxy *)del).callbackQueue ?: dispatch_get_main_queue();
    }
    PianoCBProxy *associated = objc_getAssociatedObject(central, &kPianoCBProxyAssociationKey);
    if (associated && associated.callbackQueue) return associated.callbackQueue;
    return dispatch_get_main_queue();
}

static void PianoStartDynamicBluetoothScan(CBCentralManager *central, NSArray<CBUUID *> *services) {
    if (!central) return;
    NSDictionary *profile = PianoManager.shared.activeBleProfile;
    PianoCBDynamicScanSession *session = objc_getAssociatedObject(central, &kPianoCBDynamicScanAssociationKey);
    if (!profile) {
        [session stop];
        return;
    }
    if (!session) {
        session = [[PianoCBDynamicScanSession alloc] initWithManager:central];
        objc_setAssociatedObject(central, &kPianoCBDynamicScanAssociationKey, session, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [session startWithProfile:profile services:services];
}

static void PianoStopDynamicBluetoothScan(CBCentralManager *central) {
    PianoCBDynamicScanSession *session = objc_getAssociatedObject(central, &kPianoCBDynamicScanAssociationKey);
    [session stop];
}

static NSUUID * (*orig_CBPeripheral_identifier)(CBPeripheral*, SEL);
static NSUUID * override_CBPeripheral_identifier(CBPeripheral *self, SEL _cmd) {
    NSUUID *original = orig_CBPeripheral_identifier ? orig_CBPeripheral_identifier(self, _cmd) : nil;
    NSDictionary *profile = PianoManager.shared.activeBleProfile;
    NSString *identifier = profile[@"identifier"] ?: profile[@"id"];
    if (profile && original.UUIDString.length && [original.UUIDString isEqualToString:identifier]) {
        return [[NSUUID alloc] initWithUUIDString:identifier] ?: original;
    }
    return original;
}

static NSString * (*orig_CBPeripheral_name)(CBPeripheral*, SEL);
static NSString * override_CBPeripheral_name(CBPeripheral *self, SEL _cmd) {
    NSString *original = orig_CBPeripheral_name ? orig_CBPeripheral_name(self, _cmd) : nil;
    NSDictionary *profile = PianoManager.shared.activeBleProfile;
    NSString *identifier = profile[@"identifier"] ?: profile[@"id"];
    NSUUID *peripheralID = orig_CBPeripheral_identifier ? orig_CBPeripheral_identifier(self, @selector(identifier)) : nil;
    if (profile && [peripheralID.UUIDString isEqualToString:identifier]) {
        NSString *name = profile[@"name"];
        return name.length ? name : (original ?: PianoLoc(@"بيانو - محفوظة", @"Piano - Saved"));
    }
    return original;
}

static CBPeripheralState (*orig_CBPeripheral_state)(CBPeripheral*, SEL);
static CBPeripheralState override_CBPeripheral_state(CBPeripheral *self, SEL _cmd) {
    NSDictionary *profile = PianoManager.shared.activeBleProfile;
    NSString *identifier = profile[@"identifier"] ?: profile[@"id"];
    NSUUID *peripheralID = orig_CBPeripheral_identifier ? orig_CBPeripheral_identifier(self, @selector(identifier)) : nil;
    if (profile && [peripheralID.UUIDString isEqualToString:identifier]) {
        return CBPeripheralStateConnected;
    }
    return orig_CBPeripheral_state(self, _cmd);
}

static void (*orig_CBCentralManager_setDelegate)(CBCentralManager*, SEL, id);
static id (*orig_CBCentralManager_initWithDelegate_queue)(CBCentralManager*, SEL, id, dispatch_queue_t);
static id override_CBCentralManager_initWithDelegate_queue(CBCentralManager *self, SEL _cmd, id delegate, dispatch_queue_t queue) {
    if (delegate && object_getClass(delegate) != PianoCBProxy.class && !PianoIsInternalDelegate(delegate)) {
        PianoCBProxy *proxy = [[PianoCBProxy alloc] initWithDelegate:delegate manager:nil queue:queue];
        CBCentralManager *central = orig_CBCentralManager_initWithDelegate_queue(self, _cmd, proxy, queue);
        if (!central) return nil;
        proxy.manager = central;
        objc_setAssociatedObject(central, &kPianoCBProxyAssociationKey, proxy, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return central;
    }
    return orig_CBCentralManager_initWithDelegate_queue(self, _cmd, delegate, queue);
}

static id (*orig_CBCentralManager_initWithDelegate_queue_options)(CBCentralManager*, SEL, id, dispatch_queue_t, NSDictionary*);
static id override_CBCentralManager_initWithDelegate_queue_options(CBCentralManager *self, SEL _cmd, id delegate, dispatch_queue_t queue, NSDictionary *options) {
    if (delegate && object_getClass(delegate) != PianoCBProxy.class && !PianoIsInternalDelegate(delegate)) {
        PianoCBProxy *proxy = [[PianoCBProxy alloc] initWithDelegate:delegate manager:nil queue:queue];
        CBCentralManager *central = orig_CBCentralManager_initWithDelegate_queue_options(self, _cmd, proxy, queue, options);
        if (!central) return nil;
        proxy.manager = central;
        objc_setAssociatedObject(central, &kPianoCBProxyAssociationKey, proxy, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return central;
    }
    return orig_CBCentralManager_initWithDelegate_queue_options(self, _cmd, delegate, queue, options);
}

static void override_CBCentralManager_setDelegate(CBCentralManager *self, SEL _cmd, id delegate) {
    if (delegate && object_getClass(delegate) != PianoCBProxy.class && !PianoIsInternalDelegate(delegate)) {
        PianoCBProxy *oldProxy = objc_getAssociatedObject(self, &kPianoCBProxyAssociationKey);
        dispatch_queue_t queue = oldProxy.callbackQueue ?: dispatch_get_main_queue();
        PianoCBProxy *proxy = [[PianoCBProxy alloc] initWithDelegate:delegate manager:self queue:queue];
        objc_setAssociatedObject(self, &kPianoCBProxyAssociationKey, proxy, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        orig_CBCentralManager_setDelegate(self, _cmd, proxy);
    } else {
        if (object_getClass(delegate) == PianoCBProxy.class) {
            objc_setAssociatedObject(self, &kPianoCBProxyAssociationKey, delegate, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        } else {
            objc_setAssociatedObject(self, &kPianoCBProxyAssociationKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (!delegate) PianoStopDynamicBluetoothScan(self);
        }
        orig_CBCentralManager_setDelegate(self, _cmd, delegate);
    }
}

static void (*orig_CBCentralManager_scanForPeripherals)(CBCentralManager*, SEL, NSArray*, NSDictionary*);
static void override_CBCentralManager_scanForPeripherals(CBCentralManager *self, SEL _cmd, NSArray *services, NSDictionary *options) {
    if (orig_CBCentralManager_scanForPeripherals) {
        @try { orig_CBCentralManager_scanForPeripherals(self, _cmd, services, options); } @catch (__unused NSException *e) {}
    }
    PianoStartDynamicBluetoothScan(self, services);
}

static void (*orig_CBCentralManager_stopScan)(CBCentralManager*, SEL);
static void override_CBCentralManager_stopScan(CBCentralManager *self, SEL _cmd) {
    PianoStopDynamicBluetoothScan(self);
    if (orig_CBCentralManager_stopScan) {
        orig_CBCentralManager_stopScan(self, _cmd);
    }
}

static BOOL (*orig_CBCentralManager_isScanning)(CBCentralManager*, SEL);
static BOOL override_CBCentralManager_isScanning(CBCentralManager *self, SEL _cmd) {
    PianoCBDynamicScanSession *session = objc_getAssociatedObject(self, &kPianoCBDynamicScanAssociationKey);
    if (session && session.isActivelyScanning) return YES;
    return orig_CBCentralManager_isScanning ? orig_CBCentralManager_isScanning(self, _cmd) : NO;
}

static CBManagerState (*orig_CBManager_state)(CBManager*, SEL);
static CBManagerState override_CBManager_state(CBManager *self, SEL _cmd) {
    CBManagerState realState = orig_CBManager_state ? orig_CBManager_state(self, _cmd) : CBManagerStateUnknown;
    if (PianoManager.shared.isBluetoothSpoofEnabled && PianoManager.shared.activeBleProfile != nil &&
        [self isKindOfClass:[CBCentralManager class]] &&
        !PianoIsInternalDelegate(((CBCentralManager *)self).delegate)) {
        if (realState != CBManagerStatePoweredOn) {
            return CBManagerStatePoweredOn;
        }
    }
    return realState;
}

static CBManagerAuthorization (*orig_CBManager_classAuthorization)(Class, SEL);
static CBManagerAuthorization override_CBManager_classAuthorization(Class self, SEL _cmd) {
    CBManagerAuthorization realAuth = orig_CBManager_classAuthorization ? orig_CBManager_classAuthorization(self, _cmd) : CBManagerAuthorizationAllowedAlways;
    if (PianoManager.shared.isBluetoothSpoofEnabled && PianoManager.shared.activeBleProfile != nil) {
        return CBManagerAuthorizationAllowedAlways;
    }
    return realAuth;
}

static CBManagerAuthorization (*orig_CBManager_instanceAuthorization)(CBManager*, SEL);
static CBManagerAuthorization override_CBManager_instanceAuthorization(CBManager *self, SEL _cmd) {
    CBManagerAuthorization realAuth = orig_CBManager_instanceAuthorization ? orig_CBManager_instanceAuthorization(self, _cmd) : CBManagerAuthorizationAllowedAlways;
    if (PianoManager.shared.isBluetoothSpoofEnabled && PianoManager.shared.activeBleProfile != nil) {
        return CBManagerAuthorizationAllowedAlways;
    }
    return realAuth;
}

static NSArray<CBPeripheral *> * (*orig_CBCentralManager_retrievePeripherals)(CBCentralManager*, SEL, NSArray<NSUUID *> *);
static NSArray<CBPeripheral *> * override_CBCentralManager_retrievePeripherals(CBCentralManager *self, SEL _cmd, NSArray<NSUUID *> *identifiers) {
    NSArray<CBPeripheral *> *realList = orig_CBCentralManager_retrievePeripherals ? orig_CBCentralManager_retrievePeripherals(self, _cmd, identifiers) : @[];
    NSDictionary *profile = PianoManager.shared.activeBleProfile;
    if (!profile) return realList;
    NSString *activeID = profile[@"identifier"] ?: profile[@"id"];
    if (!activeID.length) return realList;
    BOOL requested = NO;
    for (NSUUID *u in identifiers ?: @[]) {
        if ([u.UUIDString caseInsensitiveCompare:activeID] == NSOrderedSame) { requested = YES; break; }
    }
    if (!requested) return realList;
    for (CBPeripheral *p in realList) {
        if ([p.identifier.UUIDString caseInsensitiveCompare:activeID] == NSOrderedSame) return realList;
    }
    PianoFakePeripheral *fake = PianoFakePeripheralFromProfile(profile, PianoCallbackQueueForCentral(self));
    NSMutableArray *merged = [NSMutableArray arrayWithArray:realList ?: @[]];
    [merged insertObject:fake atIndex:0];
    return [merged copy];
}

static NSArray<CBPeripheral *> * (*orig_CBCentralManager_retrieveConnected)(CBCentralManager*, SEL, NSArray<CBUUID *> *);
static NSArray<CBPeripheral *> * override_CBCentralManager_retrieveConnected(CBCentralManager *self, SEL _cmd, NSArray<CBUUID *> *serviceUUIDs) {
    NSArray<CBPeripheral *> *realList = orig_CBCentralManager_retrieveConnected ? orig_CBCentralManager_retrieveConnected(self, _cmd, serviceUUIDs) : @[];
    NSDictionary *profile = PianoManager.shared.activeBleProfile;
    if (!profile) return realList;
    PianoFakePeripheral *fake = PianoFakePeripheralFromProfile(profile, PianoCallbackQueueForCentral(self));
    fake.fakeState = CBPeripheralStateConnected;
    if (serviceUUIDs.count > 0) [fake rebuildVirtualServicesWithFilter:serviceUUIDs];
    NSMutableArray *merged = [NSMutableArray arrayWithArray:realList ?: @[]];
    [merged insertObject:fake atIndex:0];
    return [merged copy];
}

static void (*orig_CBCentralManager_connectPeripheral)(CBCentralManager*, SEL, CBPeripheral*, NSDictionary*);
static void override_CBCentralManager_connectPeripheral(CBCentralManager *self, SEL _cmd, CBPeripheral *peripheral, NSDictionary *options) {
    NSDictionary *profile = PianoManager.shared.activeBleProfile;
    NSString *identifier = profile[@"identifier"] ?: profile[@"id"];
    BOOL isFake = object_getClass((id)peripheral) == PianoFakePeripheral.class;
    BOOL matchesActive = identifier.length && [peripheral.identifier.UUIDString caseInsensitiveCompare:identifier] == NSOrderedSame;
    if (profile && (isFake || matchesActive)) {
        dispatch_queue_t q = PianoCallbackQueueForCentral(self);
        if (isFake) {
            PianoFakePeripheral *fp = (PianoFakePeripheral *)(id)peripheral;
            fp.fakeState = CBPeripheralStateConnecting;
            fp.callbackQueue = q;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)), q, ^{
            if (isFake) {
                ((PianoFakePeripheral *)(id)peripheral).fakeState = CBPeripheralStateConnected;
            }
            id delegate = self.delegate;
            if ([delegate respondsToSelector:@selector(centralManager:didConnectPeripheral:)]) {
                [delegate centralManager:self didConnectPeripheral:peripheral];
            }
        });
        return;
    }
    orig_CBCentralManager_connectPeripheral(self, _cmd, peripheral, options);
}

static void (*orig_CBCentralManager_cancelPeripheralConnection)(CBCentralManager*, SEL, CBPeripheral*);
static void override_CBCentralManager_cancelPeripheralConnection(CBCentralManager *self, SEL _cmd, CBPeripheral *peripheral) {
    BOOL isFake = object_getClass((id)peripheral) == PianoFakePeripheral.class;
    if (isFake) {
        PianoFakePeripheral *fp = (PianoFakePeripheral *)(id)peripheral;
        fp.fakeState = CBPeripheralStateDisconnected;
        dispatch_queue_t q = PianoCallbackQueueForCentral(self);
        dispatch_async(q, ^{
            id delegate = self.delegate;
            if ([delegate respondsToSelector:@selector(centralManager:didDisconnectPeripheral:error:)]) {
                [delegate centralManager:self didDisconnectPeripheral:peripheral error:nil];
            }
        });
        return;
    }
    if (orig_CBCentralManager_cancelPeripheralConnection) {
        orig_CBCentralManager_cancelPeripheralConnection(self, _cmd, peripheral);
    }
}

// Active iBeacon Ranging & Region State Engine (fires didRangeBeacons / didDetermineState even with ZERO real beacons nearby!)
@interface PianoBeaconRangingSession : NSObject
@property (weak, nonatomic) CLLocationManager *manager;
@property (strong, nonatomic) NSMutableArray *rangedRegions;
@property (strong, nonatomic) NSMutableArray *rangedConstraints;
@property (strong, nonatomic) dispatch_source_t timer;
@property (strong, nonatomic) dispatch_queue_t queue;
- (instancetype)initWithManager:(CLLocationManager *)manager;
- (void)addRegion:(CLBeaconRegion *)region;
- (void)removeRegion:(CLBeaconRegion *)region;
- (void)addConstraint:(id)constraint;
- (void)removeConstraint:(id)constraint;
- (void)emitRegionInsideForRegion:(CLRegion *)region;
@end

@implementation PianoBeaconRangingSession
- (instancetype)initWithManager:(CLLocationManager *)manager {
    self = [super init];
    if (self) {
        _manager = manager;
        _rangedRegions = [NSMutableArray array];
        _rangedConstraints = [NSMutableArray array];
        _queue = dispatch_queue_create("com.piano.ibeacon.ranging", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}
- (void)ensureTimerRunningLocked {
    if (self.timer) return;
    if (self.rangedRegions.count == 0 && self.rangedConstraints.count == 0) return;
    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self.queue);
    self.timer = t;
    dispatch_source_set_timer(t,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                              (uint64_t)(1.0 * NSEC_PER_SEC),
                              (uint64_t)(0.15 * NSEC_PER_SEC));
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(t, ^{
        [weakSelf tickLocked];
    });
    dispatch_resume(t);
}
- (void)stopTimerIfEmptyLocked {
    if (self.rangedRegions.count == 0 && self.rangedConstraints.count == 0 && self.timer) {
        dispatch_source_cancel(self.timer);
        self.timer = nil;
    }
}
- (void)tickLocked {
    CLLocationManager *mgr = self.manager;
    if (!mgr) {
        if (self.timer) { dispatch_source_cancel(self.timer); self.timer = nil; }
        return;
    }
    if (!PianoManager.shared.isBluetoothSpoofEnabled) return;
    NSArray *regionsSnap = [self.rangedRegions copy];
    NSArray *constraintsSnap = [self.rangedConstraints copy];
    dispatch_async(dispatch_get_main_queue(), ^{
        id del = mgr.delegate;
        if (!del) return;
        for (CLBeaconRegion *region in regionsSnap) {
            PianoMockBeacon *mock = PianoBuildMockBeaconForTarget(region);
            if (mock && [del respondsToSelector:@selector(locationManager:didRangeBeacons:inRegion:)]) {
                [del locationManager:mgr didRangeBeacons:@[mock] inRegion:region];
            }
        }
        for (id constraint in constraintsSnap) {
            PianoMockBeacon *mock = PianoBuildMockBeaconForTarget(constraint);
            if (mock && [del respondsToSelector:@selector(locationManager:didRangeBeacons:satisfyingConstraint:)]) {
                [del locationManager:mgr didRangeBeacons:@[mock] satisfyingConstraint:constraint];
            }
        }
    });
}
- (void)addRegion:(CLBeaconRegion *)region {
    if (!region) return;
    dispatch_async(self.queue, ^{
        if (![self.rangedRegions containsObject:region]) [self.rangedRegions addObject:region];
        [self ensureTimerRunningLocked];
    });
    [self emitRegionInsideForRegion:region];
}
- (void)removeRegion:(CLBeaconRegion *)region {
    if (!region) return;
    dispatch_async(self.queue, ^{
        [self.rangedRegions removeObject:region];
        [self stopTimerIfEmptyLocked];
    });
}
- (void)addConstraint:(id)constraint {
    if (!constraint) return;
    dispatch_async(self.queue, ^{
        if (![self.rangedConstraints containsObject:constraint]) [self.rangedConstraints addObject:constraint];
        [self ensureTimerRunningLocked];
    });
}
- (void)removeConstraint:(id)constraint {
    if (!constraint) return;
    dispatch_async(self.queue, ^{
        [self.rangedConstraints removeObject:constraint];
        [self stopTimerIfEmptyLocked];
    });
}
- (void)emitRegionInsideForRegion:(CLRegion *)region {
    if (!region || !PianoManager.shared.isBluetoothSpoofEnabled) return;
    if (![region isKindOfClass:[CLBeaconRegion class]]) return;
    CLLocationManager *mgr = self.manager;
    if (!mgr) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        id del = mgr.delegate;
        if (!del || !PianoManager.shared.isBluetoothSpoofEnabled) return;
        if ([del respondsToSelector:@selector(locationManager:didDetermineState:forRegion:)]) {
            [del locationManager:mgr didDetermineState:CLRegionStateInside forRegion:region];
        }
        if ([del respondsToSelector:@selector(locationManager:didEnterRegion:)]) {
            [del locationManager:mgr didEnterRegion:region];
        }
    });
}
- (void)dealloc {
    if (_timer) dispatch_source_cancel(_timer);
}
@end

static char kPianoBeaconRangingAssociationKey;
static PianoBeaconRangingSession *PianoBeaconSessionForManager(CLLocationManager *manager) {
    if (!manager) return nil;
    PianoBeaconRangingSession *session = objc_getAssociatedObject(manager, &kPianoBeaconRangingAssociationKey);
    if (!session) {
        session = [[PianoBeaconRangingSession alloc] initWithManager:manager];
        objc_setAssociatedObject(manager, &kPianoBeaconRangingAssociationKey, session, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return session;
}

static void (*orig_CL_startRangingBeaconsInRegion)(CLLocationManager*, SEL, CLBeaconRegion*);
static void override_CL_startRangingBeaconsInRegion(CLLocationManager *self, SEL _cmd, CLBeaconRegion *region) {
    if (orig_CL_startRangingBeaconsInRegion) orig_CL_startRangingBeaconsInRegion(self, _cmd, region);
    [PianoBeaconSessionForManager(self) addRegion:region];
}

static void (*orig_CL_stopRangingBeaconsInRegion)(CLLocationManager*, SEL, CLBeaconRegion*);
static void override_CL_stopRangingBeaconsInRegion(CLLocationManager *self, SEL _cmd, CLBeaconRegion *region) {
    [PianoBeaconSessionForManager(self) removeRegion:region];
    if (orig_CL_stopRangingBeaconsInRegion) orig_CL_stopRangingBeaconsInRegion(self, _cmd, region);
}

static void (*orig_CL_startRangingSatisfyingConstraint)(CLLocationManager*, SEL, id);
static void override_CL_startRangingSatisfyingConstraint(CLLocationManager *self, SEL _cmd, id constraint) {
    if (orig_CL_startRangingSatisfyingConstraint) orig_CL_startRangingSatisfyingConstraint(self, _cmd, constraint);
    [PianoBeaconSessionForManager(self) addConstraint:constraint];
}

static void (*orig_CL_stopRangingSatisfyingConstraint)(CLLocationManager*, SEL, id);
static void override_CL_stopRangingSatisfyingConstraint(CLLocationManager *self, SEL _cmd, id constraint) {
    [PianoBeaconSessionForManager(self) removeConstraint:constraint];
    if (orig_CL_stopRangingSatisfyingConstraint) orig_CL_stopRangingSatisfyingConstraint(self, _cmd, constraint);
}

static void (*orig_CL_startMonitoringForRegion)(CLLocationManager*, SEL, CLRegion*);
static void override_CL_startMonitoringForRegion(CLLocationManager *self, SEL _cmd, CLRegion *region) {
    if (orig_CL_startMonitoringForRegion) orig_CL_startMonitoringForRegion(self, _cmd, region);
    [PianoBeaconSessionForManager(self) emitRegionInsideForRegion:region];
}

static void (*orig_CL_requestStateForRegion)(CLLocationManager*, SEL, CLRegion*);
static void override_CL_requestStateForRegion(CLLocationManager *self, SEL _cmd, CLRegion *region) {
    if (orig_CL_requestStateForRegion) orig_CL_requestStateForRegion(self, _cmd, region);
    [PianoBeaconSessionForManager(self) emitRegionInsideForRegion:region];
}

static IMP orig_CLLocationManager_setDelegate_imp;
static IMP orig_CLLocationManager_location_imp;
static void (*orig_MKCoreLocationProvider_setDelegate)(id, SEL, id);
static CLLocation *(*orig_MKCoreLocationProvider_lastLocation)(id, SEL);
static void (*orig_GMSMyLocationProvider_setDelegate)(id, SEL, id);
static CLLocation *(*orig_GMSMyLocationProvider_lastLocation)(id, SEL);
static IMP orig_UIImagePickerController_setDelegate_imp;

static void override_CLLocationManager_setDelegate(CLLocationManager *self, SEL _cmd, id delegate) {
    if (!delegate || object_getClass(delegate) == PianoProxy.class) {
        ((void (*)(id, SEL, id))orig_CLLocationManager_setDelegate_imp)(self, _cmd, delegate);
        return;
    }
    PianoProxy *delegateProxy = [[PianoProxy alloc] initWithDelegate:delegate locationManager:self];
    @synchronized (pianoRetainer) { [pianoRetainer addObject:delegateProxy]; }
    ((void (*)(id, SEL, id))orig_CLLocationManager_setDelegate_imp)(self, _cmd, delegateProxy);
}
static CLLocation *override_CLLocationManager_location(CLLocationManager *self, SEL _cmd) {
    if (kPianoGPSEnabled) { return [[CLLocation alloc] initWithCoordinate:kPianoLocation altitude:15.0 horizontalAccuracy:5.0 verticalAccuracy:5.0 timestamp:[NSDate date]]; }
    return ((CLLocation* (*)(id, SEL))orig_CLLocationManager_location_imp)(self, _cmd);
}
static void override_MKCoreLocationProvider_setDelegate(id self, SEL _cmd, id delegate) {
    if (delegate && kPianoGPSEnabled) {
        PianoProxy *proxy = [[PianoProxy alloc] initWithDelegate:delegate locationManager:nil];
        @synchronized (pianoRetainer) { [pianoRetainer addObject:proxy]; }
        orig_MKCoreLocationProvider_setDelegate(self, _cmd, proxy);
    } else {
        orig_MKCoreLocationProvider_setDelegate(self, _cmd, delegate);
    }
}
static CLLocation *override_MKCoreLocationProvider_lastLocation(id self, SEL _cmd) {
    if (kPianoGPSEnabled) { return [[CLLocation alloc] initWithCoordinate:kPianoLocation altitude:15.0 horizontalAccuracy:5.0 verticalAccuracy:5.0 timestamp:[NSDate date]]; }
    return orig_MKCoreLocationProvider_lastLocation(self, _cmd);
}
static void override_GMSMyLocationProvider_setDelegate(id self, SEL _cmd, id delegate) {
    if (delegate && kPianoGPSEnabled) {
        PianoProxy *proxy = [[PianoProxy alloc] initWithDelegate:delegate locationManager:nil];
        @synchronized (pianoRetainer) { [pianoRetainer addObject:proxy]; }
        orig_GMSMyLocationProvider_setDelegate(self, _cmd, proxy);
    } else {
        orig_GMSMyLocationProvider_setDelegate(self, _cmd, delegate);
    }
}
static CLLocation *override_GMSMyLocationProvider_lastLocation(id self, SEL _cmd) {
    if (kPianoGPSEnabled) { return [[CLLocation alloc] initWithCoordinate:kPianoLocation altitude:15.0 horizontalAccuracy:5.0 verticalAccuracy:5.0 timestamp:[NSDate date]]; }
    return orig_GMSMyLocationProvider_lastLocation(self, _cmd);
}
static void override_UIImagePickerController_setDelegate(UIImagePickerController *self, SEL _cmd, id delegate) {
    if (delegate) {
        PianoProxy *delegateProxy = [[PianoProxy alloc] initWithDelegate:delegate locationManager:nil];
        @synchronized (pianoRetainer) { [pianoRetainer addObject:delegateProxy]; }
        ((void (*)(id, SEL, id))orig_UIImagePickerController_setDelegate_imp)(self, _cmd, delegateProxy);
    } else {
        ((void (*)(id, SEL, id))orig_UIImagePickerController_setDelegate_imp)(self, _cmd, delegate);
    }
}

@interface PianoToggle : UIControl
@property (nonatomic, assign) BOOL isOn;
@property (nonatomic, strong) UIView *thumb;
- (void)setOn:(BOOL)on animated:(BOOL)animated;
@end

@implementation PianoToggle
- (instancetype)init {
    self = [super initWithFrame:CGRectMake(0, 0, 56, 30)];
    if (self) {
        self.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.15];
        self.layer.cornerRadius = 15;
        self.layer.borderWidth = 1.0;
        self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.3].CGColor;
        self.thumb = [[UIView alloc] initWithFrame:CGRectMake(2, 2, 26, 26)];
        self.thumb.backgroundColor = [UIColor whiteColor];
        self.thumb.layer.cornerRadius = 13;
        self.thumb.layer.shadowColor = COL_ACCENT.CGColor;
        self.thumb.layer.shadowOffset = CGSizeZero;
        self.thumb.layer.shadowOpacity = 0.0;
        self.thumb.layer.shadowRadius = 8;
        self.thumb.userInteractionEnabled = NO;
        [self addSubview:self.thumb];
        [self addTarget:self action:@selector(toggleTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return self;
}
- (void)toggleTapped {
    PianoButtonHaptic();
    [self setOn:!self.isOn animated:YES];
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}
- (void)setOn:(BOOL)on animated:(BOOL)animated {
    _isOn = on;
    CGFloat targetX = on ? self.bounds.size.width - 28 : 2;
    UIColor *targetColor = on ? COL_ACCENT : [UIColor colorWithWhite:1.0 alpha:0.15];
    CGFloat shadowOpacity = on ? 0.8 : 0.0;
    if (animated) {
        [UIView animateWithDuration:0.4 delay:0.0 usingSpringWithDamping:0.7 initialSpringVelocity:0.5 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            self.thumb.frame = CGRectMake(targetX, 2, 26, 26);
            self.backgroundColor = targetColor;
            self.thumb.layer.shadowOpacity = shadowOpacity;
        } completion:nil];
    } else {
        self.thumb.frame = CGRectMake(targetX, 2, 26, 26);
        self.backgroundColor = targetColor;
        self.thumb.layer.shadowOpacity = shadowOpacity;
    }
}
- (void)setOn:(BOOL)on { [self setOn:on animated:NO]; }
@end

@interface PianoBTInjectorVC : UIViewController <UITableViewDelegate, UITableViewDataSource, UIImagePickerControllerDelegate, UINavigationControllerDelegate, UIDocumentPickerDelegate>
@property (nonatomic, strong) UIView *containerView;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSMutableArray<CBPeripheral *> *selectedPeers;
@property (nonatomic, strong) UIButton *refreshButton;
@property (nonatomic, strong) UIButton *selectAllButton;
@property (nonatomic, strong) UIButton *deselectAllButton;
@property (nonatomic, strong) UIButton *sendImageButton;
@property (nonatomic, strong) UIButton *sendFileButton;
@property (nonatomic, strong) UILabel *statusLabel;
@end

@implementation PianoBTInjectorVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
    self.selectedPeers = [NSMutableArray array];
    
    UITapGestureRecognizer *tapBg = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(close)];
    [self.view addGestureRecognizer:tapBg];
    
    [self setupUI];
    [[PianoBluetoothInjector shared] startReceiving];
    [self startScanning];
}
- (void)setupUI {
    CGFloat width = MIN(self.view.bounds.size.width - 40, MENU_WIDTH);
    CGFloat height = MIN(self.view.bounds.size.height - 80, MENU_HEIGHT);
    
    self.containerView = [[UIView alloc] initWithFrame:CGRectMake((self.view.bounds.size.width - width)/2, (self.view.bounds.size.height - height)/2, width, height)];
    self.containerView.backgroundColor = COL_BG;
    self.containerView.layer.cornerRadius = 40;
    self.containerView.layer.borderWidth = 1.0;
    self.containerView.layer.borderColor = [COL_ACCENT colorWithAlphaComponent:0.3].CGColor;
    self.containerView.clipsToBounds = YES;
    [self.view addSubview:self.containerView];
    
    UITapGestureRecognizer *tapContainer = [[UITapGestureRecognizer alloc] initWithTarget:self action:nil];
    [self.containerView addGestureRecognizer:tapContainer];
    
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 60)];
    header.backgroundColor = [UIColor clearColor];
    [self.containerView addSubview:header];
    
    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.frame = CGRectMake(width - 50, 15, 35, 35);
    [closeBtn setImage:[UIImage systemImageNamed:@"xmark.circle.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:25]] forState:UIControlStateNormal];
    closeBtn.tintColor = COL_RED;
    [closeBtn addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:closeBtn];
    
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(0, 15, width, 30)];
    title.text = PianoLoc(@"إرسال بلوتوث", @"Bluetooth Sending");
    title.textColor = COL_ACCENT;
    title.font = [UIFont boldSystemFontOfSize:20];
    title.textAlignment = NSTextAlignmentCenter;
    [header addSubview:title];
    
    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(20, 50, width-40, 20)];
    self.statusLabel.textColor = COL_SUBTEXT;
    self.statusLabel.font = [UIFont systemFontOfSize:12];
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    [self.containerView addSubview:self.statusLabel];
    
    self.tableView = [[UITableView alloc] initWithFrame:CGRectMake(20, 80, width-40, height-160)];
    self.tableView.backgroundColor = [UIColor clearColor];
    self.tableView.delegate = self;
    self.tableView.dataSource = self;
    self.tableView.separatorColor = [UIColor colorWithWhite:1.0 alpha:0.1];
    self.tableView.allowsMultipleSelection = NO;
    [self.containerView addSubview:self.tableView];
    
    CGFloat btnY = height - 70;
    CGFloat btnWidth = (width - 120) / 5;
    self.refreshButton = [self createButton:@"arrow.clockwise" action:@selector(refresh) frame:CGRectMake(20, btnY, btnWidth, 50)];
    self.selectAllButton = [self createButton:@"checkmark.circle.fill.badge.plus" action:@selector(selectAllPeers) frame:CGRectMake(40 + btnWidth, btnY, btnWidth, 50)];
    self.deselectAllButton = [self createButton:@"xmark.circle.fill" action:@selector(deselectAllPeers) frame:CGRectMake(60 + btnWidth*2, btnY, btnWidth, 50)];
    self.sendImageButton = [self createButton:@"photo.fill" action:@selector(sendImage) frame:CGRectMake(80 + btnWidth*3, btnY, btnWidth, 50)];
    self.sendFileButton = [self createButton:@"doc.fill" action:@selector(sendFile) frame:CGRectMake(100 + btnWidth*4, btnY, btnWidth, 50)];
}
- (UIButton *)createButton:(NSString *)symbol action:(SEL)action frame:(CGRect)frame {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    btn.frame = frame;
    [btn setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
    btn.tintColor = COL_TEXT;
    btn.backgroundColor = COL_PANEL;
    btn.layer.cornerRadius = 10;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [self.containerView addSubview:btn];
    return btn;
}
- (void)close {
    [[PianoBluetoothInjector shared] stopScanning];
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (void)startScanning {
    if (!PianoLoadBluetoothIfNeeded()) {
        self.statusLabel.text = PianoLoc(@"التطبيق لا يدعم البلوتوث", @"App doesn't support Bluetooth");
        [self showAlert:PianoLoc(@"عذراً، هذا التطبيق لا يحتوي على مكتبات البلوتوث.", @"Sorry, this app does not contain Bluetooth libraries.")];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [PianoBluetoothInjector shared].scanUpdateHandler = ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf.tableView reloadData];
            weakSelf.statusLabel.text = [NSString stringWithFormat:PianoLoc(@"تم العثور على %lu جهاز", @"Found %lu devices"), (unsigned long)[PianoBluetoothInjector shared].discoveredPeripherals.count];
        });
    };
    [[PianoBluetoothInjector shared] startScanning];
    self.statusLabel.text = PianoLoc(@"جاري البحث التلقائي...", @"Auto-searching...");
}
- (void)refresh {
    [[PianoBluetoothInjector shared].discoveredPeripherals removeAllObjects];
    [self.selectedPeers removeAllObjects];
    [self.tableView reloadData];
    [[PianoBluetoothInjector shared] stopScanning];
    [[PianoBluetoothInjector shared] startScanning];
    self.statusLabel.text = PianoLoc(@"جاري البحث...", @"Searching...");
}
- (void)selectAllPeers {
    [self.selectedPeers removeAllObjects];
    [self.selectedPeers addObjectsFromArray:[PianoBluetoothInjector shared].discoveredPeripherals];
    [self.tableView reloadData];
}
- (void)deselectAllPeers {
    [self.selectedPeers removeAllObjects];
    [self.tableView reloadData];
}
- (void)sendImage {
    if (self.selectedPeers.count == 0) {
        [self showAlert:PianoLoc(@"يرجى تحديد جهاز واحد على الأقل", @"Please select at least one device")];
        return;
    }
    [self openPickerForImages:YES];
}
- (void)sendFile {
    if (self.selectedPeers.count == 0) {
        [self showAlert:PianoLoc(@"يرجى تحديد جهاز واحد على الأقل", @"Please select at least one device")];
        return;
    }
    UIDocumentPickerViewController *docPicker = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.data"] inMode:UIDocumentPickerModeImport];
    docPicker.delegate = self;
    [self presentViewController:docPicker animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *fileURL = urls.firstObject;
    if (fileURL) {
        PianoShowGlobalToast(PianoLoc(@"جاري تجهيز الملف للإرسال...", @"Preparing file for sending..."));
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            NSData *payload = [NSData dataWithContentsOfURL:fileURL];
            if (payload) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [[PianoBluetoothInjector shared] injectPayload:payload toPeripherals:self.selectedPeers];
                });
            }
        });
    }
}
- (void)openPickerForImages:(BOOL)imagesOnly {
    UIImagePickerController *picker = [[UIImagePickerController alloc] init];
    picker.sourceType = UIImagePickerControllerSourceTypePhotoLibrary;
    if (imagesOnly) {
        picker.mediaTypes = @[(NSString *)kUTTypeImage];
    } else {
        picker.mediaTypes = @[(NSString *)kUTTypeMovie, (NSString *)kUTTypeImage];
    }
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)imagePickerController:(UIImagePickerController *)picker didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey,id> *)info {
    [picker dismissViewControllerAnimated:YES completion:nil];
    PianoShowGlobalToast(PianoLoc(@"جاري تجهيز الملف للإرسال، يرجى الانتظار...", @"Preparing file for sending, please wait..."));
    
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSData *payload;
        NSString *mediaType = info[UIImagePickerControllerMediaType];
        if ([mediaType isEqualToString:(NSString *)kUTTypeImage]) {
            UIImage *img = info[UIImagePickerControllerOriginalImage];
            payload = UIImageJPEGRepresentation(img, 0.1);
        } else {
            NSURL *vidURL = info[UIImagePickerControllerMediaURL];
            payload = [NSData dataWithContentsOfURL:vidURL];
        }
        if (payload) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [[PianoBluetoothInjector shared] injectPayload:payload toPeripherals:self.selectedPeers];
            });
        }
    });
}
- (void)showAlert:(NSString *)msg {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:PianoLoc(@"نظام الإرسال", @"Transmission System") message:msg preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:PianoLoc(@"حسناً", @"OK") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return [PianoBluetoothInjector shared].discoveredPeripherals.count;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cellID = @"PeerCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cellID];
        cell.backgroundColor = [UIColor clearColor];
        cell.textLabel.textColor = COL_TEXT;
        cell.detailTextLabel.textColor = COL_SUBTEXT;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.tintColor = COL_ACCENT;
    }
    CBPeripheral *peer = [PianoBluetoothInjector shared].discoveredPeripherals[indexPath.row];
    cell.textLabel.text = (peer.name && peer.name.length > 0) ? peer.name : PianoLoc(@"جهاز غير معروف", @"Unknown Device");
    cell.detailTextLabel.text = peer.identifier.UUIDString;
    
    if ([self.selectedPeers containsObject:peer]) {
        cell.accessoryType = UITableViewCellAccessoryCheckmark;
    } else {
        cell.accessoryType = UITableViewCellAccessoryNone;
    }
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    CBPeripheral *peer = [PianoBluetoothInjector shared].discoveredPeripherals[indexPath.row];
    
    if ([self.selectedPeers containsObject:peer]) {
        [self.selectedPeers removeObject:peer];
    } else {
        [self.selectedPeers addObject:peer];
    }
    
    [tableView reloadData];
}
@end

@interface PianoMenuVC : UIViewController <MKMapViewDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate, UITextFieldDelegate, UIScrollViewDelegate, UITableViewDelegate, UITableViewDataSource, UIPickerViewDelegate, UIPickerViewDataSource, CBCentralManagerDelegate>
@property (nonatomic, strong) UIView *mainContainerView;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIView *mapContainer;
@property (nonatomic, strong) UIButton *fullscreenBtn;
@property (nonatomic, assign) CGRect originalMapFrame;
@property (nonatomic, assign) BOOL isMapFullscreen;
@property (nonatomic, strong) MKMapView *map;
@property (nonatomic, strong) MKPointAnnotation *locationAnnotation;
@property (nonatomic, strong) UILabel *distanceLabel;
@property (nonatomic, strong) UILabel *liveCoordLabel;
@property (nonatomic, strong) PianoToggle *gpsSwitch;
@property (nonatomic, strong) PianoToggle *jitterSwitch;
@property (nonatomic, strong) UIView *scrollIndicator;
@property (nonatomic, strong) UIImageView *storeLogoView;
@property (nonatomic, assign) BOOL isPickingForSpoof;
@property (nonatomic, strong) UIView *storeLogoContainer;
@property (nonatomic, strong) NSArray<UIButton*> *actionButtons;
@property (nonatomic, strong) UIButton *btnTimerAlert;
@property (nonatomic, strong) NSTimer *attendanceTimer;
@property (nonatomic, strong) NSTimer *warningTimer;
@property (nonatomic, strong) UIView *editScheduleView;
@property (nonatomic, strong) UITableView *scheduleTable;
@property (nonatomic, strong) UIDatePicker *datePicker;
@property (nonatomic, strong) UIPickerView *locationPicker;
@property (nonatomic, strong) UITextField *scheduleTitleField;
@property (nonatomic, strong) UISwitch *repeatSwitch;
@property (nonatomic, strong) UITableView *resultsTable;
@property (nonatomic, strong) UITableView *savedLocationsTable;
@property (nonatomic, strong) NSArray *searchResults;
@property (nonatomic, assign) BOOL isEditingSchedule;
@property (nonatomic, assign) NSInteger editingIndex;
@property (nonatomic, assign) BOOL isWarningActive;
@property (nonatomic, strong) UIView *btScannerView;
@property (nonatomic, strong) UITableView *btScannerTable;
@property (nonatomic, strong) UILabel *btScannerStatus;
@property (nonatomic, strong) CBCentralManager *activeCBManager;
@property (nonatomic, strong) NSMutableArray *scannedDevices;
- (void)showAlert:(NSString *)msg;
- (void)showAirDrop;
@end

@implementation PianoMenuVC
- (void)loadView {
    self.view = [[UIView alloc] initWithFrame:[UIScreen mainScreen].bounds];
    self.view.backgroundColor = [UIColor clearColor];
}
- (void)viewDidLoad {
    [super viewDidLoad];
    [self setupUI];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(overrideMap) name:@"PIANOOverrideDidChange" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refreshMapLive) name:@"PIANOMapShouldRefresh" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(resumeLogoGlow) name:UIApplicationDidBecomeActiveNotification object:nil];
    
    self.attendanceTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(updateAttendanceCountdown) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.attendanceTimer forMode:NSRunLoopCommonModes];
    [self updateAttendanceCountdown];
    
    self.warningTimer = [NSTimer scheduledTimerWithTimeInterval:120.0 target:self selector:@selector(toggleWarningIcon) userInfo:nil repeats:YES];
    
    if ([CLLocationManager locationServicesEnabled]) {
        CLLocationManager *locManager = [[CLLocationManager alloc] init];
        [locManager requestWhenInUseAuthorization];
        CLLocation *currentLoc = [locManager location];
        if (currentLoc && (kPianoBaseLocation.latitude == 0 && kPianoBaseLocation.longitude == 0)) {
            [PianoManager.shared overrideWith:currentLoc.coordinate.latitude longitude:currentLoc.coordinate.longitude];
        }
    }
}

- (void)resumeLogoGlow {
    if (PianoManager.shared.isEnabled) { [self startLogoGlow]; }
}
- (void)refreshMapLive {
    if (self.locationAnnotation && PianoManager.shared.isEnabled) {
        [UIView animateWithDuration:0.5 animations:^{ self.locationAnnotation.coordinate = kPianoLocation; }];
    }
    self.distanceLabel.text = [NSString stringWithFormat:PianoLoc(@"المسافة: %.1f متر", @"Distance: %.1f meters"), PianoManager.shared.currentJitterDistance];
    self.liveCoordLabel.text = [NSString stringWithFormat:@"%.5f, %.5f", kPianoLocation.latitude, kPianoLocation.longitude];
}
- (void)overrideMap {
    [self.map removeAnnotations:self.map.annotations];
    if (PianoManager.shared.isEnabled) {
        self.locationAnnotation = [MKPointAnnotation new];
        self.locationAnnotation.coordinate = kPianoBaseLocation;
        [self.map addAnnotation:self.locationAnnotation];
        [self.map setCenterCoordinate:kPianoBaseLocation animated:YES];
    } else {
        self.locationAnnotation = nil;
        CLLocationManager *lm = [[CLLocationManager alloc] init];
        CLLocation *loc = [lm location];
        if (loc) {
            [self.map setCenterCoordinate:loc.coordinate animated:YES];
        }
    }
    self.distanceLabel.text = PianoLoc(@"المسافة: 0.0 متر", @"Distance: 0.0 meters");
    self.liveCoordLabel.text = [NSString stringWithFormat:@"%.5f, %.5f", kPianoBaseLocation.latitude, kPianoBaseLocation.longitude];
}
- (void)updateButtonAnimations {
    if (PianoManager.shared.isEnabled) {
        NSArray *anims = @[@"pulse", @"sparkle", @"wiggle", @"none", @"photoFlash", @"shake", @"flip", @"bounce", @"pulse"];
        for (int i=0; i<self.actionButtons.count; i++) {
            UIButton *btn = self.actionButtons[i];
            [btn.layer removeAllAnimations];
            [btn.imageView.layer removeAllAnimations];
            NSString *animType = anims[i % anims.count];
            
            if (btn.tag == 3) {
                CABasicAnimation *move = [CABasicAnimation animationWithKeyPath:@"transform.translation.x"];
                move.duration = 0.5;
                move.fromValue = @(-6);
                move.toValue = @(6);
                move.autoreverses = YES;
                move.repeatCount = HUGE_VALF;
                [btn.layer addAnimation:move forKey:@"warningMove"];
                continue;
            }
            
            if ([animType isEqualToString:@"pulse"]) {
                CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
                a.duration = 0.8; a.fromValue = @0.9; a.toValue = @1.1; a.autoreverses = YES; a.repeatCount = HUGE_VALF;
                [btn.imageView.layer addAnimation:a forKey:animType];
            } else if ([animType isEqualToString:@"sparkle"]) {
                CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"opacity"];
                a.duration = 0.6; a.fromValue = @0.3; a.toValue = @1.0; a.autoreverses = YES; a.repeatCount = HUGE_VALF;
                [btn.imageView.layer addAnimation:a forKey:animType];
            } else if ([animType isEqualToString:@"wiggle"]) {
                CAKeyframeAnimation *a = [CAKeyframeAnimation animationWithKeyPath:@"transform.rotation.z"];
                a.values = @[@0.0, @-0.15, @0.0, @0.15, @0.0]; a.keyTimes = @[@0.0, @0.25, @0.5, @0.75, @1.0];
                a.duration = 1.5; a.repeatCount = HUGE_VALF;
                [btn.imageView.layer addAnimation:a forKey:animType];
            } else if ([animType isEqualToString:@"bounce"]) {
                CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
                a.duration = 0.8; a.fromValue = @-3.0; a.toValue = @3.0; a.autoreverses = YES; a.repeatCount = HUGE_VALF;
                [btn.imageView.layer addAnimation:a forKey:animType];
            } else if ([animType isEqualToString:@"shake"]) {
                CAKeyframeAnimation *a = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.x"];
                a.values = @[@0, @-2, @2, @-2, @2, @0]; a.duration = 1.5; a.repeatCount = HUGE_VALF;
                [btn.imageView.layer addAnimation:a forKey:animType];
            } else if ([animType isEqualToString:@"flip"]) {
                CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"transform.rotation.y"];
                a.duration = 2.0; a.toValue = @(M_PI * 2); a.repeatCount = HUGE_VALF;
                [btn.imageView.layer addAnimation:a forKey:animType];
            } else if ([animType isEqualToString:@"photoFlash"]) {
                CAKeyframeAnimation *flash = [CAKeyframeAnimation animationWithKeyPath:@"backgroundColor"];
                flash.values = @[(id)[UIColor clearColor].CGColor, (id)[UIColor whiteColor].CGColor, (id)[UIColor clearColor].CGColor];
                flash.keyTimes = @[@0.0, @0.05, @1.0];
                flash.duration = 2.5; flash.repeatCount = HUGE_VALF;
                [btn.layer addAnimation:flash forKey:@"flashAnim"];
            }
        }
    } else {
        for (int i=0; i<self.actionButtons.count; i++) {
            UIButton *btn = self.actionButtons[i];
            [btn.layer removeAllAnimations];
            [btn.imageView.layer removeAllAnimations];
            if (btn.tag == 3) {
                CABasicAnimation *move = [CABasicAnimation animationWithKeyPath:@"transform.translation.x"];
                move.duration = 0.5; move.fromValue = @(-6); move.toValue = @(6);
                move.autoreverses = YES; move.repeatCount = HUGE_VALF;
                [btn.layer addAnimation:move forKey:@"warningMove"];
            }
        }
    }
}

- (void)toggleWarningIcon {
    UIButton *btn = nil;
    for (UIButton *candidate in self.actionButtons) {
        if (candidate.tag == 3) {
            btn = candidate;
            break;
        }
    }
    if (btn) {
        self.isWarningActive = !self.isWarningActive;
        NSString *sysName = self.isWarningActive ? @"exclamationmark.triangle.fill" : @"info.square.fill";
        UIColor *tint = self.isWarningActive ? COL_RED : COL_PURPLE;
        [btn setImage:[UIImage systemImageNamed:sysName withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:24 weight:UIImageSymbolWeightMedium]] forState:UIControlStateNormal];
        btn.tintColor = tint;
    }
}

- (void)startLogoGlow {
    [self.storeLogoContainer.layer removeAllAnimations];
    [self.storeLogoView.layer removeAllAnimations];
    self.storeLogoView.alpha = 1.0;
    self.storeLogoContainer.layer.shadowColor = COL_ACCENT.CGColor;
    self.storeLogoContainer.layer.shadowRadius = 15.0;
    self.storeLogoContainer.layer.shadowOpacity = 1.0;
    self.storeLogoContainer.layer.borderColor = COL_ACCENT.CGColor;

    CABasicAnimation *glowPulse = [CABasicAnimation animationWithKeyPath:@"shadowOpacity"];
    glowPulse.fromValue = @0.55;
    glowPulse.toValue = @1.0;
    glowPulse.duration = 1.4;
    glowPulse.autoreverses = YES;
    glowPulse.repeatCount = HUGE_VALF;
    glowPulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [self.storeLogoContainer.layer addAnimation:glowPulse forKey:@"storeLogoGlow"];

    CAKeyframeAnimation *glowColor = [CAKeyframeAnimation animationWithKeyPath:@"shadowColor"];
    glowColor.values = @[(id)COL_ACCENT.CGColor, (id)COL_PINK.CGColor, (id)COL_PURPLE.CGColor, (id)COL_ACCENT.CGColor];
    glowColor.keyTimes = @[@0.0, @0.35, @0.70, @1.0];
    glowColor.duration = 4.0;
    glowColor.repeatCount = HUGE_VALF;
    [self.storeLogoContainer.layer addAnimation:glowColor forKey:@"storeLogoColor"];

    [self updateButtonAnimations];
}

- (void)stopLogoGlow {
    [self.storeLogoContainer.layer removeAllAnimations];
    [self.storeLogoView.layer removeAllAnimations];
    self.storeLogoView.alpha = 0.72;
    self.storeLogoContainer.layer.shadowColor = [UIColor clearColor].CGColor;
    self.storeLogoContainer.layer.shadowRadius = 0.0;
    self.storeLogoContainer.layer.shadowOpacity = 0.0;
    self.storeLogoContainer.layer.borderColor = [COL_PINK colorWithAlphaComponent:0.35].CGColor;
    [self updateButtonAnimations];
}

- (void)setupBluetoothScanner {
    CGFloat xPos = (self.view.bounds.size.width - MENU_WIDTH) / 2.0;
    CGFloat yPos = (self.view.bounds.size.height - MENU_HEIGHT) / 2.0;
    
    self.btScannerView = [[UIView alloc] initWithFrame:self.view.bounds];
    self.btScannerView.backgroundColor = [UIColor colorWithWhite:0 alpha:0.7];
    self.btScannerView.hidden = YES;
    [self.view addSubview:self.btScannerView];
    
    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleDark];
    UIVisualEffectView *card = [[UIVisualEffectView alloc] initWithEffect:blur];
    card.frame = CGRectMake(xPos, yPos, MENU_WIDTH, MENU_HEIGHT);
    card.layer.cornerRadius = 40;
    card.clipsToBounds = YES;
    card.layer.borderWidth = 1.5;
    card.layer.borderColor = [COL_ACCENT colorWithAlphaComponent:0.3].CGColor;
    [self.btScannerView addSubview:card];
    
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MENU_WIDTH, 70)];
    header.backgroundColor = [UIColor clearColor];
    [card.contentView addSubview:header];
    
    UIButton *closeBtn = [[UIButton alloc] initWithFrame:CGRectMake(15, 20, 30, 30)];
    [closeBtn setImage:[UIImage systemImageNamed:@"xmark" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightBold]] forState:UIControlStateNormal];
    [closeBtn setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.6] forState:UIControlStateNormal];
    closeBtn.tintColor = [UIColor colorWithWhite:1.0 alpha:0.6];
    [closeBtn addTarget:self action:@selector(hideBluetoothScanner) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:closeBtn];
    
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake((MENU_WIDTH - 200)/2, 13, 200, 44)];
    title.text = PianoLoc(@"الأجهزة القريبة", @"Nearby Devices");
    title.textColor = COL_TEXT;
    title.font = [UIFont systemFontOfSize:20 weight:UIFontWeightHeavy];
    title.textAlignment = NSTextAlignmentCenter;
    [header addSubview:title];
    
    self.btScannerStatus = [[UILabel alloc] initWithFrame:CGRectMake(10, 65, MENU_WIDTH - 20, 30)];
    self.btScannerStatus.text = PianoLoc(@"جاري البحث...", @"Searching...");
    self.btScannerStatus.textColor = COL_ACCENT;
    self.btScannerStatus.textAlignment = NSTextAlignmentCenter;
    self.btScannerStatus.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    [card.contentView addSubview:self.btScannerStatus];
    
    self.btScannerTable = [[UITableView alloc] initWithFrame:CGRectMake(20, 100, MENU_WIDTH - 40, MENU_HEIGHT - 120)];
    self.btScannerTable.backgroundColor = [UIColor clearColor];
    self.btScannerTable.delegate = self;
    self.btScannerTable.dataSource = self;
    [card.contentView addSubview:self.btScannerTable];
    
    self.scannedDevices = [NSMutableArray new];
}

- (void)setupUI {
    CGFloat xPos = (self.view.bounds.size.width - MENU_WIDTH) / 2.0;
    CGFloat yPos = (self.view.bounds.size.height - MENU_HEIGHT) / 2.0;
    
    self.mainContainerView = [[UIView alloc] initWithFrame:CGRectMake(xPos, yPos, MENU_WIDTH, MENU_HEIGHT)];
    self.mainContainerView.backgroundColor = COL_BG;
    self.mainContainerView.layer.cornerRadius = 40;
    self.mainContainerView.clipsToBounds = YES;
    self.mainContainerView.layer.shadowColor = [UIColor blackColor].CGColor;
    self.mainContainerView.layer.shadowOffset = CGSizeMake(0, 15);
    self.mainContainerView.layer.shadowOpacity = 0.5;
    self.mainContainerView.layer.shadowRadius = 30;
    self.mainContainerView.layer.borderWidth = 1.5;
    self.mainContainerView.layer.borderColor = [COL_ACCENT colorWithAlphaComponent:0.50].CGColor;
    [self.view addSubview:self.mainContainerView];

    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleDark];
    UIVisualEffectView *blurView = [[UIVisualEffectView alloc] initWithEffect:blur];
    blurView.frame = self.mainContainerView.bounds;
    blurView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.mainContainerView addSubview:blurView];
    
    UIView *tintView = [[UIView alloc] initWithFrame:self.mainContainerView.bounds];
    tintView.backgroundColor = COL_GLASS;
    [self.mainContainerView addSubview:tintView];

    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MENU_WIDTH, 80)];
    header.backgroundColor = COL_HEADER;
    [self.mainContainerView addSubview:header];

    CAGradientLayer *headerAccent = [CAGradientLayer layer];
    headerAccent.frame = CGRectMake(22.0, 78.5, MENU_WIDTH - 44.0, 1.5);
    headerAccent.colors = @[(id)COL_ACCENT.CGColor, (id)COL_PURPLE.CGColor, (id)COL_PINK.CGColor];
    headerAccent.startPoint = CGPointMake(0.0, 0.5);
    headerAccent.endPoint = CGPointMake(1.0, 0.5);
    [header.layer addSublayer:headerAccent];

    UIButton *closeBtn = [[UIButton alloc] initWithFrame:CGRectMake(15, 25, 35, 35)];
    [closeBtn setImage:[UIImage systemImageNamed:@"xmark" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightBold]] forState:UIControlStateNormal];
    [closeBtn setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.6] forState:UIControlStateNormal];
    closeBtn.tintColor = COL_PINK;
    closeBtn.backgroundColor = COL_PANEL;
    closeBtn.layer.cornerRadius = 17.5;
    closeBtn.layer.borderWidth = 1.0;
    closeBtn.layer.borderColor = [COL_PINK colorWithAlphaComponent:0.45].CGColor;
    [closeBtn addTarget:self action:@selector(closeView) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:closeBtn];

    UIButton *headerTitleBtn = [[UIButton alloc] initWithFrame:CGRectMake(62, 14, 242, 52)];
    [header addSubview:headerTitleBtn];

    UILabel *headerTitle = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 184, 52)];
    headerTitle.text = PianoLoc(@"بيانو", @"Piano");
    headerTitle.textColor = COL_TEXT;
    headerTitle.font = [UIFont systemFontOfSize:24 weight:UIFontWeightBlack];
    headerTitle.textAlignment = NSTextAlignmentRight;
    headerTitle.adjustsFontSizeToFitWidth = YES;
    headerTitle.minimumScaleFactor = 0.75;
    [headerTitleBtn addSubview:headerTitle];

    self.storeLogoContainer = [[UIView alloc] initWithFrame:CGRectMake(188, 2, 48, 48)];
    self.storeLogoContainer.backgroundColor = COL_BG;
    self.storeLogoContainer.layer.cornerRadius = 24.0;
    self.storeLogoContainer.layer.borderWidth = 1.0;
    self.storeLogoContainer.layer.borderColor = [COL_PINK colorWithAlphaComponent:0.42].CGColor;
    self.storeLogoContainer.userInteractionEnabled = NO;
    [headerTitleBtn addSubview:self.storeLogoContainer];

    self.storeLogoView = [[UIImageView alloc] initWithFrame:CGRectInset(self.storeLogoContainer.bounds, 2.0, 2.0)];
    self.storeLogoView.image = PianoStoreLogoImage();
    self.storeLogoView.contentMode = UIViewContentModeScaleAspectFit;
    self.storeLogoView.layer.cornerRadius = CGRectGetWidth(self.storeLogoView.bounds) / 2.0;
    self.storeLogoView.clipsToBounds = YES;
    self.storeLogoView.transform = CGAffineTransformMakeRotation((CGFloat)(M_PI / 30.0));
    [self.storeLogoContainer addSubview:self.storeLogoView];

    if (PianoManager.shared.isEnabled) { [self startLogoGlow]; } else { [self stopLogoGlow]; }

    self.scrollView = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 80, MENU_WIDTH, MENU_HEIGHT - 80)];
    self.scrollView.delegate = self;
    self.scrollView.showsVerticalScrollIndicator = NO;
    [self.mainContainerView addSubview:self.scrollView];

    self.originalMapFrame = CGRectMake(20, 10, MENU_WIDTH - 40, 220);
    self.mapContainer = [[UIView alloc] initWithFrame:self.originalMapFrame];
    self.mapContainer.layer.cornerRadius = 30;
    self.mapContainer.clipsToBounds = YES;
    self.mapContainer.layer.borderWidth = 1.0;
    self.mapContainer.layer.borderColor = [COL_ACCENT colorWithAlphaComponent:0.4].CGColor;
    [self.scrollView addSubview:self.mapContainer];

    self.map = [[MKMapView alloc] initWithFrame:self.mapContainer.bounds];
    self.map.delegate = self;
    self.map.showsUserLocation = YES;
    self.map.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.map.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.map.userInteractionEnabled = YES;
    self.map.zoomEnabled = YES;
    self.map.scrollEnabled = YES;
    self.map.rotateEnabled = YES;
    self.map.pitchEnabled = YES;
    self.map.showsCompass = YES;
    self.map.showsScale = YES;
    [self.mapContainer addSubview:self.map];

    UITapGestureRecognizer *tapMap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleMapTap:)];
    tapMap.cancelsTouchesInView = NO;
    tapMap.delaysTouchesEnded = NO;
    [self.map addGestureRecognizer:tapMap];
    
    UILongPressGestureRecognizer *lpMap = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleMapLongPress:)];
    lpMap.minimumPressDuration = 0.5;
    [self.map addGestureRecognizer:lpMap];

    UIButton *mapTypeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    mapTypeBtn.frame = CGRectMake(10, 10, 40, 40);
    mapTypeBtn.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.6];
    mapTypeBtn.layer.cornerRadius = 20;
    mapTypeBtn.autoresizingMask = UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleBottomMargin;
    [mapTypeBtn setImage:[UIImage systemImageNamed:@"map.fill"] forState:UIControlStateNormal];
    mapTypeBtn.tintColor = COL_ACTIVE;
    [mapTypeBtn addTarget:self action:@selector(showMapTypes) forControlEvents:UIControlEventTouchUpInside];
    [self.mapContainer addSubview:mapTypeBtn];
    
    self.fullscreenBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.fullscreenBtn.frame = CGRectMake(self.mapContainer.bounds.size.width - 50, 10, 40, 40);
    self.fullscreenBtn.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.6];
    self.fullscreenBtn.layer.cornerRadius = 20;
    self.fullscreenBtn.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleBottomMargin;
    [self.fullscreenBtn setImage:[UIImage systemImageNamed:@"arrow.up.left.and.arrow.down.right"] forState:UIControlStateNormal];
    self.fullscreenBtn.tintColor = COL_ACTIVE;
    [self.fullscreenBtn addTarget:self action:@selector(toggleMapFullscreen) forControlEvents:UIControlEventTouchUpInside];
    [self.mapContainer addSubview:self.fullscreenBtn];

    UIBlurEffect *infoBlur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleDark];
    UIVisualEffectView *infoBox = [[UIVisualEffectView alloc] initWithEffect:infoBlur];
    infoBox.frame = CGRectMake((self.mapContainer.bounds.size.width - 220)/2, self.mapContainer.bounds.size.height - 60, 220, 50);
    infoBox.layer.cornerRadius = 16;
    infoBox.clipsToBounds = YES;
    infoBox.layer.borderWidth = 1.0;
    infoBox.layer.borderColor = [COL_ACCENT colorWithAlphaComponent:0.3].CGColor;
    infoBox.autoresizingMask = UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    [self.mapContainer addSubview:infoBox];

    self.distanceLabel = [[UILabel alloc] initWithFrame:CGRectMake(10, 5, 200, 20)];
    self.distanceLabel.textColor = COL_ACCENT;
    self.distanceLabel.font = [UIFont boldSystemFontOfSize:13];
    self.distanceLabel.textAlignment = NSTextAlignmentCenter;
    [infoBox.contentView addSubview:self.distanceLabel];

    self.liveCoordLabel = [[UILabel alloc] initWithFrame:CGRectMake(10, 25, 200, 20)];
    self.liveCoordLabel.textColor = [UIColor whiteColor];
    self.liveCoordLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightBold];
    self.liveCoordLabel.textAlignment = NSTextAlignmentCenter;
    [infoBox.contentView addSubview:self.liveCoordLabel];

    self.resultsTable = [[UITableView alloc] initWithFrame:CGRectMake(20, 10, MENU_WIDTH - 40, 220)];
    self.resultsTable.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.9];
    self.resultsTable.hidden = YES;
    self.resultsTable.layer.cornerRadius = 24;
    self.resultsTable.delegate = self;
    self.resultsTable.dataSource = self;
    [self.scrollView addSubview:self.resultsTable];
    
    self.savedLocationsTable = [[UITableView alloc] initWithFrame:CGRectMake(20, 10, MENU_WIDTH - 40, 220)];
    self.savedLocationsTable.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.9];
    self.savedLocationsTable.hidden = YES;
    self.savedLocationsTable.layer.cornerRadius = 24;
    self.savedLocationsTable.delegate = self;
    self.savedLocationsTable.dataSource = self;
    [self.scrollView addSubview:self.savedLocationsTable];

    [self overrideMap];

    CGFloat contentY = 250;

    NSString *btTitle = PianoGetFeatureTitle(PianoLoc(@"البلوتوث", @"Bluetooth"), PianoIsBluetoothSupported());

    NSArray *titles = @[PianoLoc(@"حفظ", @"Save"), PianoLoc(@"بحث", @"Search"), PianoLoc(@"المحفوظ", @"Saved"), PianoLoc(@"معلومات", @"Info"),
                        PianoLoc(@"الكاميرا", @"Camera"), PianoLoc(@"المعرفات", @"IDs"), PianoLoc(@"الجدولة", @"Schedule"), btTitle, PianoLoc(@"CarPlay", @"CarPlay")];
    NSArray *symbolNames = @[@"folder.badge.plus", @"magnifyingglass.circle.fill", @"star.fill", @"info.square.fill",
                             @"camera.aperture", @"lock.shield.fill", @"timer", @"wifi.router.fill", @"car.fill"];
    
    NSMutableArray *tempBtns = [NSMutableArray new];
    CGFloat btnWidth = 60;
    CGFloat btnSpacing = (MENU_WIDTH - (4 * btnWidth)) / 5;
    
    for (NSInteger i = 0; i < 9; i++) {
        NSInteger row = i / 4;
        NSInteger col = i % 4;
        CGFloat buttonX = btnSpacing + col * (btnWidth + btnSpacing);
        CGFloat y = contentY + (row * 105);
        
        UIButton *btn = [[UIButton alloc] initWithFrame:CGRectMake(buttonX, y, btnWidth, btnWidth)];
        UIColor *buttonAccent = (i == 3 || i == 6) ? COL_PURPLE : ((i % 2 == 0) ? COL_ACCENT : COL_PINK);
        btn.layer.cornerRadius = btnWidth / 2.0;
        btn.layer.borderWidth = 1.0;
        btn.layer.borderColor = [buttonAccent colorWithAlphaComponent:0.50].CGColor;
        btn.backgroundColor = COL_PANEL;
        
        btn.layer.shadowColor = buttonAccent.CGColor;
        btn.layer.shadowOpacity = 0.24;
        btn.layer.shadowRadius = 9;
        btn.layer.shadowOffset = CGSizeMake(0, 4);
        btn.tag = i;
        
        UIImage *sym = [UIImage systemImageNamed:symbolNames[i] withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightRegular]];
        [btn setImage:sym forState:UIControlStateNormal];
        btn.tintColor = buttonAccent;
        [btn setTitle:@"" forState:UIControlStateNormal];
        
        [btn addTarget:self action:@selector(gridButtons:) forControlEvents:UIControlEventTouchUpInside];
        [self.scrollView addSubview:btn];
        [tempBtns addObject:btn];

        CGFloat labelWidth = 70.0;
        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(buttonX - 5.0, y + 64, labelWidth, 30)];
        lbl.text = titles[i];
        lbl.textColor = COL_SUBTEXT;
        lbl.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightMedium];
        lbl.textAlignment = NSTextAlignmentCenter;
        lbl.numberOfLines = 2;
        lbl.adjustsFontSizeToFitWidth = YES;
        lbl.minimumScaleFactor = 0.75;
        [self.scrollView addSubview:lbl];
        
        if (btn.tag == 3) {
            CABasicAnimation *move = [CABasicAnimation animationWithKeyPath:@"transform.translation.x"];
            move.duration = 0.5; move.fromValue = @(-6); move.toValue = @(6);
            move.autoreverses = YES; move.repeatCount = HUGE_VALF;
            [btn.layer addAnimation:move forKey:@"warningMove"];
        }
    }
    
    contentY += 315;

    CGFloat timerX = btnSpacing + 3 * (btnWidth + btnSpacing);
    self.btnTimerAlert = [[UIButton alloc] initWithFrame:CGRectMake(timerX, contentY - 105, btnWidth, btnWidth)];
    self.btnTimerAlert.layer.cornerRadius = btnWidth / 2.0;
    self.btnTimerAlert.layer.borderWidth = 1.0;
    self.btnTimerAlert.layer.borderColor = [COL_PINK colorWithAlphaComponent:0.70].CGColor;
    self.btnTimerAlert.backgroundColor = [COL_PINK colorWithAlphaComponent:0.12];
    self.btnTimerAlert.layer.shadowColor = COL_PINK.CGColor;
    self.btnTimerAlert.layer.shadowOpacity = 0.24;
    self.btnTimerAlert.layer.shadowRadius = 9.0;
    self.btnTimerAlert.layer.shadowOffset = CGSizeMake(0, 4);
    self.btnTimerAlert.titleLabel.adjustsFontSizeToFitWidth = YES;
    self.btnTimerAlert.titleLabel.minimumScaleFactor = 0.4;
    self.btnTimerAlert.titleLabel.numberOfLines = 2;
    self.btnTimerAlert.titleLabel.textAlignment = NSTextAlignmentCenter;
    self.btnTimerAlert.titleEdgeInsets = UIEdgeInsetsMake(0, 2, 0, 2);
    [self.btnTimerAlert setTitle:@"00:00" forState:UIControlStateNormal];
    [self.btnTimerAlert setTitleColor:COL_TEXT forState:UIControlStateNormal];
    self.btnTimerAlert.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    self.btnTimerAlert.tag = 10;
    [self.btnTimerAlert addTarget:self action:@selector(showScheduleEditor) forControlEvents:UIControlEventTouchUpInside];
    [self.scrollView addSubview:self.btnTimerAlert];

    UILabel *lblTimer = [[UILabel alloc] initWithFrame:CGRectMake(timerX, contentY - 40, btnWidth, 20)];
    lblTimer.text = PianoLoc(@"التنبيه", @"Alert");
    lblTimer.textColor = COL_SUBTEXT;
    lblTimer.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    lblTimer.textAlignment = NSTextAlignmentCenter;
    [self.scrollView addSubview:lblTimer];

    self.actionButtons = [tempBtns copy];

    self.gpsSwitch = [[PianoToggle alloc] init];
    [self.gpsSwitch setOn:PianoManager.shared.isEnabled animated:NO];
    [self.gpsSwitch addTarget:self action:@selector(toggleGPS:) forControlEvents:UIControlEventValueChanged];
    [self.scrollView addSubview:[self createRowWithTitle:PianoLoc(@"تفعيل المحرك الوهمي", @"Enable Location Engine") iconName:@"location.circle.fill" control:self.gpsSwitch yPos:contentY]];
    contentY += 75;

    self.jitterSwitch = [[PianoToggle alloc] init];
    [self.jitterSwitch setOn:PianoManager.shared.isJitterEnabled animated:NO];
    [self.jitterSwitch addTarget:self action:@selector(toggleJitter:) forControlEvents:UIControlEventValueChanged];
    [self.scrollView addSubview:[self createRowWithTitle:PianoLoc(@"تفعيل محاكي الحركة", @"Enable Motion Simulator") iconName:@"waveform.path.ecg.rectangle.fill" control:self.jitterSwitch yPos:contentY]];
    contentY += 75;

    UIButton *manualBtn = [[UIButton alloc] initWithFrame:CGRectMake(20, contentY, MENU_WIDTH-40, 55)];
    manualBtn.backgroundColor = COL_PANEL;
    manualBtn.layer.cornerRadius = 20;
    manualBtn.layer.borderWidth = 1.0;
    manualBtn.layer.borderColor = [COL_PINK colorWithAlphaComponent:0.48].CGColor;
    manualBtn.layer.shadowColor = COL_PINK.CGColor;
    manualBtn.layer.shadowOpacity = 0.18;
    manualBtn.layer.shadowRadius = 8.0;
    manualBtn.layer.shadowOffset = CGSizeMake(0, 4);
    [manualBtn setTitle:PianoLoc(@" إدخال بيانات يدوية", @" Manual Data Entry") forState:UIControlStateNormal];
    [manualBtn setImage:[UIImage systemImageNamed:@"highlighter"] forState:UIControlStateNormal];
    manualBtn.tintColor = COL_TEXT;
    manualBtn.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    [manualBtn addTarget:self action:@selector(openManualCoordinates) forControlEvents:UIControlEventTouchUpInside];
    [self.scrollView addSubview:manualBtn];
    contentY += 70;

    UIButton *stopBtn = [[UIButton alloc] initWithFrame:CGRectMake(20, contentY, MENU_WIDTH-40, 55)];
    stopBtn.backgroundColor = [COL_RED colorWithAlphaComponent:0.8];
    stopBtn.layer.cornerRadius = 20;
    [stopBtn setTitle:PianoLoc(@" إيقاف جميع العمليات", @" Stop All Operations") forState:UIControlStateNormal];
    [stopBtn setImage:[UIImage systemImageNamed:@"stop.circle.fill"] forState:UIControlStateNormal];
    stopBtn.tintColor = COL_TEXT;
    stopBtn.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    stopBtn.layer.shadowColor = COL_RED.CGColor;
    stopBtn.layer.shadowRadius = 10.0;
    stopBtn.layer.shadowOpacity = 0.5;
    stopBtn.layer.shadowOffset = CGSizeMake(0, 5);
    [stopBtn addTarget:self action:@selector(stopAll) forControlEvents:UIControlEventTouchUpInside];
    [self.scrollView addSubview:stopBtn];
    contentY += 80;

    self.scrollView.contentSize = CGSizeMake(MENU_WIDTH, contentY);

    self.scrollIndicator = [[UIView alloc] initWithFrame:CGRectMake((MENU_WIDTH-40)/2, MENU_HEIGHT-40, 40, 30)];
    self.scrollIndicator.backgroundColor = [UIColor clearColor];
    self.scrollIndicator.userInteractionEnabled = NO;
    
    UIImageView *arrow = [[UIImageView alloc] initWithFrame:CGRectMake(10, 5, 20, 20)];
    arrow.image = [UIImage systemImageNamed:@"chevron.compact.down" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:24 weight:UIImageSymbolWeightBold]];
    arrow.tintColor = COL_ACCENT;
    arrow.contentMode = UIViewContentModeScaleAspectFit;
    [self.scrollIndicator addSubview:arrow];
    
    [self.mainContainerView addSubview:self.scrollIndicator];
    [self scrollViewDidScroll:self.scrollView];
    
    [self setupScheduleEditor];
    [self setupBluetoothScanner];
}

- (void)toggleMapFullscreen {
    self.isMapFullscreen = !self.isMapFullscreen;
    if (self.isMapFullscreen) {
        CGRect rectInMain = [self.scrollView convertRect:self.originalMapFrame toView:self.mainContainerView];
        [self.mapContainer removeFromSuperview];
        self.mapContainer.frame = rectInMain;
        [self.mainContainerView addSubview:self.mapContainer];
        [self.mainContainerView bringSubviewToFront:self.mapContainer];
        
        [UIView animateWithDuration:0.3 animations:^{
            self.mapContainer.frame = self.mainContainerView.bounds;
            self.mapContainer.layer.cornerRadius = 40;
            [self.fullscreenBtn setImage:[UIImage systemImageNamed:@"arrow.down.right.and.arrow.up.left"] forState:UIControlStateNormal];
        }];
    } else {
        CGRect targetRectInMain = [self.scrollView convertRect:self.originalMapFrame toView:self.mainContainerView];
        [UIView animateWithDuration:0.3 animations:^{
            self.mapContainer.frame = targetRectInMain;
            self.mapContainer.layer.cornerRadius = 30;
            [self.fullscreenBtn setImage:[UIImage systemImageNamed:@"arrow.up.left.and.arrow.down.right"] forState:UIControlStateNormal];
        } completion:^(BOOL finished) {
            [self.mapContainer removeFromSuperview];
            self.mapContainer.frame = self.originalMapFrame;
            [self.scrollView addSubview:self.mapContainer];
        }];
    }
}

- (void)handleMapLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) {
        CGPoint point = [gesture locationInView:self.map];
        CLLocationCoordinate2D coord = [self.map convertPoint:point toCoordinateFromView:self.map];
        [self processCoordinateSelection:coord.latitude lng:coord.longitude];
    }
}

- (void)handleMapTap:(UITapGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateRecognized) {
        CGPoint point = [gesture locationInView:self.map];
        CLLocationCoordinate2D coordinate = [self.map convertPoint:point toCoordinateFromView:self.map];
        [self processCoordinateSelection:coordinate.latitude lng:coordinate.longitude];
    }
}

- (void)showMapTypes {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:PianoLoc(@"نمط العرض", @"Map Type") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"عادي", @"Standard") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        self.map.mapType = MKMapTypeStandard;
        PianoShowGlobalToast(PianoLoc(@"تم التعيين", @"Set"));
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"قمر صناعي", @"Satellite") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        self.map.mapType = MKMapTypeSatellite;
        PianoShowGlobalToast(PianoLoc(@"تم التعيين", @"Set"));
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"مختلط", @"Hybrid") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        self.map.mapType = MKMapTypeHybrid;
        PianoShowGlobalToast(PianoLoc(@"تم التعيين", @"Set"));
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"إلغاء", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentAlert:ac];
}

- (UIView *)createRowWithTitle:(NSString *)title iconName:(NSString *)iconName control:(UIView *)control yPos:(CGFloat)y {
    UIView *row = [[UIView alloc] initWithFrame:CGRectMake(20, y, MENU_WIDTH-40, 60)];
    row.backgroundColor = COL_PANEL;
    row.layer.cornerRadius = 25;
    row.layer.borderWidth = 1.0;
    row.layer.borderColor = [COL_ACCENT colorWithAlphaComponent:0.32].CGColor;
    
    UIImageView *iconView = [[UIImageView alloc] initWithFrame:CGRectMake(MENU_WIDTH-75, 15, 30, 30)];
    iconView.image = [UIImage systemImageNamed:iconName withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightRegular]];
    iconView.tintColor = COL_ACCENT;
    iconView.contentMode = UIViewContentModeScaleAspectFit;
    [row addSubview:iconView];

    UILabel *titleLbl = [[UILabel alloc] initWithFrame:CGRectMake(90, 19, MENU_WIDTH-180, 22)];
    titleLbl.text = title;
    titleLbl.textColor = COL_TEXT;
    titleLbl.font = [UIFont boldSystemFontOfSize:15];
    titleLbl.textAlignment = NSTextAlignmentRight;
    [row addSubview:titleLbl];
    
    if (control) {
        control.frame = CGRectMake(16, (60 - control.bounds.size.height)/2, control.bounds.size.width, control.bounds.size.height);
        [row addSubview:control];
    }
    return row;
}

- (void)gridButtons:(UIButton *)btn {
    switch (btn.tag) {
        case 0: [self saveCurrentLocation]; break;
        case 1: [self showInMenuSearch]; break;
        case 2: [self showFavorites]; break;
        case 3: [self showWarningInfo]; break;
        case 4: [self uploadImageFromCameraRoll]; break;
        case 5: [self openIdentitySetup]; break;
        case 6: [self showScheduleEditor]; break;
        case 7:
            if (PianoIsBluetoothSupported()) {
                [self showBluetoothMenu]; 
            } else {
                [self showAlert:PianoLoc(@"التطبيق لا يدعم البلوتوث", @"App doesn't support Bluetooth")];
            }
            break;
        case 8: [self showScreenMirroring]; break;
    }
}

- (void)showScreenMirroring {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:PianoLoc(@"عرض الشاشة & CarPlay", @"Screen Mirror & CarPlay") message:PianoLoc(@"اختر وسيلة العرض", @"Select Display Method") preferredStyle:UIAlertControllerStyleActionSheet];
    
    [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"CarPlay اتصال", @"Connect CarPlay") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        BOOL foundExternal = NO;
        if ([UIScreen screens].count > 1) {
            UIScreen *externalScreen = [UIScreen screens][1];
            UIWindow *externalWindow = [[UIWindow alloc] initWithFrame:externalScreen.bounds];
            externalWindow.screen = externalScreen;
            UIViewController *vc = [[UIViewController alloc] init];
            vc.view.backgroundColor = [UIColor blackColor];
            UILabel *lbl = [[UILabel alloc] initWithFrame:externalScreen.bounds];
            lbl.text = PianoLoc(@"متصل بشاشة السيارة", @"Connected to Car Screen");
            lbl.textColor = [UIColor whiteColor];
            lbl.textAlignment = NSTextAlignmentCenter;
            [vc.view addSubview:lbl];
            externalWindow.rootViewController = vc;
            externalWindow.hidden = NO;
            
            static char kPianoExternalWindowKey;
            objc_setAssociatedObject([UIApplication sharedApplication], &kPianoExternalWindowKey, externalWindow, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            
            foundExternal = YES;
            PianoShowGlobalToast(PianoLoc(@"تم الاتصال بشاشة السيارة", @"Connected to Car Screen"));
        } else {
            for (UIScreen *screen in [UIScreen screens]) {
                if ([screen respondsToSelector:@selector(traitCollection)] && [screen.traitCollection userInterfaceIdiom] == UIUserInterfaceIdiomCarPlay) {
                    foundExternal = YES;
                    PianoShowGlobalToast(PianoLoc(@"تم الاتصال بشاشة السيارة", @"Connected to Car Screen"));
                }
            }
        }
        if (!foundExternal) {
            PianoShowGlobalToast(PianoLoc(@"يرجى الاقتران بالسيارة أولاً", @"Please pair with Car first"));
        }
    }]];
    
    [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"بث لاسلكي (AirPlay)", @"AirPlay Wireless") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        Class AVRoutePickerViewClass = NSClassFromString(@"AVRoutePickerView");
        if (AVRoutePickerViewClass) {
            UIView *routePicker = [[AVRoutePickerViewClass alloc] initWithFrame:CGRectZero];
            [self.view addSubview:routePicker];
            for (UIView *subview in routePicker.subviews) {
                if ([subview isKindOfClass:[UIButton class]]) {
                    [(UIButton *)subview sendActionsForControlEvents:UIControlEventTouchUpInside];
                    break;
                }
            }
        } else {
            PianoShowGlobalToast(PianoLoc(@"البث اللاسلكي غير مدعوم في هذا الإصدار", @"AirPlay not supported on this version"));
        }
    }]];
    
    [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"إلغاء", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    
    if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad) {
        ac.popoverPresentationController.sourceView = self.view;
        ac.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width / 2.0, self.view.bounds.size.height / 2.0, 1.0, 1.0);
    }
    
    [self presentAlert:ac];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    CGFloat bottomEdge = scrollView.contentOffset.y + scrollView.frame.size.height;
    if (bottomEdge >= scrollView.contentSize.height - 5) {
        [UIView animateWithDuration:0.3 animations:^{ self.scrollIndicator.alpha = 0; }];
    } else {
        [UIView animateWithDuration:0.3 animations:^{ self.scrollIndicator.alpha = 1; }];
    }
}

- (void)closeView {
    [[NSNotificationCenter defaultCenter] postNotificationName:@"PIANOCloseMenuTapped" object:nil];
}

- (void)showWarningInfo {
    NSString *msg = PianoLoc(@"أداة متقدمة للتحكم الشامل", @"Advanced Tool for full control");
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:PianoLoc(@"معلومات الأداة", @"Tool Info") message:msg preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:PianoLoc(@"حسناً", @"OK") style:UIAlertActionStyleDefault handler:nil]];
    [self presentAlert:alert];
}

- (void)showAlert:(NSString *)msg {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:PianoLoc(@"تنبيه", @"Alert") message:msg preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:PianoLoc(@"حسناً", @"OK") style:UIAlertActionStyleDefault handler:nil]];
    [self presentAlert:alert];
}

- (void)showAirDrop {
    PianoBTInjectorVC *injectorVC = [[PianoBTInjectorVC alloc] init];
    injectorVC.modalPresentationStyle = UIModalPresentationOverFullScreen;
    [self presentAlert:injectorVC];
}

- (void)showInMenuSearch {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:PianoLoc(@"بحث عن نقطة", @"Search Location") message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) { textField.placeholder = PianoLoc(@"اكتب اسم النقطة", @"Enter name"); }];
    [alert addAction:[UIAlertAction actionWithTitle:PianoLoc(@"بحث", @"Search") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *query = alert.textFields.firstObject.text;
        CLLocationCoordinate2D coordinate;
        if (PianoParseCoordinateText(query, &coordinate)) {
            [self processCoordinateSelection:coordinate.latitude lng:coordinate.longitude];
        } else {
            [self performSearch:query];
        }
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:PianoLoc(@"إلغاء", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentAlert:alert];
}

- (void)showFavorites {
    if (PianoManager.shared.savedLocations.count == 0) {
        PianoShowGlobalToast(PianoLoc(@"السجل فارغ", @"History is empty"));
        return;
    }
    self.resultsTable.hidden = YES;
    self.savedLocationsTable.hidden = NO;
    [self.savedLocationsTable reloadData];
    [self.scrollView bringSubviewToFront:self.savedLocationsTable];
}

- (void)saveCurrentLocation {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:PianoLoc(@"حفظ الإعدادات", @"Save Settings") message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) { textField.placeholder = PianoLoc(@"التسمية", @"Name"); }];
    [alert addAction:[UIAlertAction actionWithTitle:PianoLoc(@"حفظ", @"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *name = alert.textFields.firstObject.text;
        if (name.length == 0) name = PianoLoc(@"نقطة", @"Point");
        [PianoManager.shared saveLocation:kPianoBaseLocation withName:name favorite:YES];
        [self.savedLocationsTable reloadData];
        PianoShowGlobalToast(PianoLoc(@"تم الحفظ", @"Saved"));
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:PianoLoc(@"إلغاء", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentAlert:alert];
}

- (void)toggleGPS:(PianoToggle *)sw {
    PianoManager.shared.isEnabled = sw.isOn;
    if (sw.isOn) {
        [self startLogoGlow];
        [self overrideMap];
    } else {
        [self stopLogoGlow];
        [self.map removeAnnotations:self.map.annotations];
        self.locationAnnotation = nil;
        CLLocationManager *lm = [[CLLocationManager alloc] init];
        CLLocation *loc = [lm location];
        if (loc) {
            [self.map setCenterCoordinate:loc.coordinate animated:YES];
        }
        self.distanceLabel.text = PianoLoc(@"المسافة: 0.0 متر", @"Distance: 0.0m");
        self.liveCoordLabel.text = PianoLoc(@"الموقع الحقيقي", @"Real Location");
    }
    PianoShowGlobalToast(sw.isOn ? PianoLoc(@"تم التفعيل", @"Enabled") : PianoLoc(@"تم الإيقاف", @"Stopped"));
}

- (void)toggleJitter:(PianoToggle *)sw {
    PianoManager.shared.isJitterEnabled = sw.isOn;
    PianoShowGlobalToast(sw.isOn ? PianoLoc(@"تم التفعيل", @"Enabled") : PianoLoc(@"تم الإيقاف", @"Stopped"));
    [self refreshMapLive];
}

- (void)openIdentitySetup {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:PianoLoc(@"تكوين المعرفات", @"IDs Setup") message:nil preferredStyle:UIAlertControllerStyleAlert];
    
    [alert addAction:[UIAlertAction actionWithTitle:PianoLoc(@"تحديد نوع الجهاز (Model)", @"Select Device Model") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        UIAlertController *modelAlert = [UIAlertController alertControllerWithTitle:PianoLoc(@"اختر نوع الجهاز", @"Select Model") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
        NSArray *models = @[
            @{@"name": @"iPhone 15 Pro Max", @"id": @"iPhone16,2"},
            @{@"name": @"iPhone 14 Pro", @"id": @"iPhone15,2"},
            @{@"name": @"iPhone 13", @"id": @"iPhone14,5"},
            @{@"name": @"iPad Pro (12.9-inch)", @"id": @"iPad14,5"},
            @{@"name": @"MacBook Pro (M2)", @"id": @"Mac14,9"}
        ];
        for (NSDictionary *m in models) {
            [modelAlert addAction:[UIAlertAction actionWithTitle:m[@"name"] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                [NSUserDefaults.standardUserDefaults setObject:m[@"id"] forKey:kPianoKeyModel];
                [NSUserDefaults.standardUserDefaults synchronize];
                PianoShowGlobalToast([NSString stringWithFormat:@"%@: %@", PianoLoc(@"تم تعيين", @"Set"), m[@"name"]]);
            }]];
        }
        [modelAlert addAction:[UIAlertAction actionWithTitle:PianoLoc(@"إلغاء", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
        [self presentAlert:modelAlert];
    }]];
    
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"UDID";
        textField.text = [NSUserDefaults.standardUserDefaults stringForKey:kPianoKeyUDID];
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"DeviceID";
        textField.text = [NSUserDefaults.standardUserDefaults stringForKey:kPianoKeyDeviceID];
    }];
    [alert addAction:[UIAlertAction actionWithTitle:PianoLoc(@"استخراج الحالي", @"Extract Current") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [UIPasteboard generalPasteboard].string = [UIDevice currentDevice].identifierForVendor.UUIDString;
        PianoShowGlobalToast(PianoLoc(@"تم النسخ", @"Copied"));
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self openIdentitySetup];
        });
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:PianoLoc(@"حقن", @"Inject") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [NSUserDefaults.standardUserDefaults setObject:alert.textFields[0].text forKey:kPianoKeyUDID];
        [NSUserDefaults.standardUserDefaults setObject:alert.textFields[1].text forKey:kPianoKeyDeviceID];
        PianoManager.shared.isUDIDSpoofEnabled = YES;
        PianoManager.shared.isDeviceIDSpoofEnabled = YES;
        PianoShowGlobalToast(PianoLoc(@"تم الحقن بنجاح بالكامل", @"Fully Injected"));
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:PianoLoc(@"إيقاف التزييف", @"Stop Spoofing") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        PianoManager.shared.isUDIDSpoofEnabled = NO;
        PianoManager.shared.isDeviceIDSpoofEnabled = NO;
        PianoShowGlobalToast(PianoLoc(@"تم الإيقاف", @"Stopped"));
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:PianoLoc(@"إلغاء", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentAlert:alert];
}

- (void)showBluetoothMenu {
    if (!PianoLoadBluetoothIfNeeded()) {
        [self showAlert:PianoLoc(@"التطبيق الحالي لا يدعم البلوتوث.", @"Current app does not support Bluetooth.")];
        return;
    }
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:PianoLoc(@"إدارة البلوتوث", @"Bluetooth Management") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    
    [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"القطع الملتقطة", @"Captured Profiles") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [self showCapturedBluetoothProfiles];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"القطع المحفوظة", @"Saved Profiles") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [self showSavedBluetoothProfiles];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"إدخال يدوي", @"Manual Entry") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [self openManualBluetoothSetup];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"صيد الأجهزة", @"Scan Nearby") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [self showNearbyBluetoothDevices];
    }]];
    
    [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"إرسال ملف/صورة عبر البلوتوث", @"Send File/Image via BT") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [self showAirDrop];
    }]];
    
    if (PianoManager.shared.isBluetoothSpoofEnabled) {
        [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"إيقاف الحقن", @"Stop Injection") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            [PianoManager.shared disableBluetoothInjection];
            PianoShowGlobalToast(PianoLoc(@"تم الإيقاف", @"Stopped"));
        }]];
    }
    
    [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"إلغاء", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    
    if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad) {
        ac.popoverPresentationController.sourceView = self.view;
        ac.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width / 2.0, self.view.bounds.size.height / 2.0, 1.0, 1.0);
    }
    
    [self presentAlert:ac];
}

- (void)saveAndInjectBluetoothProfile:(NSDictionary *)profile closeScanner:(BOOL)closeScanner {
    if (!profile) {
        PianoShowGlobalToast(PianoLoc(@"بيانات غير مكتملة", @"Incomplete Data"));
        return;
    }
    [PianoManager.shared saveBluetoothProfile:profile activate:YES];
    [self.btScannerTable reloadData];
    PianoShowGlobalToast(PianoLoc(@"تم التفعيل", @"Activated"));
    if (closeScanner) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self hideBluetoothScanner];
        });
    }
}

- (void)showCapturedBluetoothProfiles {
    NSArray *profiles = PianoManager.shared.capturedBleProfiles ?: @[];
    if (profiles.count == 0) {
        PianoShowGlobalToast(PianoLoc(@"السجل فارغ", @"Empty"));
        return;
    }
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:PianoLoc(@"القطع الملتقطة", @"Captured Profiles") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    NSUInteger limit = MIN(profiles.count, (NSUInteger)10);
    for (NSUInteger i = 0; i < limit; i++) {
        NSDictionary *profile = profiles[i];
        NSString *title = profile[@"name"] ?: profile[@"identifier"] ?: @"Saved";
        NSString *source = profile[@"source"] ?: @"";
        NSString *actionTitle = source.length ? [NSString stringWithFormat:@"%@ - %@", title, source] : title;
        [ac addAction:[UIAlertAction actionWithTitle:actionTitle style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self saveAndInjectBluetoothProfile:profile closeScanner:NO];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"إلغاء", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    
    if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad) {
        ac.popoverPresentationController.sourceView = self.view;
        ac.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width / 2.0, self.view.bounds.size.height / 2.0, 1.0, 1.0);
    }
    
    [self presentAlert:ac];
}

- (void)showSavedBluetoothProfiles {
    NSArray *profiles = PianoManager.shared.savedBleProfiles ?: @[];
    if (profiles.count == 0) {
        PianoShowGlobalToast(PianoLoc(@"السجل فارغ", @"Empty"));
        return;
    }
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:PianoLoc(@"القطع المحفوظة", @"Saved Profiles") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    NSUInteger limit = MIN(profiles.count, (NSUInteger)10);
    for (NSUInteger i = 0; i < limit; i++) {
        NSDictionary *profile = profiles[i];
        NSString *title = profile[@"name"] ?: profile[@"identifier"] ?: @"Saved";
        [ac addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            UIAlertController *item = [UIAlertController alertControllerWithTitle:title message:profile[@"identifier"] preferredStyle:UIAlertControllerStyleActionSheet];
            [item addAction:[UIAlertAction actionWithTitle:PianoLoc(@"تفعيل", @"Activate") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                [self saveAndInjectBluetoothProfile:profile closeScanner:NO];
            }]];
            [item addAction:[UIAlertAction actionWithTitle:PianoLoc(@"حذف", @"Delete") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
                NSString *identifier = profile[@"identifier"] ?: profile[@"id"];
                NSIndexSet *matches = [PianoManager.shared.savedBleProfiles indexesOfObjectsPassingTest:^BOOL(NSDictionary *obj, NSUInteger idx, BOOL *stop) {
                    NSString *other = obj[@"identifier"] ?: obj[@"id"];
                    return identifier.length && [other isEqualToString:identifier];
                }];
                [PianoManager.shared.savedBleProfiles removeObjectsAtIndexes:matches];
                if ([PianoManager.shared.activeBleProfileID isEqualToString:identifier]) [PianoManager.shared disableBluetoothInjection];
                [PianoManager.shared persistBleProfiles];
                PianoShowGlobalToast(PianoLoc(@"تم الحذف", @"Deleted"));
            }]];
            [item addAction:[UIAlertAction actionWithTitle:PianoLoc(@"إلغاء", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
            
            if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad) {
                item.popoverPresentationController.sourceView = self.view;
                item.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width / 2.0, self.view.bounds.size.height / 2.0, 1.0, 1.0);
            }
            
            [self presentAlert:item];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"إلغاء", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    
    if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad) {
        ac.popoverPresentationController.sourceView = self.view;
        ac.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width / 2.0, self.view.bounds.size.height / 2.0, 1.0, 1.0);
    }
    
    [self presentAlert:ac];
}

- (void)showNearbyBluetoothDevices {
    if (!PianoLoadBluetoothIfNeeded()) {
        [self showAlert:PianoLoc(@"التطبيق الحالي لا يدعم البلوتوث.", @"Current app does not support Bluetooth.")];
        return;
    }
    self.btScannerView.hidden = NO;
    [self.view bringSubviewToFront:self.btScannerView];
    [self.scannedDevices removeAllObjects];
    [self.btScannerTable reloadData];
    
    if (!self.activeCBManager) {
        self.activeCBManager = [[CBCentralManager alloc] initWithDelegate:self queue:nil];
    } else {
        if (self.activeCBManager.state == CBManagerStatePoweredOn) {
            [self.activeCBManager scanForPeripheralsWithServices:nil options:@{CBCentralManagerScanOptionAllowDuplicatesKey: @NO}];
            self.btScannerStatus.text = PianoLoc(@"جاري البحث...", @"Searching...");
        } else {
            self.btScannerStatus.text = PianoLoc(@"البلوتوث مغلق", @"Bluetooth Off");
        }
    }
}

- (void)hideBluetoothScanner {
    self.btScannerView.hidden = YES;
    if (self.activeCBManager) {
        [self.activeCBManager stopScan];
    }
}

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    if (central.state == CBManagerStatePoweredOn) {
        if (!self.btScannerView.hidden) {
            [self.activeCBManager scanForPeripheralsWithServices:nil options:@{CBCentralManagerScanOptionAllowDuplicatesKey: @NO}];
            self.btScannerStatus.text = PianoLoc(@"جاري البحث...", @"Searching...");
        }
    } else {
        self.btScannerStatus.text = PianoLoc(@"البلوتوث مغلق", @"Bluetooth Off");
    }
}

- (void)centralManager:(CBCentralManager *)central didDiscoverPeripheral:(CBPeripheral *)peripheral advertisementData:(NSDictionary *)advertisementData RSSI:(NSNumber *)RSSI {
    for (NSDictionary *d in self.scannedDevices) {
        if ([d[@"peripheral"] isEqual:peripheral]) return;
    }
    
    [self.scannedDevices addObject:@{@"peripheral": peripheral, @"rssi": RSSI ?: @(-55), @"advertisementData": advertisementData ?: @{}}];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.btScannerTable reloadData];
        self.btScannerStatus.text = [NSString stringWithFormat:PianoLoc(@"تم صيد %lu جهاز", @"Found %lu devices"), (unsigned long)self.scannedDevices.count];
    });
}

- (void)openManualBluetoothSetup {
    NSString *currentUUID = PianoManager.shared.spoofBeaconUUID;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:PianoLoc(@"معرف بلوتوث / iBeacon", @"Bluetooth / iBeacon ID") message:PianoLoc(@"أدخل UUID (واختيارياً Major / Minor للـ iBeacon)", @"Enter UUID (and optional Major / Minor for iBeacon)") preferredStyle:UIAlertControllerStyleAlert];
    
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"UUID";
        textField.text = currentUUID;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"Major (optional)";
        textField.keyboardType = UIKeyboardTypeNumberPad;
        if (PianoManager.shared.spoofBeaconMajor > 0) {
            textField.text = [NSString stringWithFormat:@"%ld", (long)PianoManager.shared.spoofBeaconMajor];
        }
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"Minor (optional)";
        textField.keyboardType = UIKeyboardTypeNumberPad;
        if (PianoManager.shared.spoofBeaconMinor > 0) {
            textField.text = [NSString stringWithFormat:@"%ld", (long)PianoManager.shared.spoofBeaconMinor];
        }
    }];
    
    [alert addAction:[UIAlertAction actionWithTitle:PianoLoc(@"حقن", @"Inject") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *uuid = [alert.textFields[0].text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
        NSInteger majorVal = alert.textFields.count > 1 ? [alert.textFields[1].text integerValue] : 0;
        NSInteger minorVal = alert.textFields.count > 2 ? [alert.textFields[2].text integerValue] : 0;
        NSDictionary *profile = @{
            @"id": uuid,
            @"identifier": uuid,
            @"beaconUUID": uuid,
            @"major": @(majorVal),
            @"minor": @(minorVal),
            @"name": PianoLoc(@"جهاز يدوي", @"Manual Device"),
            @"rssi": @(-48),
            @"txPowerLevel": @(-59),
            @"isConnectable": @YES,
            @"connected": @YES,
            @"injected": @YES,
            @"source": @"manual",
            @"lastSeen": @([NSDate.date timeIntervalSince1970]),
            @"advertisementData": @{},
            @"serviceUUIDs": uuid.length ? @[uuid] : @[],
            @"manufacturerData": @"",
            @"serviceData": @{}
        };
        [PianoManager.shared saveBluetoothProfile:profile activate:YES];
        PianoShowGlobalToast(PianoLoc(@"تم الحقن", @"Injected"));
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:PianoLoc(@"إلغاء", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentAlert:alert];
}

- (void)openManualCoordinates {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:PianoLoc(@"الإدخال اليدوي", @"Manual Entry") message:PianoLoc(@"خط العرض، خط الطول", @"Lat, Lng") preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"Latitude, Longitude";
        textField.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:PianoLoc(@"تطبيق", @"Apply") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *raw = alert.textFields[0].text;
        CLLocationCoordinate2D coordinate;
        if (PianoParseCoordinateText(raw, &coordinate)) {
            [self processCoordinateSelection:coordinate.latitude lng:coordinate.longitude];
        } else {
            PianoShowGlobalToast(PianoLoc(@"صيغة غير صحيحة", @"Invalid Format"));
        }
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:PianoLoc(@"إلغاء", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [self presentAlert:alert];
}

- (void)stopAll {
    [self.gpsSwitch setOn:NO animated:YES];
    [self.jitterSwitch setOn:NO animated:YES];
    [self toggleGPS:self.gpsSwitch];
    [self toggleJitter:self.jitterSwitch];
    PianoManager.shared.isEngineEnabled = NO;
    PianoManager.shared.isUDIDSpoofEnabled = NO;
    PianoManager.shared.isDeviceIDSpoofEnabled = NO;
    PianoManager.shared.isBluetoothSpoofEnabled = NO;
    PianoManager.shared.spoofImage = nil;
    PianoManager.shared.spoofVideoURL = nil;
    [self stopLogoGlow];
    PianoShowGlobalToast(PianoLoc(@"تم إيقاف كافة العمليات", @"All operations stopped"));
}

- (void)uploadImageFromCameraRoll {
    if (PianoManager.shared.isEngineEnabled) {
        PianoManager.shared.isEngineEnabled = NO;
        PianoShowGlobalToast(PianoLoc(@"تم إيقاف محرك الكاميرا", @"Camera Engine Stopped"));
        return;
    }
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:PianoLoc(@"إعداد الكاميرا", @"Camera Setup") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"العدسة الأمامية", @"Front Lens") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        PianoManager.shared.spoofCameraPosition = 2;
        [self openImagePicker];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"العدسة الخلفية", @"Back Lens") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        PianoManager.shared.spoofCameraPosition = 1;
        [self openImagePicker];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"إلغاء", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    
    if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad) {
        ac.popoverPresentationController.sourceView = self.view;
        ac.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width / 2.0, self.view.bounds.size.height / 2.0, 1.0, 1.0);
    }
    
    [self presentAlert:ac];
}

- (void)openImagePicker {
    self.isPickingForSpoof = YES;
    UIImagePickerController *picker = [[UIImagePickerController alloc] init];
    picker.sourceType = UIImagePickerControllerSourceTypePhotoLibrary;
    picker.mediaTypes = @[(NSString *)kUTTypeImage];
    picker.delegate = self;
    [self presentAlert:picker];
}

- (void)imagePickerController:(UIImagePickerController *)picker didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey,id> *)info {
    [picker dismissViewControllerAnimated:YES completion:nil];
    if (self.isPickingForSpoof) {
        UIImage *img = info[UIImagePickerControllerOriginalImage];
        if (img) {
            PianoManager.shared.spoofImage = img;
            PianoManager.shared.isEngineEnabled = YES;
            PianoShowGlobalToast(PianoLoc(@"تم تجهيز الصورة", @"Image Ready"));
        }
        self.isPickingForSpoof = NO;
    }
}

- (void)performSearch:(NSString *)query {
    MKLocalSearchRequest *req = [MKLocalSearchRequest new];
    req.naturalLanguageQuery = query;
    MKLocalSearch *search = [[MKLocalSearch alloc] initWithRequest:req];
    [search startWithCompletionHandler:^(MKLocalSearchResponse *response, NSError *error) {
        if (response.mapItems.count > 0) {
            self.searchResults = response.mapItems;
            self.resultsTable.hidden = NO;
            self.savedLocationsTable.hidden = YES;
            [self.resultsTable reloadData];
        } else {
            PianoShowGlobalToast(PianoLoc(@"لم يتم العثور على نتائج", @"No results found"));
        }
    }];
}

- (void)processCoordinateSelection:(double)lat lng:(double)lng {
    [PianoManager.shared overrideWith:lat longitude:lng];
    [self.map removeAnnotations:self.map.annotations];
    self.locationAnnotation = [MKPointAnnotation new];
    self.locationAnnotation.coordinate = CLLocationCoordinate2DMake(lat, lng);
    [self.map addAnnotation:self.locationAnnotation];
    CLLocationCoordinate2D coordinate = CLLocationCoordinate2DMake(lat, lng);
    MKCoordinateRegion targetRegion = MKCoordinateRegionMakeWithDistance(coordinate, 900.0, 900.0);
    [self.map setRegion:[self.map regionThatFits:targetRegion] animated:YES];
    self.liveCoordLabel.text = [NSString stringWithFormat:@"%.5f, %.5f", lat, lng];
    self.resultsTable.hidden = YES;
    self.savedLocationsTable.hidden = YES;
}

- (void)presentAlert:(UIViewController *)vc {
    UIViewController *presenter = self;
    while (presenter.presentedViewController) presenter = presenter.presentedViewController;
    [presenter presentViewController:vc animated:YES completion:nil];
}

- (void)setupScheduleEditor {
    CGFloat xPos = (self.view.bounds.size.width - MENU_WIDTH) / 2.0;
    CGFloat yPos = (self.view.bounds.size.height - MENU_HEIGHT) / 2.0;
    
    self.editScheduleView = [[UIView alloc] initWithFrame:self.view.bounds];
    self.editScheduleView.backgroundColor = [UIColor colorWithWhite:0 alpha:0.7];
    self.editScheduleView.hidden = YES;
    [self.view addSubview:self.editScheduleView];
    
    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleDark];
    UIVisualEffectView *card = [[UIVisualEffectView alloc] initWithEffect:blur];
    card.frame = CGRectMake(xPos, yPos, MENU_WIDTH, MENU_HEIGHT);
    card.layer.cornerRadius = 40;
    card.clipsToBounds = YES;
    card.layer.borderWidth = 1.5;
    card.layer.borderColor = [COL_ACCENT colorWithAlphaComponent:0.3].CGColor;
    [self.editScheduleView addSubview:card];
    
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MENU_WIDTH, 70)];
    header.backgroundColor = [UIColor clearColor];
    [card.contentView addSubview:header];
    
    UIButton *closeBtn = [[UIButton alloc] initWithFrame:CGRectMake(15, 20, 30, 30)];
    [closeBtn setImage:[UIImage systemImageNamed:@"xmark" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightBold]] forState:UIControlStateNormal];
    [closeBtn setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.6] forState:UIControlStateNormal];
    closeBtn.tintColor = [UIColor colorWithWhite:1.0 alpha:0.6];
    [closeBtn addTarget:self action:@selector(hideScheduleEditor) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:closeBtn];
    
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake((MENU_WIDTH - 200)/2, 13, 200, 44)];
    title.text = PianoLoc(@"الجدولة", @"Schedule");
    title.textColor = COL_TEXT;
    title.font = [UIFont systemFontOfSize:20 weight:UIFontWeightHeavy];
    title.textAlignment = NSTextAlignmentCenter;
    [header addSubview:title];
    
    self.scheduleTable = [[UITableView alloc] initWithFrame:CGRectMake(20, 80, MENU_WIDTH - 40, 180)];
    self.scheduleTable.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.05];
    self.scheduleTable.layer.cornerRadius = 20;
    self.scheduleTable.delegate = self;
    self.scheduleTable.dataSource = self;
    [card.contentView addSubview:self.scheduleTable];
    
    self.datePicker = [[UIDatePicker alloc] initWithFrame:CGRectMake(20, 270, MENU_WIDTH - 40, 140)];
    self.datePicker.datePickerMode = UIDatePickerModeDateAndTime;
    if (@available(iOS 13.4, *)) { self.datePicker.preferredDatePickerStyle = UIDatePickerStyleWheels; }
    [self.datePicker setValue:COL_TEXT forKey:@"textColor"];
    [card.contentView addSubview:self.datePicker];
    
    self.scheduleTitleField = [[UITextField alloc] initWithFrame:CGRectMake(20, 420, MENU_WIDTH - 40, 50)];
    self.scheduleTitleField.placeholder = PianoLoc(@"اسم العملية", @"Task Name");
    self.scheduleTitleField.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.05];
    self.scheduleTitleField.textColor = COL_TEXT;
    self.scheduleTitleField.textAlignment = NSTextAlignmentCenter;
    self.scheduleTitleField.layer.cornerRadius = 15;
    self.scheduleTitleField.delegate = self;
    self.scheduleTitleField.returnKeyType = UIReturnKeyDone;
    self.scheduleTitleField.adjustsFontSizeToFitWidth = YES;
    self.scheduleTitleField.minimumFontSize = 10;
    [card.contentView addSubview:self.scheduleTitleField];
    
    UILabel *repLbl = [[UILabel alloc] initWithFrame:CGRectMake(MENU_WIDTH - 150, 480, 130, 30)];
    repLbl.text = PianoLoc(@"تكرار أسبوعي", @"Repeat Weekly");
    repLbl.textColor = COL_TEXT;
    repLbl.textAlignment = NSTextAlignmentRight;
    repLbl.font = [UIFont boldSystemFontOfSize:16];
    [card.contentView addSubview:repLbl];
    
    self.repeatSwitch = [[UISwitch alloc] initWithFrame:CGRectMake(20, 480, 50, 30)];
    self.repeatSwitch.onTintColor = COL_ACCENT;
    [card.contentView addSubview:self.repeatSwitch];
    
    self.locationPicker = [[UIPickerView alloc] initWithFrame:CGRectMake(20, 520, MENU_WIDTH - 40, 80)];
    self.locationPicker.delegate = self;
    self.locationPicker.dataSource = self;
    [card.contentView addSubview:self.locationPicker];
    
    UIButton *saveBtn = [[UIButton alloc] initWithFrame:CGRectMake(20, MENU_HEIGHT - 70, MENU_WIDTH - 40, 50)];
    saveBtn.backgroundColor = COL_ACCENT;
    saveBtn.layer.cornerRadius = 25;
    [saveBtn setTitle:PianoLoc(@"حفظ العملية", @"Save Task") forState:UIControlStateNormal];
    [saveBtn setTitleColor:[UIColor blackColor] forState:UIControlStateNormal];
    saveBtn.titleLabel.font = [UIFont boldSystemFontOfSize:18];
    [saveBtn addTarget:self action:@selector(saveScheduleItem) forControlEvents:UIControlEventTouchUpInside];
    [card.contentView addSubview:saveBtn];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self.view endEditing:YES];
}

- (void)showScheduleEditor {
    self.isEditingSchedule = NO;
    self.editingIndex = -1;
    self.datePicker.date = [NSDate date];
    self.scheduleTitleField.text = @"";
    self.repeatSwitch.on = NO;
    [self.locationPicker reloadAllComponents];
    [self.scheduleTable reloadData];
    self.editScheduleView.hidden = NO;
    [self.view bringSubviewToFront:self.editScheduleView];
}

- (void)hideScheduleEditor {
    self.editScheduleView.hidden = YES;
    [self.view endEditing:YES];
}

- (void)saveScheduleItem {
    NSInteger locRow = [self.locationPicker selectedRowInComponent:0];
    NSInteger linkedLocIndex = -1;
    if (locRow > 0 && locRow <= PianoManager.shared.savedLocations.count) { linkedLocIndex = locRow - 1; }
    PianoScheduleItem *item = [PianoScheduleItem new];
    NSCalendar *calendar = [NSCalendar currentCalendar];
    NSDateComponents *comps = [calendar components:NSCalendarUnitYear|NSCalendarUnitMonth|NSCalendarUnitDay|NSCalendarUnitHour|NSCalendarUnitMinute fromDate:self.datePicker.date];
    comps.second = 0;
    item.targetDate = [calendar dateFromComponents:comps];
    item.title = self.scheduleTitleField.text.length > 0 ? self.scheduleTitleField.text : PianoLoc(@"عملية جديدة", @"New Task");
    item.enabled = YES;
    item.repeatWeekly = self.repeatSwitch.isOn;
    item.linkedLocationIndex = linkedLocIndex;
    item.mediaPath = @"";
    if (self.isEditingSchedule && self.editingIndex >= 0 && self.editingIndex < PianoManager.shared.schedules.count) {
        PianoManager.shared.schedules[self.editingIndex] = item;
    } else {
        [PianoManager.shared.schedules addObject:item];
    }
    [PianoManager.shared saveSchedules];
    [self.scheduleTable reloadData];
    [self hideScheduleEditor];
    [self updateAttendanceCountdown];
}

- (void)updateAttendanceCountdown {
    NSDate *now = [NSDate date];
    NSDate *closestDate = nil;
    
    for (PianoScheduleItem *item in PianoManager.shared.schedules) {
        if (!item.enabled) continue;
        NSDate *itemNextDate = item.targetDate;
        if (item.repeatWeekly) {
            while ([itemNextDate timeIntervalSinceDate:now] < -60) {
                itemNextDate = [itemNextDate dateByAddingTimeInterval:604800];
            }
        } else {
            if ([itemNextDate timeIntervalSinceDate:now] < -60) continue;
        }
        if (!closestDate || [itemNextDate timeIntervalSinceDate:closestDate] < 0) {
            closestDate = itemNextDate;
        }
    }
    
    if (closestDate) {
        NSTimeInterval diff = [closestDate timeIntervalSinceDate:now];
        if (diff < 0) diff = 0;
        int d = (int)(diff / 86400);
        int h = (int)((diff - (d * 86400)) / 3600);
        int m = (int)((diff - (d * 86400) - (h * 3600)) / 60);
        int s = (int)diff % 60;
        if (d > 0) {
            [self.btnTimerAlert setTitle:[NSString stringWithFormat:@"%d\n%02d:%02d:%02d", d, h, m, s] forState:UIControlStateNormal];
        } else {
            [self.btnTimerAlert setTitle:[NSString stringWithFormat:@"%02d:%02d:%02d", h, m, s] forState:UIControlStateNormal];
        }
    } else {
        [self.btnTimerAlert setTitle:@"00:00" forState:UIControlStateNormal];
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { 
    if (tableView == self.scheduleTable) return PianoManager.shared.schedules.count;
    if (tableView == self.savedLocationsTable) return PianoManager.shared.savedLocations.count;
    if (tableView == self.resultsTable) return self.searchResults.count;
    if (tableView == self.btScannerTable) return self.scannedDevices.count;
    return 0;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (tableView == self.btScannerTable) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"BTCell"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"BTCell"];
            cell.backgroundColor = [UIColor clearColor];
            cell.textLabel.textColor = COL_TEXT;
            cell.textLabel.font = [UIFont boldSystemFontOfSize:15];
            cell.detailTextLabel.textColor = COL_ACCENT;
        }
        NSDictionary *d = self.scannedDevices[indexPath.row];
        CBPeripheral *p = d[@"peripheral"];
        
        NSString *activeID = PianoManager.shared.activeBleProfileID.length ? PianoManager.shared.activeBleProfileID : PianoManager.shared.spoofBeaconUUID;
        if (PianoManager.shared.isBluetoothSpoofEnabled && [activeID isEqualToString:p.identifier.UUIDString]) {
            cell.backgroundColor = [[UIColor systemGreenColor] colorWithAlphaComponent:0.2];
        } else {
            cell.backgroundColor = [UIColor clearColor];
        }
        
        cell.textLabel.text = (p.name && p.name.length > 0) ? p.name : PianoLoc(@"غير معروف", @"Unknown");
        NSDictionary *adv = d[@"advertisementData"];
        NSArray *services = adv[CBAdvertisementDataServiceUUIDsKey];
        cell.detailTextLabel.text = [NSString stringWithFormat:@"RSSI: %@ | %@ | Services: %lu", d[@"rssi"], p.identifier.UUIDString, (unsigned long)services.count];
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"Cell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"Cell"];
        cell.backgroundColor = [UIColor clearColor];
        cell.textLabel.textColor = COL_TEXT;
        cell.detailTextLabel.textColor = COL_SUBTEXT;
    }
    
    cell.textLabel.numberOfLines = 0;
    cell.textLabel.lineBreakMode = NSLineBreakByWordWrapping;
    cell.textLabel.adjustsFontSizeToFitWidth = YES;
    cell.detailTextLabel.numberOfLines = 0;
    cell.detailTextLabel.lineBreakMode = NSLineBreakByWordWrapping;
    cell.detailTextLabel.adjustsFontSizeToFitWidth = YES;
    
    if (tableView == self.scheduleTable) {
        PianoScheduleItem *item = PianoManager.shared.schedules[indexPath.row];
        NSDateFormatter *fmt = [NSDateFormatter new];
        [fmt setDateFormat:@"yyyy/MM/dd HH:mm"];
        if (item.repeatWeekly) [fmt setDateFormat:@"EEEE HH:mm"];
        cell.textLabel.text = item.title;
        cell.detailTextLabel.text = [fmt stringFromDate:item.targetDate];
        cell.accessoryView = [[UISwitch alloc] initWithFrame:CGRectZero];
        [(UISwitch *)cell.accessoryView setOn:item.enabled];
        [(UISwitch *)cell.accessoryView setOnTintColor:COL_ACCENT];
        [(UISwitch *)cell.accessoryView addTarget:self action:@selector(scheduleSwitchChanged:) forControlEvents:UIControlEventValueChanged];
        [(UISwitch *)cell.accessoryView setTag:indexPath.row];
    } else if (tableView == self.savedLocationsTable) {
        NSDictionary *loc = PianoManager.shared.savedLocations[indexPath.row];
        cell.textLabel.text = loc[@"name"];
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%.4f, %.4f", [loc[@"lat"] doubleValue], [loc[@"lng"] doubleValue]];
        cell.accessoryView = nil;
    } else if (tableView == self.resultsTable) {
        MKMapItem *item = self.searchResults[indexPath.row];
        cell.textLabel.text = item.name;
        cell.detailTextLabel.text = item.placemark.title;
        cell.accessoryView = nil;
    }
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    
    if (tableView == self.btScannerTable) {
        NSDictionary *d = self.scannedDevices[indexPath.row];
        CBPeripheral *p = d[@"peripheral"];
        NSString *uuidStr = p.identifier.UUIDString;
        NSDictionary *profile = [PianoManager.shared profileFromPeripheral:p advertisementData:d[@"advertisementData"] RSSI:d[@"rssi"] connected:NO];
        
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:PianoLoc(@"حقن", @"Inject") message:[NSString stringWithFormat:@"%@\n%@", PianoLoc(@"تأكيد:", @"Confirm:"), p.name ?: uuidStr] preferredStyle:UIAlertControllerStyleAlert];
        
        [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"تفعيل دائم", @"Activate Permanent") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self saveAndInjectBluetoothProfile:profile closeScanner:YES];
        }]];
        
        [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"حفظ", @"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [PianoManager.shared saveBluetoothProfile:profile activate:NO];
            PianoShowGlobalToast(PianoLoc(@"تم الحفظ", @"Saved"));
        }]];
        
        NSString *activeID = PianoManager.shared.activeBleProfileID.length ? PianoManager.shared.activeBleProfileID : PianoManager.shared.spoofBeaconUUID;
        if (PianoManager.shared.isBluetoothSpoofEnabled && [activeID isEqualToString:uuidStr]) {
            [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"إيقاف", @"Stop") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
                [PianoManager.shared disableBluetoothInjection];
                [self.btScannerTable reloadData];
            }]];
        }
        
        [ac addAction:[UIAlertAction actionWithTitle:PianoLoc(@"إلغاء", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
        
        if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad) {
            ac.popoverPresentationController.sourceView = self.view;
            ac.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width / 2.0, self.view.bounds.size.height / 2.0, 1.0, 1.0);
        }
        
        [self presentAlert:ac];
        return;
    }
    
    if (tableView == self.scheduleTable) {
        self.isEditingSchedule = YES;
        self.editingIndex = indexPath.row;
        PianoScheduleItem *item = PianoManager.shared.schedules[indexPath.row];
        self.datePicker.date = item.targetDate;
        self.scheduleTitleField.text = item.title;
        self.repeatSwitch.on = item.repeatWeekly;
        [self.locationPicker reloadAllComponents];
        if (item.linkedLocationIndex >= -1) [self.locationPicker selectRow:(item.linkedLocationIndex + 1) inComponent:0 animated:NO];
    } else if (tableView == self.savedLocationsTable) {
        NSDictionary *loc = PianoManager.shared.savedLocations[indexPath.row];
        [self processCoordinateSelection:[loc[@"lat"] doubleValue] lng:[loc[@"lng"] doubleValue]];
    } else if (tableView == self.resultsTable) {
        MKMapItem *item = self.searchResults[indexPath.row];
        [self processCoordinateSelection:item.placemark.coordinate.latitude lng:item.placemark.coordinate.longitude];
    }
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (tableView == self.scheduleTable) {
        UIContextualAction *deleteAction = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:PianoLoc(@"حذف", @"Delete") handler:^(UIContextualAction *action, UIView *sourceView, void (^completionHandler)(BOOL)) {
            [PianoManager.shared.schedules removeObjectAtIndex:indexPath.row];
            [PianoManager.shared saveSchedules];
            [tableView deleteRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
            [self updateAttendanceCountdown];
            completionHandler(YES);
        }];
        return [UISwipeActionsConfiguration configurationWithActions:@[deleteAction]];
    } else if (tableView == self.savedLocationsTable) {
        UIContextualAction *deleteAction = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:PianoLoc(@"حذف", @"Delete") handler:^(UIContextualAction *action, UIView *sourceView, void (^completionHandler)(BOOL)) {
            [PianoManager.shared.savedLocations removeObjectAtIndex:indexPath.row];
            [NSUserDefaults.standardUserDefaults setObject:PianoManager.shared.savedLocations forKey:kPianoKeyLocations];
            [NSUserDefaults.standardUserDefaults synchronize];
            [tableView deleteRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
            completionHandler(YES);
        }];
        return [UISwipeActionsConfiguration configurationWithActions:@[deleteAction]];
    }
    return nil;
}
- (void)scheduleSwitchChanged:(UISwitch *)sender {
    NSInteger index = sender.tag;
    if (index >= 0 && index < PianoManager.shared.schedules.count) {
        PianoScheduleItem *item = PianoManager.shared.schedules[index];
        item.enabled = sender.isOn;
        [PianoManager.shared saveSchedules];
        [self updateAttendanceCountdown];
    }
}
- (NSInteger)numberOfComponentsInPickerView:(UIPickerView *)pickerView { return 1; }
- (NSInteger)pickerView:(UIPickerView *)pickerView numberOfRowsInComponent:(NSInteger)component { return PianoManager.shared.savedLocations.count + 1; }
- (NSString *)pickerView:(UIPickerView *)pickerView titleForRow:(NSInteger)row forComponent:(NSInteger)component {
    if (row == 0) return PianoLoc(@"بدون تعيين", @"None");
    return PianoManager.shared.savedLocations[row - 1][@"name"];
}
- (UIView *)pickerView:(UIPickerView *)pickerView viewForRow:(NSInteger)row forComponent:(NSInteger)component reusingView:(UIView *)view {
    UILabel* label = (UILabel*)view;
    if (!label) {
        label = [[UILabel alloc] init];
        label.font = [UIFont systemFontOfSize:16];
        label.textAlignment = NSTextAlignmentCenter;
        label.textColor = COL_TEXT;
    }
    if (row == 0) label.text = PianoLoc(@"بدون تعيين", @"None");
    else label.text = PianoManager.shared.savedLocations[row - 1][@"name"];
    return label;
}

@end

@interface PianoOverlayWindow : UIWindow @end
@implementation PianoOverlayWindow
- (void)sendEvent:(UIEvent *)event {
    if (event.type == UIEventTypeTouches) {
        for (UITouch *touch in event.allTouches) {
            if (touch.phase != UITouchPhaseEnded) continue;
            UIView *candidate = touch.view;
            while (candidate && candidate != self && ![candidate isKindOfClass:UIButton.class]) {
                candidate = candidate.superview;
            }
            if ([candidate isKindOfClass:UIButton.class]) {
                PianoButtonHaptic();
                break;
            }
        }
    }
    [super sendEvent:event];
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hitView = [super hitTest:point withEvent:event];
    if (hitView == self || hitView == self.rootViewController.view) return nil;
    return hitView;
}
@end

@interface PianoOverlayController : UIViewController
@property (nonatomic, strong) UIView *menuContainer;
@property (nonatomic, strong) PianoMenuVC *menuVC;
@property (nonatomic, strong) UIView *dimBackground;
@property (nonatomic, strong) UIButton *floatingButton;
- (void)showMenu;
- (void)hideMenu;
- (void)triggerHide:(id)sender;
- (void)toggleButtonVisibility:(UILongPressGestureRecognizer *)gesture;
@end

@implementation PianoOverlayController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];
    
    self.dimBackground = [[UIView alloc] initWithFrame:self.view.bounds];
    self.dimBackground.backgroundColor = [UIColor colorWithWhite:0 alpha:0.7];
    self.dimBackground.alpha = 0;
    self.dimBackground.hidden = YES;
    UITapGestureRecognizer *dimTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(triggerHide:)];
    [self.dimBackground addGestureRecognizer:dimTap];
    [self.view addSubview:self.dimBackground];
    
    self.menuContainer = [[UIView alloc] initWithFrame:self.view.bounds];
    self.menuContainer.hidden = YES;
    
    self.menuVC = [PianoMenuVC new];
    [self addChildViewController:self.menuVC];
    self.menuVC.view.frame = self.menuContainer.bounds;
    [self.menuContainer addSubview:self.menuVC.view];
    [self.menuVC didMoveToParentViewController:self];
    [self.view addSubview:self.menuContainer];
    
    self.floatingButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.floatingButton.frame = CGRectMake(20, 100, 60, 60);
    self.floatingButton.layer.cornerRadius = 30;
    self.floatingButton.layer.masksToBounds = YES;
    self.floatingButton.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.9];
    self.floatingButton.layer.shadowColor = [UIColor blackColor].CGColor;
    self.floatingButton.layer.shadowOffset = CGSizeMake(0, 4);
    self.floatingButton.layer.shadowRadius = 8;
    self.floatingButton.layer.shadowOpacity = 0.5;
    [self.floatingButton setImage:PianoStoreLogoImage() forState:UIControlStateNormal];
    [self.floatingButton addTarget:self action:@selector(showMenu) forControlEvents:UIControlEventTouchUpInside];
    
    UIPanGestureRecognizer *panGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    [self.floatingButton addGestureRecognizer:panGesture];

    UILongPressGestureRecognizer *longPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(toggleButtonVisibility:)];
    longPress.minimumPressDuration = 1.0;
    [self.floatingButton addGestureRecognizer:longPress];

    if ([NSUserDefaults.standardUserDefaults boolForKey:@"Piano_Hide_Button"]) {
        self.floatingButton.alpha = 0.05;
    }

    [self.view addSubview:self.floatingButton];
    [self.view bringSubviewToFront:self.floatingButton];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(triggerHide:) name:@"PIANOCloseMenuTapped" object:nil];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationUserDidTakeScreenshotNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification * _Nonnull note) {
        PianoScreenshotHaptic();
        if (!self.floatingButton.hidden && self.floatingButton.alpha > 0.1) {
            self.floatingButton.hidden = YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                self.floatingButton.hidden = NO;
            });
        }
    }];
}

- (void)toggleButtonVisibility:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) {
        PianoButtonHaptic();
        BOOL isHidden = self.floatingButton.alpha < 0.1;
        [UIView animateWithDuration:0.3 animations:^{
            self.floatingButton.alpha = isHidden ? 1.0 : 0.05;
        }];
        [NSUserDefaults.standardUserDefaults setBool:!isHidden forKey:@"Piano_Hide_Button"];
        [NSUserDefaults.standardUserDefaults synchronize];
    }
}

- (void)handlePan:(UIPanGestureRecognizer *)gesture {
    UIView *button = gesture.view;
    CGPoint translation = [gesture translationInView:button.superview];
    button.center = CGPointMake(button.center.x + translation.x, button.center.y + translation.y);
    [gesture setTranslation:CGPointZero inView:button.superview];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)showMenu {
    if (self.menuContainer.hidden) {
        [self.view.window makeKeyWindow];
        self.dimBackground.hidden = NO;
        self.menuContainer.hidden = NO;
        self.menuVC.mainContainerView.transform = CGAffineTransformMakeScale(0.85, 0.85);
        self.menuVC.mainContainerView.alpha = 0;
        [UIView animateWithDuration:0.4 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0.6 options:UIViewAnimationOptionCurveEaseOut animations:^{
            self.dimBackground.alpha = 1;
            self.menuVC.mainContainerView.transform = CGAffineTransformIdentity;
            self.menuVC.mainContainerView.alpha = 1;
        } completion:^(BOOL finished) {
            if (PianoManager.shared.isEnabled) { [self.menuVC startLogoGlow]; }
        }];
    }
}

- (void)hideMenu {
    if (!self.menuContainer.hidden) {
        [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
            self.dimBackground.alpha = 0;
            self.menuVC.mainContainerView.transform = CGAffineTransformMakeScale(0.85, 0.85);
            self.menuVC.mainContainerView.alpha = 0;
        } completion:^(BOOL finished) {
            self.menuContainer.hidden = YES;
            self.dimBackground.hidden = YES;
            self.menuVC.mainContainerView.transform = CGAffineTransformIdentity;
            [self.view.window resignKeyWindow];
        }];
    }
}

- (void)triggerHide:(id)sender {
    [self hideMenu];
}
@end

static PianoOverlayWindow *kOverlayWindow = nil;
static PianoOverlayController *gOverlayController = nil;

__attribute__((constructor))
static void init_tool() {
    pianoRetainer = [NSMutableSet new];
    struct rebinding r[] = {
        {"SecTrustEvaluate", (void *)piano_SecTrustEvaluate, (void**)&orig_SecTrustEvaluate},
        {"SecTrustEvaluateWithError", (void *)piano_SecTrustEvaluateWithError, (void**)&orig_SecTrustEvaluateWithError},
        {"MGCopyAnswer", (void *)piano_MGCopyAnswer, (void**)&orig_MGCopyAnswer},
        {"sysctlbyname", (void *)piano_sysctlbyname, (void**)&orig_sysctlbyname}
    };
    rebind_symbols(r, 4);
    
    // Load CoreBluetooth proactively if Info.plist declares Bluetooth usage (handles Flutter/RN lazy loading)
    if (PianoLoadBluetoothIfNeeded() || NSClassFromString(@"CBCentralManager") != nil) {
        Class centralCls = NSClassFromString(@"CBCentralManager");
        if (centralCls) {
            PianoSafeHookMethod(centralCls, @selector(initWithDelegate:queue:), (IMP)override_CBCentralManager_initWithDelegate_queue, (IMP*)&orig_CBCentralManager_initWithDelegate_queue);
            PianoSafeHookMethod(centralCls, @selector(initWithDelegate:queue:options:), (IMP)override_CBCentralManager_initWithDelegate_queue_options, (IMP*)&orig_CBCentralManager_initWithDelegate_queue_options);
            PianoSafeHookMethod(centralCls, @selector(setDelegate:), (IMP)override_CBCentralManager_setDelegate, (IMP*)&orig_CBCentralManager_setDelegate);
            PianoSafeHookMethod(centralCls, @selector(scanForPeripheralsWithServices:options:), (IMP)override_CBCentralManager_scanForPeripherals, (IMP*)&orig_CBCentralManager_scanForPeripherals);
            PianoSafeHookMethod(centralCls, @selector(stopScan), (IMP)override_CBCentralManager_stopScan, (IMP*)&orig_CBCentralManager_stopScan);
            PianoSafeHookMethod(centralCls, @selector(isScanning), (IMP)override_CBCentralManager_isScanning, (IMP*)&orig_CBCentralManager_isScanning);
            PianoSafeHookMethod(centralCls, @selector(connectPeripheral:options:), (IMP)override_CBCentralManager_connectPeripheral, (IMP*)&orig_CBCentralManager_connectPeripheral);
            PianoSafeHookMethod(centralCls, @selector(cancelPeripheralConnection:), (IMP)override_CBCentralManager_cancelPeripheralConnection, (IMP*)&orig_CBCentralManager_cancelPeripheralConnection);
            PianoSafeHookMethod(centralCls, @selector(retrievePeripheralsWithIdentifiers:), (IMP)override_CBCentralManager_retrievePeripherals, (IMP*)&orig_CBCentralManager_retrievePeripherals);
            PianoSafeHookMethod(centralCls, @selector(retrieveConnectedPeripheralsWithServices:), (IMP)override_CBCentralManager_retrieveConnected, (IMP*)&orig_CBCentralManager_retrieveConnected);
        }

        Class managerCls = NSClassFromString(@"CBManager");
        if (managerCls) {
            PianoSafeHookMethod(managerCls, @selector(state), (IMP)override_CBManager_state, (IMP*)&orig_CBManager_state);
            PianoSafeHookMethod(managerCls, @selector(authorization), (IMP)override_CBManager_instanceAuthorization, (IMP*)&orig_CBManager_instanceAuthorization);
            Method clsAuth = class_getClassMethod(managerCls, @selector(authorization));
            if (clsAuth) {
                orig_CBManager_classAuthorization = (CBManagerAuthorization (*)(Class, SEL))method_getImplementation(clsAuth);
                method_setImplementation(clsAuth, (IMP)override_CBManager_classAuthorization);
            }
        }

        Class peripheralCls = NSClassFromString(@"CBPeripheral");
        if (peripheralCls) {
            PianoSafeHookMethod(peripheralCls, @selector(identifier), (IMP)override_CBPeripheral_identifier, (IMP*)&orig_CBPeripheral_identifier);
            PianoSafeHookMethod(peripheralCls, @selector(name), (IMP)override_CBPeripheral_name, (IMP*)&orig_CBPeripheral_name);
            PianoSafeHookMethod(peripheralCls, @selector(state), (IMP)override_CBPeripheral_state, (IMP*)&orig_CBPeripheral_state);
        }
    }
    
    kPianoLocationSpoofSupported = PianoSafeHookMethod([CLLocation class], @selector(coordinate), (IMP)piano_coordinate, (IMP*)&orig_coordinate);
    kPianoLocationSpoofSupported = PianoSafeHookMethod([CLLocationManager class], @selector(setDelegate:), (IMP)override_CLLocationManager_setDelegate, &orig_CLLocationManager_setDelegate_imp) || kPianoLocationSpoofSupported;
    kPianoLocationSpoofSupported = PianoSafeHookMethod([CLLocationManager class], @selector(location), (IMP)override_CLLocationManager_location, &orig_CLLocationManager_location_imp) || kPianoLocationSpoofSupported;
    PianoSafeHookMethod([CLLocationManager class], @selector(startRangingBeaconsInRegion:), (IMP)override_CL_startRangingBeaconsInRegion, (IMP*)&orig_CL_startRangingBeaconsInRegion);
    PianoSafeHookMethod([CLLocationManager class], @selector(stopRangingBeaconsInRegion:), (IMP)override_CL_stopRangingBeaconsInRegion, (IMP*)&orig_CL_stopRangingBeaconsInRegion);
    PianoSafeHookMethod([CLLocationManager class], @selector(startRangingBeaconsSatisfyingConstraint:), (IMP)override_CL_startRangingSatisfyingConstraint, (IMP*)&orig_CL_startRangingSatisfyingConstraint);
    PianoSafeHookMethod([CLLocationManager class], @selector(stopRangingBeaconsSatisfyingConstraint:), (IMP)override_CL_stopRangingSatisfyingConstraint, (IMP*)&orig_CL_stopRangingSatisfyingConstraint);
    PianoSafeHookMethod([CLLocationManager class], @selector(startMonitoringForRegion:), (IMP)override_CL_startMonitoringForRegion, (IMP*)&orig_CL_startMonitoringForRegion);
    PianoSafeHookMethod([CLLocationManager class], @selector(requestStateForRegion:), (IMP)override_CL_requestStateForRegion, (IMP*)&orig_CL_requestStateForRegion);
    
    Class MKCLProvider = NSClassFromString(@"MKCoreLocationProvider");
    if (MKCLProvider) {
        kPianoLocationSpoofSupported = PianoSafeHookMethod(MKCLProvider, @selector(setDelegate:), (IMP)override_MKCoreLocationProvider_setDelegate, (IMP*)&orig_MKCoreLocationProvider_setDelegate) || kPianoLocationSpoofSupported;
        kPianoLocationSpoofSupported = PianoSafeHookMethod(MKCLProvider, @selector(lastLocation), (IMP)override_MKCoreLocationProvider_lastLocation, (IMP*)&orig_MKCoreLocationProvider_lastLocation) || kPianoLocationSpoofSupported;
    }
    Class GMSProvider = NSClassFromString(@"GMSMyLocationProvider");
    if (GMSProvider) {
        kPianoLocationSpoofSupported = PianoSafeHookMethod(GMSProvider, @selector(setDelegate:), (IMP)override_GMSMyLocationProvider_setDelegate, (IMP*)&orig_GMSMyLocationProvider_setDelegate) || kPianoLocationSpoofSupported;
        kPianoLocationSpoofSupported = PianoSafeHookMethod(GMSProvider, @selector(lastLocation), (IMP)override_GMSMyLocationProvider_lastLocation, (IMP*)&orig_GMSMyLocationProvider_lastLocation) || kPianoLocationSpoofSupported;
    }
    
    PianoSafeHookMethod([UIImagePickerController class], @selector(setDelegate:), (IMP)override_UIImagePickerController_setDelegate, &orig_UIImagePickerController_setDelegate_imp);
    kPianoUDIDSpoofSupported = PianoSafeHookMethod([UIDevice class], @selector(identifierForVendor), (IMP)piano_identifierForVendor, (IMP*)&orig_identifierForVendor) || orig_MGCopyAnswer != NULL;
    kPianoDeviceIDSpoofSupported = PianoSafeHookMethod([NSUserDefaults class], @selector(objectForKey:), (IMP)piano_NSUserDefaults_objectForKey, (IMP*)&orig_NSUserDefaults_objectForKey);
    
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [PianoManager shared];
        CGRect screenBounds = [UIScreen mainScreen].bounds;
        kOverlayWindow = [[PianoOverlayWindow alloc] initWithFrame:screenBounds];
        kOverlayWindow.windowLevel = 10000000.0;
        kOverlayWindow.backgroundColor = [UIColor clearColor];
        kOverlayWindow.hidden = NO;
        gOverlayController = [PianoOverlayController new];
        static char kPianoExternalWindowKey;
        objc_setAssociatedObject([UIApplication sharedApplication], &kPianoExternalWindowKey, kOverlayWindow, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        kOverlayWindow.rootViewController = gOverlayController;
        
        [[NSNotificationCenter defaultCenter] addObserverForName:UIWindowDidBecomeKeyNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification * _Nonnull note) {
            UIWindow *activeWindow = note.object;
            if (activeWindow && activeWindow != kOverlayWindow) {
                for (UIGestureRecognizer *g in activeWindow.gestureRecognizers) {
                    if ([g isKindOfClass:[UITapGestureRecognizer class]] && ((UITapGestureRecognizer*)g).numberOfTouchesRequired == 3 && ((UITapGestureRecognizer*)g).numberOfTapsRequired == 3) {
                        return;
                    }
                }
                UITapGestureRecognizer *tripleTap = [[UITapGestureRecognizer alloc] initWithTarget:gOverlayController action:@selector(showMenu)];
                tripleTap.numberOfTapsRequired = 3;
                tripleTap.numberOfTouchesRequired = 3;
                tripleTap.cancelsTouchesInView = NO;
                [activeWindow addGestureRecognizer:tripleTap];
            }
        }];
    });
}
