// bindings.h — what the iOS side of scripts shares: the native functions the engine (src/script) gives to JS.
#pragma once
#import <UIKit/UIKit.h>
#import "app.h"
#import "script/script.h"

// Accessibility traits UIKit doesn't name publicly.
enum { kSRTraitTextEntry = 1ull << 18, kSRTraitIsEditing = 1ull << 21, kSRTraitBackButton = 1ull << 27 };

// ui.m: the app's foreground window scene, and its windows back to front.
UIWindowScene *SRActiveScene(void);
NSArray<UIWindow *> *SRWindows(void);

// axtap.m: what else can be tapped in an element merged from several: the buttons beside its middle; where
// a tap on an element goes, { x, y }, { covered: what is in the way } or { animated: true }; whether a presentation, push or dismissal is
// running (UIKit drops touches).
NSArray *SROtherParts(id element);
NSDictionary *SRTapPoint(id element);
NSDictionary *SRTouchSize(id element, CGFloat most);
// Whether it is iOS's own on the on-screen keyboard: a key, a suggestion or a button below. Not what the app puts above or in its place.
BOOL SRIsOnKeyboard(id element);
// The part of `r`, in the screen's coordinates, that `e` lets its content show in.
CGRect SRSeenIn(id e, CGRect r);
// The view a finger at p, a scene point, touches.
UIView *SRViewTouchedAt(CGPoint p);
// Whether a scroll view that could take a touch at p refuses it: one only for VoiceOver, as Flutter lays over what it draws.
BOOL SRLetsTouchThrough(UIScrollView *scroll, CGPoint p);
// Whether UIKit drops a touch on v, for an animation of v or of a view it is in.
BOOL SRDropsTouches(UIView *v);
BOOL SREndsGesture(UIView *v);
BOOL SRTransitioning(void);

// axweb.m: the elements of web views, which are in SRPageOf(webView) once their pages were asked with js/webpage.js.
NSString *SRWebNode(id element);   // tells its DOM node from all others, also those of other pages; nil: it is on no page
NSString *SRWebDOMID(id element);   // its `id` on the page, which its test ID can hide; nil: it is on no page
NSString *SRWebRole(id element);   // as webpage.js has it; nil: it is on no page
void SRWebTapStart(void);
BOOL SRWebTaps(void);   // webtap.m: a page is still to get the click of a tap
CGRect SRWebSeen(id element);   // the part of one on the screen that nothing it scrolls in cuts off
void SRWebRefresh(NSArray<UIView *> *webViews, NSString *source, void (^done)(void));

// axremote.m: whether another process draws in this view, the elements found there, and asking it for them.
BOOL SRIsRemoteView(id element);
NSArray *SRRemoteElements(UIView *view);
void SRRemoteRefresh(UIView *view, void (^done)(void));

// ax.m: the elements of one window, for the process that shows it: { ref, name, value, id, traits, x, y, width, height }.
NSArray<NSDictionary *> *SRElementsOfWindow(UIWindow *window);
// Whether a view beside v, or beside one that it is in, hides it from accessibility, as an open menu hides the page.
BOOL SRIsBehind(UIView *v);

// Each part's native functions, which platform.m adds to `native`.
void SRInstallUIBindings(JSValue *native);        // ui.m: touches, keys, text, frame count, screen, view dump
void SRInstallAXBindings(JSValue *native);        // ax.m: accessibility elements, refs, scrolling into view
void SRInstallSettingsBindings(JSValue *native);   // settings.m: app.set()
void SRInstallNetworkBindings(JSValue *native);   // network.m: the app's HTTP requests

// axload.m: UIKit's accessibility support. SRPreloadAccessibility (script/platform.h) loads its libraries (and
// JavaScriptCore) in the background after the first frame; SRAXStart turns it on (NO: it can't in this runtime, or
// SCRIPT_AX_FULL is set). SRAXNeed loads the bundles of the frameworks an object's classes come from (YES if there were any), and
// SRAXUpdateInformation applies what was loaded to the views there are. SRAXInstallCategoriesAtOnce has UIKit's bundle
// give UIKit's classes their accessibility as it loads, not a second later (NO: it can't in this runtime).
BOOL SRAXStart(void);
BOOL SRAXInstallCategoriesAtOnce(void);
BOOL SRAXNeed(id object);
void SRAXUpdateInformation(void);
