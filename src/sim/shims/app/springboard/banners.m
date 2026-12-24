// banners — the runtime's own usernotificationsd and the server in SpringBoard ask for the app's permission and show its
// notifications. The records are system/notifications.m's: what is asked and shown here is what that one decides.
#import "springboard.h"
#include "spi.h"

@protocol SRNotificationServer
- (void)requestAuthorizationWithOptions:(NSUInteger)options forBundleIdentifier:(NSString *)bundleID completionHandler:(void (^)(BOOL, NSError *))done;
- (void)requestRemoveAuthorizationForBundleIdentifier:(NSString *)bundleID completionHandler:(void (^)(BOOL, NSError *))done;
- (void)getNotificationSettingsForBundleIdentifier:(NSString *)bundleID withCompletionHandler:(void (^)(UNNotificationSettings *))done;
- (void)setNotificationCategories:(NSSet *)categories forBundleIdentifier:(NSString *)bundleID;
- (void)addNotificationRequest:(UNNotificationRequest *)request forBundleIdentifier:(NSString *)bundleID withCompletionHandler:(void (^)(NSError *))done;
@end
@interface NSObject (SRNotificationService)
+ (NSXPCInterface *)serverInterface;
+ (NSXPCInterface *)clientInterface;
@end

#define SERVICE @"com.apple.usernotifications.listener"

static id<SRNotificationServer> Server(void (^failed)(NSError *error)) {
  static NSXPCConnection *connection;
  @synchronized (SERVICE) {
    if (!connection) {
      Class interfaces = NSClassFromString(@"UNUserNotificationService");
      connection = SRServiceConnection(SERVICE);
      connection.remoteObjectInterface = [interfaces serverInterface];
      connection.exportedInterface = [interfaces clientInterface];
      connection.exportedObject = [NSObject new];
      [connection resume];
    }
  }
  return [connection remoteObjectProxyWithErrorHandler:failed];
}

static pid_t gAsked, gAuthorized;   // the SpringBoard that was asked for the permission, and has given it

// The server says that the permission is removed a while before it is.
static void AuthorizeWhenRemoved(UNAuthorizationOptions options, void (^failed)(NSError *), void (^done)(BOOL granted)) {
  NSString *app = NSBundle.mainBundle.bundleIdentifier;
  [Server(failed) getNotificationSettingsForBundleIdentifier:app withCompletionHandler:^(UNNotificationSettings *settings) {
    if (settings.authorizationStatus != UNAuthorizationStatusNotDetermined) {
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        AuthorizeWhenRemoved(options, failed, done);
      });
      return;
    }
    [Server(failed) requestAuthorizationWithOptions:options forBundleIdentifier:app completionHandler:^(BOOL granted, NSError *why) {
      if (why) {
        SYSLOG("no permission for notifications: %s", why.description.UTF8String);
      }
      gAuthorized = granted ? gAsked : 0;
      done(granted);
    }];
  }];
}

void SRBannerAuthorize(UNAuthorizationOptions options, BOOL ask, void (^answer)(BOOL granted)) {
  SRSpringBoardAsks(ask);
  void (^done)(BOOL) = ^(BOOL granted) {
    SRSpringBoardAsks(NO);
    answer(granted);
  };
  void (^failed)(NSError *) = ^(NSError *error) {
    SYSLOG("usernotificationsd: %s", error.description.UTF8String);
    done(NO);
  };
  SRSpringBoardAsk(@"notifications", @{ @"ask": @(ask) }, ^(id value, NSString *error) {
    BOOL first = gAsked != SRSpringBoardPID();
    gAsked = SRSpringBoardPID();
    if (first) {
      AuthorizeWhenRemoved(options, failed, done);
      return;
    }
    [Server(failed) requestRemoveAuthorizationForBundleIdentifier:NSBundle.mainBundle.bundleIdentifier completionHandler:^(BOOL removed, NSError *problem) {
      AuthorizeWhenRemoved(options, failed, done);
    }];
  });
}

void SRBannerShow(UNNotificationRequest *request, NSSet<UNNotificationCategory *> *categories, UNAuthorizationOptions options) {
  if (!gAuthorized || gAuthorized != SRSpringBoardPID()) {
    SRBannerAuthorize(options, NO, ^(BOOL granted) {
      if (granted) {
        SRBannerShow(request, categories, options);
      }
    });
    return;
  }
  NSString *app = NSBundle.mainBundle.bundleIdentifier;
  id<SRNotificationServer> server = Server(^(NSError *error) {
    SYSLOG("usernotificationsd: %s", error.description.UTF8String);
  });
  [server setNotificationCategories:categories forBundleIdentifier:app];
  [server addNotificationRequest:[UNNotificationRequest requestWithIdentifier:request.identifier content:request.content trigger:nil]
             forBundleIdentifier:app withCompletionHandler:^(NSError *error) {
    if (error) {
      SYSLOG("no banner: %s", error.description.UTF8String);
    }
  }];
}
