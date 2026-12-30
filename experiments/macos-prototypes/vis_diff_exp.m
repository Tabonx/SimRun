// Prototype B: Captures window PNG + AX element geometry + AGAttribute + AttributeGraph JSON
// so semantic_visual_diff.py can blame changed pixel bounding boxes directly to View + File.swift:line!
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import <dlfcn.h>

typedef uint32_t CGSConnectionID;
static CGSConnectionID (*pSLSMainConnectionID)(void);
static uint64_t (*pSLSSpaceCreate)(CGSConnectionID, int, CFDictionaryRef);
static void (*pSLSMoveWindowsToManagedSpace)(CGSConnectionID, CFArrayRef, uint64_t);
static CFArrayRef (*pSLSHWCaptureWindowList)(CGSConnectionID, uint32_t *, int, uint32_t);
static void (*pAGGraphArchiveJSON)(const char *);

static void CollectAX(id el, NSMutableSet *seen, NSMutableArray *out, NSRect winScreenFrame) {
    if (!el || [seen containsObject:el]) {
        return;
    }
    [seen addObject:el];
    NSString *ident = [el respondsToSelector:@selector(accessibilityIdentifier)] ? ([el accessibilityIdentifier] ?: @"") : @"";
    NSString *role = [el respondsToSelector:@selector(accessibilityRole)] ? ([el accessibilityRole] ?: @"") : @"";
    NSString *title = [el respondsToSelector:@selector(accessibilityTitle)] ? ([el accessibilityTitle] ?: @"") : @"";
    id valObj = [el respondsToSelector:@selector(accessibilityValue)] ? [el accessibilityValue] : nil;
    NSString *val = [valObj isKindOfClass:NSString.class] ? valObj : @"";
    if ([el respondsToSelector:@selector(accessibilityFrame)]) {
        NSRect f = [el accessibilityFrame];
        if (f.size.width > 1 && f.size.height > 1 && (ident.length > 0 || title.length > 0 || val.length > 0)) {
            // Convert macOS bottom-left screen coords to top-left window-relative pt coords!
            CGFloat relX = f.origin.x - winScreenFrame.origin.x;
            CGFloat relY = (winScreenFrame.origin.y + winScreenFrame.size.height) - (f.origin.y + f.size.height);
            uint32_t attrID = 0;
            Ivar iv = class_getInstanceVariable([el class], "source");
            if (iv) {
                attrID = *(const uint32_t *)((const uint8_t *)(__bridge void *)el + ivar_getOffset(iv));
            }
            [out addObject:@{
                @"id": ident,
                @"role": role,
                @"title": title,
                @"value": val,
                @"x": @(relX),
                @"y": @(relY),
                @"w": @(f.size.width),
                @"h": @(f.size.height),
                @"agAttr": @(attrID)
            }];
        }
    }
    if ([el respondsToSelector:@selector(accessibilityChildren)]) {
        for (id c in [el accessibilityChildren]) {
            CollectAX(c, seen, out, winScreenFrame);
        }
    }
    if ([el isKindOfClass:NSView.class]) {
        for (id c in [(NSView *)el subviews]) {
            CollectAX(c, seen, out, winScreenFrame);
        }
    }
}

__attribute__((constructor))
static void Init(void) {
    void *sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW);
    pSLSMainConnectionID = dlsym(sl, "SLSMainConnectionID");
    pSLSSpaceCreate = dlsym(sl, "SLSSpaceCreate");
    pSLSMoveWindowsToManagedSpace = dlsym(sl, "SLSMoveWindowsToManagedSpace");
    pSLSHWCaptureWindowList = dlsym(sl, "SLSHWCaptureWindowList");
    void *ag = dlopen("/System/Library/PrivateFrameworks/AttributeGraph.framework/AttributeGraph", RTLD_NOW);
    pAGGraphArchiveJSON = dlsym(ag, "AGGraphArchiveJSON");

    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    });
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        uint64_t space = pSLSSpaceCreate(pSLSMainConnectionID(), 1, NULL);
        for (NSWindow *w in NSApp.windows) {
            pSLSMoveWindowsToManagedSpace(pSLSMainConnectionID(), (__bridge CFArrayRef)@[@(w.windowNumber)], space);
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if ([NSApp respondsToSelector:@selector(accessibilitySetValue:forAttribute:)]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
                [(id)NSApp accessibilitySetValue:@YES forAttribute:@"AXEnhancedUserInterface"];
#pragma clang diagnostic pop
            }
            AXUIElementRef selfApp = AXUIElementCreateApplication(getpid());
            CFTypeRef tw = NULL;
            AXUIElementCopyAttributeValue(selfApp, kAXWindowsAttribute, &tw);
            if (tw) { CFRelease(tw); }
            CFRelease(selfApp);

            NSWindow *w = NSApp.windows.firstObject;
            NSString *prefix = @(getenv("VISDIFF_PREFIX") ?: "/tmp/visdiff-before");
            uint32_t wid = (uint32_t)w.windowNumber;
            CFArrayRef imgs = pSLSHWCaptureWindowList(pSLSMainConnectionID(), &wid, 1, 0);
            CGImageRef img = (imgs && CFArrayGetCount(imgs) > 0) ? (CGImageRef)CFArrayGetValueAtIndex(imgs, 0) : NULL;
            if (img) {
                NSString *pngPath = [prefix stringByAppendingString:@".png"];
                CGImageDestinationRef dst = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:pngPath], (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
                CGImageDestinationAddImage(dst, img, nil);
                CGImageDestinationFinalize(dst);
                CFRelease(dst);

                NSMutableArray *ax = [NSMutableArray array];
                CollectAX(w, [NSMutableSet set], ax, w.frame);
                NSDictionary *meta = @{
                    @"winW": @(w.frame.size.width),
                    @"winH": @(w.frame.size.height),
                    @"imgW": @(CGImageGetWidth(img)),
                    @"imgH": @(CGImageGetHeight(img)),
                    @"scale": @(w.backingScaleFactor),
                    @"elements": ax
                };
                NSData *jd = [NSJSONSerialization dataWithJSONObject:meta options:NSJSONWritingPrettyPrinted error:nil];
                [jd writeToFile:[prefix stringByAppendingString:@".ax.json"] atomically:YES];
                pAGGraphArchiveJSON([prefix stringByAppendingString:@".ag.json"].fileSystemRepresentation);
                fprintf(stderr, "[VISDIFF] Saved %s.png (%zux%zu), %lu AX elems\n", prefix.UTF8String, CGImageGetWidth(img), CGImageGetHeight(img), (unsigned long)ax.count);
            }
            if (imgs) { CFRelease(imgs); }
            fflush(stderr);
            exit(0);
        });
    }];
}
