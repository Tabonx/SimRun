// builds.m — see builds.h.
#import "builds.h"
#import "running/running.h"
#import "hub/presentation.h"
#include "simrund_proto.h"

static const NSTimeInterval kLookEvery = 5, kKeptMissing = 30 * 24 * 3600;

static NSDate *Changed(NSString *path) {
  return [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileModificationDate;
}
NSString *SRDescribeDate(NSDate *date) {
  static NSDateFormatter *format;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    format = [NSDateFormatter new];
    format.dateStyle = NSDateFormatterMediumStyle;
    format.timeStyle = NSDateFormatterShortStyle;
    format.doesRelativeDateFormatting = YES;
    format.formattingContext = NSFormattingContextMiddleOfSentence;
  });
  return date ? [format stringFromDate:date] : @"";
}

@implementation SRBuild
+ (instancetype)buildAtPath:(NSString *)path {
  SRBuild *b = [SRBuild new];
  b->_path = path;
  b->_app = [SRAppInfo infoWithPath:path];
  b->_identifier = [SREnvironment containerIdentifierForExecutable:b->_app.executablePath];
  NSString *folder = path.stringByDeletingLastPathComponent;
  for (NSString *suffix in @[ @"-iphonesimulator", @"-watchsimulator", @"-iphoneos" ]) {
    if ([folder hasSuffix:suffix]) {
      b->_configuration = [folder.lastPathComponent substringToIndex:folder.lastPathComponent.length - suffix.length];
    }
  }
  NSDate *stub = Changed(b->_app.executablePath);   // with Xcode's debug dylib it stays when the code changes
  b->_built = [Changed([b->_app.executablePath stringByAppendingString:@".debug.dylib"]) laterDate:stub] ?: stub;
  b->_tree = SRWorkTreeOf(path);
  b->_place = b->_tree ? SRRunPlace(b->_tree, @[]) : SRShortFolder(folder);
  b->_checkoutKey = [NSString stringWithFormat:@"%@\n%@", b->_place, b->_tree[@"root"] ?: folder];
  return b;
}
+ (void)name:(NSArray<SRBuild *> *)builds {
  NSDictionary *names = SRCheckoutNames([NSSet setWithArray:[builds valueForKey:@"checkoutKey"]]);
  for (SRBuild *b in builds) {
    b.place = names[b.checkoutKey];
  }
}
- (NSString *)name {
  return _app.name;
}
- (BOOL)isEqual:(SRBuild *)other {
  return [other isKindOfClass:SRBuild.class] && [_path isEqual:other.path] && (_built == other.built || [_built isEqual:other.built]) && [_checkoutKey isEqual:other.checkoutKey];
}
- (NSUInteger)hash {
  return _path.hash;
}
@end

@implementation SRApp
- (instancetype)initWithBuilds:(NSArray<SRBuild *> *)builds {
  if ((self = [super init])) {
    _builds = [builds sortedArrayUsingDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"built" ascending:NO] ]];
    _identifier = _builds.firstObject.identifier;
    _name = _builds.firstObject.name;
    [SRBuild name:_builds];
  }
  return self;
}
+ (instancetype)appNamed:(NSString *)name identifier:(NSString *)identifier {
  SRApp *a = [SRApp new];
  a->_name = name;
  a->_identifier = identifier;
  a->_builds = @[];
  return a;
}
- (BOOL)isEqual:(SRApp *)other {
  return [other isKindOfClass:SRApp.class] && [_builds isEqual:other.builds];
}
- (NSUInteger)hash {
  return _identifier.hash;
}
@end

// ---------------------------------------------------------------- what ran
// Not one inside another app, which runs along with that, nor what runs an app's tests.
static BOOL IsApp(NSString *path, NSString *identifier) {
  return [path.pathExtension isEqual:@"app"] && ![path containsString:@".app/"] && identifier.length && ![identifier hasSuffix:@".xctrunner"];
}
void SRNoteBuild(NSDictionary *run) {
  NSString *app = run[@"app"], *identifier = [run[@"bundleID"] stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
  if (!IsApp(app, identifier)) {
    return;
  }
  NSFileManager *fm = NSFileManager.defaultManager;
  char dir[1024];
  simrund_builds_dir(dir, sizeof dir);
  NSString *folder = @(dir), *file = [folder stringByAppendingPathComponent:[identifier stringByAppendingPathExtension:@"plist"]];
  [fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
  NSMutableDictionary<NSString *, NSDate *> *ran = [NSMutableDictionary dictionaryWithContentsOfFile:file] ?: [NSMutableDictionary dictionary];
  for (NSString *path in ran.allKeys) {
    if (-ran[path].timeIntervalSinceNow > kKeptMissing && ![fm fileExistsAtPath:path]) {
      ran[path] = nil;
    }
  }
  ran[app] = run[@"started"];
  [ran writeToFile:file atomically:YES];
}

// ---------------------------------------------------------------- all of them
static NSArray<NSString *> *XcodesBuilds(void) {
  NSString *data = [@(simrund_home()) stringByAppendingPathComponent:@"Library/Developer/Xcode/DerivedData"];
  NSFileManager *fm = NSFileManager.defaultManager;
  NSMutableArray *found = [NSMutableArray array];
  for (NSString *project in [fm contentsOfDirectoryAtPath:data error:nil]) {
    NSString *products = [data stringByAppendingFormat:@"/%@/Build/Products", project];
    for (NSString *folder in [fm contentsOfDirectoryAtPath:products error:nil]) {
      if (![folder hasSuffix:@"-iphonesimulator"] && ![folder hasSuffix:@"-watchsimulator"]) {
        continue;
      }
      for (NSString *name in [fm contentsOfDirectoryAtPath:[products stringByAppendingPathComponent:folder] error:nil]) {
        if ([name.pathExtension isEqual:@"app"]) {
          [found addObject:[NSString stringWithFormat:@"%@/%@/%@", products, folder, name]];
        }
      }
    }
  }
  return found;
}

@implementation SRApps {
  NSDate *_looked;
  BOOL _looking;
}
- (SRApp *)appWithIdentifier:(NSString *)identifier {
  for (SRApp *a in _all) {
    if ([a.identifier isEqual:identifier]) {
      return a;
    }
  }
  return nil;
}
static NSArray<SRApp *> *Read(NSSet<NSString *> *folders) {
  NSMutableDictionary<NSString *, NSDate *> *ran = [NSMutableDictionary dictionary];
  void (^add)(NSString *, NSDate *) = ^(NSString *path, NSDate *date) {
    ran[path] = [date laterDate:ran[path]] ?: date;
  };
  for (NSString *path in XcodesBuilds()) {
    add(path, NSDate.distantPast);
  }
  NSFileManager *fm = NSFileManager.defaultManager;
  for (NSString *runs in folders) {
    NSString *builds = [runs.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"builds"];
    for (NSString *name in [fm contentsOfDirectoryAtPath:builds error:nil]) {
      [[NSDictionary dictionaryWithContentsOfFile:[builds stringByAppendingPathComponent:name]] enumerateKeysAndObjectsUsingBlock:^(NSString *path, NSDate *date, BOOL *stop) {
        add(path, date);
      }];
    }
    for (NSString *name in [fm contentsOfDirectoryAtPath:runs error:nil]) {   // all that a server before protocol 3 leaves
      NSDictionary *run = [name.pathExtension isEqual:@"plist"] ? [NSDictionary dictionaryWithContentsOfFile:[runs stringByAppendingPathComponent:name]] : nil;
      if (run[@"app"] && run[@"started"]) {
        add(run[@"app"], run[@"started"]);
      }
    }
  }
  NSMutableDictionary<NSString *, NSMutableArray<SRBuild *> *> *apps = [NSMutableDictionary dictionary];
  NSMutableDictionary<NSString *, NSDate *> *used = [NSMutableDictionary dictionary];
  for (NSString *path in ran) {
    if ([SRAppInfo problemWithAppAtPath:path]) {
      continue;
    }
    SRBuild *b = [SRBuild buildAtPath:path];
    if (!IsApp(path, b.identifier)) {
      continue;
    }
    apps[b.identifier] = apps[b.identifier] ?: [NSMutableArray array];
    [apps[b.identifier] addObject:b];
    NSDate *last = [ran[path] laterDate:b.built] ?: ran[path];
    used[b.identifier] = [last laterDate:used[b.identifier]] ?: last;
  }
  NSMutableArray *all = [NSMutableArray array];
  for (NSString *identifier in [used keysSortedByValueUsingSelector:@selector(compare:)].reverseObjectEnumerator) {
    [all addObject:[[SRApp alloc] initWithBuilds:apps[identifier]]];
  }
  return all;
}
- (void)lookBeside:(NSSet<NSString *> *)runs {
  if (_looking || (_looked && -_looked.timeIntervalSinceNow < kLookEvery)) {
    return;
  }
  _looking = YES;
  dispatch_async(dispatch_get_global_queue(_all ? QOS_CLASS_UTILITY : QOS_CLASS_USER_INITIATED, 0), ^{
    NSArray<SRApp *> *all = Read(runs);
    BOOL noRuntime = !SREnvironment.runtimeRoot;
    dispatch_async(dispatch_get_main_queue(), ^{
      BOOL news = ![all isEqual:self->_all] || noRuntime != self->_noRuntime;
      self->_looking = NO;
      self->_looked = [NSDate date];
      self->_noRuntime = noRuntime;
      if (news) {
        self->_all = all;
        self.onChange();
      }
    });
  });
}
@end
