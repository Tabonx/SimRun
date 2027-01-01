// appinfo.m — see appinfo.h.
#import "appinfo.h"
#import "appcopy.h"
#import "device/runtime.h"
#import "device/environment.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <Security/Security.h>
#include <mach-o/loader.h>
#include <mach-o/fat.h>
#include <dlfcn.h>

// IconServices (private): the icon pipeline SpringBoard itself renders home-screen icons with (macOS ships the same
// framework). It reads the bundle's icon (asset catalog incl. Icon Composer layer stacks, or CFBundleIconFiles PNGs) and
// applies the platform's recipe: for iOS a continuous-corner mask, Liquid Glass edge lighting, dark appearance.
@interface ISImageDescriptor : NSObject
- (instancetype)initWithSize:(CGSize)size scale:(double)scale;
@property unsigned long long platformStyle;   // the recipe: 1 iOS (full-bleed squircle), 3 macOS;
                                              // others this platform's (-[ISImageDescriptor platform])
@property long long appearance;               // 0 light, 1 dark
@end
@interface ISBundleIcon : NSObject
- (instancetype)initWithBundleURL:(NSURL *)url;
- (id)makeResourceProvider;                   // an ISResourceProvider; -placeholder: the bundle has no icon of its own
- (id)prepareImageForDescriptor:(ISImageDescriptor *)descriptor;   // renders synchronously (and caches)
- (CGImageRef)CGImageForDescriptor:(ISImageDescriptor *)descriptor; // cached image, or a "loading" placeholder
@end
@interface NSObject (ISResourceProvider)
- (BOOL)placeholder;
@end

// What the arm64 slice of a Mach-O says of itself; platform is 0 if there is none.
typedef struct {
  uint32_t platform;   // LC_BUILD_VERSION's
  uint32_t minos;      // xxxx.yy.zz nibbles
  BOOL encrypted;      // an App Store build
  BOOL restricted;     // has a __RESTRICT segment: dyld inserts no library
  BOOL arm64e;
} Code;
static Code CodeAt(NSString *path) {
  Code code = {0};
  NSData *d = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
  if (d.length < sizeof(struct mach_header_64)) {
    return code;
  }
  const uint8_t *p = d.bytes;
  size_t off = 0;
  uint32_t magic = *(const uint32_t *)p;
  if (magic == FAT_CIGAM || magic == FAT_MAGIC) {   // fat: find the arm64 slice
    const struct fat_header *fh = (const void *)p;
    uint32_t n = OSSwapBigToHostInt32(fh->nfat_arch);
    const struct fat_arch *fa = (const void *)(fh + 1);
    off = SIZE_MAX;
    for (uint32_t i = 0; i < n && (const uint8_t *)(fa + i + 1) <= p + d.length; i++) {
      if ((cpu_type_t)OSSwapBigToHostInt32(fa[i].cputype) == CPU_TYPE_ARM64) {
        off = OSSwapBigToHostInt32(fa[i].offset);
      }
    }
    if (off == SIZE_MAX || off + sizeof(struct mach_header_64) > d.length) {
      return code;
    }
  }
  const struct mach_header_64 *mh = (const void *)(p + off);
  if (mh->magic != MH_MAGIC_64 || mh->cputype != CPU_TYPE_ARM64) {
    return code;
  }
  code.arm64e = (mh->cpusubtype & ~CPU_SUBTYPE_MASK) == CPU_SUBTYPE_ARM64E;
  const uint8_t *lc = (const uint8_t *)(mh + 1), *end = p + d.length;
  for (uint32_t i = 0; i < mh->ncmds && lc + sizeof(struct load_command) <= end; i++) {
    const struct load_command *c = (const void *)lc;
    if (c->cmd == LC_BUILD_VERSION && !code.platform) {
      code.minos = ((const struct build_version_command *)c)->minos;
      code.platform = ((const struct build_version_command *)c)->platform;
    }
    if ((c->cmd == LC_VERSION_MIN_IPHONEOS || c->cmd == LC_VERSION_MIN_MACOSX) && !code.platform) {   // old binaries; sim vs device unknown
      code.minos = ((const struct version_min_command *)c)->version;
      code.platform = c->cmd == LC_VERSION_MIN_MACOSX ? PLATFORM_MACOS : PLATFORM_IOSSIMULATOR;
    }
    if (c->cmd == LC_ENCRYPTION_INFO_64 && lc + sizeof(struct encryption_info_command_64) <= end) {
      code.encrypted = ((const struct encryption_info_command_64 *)c)->cryptid != 0;
    }
    if (c->cmd == LC_SEGMENT_64 && lc + sizeof(struct segment_command_64) <= end) {
      code.restricted |= !strncmp(((const struct segment_command_64 *)c)->segname, "__RESTRICT", 16);
    }
    if (!c->cmdsize) {
      break;
    }
    lc += c->cmdsize;
  }
  return code;
}
static NSString *Version(uint32_t v) {
  return (v & 0xff) ? [NSString stringWithFormat:@"%u.%u.%u", v >> 16, (v >> 8) & 0xff, v & 0xff]
                    : [NSString stringWithFormat:@"%u.%u", v >> 16, (v >> 8) & 0xff];
}

// Signed with a certificate but without the seal of its resources, as Xcode leaves the runner of UI tests when it builds
// with signing off. macOS holds the process of such an app before its first instruction.
static BOOL IsUnsealed(NSString *app) {
  if ([NSFileManager.defaultManager fileExistsAtPath:[app stringByAppendingPathComponent:@"_CodeSignature/CodeResources"]]) {
    return NO;
  }
  SecStaticCodeRef code = NULL;
  CFDictionaryRef info = NULL;
  if (SecStaticCodeCreateWithPath((__bridge CFURLRef)[NSURL fileURLWithPath:app], kSecCSDefaultFlags, &code) == errSecSuccess) {
    SecCodeCopySigningInformation(code, kSecCSSigningInformation, &info);
    CFRelease(code);
  }
  NSDictionary *signature = CFBridgingRelease(info);
  return [signature[(__bridge id)kSecCodeInfoCertificates] count] > 0;
}

static BOOL IsMacBundle(NSString *app) {
  return [SRInfoPlistOf(app) hasSuffix:@"/Contents/Info.plist"] && [NSFileManager.defaultManager fileExistsAtPath:SRInfoPlistOf(app)];
}
static BOOL Lists(NSDictionary *info, NSString *key, NSString *value) {
  return [info[key] isKindOfClass:NSArray.class] && [info[key] containsObject:value];
}
NSString *SRMacVersion(void) {
  NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
  return Version((uint32_t)(v.majorVersion << 16 | v.minorVersion << 8 | v.patchVersion));
}

@implementation SRAppInfo

+ (NSString *)problemWithAppAtPath:(NSString *)path {
  if (![path.pathExtension isEqualToString:@"app"]) {
    return @"Not an app bundle.";
  }
  if (IsMacBundle(path)) {
    return [self problemWithMacAppAtPath:path] ?: @"This is a macOS app. SkyRoom runs those only from the command line, without a window: skyroom run --detach --headless <App.app>";
  }
  NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:SRInfoPlistOf(path)];
  if (!info) {
    return @"This doesn't look like an app: it has no Info.plist.";
  }
  if (Lists(info, @"SBAppTags", @"hidden") || [info[@"LSApplicationLaunchProhibited"] isEqual:@YES]) {
    return @"iOS doesn't show this app on the Home Screen, because it has no screen of its own. It's there only for its extensions or for other apps.";
  }
  if (Lists(info, @"UIRequiredDeviceCapabilities", @"DeviceSupportsGenerativeModelSystems")) {
    return @"This app needs Apple Intelligence, which SkyRoom doesn't have.";
  }
  NSString *exe = SRExecutableOf(path);
  if (!exe) {
    return @"Info.plist has no CFBundleExecutable.";
  }
  Code code = CodeAt(exe);
  switch (code.platform) {
    case PLATFORM_IOSSIMULATOR:
      return nil;
    case PLATFORM_IOS:   // SkyRoom runs a converted copy (devicebuild.h)
      return code.encrypted ? @"This is an encrypted App Store build. SkyRoom can run builds for iPhone/iPad devices from Xcode or for "
                               "development, ad hoc or enterprise distribution, not App Store ones." : nil;
    case PLATFORM_WATCHOS:
    case PLATFORM_WATCHOSSIMULATOR:
      return @"This is a watchOS app. SkyRoom runs iOS apps only.";
    case 0:
      return @"The executable has no arm64 slice (SkyRoom needs an arm64 iOS Simulator build).";
    default:
      return @"The executable isn't built for the iOS Simulator.";
  }
}

+ (NSString *)problemWithMacAppAtPath:(NSString *)path {
  NSString *exe = SRExecutableOf(path);
  if (!exe) {
    return @"Contents/Info.plist has no CFBundleExecutable.";
  }
  Code code = CodeAt(exe);
  if (!code.platform) {
    return @"The executable has no arm64 slice. SkyRoom needs a build for Apple silicon.";
  }
  if (code.platform == PLATFORM_MACCATALYST) {
    return @"This is a Mac Catalyst app, which SkyRoom doesn't run. Build it for the iOS Simulator.";
  }
  if (code.platform != PLATFORM_MACOS) {
    return @"The executable isn't built for macOS.";
  }
  if (code.restricted) {
    return @"The executable has a __RESTRICT segment, so macOS loads no library of SkyRoom's into it and nothing would hide its windows. "
            "Build it without -sectcreate __RESTRICT.";
  }
  if (code.arm64e) {
    return @"The executable is built for arm64e, which macOS runs only with Apple's signature, and SkyRoom runs a copy it signs itself. Build it for arm64.";
  }
  NSOperatingSystemVersion v = { code.minos >> 16, (code.minos >> 8) & 0xff, code.minos & 0xff };
  if (![NSProcessInfo.processInfo isOperatingSystemAtLeastVersion:v]) {
    return [NSString stringWithFormat:@"It requires macOS %@ or later, and this Mac has %@.", Version(code.minos), SRMacVersion()];
  }
  return nil;
}

+ (NSString *)minimumOSVersionOfExecutable:(NSString *)path {
  uint32_t v = CodeAt(path).minos;
  return v ? Version(v) : nil;
}
+ (BOOL)isMacExecutable:(NSString *)path {
  return CodeAt(path).platform == PLATFORM_MACOS;
}

+ (instancetype)infoWithPath:(NSString *)path {
  SRAppInfo *a = [SRAppInfo new];
  NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:SRInfoPlistOf(path)];
  a->_path = path;
  a->_mac = IsMacBundle(path);
  a->_name = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"] ?: path.lastPathComponent.stringByDeletingPathExtension;
  a->_bundleIdentifier = info[@"CFBundleIdentifier"] ?: @"";
  a->_executablePath = SRExecutableOf(path) ?: path;
  a->_runsAsCopy = a->_mac || CodeAt(a->_executablePath).platform == PLATFORM_IOS || IsUnsealed(path);
  a->_icon = [self iconForBundle:path];
  return a;
}

// The app icon as SpringBoard draws it, rendered by IconServices with the iOS recipe. An app without an icon gets iOS's
// placeholder (GenericAppIcon_iOS), not macOS's generic app icon. The image renders lazily, per appearance and pixel size.
+ (NSImage *)iconForBundle:(NSString *)path {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    dlopen("/System/Library/PrivateFrameworks/IconServices.framework/IconServices", RTLD_LAZY);
  });
  Class C = NSClassFromString(@"ISBundleIcon");
  if (!C || !NSClassFromString(@"ISImageDescriptor")) {
    return [NSWorkspace.sharedWorkspace iconForContentType:UTTypeApplicationBundle];
  }
  __block ISBundleIcon *icon;
  NSMutableDictionary<NSString *, id> *cache = [NSMutableDictionary dictionary];   // "appearance/pixels" -> CGImage
  return [NSImage imageWithSize:NSMakeSize(64, 64) flipped:NO drawingHandler:^BOOL(NSRect r) {
    BOOL dark = [[NSAppearance.currentDrawingAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]]
                 isEqualToString:NSAppearanceNameDarkAqua];
    CGFloat scale = MAX(1, CGContextConvertSizeToDeviceSpace(NSGraphicsContext.currentContext.CGContext, CGSizeMake(1, 1)).width);
    NSString *key = [NSString stringWithFormat:@"%d/%.0f", dark, r.size.width * scale];
    id img = cache[key];
    if (!img) {
      if (!icon) {   // not before it is drawn: asking registers the app with macOS, which then indexes it for Siri and Spotlight
        icon = [[C alloc] initWithBundleURL:[NSURL fileURLWithPath:path]];
        NSURL *generic;
        if ([icon.makeResourceProvider placeholder] && (generic = [self genericIconBundle])) {
          icon = [[C alloc] initWithBundleURL:generic];
        }
      }
      ISImageDescriptor *d = [[NSClassFromString(@"ISImageDescriptor") alloc] initWithSize:r.size scale:scale];
      d.platformStyle = 1;
      d.appearance = dark;
      [icon prepareImageForDescriptor:d];
      img = (__bridge id)[icon CGImageForDescriptor:d];
      if (!img) {
        return NO;
      }
      cache[key] = img;
    }
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    CGContextDrawImage(ctx, NSRectToCGRect(r), (__bridge CGImageRef)img);
    return YES;
  }];
}

// A stand-in app bundle whose icon is iOS's placeholder: the runtime's IconsetResources catalog has GenericAppIcon_iOS
// (light/dark/tinted), and IconServices renders it like any app icon. Only .app bundles get the app treatment (dark
// variant), and UIDeviceFamily makes it an iOS app. Nil without an iOS runtime.
+ (NSURL *)genericIconBundle {
  static NSURL *url;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSString *car = [SREnvironment.runtimeRoot stringByAppendingPathComponent:@"System/Library/CoreServices/IconsetResources.bundle/Assets.car"];
    if (!car || ![NSFileManager.defaultManager fileExistsAtPath:car]) {
      return;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    NSString *dir = [caches stringByAppendingFormat:@"/%@/GenericAppIcon.app", SRAppID()];
    NSString *link = [dir stringByAppendingPathComponent:@"Assets.car"];
    if (![[fm destinationOfSymbolicLinkAtPath:link error:nil] isEqualToString:car]) {
      [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
      [fm removeItemAtPath:link error:nil];
      if (![fm createSymbolicLinkAtPath:link withDestinationPath:car error:nil]) {
        return;
      }
    }
    NSDictionary *info = @{ @"CFBundleIcons": @{ @"CFBundlePrimaryIcon": @{ @"CFBundleIconName": @"GenericAppIcon_iOS" } }, @"UIDeviceFamily": @[ @1 ] };
    if (![info writeToFile:[dir stringByAppendingPathComponent:@"Info.plist"] atomically:YES]) {
      return;
    }
    url = [NSURL fileURLWithPath:dir isDirectory:YES];
  });
  return url;
}
@end
