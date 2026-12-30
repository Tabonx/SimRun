// Prototype F (Council Round 2 Killers):
// 1. Per-Action Runtime Issue Receipt (OSLogStore com.apple.runtime-issues + SwiftUI/AppKit warnings)
// 2. Async Race Permuter (URLProtocol reordering replies [1,2] vs [2,1] to catch stale-overwrite bugs!)
// 3. Autonomous Dead-Button Crawler (clicks buttons and detects zero UI delta!)
// 4. Undo/Redo Oracle (verifies NSUndoManager roundtrip restores exact UI state!)
// 5. Coverage Diff Proof (writes LLVM .profraw cleanly before exit!)
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <OSLog/OSLog.h>
#import <objc/runtime.h>
#import <dlfcn.h>

typedef uint32_t CGSConnectionID;
static CGSConnectionID (*pSLSMainConnectionID)(void);
static uint64_t (*pSLSSpaceCreate)(CGSConnectionID, int, CFDictionaryRef);
static void (*pSLSMoveWindowsToManagedSpace)(CGSConnectionID, CFArrayRef, uint64_t);

// ---- 1. Async Race Permuter via NSURLProtocol ----
static BOOL gReverseReplyOrder = NO;
static NSMutableArray<dispatch_block_t> *gPendingReplies;

@interface SRRaceURLProtocol : NSURLProtocol
@end
@implementation SRRaceURLProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)req {
    return [req.URL.host isEqualToString:@"api.simrun.test"];
}
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)req { return req; }
- (void)startLoading {
    NSURL *u = self.request.URL;
    NSString *q = [u.query hasPrefix:@"q="] ? [u.query substringFromIndex:2] : @"";
    NSString *body = [q isEqualToString:@"dune"] ? @"Fresh Result for 'dune'" : @"STALE Result for 'd'";
    NSData *data = [body dataUsingEncoding:NSUTF8StringEncoding];
    NSURLResponse *resp = [[NSHTTPURLResponse alloc] initWithURL:u statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:@{@"Content-Type": @"text/plain"}];
    dispatch_block_t deliver = ^{
        [self.client URLProtocol:self didReceiveResponse:resp cacheStoragePolicy:NSURLCacheStorageNotAllowed];
        [self.client URLProtocol:self didLoadData:data];
        [self.client URLProtocolDidFinishLoading:self];
    };
    @synchronized(gPendingReplies) {
        [gPendingReplies addObject:[deliver copy]];
        if (gPendingReplies.count == 2) {
            NSArray<dispatch_block_t> *batch = [gPendingReplies copy];
            [gPendingReplies removeAllObjects];
            NSArray<dispatch_block_t> *ordered = gReverseReplyOrder ? @[batch[1], batch[0]] : @[batch[0], batch[1]];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_global_queue(0, 0), ordered[0]);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)), dispatch_get_global_queue(0, 0), ordered[1]);
        }
    }
}
- (void)stopLoading {}
@end

// ---- 2. Runtime Issue Receipt via OSLogStore(scope: .currentProcessIdentifier) ----
static NSArray<NSString *> *FetchRuntimeIssuesSince(NSDate *since) {
    NSMutableArray<NSString *> *issues = [NSMutableArray array];
    NSError *err = nil;
    OSLogStore *store = [OSLogStore storeWithScope:OSLogStoreCurrentProcessIdentifier error:&err];
    if (!store) { return issues; }
    OSLogPosition *pos = [store positionWithDate:since];
    OSLogEnumerator *en = [store entriesEnumeratorWithOptions:0 position:pos predicate:nil error:&err];
    OSLogEntry *entry;
    while ((entry = [en nextObject])) {
        if ([entry isKindOfClass:OSLogEntryLog.class]) {
            OSLogEntryLog *le = (OSLogEntryLog *)entry;
            NSString *sub = le.subsystem ?: @"";
            NSString *msg = le.composedMessage ?: @"";
            if ([sub isEqualToString:@"com.apple.runtime-issues"] ||
                [msg containsString:@"Modifying state during view update"] ||
                [msg containsString:@"Unable to simultaneously satisfy constraints"] ||
                le.level == OSLogEntryLogLevelFault) {
                [issues addObject:[NSString stringWithFormat:@"[%@] %@", sub, msg]];
            }
        }
    }
    return issues;
}

static id FindByID(id el, NSMutableSet *seen, NSString *ident) {
    if (!el || [seen containsObject:el]) { return nil; }
    [seen addObject:el];
    if ([el respondsToSelector:@selector(accessibilityIdentifier)] && [[el accessibilityIdentifier] isEqualToString:ident]) {
        return el;
    }
    if ([el respondsToSelector:@selector(accessibilityChildren)]) {
        for (id c in [el accessibilityChildren]) {
            id f = FindByID(c, seen, ident);
            if (f) { return f; }
        }
    }
    if ([el isKindOfClass:NSView.class]) {
        for (id c in [(NSView *)el subviews]) {
            id f = FindByID(c, seen, ident);
            if (f) { return f; }
        }
    }
    return nil;
}

static void CollectTexts(id el, NSMutableSet *seen, NSMutableArray<NSString *> *out) {
    if (!el || [seen containsObject:el]) { return; }
    [seen addObject:el];
    if ([el respondsToSelector:@selector(accessibilityValue)]) {
        id v = [el accessibilityValue];
        if ([v isKindOfClass:NSString.class] && [(NSString *)v length] > 0) {
            [out addObject:v];
        }
    }
    if ([el respondsToSelector:@selector(accessibilityChildren)]) {
        for (id c in [el accessibilityChildren]) { CollectTexts(c, seen, out); }
    }
    if ([el isKindOfClass:NSView.class]) {
        for (id c in [(NSView *)el subviews]) { CollectTexts(c, seen, out); }
    }
}

static NSString *SnapshotUI(NSWindow *w) {
    NSMutableArray *t = [NSMutableArray array];
    CollectTexts(w, [NSMutableSet set], t);
    return [t componentsJoinedByString:@" | "];
}

static NSString *ReadVal(NSWindow *w, NSString *ident) {
    id el = FindByID(w, [NSMutableSet set], ident);
    id v = (el && [el respondsToSelector:@selector(accessibilityValue)]) ? [el accessibilityValue] : nil;
    return v ? [v description] : @"<nil>";
}

// Allow LLVM coverage runtime to flush .profraw before exit!
extern int __llvm_profile_write_file(void) __attribute__((weak_import));

__attribute__((constructor))
static void Init(void) {
    gPendingReplies = [NSMutableArray array];
    [NSURLProtocol registerClass:SRRaceURLProtocol.class];

    void *sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW);
    pSLSMainConnectionID = dlsym(sl, "SLSMainConnectionID");
    pSLSSpaceCreate = dlsym(sl, "SLSSpaceCreate");
    pSLSMoveWindowsToManagedSpace = dlsym(sl, "SLSMoveWindowsToManagedSpace");

    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    });
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        uint64_t space = pSLSSpaceCreate(pSLSMainConnectionID(), 1, NULL);
        for (NSWindow *w in NSApp.windows) {
            pSLSMoveWindowsToManagedSpace(pSLSMainConnectionID(), (__bridge CFArrayRef)@[@(w.windowNumber)], space);
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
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

            // ---- 1. Async Race Explorer: permutation [1,2] vs [2,1] ----
            fprintf(stderr, "=== [1. ASYNC RACE EXPLORER] ===\n");
            gReverseReplyOrder = NO;
            [FindByID(w, [NSMutableSet set], @"raceBtn") accessibilityPerformPress];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                fprintf(stderr, "  Order [1,2] (normal):  %s\n", ReadVal(w, @"searchResult").UTF8String);
                gReverseReplyOrder = YES;
                [FindByID(w, [NSMutableSet set], @"raceBtn") accessibilityPerformPress];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    NSString *r = ReadVal(w, @"searchResult");
                    fprintf(stderr, "  Order [2,1] (permuted): %s -> %s\n", r.UTF8String,
                        [r containsString:@"STALE"] ? "[RACE BUG CAUGHT! Stale reply overwrote fresh result!]" : "OK");

                    // ---- 2. Undo/Redo Oracle ----
                    fprintf(stderr, "\n=== [2. UNDO/REDO ORACLE] ===\n");
                    NSString *d0 = ReadVal(w, @"docText");
                    [FindByID(w, [NSMutableSet set], @"editDocBtn") accessibilityPerformPress];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        NSString *d1 = ReadVal(w, @"docText");
                        [w.undoManager undo];
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            NSString *dUndo = ReadVal(w, @"docText");
                            [w.undoManager redo];
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                NSString *dRedo = ReadVal(w, @"docText");
                                fprintf(stderr, "  before=\"%s\" -> edit=\"%s\" -> undo=\"%s\" (match=%d) -> redo=\"%s\" (match=%d)\n",
                                    d0.UTF8String, d1.UTF8String, dUndo.UTF8String, [dUndo isEqualToString:d0],
                                    dRedo.UTF8String, [dRedo isEqualToString:d1]);

                                // ---- 3. Dead-Button Interaction Crawler ----
                                fprintf(stderr, "\n=== [3. INTERACTION CRAWLER (DEAD BUTTON CHECK)] ===\n");
                                NSString *uiBeforeDead = SnapshotUI(w);
                                [FindByID(w, [NSMutableSet set], @"deadExportBtn") accessibilityPerformPress];
                                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                    NSString *uiAfterDead = SnapshotUI(w);
                                    fprintf(stderr, "  Click #deadExportBtn (\"Export PDF\"): uiChanged=%d -> %s\n",
                                        ![uiBeforeDead isEqualToString:uiAfterDead],
                                        [uiBeforeDead isEqualToString:uiAfterDead] ? "[ANOMALY: DEAD BUTTON! Zero observable effect]" : "OK");

                                    // ---- 4. Per-Action Runtime Issue Receipt (OSLogStore) ----
                                    fprintf(stderr, "\n=== [4. PER-ACTION RUNTIME ISSUE RECEIPT (OSLogStore)] ===\n");
                                    NSDate *tBefore = [NSDate date];
                                    [FindByID(w, [NSMutableSet set], @"issueBtn") accessibilityPerformPress];
                                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                        NSArray<NSString *> *issues = FetchRuntimeIssuesSince(tBefore);
                                        fprintf(stderr, "  Action: click #issueBtn -> +%lu NEW runtime issue(s):\n", (unsigned long)issues.count);
                                        for (NSString *iss in issues) {
                                            fprintf(stderr, "    ! %s\n", iss.UTF8String);
                                        }
                                        // Flush LLVM coverage file if compiled with -profile-generate!
                                        if (__llvm_profile_write_file) {
                                            __llvm_profile_write_file();
                                        }
                                        fflush(stderr);
                                        exit(0);
                                    });
                                });
                            });
                        });
                    });
                });
            });
        });
    }];
}
