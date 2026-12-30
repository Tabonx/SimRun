// Prototype A: Per-Action State & Persistence Diff (UserDefaults + Files + SQLite Row-Level Diff)
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <sqlite3.h>
#import <dlfcn.h>

typedef uint32_t CGSConnectionID;
static CGSConnectionID (*pSLSMainConnectionID)(void);
static uint64_t (*pSLSSpaceCreate)(CGSConnectionID, int, CFDictionaryRef);
static void (*pSLSMoveWindowsToManagedSpace)(CGSConnectionID, CFArrayRef, uint64_t);

static NSDictionary *SnapshotDefaults(void) {
    NSDictionary *all = [[NSUserDefaults standardUserDefaults] dictionaryRepresentation];
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    for (NSString *k in all) {
        if ([k hasPrefix:@"sr_"]) {
            out[k] = all[k];
        }
    }
    return out;
}

static NSDictionary<NSString *, NSData *> *SnapshotFiles(NSString *root) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    NSDirectoryEnumerator *en = [[NSFileManager defaultManager] enumeratorAtPath:root];
    NSString *rel;
    while ((rel = [en nextObject])) {
        NSString *full = [root stringByAppendingPathComponent:rel];
        BOOL isDir = NO;
        if ([[NSFileManager defaultManager] fileExistsAtPath:full isDirectory:&isDir] && !isDir) {
            if ([rel hasSuffix:@".sqlite"] || [rel hasSuffix:@"-wal"] || [rel hasSuffix:@"-shm"]) {
                continue;
            }
            out[rel] = [NSData dataWithContentsOfFile:full] ?: [NSData data];
        }
    }
    return out;
}

// Snapshot every table's rows keyed by rowid/pk from all *.sqlite files under root!
static NSDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *SnapshotSQLite(NSString *root) {
    NSMutableDictionary *dbs = [NSMutableDictionary dictionary];
    NSDirectoryEnumerator *en = [[NSFileManager defaultManager] enumeratorAtPath:root];
    NSString *rel;
    while ((rel = [en nextObject])) {
        if (![rel hasSuffix:@".sqlite"]) {
            continue;
        }
        NSString *full = [root stringByAppendingPathComponent:rel];
        sqlite3 *db = NULL;
        if (sqlite3_open_v2(full.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK) {
            continue;
        }
        NSMutableArray<NSString *> *tables = [NSMutableArray array];
        sqlite3_stmt *st = NULL;
        if (sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%';", -1, &st, NULL) == SQLITE_OK) {
            while (sqlite3_step(st) == SQLITE_ROW) {
                const unsigned char *t = sqlite3_column_text(st, 0);
                if (t) {
                    [tables addObject:@((const char *)t)];
                }
            }
            sqlite3_finalize(st);
        }
        for (NSString *tbl in tables) {
            NSMutableDictionary<NSString *, NSString *> *rows = [NSMutableDictionary dictionary];
            NSString *sql = [NSString stringWithFormat:@"SELECT rowid, * FROM \"%@\";", tbl];
            if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &st, NULL) == SQLITE_OK) {
                int cols = sqlite3_column_count(st);
                while (sqlite3_step(st) == SQLITE_ROW) {
                    long long rid = sqlite3_column_int64(st, 0);
                    NSMutableArray *parts = [NSMutableArray array];
                    for (int c = 1; c < cols; c++) {
                        const char *cname = sqlite3_column_name(st, c);
                        const unsigned char *val = sqlite3_column_text(st, c);
                        [parts addObject:[NSString stringWithFormat:@"%s=%s", cname ?: "?", val ? (const char *)val : "NULL"]];
                    }
                    rows[[NSString stringWithFormat:@"rowid=%lld", rid]] = [parts componentsJoinedByString:@", "];
                }
                sqlite3_finalize(st);
            }
            dbs[[NSString stringWithFormat:@"%@::%@", rel, tbl]] = rows;
        }
        sqlite3_close(db);
    }
    return dbs;
}

static id FindByID(id el, NSMutableSet *seen, NSString *ident) {
    if (!el || [seen containsObject:el]) {
        return nil;
    }
    [seen addObject:el];
    if ([el respondsToSelector:@selector(accessibilityIdentifier)] && [[el accessibilityIdentifier] isEqualToString:ident]) {
        return el;
    }
    if ([el respondsToSelector:@selector(accessibilityChildren)]) {
        for (id c in [el accessibilityChildren]) {
            id f = FindByID(c, seen, ident);
            if (f) {
                return f;
            }
        }
    }
    if ([el isKindOfClass:NSView.class]) {
        for (id c in [(NSView *)el subviews]) {
            id f = FindByID(c, seen, ident);
            if (f) {
                return f;
            }
        }
    }
    return nil;
}

__attribute__((constructor))
static void Init(void) {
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

            NSString *dataDir = @(getenv("SIMRUN_DATA_DIR") ?: "/tmp/simrun-statediff");
            NSDictionary *defBefore = SnapshotDefaults();
            NSDictionary *filesBefore = SnapshotFiles(dataDir);
            NSDictionary *sqlBefore = SnapshotSQLite(dataDir);

            NSWindow *w = NSApp.windows.firstObject;
            id btn = FindByID(w, [NSMutableSet set], @"saveActionBtn");
            fprintf(stderr, "[ACTION] Clicking #saveActionBtn (found=%d)...\n", btn != nil);
            if (btn) {
                BOOL ok = [btn accessibilityPerformPress];
                fprintf(stderr, "[ACTION] accessibilityPerformPress -> %d\n", ok);
            }

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                NSDictionary *defAfter = SnapshotDefaults();
                NSDictionary *filesAfter = SnapshotFiles(dataDir);
                NSDictionary *sqlAfter = SnapshotSQLite(dataDir);

                fprintf(stderr, "\n=== [DIFF:UserDefaults] ===\n");
                NSMutableSet *allDefKeys = [NSMutableSet setWithArray:defBefore.allKeys];
                [allDefKeys addObjectsFromArray:defAfter.allKeys];
                for (NSString *k in [allDefKeys.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
                    id b = defBefore[k];
                    id a = defAfter[k];
                    if (!b && a) {
                        fprintf(stderr, "  + %s = %s\n", k.UTF8String, [a description].UTF8String);
                    } else if (b && !a) {
                        fprintf(stderr, "  - %s (was %s)\n", k.UTF8String, [b description].UTF8String);
                    } else if (![b isEqual:a]) {
                        fprintf(stderr, "  ~ %s: %s -> %s\n", k.UTF8String, [b description].UTF8String, [a description].UTF8String);
                    }
                }

                fprintf(stderr, "\n=== [DIFF:Files] ===\n");
                NSMutableSet *allFiles = [NSMutableSet setWithArray:filesBefore.allKeys];
                [allFiles addObjectsFromArray:filesAfter.allKeys];
                for (NSString *f in [allFiles.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
                    NSData *b = filesBefore[f];
                    NSData *a = filesAfter[f];
                    if (!b && a) {
                        fprintf(stderr, "  + %s (%lu B)\n", f.UTF8String, (unsigned long)a.length);
                    } else if (b && !a) {
                        fprintf(stderr, "  - %s (was %lu B)\n", f.UTF8String, (unsigned long)b.length);
                    } else if (![b isEqualToData:a]) {
                        fprintf(stderr, "  ~ %s (%lu B -> %lu B)\n", f.UTF8String, (unsigned long)b.length, (unsigned long)a.length);
                    }
                }

                fprintf(stderr, "\n=== [DIFF:SQLite] ===\n");
                NSMutableSet *allTbls = [NSMutableSet setWithArray:sqlBefore.allKeys];
                [allTbls addObjectsFromArray:sqlAfter.allKeys];
                for (NSString *t in [allTbls.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
                    NSDictionary *rb = sqlBefore[t] ?: @{};
                    NSDictionary *ra = sqlAfter[t] ?: @{};
                    NSMutableSet *rids = [NSMutableSet setWithArray:rb.allKeys];
                    [rids addObjectsFromArray:ra.allKeys];
                    for (NSString *rid in [rids.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
                        NSString *b = rb[rid];
                        NSString *a = ra[rid];
                        if (!b && a) {
                            fprintf(stderr, "  + %s [%s] %s\n", t.UTF8String, rid.UTF8String, a.UTF8String);
                        } else if (b && !a) {
                            fprintf(stderr, "  - %s [%s] %s\n", t.UTF8String, rid.UTF8String, b.UTF8String);
                        } else if (![b isEqualToString:a]) {
                            fprintf(stderr, "  ~ %s [%s]: (%s) -> (%s)\n", t.UTF8String, rid.UTF8String, b.UTF8String, a.UTF8String);
                        }
                    }
                }
                fflush(stderr);
                exit(0);
            });
        });
    }];
}
