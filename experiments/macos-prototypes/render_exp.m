// render_exp.m — tests:
// 1. Behind-wallpaper vs offscreen vs private SkyLight Space (SLSSpaceCreate)
// 2. In-process CARenderer + Metal texture rendering of NSWindow's root CALayer (theme frame)
//    — completely independent of ScreenCaptureKit and WindowServer screen lock!
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <Metal/Metal.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import <dlfcn.h>

typedef uint32_t CGSConnectionID;
typedef uint64_t CGSSpaceID;

static CGSConnectionID (*pSLSMainConnectionID)(void);
static CGSSpaceID (*pSLSSpaceCreate)(CGSConnectionID cid, int type, CFDictionaryRef options);
static void (*pSLSSpaceDestroy)(CGSConnectionID cid, CGSSpaceID sid);
static void (*pSLSAddWindowsToSpaces)(CGSConnectionID cid, CFArrayRef windows, CFArrayRef spaces);
static void (*pSLSRemoveWindowsFromSpaces)(CGSConnectionID cid, CFArrayRef windows, CFArrayRef spaces);
static void (*pSLSMoveWindowsToManagedSpace)(CGSConnectionID cid, CFArrayRef windows, CGSSpaceID sid);
static CFArrayRef (*pSLSCopySpacesForWindows)(CGSConnectionID cid, int selector, CFArrayRef windows);
static void (*pSLSSpaceSetAbsoluteLevel)(CGSConnectionID cid, CGSSpaceID sid, int level);

static CGSSpaceID gPrivateSpace = 0;

static void LoadSkyLight(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW);
        pSLSMainConnectionID = dlsym(sl, "SLSMainConnectionID");
        pSLSSpaceCreate = dlsym(sl, "SLSSpaceCreate");
        pSLSSpaceDestroy = dlsym(sl, "SLSSpaceDestroy");
        pSLSAddWindowsToSpaces = dlsym(sl, "SLSAddWindowsToSpaces");
        pSLSRemoveWindowsFromSpaces = dlsym(sl, "SLSRemoveWindowsFromSpaces");
        pSLSMoveWindowsToManagedSpace = dlsym(sl, "SLSMoveWindowsToManagedSpace");
        pSLSCopySpacesForWindows = dlsym(sl, "SLSCopySpacesForWindows");
        pSLSSpaceSetAbsoluteLevel = dlsym(sl, "SLSSpaceSetAbsoluteLevel");
    });
}

static BOOL SaveCGImage(CGImageRef img, NSString *path) {
    if (!img) {
        return NO;
    }
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
    if (!dest) {
        return NO;
    }
    CGImageDestinationAddImage(dest, img, NULL);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    return ok;
}

// Render a CALayer tree directly via CARenderer into an MTLTexture (no WindowServer screenshot!)
static BOOL RenderLayerWithCARenderer(CALayer *layer, CGFloat scale, NSString *outPath) {
    if (!layer) {
        return NO;
    }
    CGRect bounds = layer.bounds;
    NSUInteger w = (NSUInteger)llround(bounds.size.width * scale);
    NSUInteger h = (NSUInteger)llround(bounds.size.height * scale);
    if (w == 0 || h == 0) {
        return NO;
    }

    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device) {
        return NO;
    }
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                    width:w
                                                                                   height:h
                                                                                mipmapped:NO];
    desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    desc.storageMode = MTLStorageModeManaged;
    id<MTLTexture> tex = [device newTextureWithDescriptor:desc];

    // Wrap the layer in a scaled root layer OR render directly with bounds in points?
    // Let's test rendering a wrapper layer with sublayerTransform scaled by `scale` — wait:
    // Moving `layer` into a temporary superlayer would detach it from NSWindow!
    // Instead, CARenderer can render `layer` directly if we set bounds to points and contentsScale, OR
    // let's check how CARenderer treats bounds vs texture size:
    // CARenderer maps `renderer.bounds` to texture pixels! Let's render into a scaled root or test directly:
    // First test: temporarily attach a CARenderer directly to `layer` with bounds = layer.bounds (1x) OR
    // set bounds to (0,0,w,h) — wait: in SimRun (docs/render.md / inspect.md), CARenderer draws what is
    // committed AFTER renderer.layer is set, and rows come out bottom-up!
    CARenderer *renderer = [CARenderer rendererWithMTLTexture:tex options:@{
        kCARendererColorSpace: (__bridge id)CGColorSpaceCreateWithName(kCGColorSpaceSRGB)
    }];
    renderer.layer = layer;
    renderer.bounds = CGRectMake(0, 0, bounds.size.width, bounds.size.height);

    // Force commit so CARenderer sees all layers
    [CATransaction begin];
    [layer setNeedsDisplay];
    [CATransaction flush];
    [CATransaction commit];

    CFTimeInterval now = CACurrentMediaTime();
    [renderer beginFrameAtTime:now timeStamp:NULL];
    [renderer addUpdateRect:renderer.bounds];
    [renderer render];
    [renderer endFrame];

    // Synchronize Managed texture to CPU
    id<MTLCommandQueue> queue = [device newCommandQueue];
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
    [blit synchronizeResource:tex];
    [blit endEncoding];
    [cb commit];
    [cb waitUntilCompleted];

    size_t bpr = w * 4;
    uint8_t *buf = calloc(h, bpr);
    [tex getBytes:buf bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];

    // Flip vertically (CARenderer is bottom-up on Metal)
    uint8_t *flipped = calloc(h, bpr);
    for (NSUInteger y = 0; y < h; y++) {
        memcpy(flipped + y * bpr, buf + (h - 1 - y) * bpr, bpr);
    }
    free(buf);

    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(flipped, w, h, 8, bpr, cs,
                                             kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst);
    CGImageRef cgImg = CGBitmapContextCreateImage(ctx);
    BOOL ok = SaveCGImage(cgImg, outPath);
    CGImageRelease(cgImg);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    free(flipped);
    return ok;
}

static void ApplyMode(NSWindow *w) {
    const char *mode = getenv("RENDER_MODE") ?: "behind-wallpaper";
    [w setIgnoresMouseEvents:YES];
    if (strcmp(mode, "behind-wallpaper") == 0) {
        [w setLevel:CGWindowLevelForKey(kCGDesktopWindowLevelKey) - 1];
        [w setCollectionBehavior:NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle | NSWindowCollectionBehaviorCanJoinAllSpaces];
    } else if (strcmp(mode, "offscreen") == 0) {
        [w setLevel:CGWindowLevelForKey(kCGDesktopWindowLevelKey) - 1];
        [w setFrameOrigin:NSMakePoint(-5000, -5000)];
        [w setCollectionBehavior:NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle];
    } else if (strcmp(mode, "private-space") == 0) {
        LoadSkyLight();
        CGSConnectionID cid = pSLSMainConnectionID();
        if (!gPrivateSpace && pSLSSpaceCreate) {
            gPrivateSpace = pSLSSpaceCreate(cid, 1, NULL);
            fprintf(stderr, "[RENDER_EXP] created private space id=%llu\n", gPrivateSpace);
        }
        if (gPrivateSpace && w.windowNumber > 0) {
            NSArray *wins = @[@(w.windowNumber)];
            if (pSLSMoveWindowsToManagedSpace) {
                pSLSMoveWindowsToManagedSpace(cid, (__bridge CFArrayRef)wins, gPrivateSpace);
            } else if (pSLSAddWindowsToSpaces) {
                CFArrayRef oldSpaces = pSLSCopySpacesForWindows ? pSLSCopySpacesForWindows(cid, 0x7, (__bridge CFArrayRef)wins) : NULL;
                pSLSAddWindowsToSpaces(cid, (__bridge CFArrayRef)wins, (__bridge CFArrayRef)@[@(gPrivateSpace)]);
                if (oldSpaces) {
                    pSLSRemoveWindowsFromSpaces(cid, (__bridge CFArrayRef)wins, oldSpaces);
                    CFRelease(oldSpaces);
                }
            }
            fprintf(stderr, "[RENDER_EXP] moved win %ld to private space %llu\n", (long)w.windowNumber, gPrivateSpace);
        }
    }
}

static void SwizzledOrder(NSWindow *self, SEL _cmd, id sender) {
    ApplyMode(self);
    [self orderBack:sender]; fprintf(stderr, "[WID] %ld\n", (long)self.windowNumber); fflush(stderr);
    if (strcmp(getenv("RENDER_MODE") ?: "", "private-space") == 0) {
        ApplyMode(self); // after windowNumber is guaranteed assigned
    }
}

static void SwizzledOrderRegardless(NSWindow *self, SEL _cmd) {
    ApplyMode(self);
    [self orderBack:nil];
    if (strcmp(getenv("RENDER_MODE") ?: "", "private-space") == 0) {
        ApplyMode(self);
    }
}

static BOOL ReturnNO(id self, SEL _cmd, BOOL flag) {
    return NO;
}

static BOOL ReturnYES(id self, SEL _cmd) {
    return YES;
}

__attribute__((constructor))
static void RenderExpInit(void) {
    const char *mode = getenv("RENDER_MODE") ?: "behind-wallpaper";
    fprintf(stderr, "[RENDER_EXP] loaded pid=%d mode=%s\n", getpid(), mode);
    fflush(stderr);

    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(makeKeyAndOrderFront:)), (IMP)SwizzledOrder);
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderFront:)), (IMP)SwizzledOrder);
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderFrontRegardless)), (IMP)SwizzledOrderRegardless);
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(activateIgnoringOtherApps:)), (IMP)ReturnNO);

    if (strcmp(mode, "offscreen") == 0) {
        Method mc = class_getInstanceMethod(NSWindow.class, @selector(constrainFrameRect:toScreen:));
        method_setImplementation(mc, imp_implementationWithBlock(^NSRect(NSWindow *self, NSRect frame, NSScreen *screen) {
            return frame;
        }));
    }

    SEL activeSels[] = {
        NSSelectorFromString(@"_hasActiveAppearance"),
        NSSelectorFromString(@"_hasActiveControls"),
        NSSelectorFromString(@"_hasKeyAppearance"),
        NSSelectorFromString(@"_hasMainAppearance"),
        @selector(isKeyWindow),
        @selector(isMainWindow),
    };
    for (size_t i = 0; i < sizeof(activeSels)/sizeof(activeSels[0]); i++) {
        Method m = class_getInstanceMethod(NSWindow.class, activeSels[i]);
        if (m) {
            method_setImplementation(m, (IMP)ReturnYES);
        }
    }
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(isActive)), (IMP)ReturnYES);

    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    });

    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        const char *caOut = getenv("CARENDERER_OUT");
        if (caOut) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                for (NSWindow *w in NSApp.windows) {
                    if (w.frame.size.width > 100 && w.contentView.superview.layer) {
                        CALayer *themeLayer = w.contentView.superview.layer;
                        BOOL ok = RenderLayerWithCARenderer(themeLayer, 1.0, @(caOut));
                        fprintf(stderr, "[RENDER_EXP] CARenderer themeLayer=%s bounds=%s ok=%d\n",
                                NSStringFromClass(themeLayer.class).UTF8String,
                                NSStringFromRect(themeLayer.bounds).UTF8String, ok);
                        fflush(stderr);
                        break;
                    }
                }
            });
        }
    }];

    atexit_b(^{
        if (gPrivateSpace && pSLSSpaceDestroy && pSLSMainConnectionID) {
            pSLSSpaceDestroy(pSLSMainConnectionID(), gPrivateSpace);
        }
    });
}
