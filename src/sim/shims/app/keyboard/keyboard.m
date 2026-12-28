// keyboard — see keyboard.h. UIKit draws the keyboard in the app, but by default into a scene that SpringBoard's keyboard
// arbiter gives it. Without that feature it uses a window of its own, whose CAContext SpringBoard shows above the app: here
// the render module does. The keyboard comes up when no hardware keyboard is attached (keyboard=software, hid).
#import "keyboard.h"
#import "hook.h"
#import "app.h"
#include "scenes/scenes.h"
#import <objc/message.h>
#import <objc/runtime.h>
#include <mach/mach.h>

#define MANAGE_FLAGS_ALL 0xff

@interface UIWindow (SRKeyboard)
- (uint32_t)_contextId;
- (BOOL)_isRemoteKeyboardWindow;
@end
@interface UIWindowScene (SRKeyboard)
- (UIWindowScene *)_settingsScene;
- (UIEdgeInsets)_safeAreaInsetsForInterfaceOrientation:(UIInterfaceOrientation)orientation statusBarHidden:(BOOL)hidden;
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
static id sr_currentProcess(Class self, SEL _cmd) {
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

// Whether a hardware keyboard keeps the on-screen one away. UIKit forwards it to TextInput's preferences, where it is off until
// a keyboard is attached to a running app.
static BOOL sr_automaticMinimizationEnabled(id self, SEL _cmd) {
  return YES;
}

// In landscape the keyboard would stand a point or two off. The window's scene has no settings from SpringBoard, so it takes
// the display's insets instead of the app's, and only with the arbiter's scenes does UIKit look the padding up per device.
static UIEdgeInsets sr_safeAreaInsets(UIWindowScene *self, SEL _cmd, UIInterfaceOrientation orientation, BOOL hidden) {
  return [[self _settingsScene] _safeAreaInsetsForInterfaceOrientation:orientation statusBarHidden:hidden];
}
static UIEdgeInsets (*orig_padding)(Class, SEL, UIInterfaceOrientation, id);
static UIEdgeInsets sr_padding(Class self, SEL _cmd, UIInterfaceOrientation orientation, id mode) {
  id traits = [NSClassFromString(@"UIKBScreenTraits") traitsWithScreen:UIScreen.mainScreen orientation:orientation ignoreRemoteKeyboard:YES];
  NSInteger layoutClass = [traits defaultLayoutClassForScreenTraits];
  return layoutClass ? [self deviceSpecificPaddingForInterfaceOrientation:orientation layoutClass:layoutClass inputMode:mode]
                     : orig_padding(self, _cmd, orientation, mode);
}

// The state that goes to kbd with each key. All profiles share one kbd, and a word it learned in one, such as a typo that was
// left in a field, it would no longer correct in the others.
static void (*orig_setWordLearningEnabled)(id, SEL, BOOL);
static void sr_setWordLearningEnabled(id self, SEL _cmd, BOOL enabled) {
  orig_setWordLearningEnabled(self, _cmd, NO);
}

// The layout drops the keys of the 0.3 s after a tap with two fingers (-touchDown:executionContext:), and a new one takes its
// own making for such a tap. No finger is that fast, but a script or a UI test is.
static id (*orig_initLayout)(id, SEL, CGRect);
static id sr_initLayout(id self, SEL _cmd, CGRect frame) {
  self = orig_initLayout(self, _cmd, frame);
  [self setLastTwoFingerTapTimestamp:0];
  return self;
}

void SRKeyboardStart(void) {
  if (SRIsWatch()) {
    return;
  }
  Class handle = NSClassFromString(@"RBSProcessHandle");
  Method current = SRMethod(object_getClass(handle), NSSelectorFromString(@"currentProcess"), "@@:");
  if (current && [handle instancesRespondToSelector:@selector(initWithInstance:auditToken:bundleData:manageFlags:beforeTranslocationBundlePath:executablePath:cache:)]) {
    method_setImplementation(current, (IMP)sr_currentProcess);
  }
  class_replaceMethod(NSClassFromString(@"UIKeyboardPreferencesController"), NSSelectorFromString(@"automaticMinimizationEnabled"),
      (IMP)sr_automaticMinimizationEnabled, "B@:");
  Method learning = SRMethod(NSClassFromString(@"TIKeyboardState"), NSSelectorFromString(@"setWordLearningEnabled:"), "v@:B");
  if (learning) {
    orig_setWordLearningEnabled = (void *)method_setImplementation(learning, (IMP)sr_setWordLearningEnabled);
  }
  Class layout = NSClassFromString(@"UIKeyboardLayoutStar");
  Method init = SRMethod(layout, @selector(initWithFrame:), "@@:{CGRect={CGPoint=dd}{CGSize=dd}}");
  if (init && SRMethod(layout, @selector(setLastTwoFingerTapTimestamp:), "v@:d")) {
    orig_initLayout = (void *)method_getImplementation(init);
    class_replaceMethod(layout, @selector(initWithFrame:), (IMP)sr_initLayout, method_getTypeEncoding(init));
  }
  Class scene = NSClassFromString(@"_UIKeyboardWindowScene");
  SEL safeArea = @selector(_safeAreaInsetsForInterfaceOrientation:statusBarHidden:);
  Method insets = NULL;
  if (@available(iOS 27, *)) {
    insets = SRMethod(scene, safeArea, "{UIEdgeInsets=dddd}@:qB");
  }
  if (insets && SRMethod(scene, @selector(_settingsScene), "@@:")) {
    class_replaceMethod(scene, safeArea, (IMP)sr_safeAreaInsets, method_getTypeEncoding(insets));
  }
  // The window would turn its layer from the portrait display to the interface's orientation. The display is turned already.
  class_addMethod(NSClassFromString(@"UIRemoteKeyboardWindow"), NSSelectorFromString(@"_windowOwnsInterfaceOrientationTransform"),
      (IMP)sr_no, "B@:");
  Class impl = NSClassFromString(@"UIKeyboardImpl");
  Method padding = SRMethod(object_getClass(impl), NSSelectorFromString(@"deviceSpecificPaddingForInterfaceOrientation:inputMode:"), "{UIEdgeInsets=dddd}@:q@");
  if (padding && [impl respondsToSelector:@selector(deviceSpecificPaddingForInterfaceOrientation:layoutClass:inputMode:)]
      && [NSClassFromString(@"UIKBScreenTraits") instancesRespondToSelector:@selector(defaultLayoutClassForScreenTraits)]) {
    orig_padding = (void *)method_setImplementation(padding, (IMP)sr_padding);
  }
  [NSNotificationCenter.defaultCenter addObserverForName:UIWindowDidBecomeVisibleNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
    UIWindow *window = note.object;
    if ([window respondsToSelector:@selector(_isRemoteKeyboardWindow)] && [window _isRemoteKeyboardWindow]) {
      gWindow = window;
      SRRenderSetKeyboard([window _contextId]);
    }
  }];
}
