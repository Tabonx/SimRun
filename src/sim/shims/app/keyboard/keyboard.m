// keyboard — see keyboard.h. UIKit draws the keyboard in the app, but by default into a scene that SpringBoard's keyboard
// arbiter gives it. Without that feature it uses a window of its own, whose CAContext SpringBoard shows above the app: here
// the render module does. The keyboard comes up when no hardware keyboard is attached (keyboard=software, hid).
#import "keyboard.h"
#import "hook.h"
#import "app.h"
#include "scenes/scenes.h"
#import <objc/runtime.h>
#include <mach/mach.h>

#define MANAGE_FLAGS_ALL 0xff

@interface UIWindow (SRKeyboard)
+ (NSArray<UIWindow *> *)allWindowsIncludingInternalWindows:(BOOL)internal onlyVisibleWindows:(BOOL)visible;
- (uint32_t)_contextId;
- (BOOL)_isRemoteKeyboardWindow;
@end
@interface UIWindowScene (SRKeyboard)
- (UIWindowScene *)_settingsScene;
- (UIEdgeInsets)_safeAreaInsetsForInterfaceOrientation:(UIInterfaceOrientation)orientation statusBarHidden:(BOOL)hidden;
- (UIEdgeInsets)_safeAreaInsetsForInterfaceOrientation:(UIInterfaceOrientation)orientation statusBarHidden:(BOOL)hidden statusBarAxis:(UIAxis)axis;
@end
@interface NSObject (SRKeyboard)
+ (id)identityForEmbeddedApplicationIdentifier:(NSString *)identifier;
+ (id)identifierWithPid:(int)pid;
+ (id)instanceWithIdentifier:(id)identifier identity:(id)identity;
+ (id)traitsWithScreen:(UIScreen *)screen orientation:(UIInterfaceOrientation)orientation ignoreRemoteKeyboard:(BOOL)ignore;
- (NSInteger)defaultLayoutClassForScreenTraits;
- (void)setLastTwoFingerTapTimestamp:(CFAbsoluteTime)time;
+ (UIEdgeInsets)deviceSpecificPaddingForInterfaceOrientation:(UIInterfaceOrientation)orientation layoutClass:(NSInteger)layoutClass inputMode:(id)mode;
+ (id)tokenFromAuditToken:(audit_token_t)token;
- (id)initWithInstance:(id)instance auditToken:(id)token bundleData:(id)data manageFlags:(unsigned char)flags
    beforeTranslocationBundlePath:(NSString *)path executablePath:(NSString *)executable cache:(id)cache;
@end

static __weak UIWindow *gWindow;
UIWindow *SRKeyboardWindow(void) {
  return gWindow;
}

static BOOL sr_no(id self, SEL _cmd) {
  return NO;
}

// The bar above the keys starts FrontBoard, which asserts that this process has a pid. Without runningboardd its handle has none.
static id CurrentProcess(void) {
  static id handle;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    audit_token_t token;
    mach_msg_type_number_t n = TASK_AUDIT_TOKEN_COUNT;
    task_info(mach_task_self(), TASK_AUDIT_TOKEN, (task_info_t)&token, &n);
    id identity = [NSClassFromString(@"RBSProcessIdentity") identityForEmbeddedApplicationIdentifier:NSBundle.mainBundle.bundleIdentifier];
    id instance = [NSClassFromString(@"RBSProcessInstance") instanceWithIdentifier:[NSClassFromString(@"RBSProcessIdentifier") identifierWithPid:getpid()]
                                                                         identity:identity];
    handle = [[NSClassFromString(@"RBSProcessHandle") alloc] initWithInstance:instance
        auditToken:[NSClassFromString(@"RBSAuditToken") tokenFromAuditToken:token] bundleData:nil manageFlags:MANAGE_FLAGS_ALL
        beforeTranslocationBundlePath:nil executablePath:NSBundle.mainBundle.executablePath cache:nil];
  });
  return handle;
}

// Whether a hardware keyboard keeps the on-screen one away. TextInput has it in the preferences that all apps share, where it is
// off until a keyboard is attached to a running app, and UIKit reads it again whenever one of them changes. Here each app has
// its own, which is on until the user asks for the on-screen keyboard.
static void KeepAwayPerApp(void) {
  static _Atomic BOOL away = YES;
  Class preferences = NSClassFromString(@"TIPreferencesController");
  SEL read = sel_registerName("boolForPreferenceKey:");
  SRForward(preferences, read, original, BOOL (*)(id, SEL, NSString *), ^BOOL(id self, NSString *key) {
    return [key isEqualToString:@"AutomaticMinimizationEnabled"] ? away : original(self, read, key);
  });
  SRReplace(preferences, sel_registerName("setAutomaticMinimizationEnabled:"), ^(id self, BOOL enabled) {
    away = enabled;
  });
  // In the Simulator a key of the hardware keyboard puts it away, and UIKit notes that. Without the note a tap into the focused
  // field brings it back.
  SRReplace(NSClassFromString(@"UIKeyboardImpl"), sel_registerName("hardwareKeyboardIsSeen"), ^BOOL(id self) {
    return YES;
  });
}

// In landscape the keyboard would stand a point or two off. The window's scene has no settings from SpringBoard, so it takes
// the display's insets instead of the app's, and only with the arbiter's scenes does UIKit look the padding up per device.
static void CorrectInsets(void) {
  Class scene = NSClassFromString(@"_UIKeyboardWindowScene");
  if (@available(iOS 27, *)) {
    if (SRMethod(scene, @selector(_settingsScene), "@@:")) {
      SRReplace(scene, @selector(_safeAreaInsetsForInterfaceOrientation:statusBarHidden:),
                ^UIEdgeInsets(UIWindowScene *self, UIInterfaceOrientation orientation, BOOL hidden) {
                  return [[self _settingsScene] _safeAreaInsetsForInterfaceOrientation:orientation statusBarHidden:hidden];
                });
      SEL withAxis = @selector(_safeAreaInsetsForInterfaceOrientation:statusBarHidden:statusBarAxis:);
      if ([scene instancesRespondToSelector:withAxis]) {
        SRReplace(scene, withAxis,
                  ^UIEdgeInsets(UIWindowScene *self, UIInterfaceOrientation orientation, BOOL hidden, UIAxis axis) {
                    return [[self _settingsScene] _safeAreaInsetsForInterfaceOrientation:orientation statusBarHidden:hidden statusBarAxis:axis];
                  });
      }
    }
  }
  Class impl = NSClassFromString(@"UIKeyboardImpl"), screenTraits = NSClassFromString(@"UIKBScreenTraits");
  if (![impl respondsToSelector:@selector(deviceSpecificPaddingForInterfaceOrientation:layoutClass:inputMode:)] || ![screenTraits instancesRespondToSelector:@selector(defaultLayoutClassForScreenTraits)]) {
    return;
  }
  SEL padding = sel_registerName("deviceSpecificPaddingForInterfaceOrientation:inputMode:");
  SRForward(object_getClass(impl), padding, original, UIEdgeInsets (*)(Class, SEL, UIInterfaceOrientation, id), ^UIEdgeInsets(Class self, UIInterfaceOrientation orientation, id mode) {
    id traits = [screenTraits traitsWithScreen:SRScenesScreen() orientation:orientation ignoreRemoteKeyboard:YES];
    NSInteger layoutClass = [traits defaultLayoutClassForScreenTraits];
    return layoutClass ? [self deviceSpecificPaddingForInterfaceOrientation:orientation layoutClass:layoutClass inputMode:mode]
                       : original(self, padding, orientation, mode);
  });
}

// The state that goes to kbd with each key. All profiles share one kbd, and a word it learned in one, such as a typo that was
// left in a field, it would no longer correct in the others.
static void LearnNoWords(void) {
  SEL set = sel_registerName("setWordLearningEnabled:");
  SRForward(NSClassFromString(@"TIKeyboardState"), set, original, void (*)(id, SEL, BOOL), ^(id self, BOOL enabled) {
    original(self, set, NO);
  });
}

// The layout drops the keys of the 0.3 s after a tap with two fingers (-touchDown:executionContext:), and a new one takes its
// own making for such a tap. No finger is that fast, but a script or a UI test is.
static void TakeKeysAtOnce(void) {
  Class layout = NSClassFromString(@"UIKeyboardLayoutStar");
  if (!SRMethod(layout, @selector(setLastTwoFingerTapTimestamp:), "v@:d")) {
    return;
  }
  SRForward(layout, @selector(initWithFrame:), original, id (*)(id, SEL, CGRect), ^id(id self, CGRect frame) {
    self = original(self, @selector(initWithFrame:), frame);
    [self setLastTwoFingerTapTimestamp:0];
    return self;
  });
}

void SRKeyboardStart(void) {
  Class handle = NSClassFromString(@"RBSProcessHandle");
  if ([handle instancesRespondToSelector:@selector(initWithInstance:auditToken:bundleData:manageFlags:beforeTranslocationBundlePath:executablePath:cache:)]) {
    SRReplace(object_getClass(handle), sel_registerName("currentProcess"), ^id(Class self) {
      return CurrentProcess();
    });
  }
  KeepAwayPerApp();
  LearnNoWords();
  TakeKeysAtOnce();
  CorrectInsets();
  // The window would turn its layer from the portrait display to the interface's orientation. The display is turned already.
  class_addMethod(NSClassFromString(@"UIRemoteKeyboardWindow"), NSSelectorFromString(@"_windowOwnsInterfaceOrientationTransform"),
      (IMP)sr_no, "B@:");
  void (^show)(UIWindow *) = ^(UIWindow *window) {
    if ([window respondsToSelector:@selector(_isRemoteKeyboardWindow)] && [window _isRemoteKeyboardWindow]) {
      gWindow = window;
      SRRenderSetKeyboard([window _contextId]);
    }
  };
  [NSNotificationCenter.defaultCenter addObserverForName:UIWindowDidBecomeVisibleNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
    show(note.object);
  }];
  // A phone that folds has one for each screen, and the cover's stays visible.
  if (SRScenesInnerSize().width) {
    [NSNotificationCenter.defaultCenter addObserverForName:UIKeyboardWillShowNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
      for (UIWindow *window in [UIWindow allWindowsIncludingInternalWindows:YES onlyVisibleWindows:YES]) {
        if (window.screen == SRScenesScreen()) {
          show(window);
        }
      }
    }];
  }
}
