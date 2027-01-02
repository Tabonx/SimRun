#import "mac.h"
#include <pwd.h>

static const char *Home(void) {   // asked for before SRMacMoveHome() too, as libraries start
  static const char *home;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    home = getenv("CFFIXED_USER_HOME") ? strdup(getenv("CFFIXED_USER_HOME")) : NULL;
  });
  return home;
}

// CFPreferences without cfprefsd, which the sandbox denies, looks for Library/Preferences here and not in CFFIXED_USER_HOME.
static struct passwd *Moved(struct passwd *p) {
  if (p && Home() && p->pw_uid == getuid()) {
    p->pw_dir = (char *)Home();
  }
  return p;
}
static struct passwd *ByID(uid_t user) {
  return Moved(getpwuid(user));
}
static struct passwd *ByName(const char *name) {
  return Moved(getpwnam(name));
}
static int ByIDInto(uid_t user, struct passwd *p, char *buffer, size_t size, struct passwd **result) {
  int error = getpwuid_r(user, p, buffer, size, result);
  Moved(error ? NULL : *result);
  return error;
}
static int ByNameInto(const char *name, struct passwd *p, char *buffer, size_t size, struct passwd **result) {
  int error = getpwnam_r(name, p, buffer, size, result);
  Moved(error ? NULL : *result);
  return error;
}
SR_INTERPOSE(ByID, getpwuid)
SR_INTERPOSE(ByName, getpwnam)
SR_INTERPOSE(ByIDInto, getpwuid_r)
SR_INTERPOSE(ByNameInto, getpwnam_r)

// NSTemporaryDirectory() and the caches of Metal and others
static size_t Configured(int name, char *buffer, size_t size) {
  const char *folder = name == _CS_DARWIN_USER_TEMP_DIR ? "tmp" : name == _CS_DARWIN_USER_CACHE_DIR ? "Library/Caches" : NULL;
  return folder && Home() ? (size_t)snprintf(buffer, size, "%s/%s/", Home(), folder) + 1 : confstr(name, buffer, size);
}
SR_INTERPOSE(Configured, confstr)

// Without cfprefsd CoreFoundation writes a change to an existing file only some seconds later, and loses it if the app has ended
// by then. This does the work of its timer at once.
@interface NSObject (CFPDSource)
- (void)lockedSync:(void (^)(void))block;
- (id (^)(void))createDiskWrite NS_RETURNS_RETAINED;
- (void)finishedNonRequestWriteWithResult:(id)result;
@end
static dispatch_queue_t gWrites;
void SRMacWritePreferences(void) {
  if (gWrites) {
    dispatch_sync(gWrites, ^{});
  }
}
static void WriteAtOnce(void) {
  SEL selector = sel_registerName("setDirty:");
  Class sources = NSClassFromString(@"CFPDSource");
  gWrites = dispatch_queue_create("com.tabonx.skyroom.preferences", DISPATCH_QUEUE_SERIAL);
  atexit(SRMacWritePreferences);
  SRForward(sources, selector, original, void (*)(id, SEL, BOOL), ^(NSObject *source, BOOL dirty) {
    original(source, selector, dirty);
    if (dirty) {
      dispatch_async(gWrites, ^{
        __block id (^write)(void);
        [source lockedSync:^{
          write = [source createDiskWrite];
        }];
        if (write) {
          [source finishedNonRequestWriteWithResult:write()];
        }
      });
    }
  });
  if (!original) {
    SRMacEnd(@"its preferences can't be written on this version of macOS (no -[CFPDSource setDirty:])");
  }
}

void SRMacMoveHome(void) {
  if (!Home()) {
    SRMacEnd(@"it has no data folder");
  }
  WriteAtOnce();
  // else an app that crashed asks at its next start whether to reopen its windows, and waits for the answer
  NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
  NSMutableDictionary *arguments = [[defaults volatileDomainForName:NSArgumentDomain] mutableCopy];
  arguments[@"ApplePersistenceIgnoreState"] = @YES;
  // else AppKit asks before it closes an edited document, for the sandbox keeps the app from the service that stores its earlier versions.
  // Its OK stores NO, which a registered default would lose to
  NSString *silent = @"NSDocumentSuppressTempVersionStoreWarning";
  arguments[silent] = arguments[silent] ?: @YES;
  [defaults setVolatileDomain:arguments forName:NSArgumentDomain];
  SRReplace(NSFileManager.class, @selector(containerURLForSecurityApplicationGroupIdentifier:), ^NSURL *(NSFileManager *files, NSString *group) {
    NSString *path = [@(Home()) stringByAppendingPathComponent:[@"Library/Group Containers" stringByAppendingPathComponent:group]];
    [files createDirectoryAtPath:[path stringByAppendingPathComponent:@"Library/Application Support"] withIntermediateDirectories:YES attributes:nil error:NULL];
    return [NSURL fileURLWithPath:path isDirectory:YES];
  });
}
