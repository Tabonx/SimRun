// settings — see settings.h. SKYROOM_SETTINGS (skyroom run --set) has the ones to start with, one key=value per line;
// app.set() in a script (skyroom set) changes them later. Nothing is stored: each launch starts with the defaults.
#import "settings.h"
#import "app.h"
#import "language.h"
#import "timezone.h"
#include "scenes/scenes.h"
#include "springboard/springboard.h"
#include "statusbar/statusbar.h"
#import "system/system.h"
#include "protocol.h"
#import <ImageIO/ImageIO.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

@interface NSObject (SRSettings)
+ (id)shared;
- (id)initWithContentSizeCategory:(NSString *)category;
+ (void)overrideSystemWithPreference:(id)preference;
+ (void)resetSystemPreferenceOverride;
- (void)_hardwareKeyboardAvailabilityChanged;
@end

extern CFStringRef kAXSVoiceOverTouchEnabledNotification;
extern int _AXSVoiceOverTouchEnabled(void);

// How many times longer UIKit's and SwiftUI's animations take: 10 with the Simulator's Slow Animations.
extern float UIAnimationDragCoefficient(void) __attribute__((weak_import));
extern void _SetUIAnimationDragCoefficient(float times) __attribute__((weak_import));
extern void _ResetUIAnimationDragCoefficient(void) __attribute__((weak_import));

static NSMutableDictionary<NSString *, NSString *> *gSettings;
static BOOL gStarted;

NSString *SRSetting(NSString *key) {
  @synchronized (gSettings) {
    return gSettings[key];
  }
}
NSDictionary<NSString *, NSString *> *SRSettings(void) {
  @synchronized (gSettings) {
    return [gSettings copy];
  }
}

// What apps ask for whether VoiceOver runs. The Simulator has none.
static int my_AXSVoiceOverTouchEnabled(void) {
  NSString *set = SRSetting(@"voiceover");
  return set ? [set isEqualToString:@"on"] : _AXSVoiceOverTouchEnabled();
}
__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *n, *o;
} interposers[] = {
  { (const void *)my_AXSVoiceOverTouchEnabled, (const void *)_AXSVoiceOverTouchEnabled },
};

// ---------- the keys and their values
static NSDictionary<NSString *, NSString *> *TextSizes(void) {   // simctl's names, and SwiftUI's for the accessibility sizes
  return @{
    @"extra-small": UIContentSizeCategoryExtraSmall,
    @"small": UIContentSizeCategorySmall,
    @"medium": UIContentSizeCategoryMedium,
    @"large": UIContentSizeCategoryLarge,
    @"extra-large": UIContentSizeCategoryExtraLarge,
    @"extra-extra-large": UIContentSizeCategoryExtraExtraLarge,
    @"extra-extra-extra-large": UIContentSizeCategoryExtraExtraExtraLarge,
    @"accessibility-medium": UIContentSizeCategoryAccessibilityMedium,
    @"accessibility-large": UIContentSizeCategoryAccessibilityLarge,
    @"accessibility-extra-large": UIContentSizeCategoryAccessibilityExtraLarge,
    @"accessibility-extra-extra-large": UIContentSizeCategoryAccessibilityExtraExtraLarge,
    @"accessibility-extra-extra-extra-large": UIContentSizeCategoryAccessibilityExtraExtraExtraLarge,
    @"accessibility1": UIContentSizeCategoryAccessibilityMedium,
    @"accessibility2": UIContentSizeCategoryAccessibilityLarge,
    @"accessibility3": UIContentSizeCategoryAccessibilityExtraLarge,
    @"accessibility4": UIContentSizeCategoryAccessibilityExtraExtraLarge,
    @"accessibility5": UIContentSizeCategoryAccessibilityExtraExtraExtraLarge,
  };
}

// The switches libAccessibility has a per-process override for (Xcode's Environment Overrides), and its properties.
static NSDictionary<NSString *, NSString *> *Switches(void) {
  return @{
    @"increase-contrast": @"increaseContrast",
    @"reduce-motion": @"reduceMotion",
    @"reduce-transparency": @"reduceTransparency",
    @"bold-text": @"boldText",
    @"button-shapes": @"buttonShapes",
    @"on-off-labels": @"onOffLabels",
    @"differentiate-without-color": @"differentiateWithoutColor",
  };
}

static NSDictionary<NSString *, NSArray<NSString *> *> *Values(void) {
  static NSDictionary *values;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSMutableDictionary *v = [SRStatusBarValues() mutableCopy];
    v[@"appearance"] = @[ @"light", @"dark" ];
    v[@"text-size"] = [TextSizes().allKeys sortedArrayUsingSelector:@selector(compare:)];
    v[@"locale"] = @[ @"a locale (ar_EG)" ];
    v[@"time-zone"] = @[ @"a time zone (Europe/Prague)" ];
    v[@"layout-direction"] = @[ @"ltr", @"rtl" ];
    v[@"keyboard"] = @[ @"hardware", @"software" ];
    v[@"animations"] = @[ @"a speed from 0.05 to 20 (0.1 is ten times slower)", @"instant" ];
    v[@"springboard"] = v[@"voiceover"] = @[ @"on", @"off" ];
    v[@"orientation"] = @[ @"portrait", @"portrait-upside-down", @"landscape-left", @"landscape-right" ];
    if (SRScenesInnerSize().width) {
      v[@"posture"] = @[ @"closed", @"partially-open", @"open" ];
    }
    v[@"home-icons"] = @[ @"dark", @"dark-auto", @"clear", @"clear-light", @"clear-dark", @"tinted", @"tinted-light", @"tinted-dark" ];
    v[@"home-icon-size"] = @[ @"small", @"large" ];
    v[@"home-tint"] = @[ @"a color (#3478F6)" ];
    v[@"home-wallpaper"] = @[ @"a color (#3478F6)", @"the full path of a picture" ];
    for (NSString *key in Switches()) {
      v[key] = @[ @"on", @"off" ];
    }
    values = v;
  });
  return values;
}

// 0: `value` isn't one. Why `instant` is a speed, and why there is none beyond it: docs/fidelity.md#the-speed-of-animations
static double AnimationSpeed(NSString *value) {
  static const double kFastest = 20;
  if ([value isEqualToString:@"instant"]) {
    return kFastest;
  }
  NSScanner *scanner = [NSScanner scannerWithString:value];
  double speed;
  return [scanner scanDouble:&speed] && scanner.atEnd && speed >= 0.05 && speed <= kFastest ? speed : 0;
}

UIColor *SRSettingColor(NSString *value) {
  unsigned int r, g, b;
  int end = 0;
  if (value.length != 7 || sscanf(value.UTF8String, "#%2x%2x%2x%n", &r, &g, &b, &end) != 3 || end != 7) {
    return nil;
  }
  return [UIColor colorWithRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:1];
}

static BOOL IsPicture(NSString *path) {
  CGImageSourceRef file = path.absolutePath ? CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL) : NULL;
  BOOL is = file && CGImageSourceGetCount(file);
  if (file) {
    CFRelease(file);
  }
  return is;
}

static NSString *Problem(NSString *key, NSString *value) {
  NSArray<NSString *> *allowed = Values()[key];
  if (!allowed && [key isEqualToString:@"posture"]) {
    return @"only a phone that folds has a posture; run the app with -d \"iPhone Duo\"";
  }
  if (!allowed) {
    return [NSString stringWithFormat:@"no setting %@; there are %@", key,
            [[Values().allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "]];
  }
  if ([value isEqualToString:@"default"] || !allowed.count || [allowed containsObject:value]) {
    return nil;
  }
  if (([key isEqualToString:@"time"] && SRStatusBarTime(value)) || ([key isEqualToString:@"locale"] && SRLocaleExists(value))
      || ([key isEqualToString:@"time-zone"] && SRTimeZoneExists(value))) {
    return nil;
  }
  if ([key isEqualToString:@"animations"] && AnimationSpeed(value)) {
    return nil;
  }
  if (([key isEqualToString:@"home-tint"] && SRSettingColor(value)) || ([key isEqualToString:@"home-wallpaper"] && (SRSettingColor(value) || IsPicture(value) || SRProcessRole() == SRRoleSpringBoard))) {
    return nil;
  }
  int low, high;
  if (allowed.count == 1 && sscanf(allowed[0].UTF8String, "%d-%d", &low, &high) == 2) {
    NSScanner *scanner = [NSScanner scannerWithString:value];
    int n;
    if ([scanner scanInt:&n] && scanner.atEnd && n >= low && n <= high) {
      return nil;
    }
  }
  return [NSString stringWithFormat:@"%@ can't be %@; it is %@ or default", key, value, [allowed componentsJoinedByString:@", "]];
}

// ---------- applying them
// Whether this iOS does it.
static BOOL ApplyAnimations(NSString *value) {
  if (!_SetUIAnimationDragCoefficient || !_ResetUIAnimationDragCoefficient || !UIAnimationDragCoefficient) {
    return NO;
  }
  if ([value isEqualToString:@"default"]) {
    _ResetUIAnimationDragCoefficient();
    return YES;
  }
  float times = 1 / AnimationSpeed(value);
  _SetUIAnimationDragCoefficient(times);
  return UIAnimationDragCoefficient() == times;
}

static void ApplyTextSize(NSString *value) {
  Class c = NSClassFromString(@"UIContentSizeCategoryPreference");
  if (value) {
    [c overrideSystemWithPreference:[[c alloc] initWithContentSizeCategory:TextSizes()[value]]];
  } else {
    [c resetSystemPreferenceOverride];
  }
}

static void ApplySwitch(NSString *key, NSString *value) {
  id overrides = [NSClassFromString(@"AccessibilitySupportOverrides") shared];
  NSNumber *on = value ? @([value isEqualToString:@"on"]) : nil;
  if (gStarted) {
    [overrides setValue:on forKey:Switches()[key]];
    return;
  }
  // The setter waits for the main run loop: the app would start without the setting, and see it change.
  Ivar ivar = class_getInstanceVariable([overrides class], [@"_" stringByAppendingString:Switches()[key]].UTF8String);
  object_setIvarWithStrongDefault(overrides, ivar, on);
}

NSString *SRSettingsChange(NSDictionary<NSString *, NSString *> *changes) {
  for (NSString *key in changes) {
    NSString *problem = Problem(key, changes[key]);
    if (problem) {
      return problem;
    }
  }
  NSString *(^after)(NSString *) = ^(NSString *key) {
    return changes[key] ?: SRSetting(key) ?: @"default";
  };
  if ([after(@"springboard") isEqualToString:@"on"] && ![@[ @"closed", @"default" ] containsObject:after(@"posture")]) {
    return @"with springboard=on a phone that folds has to be closed: iOS's own screens are shown on its cover only";
  }
  if (changes[@"animations"] && !ApplyAnimations(changes[@"animations"])) {
    return @"this iOS has no speed of animations to set";
  }
  BOOL scene = NO, turned = NO;
  for (NSString *key in changes) {
    NSString *value = [changes[key] isEqualToString:@"default"] ? nil : changes[key];
    turned = turned || ([key isEqualToString:@"orientation"] && ![value ?: @"portrait" isEqualToString:SRSetting(key) ?: @"portrait"]);
    @synchronized (gSettings) {
      gSettings[key] = value;
    }
    if ([key isEqualToString:@"text-size"]) {
      ApplyTextSize(value);
    } else if (Switches()[key]) {
      ApplySwitch(key, value);
    } else if ([key isEqualToString:@"keyboard"] && gStarted) {
      [(id)UIDevice.currentDevice _hardwareKeyboardAvailabilityChanged];
    } else if ([key isEqualToString:@"voiceover"] && gStarted) {
      CFNotificationCenterPostNotification(CFNotificationCenterGetLocalCenter(), kAXSVoiceOverTouchEnabledNotification, NULL, NULL, true);
    } else if ([key isEqualToString:@"time-zone"]) {
      SRTimeZoneSet(value);
      if (gStarted) {
        SRTimeZoneTell();
      }
      SRStatusBarUpdate();
    } else if (SRStatusBarValues()[key]) {
      SRStatusBarUpdate();
    }
    scene = scene || [@[ @"appearance", @"increase-contrast", @"orientation", @"posture" ] containsObject:key];
  }
  if (gStarted) {
    SRConditionsTell(@"settings", gSettings);
  }
  if (scene) {
    SRScenesSettingsChanged(turned);
  }
  SRSpringBoardSettings(changes);
  if (gStarted && (changes[@"locale"] || changes[@"layout-direction"])) {
    SRLanguageRestart();
  }
  return nil;
}

void SRSettingsStart(void) {
  gSettings = [NSMutableDictionary dictionary];
  NSString *start = @(getenv("SKYROOM_SETTINGS") ?: "");
  NSMutableDictionary *changes = [NSMutableDictionary dictionary];
  for (NSString *line in [start componentsSeparatedByString:@"\n"]) {
    NSRange eq = [line rangeOfString:@"="];
    if (eq.location != NSNotFound) {
      changes[[line substringToIndex:eq.location]] = [line substringFromIndex:NSMaxRange(eq)];
    }
  }
  NSString *problem = SRSettingsChange(changes);
  if (problem) {
    fprintf(stderr, SR_LAST_WORDS "%s\n", problem.UTF8String);
    exit(2);
  }
  SRLanguageApply();
  gStarted = YES;
  SRConditionsTell(@"settings", gSettings);
}
