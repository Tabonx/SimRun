// keyboard — see keyboard.h. UIKit draws the keyboard in the app, but by default into a scene that SpringBoard's keyboard
// arbiter gives it. Without that feature it uses a window of its own, whose CAContext SpringBoard shows above the app: here
// the render module does. The keyboard comes up when no hardware keyboard is attached (keyboard=software, hid).
#import "keyboard.h"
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
+ (UIEdgeInsets)deviceSpecificPaddingForInterfaceOrientation:(UIInterfaceOrientation)orientation layoutClass:(NSInteger)layoutClass inputMode:(id)mode;
+ (id)tokenFromAuditToken:(audit_token_t)token;
- (id)initWithInstance:(id)instance auditToken:(id)token bundleData:(id)data manageFlags:(unsigned char)flags
    beforeTranslocationBundlePath:(NSString *)path executablePath:(NSString *)executable cache:(id)cache;
@end

extern bool _os_feature_enabled_impl(const char *domain, const char *feature);
// Each of these hands a part of the keyboard to SpringBoard or to the InputUI process.
static const char *const kOutOfProcess[][2] = {
  { "UIKit", "keyboard_frontboard_scenes" }, { "UIKit", "kbarbiter_in_inputui" }, { "TextInputUI", "inputui_candidate_generation_flow" },
};
static bool sr_feature_enabled(const char *domain, const char *feature) {
  for (size_t i = 0; SRModuleOn(SRModuleKeyboard) && i < sizeof kOutOfProcess / sizeof *kOutOfProcess; i++) {
    if (!strcmp(domain, kOutOfProcess[i][0]) && !strcmp(feature, kOutOfProcess[i][1])) {
      return false;
    }
  }
  return _os_feature_enabled_impl(domain, feature);
}
__attribute__((used, section("__DATA,__interpose"))) static struct {
  void *n, *o;
} keyboard_interposers[] = {
  { (void *)sr_feature_enabled, (void *)_os_feature_enabled_impl },
};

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

void SRKeyboardStart(void) {
  if (SRIsWatch()) {
    return;
  }
  Class handle = NSClassFromString(@"RBSProcessHandle");
  Method current = class_getClassMethod(handle, NSSelectorFromString(@"currentProcess"));
  if (current && [handle instancesRespondToSelector:@selector(initWithInstance:auditToken:bundleData:manageFlags:beforeTranslocationBundlePath:executablePath:cache:)]) {
    method_setImplementation(current, (IMP)sr_currentProcess);
  }
  class_replaceMethod(NSClassFromString(@"UIKeyboardPreferencesController"), NSSelectorFromString(@"automaticMinimizationEnabled"),
      (IMP)sr_automaticMinimizationEnabled, "B@:");
  Class scene = NSClassFromString(@"_UIKeyboardWindowScene");
  SEL safeArea = @selector(_safeAreaInsetsForInterfaceOrientation:statusBarHidden:);
  if ([scene instancesRespondToSelector:safeArea] && [scene instancesRespondToSelector:@selector(_settingsScene)]) {
    class_replaceMethod(scene, safeArea, (IMP)sr_safeAreaInsets, method_getTypeEncoding(class_getInstanceMethod(scene, safeArea)));
  }
  // The window would turn its layer from the portrait display to the interface's orientation. The display is turned already.
  class_addMethod(NSClassFromString(@"UIRemoteKeyboardWindow"), NSSelectorFromString(@"_windowOwnsInterfaceOrientationTransform"),
      (IMP)sr_no, "B@:");
  Class impl = NSClassFromString(@"UIKeyboardImpl");
  Method padding = class_getClassMethod(impl, NSSelectorFromString(@"deviceSpecificPaddingForInterfaceOrientation:inputMode:"));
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
