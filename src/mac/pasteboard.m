#import "mac.h"

extern CFTypeRef CFPasteboardCreate(CFAllocatorRef allocator, CFStringRef name);
extern CFTypeRef CFPasteboardCreateUnique(CFAllocatorRef allocator);

// Every pasteboard, the general one too, under a name of this run's. SkyRoom releases those in the list once the app has ended: macOS
// keeps them until the user logs out.
static CFTypeRef Own(CFAllocatorRef allocator, CFStringRef name) {
  @autoreleasepool {
    static NSString *prefix, *list;
    static NSMutableSet<NSString *> *known;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      NSString *run = NSProcessInfo.processInfo.environment[@"SKYROOM_RUN"];
      prefix = [run.lastPathComponent stringByAppendingString:@" "];
      list = [run stringByAppendingPathComponent:@"pasteboards"];
      known = [NSMutableSet set];
    });
    if (!prefix) {
      return NULL;
    }
    NSString *own = [(__bridge NSString *)name hasPrefix:prefix] ? (__bridge NSString *)name : [prefix stringByAppendingString:(__bridge NSString *)name];
    @synchronized (known) {
      if (![known containsObject:own]) {
        [known addObject:own];
        FILE *file = fopen(list.fileSystemRepresentation, "a");
        if (file) {
          fprintf(file, "%s\n", own.UTF8String);
          fclose(file);
        }
      }
    }
    return CFPasteboardCreate(allocator, (__bridge CFStringRef)own);
  }
}
static CFTypeRef OwnUnique(CFAllocatorRef allocator) {
  return Own(allocator, (__bridge CFStringRef)NSUUID.UUID.UUIDString);
}
SR_INTERPOSE(Own, CFPasteboardCreate)
SR_INTERPOSE(OwnUnique, CFPasteboardCreateUnique)
