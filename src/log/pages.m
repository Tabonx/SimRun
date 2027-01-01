// pages.m — what goes wrong on the pages of web views, for the app's log: exceptions that nobody caught and console.error. The page's own
// world tells it with an event to SkyRoom's, as a message handler there would show in the page as window.webkit.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "log.h"

@interface NSObject (SRPageLog)   // WebKit isn't linked
@property (readonly) id configuration, userContentController, body;
+ (id)worldWithName:(NSString *)name;
+ (id)pageWorld;
- (instancetype)initWithSource:(NSString *)source injectionTime:(NSInteger)time forMainFrameOnly:(BOOL)main inContentWorld:(id)world;
- (void)addUserScript:(id)script;
- (void)addScriptMessageHandler:(id)handler contentWorld:(id)world name:(NSString *)name;
@end

static NSString *const kTeller = @"(() => {"
  // the first place on a page's stack that is in a file
  "const at = stack => { const place = String(stack ?? '').match(/(?:^|@)([a-z][\\w+.-]*:\\/\\/.*?:\\d+):\\d+$/m); return place ? ` (${place[1]})` : ''; };"
  // whatever the page logs, telling of it doesn't fail there: a proxy can throw at each look
  "const tell = text => {"
  "  try {"
  "    document.dispatchEvent(new CustomEvent('skyroom-page-error', { detail: text() }));"
  "  } catch {}"
  "};"
  "const short = (key, v) => ArrayBuffer.isView(v) ? `${v.byteLength} bytes` : v;"   // all numbers of an image would take seconds
  "const textOf = v => {"
  "  try {"
  "    return v instanceof Error ? `${v}${at(v.stack)}` : typeof v === 'object' ? JSON.stringify(v, short) : String(v);"
  "  } catch {"
  "    return Object.prototype.toString.call(v);"
  "  }"
  "};"
  "addEventListener('error', e => {"
  "  if (e instanceof ErrorEvent) {"
  "    tell(() => `${e.message}${e.filename ? ` (${e.filename}:${e.lineno})` : ''}`);"
  "  }"
  "});"
  "addEventListener('unhandledrejection', e => tell(() => `Unhandled rejection: ${textOf(e.reason)}`));"
  "console.error = new Proxy(console.error, {"
  "  apply(error, self, values) {"
  "    const { stack } = new Error();"
  "    tell(() => values.map(textOf).join(' ') + (values.some(v => v instanceof Error) ? '' : at(stack)));"
  "    return Reflect.apply(error, self, values);"
  "  },"
  "});"
  "})()";
static NSString *const kListener = @"document.addEventListener('skyroom-page-error', e =>"
  // the app can have removed the handler, and half a character has no UTF-8
  " globalThis.webkit?.messageHandlers.skyroom?.postMessage(String(e.detail).slice(0, 4000).toWellFormed()))";

@interface SRPageLog : NSObject
@end
@implementation SRPageLog
- (void)userContentController:(id)controller didReceiveScriptMessage:(id)message {
  SRLogError(@"[web page] ", [message body]);
}
@end

void SRLogPages(id webView) {
  static const char kLogged;
  id controller = [[webView configuration] userContentController];   // web views can share one
  if (!controller || objc_getAssociatedObject(controller, &kLogged)) {
    return;
  }
  objc_setAssociatedObject(controller, &kLogged, @YES, OBJC_ASSOCIATION_RETAIN);
  Class worlds = NSClassFromString(@"WKContentWorld"), script = NSClassFromString(@"WKUserScript");
  id world = [worlds worldWithName:@"SkyRoom"];
  [controller addScriptMessageHandler:[SRPageLog new] contentWorld:world name:@"skyroom"];
  [controller addUserScript:[[script alloc] initWithSource:kListener injectionTime:0 forMainFrameOnly:NO inContentWorld:world]];
  [controller addUserScript:[[script alloc] initWithSource:kTeller injectionTime:0 forMainFrameOnly:NO inContentWorld:[worlds pageWorld]]];
}
