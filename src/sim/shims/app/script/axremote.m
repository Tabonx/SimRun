// axremote.m — the elements of what another process draws inside a view of this one (a widget, a Live Activity). Here
// they are one AXRemoteElement, which only the system's accessibility clients can follow, so that process is asked for
// them (springboard/content.m), and its answer becomes accessibility elements of the view.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include "bindings.h"
#include "springboard/springboard.h"

@interface NSObject (SRRemoteElement)
@property (nonatomic, readonly) int remotePid;
@property (nonatomic, readonly) unsigned int contextId;
@end

@interface SRRemoteElement : UIAccessibilityElement
@property (nonatomic, copy) NSString *key;   // its number there
@property (nonatomic) CGRect box;            // in the view
@end
@implementation SRRemoteElement
- (CGRect)accessibilityFrame {
  UIView *view = self.accessibilityContainer;
  return view.window ? [view.window convertRect:[view convertRect:self.box toView:nil] toCoordinateSpace:view.window.windowScene.coordinateSpace] : CGRectZero;
}
- (CGPoint)accessibilityActivationPoint {
  CGRect f = self.accessibilityFrame;
  return CGPointMake(CGRectGetMidX(f), CGRectGetMidY(f));
}
@end

static const char kElements;

static id Remote(UIView *view) {
  id first = [view isKindOfClass:NSClassFromString(@"_UIScenePresentationView")] ? view.accessibilityElements.firstObject : nil;
  return [first isKindOfClass:NSClassFromString(@"AXRemoteElement")] ? first : nil;
}

BOOL SRIsRemoteView(id e) {
  return SRProcessRole() == SRRoleSpringBoard && Remote(e) != nil;
}
NSArray *SRRemoteElements(UIView *view) {
  return objc_getAssociatedObject(view, &kElements);
}

static void Update(UIView *view, NSArray<NSDictionary *> *found) {
  NSMutableDictionary<NSString *, SRRemoteElement *> *known = [NSMutableDictionary dictionary];
  for (SRRemoteElement *e in SRRemoteElements(view)) {
    known[e.key] = e;
  }
  NSMutableArray *elements = [NSMutableArray array];
  for (NSDictionary *f in found) {
    SRRemoteElement *e = known[f[@"ref"]] ?: [[SRRemoteElement alloc] initWithAccessibilityContainer:view];
    e.key = f[@"ref"];
    e.accessibilityLabel = f[@"name"];
    e.accessibilityValue = f[@"value"];
    e.accessibilityIdentifier = f[@"id"];
    e.accessibilityTraits = [f[@"traits"] unsignedLongLongValue];
    e.box = CGRectMake([f[@"x"] doubleValue], [f[@"y"] doubleValue], [f[@"width"] doubleValue], [f[@"height"] doubleValue]);
    [elements addObject:e];
  }
  objc_setAssociatedObject(view, &kElements, elements, OBJC_ASSOCIATION_RETAIN);
}

void SRRemoteRefresh(UIView *view, void (^done)(void)) {
  id remote = Remote(view);
  SRContentElements([remote remotePid], [remote contextId], ^(NSArray *found) {
    dispatch_async(dispatch_get_main_queue(), ^{
      Update(view, found);
      done();
    });
  });
}
