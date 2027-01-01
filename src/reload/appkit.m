#include <TargetConditionals.h>
#if TARGET_OS_OSX
#include "reload.h"
#import <AppKit/AppKit.h>
#import <objc/runtime.h>

// It draws its graph again only when it lays out.
static BOOL HostsSwiftUI(NSView *view) {
  for (Class c = view.class; c; c = class_getSuperclass(c)) {
    if (strstr(class_getName(c), "13NSHostingView")) {
      return YES;
    }
  }
  return NO;
}

static void LayOutAgain(NSView *view) {
  view.needsLayout = YES;
  view.needsDisplay = YES;
  view.needsUpdateConstraints = YES;
}

static void Touch(NSViewController *controller, NSHashTable *seen, void (^injected)(id)) {
  if ([seen containsObject:controller]) {
    return;
  }
  [seen addObject:controller];
  if (SRIsOfTheApp(controller)) {
    LayOutAgain(controller.view);
  }
  injected(controller);
}

static void Visit(NSView *view, NSSet<Class> *changed, NSHashTable *seen, void (^injected)(id)) {
  if (!view || [seen containsObject:view]) {
    return;
  }
  [seen addObject:view];
  if (SRIsOfTheApp(view)) {
    LayOutAgain(view);
  } else if (HostsSwiftUI(view)) {
    view.needsLayout = YES;
  }
  if ([view isKindOfClass:NSTableView.class] && ([changed containsObject:[(NSTableView *)view dataSource].class] || [changed containsObject:[(NSTableView *)view delegate].class])) {
    [(NSTableView *)view reloadData];
  } else if ([view isKindOfClass:NSCollectionView.class] && [changed containsObject:[(NSCollectionView *)view dataSource].class]) {
    [(NSCollectionView *)view reloadData];
  }
  injected(view);
  NSViewController *owner = (NSViewController *)view.nextResponder;   // no other controller needs to know it as its child
  if ([owner isKindOfClass:NSViewController.class] && owner.viewLoaded && owner.view == view) {
    Touch(owner, seen, injected);
  }
  for (NSView *child in view.subviews) {
    Visit(child, changed, seen, injected);
  }
}

static void VisitController(NSViewController *controller, NSSet<Class> *changed, NSHashTable *seen, void (^injected)(id)) {
  if (controller.viewLoaded) {
    Touch(controller, seen, injected);
    Visit(controller.view, changed, seen, injected);
  }
  for (NSViewController *child in controller.childViewControllers) {
    VisitController(child, changed, seen, injected);
  }
}

void SRRedrawWindows(NSSet<Class> *changed, void (^injected)(id)) {
  NSHashTable *seen = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];   // equal views are two
  for (NSWindow *window in NSApp.windows) {
    if (window.windowController) {
      injected(window.windowController);
    }
    Visit(window.contentView.superview ?: window.contentView, changed, seen, injected);
    VisitController(window.contentViewController, changed, seen, injected);
  }
}
#endif
