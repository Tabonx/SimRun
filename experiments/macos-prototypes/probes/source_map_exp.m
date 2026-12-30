#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <dlfcn.h>

static void DumpIvars(id obj, const char *label) {
    fprintf(stderr, "=== Ivars of %s (%s) ===\n", label, NSStringFromClass([obj class]).UTF8String);
    for (Class c = [obj class]; c && c != NSObject.class; c = class_getSuperclass(c)) {
        unsigned int ic = 0;
        Ivar *iv = class_copyIvarList(c, &ic);
        for (unsigned int i = 0; i < ic; i++) {
            fprintf(stderr, "  [%s] %s (%s)\n", class_getName(c), ivar_getName(iv[i]), ivar_getTypeEncoding(iv[i]));
        }
        free(iv);
    }
}

static uintptr_t FindBodySymbolForType(const char *typeName) {
    const struct mach_header_64 *h = (const void *)_dyld_get_image_header(0);
    intptr_t slide = _dyld_get_image_vmaddr_slide(0);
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
        if ((syms[s].n_type & N_TYPE) == N_SECT) {
            const char *nm = strs + syms[s].n_un.n_strx;
            if (strstr(nm, typeName) && strstr(nm, "4body")) {
                return syms[s].n_value + slide;
            }
        }
    }
    return 0;
}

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

            // 1. Check -[NSHostingView _viewDebugData] and SwiftUI._ViewDebug!
            SEL dbgSel = NSSelectorFromString(@"_viewDebugData");
            NSView *cv = w.contentView;
            fprintf(stderr, "contentView=%s responds(_viewDebugData)=%d\n", NSStringFromClass(cv.class).UTF8String, [cv respondsToSelector:dbgSel]);
            if ([cv respondsToSelector:dbgSel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                id data = [cv performSelector:dbgSel];
#pragma clang diagnostic pop
                fprintf(stderr, "_viewDebugData class=%s count=%lu\n", NSStringFromClass([data class]).UTF8String,
                        [data respondsToSelector:@selector(count)] ? (unsigned long)[data count] : 0);
                // Print first entry
                NSString *desc = [data description];
                fprintf(stderr, "_viewDebugData preview:\n%.*s\n", 900, desc.UTF8String);
            }

            // 2. Inspect SwiftUI.AccessibilityNode for #incrementButton!
            id btn = FindByID(w.contentView, [NSMutableSet set], @"incrementButton");
            if (btn) {
                DumpIvars(btn, "#incrementButton");
                // Print methods on SwiftUI.AccessibilityNode matching action/view/node/debug/host/graph!
                unsigned int mc = 0;
                Method *ms = class_copyMethodList([btn class], &mc);
                fprintf(stderr, "Methods on %s (filtered):\n", class_getName([btn class]));
                for (unsigned int i = 0; i < mc; i++) {
                    const char *mn = sel_getName(method_getName(ms[i]));
                    if (strcasestr(mn, "debug") || strcasestr(mn, "view") || strcasestr(mn, "host") || strcasestr(mn, "action") || strcasestr(mn, "ident") || strcasestr(mn, "desc")) {
                        fprintf(stderr, "  - %s\n", mn);
                    }
                }
                free(ms);
            }

            // 3. Test mapping Swift type -> Mach-O address -> slide for atos DWARF lookup!
            uintptr_t bodyAddr = FindBodySymbolForType("TestMacApp");
            intptr_t slide = _dyld_get_image_vmaddr_slide(0);
            fprintf(stderr, "[SOURCE-MAP] TestMacApp.body runtime=0x%lx unslid=0x%lx loadAddr=0x%lx\n",
                    (unsigned long)bodyAddr, (unsigned long)(bodyAddr - slide), (unsigned long)_dyld_get_image_header(0));
            fflush(stderr);
            exit(0);
        });
    }];
}
