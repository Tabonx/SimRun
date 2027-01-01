// axweb.m — a web view's elements. The accessibility tree of a web page is in WebKit's own process and only the system's
// accessibility clients can reach it there (in the app it is one AXRemoteElement), so the page is asked itself (script/web.m),
// and what it finds becomes accessibility elements of the web view that ax.m collects like any others. Asking takes a round
// trip, so SRWebRefresh comes first.
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#include "bindings.h"

@interface SRWebElement : UIAccessibilityElement
@property (nonatomic, weak) WKWebView *web;
@property (nonatomic) NSNumber *number;
@property (nonatomic) NSString *domID;
@property (nonatomic) NSString *role;
@property (nonatomic) CGRect box, seen;   // on the page
@end

@interface WKWebView (SkyRoom)
- (UIView *)_currentContentView;
@end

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
  if (self.web) {
    SRActOnPage(self.web, self.number, what);
  }
  return self.web != nil;
}
- (BOOL)accessibilityActivate {
  return [self act:@"click"];
}
- (BOOL)_accessibilityScrollToVisible {
  return [self act:@"scroll"];
}
@end

NSString *SRWebNode(id element) {
  return [element isKindOfClass:SRWebElement.class] ? [(SRWebElement *)element number].stringValue : nil;
}
NSString *SRWebDOMID(id element) {
  return [element isKindOfClass:SRWebElement.class] ? [(SRWebElement *)element domID] : nil;
}
NSString *SRWebRole(id element) {
  return [element isKindOfClass:SRWebElement.class] ? [(SRWebElement *)element role] : nil;
}
CGRect SRWebSeen(id element) {
  return [element onScreen:[element seen]];
}

static UIAccessibilityTraits SRTraitsOf(NSDictionary *e) {
  static NSDictionary<NSString *, NSNumber *> *byRole;
  byRole = byRole ?: @{ @"button": @(UIAccessibilityTraitButton), @"link": @(UIAccessibilityTraitLink), @"heading": @(UIAccessibilityTraitHeader),
                        @"image": @(UIAccessibilityTraitImage), @"text": @(UIAccessibilityTraitStaticText), @"slider": @(UIAccessibilityTraitAdjustable),
                        @"switch": @(UIAccessibilityTraitToggleButton),
                        @"checkbox": @(UIAccessibilityTraitToggleButton), @"radio": @(UIAccessibilityTraitToggleButton),
                        @"combobox": @(UIAccessibilityTraitButton), @"tab": @(UIAccessibilityTraitButton), @"textbox": @(kSRTraitTextEntry),
                        @"searchbox": @(kSRTraitTextEntry | UIAccessibilityTraitSearchField) };
  UIAccessibilityTraits t = byRole[e[@"role"]].unsignedLongLongValue;
  t |= [e[@"selected"] boolValue] ? UIAccessibilityTraitSelected : 0;
  t |= [e[@"disabled"] boolValue] ? UIAccessibilityTraitNotEnabled : 0;
  t |= [e[@"focused"] boolValue] && (t & kSRTraitTextEntry) ? kSRTraitIsEditing : 0;
  return t;
}

void SRWebRefresh(NSArray<UIView *> *webs, NSString *source, void (^done)(void)) {
  SRAskPages(webs, source, ^id(WKWebView *web, NSDictionary *found, SRWebElement *e) {
    if (!e) {
      e = [[SRWebElement alloc] initWithAccessibilityContainer:[web _currentContentView]];
      e.web = web;
      e.number = found[@"n"];
    }
    e.accessibilityLabel = found[@"name"];
    e.role = found[@"role"];
    e.accessibilityValue = found[@"value"];
    e.accessibilityIdentifier = found[@"id"];
    e.domID = found[@"domId"];
    e.accessibilityTraits = SRTraitsOf(found);
    e.box = SRPageBox(found[@"box"]);
    e.seen = SRPageBox(found[@"seen"]);
    return e;
  }, done);
}
