#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <dlfcn.h>

static uintptr_t PrivateSymbol(const char *image, const char *wanted) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *path = _dyld_get_image_name(i), *file = path ? strrchr(path, '/') : NULL;
        if (!file || strcmp(file + 1, image) != 0) continue;
        const struct mach_header_64 *h = (const void *)_dyld_get_image_header(i);
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        const struct symtab_command *tab = NULL;
        uintptr_t linkedit = 0;
        const struct load_command *c = (const void *)(h + 1);
        for (uint32_t k = 0; k < h->ncmds; k++, c = (const void *)((const char *)c + c->cmdsize)) {
            if (c->cmd == LC_SYMTAB) tab = (const void *)c;
            else if (c->cmd == LC_SEGMENT_64 && strcmp(((const struct segment_command_64 *)c)->segname, SEG_LINKEDIT) == 0)
                linkedit = ((const struct segment_command_64 *)c)->vmaddr + slide - ((const struct segment_command_64 *)c)->fileoff;
        }
        if (!tab || !linkedit) return 0;
        const struct nlist_64 *syms = (const void *)(linkedit + tab->symoff);
        const char *strs = (const char *)(linkedit + tab->stroff);
        for (uint32_t s = 0; s < tab->nsyms; s++) {
            if ((syms[s].n_type & N_TYPE) == N_SECT && strcmp(strs + syms[s].n_un.n_strx, wanted) == 0)
                return syms[s].n_value + slide;
        }
    }
    return 0;
}

__attribute__((constructor))
static void AGDumpInit(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    });
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        for (NSWindow *w in NSApp.windows) {
            [w setLevel:CGWindowLevelForKey(kCGDesktopWindowLevelKey) - 1];
            [w orderBack:nil];
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            void *ag = dlopen("/System/Library/PrivateFrameworks/AttributeGraph.framework/AttributeGraph", RTLD_NOW);
            void (*archiveJSON)(const char *) = dlsym(ag, "AGGraphArchiveJSON");
            CFTypeRef (*graphDesc)(void *, CFDictionaryRef) = dlsym(ag, "AGGraphDescription");
            NSString *jsonOut = @(getenv("AG_JSON_OUT") ?: "/tmp/ag.json");
            if (archiveJSON) {
                archiveJSON(jsonOut.fileSystemRepresentation);
                fprintf(stderr, "[AG] AGGraphArchiveJSON(%s) called!\n", jsonOut.UTF8String);
            }
            if (graphDesc) {
                CFTypeRef desc = graphDesc(NULL, (__bridge CFDictionaryRef)@{
                    @"format": @"graph/dict",
                    @"include_values": @YES
                });
                fprintf(stderr, "[AG] AGGraphDescription(NULL) class=%s len=%lu\n",
                        desc ? NSStringFromClass([(__bridge id)desc class]).UTF8String : "nil",
                        desc ? (unsigned long)[(__bridge id)desc description].length : 0);
                if (desc) {
                    NSData *j = [NSJSONSerialization dataWithJSONObject:(__bridge id)desc options:NSJSONWritingPrettyPrinted error:nil];
                    if (j) {
                        [j writeToFile:[jsonOut stringByAppendingString:@".dict.json"] atomically:YES];
                        fprintf(stderr, "[AG] wrote dict JSON (%lu bytes)\n", (unsigned long)j.length);
                    }
                    CFRelease(desc);
                }
            }
            fflush(stderr);
            exit(0);
        });
    }];
}
