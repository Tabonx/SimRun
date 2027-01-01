// web.m — the pages in the app's web views. js/webpage.js runs in them, in a JavaScript world of its own, and tells what is on them; js/web.js
// runs what a script gives it in the one in front.
#include "platform.h"
#include "script.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

@interface NSObject (SRWebView)   // WebKit isn't linked
+ (id)worldWithName:(NSString *)name;
+ (id)pageWorld;
- (void)evaluateJavaScript:(NSString *)source inFrame:(id)frame inContentWorld:(id)world completionHandler:(void (^)(id value, NSError *error))done;
- (void)callAsyncJavaScript:(NSString *)source arguments:(NSDictionary *)arguments inFrame:(id)frame inContentWorld:(id)world completionHandler:(void (^)(id value, NSError *error))done;
- (void)_doAfterNextPresentationUpdate:(void (^)(void))update;
@end
@protocol SRView   // UIKit's and AppKit's
@property (readonly, getter=isHidden) BOOL hidden;
@property (readonly) CALayer *layer;
@property (readonly) NSArray<id<SRView>> *subviews;
@end

@implementation SRPage
@end

SRPage *SRPageOf(id web) {
  static const char kPage;
  SRPage *page = objc_getAssociatedObject(web, &kPage);
  if (!page) {
    page = [SRPage new];
    objc_setAssociatedObject(web, &kPage, page, OBJC_ASSOCIATION_RETAIN);
  }
  return page;
}

CGRect SRPageBox(NSDictionary *box) {
  return CGRectMake([box[@"x"] doubleValue], [box[@"y"] doubleValue], [box[@"width"] doubleValue], [box[@"height"] doubleValue]);
}

#if TARGET_OS_IPHONE
// The app draws a page in one of its next frames, which on a manual clock come only while a script waits for the app's time.
static void PassFrames(int most, BOOL (^enough)(void)) {
  if (most && !enough()) {
    SRScriptAfter(1000 / 60.0, ^{
      SRScriptAfterReal(50, ^{   // the page's own process takes real time
        PassFrames(most - 1, enough);
      });
    });
  }
}
#endif

// A page can be read before it is drawn: on iOS before the web view zooms to it, on a Mac long before, but only the first time.
static void WhenDrawn(id web, dispatch_block_t then) {
#if TARGET_OS_IPHONE
  __block BOOL drawn = NO;
  [web _doAfterNextPresentationUpdate:^{
    drawn = YES;
    then();
  }];
  PassFrames(20, ^{
    return drawn;
  });
#else
  if (SRPageOf(web).answer) {
    then();
    return;
  }
  __block BOOL over = NO;
  dispatch_block_t once = ^{
    if (!over) {
      over = YES;
      then();
    }
  };
  [web _doAfterNextPresentationUpdate:once];
  SRScriptAfterReal(500, once);   // one that waits for its style sheet isn't drawn, but has elements
#endif
}

static NSString *gSource;   // webpage.js
static void Ask(id web, NSString *call, void (^answer)(NSDictionary *found)) {
  static id world;   // WebKit makes another of that name, without the numbers, once nobody holds it
  world = world ?: [NSClassFromString(@"WKContentWorld") worldWithName:@"SkyRoom"];
  [web evaluateJavaScript:[gSource stringByAppendingString:call] inFrame:nil inContentWorld:world completionHandler:^(id result, NSError *error) {
    NSData *json = [result isKindOfClass:NSString.class] ? [result dataUsingEncoding:NSUTF8StringEncoding] : nil;
    answer(json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL] : nil);
  }];
}

static NSHashTable *gAsked;   // web views, the last time
void SRAskPages(NSArray *webs, NSString *source, id (^element)(id web, NSDictionary *found, id known), dispatch_block_t done) {
  gSource = source;
  gAsked = [NSHashTable weakObjectsHashTable];
  for (id web in webs) {
    [gAsked addObject:web];
  }
  __block BOOL finished = NO;
  NSMutableArray *left = [webs mutableCopy];
  dispatch_block_t finish = ^{
    if (!finished) {
      finished = YES;
      for (id web in left) {
        SRPageOf(web).problem = @"the page doesn't answer";
      }
      done();
    }
  };
  for (id web in webs) {
    WhenDrawn(web, ^{
      Ask(web, @"()", ^(NSDictionary *found) {
        SRPage *page = SRPageOf(web);
        page.problem = found ? nil : @"the page can't be read";
        if (found) {
          NSMutableDictionary *byNumber = [NSMutableDictionary dictionary];
          NSMutableArray *elements = [NSMutableArray array];
          page.answer = found;
          for (NSDictionary *f in found[@"elements"]) {
            id e = element(web, f, page.byNumber[f[@"n"]]);
            byNumber[f[@"n"]] = e;
            [elements addObject:e];
          }
          page.byNumber = byNumber;
          page.elements = elements;
        }
        [left removeObjectIdenticalTo:web];
        if (!left.count) {
          finish();
        }
      });
    });
  }
  SRScriptAfterReal(1000, finish);   // a page that hangs
}

static int gActing;
BOOL SRPagesAct(void) {
  return gActing > 0;
}
void SRActOnPage(id web, NSNumber *number, NSString *what) {
  __block BOOL over = NO;
  dispatch_block_t end = ^{
    gActing -= !over;
    over = YES;
  };
  gActing++;
  Ask(web, [NSString stringWithFormat:@"(%@, '%@')", number, what], ^(NSDictionary *found) {
    WhenDrawn(web, end);
  });
  SRScriptAfterReal(1000, end);
}

static BOOL IsSeen(id<SRView> view) {
  CALayer *root = view.layer;
  while (root.superlayer) {
    root = root.superlayer;
  }
  return CGRectIntersectsRect([view.layer convertRect:view.layer.bounds toLayer:root], root.bounds) && !CGRectIsEmpty(view.layer.bounds);
}

static id WebViewIn(id<SRView> view) {
  if (view.hidden || (view.layer && view.layer.opacity < 0.01)) {
    return nil;
  }
  for (id<SRView> sub in view.subviews.reverseObjectEnumerator) {
    id found = WebViewIn(sub);
    if (found) {
      return found;
    }
  }
  return [(id)view isKindOfClass:NSClassFromString(@"WKWebView")] ? view : nil;
}

void SRInstallWebBindings(JSValue *native, NSArray *(^views)(void)) {
  JSValue *web = [SRJSValueClass() valueWithNewObjectInContext:native.context];
  native[@"web"] = web;
  // ask(view, call, reply): what webpage.js answers to the call in the web view with that ref; nothing if it doesn't within a second
  web[@"ask"] = ^(NSString *view, NSString *call, JSValue *reply) {
    void (^inScript)(dispatch_block_t) = SRScriptScope();
    __block BOOL over = NO;
    void (^answer)(NSDictionary *) = ^(NSDictionary *found) {
      if (!over) {
        over = YES;
        inScript(^{
          [reply callWithArguments:found ? @[ found ] : @[]];
        });
      }
    };
    Ask(SRElementFor(view), call, answer);
    SRScriptAfterReal(1000, ^{
      answer(nil);
    });
  };
  // filling(later): whether a page that was asked last and that can be seen may still be filled; then it calls later() in a moment, to ask again
  web[@"filling"] = ^BOOL(JSValue *later) {
    NSArray *asked = gAsked.allObjects;
    gAsked = nil;   // one that is gone is asked no more
    for (id view in asked) {
      SRPage *page = SRPageOf(view);
      if (IsSeen(view) && !page.problem && [page.answer[@"filling"] boolValue]) {
        SRScriptAfterReal(50, SRInScript(^{
          [later callWithArguments:@[]];
        }));
        return YES;
      }
    }
    return NO;
  };
  // run(source, args, reply): reply(value, error); error "no web view" when there is none
  web[@"run"] = ^(NSString *source, JSValue *args, JSValue *reply) {
    void (^inScript)(dispatch_block_t) = SRScriptScope();
    void (^answer)(id, NSString *) = ^(id value, NSString *error) {
      inScript(^{
        [reply callWithArguments:@[ value ?: NSNull.null, error ?: NSNull.null ]];
      });
    };
    id front = nil;
    for (id view in views()) {
      front = front ?: WebViewIn(view);
    }
    if (!front) {
      SRRunOnMain(0, ^{
        answer(nil, @"no web view");
      });
      return;
    }
    [front callAsyncJavaScript:source arguments:[args toDictionary] inFrame:nil inContentWorld:[NSClassFromString(@"WKContentWorld") pageWorld]
             completionHandler:^(id value, NSError *error) {
      answer(value, error.userInfo[@"WKJavaScriptExceptionMessage"] ?: error.localizedDescription);
    }];
  };
}
