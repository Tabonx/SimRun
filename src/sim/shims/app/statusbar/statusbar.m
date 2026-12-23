// statusbar — see statusbar.h. SpringBoard draws the status bar over every app with SystemStatusUI's STUIStatusBar,
// following the style, visibility and orientation in the app's scene client settings. Here the same view sits in a
// CAContext of its own, which the render module shows above the scene: it is in no window the app could find.
#import "statusbar.h"
#import "app.h"
#include "scenes/scenes.h"
#include "settings/settings.h"
#import <UIKit/UIKit.h>
#import <objc/message.h>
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
- (void)setOrientation:(long long)orientation;
- (void)setStyle:(long long)style;
- (void)setStyle:(long long)style forPartWithIdentifier:(NSString *)part;
- (void)setAvoidanceFrame:(CGRect)frame;
- (void)updateWithData:(id)data;
- (id)initWithDate:(NSDate *)date;
- (void)setTimeEntry:(id)entry;
- (void)setShortTimeEntry:(id)entry;
- (void)setWifiEntry:(id)entry;
- (void)setCellularEntry:(id)entry;
- (void)setMainBatteryEntry:(id)entry;
+ (id)entryWithStringValue:(NSString *)value;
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
- (long long)interfaceOrientation;
@end

static CAContext *gContext;
static UIView *gScreen, *gBar;   // the screen in the app's orientation, and the bar across its top
static id gClientSettings;
static dispatch_source_t gClock;

NSDictionary<NSString *, NSArray<NSString *> *> *SRStatusBarValues(void) {
  return @{
    @"status-bar": @[ @"on", @"off" ],
    @"time": @[],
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

// ---------- what the bar shows
static long long Number(NSString *key, long long fallback) {
  return SRSetting(key) ? SRSetting(key).longLongValue : fallback;
}
static SRNetworkStatus Status(NSString *key, SRNetworkStatus fallback) {
  NSDictionary *statuses = @{ @"notSupported": @(SRNetworkUnavailable), @"failed": @(SRNetworkDisconnected),
                              @"searching": @(SRNetworkSearching), @"active": @(SRNetworkConnected) };
  return SRSetting(key) ? [statuses[SRSetting(key)] intValue] : fallback;
}

// A device without cellular service on Wi-Fi with a full battery: what a booted Simulator shows.
static id Data(void) {
  id data = [[NSClassFromString(@"STMutableStatusBarData") alloc] initWithDate:NSDate.date];
  if (SRSetting(@"time")) {
    id time = [NSClassFromString(@"STStatusBarDataStringEntry") entryWithStringValue:SRSetting(@"time")];
    [data setTimeEntry:time];
    [data setShortTimeEntry:time];
  }
  NSString *network = SRSetting(@"data-network") ?: @"wifi";
  if ([network isEqualToString:@"wifi"]) {
    [data setWifiEntry:[NSClassFromString(@"STStatusBarDataWifiEntry") entryWithType:0 status:Status(@"wifi-mode", SRNetworkConnected)
        lowDataMode:NO rawValue:0 displayValue:Number(@"wifi-bars", 3) displayRawValue:NO]];
  }
  NSDictionary *types = @{ @"3g": @4, @"4g": @5, @"lte": @6, @"lte-a": @8, @"lte+": @9, @"5g": @10, @"5g+": @11, @"5g-uwb": @12, @"5g-uc": @13 };
  if (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone || SRSetting(@"cellular-mode")) {
    [data setCellularEntry:[NSClassFromString(@"STStatusBarDataCellularEntry") entryWithType:[types[network] longLongValue]
        stringValue:SRSetting(@"operator-name") crossfadeStringValue:nil badgeStringValue:nil wifiCalling:NO callForwarding:NO
        showsSOSWhenDisabled:NO sosAvailable:NO isBootstrapCellular:NO status:Status(@"cellular-mode", SRNetworkDisconnected)
        lowDataMode:NO rawValue:0 displayValue:Number(@"cellular-bars", 4) displayRawValue:NO]];
  }
  NSDictionary *states = @{ @"discharging": @(SRBatteryDraining), @"charging": @(SRBatteryCharging), @"charged": @(SRBatteryCharged) };
  [data setMainBatteryEntry:[NSClassFromString(@"STStatusBarDataBatteryEntry") entryWithCapacity:Number(@"battery-level", 100)
      state:[states[SRSetting(@"battery-state") ?: @"discharging"] longLongValue] saverMode:NO prominentlyShowsDetailString:NO detailString:nil]];
  return data;
}

// ---------- drawing it
static void Update(void) {
  if (!gBar || !gClientSettings) {
    return;
  }
  CGSize portrait = UIScreen.mainScreen.fixedCoordinateSpace.bounds.size;
  UIInterfaceOrientation orientation = [gClientSettings interfaceOrientation] ?: UIInterfaceOrientationPortrait;
  BOOL landscape = UIInterfaceOrientationIsLandscape(orientation);
  CGFloat angle = orientation == UIInterfaceOrientationPortraitUpsideDown ? M_PI
      : orientation == UIInterfaceOrientationLandscapeRight ? M_PI_2 : orientation == UIInterfaceOrientationLandscapeLeft ? -M_PI_2 : 0;
  CGSize size = landscape ? CGSizeMake(portrait.height, portrait.width) : portrait;
  CGFloat height = [gBar.class intrinsicContentSizeForTargetScreen:UIScreen.mainScreen orientation:orientation onLockScreen:NO].height;
  BOOL hidden = [gClientSettings statusBarHidden] || height == 0 || [SRSetting(@"status-bar") isEqualToString:@"off"];
  [UIView performWithoutAnimation:^{
    gScreen.bounds = CGRectMake(0, 0, size.width, size.height);
    gScreen.center = CGPointMake(portrait.width / 2, portrait.height / 2);
    gScreen.transform = CGAffineTransformMakeRotation(angle);
    gBar.frame = CGRectMake(0, 0, size.width, height);
    gScreen.hidden = hidden;
    gBar.alpha = [gClientSettings respondsToSelector:@selector(statusBarAlpha)] ? [gClientSettings statusBarAlpha] : 1;
    [gBar setOrientation:orientation];
    [gBar setStyle:[gClientSettings statusBarModernStyle]];
    NSDictionary *parts = [gClientSettings respondsToSelector:@selector(statusBarPartStyles)] ? [gClientSettings statusBarPartStyles] : nil;
    [parts enumerateKeysAndObjectsUsingBlock:^(NSString *part, NSNumber *style, BOOL *stop) {
      [gBar setStyle:style.longLongValue forPartWithIdentifier:part];
    }];
    [gBar updateWithData:Data()];
    [gBar layoutIfNeeded];
  }];
}

static void Build(void) {
  Class c = NSClassFromString(@"STUIStatusBar");
  if (!c) {
    LOG("no STUIStatusBar in this runtime: no status bar");
    return;
  }
  CGSize portrait = UIScreen.mainScreen.fixedCoordinateSpace.bounds.size;
  // Traits reach views only in a window: the bar's text turns white through its dark style. This one belongs to no scene
  // and UIKit never shows it, so nothing in the app lists it.
  static UIWindow *root;
  root = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, portrait.width, portrait.height)];
  root.layer.hidden = NO;
  gScreen = [[UIView alloc] initWithFrame:root.bounds];
  gBar = [[c alloc] initWithStyle:0];
  [gBar setTargetScreen:UIScreen.mainScreen];
  [root addSubview:gScreen];
  [gScreen addSubview:gBar];
  gContext = [CAContext remoteContextWithOptions:@{}];
  gContext.layer = root.layer;
  Update();
  SRRenderSetOverlay(gContext.contextId);
  gClock = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
  double now = NSDate.date.timeIntervalSince1970;
  dispatch_source_set_timer(gClock, dispatch_walltime(NULL, (int64_t)((60 - fmod(now, 60)) * NSEC_PER_SEC)), 60 * NSEC_PER_SEC, 0);
  dispatch_source_set_event_handler(gClock, ^{
    Update();
  });
  dispatch_activate(gClock);
}

void SRStatusBarUpdate(void) {
  Update();
}

void SRStatusBarStart(void) {
  if (SRIsWatch()) {
    return;
  }
  SRScenesSetClientSettingsHandler(^(id settings) {
    static BOOL built;
    gClientSettings = settings;
    if (built) {
      Update();
      return;
    }
    built = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
      dlopen("/System/Library/PrivateFrameworks/SystemStatusUI.framework/SystemStatusUI", RTLD_NOW);
      LOG("SystemStatusUI loaded in %.0f ms", (CFAbsoluteTimeGetCurrent() - t) * 1000);
      dispatch_async(dispatch_get_main_queue(), ^{
        CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
        Build();
        LOG("built in %.0f ms", (CFAbsoluteTimeGetCurrent() - t) * 1000);
      });
    });
  });
}
