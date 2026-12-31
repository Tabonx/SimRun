#import "mac.h"
#include <dlfcn.h>
#import <objc/runtime.h>

// The app itself has no sound and no microphone, as its sandbox keeps it from coreaudiod. What a web view plays and records is up to
// processes of WebKit, which that sandbox doesn't cover. Media that plays, also muted, gets the media keys of the Mac.
@interface NSObject (WebKitPrivate)
@property (readonly) id configuration, preferences;
- (void)_setPageMuted:(NSUInteger)what;
- (void)setAllMediaPlaybackSuspended:(BOOL)suspended completionHandler:(void (^)(void))done;
- (void)_setMediaDevicesEnabled:(BOOL)enabled;
@end

static id Silent(NSObject *view) {
  [view _setPageMuted:1];   // _WKMediaAudioMuted
  [view setAllMediaPlaybackSuspended:YES completionHandler:nil];
  [[view.configuration preferences] _setMediaDevicesEnabled:NO];
  return view;
}

void SRMacSilenceWebViews(void) {
  dlopen("/System/Library/Frameworks/WebKit.framework/WebKit", RTLD_NOW);
  Class view = NSClassFromString(@"WKWebView");
  if (![view instancesRespondToSelector:@selector(_setPageMuted:)] ||
      ![NSClassFromString(@"WKPreferences") instancesRespondToSelector:@selector(_setMediaDevicesEnabled:)]) {
    SRMacEnd(@"its web views can't be silenced on this version of macOS (no -[WKWebView _setPageMuted:] or -[WKPreferences _setMediaDevicesEnabled:])");
  }
  SEL framed = sel_registerName("initWithFrame:configuration:");
  Method method = class_getInstanceMethod(view, framed);
  id (*withFrame)(id, SEL, NSRect, id) = (void *)method_getImplementation(method);
  method_setImplementation(method, imp_implementationWithBlock(^id(id made, NSRect frame, id configuration) {
    return Silent(withFrame(made, framed, frame, configuration));
  }));
  method = class_getInstanceMethod(view, @selector(initWithCoder:));
  id (*withCoder)(id, SEL, NSCoder *) = (void *)method_getImplementation(method);
  method_setImplementation(method, imp_implementationWithBlock(^id(id made, NSCoder *coder) {
    return Silent(withCoder(made, @selector(initWithCoder:), coder));
  }));
}
