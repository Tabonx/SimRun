// notifications — local and pushed notifications: what usernotificationsd keeps for an app, and what SpringBoard does
// with a notification that is due, pushed or tapped.
//
// The device's usernotificationsd isn't run: it takes an app's settings from LaunchServices' and SpringBoard's records
// of it, and there are none here. This stands in for its XPC service, for this one app, and keeps the state in the app's
// container, so notifications outlive the app. What is due while the app is suspended or not running is delivered as of
// its time once the app runs again. The app is asked for its presentation options when it is in front (nothing is drawn).
// Asking for permission is answered as the tcc module answers: allowed, unless `simrun privacy` said no.
#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>
#import <CommonCrypto/CommonDigest.h>
#import <objc/runtime.h>
#import "app.h"
#import "system/system.h"
#import "tcc/tcc.h"
#include "springboard/springboard.h"

@interface NSObject (SRNotifications)
+ (NSXPCInterface *)serverInterface;
+ (NSXPCInterface *)clientInterface;
+ (instancetype)requestWithIdentifier:(NSString *)identifier pushPayload:(NSDictionary *)payload bundleIdentifier:(NSString *)bundleID;
+ (instancetype)notificationWithRequest:(UNNotificationRequest *)request date:(NSDate *)date;
+ (instancetype)responseWithNotification:(UNNotification *)notification actionIdentifier:(NSString *)action;
+ (instancetype)responseWithNotification:(UNNotification *)notification actionIdentifier:(NSString *)action userText:(NSString *)text;
- (instancetype)initWithNotification:(UNNotification *)n deliverable:(BOOL)deliverable timeout:(NSTimeInterval)t withHandler:(void (^)(id response))handler;
- (instancetype)initWithResponse:(UNNotificationResponse *)response withHandler:(void (^)(id response))handler;
- (instancetype)initWithRemoteNotificationPayload:(NSDictionary *)payload withHandler:(void (^)(id response))handler;
- (NSDate *)nextTriggerDateAfterDate:(NSDate *)date withRequestedDate:(NSDate *)requested;
- (BOOL)willTriggerAfterDate:(NSDate *)date withRequestedDate:(NSDate *)requested;
- (void)setAuthorizationStatus:(NSInteger)v;
- (void)setAlertSetting:(NSInteger)v;
- (void)setBadgeSetting:(NSInteger)v;
- (void)setSoundSetting:(NSInteger)v;
- (void)setAlertStyle:(NSInteger)v;
- (void)setNotificationCenterSetting:(NSInteger)v;
- (void)setLockScreenSetting:(NSInteger)v;
- (void)setCriticalAlertSetting:(NSInteger)v;
- (void)setTimeSensitiveSetting:(NSInteger)v;
- (void)setScheduledDeliverySetting:(NSInteger)v;
- (void)setAnnouncementSetting:(NSInteger)v;
- (void)setProvidesAppNotificationSettings:(BOOL)v;
@end

static const SRTCCService kNotifications = { SR_NOTIFICATIONS_SERVICE, NULL, NULL, NULL };

// The state, all of it on gQueue.
static dispatch_queue_t gQueue;
static UNAuthorizationOptions gOptions;                             // what the app has asked for
static NSMutableDictionary<NSString *, UNNotificationRequest *> *gPending;
static NSMutableDictionary<NSString *, NSDate *> *gSince;           // when a pending one was added, or last delivered
static NSMutableArray<UNNotification *> *gDelivered;                // oldest first
static UNNotification *gBanner;                                     // the last one shown as a banner, until it is tapped
static NSSet<UNNotificationCategory *> *gCategories;
static NSNumber *gBadge;
static dispatch_source_t gTimer;

static void SRSave(void) {
  NSDictionary *state = @{ @"options": @(gOptions), @"pending": gPending, @"since": gSince, @"delivered": gDelivered, @"categories": gCategories, @"badge": gBadge };
  NSError *error = nil;
  NSData *data = [NSKeyedArchiver archivedDataWithRootObject:state requiringSecureCoding:YES error:&error];
  if (![data writeToFile:SRStateFile(@"Notifications.plist") options:NSDataWritingAtomic error:&error]) {
    SYSLOG("the notifications can't be saved: %s", error.localizedDescription.UTF8String);
  }
}
static void SRLoad(void) {
  NSData *data = [NSData dataWithContentsOfFile:SRStateFile(@"Notifications.plist")];
  NSSet *classes = [NSSet setWithObjects:NSDictionary.class, NSArray.class, NSSet.class, NSString.class, NSNumber.class, NSDate.class,
                                         UNNotificationRequest.class, UNNotification.class, UNNotificationCategory.class, nil];
  NSDictionary *state = data ? [NSKeyedUnarchiver unarchivedObjectOfClasses:classes fromData:data error:nil] : nil;
  gOptions = [state[@"options"] unsignedIntegerValue];
  gPending = [state[@"pending"] mutableCopy] ?: [NSMutableDictionary dictionary];
  gSince = [state[@"since"] mutableCopy] ?: [NSMutableDictionary dictionary];
  gDelivered = [state[@"delivered"] mutableCopy] ?: [NSMutableArray array];
  gCategories = state[@"categories"] ?: [NSSet set];
  gBadge = state[@"badge"] ?: @0;
}

// ---------------------------------------------------------------- permission
static UNAuthorizationStatus SRStatus(void) {
  switch (SRTCCCurrentRight(kNotifications.service)) {
    case SRTCCAllowed:
    case SRTCCLimited:
      return UNAuthorizationStatusAuthorized;
    case SRTCCDenied:
      return UNAuthorizationStatusDenied;
    case SRTCCUndetermined:
      return gOptions & UNAuthorizationOptionProvisional ? UNAuthorizationStatusProvisional : UNAuthorizationStatusNotDetermined;
  }
}
// Settings can allow or deny an app only once it has asked. `simrun privacy` can before: as if it had asked for the usual.
static UNAuthorizationOptions SROptions(void) {
  return gOptions ?: UNAuthorizationOptionAlert | UNAuthorizationOptionBadge | UNAuthorizationOptionSound;
}
static BOOL SRAllowed(void) {
  UNAuthorizationStatus status = SRStatus();
  return status == UNAuthorizationStatusAuthorized || status == UNAuthorizationStatusProvisional;
}

// As the Simulator's usernotificationsd answers after "Allow" (iOS 27.2).
static id SRSettings(void) {
  id s = [NSClassFromString(@"UNMutableNotificationSettings") new];
  UNAuthorizationStatus status = SRStatus();
  UNAuthorizationOptions options = SROptions();
  if (status == UNAuthorizationStatusNotDetermined) {
    return s;
  }
  BOOL allowed = SRAllowed(), quiet = status == UNAuthorizationStatusProvisional;
  NSInteger (^setting)(UNAuthorizationOptions) = ^NSInteger(UNAuthorizationOptions option) {
    return !(options & option) ? UNNotificationSettingNotSupported : allowed ? UNNotificationSettingEnabled : UNNotificationSettingDisabled;
  };
  [s setAuthorizationStatus:status];
  [s setAlertSetting:quiet ? UNNotificationSettingDisabled : setting(UNAuthorizationOptionAlert)];
  [s setBadgeSetting:setting(UNAuthorizationOptionBadge)];
  [s setSoundSetting:setting(UNAuthorizationOptionSound)];
  [s setAlertStyle:allowed && !quiet && options & UNAuthorizationOptionAlert ? UNAlertStyleBanner : UNAlertStyleNone];
  [s setNotificationCenterSetting:allowed ? UNNotificationSettingEnabled : UNNotificationSettingDisabled];
  [s setLockScreenSetting:allowed && !quiet ? UNNotificationSettingEnabled : UNNotificationSettingDisabled];
  [s setScheduledDeliverySetting:UNNotificationSettingDisabled];
  [s setAnnouncementSetting:UNNotificationSettingDisabled];
  [s setProvidesAppNotificationSettings:(options & UNAuthorizationOptionProvidesAppNotificationSettings) != 0];
  NSDictionary *entitlements = SRAppEntitlements();
  if ([entitlements[@"com.apple.developer.usernotifications.critical-alerts"] boolValue]) {
    [s setCriticalAlertSetting:setting(UNAuthorizationOptionCriticalAlert)];
  }
  if ([entitlements[@"com.apple.developer.usernotifications.time-sensitive"] boolValue]) {
    [s setTimeSensitiveSetting:allowed ? UNNotificationSettingEnabled : UNNotificationSettingDisabled];
  }
  return s;
}

// ---------------------------------------------------------------- delivery
static BOOL SRIsVisible(UNNotificationContent *c) {
  return c.title.length || c.subtitle.length || c.body.length;
}

static const NSUInteger kAlert = 1 << 2;   // UNNotificationPresentationOptionAlert, deprecated

// On gQueue. `presented`: what the app in front wants shown, nil if it isn't in front.
static void SRDelivered(UNNotification *n, NSNumber *presented) {
  NSUInteger options = presented.unsignedIntegerValue;
  UNNotificationContent *c = n.request.content;
  if (!SRAllowed()) {
    return;
  }
  if (c.badge && SROptions() & UNAuthorizationOptionBadge && (!presented || options & UNNotificationPresentationOptionBadge)) {
    gBadge = c.badge;
  }
  if (SRIsVisible(c) && (!presented || options & (UNNotificationPresentationOptionBanner | kAlert))) {
    gBanner = n;
    if (SRSpringBoardOn()) {
      SRBannerShow(n.request, gCategories, SROptions());
    }
  }
  if (SRIsVisible(c) && (!presented || options & (UNNotificationPresentationOptionList | kAlert))) {
    NSUInteger old = [gDelivered indexOfObjectPassingTest:^BOOL(UNNotification *o, NSUInteger i, BOOL *stop) {
      return [o.request.identifier isEqual:n.request.identifier];
    }];
    if (old != NSNotFound) {
      [gDelivered removeObjectAtIndex:old];
    }
    [gDelivered addObject:n];
  }
  SRSave();
}

static void SRForget(NSArray<NSString *> *identifiers) {
  [gDelivered filterUsingPredicate:[NSPredicate predicateWithFormat:@"NOT request.identifier IN %@", identifiers]];
  if ([identifiers containsObject:gBanner.request.identifier]) {
    gBanner = nil;
  }
  SRSave();
}

// Hands it to the app if that is in front, as SpringBoard asks an app before it shows a notification of its own. On gQueue.
static void SRDeliver(UNNotification *n, void (^done)(NSNumber *presented)) {
  if (!SRIsForeground()) {
    SRDelivered(n, nil);
    done(nil);
    return;
  }
  void (^handler)(id) = ^(id response) {
    NSUInteger options = [response respondsToSelector:@selector(options)] ? [[response valueForKey:@"options"] unsignedIntegerValue] : 0;
    dispatch_async(gQueue, ^{
      SRDelivered(n, @(options));
      SYSLOG("notification \"%s\" delivered to the app in front", n.request.content.title.length ? n.request.content.title.UTF8String : n.request.content.body.UTF8String);
      done(@(options));
    });
  };
  SRDeliverAction([[NSClassFromString(@"UIWillPresentNotificationAction") alloc] initWithNotification:n deliverable:YES timeout:30 withHandler:handler], NO, nil);
}

static NSDate *SRNextDate(NSString *identifier) {
  UNNotificationTrigger *trigger = gPending[identifier].trigger;
  NSDate *since = gSince[identifier];
  return [trigger respondsToSelector:@selector(nextTriggerDateAfterDate:withRequestedDate:)] ? [trigger nextTriggerDateAfterDate:since withRequestedDate:since] : nil;
}

// Delivers what is due, drops what never will be and waits for the next. An operation calls it first: the app may just have been woken. On gQueue.
static void SRSchedule(void) {
  if (gTimer) {
    dispatch_source_cancel(gTimer);
    gTimer = nil;
  }
  NSDate *first = nil, *now = [NSDate date];
  for (NSString *identifier in gPending.allKeys) {
    UNNotificationRequest *request = gPending[identifier];
    NSDate *next = SRNextDate(identifier), *due = nil;
    while (next && next.timeIntervalSinceNow <= 0) {   // of those missed, a repeating one is delivered once
      due = next;
      gSince[identifier] = next;
      next = request.trigger.repeats ? SRNextDate(identifier) : nil;
    }
    BOOL over = due ? !request.trigger.repeats : ![request.trigger willTriggerAfterDate:gSince[identifier] withRequestedDate:gSince[identifier]];
    if (over) {
      [gPending removeObjectForKey:identifier];
      [gSince removeObjectForKey:identifier];
    }
    if (due || over) {
      SRSave();
    }
    if (due) {
      SRDeliver([UNNotification notificationWithRequest:request date:due], ^(NSNumber *presented) {});
    }
    if (next && (!first || [next compare:first] == NSOrderedAscending)) {
      first = next;
    }
  }
  if (first) {
    gTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gQueue);
    int64_t delta = (int64_t)([first timeIntervalSinceDate:now] * NSEC_PER_SEC);
    dispatch_source_set_timer(gTimer, dispatch_walltime(NULL, MAX(delta, 0)), DISPATCH_TIME_FOREVER, 0);
    dispatch_source_set_event_handler(gTimer, ^{
      SRSchedule();
    });
    dispatch_resume(gTimer);
  }
}

// A calendar trigger without a zone of its own follows the device's: iOS counts from now on, so an hour the change skips
// isn't delivered late.
static void SRTimeZoneChanged(void) {
  for (NSString *identifier in gPending) {
    if ([gPending[identifier].trigger isKindOfClass:UNCalendarNotificationTrigger.class]) {
      gSince[identifier] = [NSDate date];
    }
  }
  SRSave();
  SRSchedule();
}

// ---------------------------------------------------------------- usernotificationsd's service (UNUserNotificationServerProtocol)
@interface SRNotificationService : NSObject
@end
@implementation SRNotificationService

- (void)setConnectionDetails:(id)details {
}
- (void)setObservingUserNotifications:(BOOL)observing forBundleIdentifier:(NSString *)bundleID {
}

- (void)requestAuthorizationWithOptions:(NSUInteger)options forBundleIdentifier:(NSString *)bundleID completionHandler:(void (^)(BOOL, NSError *))done {
  dispatch_async(gQueue, ^{
    gOptions |= options;
    SRSave();
    if (options & UNAuthorizationOptionProvisional && SRTCCCurrentRight(kNotifications.service) == SRTCCUndetermined) {
      done(YES, nil);
      return;
    }
    if (SRSpringBoardOn() && SRTCCCurrentRight(kNotifications.service) == SRTCCUndetermined) {
      SRBannerAuthorize(options, YES, ^(BOOL granted) {
        SRTCCDecide(kNotifications.service, granted ? SRTCCAllowed : SRTCCDenied);
        done(granted, nil);
      });
      return;
    }
    SRTCCRequest(kNotifications.service, NO, ^(SRTCCRight right) {
      done(right == SRTCCAllowed, nil);
    });
  });
}
- (void)requestRemoveAuthorizationForBundleIdentifier:(NSString *)bundleID completionHandler:(void (^)(BOOL, NSError *))done {
  dispatch_async(gQueue, ^{
    SRTCCDecide(kNotifications.service, SRTCCUndetermined);
    gOptions = 0;
    SRSave();
    done(YES, nil);
  });
}
- (void)getNotificationSettingsForBundleIdentifier:(NSString *)bundleID withCompletionHandler:(void (^)(id))done {
  dispatch_async(gQueue, ^{
    done(SRSettings());
  });
}
- (void)getNotificationSettingsForTopicsWithBundleIdentifier:(NSString *)bundleID withCompletionHandler:(void (^)(NSDictionary *))done {
  done(@{});
}
- (void)getNotificationTopicsForBundleIdentifier:(NSString *)bundleID withCompletionHandler:(void (^)(NSSet *))done {
  done([NSSet set]);
}
- (void)setNotificationTopics:(NSSet *)topics forBundleIdentifier:(NSString *)bundleID withCompletionHandler:(void (^)(NSError *))done {
  done(nil);
}
- (void)getClearedInfoForDataProviderMigrationWithBundleIdentifier:(NSString *)bundleID withCompletionHandler:(void (^)(id))done {
  done(nil);
}
- (void)isAccessToNotificationCenterAllowedForServiceExtensionWithIdentifier:(NSString *)identifier completionHandler:(void (^)(BOOL, NSError *))done {
  done(NO, nil);
}

- (void)getNotificationCategoriesForBundleIdentifier:(NSString *)bundleID withCompletionHandler:(void (^)(NSSet *))done {
  dispatch_async(gQueue, ^{
    done(gCategories);
  });
}
- (void)setNotificationCategories:(NSSet *)categories forBundleIdentifier:(NSString *)bundleID {
  dispatch_async(gQueue, ^{
    gCategories = [categories copy] ?: [NSSet set];
    SRSave();
  });
}

- (void)addNotificationRequest:(UNNotificationRequest *)request forBundleIdentifier:(NSString *)bundleID withCompletionHandler:(void (^)(NSError *))done {
  dispatch_async(gQueue, ^{
    if (!SRAllowed()) {
      BOOL denied = SRStatus() == UNAuthorizationStatusDenied;
      if (!request.trigger) {
        SRDeliver([UNNotification notificationWithRequest:request date:[NSDate date]], ^(NSNumber *presented) {});   // iOS asks the app even so
      }
      done([NSError errorWithDomain:UNErrorDomain code:2003 userInfo:@{   // word for word
        NSLocalizedDescriptionKey: @"Repository could not save notification. Source is not authorized.",
        @"UNAuthorizationStatus": denied ? @"Denied" : @"NotDetermined",
      }]);
      return;
    }
    if (request.trigger) {
      gPending[request.identifier] = request;
      gSince[request.identifier] = [NSDate date];
      SRSave();
      SRSchedule();
    } else {
      SRDeliver([UNNotification notificationWithRequest:request date:[NSDate date]], ^(NSNumber *presented) {});
    }
    done(nil);
  });
}
- (void)setNotificationRequests:(NSArray *)requests forBundleIdentifier:(NSString *)bundleID completionHandler:(void (^)(NSError *))done {
  dispatch_async(gQueue, ^{
    [gPending removeAllObjects];
    [gSince removeAllObjects];
    for (UNNotificationRequest *request in requests) {
      gPending[request.identifier] = request;
      gSince[request.identifier] = [NSDate date];
    }
    SRSave();
    SRSchedule();
    done(nil);
  });
}
- (void)setNotificationRequests:(NSArray *)requests forBundleIdentifier:(NSString *)bundleID {
  [self setNotificationRequests:requests forBundleIdentifier:bundleID completionHandler:^(NSError *error) {}];
}
- (void)replaceContentForRequestWithIdentifier:(NSString *)identifier bundleIdentifier:(NSString *)bundleID replacementContent:(UNNotificationContent *)content completionHandler:(void (^)(NSError *))done {
  dispatch_async(gQueue, ^{
    UNNotificationRequest *request = gPending[identifier];
    if (request) {
      gPending[identifier] = [UNNotificationRequest requestWithIdentifier:identifier content:content trigger:request.trigger];
    }
    for (NSUInteger i = 0; i < gDelivered.count; i++) {
      UNNotification *n = gDelivered[i];
      if ([n.request.identifier isEqual:identifier]) {
        gDelivered[i] = [UNNotification notificationWithRequest:[UNNotificationRequest requestWithIdentifier:identifier content:content trigger:n.request.trigger] date:n.date];
      }
    }
    SRSave();
    done(nil);
  });
}
- (void)getPendingNotificationRequestsForBundleIdentifier:(NSString *)bundleID withCompletionHandler:(void (^)(NSArray *))done {
  dispatch_async(gQueue, ^{
    done(gPending.allValues);
  });
}
- (void)removePendingNotificationRequestsWithIdentifiers:(NSArray *)identifiers forBundleIdentifier:(NSString *)bundleID completionHandler:(void (^)(BOOL, NSError *))done {
  dispatch_async(gQueue, ^{
    [gPending removeObjectsForKeys:identifiers];
    [gSince removeObjectsForKeys:identifiers];
    SRSave();
    SRSchedule();
    done(YES, nil);
  });
}
- (void)removeSimilarNotificationRequests:(NSArray *)requests forBundleIdentifier:(NSString *)bundleID completionHandler:(void (^)(BOOL, NSError *))done {
  [self removePendingNotificationRequestsWithIdentifiers:[requests valueForKey:@"identifier"] forBundleIdentifier:bundleID completionHandler:done];
}
- (void)removeAllPendingNotificationRequestsForBundleIdentifier:(NSString *)bundleID completionHandler:(void (^)(BOOL, NSError *))done {
  [self setNotificationRequests:@[] forBundleIdentifier:bundleID completionHandler:^(NSError *error) {
    done(YES, nil);
  }];
}
- (void)getDeliveredNotificationsForBundleIdentifier:(NSString *)bundleID withCompletionHandler:(void (^)(NSArray *))done {
  dispatch_async(gQueue, ^{
    done(gDelivered.reverseObjectEnumerator.allObjects);
  });
}
- (void)removeDeliveredNotificationsWithIdentifiers:(NSArray *)identifiers forBundleIdentifier:(NSString *)bundleID completionHandler:(void (^)(BOOL, NSError *))done {
  dispatch_async(gQueue, ^{
    SRForget(identifiers);
    done(YES, nil);
  });
}
- (void)removeAllDeliveredNotificationsForBundleIdentifier:(NSString *)bundleID completionHandler:(void (^)(BOOL, NSError *))done {
  dispatch_async(gQueue, ^{
    [gDelivered removeAllObjects];
    gBanner = nil;
    SRSave();
    done(YES, nil);
  });
}

- (void)getBadgeNumberForBundleIdentifier:(NSString *)bundleID withCompletionHandler:(void (^)(NSNumber *))done {
  dispatch_async(gQueue, ^{
    done(gBadge);
  });
}
- (void)setBadgeNumber:(NSNumber *)number forBundleIdentifier:(NSString *)bundleID withCompletionHandler:(void (^)(NSError *))done {
  dispatch_async(gQueue, ^{
    gBadge = number ?: @0;
    SRSave();
    done(nil);
  });
}
- (void)setBadgeCount:(NSNumber *)number forBundleIdentifier:(NSString *)bundleID withCompletionHandler:(void (^)(NSError *))done {
  [self setBadgeNumber:number forBundleIdentifier:bundleID withCompletionHandler:done];
}
- (void)setBadgeString:(NSString *)string forBundleIdentifier:(NSString *)bundleID withCompletionHandler:(void (^)(NSError *))done {
  [self setBadgeNumber:@(string.integerValue) forBundleIdentifier:bundleID withCompletionHandler:done];
}
@end

// ---------------------------------------------------------------- simrun push, notifications
static NSArray<NSString *> *SRNames(NSUInteger options) {
  NSMutableArray *names = [NSMutableArray array];
  NSArray *all = @[ @"badge", @"sound", @"alert", @"list", @"banner" ];
  for (NSUInteger i = 0; i < all.count; i++) {
    if (options & 1UL << i) {
      [names addObject:all[i]];
    }
  }
  return names;
}

static NSString *SRTime(NSDate *date) {
  return date ? [NSISO8601DateFormatter stringFromDate:date timeZone:NSTimeZone.localTimeZone formatOptions:NSISO8601DateFormatWithInternetDateTime] : nil;
}

static NSMutableDictionary *SRDescribe(UNNotificationRequest *request) {
  UNNotificationContent *c = request.content;
  NSMutableDictionary *d = [NSMutableDictionary dictionaryWithObject:request.identifier forKey:@"id"];
  d[@"title"] = c.title.length ? c.title : nil;
  d[@"subtitle"] = c.subtitle.length ? c.subtitle : nil;
  d[@"body"] = c.body.length ? c.body : nil;
  d[@"category"] = c.categoryIdentifier.length ? c.categoryIdentifier : nil;
  d[@"badge"] = c.badge;
  d[@"sound"] = c.sound ? @YES : nil;
  d[@"userInfo"] = c.userInfo.count && [NSJSONSerialization isValidJSONObject:c.userInfo] ? c.userInfo : nil;
  for (UNNotificationCategory *category in gCategories) {
    if ([category.identifier isEqual:c.categoryIdentifier] && category.actions.count) {
      d[@"actions"] = [category.actions valueForKey:@"identifier"];
    }
  }
  return d;
}

static void SRList(SRSystemReply reply) {
  dispatch_async(gQueue, ^{
    SRSchedule();
    NSMutableArray *pending = [NSMutableArray array], *delivered = [NSMutableArray array];
    for (UNNotificationRequest *request in gPending.allValues) {
      NSMutableDictionary *d = SRDescribe(request);
      d[@"next"] = SRTime(SRNextDate(request.identifier));
      d[@"repeats"] = request.trigger.repeats ? @YES : nil;
      [pending addObject:d];
    }
    [pending sortUsingDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"next" ascending:YES], [NSSortDescriptor sortDescriptorWithKey:@"id" ascending:YES] ]];
    for (UNNotification *n in gDelivered.reverseObjectEnumerator) {
      NSMutableDictionary *d = SRDescribe(n.request);
      d[@"date"] = SRTime(n.date);
      d[@"pushed"] = [n.request.trigger isKindOfClass:UNPushNotificationTrigger.class] ? @YES : nil;
      [delivered addObject:d];
    }
    NSString *status = @[ @"not asked", @"denied", @"allowed", @"provisional" ][SRStatus()];
    reply(@{ @"permission": status, @"badge": gBadge, @"pending": pending, @"delivered": delivered }, nil);
  });
}

// The response to `n` that `args` describe ({ action, text }), or what is wrong with them. On gQueue.
static UNNotificationResponse *SRResponse(UNNotification *n, NSDictionary *args, BOOL *foreground, NSString **error) {
  NSString *action = args[@"action"], *text = args[@"text"];
  *foreground = YES;
  if (!action && !text) {
    return [UNNotificationResponse responseWithNotification:n actionIdentifier:UNNotificationDefaultActionIdentifier];
  }
  NSArray<UNNotificationAction *> *actions = @[];
  NSString *categoryID = n.request.content.categoryIdentifier;
  for (UNNotificationCategory *category in gCategories) {
    if ([category.identifier isEqual:categoryID]) {
      actions = category.actions;
      if ([action isEqual:@"dismiss"]) {
        if (!(category.options & UNNotificationCategoryOptionCustomDismissAction)) {
          *error = [NSString stringWithFormat:@"iOS doesn't tell the app when a notification of the category %@ is dismissed (no customDismissAction)", categoryID];
          return nil;
        }
        *foreground = NO;
        return [UNNotificationResponse responseWithNotification:n actionIdentifier:UNNotificationDismissActionIdentifier];
      }
    }
  }
  for (UNNotificationAction *a in actions) {
    BOOL takesText = [a isKindOfClass:UNTextInputNotificationAction.class];
    if (action ? [a.identifier isEqual:action] || [a.title isEqual:action] : takesText) {
      if (text && !takesText) {
        *error = [NSString stringWithFormat:@"The action %@ takes no text", a.identifier];
        return nil;
      }
      *foreground = (a.options & UNNotificationActionOptionForeground) != 0;
      return takesText ? [UNTextInputNotificationResponse responseWithNotification:n actionIdentifier:a.identifier userText:text ?: @""]
                       : [UNNotificationResponse responseWithNotification:n actionIdentifier:a.identifier];
    }
  }
  *error = [NSString stringWithFormat:@"The notification has no action %@ (category %@: %@)", action ?: @"that takes text", categoryID.length ? categoryID : @"none",
                                      actions.count ? [[actions valueForKey:@"identifier"] componentsJoinedByString:@", "] : @"no actions"];
  return nil;
}

static UNNotification *SRFind(NSString *identifier) {   // the latest without one
  UNNotification *found = !identifier || [gBanner.request.identifier isEqual:identifier] ? gBanner : nil;
  for (UNNotification *n in gDelivered) {
    if ((!identifier || [n.request.identifier isEqual:identifier]) && (!found || [n.date compare:found.date] != NSOrderedAscending)) {
      found = n;
    }
  }
  return found;
}

// The action that hands the app the user's response to a notification, for a running app or as it is launched. On gQueue.
static id SRTapAction(UNNotification *n, NSDictionary *args, BOOL *foreground, NSString **error, dispatch_block_t handled) {
  UNNotificationResponse *response = SRResponse(n, args, foreground, error);
  if (!response) {
    return nil;
  }
  SRForget(@[ n.request.identifier ]);
  return [[NSClassFromString(@"UISNotificationResponseAction") alloc] initWithResponse:response withHandler:^(id r) {
    handled();
  }];
}
static void SRTap(UNNotification *n, NSDictionary *args, SRSystemReply reply) {
  NSString *error = nil;
  BOOL foreground = NO;
  __block int left = 2;   // the scene has moved, the app has handled the response
  dispatch_block_t one = ^{
    dispatch_async(gQueue, ^{
      if (--left == 0) {
        reply(@{ @"id": n.request.identifier }, nil);
      }
    });
  };
  id action = SRTapAction(n, args, &foreground, &error, one);
  if (action) {
    SRDeliverAction(action, foreground, one);
  } else {
    reply(nil, error);
  }
}

static NSString *const kHidden = @"There is nothing to tap: the app was in front and didn't have the notification shown as a banner or in the list. Put it in the background first";
static NSString *const kNoAlert = @"The payload has no alert to tap";
static NSString *SRNotShown(void) {   // why nothing of a notification is shown, nil if it is
  return SRAllowed() ? nil : [NSString stringWithFormat:@"Not shown: notifications are %@. Allow them with: simrun privacy %@ grant notifications",
                                                        SRStatus() == UNAuthorizationStatusDenied ? @"denied" : @"not allowed yet (the app hasn't asked)", NSBundle.mainBundle.bundleIdentifier];
}
static NSString *const kNothing = @"The payload has nothing to show and isn't content-available: iOS would drop it";
static UNNotification *SRPushed(NSDictionary *payload, NSString **error) {
  if (![payload isKindOfClass:NSDictionary.class] || ![payload[@"aps"] isKindOfClass:NSDictionary.class]) {
    *error = @"A push payload is a JSON object with an \"aps\" object in it";
    return nil;
  }
  UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:NSUUID.UUID.UUIDString pushPayload:payload bundleIdentifier:NSBundle.mainBundle.bundleIdentifier];
  if (!request) {
    *error = kNothing;
    return nil;
  }
  return [UNNotification notificationWithRequest:request date:[NSDate date]];
}

static BOOL SRTakesPushesInBackground(void) {
  return [[NSBundle.mainBundle objectForInfoDictionaryKey:@"UIBackgroundModes"] containsObject:@"remote-notification"];
}

// A push: shown (or handed to the app in front) if it has something to show, then given to the app to fetch for if it is
// content-available. The Simulator does only the first with a payload from simctl.
static void SRPush(NSDictionary *args, SRSystemReply reply) {
  NSString *error = nil;
  NSDictionary *payload = args[@"payload"];
  UNNotification *n = SRPushed(payload, &error);
  if (!n) {
    reply(nil, error);
    return;
  }
  NSMutableDictionary *result = [NSMutableDictionary dictionaryWithObject:n.request.identifier forKey:@"id"];
  UNNotificationContent *c = n.request.content;
  BOOL fetches = [payload[@"aps"][@"content-available"] integerValue] == 1;
  if (!fetches && !SRIsVisible(c) && !c.badge && !c.sound) {
    reply(nil, kNothing);
    return;
  }
  dispatch_block_t fetch = ^{
    if (!fetches) {
      reply(result, nil);
      return;
    }
    if (!SRTakesPushesInBackground()) {
      result[@"note"] = @"Not handed over to fetch: the app doesn't have the background mode remote-notification";
      reply(result, nil);
      return;
    }
    __block BOOL replied = NO;
    void (^once)(NSString *) = ^(NSString *how) {
      dispatch_async(gQueue, ^{
        if (!replied) {
          replied = YES;
          result[@"fetch"] = how;
          reply(result, nil);
        }
      });
    };
    SRDeliverAction([[NSClassFromString(@"UISHandleRemoteNotificationAction") alloc] initWithRemoteNotificationPayload:payload withHandler:^(id r) {
      once(@"done");
    }], NO, nil);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), gQueue, ^{
      once(@"the app didn't call the completion handler within 30 s");
    });
  };
  if (!SRIsVisible(c) && !c.badge && !c.sound) {
    fetch();
    return;
  }
  SRDeliver(n, ^(NSNumber *presented) {
    result[@"presented"] = presented ? SRNames(presented.unsignedIntegerValue) : nil;
    BOOL taps = [args[@"tap"] boolValue];
    if (!SRAllowed()) {
      if (taps) {
        reply(nil, SRNotShown());
        return;
      }
      result[@"note"] = SRNotShown();
    } else if (taps) {
      if (SRFind(n.request.identifier)) {
        SRTap(n, args, reply);
      } else {
        reply(nil, kHidden);
      }
      return;
    }
    fetch();
  });
}

// ---------------------------------------------------------------- registering for remote notifications
// UIKit registers through PushKit, with this service of usernotificationsd's, and gets pushes to fetch for by it too.
@interface SRRemoteNotificationService : NSObject
@property (weak) NSXPCConnection *connection;
@end
@interface NSObject (SRRemoteNotificationClient)
- (void)didReceiveDeviceToken:(NSData *)token forBundleIdentifier:(NSString *)bundleID;
@end
@implementation SRRemoteNotificationService
- (void)requestTokenForRemoteNotificationsForBundleIdentifier:(NSString *)bundleID withCompletionHandler:(void (^)(BOOL, NSError *))done {
  if (!SRAppEntitlements()[@"aps-environment"]) {
    done(NO, [NSError errorWithDomain:NSCocoaErrorDomain code:3000 userInfo:@{
      NSLocalizedDescriptionKey: @"no valid “aps-environment” entitlement string found for application"
    }]);
    return;
  }
  // made up, but the same for an app and profile each time. No push service knows it: `simrun push` takes none
  NSData *who = [NSHomeDirectory() dataUsingEncoding:NSUTF8StringEncoding];
  NSMutableData *token = [NSMutableData dataWithLength:CC_SHA256_DIGEST_LENGTH];
  CC_SHA256(who.bytes, (CC_LONG)who.length, token.mutableBytes);
  done(YES, nil);
  [self.connection.remoteObjectProxy didReceiveDeviceToken:token forBundleIdentifier:bundleID];
}
- (void)invalidateTokenForRemoteNotificationsForBundleIdentifier:(NSString *)bundleID {
}
- (void)getAllowsRemoteNotificationsForBundleIdentifier:(NSString *)bundleID withCompletionHandler:(void (^)(BOOL))done {
  done(YES);
}
@end

void SRNotificationsStart(void) {
  gQueue = dispatch_queue_create("dev.simrun.system.notifications", DISPATCH_QUEUE_SERIAL);
  SRTCCRegister(&kNotifications);
  dispatch_async(gQueue, ^{
    SRLoad();
    SRSchedule();
  });
  [NSNotificationCenter.defaultCenter addObserverForName:NSSystemTimeZoneDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    dispatch_async(gQueue, ^{
      SRTimeZoneChanged();
    });
  }];
  SRStandInFor(@"com.apple.usernotifications.listener", ^(NSXPCConnection *connection) {
    Class interfaces = NSClassFromString(@"UNUserNotificationService");
    connection.exportedInterface = [interfaces serverInterface];
    connection.remoteObjectInterface = [interfaces clientInterface];
    connection.exportedObject = [SRNotificationService new];
  });
  SRStandInFor(@"com.apple.usernotifications.remotenotificationservice", ^(NSXPCConnection *connection) {
    SRRemoteNotificationService *service = [SRRemoteNotificationService new];
    service.connection = connection;
    connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:objc_getProtocol("PKUserNotificationServerRemoteNotificationXPCServer")];
    connection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:objc_getProtocol("PKUserNotificationServerRemoteNotificationXPCClient")];
    connection.exportedObject = service;
  });

  SRSystemOn(@"push", ^(NSDictionary *args, SRSystemReply reply) {
    dispatch_async(gQueue, ^{
      SRPush(args, reply);
    });
  });
  SRSystemOn(@"notifications", ^(NSDictionary *args, SRSystemReply reply) {
    SRList(reply);
  });
  SRSystemOn(@"notifications-tap", ^(NSDictionary *args, SRSystemReply reply) {
    dispatch_async(gQueue, ^{
      SRSchedule();
      UNNotification *n = SRFind(args[@"id"]);
      if (n) {
        SRTap(n, args, reply);
      } else {
        reply(nil, args[@"id"] ? [NSString stringWithFormat:@"No delivered notification %@", args[@"id"]] : @"No notification has been delivered, or the app in front didn't have it shown");
      }
    });
  });
  SRSystemOn(@"notifications-deliver", ^(NSDictionary *args, SRSystemReply reply) {   // a pending one, before its time
    dispatch_async(gQueue, ^{
      UNNotificationRequest *request = args[@"id"] ? gPending[args[@"id"]] : nil;
      if (!request) {
        reply(nil, [NSString stringWithFormat:@"No pending notification %@", args[@"id"] ?: @"without an id"]);
        return;
      }
      if (SRNotShown()) {
        reply(nil, SRNotShown());
        return;
      }
      if (!request.trigger.repeats) {
        [gPending removeObjectForKey:request.identifier];
        [gSince removeObjectForKey:request.identifier];
        SRSave();
      }
      SRDeliver([UNNotification notificationWithRequest:request date:[NSDate date]], ^(NSNumber *presented) {
        reply(presented ? @{ @"id": request.identifier, @"presented": SRNames(presented.unsignedIntegerValue) } : @{ @"id": request.identifier }, nil);
      });
    });
  });
  SRSystemOn(@"notifications-clear", ^(NSDictionary *args, SRSystemReply reply) {
    dispatch_async(gQueue, ^{
      [gDelivered removeAllObjects];
      gBanner = nil;
      [gPending removeAllObjects];
      [gSince removeAllObjects];
      gBadge = @0;
      SRSave();
      SRSchedule();
      reply(nil, nil);
    });
  });
  // an app that isn't running, launched by a tap
  void (^launch)(NSDictionary *, UNNotification *(^)(NSString **), SRSystemMade) = ^(NSDictionary *args, UNNotification *(^find)(NSString **), SRSystemMade made) {
    dispatch_async(gQueue, ^{
      NSString *error = nil;
      BOOL foreground = NO;
      UNNotification *n = find(&error);
      id action = n ? SRTapAction(n, args, &foreground, &error, ^{}) : nil;
      made(action, error);
    });
  };
  SRSystemOnLaunch(@"push", ^(NSDictionary *args, SRSystemMade made) {
    launch(args, ^(NSString **error) {
      UNNotification *n = SRPushed(args[@"payload"], error);
      *error = n ? SRNotShown() ?: SRIsVisible(n.request.content) ? nil : kNoAlert : *error;
      return *error ? nil : n;
    }, made);
  });
  SRSystemOnLaunch(@"notifications-tap", ^(NSDictionary *args, SRSystemMade made) {
    launch(args, ^(NSString **error) {
      UNNotification *n = SRFind(args[@"id"]);
      *error = n ? nil : @"No such notification has been delivered";
      return n;
    }, made);
  });
}
