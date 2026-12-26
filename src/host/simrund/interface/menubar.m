// menubar.m — see menubar.h.
#import "menubar.h"
#import "interface.h"
#import "device/environment.h"
#import "hub/hub.h"
#import "hub/presentation.h"
#import "running/running.h"
#include "simrund_proto.h"
#include <notify.h>
#import <UserNotifications/UserNotifications.h>

static const NSUInteger kMost = 8;
static const CGFloat kPictureHeight = 30;

@interface SRMenuBar () <NSMenuDelegate, UNUserNotificationCenterDelegate>
@end
@implementation SRMenuBar {
  SRWatch *_watch;
  SRCrashes *_crashes;
  NSStatusItem *_item;
  NSMenu *_open;
  int _token;
}
- (instancetype)init {
  char runs[1024];
  simrund_runs_dir(runs, sizeof runs);
  return [self initWithWatch:[SRWatch new] crashes:[[SRCrashes alloc] initWithRuns:@(runs)]];
}
- (instancetype)initWithWatch:(SRWatch *)watch crashes:(SRCrashes *)crashes {
  if ((self = [super init])) {
    __weak SRMenuBar *weakSelf = self;
    _token = NOTIFY_TOKEN_INVALID;
    _watch = watch;
    _watch.calm = YES;
    _watch.sees = ^BOOL(NSDictionary *found) {
      return found[@"socket"] != nil;   // no simulators
    };
    _watch.wantsPicture = ^BOOL(SRThing *thing) {
      return [weakSelf itemOf:thing] != nil;
    };
    _watch.onChange = ^{
      [weakSelf update];
    };
    _crashes = crashes;
    _crashes.onChange = _watch.onChange;
    _crashes.onCrash = ^(NSDictionary *run) {
      [weakSelf notify:run];
    };
    [NSNotificationCenter.defaultCenter addObserverForName:SRHubShowedCrash object:nil queue:nil usingBlock:^(NSNotification *n) {
      if ([[crashes.unseen valueForKey:@"launchID"] containsObject:n.object]) {
        [crashes saw:n.object];
      }
    }];
  }
  return self;
}

- (void)setShown:(BOOL)shown {
  if (shown == _shown) {
    return;
  }
  _shown = shown;
  _watch.watching = shown;
  if (!shown) {
    [NSStatusBar.systemStatusBar removeStatusItem:_item];
    _item = nil;
    notify_cancel(_token);
    return;
  }
  __weak SRMenuBar *weakSelf = self;
  notify_register_dispatch(SIMRUND_CHANGED, &_token, dispatch_get_main_queue(), ^(int token) {
    SRMenuBar *me = weakSelf;
    [me->_crashes read];
  });
  UNUserNotificationCenter.currentNotificationCenter.delegate = self;
  _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
  _item.button.imagePosition = NSImageLeading;
  _item.menu = [NSMenu new];
  _item.menu.delegate = self;
  [_crashes read];
  [self update];
}

// ---------------------------------------------------------------- what there is
- (NSArray<SRThing *> *)runs {
  NSMutableArray *runs = [NSMutableArray array];
  for (SRThings *g in _watch.groups) {
    for (SRThing *t in g.all) {
      if (!t.simulator && t.state != SRThingEnded) {
        [runs addObject:t];
      }
    }
  }
  return runs;
}
- (NSArray<SRThings *> *)silent {
  return [_watch.groups filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"answers == NO AND stopping == NO"]];
}
- (NSString *)summary {
  NSMutableArray *parts = [@[ @"SimRun", SRCount(self.runs.count, @"run") ] mutableCopy];
  for (NSDictionary *run in _crashes.unseen) {
    [parts addObject:[run[@"title"] stringByAppendingString:@" crashed"]];
  }
  if (self.silent.count) {
    [parts addObject:@"a server doesn’t answer"];
  }
  return [parts componentsJoinedByString:@", "];
}
static NSImage *PictureOf(SRThing *t) {
  CGImageRef picture = t.picture;
  if (!picture) {
    return [NSImage imageWithSystemSymbolName:@"iphone" accessibilityDescription:nil];
  }
  return [[NSImage alloc] initWithCGImage:picture size:NSMakeSize(kPictureHeight * CGImageGetWidth(picture) / CGImageGetHeight(picture), kPictureHeight)];
}
- (void)update {
  BOOL trouble = _crashes.unseen.count || self.silent.count;
  _item.button.image = [NSImage imageWithSystemSymbolName:trouble ? @"iphone.badge.exclamationmark" : @"iphone" accessibilityDescription:nil];
  _item.button.title = self.runs.count ? @(self.runs.count).stringValue : @"";
  _item.button.accessibilityLabel = self.summary;
  for (SRThing *t in _open ? self.runs : @[]) {
    NSMenuItem *item = [self itemOf:t];
    if (item) {
      item.image = PictureOf(t);
    }
  }
}
- (NSMenuItem *)itemOf:(SRThing *)thing {
  for (NSMenuItem *item in _open.itemArray) {
    if (item.representedObject == thing) {
      return item;
    }
  }
  return nil;
}

// ---------------------------------------------------------------- the menu
static NSString *Line(SRThing *run, NSArray<SRThing *> *all) {
  NSString *line = [NSString stringWithFormat:@"%@ · %@", [run placeAmong:all], run.agent ? @"Agent" : @"You"];
  return run.inUse ? line : [NSString stringWithFormat:@"%@ · %@", line, SRDescribeDuration(run.unused)];
}
- (NSMenuItem *)add:(NSString *)title line:(NSString *)line action:(SEL)action of:(id)object to:(NSMenu *)menu {
  NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:@""];
  item.target = self;
  item.representedObject = object;
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 270000
  if (@available(macOS 27, *)) {
    item.preferredImageVisibility = NSMenuItemImageVisibilityVisible;
  }
#endif
  if (@available(macOS 14.4, *)) {
    item.subtitle = line;
  } else if (line) {
    item.title = [NSString stringWithFormat:@"%@ (%@)", title, line];
  }
  return item;
}
- (void)fill:(NSMenu *)menu {
  [menu removeAllItems];
  NSImage *cross = [[NSImage imageWithSystemSymbolName:@"xmark.circle.fill" accessibilityDescription:nil]
      imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[ NSColor.whiteColor, NSColor.systemRedColor ]]];
  for (NSDictionary *run in _crashes.unseen) {
    [self add:[run[@"title"] stringByAppendingString:@" crashed"] line:[@"Yours · " stringByAppendingString:SRWhyItCrashed(run)]
       action:@selector(openCrash:) of:run to:menu].image = cross;
  }
  for (SRThings *g in self.silent) {
    [self add:@"SimRun doesn’t answer" line:SRShortFolder(g.server[@"place"]) action:@selector(showAll:) of:nil to:menu].image = cross;
  }

  NSArray<SRThing *> *all = [self.runs sortedArrayUsingDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"unused" ascending:YES] ]];
  NSDictionary *names = SRCheckoutNames([NSSet setWithArray:[all valueForKey:@"checkoutKey"]]);
  for (SRThing *t in all) {
    NSString *key = t.checkoutKey;
    t.checkoutFolder = [names[key] substringFromIndex:[key rangeOfString:@"\n"].location];
  }
  NSArray<SRThing *> *shown = [all subarrayWithRange:NSMakeRange(0, MIN(all.count, kMost))];
  NSString *section = nil;
  for (SRThing *t in shown) {
    NSString *its = t.inUse ? @"In use" : @"Idle";
    if (![its isEqual:section]) {
      [menu addItem:[NSMenuItem sectionHeaderWithTitle:its]];
      section = its;
    }
    [self add:t.name line:Line(t, all) action:@selector(openRun:) of:t to:menu].image = PictureOf(t);
  }
  if (all.count > shown.count) {
    [self add:[NSString stringWithFormat:@"Show %lu More", (unsigned long)(all.count - shown.count)] line:nil action:@selector(showAll:) of:nil to:menu];
  }
  if (menu.itemArray.count) {
    [menu addItem:NSMenuItem.separatorItem];
  }

  NSArray<SRThing *> *unused = _watch.leftBehind;
  if (unused.count) {
    NSMenuItem *review = [self add:[NSString stringWithFormat:@"Review %lu Unused…", (unsigned long)unused.count] line:nil action:@selector(review:) of:nil to:menu];
    review.badge = [[NSMenuItemBadge alloc] initWithString:SRTotal(unused)];
    [menu addItem:NSMenuItem.separatorItem];
  }
  void (^add)(NSString *, SEL, NSString *, NSEventModifierFlags) = ^(NSString *title, SEL action, NSString *key, NSEventModifierFlags more) {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:key];
    item.keyEquivalentModifierMask = NSEventModifierFlagCommand | more;
    item.target = SRInterface.shared;
  };
  add(@"Run App…", @selector(runApp:), @"n", 0);
  add(@"Show All Runs", @selector(showAllRuns:), @"o", NSEventModifierFlagOption);
  [menu addItem:NSMenuItem.separatorItem];
  add(@"Settings…", @selector(showSettings:), @",", 0);
  [menu addItemWithTitle:@"Quit SimRun" action:@selector(terminate:) keyEquivalent:@""];
}
- (void)menuNeedsUpdate:(NSMenu *)menu {
  [self fill:menu];
}
- (void)menuWillOpen:(NSMenu *)menu {
  _open = menu;
  [_watch look];
  [_watch askAll];
}
- (void)menuDidClose:(NSMenu *)menu {
  _open = nil;
}

- (void)openRun:(NSMenuItem *)sender {
  [_watch open:sender.representedObject];
}
- (void)openCrash:(NSMenuItem *)sender {
  [self showCrash:sender.representedObject[@"launchID"] of:sender.representedObject[@"server"]];
}
- (void)showAll:(id)sender {
  [SRInterface.shared showAllRuns:nil];
}
- (void)review:(id)sender {
  [SRHub.shared reviewUnused];
}

// ---------------------------------------------------------------- a crash
// Its window, if it is still open, else what the ended runs say of it.
- (void)showCrash:(NSString *)launchID of:(NSNumber *)server {
  [_crashes saw:launchID];
  char socket[1024];
  simrund_socket_path(socket, sizeof socket);
  NSString *path = @(socket);
  NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:server.intValue];
  if (app) {
    [NSApp yieldActivationToApplication:app];
  }
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    BOOL shown = !SRAskServer(path, @{ @"action": @"front", @"instance": launchID, @"owner": SR_OWN }, 5)[@"error"];
    dispatch_async(dispatch_get_main_queue(), ^{
      if (!shown) {
        [SRHub.shared showEnded:launchID];
      }
    });
  });
}
- (void)notify:(NSDictionary *)run {
  if ([NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier hasPrefix:SRAppID()]) {
    return;
  }
  UNMutableNotificationContent *content = [UNMutableNotificationContent new];
  content.title = [run[@"title"] stringByAppendingString:@" crashed"];
  content.body = SRWhyItCrashed(run);
  content.userInfo = @{ @"launchID": run[@"launchID"], @"server": run[@"server"] ?: @0 };
  UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
  [center requestAuthorizationWithOptions:UNAuthorizationOptionAlert completionHandler:^(BOOL granted, NSError *error) {
    if (granted) {
      [center addNotificationRequest:[UNNotificationRequest requestWithIdentifier:run[@"launchID"] content:content trigger:nil] withCompletionHandler:nil];
    }
  }];
}
- (void)userNotificationCenter:(UNUserNotificationCenter *)center didReceiveNotificationResponse:(UNNotificationResponse *)response
         withCompletionHandler:(void (^)(void))done {
  NSDictionary *run = response.notification.request.content.userInfo;
  dispatch_async(dispatch_get_main_queue(), ^{
    [self showCrash:run[@"launchID"] of:run[@"server"]];
    done();
  });
}
@end
