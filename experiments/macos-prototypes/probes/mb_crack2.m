#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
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
static void MoveToSpace(NSWindow *w) {
    LoadSL();
    if (!gSpace) gSpace = pSLSSpaceCreate(pSLSMainConnectionID(), 1, NULL);
    if (gSpace && w.windowNumber > 0) pSLSMoveWindowsToManagedSpace(pSLSMainConnectionID(), (__bridge CFArrayRef)@[@(w.windowNumber)], gSpace);
}

static id gMBController = nil;
static id (*origSetDelegate)(id, SEL, id);
static void (*origSetVis)(id, SEL, BOOL);
static void SwizSetVis(NSStatusItem *self, SEL _cmd, BOOL v) { origSetVis(self, _cmd, NO); }

// Catch NSStatusItem creation & inspect SwiftUI.MenuBarExtraController methods + NSStatusItem._button target/action!
static NSStatusItem *gItem = nil;
static NSStatusItem *(*origSI)(id, SEL, CGFloat);
static NSStatusItem *SwizSI(NSStatusBar *self, SEL _cmd, CGFloat l) {
    NSStatusItem *it = origSI(self, _cmd, l);
    it.visible = NO;
    gItem = it;
    return it;
}

static void (*origOrderBack)(id, SEL, id);
static void SwizOrder(NSWindow *self, SEL _cmd, id s) { origOrderBack(self, @selector(orderBack:), s); MoveToSpace(self); }
static void SwizOrderReg(NSWindow *self, SEL _cmd) { origOrderBack(self, @selector(orderBack:), nil); MoveToSpace(self); }
static BOOL RetYES(id s, SEL c) { return YES; }
static BOOL RetNO1(id s, SEL c, BOOL f) { return NO; }

__attribute__((constructor))
static void Init(void) {
    origSI = (void *)method_setImplementation(class_getInstanceMethod(NSStatusBar.class, @selector(statusItemWithLength:)), (IMP)SwizSI);
    origSetVis = (void *)method_setImplementation(class_getInstanceMethod(NSStatusItem.class, @selector(setVisible:)), (IMP)SwizSetVis);
    origOrderBack = (void *)method_getImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderBack:)));
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(makeKeyAndOrderFront:)), (IMP)SwizOrder);
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderFront:)), (IMP)SwizOrder);
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderFrontRegardless)), (IMP)SwizOrderReg);
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(activateIgnoringOtherApps:)), (IMP)RetNO1);

    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            // Inspect NSApp.delegate -> menuBarExtrasController -> MenuBarExtraController!
            Class mbCls = NSClassFromString(@"_TtC7SwiftUI22MenuBarExtraController");
            fprintf(stderr, "MenuBarExtraController class=%p\n", mbCls);
            if (mbCls) {
                unsigned int mc = 0;
                Method *ms = class_copyMethodList(mbCls, &mc);
                for (unsigned int i = 0; i < mc; i++) fprintf(stderr, "  - %s\n", sel_getName(method_getName(ms[i])));
                free(ms);
            }
            // Also check all windows currently in NSApp.windows (SwiftUI MenuBarExtra(.window) ALREADY creates its NSPanel lazily or upfront!)
            for (NSWindow *w in NSApp.windows) {
                fprintf(stderr, "win=%s title=\"%s\" vis=%d frame=%s\n",
                        NSStringFromClass(w.class).UTF8String, w.title.UTF8String ?: "", w.isVisible, NSStringFromRect(w.frame).UTF8String);
            }
            // Try accessibilityPerformPress on gItem.button!
            if (gItem.button) {
                BOOL pressed = [gItem.button accessibilityPerformPress];
                fprintf(stderr, "gItem.button accessibilityPerformPress -> %d\n", pressed);
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                for (NSWindow *w in NSApp.windows) {
                    fprintf(stderr, "AFTER press win=%s title=\"%s\" vis=%d frame=%s\n",
                            NSStringFromClass(w.class).UTF8String, w.title.UTF8String ?: "", w.isVisible, NSStringFromRect(w.frame).UTF8String);
                    if (w.isVisible && w.frame.size.width > 100 && w.frame.size.height > 60) {
                        MoveToSpace(w);
                        uint32_t wid = (uint32_t)w.windowNumber;
                        CFArrayRef imgs = pSLSHWCaptureWindowList(pSLSMainConnectionID(), &wid, 1, 0);
                        if (imgs && CFArrayGetCount(imgs) > 0) {
                            CGImageRef img = (CGImageRef)CFArrayGetValueAtIndex(imgs, 0);
                            NSString *p = [@(getenv("MB_OUT_DIR") ?: "/tmp") stringByAppendingPathComponent:@"menubar-extra.png"];
                            CGImageDestinationRef d = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:p], (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
                            CGImageDestinationAddImage(d, img, NULL);
                            CGImageDestinationFinalize(d);
                            CFRelease(d);
                            fprintf(stderr, "CAPTURED MenuBarExtra %zux%zu -> %s\n", CGImageGetWidth(img), CGImageGetHeight(img), p.UTF8String);
                            CFRelease(imgs);
                        }
                    }
                }
                fflush(stderr);
                exit(0);
            });
        });
    }];
    atexit_b(^{ if (gSpace && pSLSSpaceDestroy && pSLSMainConnectionID) pSLSSpaceDestroy(pSLSMainConnectionID(), gSpace); });
}
