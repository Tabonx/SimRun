// lifecycle — the app's states as SpringBoard and RunningBoard run them: foreground, background, locked, suspended,
// terminated.
//
// There is no runningboardd: it needs launchd to know the processes it manages. What it does for one app is done here.
// Assertions are granted and counted (background tasks, Core Data opening a store in an app group). An app in the
// background has kLimit seconds as long as it holds one; shortly before they are up UIKit is told, as runningboardd
// tells it, and fires the expiration handlers. An app that holds none, or none any more, asks SimRun to suspend it
// (SIGSTOP); one that holds on is ended. While a script runs in it, it isn't suspended (docs/system.md).
#import <UIKit/UIKit.h>
#import "hook.h"
#import <objc/runtime.h>
#import <objc/message.h>
#include <os/lock.h>
#import "app.h"
#include "protocol.h"
#include "scenes/scenes.h"
#include "springboard/springboard.h"
#import "system/system.h"

@interface NSObject (SRLifecycle)
+ (instancetype)sharedInstance;
+ (instancetype)identifierWithClientPid:(pid_t)pid;
+ (instancetype)currentProcess;
- (id)target;
- (NSString *)explanation;
- (void)async_willExpireAssertionsSoon;
- (void)_performMemoryWarning;
@end

static const double kGrace = 1;      // from having nothing left to do to being suspended
static const double kWarning = 5;    // before its time is up, as on iOS
static double gLimit = 30;           // SYSTEM_BACKGROUND_SECONDS

static dispatch_queue_t gQueue;      // everything below, but the assertions
static BOOL gBackground;             // UIKit has been moved there and has handled it
static BOOL gAsleep;                 // suspension has been asked for since
static BOOL gWarned;
static int gScripts;
static CFTimeInterval gSince, gIdleSince;
static dispatch_source_t gTimer;

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static NSMapTable *gAssertions;      // RBSAssertionIdentifier -> RBSAssertion (weak)
static _Atomic double gTimeLeft = DBL_MAX;
static _Atomic BOOL gForeground;     // from its first scene on
static _Atomic BOOL gLocked;

BOOL SRIsForeground(void) {
  return gForeground;
}

// ---------------------------------------------------------------- RunningBoard
extern kern_return_t bootstrap_look_up(mach_port_t bp, const char *name, mach_port_t *out);
static BOOL SRRunningBoardMissing(void) {
  static BOOL missing;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    mach_port_t p = MACH_PORT_NULL;
    missing = bootstrap_look_up(bootstrap_port, "com.apple.runningboard", &p) != KERN_SUCCESS;
    if (p) {
      mach_port_deallocate(mach_task_self(), p);
    }
  });
  return missing;
}

static IMP gOrigAcquireAssertion, gOrigInvalidateAssertion;
static id sr_acquireAssertion(id self, SEL _cmd, id assertion, NSError **error) {
  if (!SRRunningBoardMissing()) {
    return ((id (*)(id, SEL, id, NSError **))gOrigAcquireAssertion)(self, _cmd, assertion, error);
  }
  id identifier = [NSClassFromString(@"RBSAssertionIdentifier") identifierWithClientPid:getpid()];
  SYSVLOG("assertion \"%s\" for %s", [assertion explanation].UTF8String, [[assertion target] description].UTF8String);
  os_unfair_lock_lock(&gLock);
  [gAssertions setObject:assertion forKey:identifier];
  os_unfair_lock_unlock(&gLock);
  return identifier;
}
static BOOL sr_invalidateAssertion(id self, SEL _cmd, id identifier, NSError **error) {
  if (!SRRunningBoardMissing()) {
    return ((BOOL (*)(id, SEL, id, NSError **))gOrigInvalidateAssertion)(self, _cmd, identifier, error);
  }
  if (identifier) {
    os_unfair_lock_lock(&gLock);
    [gAssertions removeObjectForKey:identifier];
    os_unfair_lock_unlock(&gLock);
  }
  return YES;
}

// UIKit's background tasks share an assertion that doesn't name them.
static IMP gOrigInitTask;
static NSHashTable *gTasks;          // _UIBackgroundTaskInfo, which UIKit lets go of when the task ends (weak)
static id sr_initTask(id self, SEL _cmd, id assertion, NSString *name, id expirationHandler) {
  id task = ((id (*)(id, SEL, id, id, id))gOrigInitTask)(self, _cmd, assertion, name, expirationHandler);
  os_unfair_lock_lock(&gLock);
  [gTasks addObject:task];
  os_unfair_lock_unlock(&gLock);
  return task;
}

// What keeps the app running: its background tasks and the other assertions on itself, by name.
static NSArray<NSString *> *SRHeldAssertions(void) {
  NSMutableArray *held = [NSMutableArray array];
  id me = [NSClassFromString(@"RBSTarget") currentProcess];
  os_unfair_lock_lock(&gLock);
  NSArray *all = gAssertions.objectEnumerator.allObjects, *tasks = gTasks.allObjects;
  os_unfair_lock_unlock(&gLock);
  for (id task in tasks) {
    NSString *name = [task valueForKey:@"taskName"];
    // ends when the keyboard's service hangs up, and that service doesn't run here
    if (![name isEqualToString:@"_UIRemoteKeyboard XPC disconnection"]) {
      [held addObject:name];
    }
  }
  for (id assertion in all) {
    NSString *name = [assertion explanation];
    if ([[assertion target] isEqual:me] && !(gOrigInitTask && [name hasPrefix:@"Shared Background Assertion"])) {
      [held addObject:name ?: @"(unnamed)"];
    }
  }
  return held;
}

extern NSTimeInterval BKSProcessAssertionBackgroundTimeRemaining(void);
static NSTimeInterval my_BKSProcessAssertionBackgroundTimeRemaining(void) {
  return SRModuleOn(SRModuleSystem) ? gTimeLeft : BKSProcessAssertionBackgroundTimeRemaining();
}
__attribute__((used, section("__DATA,__interpose"))) static struct {
  void *n, *o;
} interposers[] = {
  { (void *)my_BKSProcessAssertionBackgroundTimeRemaining, (void *)BKSProcessAssertionBackgroundTimeRemaining },
};

// ---------------------------------------------------------------- suspension
static void SRTellSimRun(uint32_t what) {
  sr_app_state_msg_t m = {0};
  m.h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0);
  m.h.msgh_size = sizeof m;
  m.h.msgh_remote_port = SRSessionPort();
  m.h.msgh_id = SR_MSG_APP_STATE;
  m.state = what;
  mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, MACH_PORT_NULL, 1000, MACH_PORT_NULL);
}

// An app that plays sound in the background goes on for as long as it plays.
static BOOL SRPlaysInBackground(void) {
  if (![[NSBundle.mainBundle objectForInfoDictionaryKey:@"UIBackgroundModes"] containsObject:@"audio"]) {
    return NO;
  }
  id session = [NSClassFromString(@"AVAudioSession") sharedInstance];
  SEL active = NSSelectorFromString(@"isActive");
  return [session respondsToSelector:active] && ((BOOL (*)(id, SEL))objc_msgSend)(session, active);
}

static void SRStopTimer(void) {
  if (gTimer) {
    dispatch_source_cancel(gTimer);
    gTimer = nil;
  }
}

static void SRTick(void) {
  CFTimeInterval now = CACurrentMediaTime();
  if (SRPlaysInBackground()) {
    gSince = gIdleSince = now;
  }
  gTimeLeft = MAX(gLimit - (now - gSince), 0);
  NSArray *held = SRHeldAssertions();
  if (gScripts || held.count || SRSpringBoardIsShown()) {   // SpringBoard draws into the app's display
    gIdleSince = now;
  }
  if (held.count && gTimeLeft <= kWarning && !gWarned) {
    gWarned = YES;
    SYSLOG("background time is nearly up: %s", [held componentsJoinedByString:@", "].UTF8String);
    [[NSClassFromString(@"RBSConnection") sharedInstance] async_willExpireAssertionsSoon];
  }
  if (held.count && gTimeLeft <= 0 && !gScripts) {
    SYSLOG("ended: background time is up and these haven't been ended: %s", [held componentsJoinedByString:@", "].UTF8String);
    SRStopTimer();
    SRTellSimRun(SR_APP_EXPIRED);
    return;
  }
  if (now - gIdleSince >= kGrace) {
    SRStopTimer();
    gAsleep = YES;
    SYSVLOG("suspended");
    SRTellSimRun(SR_APP_SUSPEND);   // the process stops in here until SimRun continues it
  }
}

static void SRStartTimer(void) {
  if (gTimer || !gBackground) {
    return;
  }
  gIdleSince = CACurrentMediaTime();
  if (gAsleep || !gSince) {   // it is awake again: it gets its time anew, as from a push
    gSince = gIdleSince;
    gAsleep = NO;
    gWarned = NO;
  }
  gTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gQueue);
  dispatch_source_set_timer(gTimer, DISPATCH_TIME_NOW, (uint64_t)(0.25 * NSEC_PER_SEC), 0);
  dispatch_source_set_event_handler(gTimer, ^{
    if (gTimer) {
      SRTick();
    }
  });
  dispatch_resume(gTimer);
}

void SRLifecycleScriptStarted(void) {
  dispatch_async(gQueue, ^{
    gScripts++;
    SRStartTimer();
  });
}
void SRLifecycleScriptEnded(void) {
  dispatch_async(gQueue, ^{
    gScripts--;
    SRStartTimer();
  });
}

// ---------------------------------------------------------------- moving between the states
static void SRTellState(void) {
  SRConditionsTell(@"state", gLocked ? @"locked" : gForeground ? @"foreground" : @"background");
}

void SRLifecycleSceneMade(void) {
  gForeground = YES;
  SRTellState();   // one that has started itself again may have been locked
  SRLocationTellState(YES);
}

static void SRSend(BOOL foreground, NSSet *actions, dispatch_block_t done) {
  if (gForeground != foreground) {
    gForeground = foreground;
    SRTellState();
  }
  SRLocationTellState(foreground);
  if (foreground) {
    dispatch_async(gQueue, ^{
      gBackground = NO;
      gSince = 0;
      gTimeLeft = DBL_MAX;
      SRStopTimer();
    });
  }
  SRScenesSend(foreground, actions, ^{
    dispatch_async(gQueue, ^{
      if (!foreground && !gForeground) {
        gBackground = YES;   // from here on: sceneDidEnterBackground still sees unlimited time, as in the Simulator
        SRStartTimer();
      }
      if (done) {
        done();
      }
    });
  });
}

static void SRMoveTo(SRShown shown, NSSet *actions, dispatch_block_t done) {
  SRSend(shown == SRShownApp, actions, ^{
    if (SRSpringBoardOn()) {
      SRSpringBoardShow(shown, done ?: ^{});
    } else if (done) {
      done();
    }
  });
}

void SRDeliverAction(id action, BOOL foreground, dispatch_block_t done) {
  NSSet *actions = action ? [NSSet setWithObject:action] : nil;
  if (foreground) {
    SRMoveTo(SRShownApp, actions, done);
  } else {
    SRSend(gForeground, actions, done);
  }
}

// The Simulator's UIKit has no data protection, so its state is ours: whether files are readable doesn't change.
static BOOL sr_isProtectedDataAvailable(id self, SEL _cmd) {
  return !gLocked;
}
static void SRSetLocked(BOOL locked) {
  if (gLocked == locked) {
    return;
  }
  gLocked = locked;
  SRTellState();
  UIApplication *app = UIApplication.sharedApplication;
  id<UIApplicationDelegate> delegate = app.delegate;
  if (locked) {
    if ([delegate respondsToSelector:@selector(applicationProtectedDataWillBecomeUnavailable:)]) {
      [delegate applicationProtectedDataWillBecomeUnavailable:app];
    }
    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationProtectedDataWillBecomeUnavailable object:app];
  } else {
    if ([delegate respondsToSelector:@selector(applicationProtectedDataDidBecomeAvailable:)]) {
      [delegate applicationProtectedDataDidBecomeAvailable:app];
    }
    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationProtectedDataDidBecomeAvailable object:app];
  }
}

void SRLifecycleStart(void) {
  gQueue = dispatch_queue_create("dev.simrun.system.lifecycle", DISPATCH_QUEUE_SERIAL);
  gAssertions = [NSMapTable strongToWeakObjectsMapTable];
  const char *limit = getenv("SYSTEM_BACKGROUND_SECONDS");
  if (limit && atof(limit) > 0) {
    gLimit = atof(limit);
  }
  Class connection = NSClassFromString(@"RBSConnection");
  Method acquire = SRMethod(connection, NSSelectorFromString(@"acquireAssertion:error:"), "@@:@^@");
  Method invalidate = SRMethod(connection, NSSelectorFromString(@"invalidateAssertionWithIdentifier:error:"), "B@:@^@");
  if (acquire && invalidate) {
    gOrigAcquireAssertion = method_setImplementation(acquire, (IMP)sr_acquireAssertion);
    gOrigInvalidateAssertion = method_setImplementation(invalidate, (IMP)sr_invalidateAssertion);
  }
  gTasks = [NSHashTable weakObjectsHashTable];
  Method task = SRMethod(NSClassFromString(@"_UIBackgroundTaskInfo"), NSSelectorFromString(@"initWithProcessAssertion:taskName:expirationHandler:"), "@@:@@@?");
  if (task) {
    gOrigInitTask = method_setImplementation(task, (IMP)sr_initTask);
  }
  Method protected = class_getInstanceMethod(UIApplication.class, @selector(isProtectedDataAvailable));
  method_setImplementation(protected, (IMP)sr_isProtectedDataAvailable);

  SRSystemOn(@"background", ^(NSDictionary *args, SRSystemReply reply) {
    SRSetLocked(NO);
    dispatch_block_t done = ^{
      reply(nil, nil);
    };
    if (args[@"home"] && ![args[@"home"] boolValue] && !SRSpringBoardPID()) {   // nobody looks at the Home Screen
      SRSend(NO, nil, done);
    } else {
      SRMoveTo(SRShownHome, nil, done);
    }
  });
  SRSystemOn(@"foreground", ^(NSDictionary *args, SRSystemReply reply) {
    SRSetLocked(NO);
    SRMoveTo(SRShownApp, args[@"actions"], ^{
      reply(nil, nil);
    });
  });
  SRSystemOn(@"lock", ^(NSDictionary *args, SRSystemReply reply) {
    SRMoveTo(SRShownLock, nil, ^{
      dispatch_async(dispatch_get_main_queue(), ^{
        SRSetLocked(YES);
        reply(nil, nil);
      });
    });
  });
  SRSystemOn(@"memory-warning", ^(NSDictionary *args, SRSystemReply reply) {
    [UIApplication.sharedApplication _performMemoryWarning];
    reply(nil, nil);
  });
  SRSystemOn(@"state", ^(NSDictionary *args, SRSystemReply reply) {
    NSString *state = @[ @"active", @"inactive", @"background" ][UIApplication.sharedApplication.applicationState];
    double left = gTimeLeft;
    reply(@{ @"state": state, @"locked": @(gLocked), @"assertions": SRHeldAssertions(),
             @"backgroundTimeRemaining": left == DBL_MAX ? NSNull.null : @(round(left * 10) / 10) }, nil);
  });
}
