#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import <dlfcn.h>

typedef uint32_t CGSConnectionID;
typedef uint64_t CGSSpaceID;
static CGSConnectionID (*pSLSMainConnectionID)(void);
static CGSSpaceID (*pSLSSpaceCreate)(CGSConnectionID, int, CFDictionaryRef);
static void (*pSLSSpaceDestroy)(CGSConnectionID, CGSSpaceID);
static void (*pSLSMoveWindowsToManagedSpace)(CGSConnectionID, CFArrayRef, CGSSpaceID);
static CFArrayRef (*pSLSHWCaptureWindowList)(CGSConnectionID, uint32_t *, int, uint32_t);
static CGSSpaceID gSpace = 0;

static void LoadSL(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW);
        pSLSMainConnectionID = dlsym(sl, "SLSMainConnectionID");
        pSLSSpaceCreate = dlsym(sl, "SLSSpaceCreate");
        pSLSSpaceDestroy = dlsym(sl, "SLSSpaceDestroy");
        pSLSMoveWindowsToManagedSpace = dlsym(sl, "SLSMoveWindowsToManagedSpace");
        pSLSHWCaptureWindowList = dlsym(sl, "SLSHWCaptureWindowList");
    });
}

@interface PatternView : NSView
@property (nonatomic) NSInteger patternKind; // 0 = bright magenta/cyan stripes, 1 = pure white, 2 = pure black
@end
@implementation PatternView
- (void)drawRect:(NSRect)dirtyRect {
    if (self.patternKind == 1) {
        [NSColor.whiteColor setFill];
        NSRectFill(self.bounds);
        return;
    }
    if (self.patternKind == 2) {
        [NSColor.blackColor setFill];
        NSRectFill(self.bounds);
        return;
    }
    // High-contrast neon magenta / yellow / cyan stripes so ANY glass/vibrancy sampling is unmistakable!
    NSArray<NSColor *> *cols = @[NSColor.systemPinkColor, NSColor.systemYellowColor, NSColor.cyanColor, NSColor.systemGreenColor];
    CGFloat w = 40;
    for (CGFloat x = 0; x < self.bounds.size.width; x += w) {
        [cols[((NSInteger)(x / w)) % cols.count] setFill];
        NSRectFill(NSMakeRect(x, 0, w, self.bounds.size.height));
    }
}
@end

static BOOL CaptureWids(uint32_t *wids, int count, NSString *path) {
    LoadSL();
    CFArrayRef imgs = pSLSHWCaptureWindowList(pSLSMainConnectionID(), wids, count, 0);
    if (!imgs || CFArrayGetCount(imgs) == 0) return NO;
    CGImageRef img = (CGImageRef)CFArrayGetValueAtIndex(imgs, 0);
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
    CGImageDestinationAddImage(dest, img, NULL);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CFRelease(imgs);
    fprintf(stderr, "[GLASS] wids=[%u,%u] count=%d", wids[0], count>1?wids[1]:0, count); fprintf(stderr, " -> %zux%zu %s ok=%d\n", CGImageGetWidth(img), CGImageGetHeight(img), path.UTF8String, ok); return ok; // -> %zux%zu %s ok=%d\n", count, CGImageGetWidth(img), CGImageGetHeight(img), path.UTF8String, ok);
    return ok;
}

static void (*origOrderBack)(id, SEL, id);
static void SwizOrder(NSWindow *self, SEL _cmd, id s) {
    LoadSL();
    if (!gSpace) gSpace = pSLSSpaceCreate(pSLSMainConnectionID(), 1, NULL);
    origOrderBack(self, @selector(orderBack:), s);
    if (gSpace && self.windowNumber > 0) pSLSMoveWindowsToManagedSpace(pSLSMainConnectionID(), (__bridge CFArrayRef)@[@(self.windowNumber)], gSpace);
}
static BOOL RetYES(id s, SEL c) { return YES; }
static BOOL RetNO1(id s, SEL c, BOOL f) { return NO; }

__attribute__((constructor))
static void GlassLabInit(void) {
    origOrderBack = (void *)method_getImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderBack:)));
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(makeKeyAndOrderFront:)), (IMP)SwizOrder);
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderFront:)), (IMP)SwizOrder);
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(activateIgnoringOtherApps:)), (IMP)RetNO1);
    SEL s[] = { NSSelectorFromString(@"_hasActiveAppearance"), NSSelectorFromString(@"_hasActiveControls"), @selector(isKeyWindow), @selector(isMainWindow) };
    for (int i = 0; i < 4; i++) { Method m = class_getInstanceMethod(NSWindow.class, s[i]); if (m) method_setImplementation(m, (IMP)RetYES); }
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(isActive)), (IMP)RetYES);
    dispatch_async(dispatch_get_main_queue(), ^{ [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory]; });

    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSString *outDir = @(getenv("GLASS_OUT_DIR") ?: "/tmp");
            NSWindow *appWin = nil;
            for (NSWindow *w in NSApp.windows) { if (w.isVisible && w.windowNumber > 0 && w.frame.size.width > 200) { appWin = w; break; } }
            // Create backdrop window directly behind appWin on the SAME private SkyLight Space!
            fprintf(stderr, "[GLASS] appWin=%p num=%ld frame=%s vis=%d\n", appWin, (long)appWin.windowNumber, NSStringFromRect(appWin.frame).UTF8String, appWin.isVisible); NSRect bgFrame = NSInsetRect(appWin.frame, -60, -60);
            NSWindow *bgWin = [[NSWindow alloc] initWithContentRect:bgFrame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
            PatternView *pv = [[PatternView alloc] initWithFrame:NSMakeRect(0, 0, bgFrame.size.width, bgFrame.size.height)];
            pv.patternKind = 0; // neon stripes
            bgWin.contentView = pv;
            [bgWin orderWindow:NSWindowBelow relativeTo:appWin.windowNumber];
            pSLSMoveWindowsToManagedSpace(pSLSMainConnectionID(), (__bridge CFArrayRef)@[@(bgWin.windowNumber)], gSpace);
            [bgWin orderWindow:NSWindowBelow relativeTo:appWin.windowNumber];

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                uint32_t awid = (uint32_t)appWin.windowNumber, bwid = (uint32_t)bgWin.windowNumber;
                uint32_t single[1] = { awid };
                uint32_t pair[2] = { awid, bwid };
                CaptureWids(single, 1, [outDir stringByAppendingPathComponent:@"glass-stripes-app-only.png"]);
                CaptureWids(pair, 2, [outDir stringByAppendingPathComponent:@"glass-stripes-composited.png"]);

                // Switch backdrop to pure white!
                pv.patternKind = 1;
                [pv setNeedsDisplay:YES];
                [bgWin displayIfNeeded];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    uint32_t s2[1] = { awid }; uint32_t p2[2] = { awid, bwid };
                    CaptureWids(s2, 1, [outDir stringByAppendingPathComponent:@"glass-white-app-only.png"]);
                    CaptureWids(p2, 2, [outDir stringByAppendingPathComponent:@"glass-white-composited.png"]);
                    exit(0);
                });
            });
        });
    }];
    atexit_b(^{ if (gSpace && pSLSSpaceDestroy && pSLSMainConnectionID) pSLSSpaceDestroy(pSLSMainConnectionID(), gSpace); });
}
