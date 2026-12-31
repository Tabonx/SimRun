#import "mac.h"
#include <Carbon/Carbon.h>
#include <IOKit/hidsystem/event_status_driver.h>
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
SR_LEAVE_OUT(SLSCaptureDisplay)
SR_LEAVE_OUT(SLSWarpCursorPosition)
SR_LEAVE_OUT(SLSWarpCursorPositionAndKeepObscured)
SR_LEAVE_OUT(SLSAssociateMouseAndMouseCursorPosition)
SR_LEAVE_OUT(SLDisplayHideCursor)
SR_LEAVE_OUT(SLDisplayShowCursor)
SR_LEAVE_OUT(SLSHideCursor)
SR_LEAVE_OUT(SLSShowCursor)
SR_LEAVE_OUT(SLSObscureCursor)
SR_LEAVE_OUT(SLSRevealCursor)
SR_LEAVE_OUT(SLSForceShowCursor)
SR_LEAVE_OUT(SLSForceWaitCursorActive)
SR_LEAVE_OUT(SLSShieldCursor)
SR_LEAVE_OUT(SLSUnshieldCursor)
SR_LEAVE_OUT(SLSCosmeticShieldCursor)
SR_LEAVE_OUT(SLSSetCursorScale)
SR_LEAVE_OUT(SLSSetCursorDragLock)
SR_LEAVE_OUT(SLSSetCursorRegionLock)
SR_LEAVE_OUT(SLSSetCursorRestrictionMode)
SR_LEAVE_OUT(SLSSetCursorRestrictionOptions)
SR_LEAVE_OUT(SLSSetDockCursorOverride)
SR_LEAVE_OUT(SLSSetRegisteredCursor)
SR_LEAVE_OUT(SLSSetSystemDefinedCursor)
SR_LEAVE_OUT(SLSSetSystemDefinedCursorWithSeed)
SR_LEAVE_OUT(SLSRegisterCursorWithData)
SR_LEAVE_OUT(SLSRegisterCursorWithImage)
SR_LEAVE_OUT(SLSRegisterCursorWithImages)
SR_LEAVE_OUT(SLSRegisterCursorWithImages2)
SR_LEAVE_OUT(SLSRemoveRegisteredCursor)
SR_LEAVE_OUT(SLSSetCursorFromData)
SR_LEAVE_OUT(SLSSetCursorFromPremultipliedDataWithSeed)
SR_LEAVE_OUT(SLSPackagesSetFindCursorPrefs)
SR_LEAVE_OUT(SLSPackagesDisableFindCursor)

// The keyboard and the mouse belong to the app the user is in. AppKit takes the keyboard for as long as a menu is open, and asks for the
// clicks into other apps. The app gets its events from its own queue and needs neither.
SR_LEAVE_OUT(SLPSStealKeyFocus)
SR_LEAVE_OUT(SLPSStealKeyFocusOnConnection)
SR_LEAVE_OUT(SLPSStealKeyFocusReturningID)
SR_LEAVE_OUT(SLPSReleaseKeyFocus)
SR_LEAVE_OUT(SLPSReleaseKeyFocusOnConnection)
SR_LEAVE_OUT(SLPSReleaseKeyFocusWithID)
SR_LEAVE_OUT(SLPSOverrideKeyRegistration)
SR_LEAVE_OUT(SLPSUnoverrideKeyRegistration)
SR_LEAVE_OUT(SLPSRegisterForKey)
SR_LEAVE_OUT(SLPSRegisterForKeyOnConnection)
SR_LEAVE_OUT(SLPSBringNextToFront)
SR_LEAVE_OUT(SLSSetMouseFocusWindow)
SR_LEAVE_OUT(SLSTakeMouseFocusTracking)
SR_LEAVE_OUT(SLSSetEventCapture)
SR_LEAVE_OUT(SLSSetEventCaptureWindowAndMask)
SR_LEAVE_OUT(SLSTransactionSetEventCapture)
SR_LEAVE_OUT(SLSSetBackgroundEventMask)
SR_LEAVE_OUT(SLSSetBackgroundEventMaskAndShape)
// the trackpad under the user's finger: its clicks and its pressure
SR_LEAVE_OUT(SLSActuateDeviceWithPattern)
SR_LEAVE_OUT(SLSSetPressureConfigurationOverride)
// The sandbox keeps the app from the drivers, where these times come from. They are those of a Mac on which nobody has changed them.
static double HalfASecond(void) {
  return 0.5;
}
static double Repeat(void) {
  return 1 / 12.0;
}
static NXEventHandle Settings(void) {
  return 1;
}
SR_INTERPOSE(Settings, NXOpenEventStatus)
SR_INTERPOSE(SRNothing, NXCloseEventStatus)
SR_INTERPOSE(SRNothing, NXSetKeyRepeatInterval)
SR_INTERPOSE(SRNothing, NXSetKeyRepeatThreshold)
SR_INTERPOSE(SRNothing, NXSetClickTime)
SR_INTERPOSE(HalfASecond, NXClickTime)
SR_INTERPOSE(HalfASecond, NXKeyRepeatThreshold)
SR_INTERPOSE(Repeat, NXKeyRepeatInterval)

// A drag follows the user's pointer and ends in the window under it, whosever that is. Here it is cancelled at once.
typedef void (*DragEnd)(void *drag, OSStatus status, void *context);
extern OSStatus CoreDragStartDragging(void);
extern OSStatus CoreDragStartDraggingAsync(void *drag, uint64_t modifiers, uint64_t options, DragEnd end, void *context);
static OSStatus Drag(void) {
  return userCanceledErr;
}
static OSStatus DragAsync(void *drag, uint64_t modifiers, uint64_t options, DragEnd end, void *context) {
  CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
    end(drag, userCanceledErr, context);
  });
  return noErr;
}
SR_INTERPOSE(Drag, CoreDragStartDragging)
SR_INTERPOSE(DragAsync, CoreDragStartDraggingAsync)
// what is held down, which anybody can ask
SR_LEAVE_OUT(SLEventSourceKeyState)
SR_LEAVE_OUT(SLEventSourceButtonState)
SR_LEAVE_OUT(SLEventSourceFlagsState)
SR_LEAVE_OUT(SLSInputKeyState)
SR_LEAVE_OUT(SLSInputButtonState)
SR_LEAVE_OUT(SLSInputModifierKeyState)
extern void SLSGetKeys(uint8_t keys[16]);
static void NoKeys(uint8_t keys[16]) {
  if (keys) {
    memset(keys, 0, 16);
  }
}
SR_INTERPOSE(NoKeys, SLSGetKeys)
extern int SLSGetCurrentMouseButtonState(int cid, uint32_t *events);
static int NoButtons(int cid, uint32_t *events) {
  *events = 1 << kCGEventLeftMouseUp | 1 << kCGEventRightMouseUp;
  return 0;
}
SR_INTERPOSE(NoButtons, SLSGetCurrentMouseButtonState)

// the keyboard: presses in other apps, shortcuts wherever the user is, secure input, the keyboard layout
SR_LEAVE_OUT(SLEventPost)
SR_LEAVE_OUT(SLEventPostToPid)
SR_LEAVE_OUT(SLEventPostToPSN)
SR_LEAVE_OUT(SLEventPostEventToPSN)
SR_LEAVE_OUT(SLPostMouseEvent)
SR_LEAVE_OUT(SLPostKeyboardEvent)
SR_LEAVE_OUT(SLPostScrollWheelEvent)
SR_LEAVE_OUT(SLInhibitLocalEvents)
SR_LEAVE_OUT(SLSEventPostEventToPSN)
SR_LEAVE_OUT(SLPSPostEventRecordTo)
SR_LEAVE_OUT(SLSPostEvent)
SR_LEAVE_OUT(SLSPostEventRecord)
SR_LEAVE_OUT(SLSPostMouseEvent)
SR_LEAVE_OUT(SLSPostMouseEvents)
SR_LEAVE_OUT(SLSPostKeyboardEvent)
SR_LEAVE_OUT(SLSHIDEventRecordReplay)
SR_LEAVE_OUT(SLSInhibitLocalEvents)
SR_LEAVE_OUT(SLSSetHotKeyEnabled)
SR_LEAVE_OUT(SLSSetHotModifierWithExclusion)
SR_LEAVE_OUT(SLSSetHotModifierWithOptions)
SR_LEAVE_OUT(SLSSetUnifiedKeyMapping)
SR_LEAVE_OUT(SLSSetKeyTranslationTableFromPtr)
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
SR_LEAVE_OUT(SLSEventTapCreate)
SR_LEAVE_OUT(SLEventTapPostEvent)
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

// other apps: which one is in front, and hiding them. AppKit has LaunchServices bring one to the front as long as there is no NSApp.
SR_LEAVE_OUT(_LSRequestProcessBecomeFrontmost)
SR_LEAVE_OUT(_LSSetFrontApplication)
SR_LEAVE_OUT(_LSSetFrontApplicationLong)
SR_LEAVE_OUT(_LSSetFrontApplicationLongWithCompletion)
SR_LEAVE_OUT(_LSDonateActivationToken)
extern CFTypeRef _LSGetCurrentApplicationASN(void);
extern OSStatus _LSSendNotification(int session, int notification, CFDictionaryRef data, CFTypeRef app, void *more);
static OSStatus Notify(int session, int notification, CFDictionaryRef data, CFTypeRef app, void *more) {
  CFTypeRef own = _LSGetCurrentApplicationASN();
  return app && !(own && CFEqual(app, own)) ? 0 : _LSSendNotification(session, notification, data, app, more);
}
SR_INTERPOSE(Notify, _LSSendNotification)
SR_LEAVE_OUT(SLPSPostHideReq)

// What an app opens outside itself, or does with the whole screen. A script is told.
static void Tell(NSString *what) {
  SRMacNothingCame([NSString stringWithFormat:@"the app asked for %@, which it doesn't get in SkyRoom", what]);
}
static void Refuse(Class class, SEL selector, NSString *what) {
  Method method = class_getInstanceMethod(class, selector);
  method_setImplementation(method, imp_implementationWithBlock(^id(id self, id argument) {
    Tell(what);
    return nil;
  }));
}
// Where the sandbox has something fail, as the app learns. `then` gets the first argument.
static void After(Class class, NSString *name, void (^then)(void *what)) {
  SEL selector = NSSelectorFromString(name);
  Method method = class_getInstanceMethod(class, selector);
  void *(*perform)(id, SEL, void *, void *, void *, void *) = (void *)method_getImplementation(method);
  method_setImplementation(method, imp_implementationWithBlock(^void *(id self, void *a, void *b, void *c, void *d) {
    void *result = perform(self, selector, a, b, c, d);
    then(a);
    return result;
  }));
}
static NSMutableArray<NSString *> *gOpened;
NSArray<NSString *> *SRMacOpenedURLs(void) {
  @synchronized(NSWorkspace.class) {
    return [gOpened copy] ?: @[];
  }
}
// A file panel is a window of a service that the sandbox denies, so AppKit gives the app none, and none answers nothing. This one is cancelled
// as soon as it opens. Whatever else the app does with it comes to nothing.
@interface SRNoPanel : NSObject
@end
@implementation SRNoPanel {
  Class _class;
}
- (instancetype)initFor:(Class)class {
  self = [super init];
  _class = class;
  return self;
}
- (NSModalResponse)runModal {
  Tell(@"a panel that opens or saves files");
  return NSModalResponseCancel;
}
- (void)beginWithCompletionHandler:(void (^)(NSModalResponse))done {
  Tell(@"a panel that opens or saves files");
  CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
    done(NSModalResponseCancel);
  });
}
- (void)beginSheetModalForWindow:(NSWindow *)window completionHandler:(void (^)(NSModalResponse))done {
  [self beginWithCompletionHandler:done];
}
- (BOOL)isKindOfClass:(Class)class {
  return [_class isSubclassOfClass:class] || [super isKindOfClass:class];
}
- (BOOL)respondsToSelector:(SEL)selector {
  return [_class instancesRespondToSelector:selector] || [super respondsToSelector:selector];
}
- (NSMethodSignature *)methodSignatureForSelector:(SEL)selector {
  return [_class instanceMethodSignatureForSelector:selector] ?: [super methodSignatureForSelector:selector];
}
- (void)forwardInvocation:(NSInvocation *)call {
  NSMutableData *none = [NSMutableData dataWithLength:MAX(call.methodSignature.methodReturnLength, 1)];
  if (call.methodSignature.methodReturnLength) {
    [call setReturnValue:none.mutableBytes];
  }
}
- (void)setValue:(id)value forUndefinedKey:(NSString *)key {}
- (id)valueForUndefinedKey:(NSString *)key {
  return nil;
}
@end

// AppKit asks Finder through a service. The sandbox denies it, and AppKit would say so in an alert that holds up the app.
static void AskedFinder(NSArray<NSString *> *paths) {
  NSString *files = [paths componentsJoinedByString:@", "];
  fprintf(stderr, "skyroom: the app asked Finder to show %s\n", files.UTF8String);
  Tell([@"Finder to show " stringByAppendingString:files ?: @"nothing"]);
}
void SRMacRefuseWhatLeaves(void) {
  Refuse(NSApplication.class, @selector(hideOtherApplications:), @"hiding other apps");
  Refuse(NSApplication.class, @selector(unhideAllApplications:), @"showing other apps");
  Refuse(NSApplication.class, sel_registerName("startDictation:"), @"dictation");
  Refuse(NSApplication.class, @selector(orderFrontCharacterPalette:), @"the Character Viewer");
  Refuse(NSWindow.class, @selector(miniaturize:), @"minimizing a window");
  Refuse(NSWindow.class, @selector(toggleFullScreen:), @"full screen");
  Refuse(NSSharingServicePicker.class, @selector(showRelativeToRect:ofView:preferredEdge:), @"sharing");
  Refuse(NSSharingService.class, @selector(performWithItems:), @"sharing");
  for (Class class in @[ NSApplication.class, NSTextView.class, NSTextField.class ]) {
    for (NSString *name in @[ @"_handleInsertFromContactsCommand:", @"_handleInsertFromPasswordsCommand:", @"_handleInsertFromCreditCardsCommand:" ]) {
      Refuse(class, NSSelectorFromString(name), @"AutoFill");
    }
  }
  for (NSString *name in @[ @"openURL:", @"openURL:configuration:completionHandler:", @"openURLs:withApplicationAtURL:configuration:completionHandler:" ]) {
    After(NSWorkspace.class, name, ^(void *what) {
      id urls = (__bridge id)what ?: @[];
      @synchronized(NSWorkspace.class) {
        gOpened = gOpened ?: [NSMutableArray array];
        [gOpened addObjectsFromArray:[[urls isKindOfClass:NSArray.class] ? urls : @[ urls ] valueForKey:@"absoluteString"]];
      }
    });
  }
  After(NSWorkspace.class, @"openApplicationAtURL:configuration:completionHandler:", ^(void *app) {
    Tell([NSString stringWithFormat:@"the app %@", [(__bridge NSURL *)app lastPathComponent]]);
  });
  Method show = class_getInstanceMethod(NSWorkspace.class, @selector(activateFileViewerSelectingURLs:));
  method_setImplementation(show, imp_implementationWithBlock(^(NSWorkspace *workspace, NSArray<NSURL *> *files) {
    AskedFinder([files valueForKey:@"path"]);
  }));
  Method select = class_getInstanceMethod(NSWorkspace.class, @selector(selectFile:inFileViewerRootedAtPath:));
  method_setImplementation(select, imp_implementationWithBlock(^BOOL(NSWorkspace *workspace, NSString *file, NSString *folder) {
    NSString *path = (file ?: folder).stringByExpandingTildeInPath;
    AskedFinder(@[ path ?: @"nothing" ]);
    return path && [NSFileManager.defaultManager fileExistsAtPath:path];
  }));
  for (Class class in @[ NSSavePanel.class, NSOpenPanel.class ]) {
    Method make = class_getInstanceMethod(class, @selector(init));   // the same for both
    method_setImplementation(make, imp_implementationWithBlock(^void *(NSSavePanel *panel) {
      return (void *)CFBridgingRetain([[SRNoPanel alloc] initFor:[panel isKindOfClass:NSOpenPanel.class] ? NSOpenPanel.class : NSSavePanel.class]);
    }));
    Method shared = class_getClassMethod(class, class == NSOpenPanel.class ? @selector(openPanel) : @selector(savePanel));
    method_setImplementation(shared, imp_implementationWithBlock(^id(Class c) {
      return [[SRNoPanel alloc] initFor:class];
    }));
  }
  Method sampler = class_getInstanceMethod(NSColorSampler.class, sel_registerName("_showSamplerFromScreenPoint:selectionHandler:"));   // the color panel's too
  method_setImplementation(sampler, imp_implementationWithBlock(^(id self, NSPoint from, void (^chosen)(NSColor *)) {
    Tell(@"the magnifier that takes a color from the screen");
    chosen(nil);
  }));
}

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
