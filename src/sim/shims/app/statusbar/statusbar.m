// statusbar — see statusbar.h. SpringBoard draws the status bar over every app with SystemStatusUI's STUIStatusBar,
// following the style, visibility and orientation in the app's scene client settings. Here the same view sits in a
// CAContext of its own, which the render module shows above the scene: it is in no window the app could find.
#import "statusbar.h"
#import "app.h"
#include "scenes/scenes.h"
#include "settings/settings.h"
#import <UIKit/UIKit.h>
#include <dlfcn.h>

#define LOG(fmt, ...) fprintf(stderr, "[statusbar] " fmt "\n", ##__VA_ARGS__)

typedef enum { SRNetworkUnavailable, SRNetworkDisabled, SRNetworkDisconnected, SRNetworkSearching, SRNetworkWarning, SRNetworkConnected } SRNetworkStatus;
typedef enum { SRBatteryDraining, SRBatteryCharging, SRBatteryCharged } SRBatteryState;

@interface CAContext : NSObject
+ (instancetype)remoteContextWithOptions:(NSDictionary *)options;
@property (strong) CALayer *layer;
@property (readonly) uint32_t contextId;
@end

@interface NSObject (SRStatusBar)
- (id)initWithStyle:(long long)style;
- (void)setTargetScreen:(UIScreen *)screen;
- (UIScreen *)targetScreen;
- (void)setOrientation:(long long)orientation;
- (void)setPreferredAxis:(UIAxis)axis;   // iOS 27.3
- (long long)statusBarAxis;               // 1: vertical
- (void)setStyle:(long long)style;
- (void)setStyle:(long long)style forPartWithIdentifier:(NSString *)part;
- (void)updateWithData:(id)data;
- (id)initWithDate:(NSDate *)date;
- (void)setDateEntry:(id)entry;
+ (NSDateFormatter *)timeFormatter;
+ (NSDateFormatter *)shortTimeFormatter;
+ (id)entryWithStringValue:(NSString *)value;
- (void)setWifiEntry:(id)entry;
- (void)setCellularEntry:(id)entry;
- (void)setMainBatteryEntry:(id)entry;
+ (id)entryWithType:(long long)type status:(long long)status lowDataMode:(BOOL)low rawValue:(long long)raw
       displayValue:(long long)bars displayRawValue:(BOOL)displayRaw;
+ (id)entryWithType:(long long)type stringValue:(NSString *)name crossfadeStringValue:(NSString *)crossfade
    badgeStringValue:(NSString *)badge wifiCalling:(BOOL)wifiCalling callForwarding:(BOOL)forwarding
    showsSOSWhenDisabled:(BOOL)showsSOS sosAvailable:(BOOL)sos isBootstrapCellular:(BOOL)bootstrap status:(long long)status
    lowDataMode:(BOOL)low rawValue:(long long)raw displayValue:(long long)bars displayRawValue:(BOOL)displayRaw;
+ (id)entryWithCapacity:(long long)percent state:(long long)state saverMode:(BOOL)saver
    prominentlyShowsDetailString:(BOOL)prominent detailString:(NSString *)detail;
+ (CGSize)intrinsicContentSizeForTargetScreen:(UIScreen *)screen orientation:(long long)orientation onLockScreen:(BOOL)locked;
- (BOOL)statusBarHidden;
- (long long)statusBarModernStyle;
- (NSDictionary *)statusBarPartStyles;
- (double)statusBarAlpha;
@end

static CAContext *gContext;
static UIWindow *gWindow;
static UIView *gBar;
static id gClientSettings;
static UIInterfaceOrientation gOrientation;
static dispatch_source_t gClock;
static BOOL gSettling;

NSDictionary<NSString *, NSArray<NSString *> *> *SRStatusBarValues(void) {
  return @{
    @"status-bar": @[ @"on", @"off" ],
    @"time": @[ @"H:MM" ],
    @"data-network": @[ @"hide", @"wifi", @"3g", @"4g", @"lte", @"lte-a", @"lte+", @"5g", @"5g+", @"5g-uwb", @"5g-uc" ],
    @"wifi-mode": @[ @"searching", @"failed", @"active" ],
    @"wifi-bars": @[ @"0-3" ],
    @"cellular-mode": @[ @"notSupported", @"searching", @"failed", @"active" ],
    @"cellular-bars": @[ @"0-4" ],
    @"operator-name": @[],
    @"battery-state": @[ @"charging", @"charged", @"discharging" ],
    @"battery-level": @[ @"0-100" ],
  };
}

NSDate *SRStatusBarTime(NSString *text) {
  int hour, minute, end = 0;
  if (sscanf(text.UTF8String ?: "", "%2d:%2d%n", &hour, &minute, &end) != 2 || (NSUInteger)end != text.length || hour > 23 || minute > 59) {
    return nil;
  }
  struct tm day;
  localtime_r(&(time_t){ time(NULL) }, &day);
  day.tm_hour = hour;
  day.tm_min = minute;
  day.tm_sec = 0;
  day.tm_isdst = -1;
  return [NSDate dateWithTimeIntervalSince1970:mktime(&day)];
}
// The app's own can differ: -AppleLocale and -AppleLanguages among its arguments.
static NSLocale *DeviceLocale(void) {
  id identifier = SRSetting(@"locale")
      ?: CFBridgingRelease(CFPreferencesCopyValue(CFSTR("AppleLocale"), kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
  return [NSLocale localeWithLocaleIdentifier:[identifier isKindOfClass:NSString.class] ? identifier : @"en_US"];
}
static id DateEntry(NSDate *date) {
  NSDateFormatter *format = [NSDateFormatter new];
  format.locale = DeviceLocale();
  [format setLocalizedDateFormatFromTemplate:@"EEEMMMd"];
  return [NSClassFromString(@"STStatusBarDataStringEntry") entryWithStringValue:[format stringFromDate:date]];
}

// ---------- what the bar shows
static long long Number(NSString *key, long long fallback) {
  return SRSetting(key) ? SRSetting(key).longLongValue : fallback;
}
static SRNetworkStatus Status(NSString *key, SRNetworkStatus fallback) {
  NSDictionary *statuses = @{ @"notSupported": @(SRNetworkUnavailable), @"failed": @(SRNetworkDisconnected),
                              @"searching": @(SRNetworkSearching), @"active": @(SRNetworkConnected) };
  return SRSetting(key) ? [statuses[SRSetting(key)] intValue] : fallback;
}

// A device without cellular service on Wi-Fi with a full battery: what a booted Simulator shows. An iPad has the date,
// and the battery's level in numbers.
static id Data(void) {
  NSDate *date = SRStatusBarTime(SRSetting(@"time")) ?: NSDate.date;
  BOOL pad = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad;
  Class status = NSClassFromString(@"STStatusBarData");
  [[status timeFormatter] setTimeZone:NSTimeZone.systemTimeZone];   // shared ones, which keep the zone of their first use
  [[status shortTimeFormatter] setTimeZone:NSTimeZone.systemTimeZone];
  id data = [[NSClassFromString(@"STMutableStatusBarData") alloc] initWithDate:date];
  [data setDateEntry:DateEntry(date)];
  NSString *network = SRSetting(@"data-network") ?: @"wifi";
  if ([network isEqualToString:@"wifi"]) {
    [data setWifiEntry:[NSClassFromString(@"STStatusBarDataWifiEntry") entryWithType:0 status:Status(@"wifi-mode", SRNetworkConnected)
        lowDataMode:NO rawValue:0 displayValue:Number(@"wifi-bars", 3) displayRawValue:NO]];
  }
  NSDictionary *types = @{ @"3g": @4, @"4g": @5, @"lte": @6, @"lte-a": @8, @"lte+": @9, @"5g": @10, @"5g+": @11, @"5g-uwb": @12, @"5g-uc": @13 };
  // As simctl does it: any cellular setting but the operator's name turns the service on.
  BOOL cellular = SRSetting(@"data-network") || SRSetting(@"cellular-mode") || SRSetting(@"cellular-bars");
  NSString *operator = [SRSetting(@"cellular-mode") isEqualToString:@"failed"] ? @"No Service"
      : cellular ? SRSetting(@"operator-name") ?: @"Carrier" : @"Network Provider";
  if (!pad || cellular) {
    [data setCellularEntry:[NSClassFromString(@"STStatusBarDataCellularEntry") entryWithType:[types[network] longLongValue]
        stringValue:operator crossfadeStringValue:nil badgeStringValue:nil wifiCalling:NO callForwarding:NO
        showsSOSWhenDisabled:NO sosAvailable:NO isBootstrapCellular:NO status:Status(@"cellular-mode", cellular ? SRNetworkConnected : SRNetworkDisabled)
        lowDataMode:NO rawValue:0 displayValue:Number(@"cellular-bars", 4) displayRawValue:NO]];
  }
  NSDictionary *states = @{ @"discharging": @(SRBatteryDraining), @"charging": @(SRBatteryCharging), @"charged": @(SRBatteryCharged) };
  // As simctl does it: a level alone is a charged battery's, and an overridden battery has no numbers.
  BOOL overridden = SRSetting(@"battery-state") || SRSetting(@"battery-level");
  NSString *state = SRSetting(@"battery-state") ?: overridden ? @"charged" : @"discharging";
  NSNumberFormatter *percent = [NSNumberFormatter new];
  percent.locale = DeviceLocale();
  percent.numberStyle = NSNumberFormatterPercentStyle;
  BOOL numbers = pad && !overridden;
  [data setMainBatteryEntry:[NSClassFromString(@"STStatusBarDataBatteryEntry") entryWithCapacity:Number(@"battery-level", 100)
      state:[states[state] longLongValue] saverMode:NO prominentlyShowsDetailString:numbers detailString:numbers ? [percent stringFromNumber:@1] : nil]];
  return data;
}

// ---------- drawing it
static Class BarClass(void) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    dlopen("/System/Library/PrivateFrameworks/SystemStatusUI.framework/SystemStatusUI", RTLD_NOW);
  });
  return NSClassFromString(@"STUIStatusBar");
}

CGFloat SRStatusBarHeight(long orientation) {
  Class c = BarClass() ?: NSClassFromString(@"_UIStatusBar");
  return [c intrinsicContentSizeForTargetScreen:SRScenesScreen() orientation:orientation onLockScreen:NO].height;
}

// A bar keeps the layout of its first screen.
static void MakeBar(UIScreen *screen) {
  [gBar removeFromSuperview];
  gBar = [[BarClass() alloc] initWithStyle:0];
  [gBar setTargetScreen:screen];
  NSString *language = [NSLocale canonicalLanguageIdentifierFromString:DeviceLocale().localeIdentifier];
  gBar.semanticContentAttribute = [NSLocale characterDirectionForLanguage:language] == NSLocaleLanguageDirectionRightToLeft
      ? UISemanticContentAttributeForceRightToLeft : UISemanticContentAttributeForceLeftToRight;
  [gWindow addSubview:gBar];
}

static void Update(void) {
  if (!gBar || !gClientSettings) {
    return;
  }
  UIScreen *screen = SRScenesScreen();
  if ([gBar targetScreen] != screen) {
    MakeBar(screen);
  }
  CGSize portrait = screen.fixedCoordinateSpace.bounds.size;
  CGSize size = UIInterfaceOrientationIsLandscape(gOrientation) ? CGSizeMake(portrait.height, portrait.width) : portrait;
  BOOL inner = screen != UIScreen.mainScreen;   // of a phone that folds: there is a bar in landscape too
  CGFloat height = SRStatusBarHeight(inner ? UIInterfaceOrientationPortrait : gOrientation);
  BOOL hidden = [gClientSettings statusBarHidden] || height == 0 || [SRSetting(@"status-bar") isEqualToString:@"off"];
  [UIView performWithoutAnimation:^{
    gWindow.frame = CGRectMake(0, 0, size.width, size.height);
    gBar.frame = CGRectMake(0, 0, size.width, height);
    gBar.hidden = hidden;
    gBar.alpha = [gClientSettings respondsToSelector:@selector(statusBarAlpha)] ? [gClientSettings statusBarAlpha] : 1;
    [gBar setOrientation:gOrientation];
    if ([gBar respondsToSelector:@selector(setPreferredAxis:)] && [gClientSettings respondsToSelector:@selector(statusBarAxis)]) {
      [gBar setPreferredAxis:[gClientSettings statusBarAxis] ? UIAxisVertical : UIAxisHorizontal];
    }
    [gBar setStyle:[gClientSettings statusBarModernStyle]];
    NSDictionary *parts = [gClientSettings respondsToSelector:@selector(statusBarPartStyles)] ? [gClientSettings statusBarPartStyles] : nil;
    [parts enumerateKeysAndObjectsUsingBlock:^(NSString *part, NSNumber *style, BOOL *stop) {
      [gBar setStyle:style.longLongValue forPartWithIdentifier:part];
    }];
    [gBar updateWithData:Data()];
    [gBar layoutIfNeeded];
  }];
}

// How bright it is behind it, the bar learns with the frame after the one that changed it. On a screen that stands
// still already there is none, so a dot nobody sees changes in each of the next two. The render server tells up to
// 100 ms later.
static void DrawAfter(uint64_t frame, int more) {
  static CALayer *dot;
  uint64_t (*count)(void) = SRFrameCountFunction();
  if (!more || !count) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      gSettling = NO;
    });
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 16 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    uint64_t now = count();
    if (now == frame) {
      DrawAfter(frame, more);
      return;
    }
    dot = dot ?: [CALayer layer];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    dot.frame = CGRectMake(0, 0, 1 / SRScenesScreen().scale, 1 / SRScenesScreen().scale);
    dot.backgroundColor = [UIColor colorWithWhite:0 alpha:0.001 * more].CGColor;
    [gWindow.layer addSublayer:dot];
    [CATransaction commit];
    DrawAfter(now, more - 1);
  });
}

static void Build(void) {
  Class c = BarClass();
  if (!c) {
    LOG("no STUIStatusBar in this runtime: no status bar");
    gSettling = NO;
    return;
  }
  // Traits reach views only in a window: the bar's text turns white through its dark style. This one belongs to no scene
  // and UIKit never shows it, so nothing in the app lists it.
  gWindow = [[UIWindow alloc] initWithFrame:SRScenesScreen().bounds];
  gWindow.layer.hidden = NO;
  MakeBar(SRScenesScreen());
  gContext = [CAContext remoteContextWithOptions:@{}];
  gContext.layer = gWindow.layer;
  Update();
  uint64_t (*count)(void) = SRFrameCountFunction();
  DrawAfter(count ? count() : 0, 2);
  SRRenderSetOverlay(gContext.contextId);
  gClock = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
  double now = NSDate.date.timeIntervalSince1970;
  dispatch_source_set_timer(gClock, dispatch_walltime(NULL, (int64_t)((60 - fmod(now, 60)) * NSEC_PER_SEC)), 60 * NSEC_PER_SEC, 0);
  dispatch_source_set_event_handler(gClock, ^{
    Update();
  });
  dispatch_activate(gClock);
}

BOOL SRStatusBarSettling(void) {
  return gSettling;
}

void SRStatusBarSettle(void) {
  if (gBar && !gSettling) {
    gSettling = YES;
    DrawAfter(UINT64_MAX, 2);
  }
}

void SRStatusBarUpdate(void) {
  Update();
}

void SRStatusBarStart(void) {
  SRScenesSetClientSettingsHandler(^(id settings, long orientation) {
    static BOOL built;
    gClientSettings = settings;
    gOrientation = orientation;
    if (built) {
      Update();
      return;
    }
    built = gSettling = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
      Build();
    });
  });
}
