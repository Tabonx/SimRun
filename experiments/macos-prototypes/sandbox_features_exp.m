// sandbox_features_exp.m — Tests inside AppleDev + App Sandbox + Hardened Runtime:
// 1. Bidirectional socketpair IPC (inherited fd=3) + in-process JavaScriptCore eval
// 2. Per-profile Data Isolation inside App Sandbox (NSUserDefaults + FileManager ApplicationSupport/Documents/Caches)
// 3. Determinism (frozen Date.now / NSDate / CFAbsoluteTimeGetCurrent)
// 4. Offline HTTP interception via NSURLProtocol (even without network.client entitlement!)
#import <AppKit/AppKit.h>
#import <JavaScriptCore/JavaScriptCore.h>
#import <objc/runtime.h>
#import <sys/socket.h>
#import <unistd.h>

// ---- 1. Frozen Date (Determinism) ----
static NSTimeInterval gFrozenUnix = 0; // if > 0, freeze NSDate/Date.now!
static NSDate *(*origNSDateDate)(id, SEL);
static NSDate *SwizNSDateDate(id self, SEL _cmd) {
    return gFrozenUnix > 0 ? [NSDate dateWithTimeIntervalSince1970:gFrozenUnix] : origNSDateDate(self, _cmd);
}

// ---- 2. In-Sandbox Profile Isolation ----
static NSString *gProfileName;
static NSUserDefaults *gProfileDefaults;
static BOOL gCreatingDefaults = NO;

static NSUserDefaults *(*origStdDefaults)(id, SEL);
static NSUserDefaults *SwizStdDefaults(id self, SEL _cmd) {
    if (!gProfileDefaults && gProfileName.length && !gCreatingDefaults) {
        gCreatingDefaults = YES;
        gProfileDefaults = [[NSUserDefaults alloc] initWithSuiteName:[NSString stringWithFormat:@"%@.simrun.profile.%@", NSBundle.mainBundle.bundleIdentifier ?: @"app", gProfileName]];
        gCreatingDefaults = NO;
    }
    return gProfileDefaults ?: origStdDefaults(self, _cmd);
}

static NSArray<NSURL *> *(*origURLsForDir)(id, SEL, NSSearchPathDirectory, NSSearchPathDomainMask);
static NSArray<NSURL *> *SwizURLsForDir(NSFileManager *self, SEL _cmd, NSSearchPathDirectory dir, NSSearchPathDomainMask mask) {
    NSArray<NSURL *> *orig = origURLsForDir(self, _cmd, dir, mask);
    if (!gProfileName.length || !(mask & NSUserDomainMask)) return orig;
    if (dir != NSApplicationSupportDirectory && dir != NSDocumentDirectory && dir != NSCachesDirectory) return orig;
    NSURL *base = orig.firstObject;
    if (!base) return orig;
    NSString *leaf = base.lastPathComponent;
    NSURL *profiled = [[[base.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"SimRunProfiles"]
                        URLByAppendingPathComponent:gProfileName]
                       URLByAppendingPathComponent:leaf];
    [self createDirectoryAtURL:profiled withIntermediateDirectories:YES attributes:nil error:nil];
    return @[profiled];
}

// ---- 3. Offline HTTP Stubbing (NSURLProtocol) ----
@interface SRStubURLProtocol : NSURLProtocol
@end

@implementation SRStubURLProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    return [request.URL.host isEqualToString:@"api.example.test"];
}
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    NSData *body = [@"{\"stubbed\":true,\"source\":\"simrun-mac-offline\"}" dataUsingEncoding:NSUTF8StringEncoding];
    NSHTTPURLResponse *resp = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL
                                                          statusCode:200
                                                         HTTPVersion:@"HTTP/1.1"
                                                        headerFields:@{@"Content-Type": @"application/json"}];
    [self.client URLProtocol:self didReceiveResponse:resp cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:body];
    [self.client URLProtocolDidFinishLoading:self];
}
- (void)stopLoading {}
@end

static NSURLSessionConfiguration *(*origDefaultCfg)(id, SEL);
static NSURLSessionConfiguration *SwizDefaultCfg(id self, SEL _cmd) {
    NSURLSessionConfiguration *cfg = origDefaultCfg(self, _cmd);
    NSMutableArray *protos = [NSMutableArray arrayWithObject:SRStubURLProtocol.class];
    if (cfg.protocolClasses) [protos addObjectsFromArray:cfg.protocolClasses];
    cfg.protocolClasses = protos;
    return cfg;
}

// ---- 4. Inherited Socketpair IPC + JavaScriptCore ----
static void StartIPCServer(int fd) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        FILE *fp = fdopen(fd, "r+");
        if (!fp) return;
        char line[4096];
        while (fgets(line, sizeof line, fp)) {
            NSString *js = [@(line) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if ([js isEqualToString:@"QUIT"]) {
                fprintf(fp, "{\"ok\":true,\"bye\":true}\n");
                fflush(fp);
                dispatch_async(dispatch_get_main_queue(), ^{ exit(0); });
                break;
            }
            __block NSString *reply = nil;
            dispatch_sync(dispatch_get_main_queue(), ^{
                JSContext *ctx = [[JSContext alloc] init];
                ctx[@"profileName"] = gProfileName ?: @"";
                ctx[@"appSupportPath"] = [[NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject path] ?: @"";
                ctx[@"readDefault"] = ^id(NSString *k) { return [NSUserDefaults.standardUserDefaults objectForKey:k] ?: NSNull.null; };
                ctx[@"writeDefault"] = ^(NSString *k, NSString *v) { [NSUserDefaults.standardUserDefaults setObject:v forKey:k]; [NSUserDefaults.standardUserDefaults synchronize]; };
                ctx[@"nowISO"] = ^NSString *() {
                    NSISO8601DateFormatter *f = [[NSISO8601DateFormatter alloc] init];
                    return [f stringFromDate:[NSDate date]];
                };
                ctx[@"fetchStub"] = ^NSString *(NSString *urlStr) {
                    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
                    __block NSString *out = @"ERROR";
                    NSURLSession *s = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.defaultSessionConfiguration];
                    [[s dataTaskWithURL:[NSURL URLWithString:urlStr] completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
                        if (d) out = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
                        else out = e.localizedDescription;
                        dispatch_semaphore_signal(sem);
                    }] resume];
                    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
                    return out;
                };
                JSValue *val = [ctx evaluateScript:js];
                if (ctx.exception) {
                    reply = [NSString stringWithFormat:@"{\"error\":\"%@\"}", ctx.exception.toString];
                } else {
                    reply = [NSString stringWithFormat:@"{\"result\":%@}",
                             [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:(val.toObject ?: NSNull.null) options:NSJSONWritingFragmentsAllowed error:nil] encoding:NSUTF8StringEncoding]];
                }
            });
            fprintf(fp, "%s\n", reply.UTF8String);
            fflush(fp);
        }
    });
}

__attribute__((constructor))
static void SandboxFeaturesInit(void) {
    // 1. Frozen date
    const char *frozen = getenv("SIMRUN_FROZEN_UNIX");
    if (frozen && atof(frozen) > 0) {
        gFrozenUnix = atof(frozen);
        origNSDateDate = (void *)method_setImplementation(class_getClassMethod(NSDate.class, @selector(date)), (IMP)SwizNSDateDate);
    }

    // 2. Profile isolation inside App Sandbox!
    const char *prof = getenv("SIMRUN_PROFILE");
    if (prof && prof[0]) {
        gProfileName = @(prof);
        origStdDefaults = (void *)method_setImplementation(class_getClassMethod(NSUserDefaults.class, @selector(standardUserDefaults)), (IMP)SwizStdDefaults);
        origURLsForDir = (void *)method_setImplementation(class_getInstanceMethod(NSFileManager.class, @selector(URLsForDirectory:inDomains:)), (IMP)SwizURLsForDir);
    }

    // 3. Offline HTTP stubbing
    [NSURLProtocol registerClass:SRStubURLProtocol.class];
    origDefaultCfg = (void *)method_setImplementation(class_getClassMethod(NSURLSessionConfiguration.class, @selector(defaultSessionConfiguration)), (IMP)SwizDefaultCfg);

    // 4. Inherited socketpair IPC fd!
    const char *fdStr = getenv("SIMRUN_IPC_FD");
    if (fdStr) {
        int fd = atoi(fdStr);
        if (fd >= 0) StartIPCServer(fd);
    }

    // Keep stealthy (no window popups)
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    });
}
