// SystemUIKit — what iOS does to an app (docs/system.md), as a UIKit scene delegate sees it: a line on stdout for each
// (and in the unified log, to compare with the Simulator: log stream --predicate 'subsystem == "event"').
#import <UIKit/UIKit.h>
#include <os/log.h>

static void Event(NSString *format, ...) {
  va_list ap;
  va_start(ap, format);
  NSString *line = [[NSString alloc] initWithFormat:format arguments:ap];
  va_end(ap);
  printf("event: %s\n", line.UTF8String);
  os_log(os_log_create("event", "event"), "%{public}@", line);
  fflush(stdout);
}

@interface SceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end
@implementation SceneDelegate
- (void)opened:(NSSet<UIOpenURLContext *> *)contexts how:(NSString *)how {
  for (UIOpenURLContext *c in contexts) {
    Event(@"%@ url %@ from %@", how, c.URL.absoluteString, c.options.sourceApplication);
  }
}
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
  Event(@"connect");
  [self opened:options.URLContexts how:@"connect"];
  for (NSUserActivity *a in options.userActivities) {
    Event(@"connect link %@", a.webpageURL.absoluteString);
  }
  self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
  self.window.rootViewController = [UIViewController new];
  self.window.rootViewController.view.backgroundColor = UIColor.whiteColor;
  [self.window makeKeyAndVisible];
}
- (void)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)contexts {
  [self opened:contexts how:@"open"];
}
- (void)scene:(UIScene *)scene continueUserActivity:(NSUserActivity *)activity {
  Event(@"continue link %@", activity.webpageURL.absoluteString);
}
- (void)sceneWillResignActive:(UIScene *)scene {
  Event(@"will resign active");
}
- (void)sceneDidEnterBackground:(UIScene *)scene {
  Event(@"did enter background");
}
- (void)sceneWillEnterForeground:(UIScene *)scene {
  Event(@"will enter foreground");
}
- (void)sceneDidBecomeActive:(UIScene *)scene {
  Event(@"did become active");
}
@end

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@end
@implementation AppDelegate
- (UISceneConfiguration *)application:(UIApplication *)app configurationForConnectingSceneSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
  UISceneConfiguration *c = [UISceneConfiguration configurationWithName:nil sessionRole:session.role];
  c.delegateClass = SceneDelegate.class;
  return c;
}
- (void)openURL:(NSString *)text onlyUniversal:(BOOL)onlyUniversal {
  [UIApplication.sharedApplication openURL:[NSURL URLWithString:text] options:@{ UIApplicationOpenURLOptionUniversalLinksOnly: @(onlyUniversal) } completionHandler:^(BOOL opened) {
    Event(@"opened %d", opened);
  }];
}
- (void)applicationWillTerminate:(UIApplication *)app {
  Event(@"will terminate");
}
@end

int main(int argc, char **argv) {
  @autoreleasepool {
    return UIApplicationMain(argc, argv, nil, NSStringFromClass(AppDelegate.class));
  }
}
