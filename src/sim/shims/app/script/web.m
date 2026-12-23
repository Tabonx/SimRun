// web.m — the pages in the app's web views, for js/web.js: running JavaScript in one, and where a point of it is on the
// screen. The accessibility tree ends at a web view: its page lives in another process.
#import <UIKit/UIKit.h>
#include "script.h"

@interface UIView (SRWebView)
- (void)callAsyncJavaScript:(NSString *)source arguments:(NSDictionary *)arguments inFrame:(id)frame inContentWorld:(id)world completionHandler:(void (^)(id value, NSError *error))done;
- (UIScrollView *)scrollView;
- (UIEdgeInsets)_obscuredInsets;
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
  // point(x, y): scene points of a point of the visible page (its CSS pixels, zoom taken into account by the caller)
  web[@"point"] = ^NSDictionary *(double x, double y) {
    UIView *view = SRFrontWebView();
    if (!view) {
      return nil;
    }
    UIEdgeInsets insets = [view respondsToSelector:@selector(_obscuredInsets)] ? [view _obscuredInsets] : UIEdgeInsetsZero;
    if (UIEdgeInsetsEqualToEdgeInsets(insets, UIEdgeInsetsZero)) {
      insets = view.scrollView.adjustedContentInset;
    }
    CGPoint p = [view convertPoint:CGPointMake(x + insets.left, y + insets.top) toView:nil];
    p = [view.window convertPoint:p toWindow:nil];
    return @{ @"x": @(p.x), @"y": @(p.y) };
  };
}
