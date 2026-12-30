// Intercepts CKContainer.defaultContainer / CKDatabase.addOperation: (CKModifyRecordsOperation & CKFetchRecordZoneChangesOperation)
// and routes them to a local multi-device Fake CloudKit server — plus virtual per-profile SecItem* Keychain!
#import <Foundation/Foundation.h>
#import <CloudKit/CloudKit.h>
#import <Security/Security.h>
#import <objc/message.h>
#import <objc/runtime.h>

#define DYLD_INTERPOSE(_repl, _orig) \
    __attribute__((used)) static struct { const void *repl; const void *orig; } _interpose_##_orig \
    __attribute__((section("__DATA,__interpose"))) = { (const void *)&_repl, (const void *)&_orig };

// ---- Virtual Keychain (SecItemAdd / SecItemCopyMatching / SecItemDelete — ZERO macOS Keychain prompts!) ----
static NSMutableDictionary<NSString *, NSData *> *gFakeKC;
static NSString *KCKey(CFDictionaryRef q) {
    NSDictionary *d = (__bridge NSDictionary *)q;
    return [NSString stringWithFormat:@"%@|%@", d[(__bridge id)kSecAttrService] ?: @"", d[(__bridge id)kSecAttrAccount] ?: @""];
}
static OSStatus MySecItemAdd(CFDictionaryRef attrs, CFTypeRef *res) {
    if (!gFakeKC) gFakeKC = [NSMutableDictionary dictionary];
    NSDictionary *d = (__bridge NSDictionary *)attrs;
    NSString *k = KCKey(attrs);
    if (gFakeKC[k]) return errSecDuplicateItem;
    gFakeKC[k] = d[(__bridge id)kSecValueData] ?: [NSData data];
    return errSecSuccess;
}
static OSStatus MySecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    NSData *val = gFakeKC[KCKey(query)];
    if (!val) return errSecItemNotFound;
    if (result) *result = CFRetain((__bridge CFDataRef)val);
    return errSecSuccess;
}
static OSStatus MySecItemDelete(CFDictionaryRef query) {
    NSString *k = KCKey(query);
    if (!gFakeKC[k]) return errSecItemNotFound;
    [gFakeKC removeObjectForKey:k];
    return errSecSuccess;
}
DYLD_INTERPOSE(MySecItemAdd, SecItemAdd)
DYLD_INTERPOSE(MySecItemCopyMatching, SecItemCopyMatching)
DYLD_INTERPOSE(MySecItemDelete, SecItemDelete)

// ---- Fake CloudKit over CKDatabase.addOperation: ----
static NSString *gCKServerURL;
static NSMutableDictionary<NSString *, NSString *> *gLocalTags; // recordName -> last known changeTag

static NSDictionary *PostJSON(NSString *endpoint, NSDictionary *payload) {
    NSURL *url = [NSURL URLWithString:[gCKServerURL stringByAppendingString:endpoint]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block NSDictionary *out = nil;
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        if (d) out = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        dispatch_semaphore_signal(sem);
    }] resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    return out;
}

static CKRecord *RecordFromDict(NSDictionary *d) {
    CKRecordID *rid = [[CKRecordID alloc] initWithRecordName:d[@"recordName"]];
    CKRecord *r = [[CKRecord alloc] initWithRecordType:d[@"recordType"] recordID:rid];
    NSDictionary *fields = d[@"fields"];
    for (NSString *k in fields) r[k] = fields[k];
    if (!gLocalTags) gLocalTags = [NSMutableDictionary dictionary];
    gLocalTags[d[@"recordName"]] = d[@"changeTag"];
    // Also set CKRecord's private etag directly via objc_msgSend (setValue:forKey: on CKRecord sets a record field!)
    SEL setEtagSel = sel_registerName("setEtag:");
    if ([r respondsToSelector:setEtagSel]) {
        ((void (*)(id, SEL, id))objc_msgSend)(r, setEtagSel, d[@"changeTag"]);
    }
    return r;
}

static CKServerChangeToken *MakeFakeToken(NSInteger seq) {
    NSData *d = [[NSString stringWithFormat:@"%ld", (long)seq] dataUsingEncoding:NSUTF8StringEncoding];
    // CKServerChangeToken initWithData: (private designated initializer!)
    SEL sel = NSSelectorFromString(@"initWithData:");
    if ([CKServerChangeToken instancesRespondToSelector:sel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        return [[CKServerChangeToken alloc] performSelector:sel withObject:d];
#pragma clang diagnostic pop
    }
    return nil;
}

static NSInteger ReadFakeToken(CKServerChangeToken *tok) {
    if (!tok) return 0;
    NSData *d = [tok valueForKey:@"data"];
    if (![d isKindOfClass:NSData.class]) return 0;
    return [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] integerValue];
}

// Intercept CKContainer.defaultContainer so apps without CloudKit entitlement don't crash on container init!
@interface SRFakeCKDatabase : NSObject
@end
@implementation SRFakeCKDatabase
- (void)addOperation:(CKDatabaseOperation *)op {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if ([op isKindOfClass:CKModifyRecordsOperation.class]) {
            CKModifyRecordsOperation *mod = (CKModifyRecordsOperation *)op;
            NSMutableArray *toSave = [NSMutableArray array];
            NSMutableDictionary<NSString *, CKRecord *> *byName = [NSMutableDictionary dictionary];
            for (CKRecord *r in mod.recordsToSave) {
                NSMutableDictionary *fields = [NSMutableDictionary dictionary];
                for (NSString *k in r.allKeys) fields[k] = r[k];
                NSString *tag = r.recordChangeTag ?: gLocalTags[r.recordID.recordName];
                NSMutableDictionary *entry = [@{@"recordName": r.recordID.recordName, @"recordType": r.recordType, @"fields": fields} mutableCopy];
                if (tag) entry[@"changeTag"] = tag;
                [toSave addObject:entry];
                byName[r.recordID.recordName] = r;
            }
            NSDictionary *resp = PostJSON(@"/modify", @{@"save": toSave});
            NSMutableArray<CKRecord *> *savedRecs = [NSMutableArray array];
            NSMutableDictionary<CKRecordID *, NSError *> *partialErrs = [NSMutableDictionary dictionary];
            for (NSDictionary *s in resp[@"saved"]) {
                CKRecord *sr = RecordFromDict(s);
                [savedRecs addObject:sr];
                if (mod.perRecordSaveBlock) mod.perRecordSaveBlock(sr.recordID, sr, nil);
            }
            for (NSDictionary *c in resp[@"conflicts"]) {
                CKRecord *srvRec = RecordFromDict(c[@"serverRecord"]);
                CKRecord *cliRec = byName[c[@"recordName"]];
                NSError *conflictErr = [NSError errorWithDomain:CKErrorDomain code:CKErrorServerRecordChanged userInfo:@{
                    CKRecordChangedErrorServerRecordKey: srvRec,
                    CKRecordChangedErrorClientRecordKey: cliRec ?: srvRec,
                    NSLocalizedDescriptionKey: @"Simulated CloudKit serverRecordChanged conflict!"
                }];
                partialErrs[srvRec.recordID] = conflictErr;
                if (mod.perRecordSaveBlock) mod.perRecordSaveBlock(srvRec.recordID, nil, conflictErr);
            }
            NSError *topErr = partialErrs.count ? [NSError errorWithDomain:CKErrorDomain code:CKErrorPartialFailure userInfo:@{CKPartialErrorsByItemIDKey: partialErrs}] : nil;
            if (mod.modifyRecordsCompletionBlock) {
                mod.modifyRecordsCompletionBlock(savedRecs, @[], topErr);
            }
        } else if ([op isKindOfClass:CKFetchRecordZoneChangesOperation.class]) {
            CKFetchRecordZoneChangesOperation *fetch = (CKFetchRecordZoneChangesOperation *)op;
            CKRecordZoneID *zid = fetch.recordZoneIDs.firstObject ?: CKRecordZone.defaultRecordZone.zoneID;
            CKServerChangeToken *prevTok = fetch.configurationsByRecordZoneID[zid].previousServerChangeToken;
            NSDictionary *resp = PostJSON(@"/fetch", @{@"token": @(ReadFakeToken(prevTok))});
            for (NSDictionary *d in resp[@"changed"]) {
                CKRecord *r = RecordFromDict(d);
                if (fetch.recordWasChangedBlock) {
                    fetch.recordWasChangedBlock(r.recordID, r, nil);
                }
            }
            CKServerChangeToken *newTok = MakeFakeToken([resp[@"token"] integerValue]);
            if (fetch.recordZoneFetchCompletionBlock) {
                fetch.recordZoneFetchCompletionBlock(zid, newTok, nil, NO, nil);
            }
            if (fetch.fetchRecordZoneChangesCompletionBlock) {
                fetch.fetchRecordZoneChangesCompletionBlock(nil);
            }
        }
    });
}
@end

@interface SRFakeCKContainer : NSObject
@property (nonatomic, strong) SRFakeCKDatabase *privateCloudDatabase;
@end
@implementation SRFakeCKContainer
- (instancetype)init { self = [super init]; _privateCloudDatabase = [SRFakeCKDatabase new]; return self; }
@end

static id SwizDefaultContainer(id self, SEL _cmd) {
    static SRFakeCKContainer *c;
    if (!c) c = [SRFakeCKContainer new];
    return c;
}

__attribute__((constructor))
static void FakeCKInit(void) {
    const char *url = getenv("SIMRUN_FAKE_CLOUDKIT_URL");
    if (url && url[0]) {
        gCKServerURL = @(url);
        method_setImplementation(class_getClassMethod(CKContainer.class, @selector(defaultContainer)), (IMP)SwizDefaultContainer);
    }
}
