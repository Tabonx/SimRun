// viewservices — system screens that live in a process of their own on iOS, run in the app instead: Safari's, which
// SFSafariViewController and ASWebAuthenticationSession show. The class the service would run is in the framework the
// app has loaded, so it is made here and put into the remote view controller, and the two are each other's proxies.
// What a script or a snapshot sees of it is then like the app's own screens.
#import <UIKit/UIKit.h>
#import "hook.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import "app.h"
#import "system/system.h"

@interface NSObject (SRViewServices)
+ (NSUserDefaults *)safari_browserDefaults;
- (void)safari_registerMobileSafariDefaults;
+ (instancetype)emptyInvocation;
@end

// The other side as XPC gives it: messages arrive later, on the main thread, and nothing is returned.
@interface SRSide : NSProxy
@end
@implementation SRSide {
  __weak UIViewController *_target;
}
+ (instancetype)of:(UIViewController *)target {
  SRSide *side = [self alloc];
  side->_target = target;
  return side;
}
- (NSMethodSignature *)methodSignatureForSelector:(SEL)selector {
  return [_target methodSignatureForSelector:selector] ?: [NSMethodSignature signatureWithObjCTypes:"v@:"];
}
- (void)forwardInvocation:(NSInvocation *)call {
  UIViewController *target = _target;
  [call retainArguments];
  dispatch_async(dispatch_get_main_queue(), ^{
    if ([target respondsToSelector:call.selector]) {
      [call invokeWithTarget:target];
    } else {
      SYSVLOG("%s doesn't take %s", object_getClassName(target), sel_getName(call.selector));
    }
  });
}
- (BOOL)respondsToSelector:(SEL)selector {
  return [_target respondsToSelector:selector];
}
@end

static char kService, kProxy;

// `base` with these methods, as a class of its own, so other remote view controllers keep theirs.
static Class SRSubclass(Class base, void (*add)(Class c)) {
  NSString *name = [@"SimRun_" stringByAppendingString:NSStringFromClass(base)];
  Class c = NSClassFromString(name);
  if (!c) {
    c = objc_allocateClassPair(base, name.UTF8String, 0);
    add(c);
    objc_registerClassPair(c);
  }
  return c;
}
static void SRTalkTo(Class c, SEL proxy, SEL proxyWithErrorHandler) {
  SRReplace(c, proxy, ^id(id self) {
    return objc_getAssociatedObject(self, &kProxy);
  });
  SRReplace(c, proxyWithErrorHandler, ^id(id self, id handler) {
    return objc_getAssociatedObject(self, &kProxy);
  });
}
static void SRShowService(Class c) {
  SRTalkTo(c, sel_registerName("serviceViewControllerProxy"), sel_registerName("serviceViewControllerProxyWithErrorHandler:"));
  __block void (*viewDidLoad)(id, SEL) = (void *)SRReplace(c, @selector(viewDidLoad), ^(UIViewController *self) {
    viewDidLoad(self, @selector(viewDidLoad));
    UIViewController *service = objc_getAssociatedObject(self, &kService);
    [self addChildViewController:service];
    service.view.frame = self.view.bounds;
    service.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:service.view];
    [service didMoveToParentViewController:self];
  });
}
static void SRHostService(Class c) {
  SRTalkTo(c, sel_registerName("_remoteViewControllerProxy"), sel_registerName("_remoteViewControllerProxyWithErrorHandler:"));
  SRReplace(c, sel_registerName("_hostApplicationBundleIdentifier"), ^NSString *(id self) {
    return NSBundle.mainBundle.bundleIdentifier;
  });
  SRReplace(c, sel_registerName("_hostProcessIdentifier"), ^pid_t(id self) {
    return getpid();
  });
  SRReplace(c, sel_registerName("_hostAuditToken"), ^audit_token_t(id self) {
    audit_token_t token = {0};
    mach_msg_type_number_t n = TASK_AUDIT_TOKEN_COUNT;
    task_info(mach_task_self(), TASK_AUDIT_TOKEN, (task_info_t)&token, &n);
    return token;
  });
}
// Safari asks through SpringBoard whether an app may sign in with a website; here it is an alert in the app.
// Its responses are CFUserNotification's: 0 for the default button, 1 for the alternate one, 2 for the other.
static char kWindow;
static void SRScheduleAlert(id self, void (^completion)(NSUInteger response)) {
  NSString *(^text)(NSString *) = ^(NSString *key) {
    return (NSString *)[self valueForKey:key];
  };
  UIAlertController *alert = [UIAlertController alertControllerWithTitle:text(@"_title") message:text(@"_message") preferredStyle:UIAlertControllerStyleAlert];
  void (^add)(NSString *, UIAlertActionStyle, NSUInteger) = ^(NSString *title, UIAlertActionStyle style, NSUInteger response) {
    if (title) {
      [alert addAction:[UIAlertAction actionWithTitle:title style:style handler:^(UIAlertAction *action) {
        objc_setAssociatedObject(self, &kWindow, nil, OBJC_ASSOCIATION_RETAIN);
        completion(response);
      }]];
    }
  };
  add(text(@"_negativeButtonTitle"), UIAlertActionStyleCancel, 1);
  add(text(@"_alternateButtonTitle"), UIAlertActionStyleDefault, 2);
  add(text(@"_affirmativeButtonTitle"), UIAlertActionStyleDefault, 0);
  for (UIWindowScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if ([scene isKindOfClass:UIWindowScene.class]) {
      UIWindow *window = [[UIWindow alloc] initWithWindowScene:scene];
      window.windowLevel = UIWindowLevelAlert;
      window.accessibilityViewIsModal = YES;
      window.rootViewController = [UIViewController new];
      [window makeKeyAndVisible];
      objc_setAssociatedObject(self, &kWindow, window, OBJC_ASSOCIATION_RETAIN);
      [window.rootViewController presentViewController:alert animated:YES completion:nil];
      return;
    }
  }
}
static void SRSafariLoaded(void) {
  static BOOL loaded;
  if (loaded || !SRReplace(NSClassFromString(@"SFSystemAlert"), sel_registerName("scheduleWithCompletionBlock:"), ^(id self, void (^completion)(NSUInteger response)) {
        SRScheduleAlert(self, completion);
      })) {
    return;
  }
  loaded = YES;
  [[NSUserDefaults safari_browserDefaults] safari_registerMobileSafariDefaults];   // as its service's main does: JavaScript is on…
  SRReplace(object_getClass(NSClassFromString(@"SFSystemAlert")), sel_registerName("_displayNameForBundleID:"), ^NSString *(Class self, NSString *bundleID) { // LaunchServices knows no apps here
    NSBundle *app = NSBundle.mainBundle;
    id name = [app objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?: [app objectForInfoDictionaryKey:@"CFBundleName"];
    return name ?: bundleID;
  });
  // swcd knows this on iOS: an https callback is only for a domain the app is associated with.
  SRReplace(object_getClass(NSXPCConnection.class), sel_registerName("safari_applicationWithAuditToken:hasApprovedWebCredentialsDomainAssociationForDomain:"),
            ^BOOL(Class self, audit_token_t token, NSString *host) {
              return SRIsAssociated(@"webcredentials", host);
            });
}

static id SRRunService(Class remote, Class class, void (^handler)(id remote, NSError *error)) {
  SRSafariLoaded();
  Class remoteClass = SRSubclass(remote, SRShowService);
  Class serviceClass = SRSubclass(class, SRHostService);
  dispatch_async(dispatch_get_main_queue(), ^{
    UIViewController *service = [[serviceClass alloc] initWithNibName:nil bundle:nil];
    [service loadViewIfNeeded];   // as UIKit does in a service before the app can send it anything
    UIViewController *controller = [[remoteClass alloc] initWithNibName:nil bundle:nil];
    objc_setAssociatedObject(controller, &kService, service, OBJC_ASSOCIATION_RETAIN);
    objc_setAssociatedObject(controller, &kProxy, [SRSide of:service], OBJC_ASSOCIATION_RETAIN);
    objc_setAssociatedObject(service, &kProxy, [SRSide of:controller], OBJC_ASSOCIATION_RETAIN);
    SYSVLOG("%s runs in the app", class_getName(class));
    handler(controller, nil);
  });
  return [NSClassFromString(@"_UIAsyncInvocation") emptyInvocation];   // would cancel the request
}

void SRViewServicesStart(void) {
  SEL request = sel_registerName("requestViewController:fromServiceWithBundleIdentifier:connectionHandler:");
  __block id (*original)(id, SEL, NSString *, NSString *, id);
  original = (void *)SRReplace(object_getClass(NSClassFromString(@"_UIRemoteViewController")), request, ^id(Class self, NSString *name, NSString *bundleID, void (^handler)(id remote, NSError *error)) {
    Class class = [bundleID isEqual:@"com.apple.SafariViewService"] ? NSClassFromString(name) : nil;
    return class ? SRRunService(self, class, handler) : original(self, request, name, bundleID, handler);
  });
}
