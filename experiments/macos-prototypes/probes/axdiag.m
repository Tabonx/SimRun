#import <AppKit/AppKit.h>
#import <objc/runtime.h>

static void DumpView(id obj, int d, NSMutableSet *seen) {
    if (!obj || d > 10 || [seen containsObject:obj]) return;
    [seen addObject:obj];
    NSString *cls = NSStringFromClass([obj class]);
    NSString *role = [obj respondsToSelector:@selector(accessibilityRole)] ? [obj accessibilityRole] : nil;
    NSString *ident = [obj respondsToSelector:@selector(accessibilityIdentifier)] ? [obj accessibilityIdentifier] : nil;
    NSString *title = [obj respondsToSelector:@selector(accessibilityTitle)] ? [obj accessibilityTitle] : nil;
    id val = [obj respondsToSelector:@selector(accessibilityValue)] ? [obj accessibilityValue] : nil;
    NSArray *axc = [obj respondsToSelector:@selector(accessibilityChildren)] ? [obj accessibilityChildren] : nil;
    NSArray *subs = [obj isKindOfClass:NSView.class] ? [(NSView *)obj subviews] : nil;
    fprintf(stderr, "%*s%s role=%s id=%s title=%s val=%s axc=%lu subs=%lu\n",
            d*2, "", cls.UTF8String, role.UTF8String ?: "-", ident.UTF8String ?: "-",
            title.UTF8String ?: "-", [val isKindOfClass:NSString.class] ? [val UTF8String] : "-",
            (unsigned long)axc.count, (unsigned long)subs.count);
    for (id c in axc) DumpView(c, d + 1, seen);
    for (id c in subs) DumpView(c, d + 1, seen);
}

__attribute__((constructor))
static void Init(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    });
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            for (NSWindow *w in NSApp.windows) {
                if (w.frame.size.width > 200) {
                    fprintf(stderr, "=== BEFORE accessibilityEnhancedUserInterface ===\n");
                    DumpView(w.contentView, 0, [NSMutableSet set]);
                    // Now test triggering AppKit's AX via AXUIElementCreateApplication(getpid()) OR NSAccessibilityPostNotification!
                    AXUIElementRef selfApp = AXUIElementCreateApplication(getpid());
                    CFTypeRef wins = NULL;
                    AXError err = AXUIElementCopyAttributeValue(selfApp, kAXWindowsAttribute, &wins);
                    fprintf(stderr, "=== self AXUIElement err=%d wins=%p ===\n", (int)err, wins);
                    if (wins) CFRelease(wins);
                    CFRelease(selfApp);
                    fprintf(stderr, "=== AFTER self AXUIElement ===\n");
                    DumpView(w.contentView, 0, [NSMutableSet set]);
                    fflush(stderr);
                    exit(0);
                }
            }
        });
    }];
}
