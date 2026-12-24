// viewservices — system screens that live in a process of their own on iOS, run in the app instead: Safari's, which
// SFSafariViewController and ASWebAuthenticationSession show. The class the service would run is in the framework the
// app has loaded, so it is made here and put into the remote view controller, and the two are each other's proxies.
// What a script or a snapshot sees of it is then like the app's own screens.
#import <UIKit/UIKit.h>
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

static id sr_proxy(UIViewController *self, SEL _cmd) {
  return objc_getAssociatedObject(self, &kProxy);
}
static id sr_proxyWithErrorHandler(UIViewController *self, SEL _cmd, id handler) {
  return objc_getAssociatedObject(self, &kProxy);
}
static id sr_hostBundleIdentifier(UIViewController *self, SEL _cmd) {
  return NSBundle.mainBundle.bundleIdentifier;
}
static pid_t sr_hostPid(UIViewController *self, SEL _cmd) {
  return getpid();
}
static audit_token_t sr_hostAuditToken(UIViewController *self, SEL _cmd) {
  audit_token_t token = {0};
  mach_msg_type_number_t n = TASK_AUDIT_TOKEN_COUNT;
  task_info(mach_task_self(), TASK_AUDIT_TOKEN, (task_info_t)&token, &n);
  return token;
}
static void sr_remoteViewDidLoad(UIViewController *self, SEL _cmd) {
  struct objc_super up = { self, class_getSuperclass(object_getClass(self)) };
  ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&up, _cmd);
  UIViewController *service = objc_getAssociatedObject(self, &kService);
  [self addChildViewController:service];
  service.view.frame = self.view.bounds;
  service.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  [self.view addSubview:service.view];
  [service didMoveToParentViewController:self];
}

// `base` with these methods, as a class of its own, so other remote view controllers keep theirs.
static Class SRSubclass(Class base, void (^add)(Class c)) {
  NSString *name = [@"SimRun_" stringByAppendingString:NSStringFromClass(base)];
  Class c = NSClassFromString(name);
  if (!c) {
    c = objc_allocateClassPair(base, name.UTF8String, 0);
    add(c);
    objc_registerClassPair(c);
  }
  return c;
}
static void SRAdd(Class c, NSString *selector, IMP imp) {
  SEL sel = NSSelectorFromString(selector);
  Method m = class_getInstanceMethod(c, sel);
  if (m) {
    class_addMethod(c, sel, imp, method_getTypeEncoding(m));
  } else {
    SYSLOG("%s has no %s", class_getName(c), selector.UTF8String);
  }
}

// Safari asks through SpringBoard whether an app may sign in with a website; here it is an alert in the app.
// Its responses are CFUserNotification's: 0 for the default button, 1 for the alternate one, 2 for the other.
static char kWindow;
static void sr_scheduleAlert(id self, SEL _cmd, void (^completion)(NSUInteger response)) {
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
static NSString *sr_displayName(Class self, SEL _cmd, NSString *bundleID) {   // LaunchServices knows no apps here
  NSBundle *app = NSBundle.mainBundle;
  return [app objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?: [app objectForInfoDictionaryKey:@"CFBundleName"] ?: bundleID;
}

// swcd knows this on iOS: an https callback is only for a domain the app is associated with.
static BOOL sr_approvedForDomain(Class self, SEL _cmd, audit_token_t token, NSString *host) {
  return SRIsAssociated(@"webcredentials", host);
}

static void SRSafariLoaded(void) {
  Method m = class_getInstanceMethod(NSClassFromString(@"SFSystemAlert"), NSSelectorFromString(@"scheduleWithCompletionBlock:"));
  if (m && method_getImplementation(m) != (IMP)sr_scheduleAlert) {
    method_setImplementation(m, (IMP)sr_scheduleAlert);
    [[NSUserDefaults safari_browserDefaults] safari_registerMobileSafariDefaults];   // as its service's main does: JavaScript is on…
    Method name = class_getClassMethod(NSClassFromString(@"SFSystemAlert"), NSSelectorFromString(@"_displayNameForBundleID:"));
    if (name) {
      method_setImplementation(name, (IMP)sr_displayName);
    }
    Method approved = class_getClassMethod(NSXPCConnection.class, NSSelectorFromString(@"safari_applicationWithAuditToken:hasApprovedWebCredentialsDomainAssociationForDomain:"));
    if (approved) {
      method_setImplementation(approved, (IMP)sr_approvedForDomain);
    }
  }
}

static IMP gOrigRequest;
static id sr_requestViewController(Class self, SEL _cmd, NSString *name, NSString *bundleID, void (^handler)(id remote, NSError *error)) {
  Class class = [bundleID isEqual:@"com.apple.SafariViewService"] ? NSClassFromString(name) : nil;
  if (!class) {
    return ((id (*)(id, SEL, id, id, id))gOrigRequest)(self, _cmd, name, bundleID, handler);
  }
  SRSafariLoaded();
  Class remoteClass = SRSubclass(self, ^(Class c) {
    SRAdd(c, @"serviceViewControllerProxy", (IMP)sr_proxy);
    SRAdd(c, @"serviceViewControllerProxyWithErrorHandler:", (IMP)sr_proxyWithErrorHandler);
    SRAdd(c, @"viewDidLoad", (IMP)sr_remoteViewDidLoad);
  });
  Class serviceClass = SRSubclass(class, ^(Class c) {
    SRAdd(c, @"_remoteViewControllerProxy", (IMP)sr_proxy);
    SRAdd(c, @"_remoteViewControllerProxyWithErrorHandler:", (IMP)sr_proxyWithErrorHandler);
    SRAdd(c, @"_hostApplicationBundleIdentifier", (IMP)sr_hostBundleIdentifier);
    SRAdd(c, @"_hostProcessIdentifier", (IMP)sr_hostPid);
    SRAdd(c, @"_hostAuditToken", (IMP)sr_hostAuditToken);
  });
  dispatch_async(dispatch_get_main_queue(), ^{
    UIViewController *service = [[serviceClass alloc] initWithNibName:nil bundle:nil];
    [service loadViewIfNeeded];   // as UIKit does in a service before the app can send it anything
    UIViewController *remote = [[remoteClass alloc] initWithNibName:nil bundle:nil];
    objc_setAssociatedObject(remote, &kService, service, OBJC_ASSOCIATION_RETAIN);
    objc_setAssociatedObject(remote, &kProxy, [SRSide of:service], OBJC_ASSOCIATION_RETAIN);
    objc_setAssociatedObject(service, &kProxy, [SRSide of:remote], OBJC_ASSOCIATION_RETAIN);
    SYSVLOG("%s runs in the app", name.UTF8String);
    handler(remote, nil);
  });
  return [NSClassFromString(@"_UIAsyncInvocation") emptyInvocation];   // would cancel the request
}

// SharingUIService, an app, would draw the share sheet. ShareSheet can do it in the app, with what sharingd tells it.
static BOOL sr_useRemoteUIService(id self, SEL _cmd) {
  return NO;
}

void SRViewServicesStart(void) {
  Method sheet = class_getInstanceMethod(NSClassFromString(@"SHSheetContext"), NSSelectorFromString(@"useRemoteUIService"));
  if (sheet) {
    method_setImplementation(sheet, (IMP)sr_useRemoteUIService);
  }
  Method m = class_getClassMethod(NSClassFromString(@"_UIRemoteViewController"),
                                  NSSelectorFromString(@"requestViewController:fromServiceWithBundleIdentifier:connectionHandler:"));
  if (m) {
    gOrigRequest = method_setImplementation(m, (IMP)sr_requestViewController);
  }
}
