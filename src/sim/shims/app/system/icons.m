// icons — UIApplication's alternate icons, which lsd would keep for all profiles at once. The app's SpringBoard shows the
// choice (springboard/look.m) and, with springboard=on, iOS's alert about it. And the quick actions of its icon, which the app
// would read back from SpringBoard.
#import <UIKit/UIKit.h>
#import "hook.h"
#import <objc/runtime.h>
#import "app.h"
#import "springboard/springboard.h"
#import "system/system.h"

static id SRAlternateIcons(void) {   // a dictionary by name, or an array of names
  NSDictionary *icons = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleIcons"];
  return [icons isKindOfClass:NSDictionary.class] ? icons[@"CFBundleAlternateIcons"] : nil;
}

static NSString *gName;   // as the app knows it: the new one once the user has answered the alert

static NSError *SRSetAlternateIcon(NSString *name) {
  id icons = SRAlternateIcons();
  if (name && ![icons isKindOfClass:NSDictionary.class] ? ![icons containsObject:name] : name && !icons[name]) {
    NSError *reason = [NSError errorWithDomain:@"LSApplicationWorkspaceErrorDomain" code:-105
                                      userInfo:@{ NSLocalizedDescriptionKey: @"iconName not found in CFBundleAlternateIcons entry" }];
    return [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError userInfo:@{ NSUnderlyingErrorKey: reason }];
  }
  NSError *error = nil;
  NSString *file = SRStateFile(@"AlternateIcon");
  if (name) {
    [name writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:&error];
  } else {
    [NSFileManager.defaultManager removeItemAtPath:file error:NULL];
  }
  return error;
}

static void SRChooseIcon(UIApplication *app, NSString *name, void (^completion)(NSError *)) {
  NSError *error = !SRAlternateIcons()                                ? [NSError errorWithDomain:NSCocoaErrorDomain code:NSFeatureUnsupportedError userInfo:nil]
                   : app.applicationState != UIApplicationStateActive ? [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil]
                                                                      : SRSetAlternateIcon(name);
  BOOL same = name == gName || [name isEqualToString:gName], tell = SRSpringBoardOn();
  void (^done)(void) = ^{
    if (!error) {
      gName = [name copy];
    }
    if (completion) {
      dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        completion(error);
      });
    }
  };
  if (error || same || !(tell || SRSpringBoardPID())) {
    done();
    return;
  }
  if (tell) {
    SRSpringBoardAsks(YES);
  }
  SRSpringBoardAsk(@"icon", @{ @"tell": @(tell) }, ^(id value, NSString *problem) {
    if (problem) {
      SYSLOG("no alert about the icon: %s", problem.UTF8String);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      if (tell) {
        SRSpringBoardAsks(NO);
      }
      done();
    });
  });
}

void SRIconsStart(void) {
  gName = [NSString stringWithContentsOfFile:SRStateFile(@"AlternateIcon") encoding:NSUTF8StringEncoding error:NULL];
  // For skyroom capture --icons: also shows the Home Screen, without springboard=on, as the app's alerts would dim it.
  SRSystemOn(@"icon", ^(NSDictionary *args, SRSystemReply reply) {
    NSError *error = SRSetAlternateIcon(args[@"name"]);
    if (error) {
      reply(nil, error.localizedDescription);
      return;
    }
    gName = [args[@"name"] copy];
    SRSpringBoardShow(SRShownHome, ^{
      SRSpringBoardAsk(@"icon", @{}, reply);
    });
  });
  SRReplace(UIApplication.class, @selector(supportsAlternateIcons), ^BOOL(id app) {
    return SRAlternateIcons() != nil;
  });
  SRReplace(UIApplication.class, @selector(alternateIconName), ^NSString *(id app) {
    return gName;
  });
  SRReplace(UIApplication.class, sel_registerName("_setAlternateIconName:completionHandler:"), ^(UIApplication *app, NSString *name, void (^completion)(NSError *)) {
    SRChooseIcon(app, name, completion);
  });
  __block NSArray<UIApplicationShortcutItem *> *actions = @[];
  SRForward(UIApplication.class, @selector(setShortcutItems:), set, void (*)(id, SEL, NSArray *), ^(UIApplication *app, NSArray *items) {
    actions = items ? [[NSArray alloc] initWithArray:items copyItems:YES] : @[];
    set(app, @selector(setShortcutItems:), items);
  });
  SRReplace(UIApplication.class, @selector(shortcutItems), ^NSArray *(id app) {
    return actions;
  });
}
