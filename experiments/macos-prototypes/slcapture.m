// slcapture.m — test SLSHWCaptureWindowList (SkyLight private capture) on a given CGWindowID
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <dlfcn.h>

typedef uint32_t CGSConnectionID;
static CGSConnectionID (*pSLSMainConnectionID)(void);
static CFArrayRef (*pSLSHWCaptureWindowList)(CGSConnectionID cid, uint32_t *wids, int count, uint32_t options);

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "Usage: slcapture <windowID> <out.png>\n");
        return 2;
    }
    uint32_t wid = (uint32_t)strtoul(argv[1], NULL, 10);
    NSString *outPath = @(argv[2]);
    void *sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW);
    pSLSMainConnectionID = dlsym(sl, "SLSMainConnectionID");
    pSLSHWCaptureWindowList = dlsym(sl, "SLSHWCaptureWindowList");

    (void)CGMainDisplayID();
    CGSConnectionID cid = pSLSMainConnectionID();
    // kCGSWindowCaptureNominalResolution = 0x200, kCGSWindowCaptureIgnoreGlobalClipShape = 0x800, 0x10 (best resolution)
    CFArrayRef imgs = pSLSHWCaptureWindowList(cid, &wid, 1, 0x0);
    if (!imgs || CFArrayGetCount(imgs) == 0) {
        fprintf(stderr, "SLSHWCaptureWindowList returned empty for wid=%u\n", wid);
        return 1;
    }
    CGImageRef img = (CGImageRef)CFArrayGetValueAtIndex(imgs, 0);
    fprintf(stderr, "SLSHWCaptureWindowList wid=%u -> %zux%zu\n", wid, CGImageGetWidth(img), CGImageGetHeight(img));
    NSURL *url = [NSURL fileURLWithPath:outPath];
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
    CGImageDestinationAddImage(dest, img, NULL);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CFRelease(imgs);
    return ok ? 0 : 1;
}
