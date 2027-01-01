#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#include "reload.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

// It draws its graph again only when it lays out.
static BOOL HostsSwiftUI(UIView *view) {
  for (Class c = view.class; c; c = class_getSuperclass(c)) {
    if (strstr(class_getName(c), "14_UIHostingView")) {
      return YES;
    }
  }
  return NO;
}

static void LayOutAgain(UIView *view) {
  [view setNeedsLayout];
  [view setNeedsDisplay];
  [view setNeedsUpdateConstraints];
}

static void VisitController(UIViewController *controller, NSSet<Class> *changed, NSHashTable *seen, void (^injected)(id));

static void Visit(UIView *view, NSSet<Class> *changed, NSHashTable *seen, void (^injected)(id)) {
  if ([seen containsObject:view]) {
    return;
  }
  [seen addObject:view];
  if (SRIsOfTheApp(view)) {
    LayOutAgain(view);
  } else if (HostsSwiftUI(view)) {
    [view setNeedsLayout];
  }
  if ([view isKindOfClass:UITableView.class] && [changed containsObject:[(UITableView *)view dataSource].class]) {
    [(UITableView *)view reloadData];
  } else if ([view isKindOfClass:UICollectionView.class] && [changed containsObject:[(UICollectionView *)view dataSource].class]) {
    [(UICollectionView *)view reloadData];
  }
  injected(view);
  UIViewController *owner = (UIViewController *)view.nextResponder;   // no other controller needs to know it as its child
  if ([owner isKindOfClass:UIViewController.class] && owner.viewIfLoaded == view) {
    VisitController(owner, changed, seen, injected);
  }
  for (UIView *child in view.subviews) {
    Visit(child, changed, seen, injected);
  }
}

static void VisitController(UIViewController *controller, NSSet<Class> *changed, NSHashTable *seen, void (^injected)(id)) {
  if (!controller || [seen containsObject:controller]) {
    return;
  }
  [seen addObject:controller];
  if (controller.viewIfLoaded) {
    if (SRIsOfTheApp(controller)) {
      LayOutAgain(controller.view);
    }
    injected(controller);
    Visit(controller.view, changed, seen, injected);
  }
  for (UIViewController *child in controller.childViewControllers) {
    VisitController(child, changed, seen, injected);
  }
  VisitController(controller.presentedViewController, changed, seen, injected);
}

void SRRedrawWindows(NSSet<Class> *changed, void (^injected)(id)) {
  NSHashTable *seen = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];   // equal views are two
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (![scene isKindOfClass:UIWindowScene.class]) {
      continue;
    }
    for (UIWindow *window in [(UIWindowScene *)scene windows]) {
      VisitController(window.rootViewController, changed, seen, injected);
      Visit(window, changed, seen, injected);
    }
  }
}
#endif
