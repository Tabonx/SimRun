#import "mac.h"
#include <Carbon/Carbon.h>
#import <objc/runtime.h>

// What an app would do to the rest of the Mac, where somebody works.

long SRNothing(void) {
  return 0;
}

// the displays and the pointer
SR_LEAVE_OUT(SLDisplayCapture)
SR_LEAVE_OUT(SLDisplayCaptureWithOptions)
SR_LEAVE_OUT(SLCaptureAllDisplays)
SR_LEAVE_OUT(SLCaptureAllDisplaysWithOptions)
SR_LEAVE_OUT(SLDisplayFade)
SR_LEAVE_OUT(SLDisplaySetDisplayMode)
SR_LEAVE_OUT(SLCompleteDisplayConfiguration)
SR_LEAVE_OUT(SLRestorePermanentDisplayConfiguration)
SR_LEAVE_OUT(SLSetDisplayTransferByTable)
SR_LEAVE_OUT(SLSetDisplayTransferByByteTable)
SR_LEAVE_OUT(SLSetDisplayTransferByFormula)
SR_LEAVE_OUT(SLDisplayRestoreColorSyncSettings)
SR_LEAVE_OUT(SLWarpMouseCursorPosition)
SR_LEAVE_OUT(SLDisplayMoveCursorToPoint)
SR_LEAVE_OUT(SLAssociateMouseAndMouseCursorPosition)

// the keyboard: presses in other apps, shortcuts wherever the user is, secure input, the keyboard layout
SR_LEAVE_OUT(SLEventPost)
SR_LEAVE_OUT(SLEventPostToPid)
SR_LEAVE_OUT(SLEventPostToPSN)
SR_LEAVE_OUT(SLEventPostEventToPSN)
SR_LEAVE_OUT(SLPostMouseEvent)
SR_LEAVE_OUT(SLPostKeyboardEvent)
SR_LEAVE_OUT(SLPostScrollWheelEvent)
SR_LEAVE_OUT(SLInhibitLocalEvents)
SR_LEAVE_OUT(SLSSetHotKey)
SR_LEAVE_OUT(SLSSetHotKeyWithOptions)
SR_LEAVE_OUT(SLSSetHotKeyWithExclusion)
SR_LEAVE_OUT(SLSSetHotButtonWithExclusion)
SR_LEAVE_OUT(SLSSetGlobalHotKeyOperatingMode)
SR_LEAVE_OUT(SLSSetSymbolicHotKey)
SR_LEAVE_OUT(SLSSetSymbolicHotKeyWithOptions)
SR_LEAVE_OUT(SLSSetSymbolicHotKeyWithExclusion)
SR_LEAVE_OUT(SLSSetSymbolicHotKeyValue)
SR_LEAVE_OUT(SLSSetSymbolicHotKeyButtonValue)
SR_LEAVE_OUT(SLSSetSymbolicHotKeyEnabled)
SR_LEAVE_OUT(SLSSetSymbolicHotKeyEnabledForConnection)
SR_LEAVE_OUT(SLSSetSecureEventInput)
SR_INTERPOSE(SRNothing, TISSelectInputSource)
SR_INTERPOSE(SRNothing, TISDeselectInputSource)
SR_INTERPOSE(SRNothing, TISEnableInputSource)
SR_INTERPOSE(SRNothing, TISDisableInputSource)

// what the user types and what is on the screen, for which the window server itself would ask them
SR_LEAVE_OUT(SLEventTapCreate)
SR_LEAVE_OUT(SLEventTapCreateForPid)
SR_LEAVE_OUT(SLEventTapCreateForPSN)
SR_LEAVE_OUT(SLDisplayStreamCreate)
SR_LEAVE_OUT(SLDisplayStreamCreateWithDispatchQueue)
SR_LEAVE_OUT(SLDisplayCreateImage)
SR_LEAVE_OUT(SLDisplayCreateImageForRect)
SR_LEAVE_OUT(SLWindowListCreateImage)
SR_LEAVE_OUT(SLWindowListCreateImageFromArray)
SR_LEAVE_OUT(SLRequestScreenCaptureAccess)
SR_LEAVE_OUT(SLRequestListenEventAccess)
SR_LEAVE_OUT(SLRequestPostEventAccess)

// hiding other apps
extern CFTypeRef _LSGetCurrentApplicationASN(void);
extern OSStatus _LSSendNotification(int session, int notification, CFDictionaryRef data, CFTypeRef app, void *more);
static OSStatus Notify(int session, int notification, CFDictionaryRef data, CFTypeRef app, void *more) {
  CFTypeRef own = _LSGetCurrentApplicationASN();
  return app && !(own && CFEqual(app, own)) ? 0 : _LSSendNotification(session, notification, data, app, more);
}
SR_INTERPOSE(Notify, _LSSendNotification)
SR_LEAVE_OUT(SLPSPostHideReq)

// Downloads that go on without the app: nsurlsessiond would put their files into the user's home. The app loads them itself. WebKit's
// processes start only for an app that may reach nsurlsessiond, so the sandbox can't keep it away.
void SRMacLoadItself(void) {
  Method method = class_getClassMethod(NSURLSessionConfiguration.class, @selector(backgroundSessionConfigurationWithIdentifier:));
  method_setImplementation(method, imp_implementationWithBlock(^NSURLSessionConfiguration *(id configuration, NSString *identifier) {
    return NSURLSessionConfiguration.defaultSessionConfiguration;
  }));
}

// Fonts: an app registers some for itself, never for the others, or after its end.
static bool RegisterFile(CFURLRef font, CTFontManagerScope scope, CFErrorRef *error) {
  return CTFontManagerRegisterFontsForURL(font, kCTFontManagerScopeProcess, error);
}
static bool UnregisterFile(CFURLRef font, CTFontManagerScope scope, CFErrorRef *error) {
  return CTFontManagerUnregisterFontsForURL(font, kCTFontManagerScopeProcess, error);
}
static bool RegisterFiles(CFArrayRef fonts, CTFontManagerScope scope, CFArrayRef *errors) {
  return CTFontManagerRegisterFontsForURLs(fonts, kCTFontManagerScopeProcess, errors);
}
static bool UnregisterFiles(CFArrayRef fonts, CTFontManagerScope scope, CFArrayRef *errors) {
  return CTFontManagerUnregisterFontsForURLs(fonts, kCTFontManagerScopeProcess, errors);
}
static void RegisterURLs(CFArrayRef fonts, CTFontManagerScope scope, bool enabled, bool (^registered)(CFArrayRef, bool)) {
  CTFontManagerRegisterFontURLs(fonts, kCTFontManagerScopeProcess, enabled, registered);
}
static void UnregisterURLs(CFArrayRef fonts, CTFontManagerScope scope, bool (^registered)(CFArrayRef, bool)) {
  CTFontManagerUnregisterFontURLs(fonts, kCTFontManagerScopeProcess, registered);
}
static void RegisterDescriptors(CFArrayRef fonts, CTFontManagerScope scope, bool enabled, bool (^registered)(CFArrayRef, bool)) {
  CTFontManagerRegisterFontDescriptors(fonts, kCTFontManagerScopeProcess, enabled, registered);
}
static void UnregisterDescriptors(CFArrayRef fonts, CTFontManagerScope scope, bool (^registered)(CFArrayRef, bool)) {
  CTFontManagerUnregisterFontDescriptors(fonts, kCTFontManagerScopeProcess, registered);
}
SR_INTERPOSE(RegisterFile, CTFontManagerRegisterFontsForURL)
SR_INTERPOSE(UnregisterFile, CTFontManagerUnregisterFontsForURL)
SR_INTERPOSE(RegisterFiles, CTFontManagerRegisterFontsForURLs)
SR_INTERPOSE(UnregisterFiles, CTFontManagerUnregisterFontsForURLs)
SR_INTERPOSE(RegisterURLs, CTFontManagerRegisterFontURLs)
SR_INTERPOSE(UnregisterURLs, CTFontManagerUnregisterFontURLs)
SR_INTERPOSE(RegisterDescriptors, CTFontManagerRegisterFontDescriptors)
SR_INTERPOSE(UnregisterDescriptors, CTFontManagerUnregisterFontDescriptors)
SR_INTERPOSE(SRNothing, CTFontManagerEnableFontDescriptors)
SR_INTERPOSE(SRNothing, CTFontManagerSetAutoActivationSetting)
