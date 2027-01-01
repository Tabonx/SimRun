#import "mac.h"

extern void __CFPasteboardStartInProcessServer(void);
extern CFTypeRef CFPasteboardCreate(CFAllocatorRef allocator, CFStringRef name);

// What macOS's pboard does for all apps, CoreFoundation does in this process, for this app alone. In pboard the app's pasteboards would do
// harm (docs/pasteboard.md).
void SRMacOwnPasteboards(void) {
  __CFPasteboardStartInProcessServer();
  if (!NSPasteboard.generalPasteboard.clearContents) {
    SRMacEnd(@"it can't have pasteboards of its own");
  }
}

// The server treats some of macOS's names in a special way: it tells other services of what is copied to the general one, and lets them ask
// the user about a paste.
static CFTypeRef Plain(CFAllocatorRef allocator, CFStringRef name) {
  @autoreleasepool {
    NSString *given = (__bridge NSString *)name;
    return CFPasteboardCreate(allocator, (__bridge CFStringRef)([given hasPrefix:@"Apple "] ? [@"SkyRoom " stringByAppendingString:given] : given));
  }
}
SR_INTERPOSE(Plain, CFPasteboardCreate)
