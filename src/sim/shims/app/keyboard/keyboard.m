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
@interface NSObject (SRKeyboard)
+ (id)identityForEmbeddedApplicationIdentifier:(NSString *)identifier;
+ (id)identifierWithPid:(int)pid;
+ (id)instanceWithIdentifier:(id)identifier identity:(id)identity;
+ (id)tokenFromAuditToken:(audit_token_t)token;
- (id)initWithInstance:(id)instance auditToken:(id)token bundleData:(id)data manageFlags:(unsigned char)flags
    beforeTranslocationBundlePath:(NSString *)path executablePath:(NSString *)executable cache:(id)cache;
@end

extern bool _os_feature_enabled_impl(const char *domain, const char *feature);
static bool sr_feature_enabled(const char *domain, const char *feature) {
  if (SRModuleOn(SRModuleKeyboard) && !strcmp(domain, "UIKit") && (!strcmp(feature, "keyboard_frontboard_scenes") || !strcmp(feature, "kbarbiter_in_inputui"))) {
    return false;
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

// Whether a hardware keyboard keeps the on-screen one away. UIKit turns it on when one is attached to a running app.
static BOOL sr_automaticMinimizationEnabled(id self, SEL _cmd) {
  return YES;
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
  Method minimize = class_getInstanceMethod(NSClassFromString(@"UIKeyboardPreferencesController"), NSSelectorFromString(@"automaticMinimizationEnabled"));
  if (minimize) {
    method_setImplementation(minimize, (IMP)sr_automaticMinimizationEnabled);
  }
  [NSNotificationCenter.defaultCenter addObserverForName:UIWindowDidBecomeVisibleNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
    UIWindow *window = note.object;
    if ([window respondsToSelector:@selector(_isRemoteKeyboardWindow)] && [window _isRemoteKeyboardWindow]) {
      gWindow = window;
      SRRenderSetKeyboard([window _contextId]);
    }
  }];
}
