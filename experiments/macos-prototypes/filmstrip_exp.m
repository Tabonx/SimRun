#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <dlfcn.h>

typedef uint32_t CGSConnectionID;
typedef uint64_t CGSSpaceID;

int main(int argc, char **argv) {
    NSString *outDir = argc > 1 ? @(argv[1]) : @"/tmp";
    (void)NSApplication.sharedApplication;
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];

    void *sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW);
    CGSConnectionID (*slsMain)(void) = dlsym(sl, "SLSMainConnectionID");
    CGSSpaceID (*slsCreate)(CGSConnectionID, int, CFDictionaryRef) = dlsym(sl, "SLSSpaceCreate");
    void (*slsDestroy)(CGSConnectionID, CGSSpaceID) = dlsym(sl, "SLSSpaceDestroy");
    void (*slsMove)(CGSConnectionID, CFArrayRef, CGSSpaceID) = dlsym(sl, "SLSMoveWindowsToManagedSpace");
    CFArrayRef (*slsCapture)(CGSConnectionID, uint32_t *, int, uint32_t) = dlsym(sl, "SLSHWCaptureWindowList");

    CGSConnectionID cid = slsMain();
    CGSSpaceID space = slsCreate(cid, 1, NULL);

    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(200, 200, 420, 120)
                                              styleMask:NSWindowStyleMaskTitled
                                                backing:NSBackingStoreBuffered defer:NO];
    w.title = @"Animation Filmstrip";
    w.contentView.wantsLayer = YES;
    CALayer *root = w.contentView.layer;
    root.backgroundColor = [NSColor colorWithWhite:0.12 alpha:1.0].CGColor;

    // Animated sliding box from x=20 to x=340 over 1.0s!
    CALayer *box = [CALayer layer];
    box.frame = CGRectMake(20, 25, 60, 60);
    box.cornerRadius = 12;
    box.backgroundColor = NSColor.systemCyanColor.CGColor;
    [root addSublayer:box];

    [w orderBack:nil];
    slsMove(cid, (__bridge CFArrayRef)@[@(w.windowNumber)], space);

    // Freeze CoreAnimation clock at t=0 via speed=0 & step timeOffset frame-by-frame!
    CFTimeInterval base = [root convertTime:CACurrentMediaTime() fromLayer:nil];
    root.speed = 0.0;
    root.timeOffset = base;

    CABasicAnimation *anim = [CABasicAnimation animationWithKeyPath:@"position.x"];
    anim.fromValue = @(50.0);
    anim.toValue = @(370.0);
    anim.duration = 1.0;
    anim.beginTime = base;
    anim.fillMode = kCAFillModeBoth;
    anim.removedOnCompletion = NO;
    [box addAnimation:anim forKey:@"slide"];

    double steps[] = { 0.0, 0.25, 0.50, 0.75, 1.0 };
    uint32_t wid = (uint32_t)w.windowNumber;
    for (int i = 0; i < 5; i++) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        root.timeOffset = base + steps[i];
        [CATransaction commit];
        [CATransaction flush];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.06]];

        CFArrayRef imgs = slsCapture(cid, &wid, 1, 0);
        if (imgs && CFArrayGetCount(imgs) > 0) {
            CGImageRef img = (CGImageRef)CFArrayGetValueAtIndex(imgs, 0);
            NSString *p = [outDir stringByAppendingFormat:@"/filmstrip-t%03d.png", (int)(steps[i] * 100)];
            CGImageDestinationRef d = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:p], (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
            CGImageDestinationAddImage(d, img, NULL);
            CGImageDestinationFinalize(d);
            CFRelease(d);
            fprintf(stderr, "[FILMSTRIP] t=%.2fs -> %zux%zu %s\n", steps[i], CGImageGetWidth(img), CGImageGetHeight(img), p.UTF8String);
            CFRelease(imgs);
        }
    }
    [w close];
    slsDestroy(cid, space);
    return 0;
}
