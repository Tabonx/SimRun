// look — in SpringBoard's process: the app's icon and the look of the Home Screen. lsd and PosterBoard would keep them for all
// profiles at once; here they are the app's own, its alternate icon and the settings home-…
#import "springboard.h"
#import "hook.h"
#include "settings/settings.h"

@interface NSObject (SRIcons)
+ (instancetype)sharedInstance;
+ (id)stateWithTintColorStyle:(id)color suggestedTintColor:(id)suggested tintSource:(id)source isHomeScreenDimmed:(BOOL)dimmed
                     iconSize:(NSString *)size iconStyle:(NSString *)style iconStyleVariant:(NSString *)variant
    lastUserSelectedVariantForStyleTypeOption:(id)last;
- (id)copyWithVariatedColor:(UIColor *)color NS_RETURNS_RETAINED;
- (instancetype)initWithStyle:(NSInteger)style;
- (void)_postersStyleStateDidChange;
- (void)wallpaperLegibilitySettingsDidChange:(id)provider forVariant:(NSInteger)variant;
- (id)applicationIconForBundleIdentifier:(NSString *)app;
- (UIView *)firstIconViewForIcon:(id)icon;
- (void)reloadIconImage;
- (NSString *)displayName;
- (id)generateImage;
@end

// ---------- the app's icon
static NSString *AlternateIcon(void) {   // system/icons.m writes it
  NSString *file = [NSHomeDirectory().stringByDeletingLastPathComponent stringByAppendingPathComponent:@"AlternateIcon"];
  return [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL];
}

// What Info.plist says about the icons for an iPad only. lsd serves devices of all kinds, and reads what is for an iPhone.
static NSDictionary *PadIcons(void) {
  if (UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPad) {
    return nil;
  }
  static NSDictionary *icons;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSString *app = [NSDictionary dictionaryWithContentsOfFile:@(getenv("SKYROOM_SHELL_APP") ?: "")][@"Path"];
    icons = [NSDictionary dictionaryWithContentsOfFile:[app stringByAppendingPathComponent:@"Info.plist"]][@"CFBundleIcons~ipad"];
  });
  return icons;
}

static void ChangeIcon(BOOL tell, SRSystemReply reply) {
  id icons = [[NSClassFromString(@"SBIconController") sharedInstance] valueForKeyPath:@"iconManager.iconModel"];
  id icon = [icons applicationIconForBundleIdentifier:SRShellAppID()];
  [icon reloadIconImage];
  if (!tell) {
    reply(nil, nil);
    return;
  }
  NSBundle *texts = [NSBundle bundleWithPath:[@(getenv("SIMULATOR_ROOT") ?: "") stringByAppendingString:@"/System/Library/CoreServices/CoreServicesUIAgent.app"]];
  NSString *changed = [texts localizedStringForKey:@"You have changed the icon for “%@”." value:nil table:nil];
  SRShellQuestion(@{ @"AlertHeader": [changed stringByReplacingOccurrencesOfString:@"%@" withString:[icon displayName]],
                     @"DefaultButtonTitle": [texts localizedStringForKey:@"OK" value:nil table:nil] }, reply);
}

static _Atomic int gDrawing;   // pictures of icons under way, on several threads

static void ServeIcon(void) {
  SRShellAround(@"LSApplicationRecord", @"alternateIconName", ^id(IMP original, SEL selector) {
    return ^id(id self) {
      return [[self valueForKey:@"bundleIdentifier"] isEqual:SRShellAppID()] ? AlternateIcon() : ((id (*)(id, SEL))original)(self, selector);
    };
  });
  SRShellAround(@"LSAltIconManager", @"alternateIconNameForIdentifier:error:", ^id(IMP original, SEL selector) {
    return ^id(id self, NSString *app, NSError **error) {
      return [app isEqual:SRShellAppID()] ? AlternateIcon() : ((id (*)(id, SEL, id, NSError **))original)(self, selector, app, error);
    };
  });
  SRShellAround(@"LSApplicationRecord", @"iconDictionary", ^id(IMP original, SEL selector) {
    return ^id(id self) {
      NSDictionary *icons = [[self valueForKey:@"bundleIdentifier"] isEqual:SRShellAppID()] ? PadIcons() : nil;
      NSDictionary *others = [icons[@"CFBundleAlternateIcons"] isKindOfClass:NSDictionary.class] ? icons[@"CFBundleAlternateIcons"] : nil;
      return others[AlternateIcon() ?: @""] ?: icons[@"CFBundlePrimaryIcon"] ?: ((id (*)(id, SEL))original)(self, selector);
    };
  });
  // iconservicesagent draws icons, of what lsd tells it.
  SRShellAround(@"ISConcreteIcon", @"generateImageWithDescriptor:", ^id(IMP original, SEL selector) {
    return ^id(id self, id descriptor) {
      gDrawing++;
      id drawn = nil;
      if ([self isKindOfClass:NSClassFromString(@"ISBundleIdentifierIcon")] && [[self valueForKey:@"bundleIdentifier"] isEqual:SRShellAppID()] && (AlternateIcon() || PadIcons())) {
        id request = [[NSClassFromString(@"ISGenerationRequest") alloc] init];
        [request setValue:self forKey:@"icon"];
        [request setValue:descriptor forKey:@"imageDescriptor"];
        drawn = [request generateImage];
      }
      drawn = drawn ?: ((id (*)(id, SEL, id))original)(self, selector, descriptor);
      gDrawing--;
      return drawn;
    };
  });
}

// ---------- the look of all icons
static id StyleState(void) {
  NSArray<NSString *> *look = [SRSetting(@"home-icons") componentsSeparatedByString:@"-"];
  NSString *style = @{ @"clear": @"clear", @"tinted": @"accent" }[look[0] ?: @""] ?: @"color";
  NSString *variant = !look ? @"light" : look.count > 1 ? look[1] : [look[0] isEqual:@"dark"] ? @"dark" : @"auto";
  UIColor *own = SRSettingColor(SRSetting(@"home-tint")), *suggested = UIColor.whiteColor;
  id tint = [[[NSClassFromString(@"PUIDiscreteGradientVariatedCustomStyle") alloc] init] copyWithVariatedColor:own ?: suggested];
  return [NSClassFromString(@"PBUIHomeVariantStyleState") stateWithTintColorStyle:[style isEqual:@"accent"] ? tint : nil suggestedTintColor:suggested
                                                                       tintSource:own ? @"custom" : @"wallpaperSuggestion"
                                                              isHomeScreenDimmed:look != nil iconSize:SRSetting(@"home-icon-size").uppercaseString ?: @"SMALL"
                                                                       iconStyle:style iconStyleVariant:variant lastUserSelectedVariantForStyleTypeOption:nil];
}

// ---------- the wallpaper
static UIImageView *gWallpaper;
static id gLegibility;   // whether what is written on it is dark

static id Legibility(UIView *view) {
  uint8_t pixel[4] = { 0 };
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef c = CGBitmapContextCreate(pixel, 1, 1, 8, 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
  CGColorSpaceRelease(space);
  CGContextScaleCTM(c, 1 / view.bounds.size.width, 1 / view.bounds.size.height);
  [view.layer renderInContext:c];
  CGContextRelease(c);
  BOOL bright = 0.299 * pixel[0] + 0.587 * pixel[1] + 0.114 * pixel[2] > 0.6 * 255;
  return [[NSClassFromString(@"_UILegibilitySettings") alloc] initWithStyle:bright ? 2 : 1];
}

static id WallpaperController(void) {
  UIApplication *app = UIApplication.sharedApplication;
  if ([app respondsToSelector:NSSelectorFromString(@"wallpaperControllerCoordinator")]) {
    return [[app valueForKeyPath:@"wallpaperControllerCoordinator.allWallpaperControllers"] firstObject];
  }
  return [NSClassFromString(@"SBWallpaperController") sharedInstance];
}

static void ApplyWallpaper(void) {
  NSString *value = SRSetting(@"home-wallpaper");
  id controller = WallpaperController();
  UIView *behind = [[controller valueForKey:@"wallpaperWindow"] rootViewController].view;
  [gWallpaper removeFromSuperview];
  gWallpaper = nil;
  gLegibility = nil;
  if (value) {
    gWallpaper = [[UIImageView alloc] initWithFrame:behind.bounds];
    gWallpaper.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    gWallpaper.contentMode = UIViewContentModeScaleAspectFill;
    gWallpaper.backgroundColor = SRSettingColor(value);
    gWallpaper.image = [UIImage imageWithContentsOfFile:value];
    [behind addSubview:gWallpaper];
    gLegibility = Legibility(gWallpaper);
  }
  id provider = [controller valueForKey:@"legibilityProvider"];
  for (id observer in [[provider valueForKey:@"observerLock_homeScreenObservers"] copy]) {
    if ([observer respondsToSelector:@selector(wallpaperLegibilitySettingsDidChange:forVariant:)]) {
      [observer wallpaperLegibilitySettingsDidChange:provider forVariant:1];
    }
  }
}

void SRLookChanged(NSDictionary<NSString *, NSString *> *settings) {
  if (settings[@"home-wallpaper"]) {
    ApplyWallpaper();
  }
  if (settings[@"home-icons"] || settings[@"home-tint"] || settings[@"home-icon-size"]) {
    [[UIApplication.sharedApplication valueForKeyPath:@"windowSceneManager.embeddedDisplayWindowScene.homeScreenController.iconStyleCoordinator"] _postersStyleStateDidChange];
  }
}

BOOL SRLookPending(void) {
  id icons = [[NSClassFromString(@"SBIconController") sharedInstance] valueForKey:@"iconManager"];
  id icon = [[icons valueForKey:@"iconModel"] applicationIconForBundleIdentifier:SRShellAppID()];
  BOOL gray = [[[icons firstIconViewForIcon:icon] valueForKeyPath:@"iconImageView.iconLayerView.iconContentType"] integerValue] == 1;
  return gray && gDrawing;   // iOS 26.5 leaves it gray for an app without an icon
}

// ---------- "Customise" in the menu of the Home Screen
static NSString *Hex(UIColor *color) {
  CGFloat r, g, b;
  [color getRed:&r green:&g blue:&b alpha:NULL];
  int (^byte)(CGFloat) = ^(CGFloat part) {
    return (int)lround(MIN(MAX(part, 0), 1) * 255);
  };
  return [NSString stringWithFormat:@"#%02X%02X%02X", byte(r), byte(g), byte(b)];
}

static void ServeCustomise(void) {
  NSString *panel = @"SBWallpaperIconStyleCoordinator";
  SRShellReplace(panel, @"setCurrentStyleConfiguration:", ^(id self, id chosen) {
    NSUInteger tone = MIN([[chosen valueForKey:@"styleVariant"] unsignedIntegerValue], 2);
    NSString *of = @{ @3: @"tinted", @4: @"clear" }[[chosen valueForKey:@"styleType"]];
    NSString *look = of ? [of stringByAppendingString:@[ @"", @"-dark", @"-light" ][tone]] : @[ @"dark-auto", @"dark", @"default" ][tone];
    BOOL own = [of isEqual:@"tinted"] && ![[chosen valueForKey:@"iconTintSource"] isEqual:@2];   // 2 is the wallpaper's
    SRShellAskApp(@"settings", @{ @"home-icons": look, @"home-tint": own ? Hex([chosen valueForKey:@"accentColor"]) : @"default" });
  });
  SRShellReplace(panel, @"setShouldUseLargeHomeScreenIcons:", ^(id self, BOOL large) {
    SRShellAskApp(@"settings", @{ @"home-icon-size": large ? @"large" : @"small" });
  });
}

void SRLookServe(void) {
  ServeIcon();
  ServeCustomise();
  SRSystemOn(@"icon", ^(NSDictionary *args, SRSystemReply reply) {
    ChangeIcon([args[@"tell"] boolValue], reply);
  });
  SRShellAround(@"PBUIPosterWallpaperRemoteViewController", @"legibilitySettingsForVariant:", ^id(IMP original, SEL selector) {
    return ^id(id self, NSInteger variant) {
      return gLegibility ?: ((id (*)(id, SEL, NSInteger))original)(self, selector, variant);
    };
  });
  SRShellReplace(@"SBWallpaperController", @"currentHomeVariantStyleState", ^id(id self) {
    return StyleState();
  });
}
