#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <execinfo.h>

static NSStatusItem *(*origSI)(id, SEL, CGFloat);
static NSStatusItem *SwizSI(NSStatusBar *self, SEL _cmd, CGFloat l) {
    void *frames[12];
    int n = backtrace(frames, 12);
    char **syms = backtrace_symbols(frames, n);
    fprintf(stderr, "=== statusItemWithLength: caller ===\n");
    for (int i = 0; i < n; i++) fprintf(stderr, "  %s\n", syms[i]);
    free(syms);
    NSStatusItem *it = origSI(self, _cmd, l);
    it.visible = NO;
    return it;
}
static void (*origSetAction)(id, SEL, SEL);
static void SwizSetAction(NSControl *self, SEL _cmd, SEL act) {
    if ([self isKindOfClass:NSStatusBarButton.class]) {
        fprintf(stderr, "[MB] NSStatusBarButton setAction:%s target=%s\n",
                act ? sel_getName(act) : "(null)",
                self.target ? NSStringFromClass([self.target class]).UTF8String : "(null)");
    }
    origSetAction(self, _cmd, act);
}
static void (*origSetTarget)(id, SEL, id);
static void SwizSetTarget(NSControl *self, SEL _cmd, id tgt) {
    if ([self isKindOfClass:NSStatusBarButton.class]) {
        fprintf(stderr, "[MB] NSStatusBarButton setTarget:%s\n", tgt ? NSStringFromClass([tgt class]).UTF8String : "(null)");
    }
    origSetTarget(self, _cmd, tgt);
}
static void (*origSetVis)(id, SEL, BOOL);
static void SwizSetVis(NSStatusItem *self, SEL _cmd, BOOL v) { origSetVis(self, _cmd, NO); }

__attribute__((constructor))
static void Init(void) {
    origSI = (void *)method_setImplementation(class_getInstanceMethod(NSStatusBar.class, @selector(statusItemWithLength:)), (IMP)SwizSI);
    origSetVis = (void *)method_setImplementation(class_getInstanceMethod(NSStatusItem.class, @selector(setVisible:)), (IMP)SwizSetVis);
    origSetAction = (void *)method_setImplementation(class_getInstanceMethod(NSControl.class, @selector(setAction:)), (IMP)SwizSetAction);
    origSetTarget = (void *)method_setImplementation(class_getInstanceMethod(NSControl.class, @selector(setTarget:)), (IMP)SwizSetTarget);
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            fflush(stderr);
            exit(0);
        });
    }];
}
