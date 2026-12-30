#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>

static NSMutableArray<NSStatusItem *> *gItems;
static NSStatusItem *(*origSI)(id, SEL, CGFloat);
static NSStatusItem *SwizSI(NSStatusBar *self, SEL _cmd, CGFloat l) {
    NSStatusItem *it = origSI(self, _cmd, l);
    it.visible = NO;
    if (!gItems) gItems = [NSMutableArray array];
    [gItems addObject:it];
    return it;
}
static void (*origSetVis)(id, SEL, BOOL);
static void SwizSetVis(NSStatusItem *self, SEL _cmd, BOOL v) { origSetVis(self, _cmd, NO); }

__attribute__((constructor))
static void Init(void) {
    origSI = (void *)method_setImplementation(class_getInstanceMethod(NSStatusBar.class, @selector(statusItemWithLength:)), (IMP)SwizSI);
    origSetVis = (void *)method_setImplementation(class_getInstanceMethod(NSStatusItem.class, @selector(setVisible:)), (IMP)SwizSetVis);
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSStatusItem *it = gItems.firstObject;
            fprintf(stderr, "statusItem=%p menu=%p button=%p target=%p action=%s\n",
                    it, it.menu, it.button, it.button.target, it.button.action ? sel_getName(it.button.action) : "(null)");
            fprintf(stderr, "button.cell=%p target=%p action=%s\n",
                    it.button.cell, it.button.cell.target, it.button.cell.action ? sel_getName(it.button.cell.action) : "(null)");
            fprintf(stderr, "button.gestureRecognizers=%lu\n", (unsigned long)it.button.gestureRecognizers.count);
            for (NSGestureRecognizer *gr in it.button.gestureRecognizers) {
                fprintf(stderr, "  gr=%s target=%p action=%s\n",
                        NSStringFromClass(gr.class).UTF8String, gr.target, gr.action ? sel_getName(gr.action) : "(null)");
            }
            fprintf(stderr, "button.subviews=%lu\n", (unsigned long)it.button.subviews.count);
            for (NSView *sv in it.button.subviews) {
                fprintf(stderr, "  subview=%s\n", NSStringFromClass(sv.class).UTF8String);
            }
            // Also check NSStatusItem's private target/action/delegate ivars!
            unsigned int ic = 0;
            Ivar *ivars = class_copyIvarList(it.class, &ic);
            for (unsigned int i = 0; i < ic; i++) {
                const char *nm = ivar_getName(ivars[i]);
                if (strstr(nm, "delegate") || strstr(nm, "Delegate") || strstr(nm, "target") || strstr(nm, "menu") || strstr(nm, "window") || strstr(nm, "behavior") || strstr(nm, "popover")) {
                    id val = object_getIvar(it, ivars[i]);
                    fprintf(stderr, "  ivar %s = %s (%p)\n", nm, val ? NSStringFromClass([val class]).UTF8String : "nil", val);
                }
            }
            free(ivars);
            fflush(stderr);
            exit(0);
        });
    }];
}
