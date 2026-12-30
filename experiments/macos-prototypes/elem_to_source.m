#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <dlfcn.h>

static id FindByID(id el, NSMutableSet *seen, NSString *ident) {
    if (!el || [seen containsObject:el]) return nil;
    [seen addObject:el];
    if ([el respondsToSelector:@selector(accessibilityIdentifier)] && [[el accessibilityIdentifier] isEqualToString:ident]) return el;
    if ([el respondsToSelector:@selector(accessibilityChildren)]) {
        for (id c in [el accessibilityChildren]) { id f = FindByID(c, seen, ident); if (f) return f; }
    }
    if ([el isKindOfClass:NSView.class]) {
        for (id c in [(NSView *)el subviews]) { id f = FindByID(c, seen, ident); if (f) return f; }
    }
    return nil;
}

static uint32_t ReadSourceAttrID(id axNode) {
    Ivar iv = class_getInstanceVariable([axNode class], "source");
    if (!iv) return 0;
    ptrdiff_t off = ivar_getOffset(iv);
    // Optional<AGAttribute>: UInt32 rawValue at off
    return *(const uint32_t *)((const uint8_t *)(__bridge void *)axNode + off);
}

static NSString *AtosResolve(uintptr_t addr) {
    const char *bin = _dyld_get_image_name(0);
    uintptr_t loadAddr = (uintptr_t)_dyld_get_image_header(0);
    NSTask *t = [[NSTask alloc] init];
    t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/atos"];
    t.arguments = @[@"-o", @(bin), @"-l", [NSString stringWithFormat:@"0x%lx", (unsigned long)loadAddr],
                    [NSString stringWithFormat:@"0x%lx", (unsigned long)addr]];
    NSPipe *p = [NSPipe pipe];
    t.standardOutput = p;
    [t launchAndReturnError:nil];
    [t waitUntilExit];
    NSData *d = [p.fileHandleForReading readDataToEndOfFile];
    return [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

// Find Swift button/view closure symbols in main binary matching a view type or action!
static void PrintAppClosuresMatching(NSString *substr) {
    const struct mach_header_64 *h = (const void *)_dyld_get_image_header(0);
    intptr_t slide = _dyld_get_image_vmaddr_slide(0);
    const struct symtab_command *tab = NULL; uintptr_t linkedit = 0;
    const struct load_command *c = (const void *)(h + 1);
    for (uint32_t k = 0; k < h->ncmds; k++, c = (const void *)((const char *)c + c->cmdsize)) {
        if (c->cmd == LC_SYMTAB) tab = (const void *)c;
        else if (c->cmd == LC_SEGMENT_64 && strcmp(((const struct segment_command_64 *)c)->segname, SEG_LINKEDIT) == 0)
            linkedit = ((const struct segment_command_64 *)c)->vmaddr + slide - ((const struct segment_command_64 *)c)->fileoff;
    }
    const struct nlist_64 *syms = (const void *)(linkedit + tab->symoff);
    const char *strs = (const char *)(linkedit + tab->stroff);
    int shown = 0;
    for (uint32_t s = 0; s < tab->nsyms && shown < 10; s++) {
        if ((syms[s].n_type & N_TYPE) != N_SECT) continue;
        const char *nm = strs + syms[s].n_un.n_strx;
        if (strstr(nm, substr.UTF8String) && strstr(nm, "4body")) {
            fprintf(stderr, "  sym -> %s\n", AtosResolve(syms[s].n_value + slide).UTF8String);
            shown++;
        }
    }
}

__attribute__((constructor))
static void Init(void) {
    dispatch_async(dispatch_get_main_queue(), ^{ [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory]; });
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        for (NSWindow *w in NSApp.windows) { [w setLevel:CGWindowLevelForKey(kCGDesktopWindowLevelKey) - 1]; [w orderBack:nil]; }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if ([NSApp respondsToSelector:@selector(accessibilitySetValue:forAttribute:)]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
                [(id)NSApp accessibilitySetValue:@YES forAttribute:@"AXEnhancedUserInterface"];
#pragma clang diagnostic pop
            }
            AXUIElementRef selfApp = AXUIElementCreateApplication(getpid());
            CFTypeRef tw = NULL; AXUIElementCopyAttributeValue(selfApp, kAXWindowsAttribute, &tw);
            if (tw) CFRelease(tw); CFRelease(selfApp);

            NSWindow *w = nil;
            for (NSWindow *win in NSApp.windows) { if (win.isVisible && win.frame.size.width > 200) { w = win; break; } }

            // Dump AG JSON and look up the exact AGAttribute ID of #incrementButton and #sectionTitle!
            void *ag = dlopen("/System/Library/PrivateFrameworks/AttributeGraph.framework/AttributeGraph", RTLD_NOW);
            void (*archiveJSON)(const char *) = dlsym(ag, "AGGraphArchiveJSON");
            NSString *jsonPath = @(getenv("AG_SRC_JSON") ?: "/tmp/ag-src.json");
            archiveJSON(jsonPath.fileSystemRepresentation);

            for (NSString *ident in @[@"incrementButton", @"sectionTitle", @"statusLabel"]) {
                id node = FindByID(w, [NSMutableSet set], ident);
                uint32_t attrID = node ? ReadSourceAttrID(node) : 0;
                fprintf(stderr, "[ELEM->AG] #%s -> AGAttribute id=%u\n", ident.UTF8String, attrID);
            }
            fprintf(stderr, "[DWARF->SOURCE] TestMacApp body/closures via atos:\n");
            PrintAppClosuresMatching(@"TestMacApp");
            fflush(stderr);
            exit(0);
        });
    }];
}
