// web.m — the pages in the app's web views, for js/web.js: running JavaScript in one, and where a point of it is on the
// screen. The accessibility tree ends at a web view: its page lives in another process.
#import <UIKit/UIKit.h>
#include "script.h"
#include "springboard/springboard.h"

@interface UIView (SRWebView)
- (void)callAsyncJavaScript:(NSString *)source arguments:(NSDictionary *)arguments inFrame:(id)frame inContentWorld:(id)world completionHandler:(void (^)(id value, NSError *error))done;
- (void)_doAfterNextPresentationUpdate:(void (^)(void))update;
- (UIView *)_currentContentView;
@end
@interface NSObject (SRContentWorld)
+ (id)pageWorld;
@end

static UIView *SRWebViewIn(UIView *view) {
  if (view.hidden || view.alpha < 0.01) {
    return nil;
  }
  for (UIView *sub in view.subviews.reverseObjectEnumerator) {
    UIView *found = SRWebViewIn(sub);
    if (found) {
      return found;
    }
  }
  return [view isKindOfClass:NSClassFromString(@"WKWebView")] ? view : nil;
}
static UIView *SRFrontWebView(void) {
  for (UIWindow *window in SRWindows().reverseObjectEnumerator) {
    UIView *found = SRWebViewIn(window);
    if (found) {
      return found;
    }
  }
  return nil;
}

void SRInstallWebBindings(JSValue *native) {
  JSValue *web = [SRJSValueClass() valueWithNewObjectInContext:native.context];
  native[@"web"] = web;
  // run(source, args, reply): reply(value, error); error "no web view" when there is none
  web[@"run"] = ^(NSString *source, JSValue *args, JSValue *reply) {
    __block NSArray *answer = nil;
    dispatch_block_t call = SRInScript(^{
      [reply callWithArguments:answer];
    });
    UIView *view = SRFrontWebView();
    if (!view) {
      dispatch_async(dispatch_get_main_queue(), ^{
        answer = @[ NSNull.null, @"no web view" ];
        call();
      });
      return;
    }
    [view callAsyncJavaScript:source arguments:[args toDictionary] inFrame:nil inContentWorld:[NSClassFromString(@"WKContentWorld") pageWorld]
            completionHandler:^(id value, NSError *error) {
      NSString *why = error.userInfo[@"WKJavaScriptExceptionMessage"] ?: error.localizedDescription;
      answer = @[ value ?: NSNull.null, why ?: NSNull.null ];
      call();
    }];
  };
  // point(x, y, reply): where a point of the page is on the screen once that shows the page as it is, and whether a touch
  // there gets to the page; null when there is no web view
  web[@"point"] = ^(double x, double y, JSValue *reply) {
    __block NSDictionary *answer = nil;
    dispatch_block_t call = SRInScript(^{
      [reply callWithArguments:@[ answer ?: NSNull.null ]];
    });
    UIView *view = SRFrontWebView();
    if (!view) {
      dispatch_async(dispatch_get_main_queue(), call);
      return;
    }
    [view _doAfterNextPresentationUpdate:^{
      CGPoint p = [view.window convertPoint:[[view _currentContentView] convertPoint:CGPointMake(x, y) toView:nil] toWindow:nil];
      BOOL reaches = !SRSpringBoardIsAt(p) && [SRViewTouchedAt(p) isDescendantOfView:[view _currentContentView]];
      answer = @{ @"x": @(p.x), @"y": @(p.y), @"reaches": @(reaches) };
      call();
    }];
  };
}
