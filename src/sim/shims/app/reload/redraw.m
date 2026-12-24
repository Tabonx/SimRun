#include "reload.h"
#include <mach-o/dyld.h>
#include <objc/runtime.h>
#import <UIKit/UIKit.h>
#include <os/lock.h>

// A symbol of a system framework that it doesn't export.
static uintptr_t PrivateSymbol(const char *image, const char *wanted) {
  for (uint32_t i = 0; i < _dyld_image_count(); i++) {
    const char *path = _dyld_get_image_name(i), *file = strrchr(path, '/');
    if (!file || strcmp(file + 1, image)) {
      continue;
    }
    const struct mach_header_64 *header = (const void *)_dyld_get_image_header(i);
    intptr_t slide = _dyld_get_image_vmaddr_slide(i);
    const struct symtab_command *table = NULL;
    uintptr_t linkedit = 0;
    const struct load_command *command = (const void *)(header + 1);
    for (uint32_t c = 0; c < header->ncmds; c++, command = (const void *)((const char *)command + command->cmdsize)) {
      const struct segment_command_64 *segment = (const void *)command;
      if (command->cmd == LC_SYMTAB) {
        table = (const void *)command;
      } else if (command->cmd == LC_SEGMENT_64 && !strcmp(segment->segname, SEG_LINKEDIT)) {
        linkedit = segment->vmaddr + slide - segment->fileoff;
      }
    }
    if (!table || !linkedit) {
      return 0;
    }
    const struct nlist_64 *symbols = (const void *)(linkedit + table->symoff);
    const char *strings = (const char *)(linkedit + table->stroff);
    for (uint32_t s = 0; s < table->nsyms; s++) {
      if ((symbols[s].n_type & N_TYPE) == N_SECT && !strcmp(strings + symbols[s].n_un.n_strx, wanted)) {
        return symbols[s].n_value + slide;
      }
    }
  }
  return 0;
}

// Every attribute of every SwiftUI graph is out of date: bodies run again, with the state they have.
static NSUInteger InvalidateGraphs(void) {
  static uintptr_t graphs, lock;
  static void (*markAll)(void *);
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    graphs = PrivateSymbol("AttributeGraph", "__ZN2AG5Graph11_all_graphsE");
    lock = PrivateSymbol("AttributeGraph", "__ZN2AG5Graph16_all_graphs_lockE");
    markAll = (void (*)(void *))PrivateSymbol("AttributeGraph", "__ZN2AG5Graph14value_mark_allEv");
  });
  if (!graphs || !lock || !markAll) {
    return 0;
  }
  NSUInteger count = 0;
  os_unfair_lock_lock((os_unfair_lock_t)lock);
  for (void *graph = *(void **)graphs; graph; graph = *(void **)graph) {
    markAll(graph);
    count++;
  }
  os_unfair_lock_unlock((os_unfair_lock_t)lock);
  return count;
}

// Whether the object is of a class of the app's, or of a subclass. UIKit's own views aren't told to lay out again: the
// iPhone Duo's vertical bar comes out of that as big as the screen, and takes the touches meant for the app.
static BOOL IsOfTheApp(id object) {
  static NSMutableSet<NSString *> *images;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    images = [NSMutableSet set];
    SRAppImages(^(const struct mach_header_64 *header, intptr_t slide, const char *path) {
      [images addObject:@(path)];
    });
  });
  for (Class c = [object class]; c; c = class_getSuperclass(c)) {
    const char *image = class_getImageName(c);
    if (image && [images containsObject:@(image)]) {
      return YES;
    }
  }
  return NO;
}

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

static void Visit(UIView *view, NSSet<Class> *changed, void (^injected)(id)) {
  if (IsOfTheApp(view)) {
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
  for (UIView *child in view.subviews) {
    Visit(child, changed, injected);
  }
}

static void VisitController(UIViewController *controller, NSSet<Class> *changed, NSMutableSet *seen, void (^injected)(id)) {
  if (!controller || [seen containsObject:controller]) {
    return;
  }
  [seen addObject:controller];
  if (controller.viewIfLoaded) {
    if (IsOfTheApp(controller)) {
      LayOutAgain(controller.view);
    }
    injected(controller);
    if (!controller.view.window) {
      Visit(controller.view, changed, injected);
    }
  }
  for (UIViewController *child in controller.childViewControllers) {
    VisitController(child, changed, seen, injected);
  }
  VisitController(controller.presentedViewController, changed, seen, injected);
}

NSUInteger SRRedraw(NSSet<Class> *changed) {
  // the convention of InjectionIII and Inject: an object of a changed class can rebuild itself
  void (^injected)(id) = ^(id object) {
    SEL selector = NSSelectorFromString(@"injected");
    if ([changed containsObject:[object class]] && [object respondsToSelector:selector]) {
      ((void (*)(id, SEL))[object methodForSelector:selector])(object, selector);
    }
  };
  NSUInteger graphs = InvalidateGraphs();
  NSMutableSet *seen = [NSMutableSet set];
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (![scene isKindOfClass:UIWindowScene.class]) {
      continue;
    }
    for (UIWindow *window in [(UIWindowScene *)scene windows]) {
      VisitController(window.rootViewController, changed, seen, injected);
      Visit(window, changed, injected);
    }
  }
  [NSNotificationCenter.defaultCenter postNotificationName:@"INJECTION_BUNDLE_NOTIFICATION" object:changed.allObjects];
  return graphs;
}
