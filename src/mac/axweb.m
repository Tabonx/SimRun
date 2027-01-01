// axweb.m — what is on a web page, for ax.m. The page's own accessibility is in a process of WebKit's, which answers only those whom macOS
// allows to control the Mac. So the page is asked itself (script/web.m).
#import "mac.h"
#include "script/script.h"

@interface NSView (SRWebView)   // WebKit isn't linked
@property (readonly) CGFloat pageZoom, magnification;
@property (readonly) NSEdgeInsets obscuredContentInsets;   // since macOS 26
@property (readonly) CGFloat _topContentInset;
@end

@interface SRWebElement : NSAccessibilityElement
@property (weak) NSView *web;
@property NSDictionary *found;
@end

@implementation SRWebElement
- (NSRect)onScreen:(NSString *)box {
  NSView *web = self.web;
  NSDictionary *page = SRPageOf(web).answer;
  CGFloat scale = web.pageZoom * web.magnification;
  NSEdgeInsets covered = [web respondsToSelector:@selector(obscuredContentInsets)] ? web.obscuredContentInsets : NSEdgeInsetsMake(web._topContentInset, 0, 0, 0);
  CGRect r = CGRectOffset(SRPageBox(self.found[box]), -[page[@"x"] doubleValue], -[page[@"y"] doubleValue]);
  r = CGRectOffset(CGRectApplyAffineTransform(r, CGAffineTransformMakeScale(scale, scale)), covered.left, covered.top);
  return [web.window convertRectToScreen:[web convertRect:r toView:nil]];
}
- (id)accessibilityParent {
  return self.web;
}
- (NSRect)accessibilityFrame {
  return [self onScreen:@"box"];
}
- (BOOL)accessibilityPerformPress {
  SRActOnPage(self.web, self.found[@"n"], @"click");
  return YES;
}
@end

BOOL SRMacWebScrollsAt(NSView *web, NSPoint onScreen) {   // also while the scroller is hidden
  NSPoint p = [web convertPoint:[web.window convertPointFromScreen:onScreen] fromView:nil];
  CGFloat width = [NSScroller scrollerWidthForControlSize:NSControlSizeRegular scrollerStyle:NSScrollerStyleLegacy];
  NSDictionary *page = SRPageOf(web).answer;
  return ([page[@"right"] boolValue] && p.x >= NSMaxX(web.bounds) - width) || ([page[@"bottom"] boolValue] && p.y >= NSMaxY(web.bounds) - width);
}
NSString *SRMacWebNode(SRWebElement *e) {
  return [e.found[@"n"] stringValue];
}
NSRect SRMacWebSeen(SRWebElement *e) {
  return [e onScreen:@"seen"];
}
NSDictionary *SRMacWebSays(SRWebElement *e) {
  NSMutableDictionary *says = [[e.found dictionaryWithValuesForKeys:@[ @"role", @"name", @"value", @"id", @"domId", @"selected", @"disabled", @"focused" ]] mutableCopy];
  BOOL on = [says[@"value"] isEqual:@"1"];
  for (NSString *key in says.allKeys) {   // a text has only a name
    says[key] = says[key] != NSNull.null ? says[key] : [@[ @"selected", @"disabled", @"focused" ] containsObject:key] ? @NO : @"";
  }
  if ([says[@"role"] isEqual:@"radio"]) {
    [says addEntriesFromDictionary:@{ @"value": @"", @"selected": @(on) }];
  } else if ([@[ @"checkbox", @"switch" ] containsObject:says[@"role"]]) {
    says[@"value"] = on ? @"on" : @"off";
  }
  says[@"traits"] = [e.found[@"picks"] boolValue] ? @[ NSAccessibilityDateTimeAreaRole ] : @[];
  return says;
}
BOOL SRMacWebScroll(SRWebElement *e) {
  BOOL onPage = [e isKindOfClass:SRWebElement.class];
  if (onPage) {
    SRActOnPage(e.web, e.found[@"n"], @"scroll");
  }
  return onPage;
}
void SRMacWebRefresh(NSArray *webs, NSString *source, dispatch_block_t done) {
  SRAskPages(webs, source, ^id(NSView *web, NSDictionary *found, SRWebElement *e) {
    e = e ?: [SRWebElement new];
    e.web = web;
    e.found = found;
    return e;
  }, done);
}
