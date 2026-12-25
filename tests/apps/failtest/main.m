// FailTest — an app that fails as its first argument says, for tests/cli:
//   exit <n> | abort | exception   before it has drawn anything
//   blank                          runs, but never draws
//   later                          draws, and aborts a second after launch
// Without one it shows a label. A script aborts it with objc.send("FailTest", "abort").
#import <UIKit/UIKit.h>

@interface SceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end
@implementation SceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
  self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
  UILabel *label = [UILabel new];
  label.text = @"Still here";
  label.textAlignment = NSTextAlignmentCenter;
  self.window.rootViewController = [UIViewController new];
  self.window.rootViewController.view = label;
  [self.window makeKeyAndVisible];
}
@end

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@end
@implementation AppDelegate
- (UISceneConfiguration *)application:(UIApplication *)app configurationForConnectingSceneSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
  UISceneConfiguration *c = [[UISceneConfiguration alloc] initWithName:nil sessionRole:session.role];
  c.delegateClass = SceneDelegate.class;
  return c;
}
@end

@interface FailTest : NSObject
@end
@implementation FailTest
+ (void)abort {
  fprintf(stderr, "%s\n", [NSThread.callStackSymbols componentsJoinedByString:@"\n"].UTF8String);
  abort();
}
@end

int main(int argc, char **argv) {
  @autoreleasepool {
    NSString *how = argc > 1 ? @(argv[1]) : @"";
    fprintf(stderr, "FailTest: %s\n", how.UTF8String);
    if ([how isEqualToString:@"exit"]) {
      return argc > 2 ? atoi(argv[2]) : 1;
    }
    if ([how isEqualToString:@"abort"]) {
      abort();
    }
    if ([how isEqualToString:@"exception"]) {
      [NSException raise:NSInternalInconsistencyException format:@"FailTest was asked to throw"];
    }
    if ([how isEqualToString:@"blank"]) {
      sleep(1000);
    }
    if ([how isEqualToString:@"later"]) {
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        fprintf(stderr, "FailTest: aborting now\n");
        abort();
      });
    }
    return UIApplicationMain(argc, argv, nil, NSStringFromClass(AppDelegate.class));
  }
}
