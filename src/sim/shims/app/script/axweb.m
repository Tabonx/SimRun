// axweb.m — a web view's elements. The accessibility tree of a web page is in WebKit's own process and only the system's
// accessibility clients can reach it there (in the app it is one AXRemoteElement), so the page is asked itself:
// js/webpage.js runs in it, in a JavaScript world of its own, and what it finds becomes accessibility elements of the
// web view that ax.m collects like any others. Asking takes a round trip, so SRWebRefresh comes first.
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>
#include "script.h"

@interface SRWebElement : UIAccessibilityElement
@property (nonatomic, weak) WKWebView *web;
@property (nonatomic, copy) NSString *source;
@property (nonatomic) NSNumber *number;
@property (nonatomic) CGRect box, seen;   // on the page
@end

static void SRAskPage(WKWebView *web, NSString *source, void (^answer)(id)) {   // WebKit isn't linked
  static WKContentWorld *world;   // WebKit makes another of that name, without the numbers, once nobody holds it
  world = world ?: [NSClassFromString(@"WKContentWorld") worldWithName:@"SimRun"];
  [web evaluateJavaScript:source inFrame:nil inContentWorld:world completionHandler:^(id result, NSError *error) {
    NSData *json = [result isKindOfClass:NSString.class] ? [result dataUsingEncoding:NSUTF8StringEncoding] : nil;
    answer(json ? [NSJSONSerialization JSONObjectWithData:json options:NSJSONReadingFragmentsAllowed error:NULL] : nil);
  }];
}

@interface WKWebView (SimRun)
- (void)_doAfterNextPresentationUpdate:(void (^)(void))update;
- (UIView *)_currentContentView;
@end

static int gActing;

BOOL SRWebActs(void) {
  return gActing > 0;
}

@implementation SRWebElement
- (CGRect)onScreen:(CGRect)box {
  UIView *page = self.accessibilityContainer;
  return page.window ? [page.window convertRect:[page convertRect:box toView:nil] toCoordinateSpace:page.window.windowScene.coordinateSpace]
                     : CGRectZero;
}
- (CGRect)accessibilityFrame {
  return [self onScreen:self.box];
}
- (CGPoint)accessibilityActivationPoint {
  CGRect f = [self onScreen:self.seen];
  return CGPointMake(CGRectGetMidX(f), CGRectGetMidY(f));
}
- (BOOL)act:(NSString *)what {
  WKWebView *web = self.web;
  if (!web) {
    return NO;
  }
  gActing++;
  SRAskPage(web, [NSString stringWithFormat:@"%@(%@, '%@')", self.source, self.number, what], ^(id result) {
    [web _doAfterNextPresentationUpdate:^{
      gActing--;
    }];
  });
  return YES;
}
- (BOOL)accessibilityActivate {
  return [self act:@"click"];
}
- (BOOL)_accessibilityScrollToVisible {
  return [self act:@"scroll"];
}
@end

CGRect SRWebSeen(id element) {
  return [element onScreen:[element seen]];
}

static const char kElements;

NSArray *SRWebElements(UIView *web) {
  return objc_getAssociatedObject(web, &kElements);
}

static UIAccessibilityTraits SRTraitsOf(NSDictionary *e) {
  static NSDictionary<NSString *, NSNumber *> *byRole;
  byRole = byRole ?: @{ @"button": @(UIAccessibilityTraitButton), @"link": @(UIAccessibilityTraitLink), @"heading": @(UIAccessibilityTraitHeader),
                        @"image": @(UIAccessibilityTraitImage), @"text": @(UIAccessibilityTraitStaticText), @"slider": @(UIAccessibilityTraitAdjustable),
                        @"switch": @(UIAccessibilityTraitToggleButton), @"textbox": @(kSRTraitTextEntry),
                        @"searchbox": @(kSRTraitTextEntry | UIAccessibilityTraitSearchField) };
  UIAccessibilityTraits t = byRole[e[@"role"]].unsignedLongLongValue;
  t |= [e[@"selected"] boolValue] ? UIAccessibilityTraitSelected : 0;
  t |= [e[@"disabled"] boolValue] ? UIAccessibilityTraitNotEnabled : 0;
  t |= [e[@"focused"] boolValue] && (t & kSRTraitTextEntry) ? kSRTraitIsEditing : 0;
  return t;
}

static CGRect SRBox(NSDictionary *r) {
  return CGRectMake([r[@"x"] doubleValue], [r[@"y"] doubleValue], [r[@"width"] doubleValue], [r[@"height"] doubleValue]);
}

static void SRUpdate(WKWebView *web, NSString *source, NSArray<NSDictionary *> *found) {
  NSMutableDictionary<NSNumber *, SRWebElement *> *known = [NSMutableDictionary dictionary];
  for (SRWebElement *e in SRWebElements(web)) {
    known[e.number] = e;
  }
  NSMutableArray *elements = [NSMutableArray array];
  for (NSDictionary *f in found) {
    SRWebElement *e = known[f[@"n"]];
    if (!e) {
      e = [[SRWebElement alloc] initWithAccessibilityContainer:[web _currentContentView]];
      e.web = web;
      e.source = source;
      e.number = f[@"n"];
    }
    e.accessibilityLabel = f[@"name"];
    e.accessibilityValue = f[@"value"];
    e.accessibilityIdentifier = f[@"id"];
    e.accessibilityTraits = SRTraitsOf(f);
    e.box = SRBox(f[@"box"]);
    e.seen = SRBox(f[@"seen"]);
    [elements addObject:e];
  }
  objc_setAssociatedObject(web, &kElements, elements, OBJC_ASSOCIATION_RETAIN);
}

void SRWebRefresh(NSArray<UIView *> *webs, NSString *source, void (^done)(void)) {
  __block BOOL finished = NO;
  __block NSUInteger left = webs.count;
  void (^finish)(void) = ^{
    if (!finished) {
      finished = YES;
      done();
    }
  };
  for (WKWebView *web in webs) {
    // a page that has just loaded is laid out before the web view zooms to it: ask once the screen has caught up
    [web _doAfterNextPresentationUpdate:^{
      SRAskPage(web, [source stringByAppendingString:@"()"], ^(id found) {
        if ([found isKindOfClass:NSArray.class]) {
          SRUpdate(web, source, found);
        }
        if (--left == 0) {
          finish();
        }
      });
    }];
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), finish);   // a page that hangs
}
