#import "mac.h"
#include "keychain.h"
#import "keychain/secitem.h"
#include "log/log.h"
#include "protocol.h"
#include "reload/reload.h"
#include <dlfcn.h>

extern int64_t sandbox_extension_consume(const char *token);
extern int sandbox_extension_release(int64_t handle);
extern int SLSMainConnectionID(void);

void SRMacEnd(NSString *why) {
  fprintf(stderr, "\n" SR_LAST_WORDS "%s\n", why.UTF8String);
  SRMacWritePreferences();
  _exit(1);
}

// WebKit takes an assertion for each of its processes, and puts them to sleep, with the page, when it gets none. runningboardd isn't
// there for the app, as it also launches apps, so the app is told that it has them.
static void HoldAssertions(void) {
  SRReplace(NSClassFromString(@"RBSAssertion"), sel_registerName("acquireWithError:"), ^BOOL(id assertion, NSError **error) {
    return YES;
  });
}

// AppKit offers the user's passwords in a list below a focused text field, drawn by a service that the sandbox denies. It would ask for
// that one again at once, over and over.
static void LeaveOutPasswords(void) {
  dlopen("/System/Library/PrivateFrameworks/SafariPlatformSupport.framework/SafariPlatformSupport", RTLD_NOW);
  SRReplace(object_getClass(NSClassFromString(@"SPSafariPlatformSupport")), sel_registerName("sharedPlatformSupport"), ^id(id support) {
    return nil;
  });
}

// As does the one that checks the spelling and offers words. AppKit asks it at each key and logs that it is denied.
static void LeaveOutSpelling(void) {
  Class server = NSClassFromString(@"NSXPCSpellServerClient");
  SRReplace(server, sel_registerName("_dataFromGeneratingCandidatesForSelectedRange:inString:offset:types:optionsData:orthography:learnedDictionaries:"), ^id(id own) {
    return nil;
  });
  SRReplace(server, sel_registerName("_dataFromCheckingString:offset:types:optionsData:orthography:learnedDictionaries:wordCount:"),
               ^id(id own, id string, NSUInteger offset, NSUInteger types, id options, id orthography, id learned, NSInteger *words) {
    if (words) {
      *words = 0;
    }
    return nil;
  });
}

// The sandbox lets nobody look up the window server without the pass. It is given back once that is connected, or
// each program that the app starts would have it too, also those of Apple's that load no library of ours.
static void Connect(void) {
  const char *pass = getenv("SKYROOM_PASS");
  int64_t handle = pass ? sandbox_extension_consume(pass) : -1;
  if (handle < 0 || !SLSMainConnectionID() || sandbox_extension_release(handle)) {
    SRMacEnd(@"it can't connect to the window server from its sandbox");
  }
}

IMP SRMacMethod(Class class, SEL selector) {
  return method_getImplementation(class_getInstanceMethod(class, selector));
}

__attribute__((constructor)) static void Start(void) {
  @autoreleasepool {
    setvbuf(stdout, NULL, _IOLBF, 0);
    SRLogStart();
    SRMacMoveHome();
    SRMacTakeEntitlements();
    SRMacSignOutOfICloud();
    SRKeychainOpen([NSHomeDirectory() stringByAppendingPathComponent:@SRKC_FILE], SRMacEntitlements());
    SRMacHide();
    SRMacTakeStatusItems();
    SRMacFocus();
    SRMacTakeInput();
    SRMacTakeMenus();
    SRMacTick();
    Connect();
    SRMacOwnPasteboards();
    SRMacSilenceWebViews();
    HoldAssertions();
    LeaveOutPasswords();
    LeaveOutSpelling();
    SRMacStartSettings();
    SRMacKnowItself();
    SRMacLoadItself();
    SRMacRefuseWhatLeaves();
    SRMacTakePanels();
    SRReloadStart();
    // else macOS slows down an app that nobody sees, and quits it, also with a SIGKILL
    static id activity;
    activity = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep reason:@"SkyRoom runs it"];

    mach_port_array_t ports = NULL;
    mach_msg_type_number_t count = 0;
    if (mach_ports_lookup(mach_task_self(), &ports, &count) == KERN_SUCCESS && count > SR_PORT_SLOT_HOST && MACH_PORT_VALID(ports[SR_PORT_SLOT_HOST])) {
      SRMacServe(ports[SR_PORT_SLOT_HOST]);
      mach_ports_register(mach_task_self(), NULL, 0);   // a program that the app starts would speak for it
    }
  }
}
