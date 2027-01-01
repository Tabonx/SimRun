// http — app.dylib's HTTP module (http.h): stands between the app's URLSessions and the network, as a
// URLProtocol that every session configuration lists first. There is no proxy, and so no certificate to install: the
// app's requests are seen before they are encrypted, and the ones that go on are made again by a session of ours.
//
// That happens only when there is something to do (record, replay, conditions, a script's routes, a manual clock);
// otherwise requests take their usual way and are only noted, also in an app that is offline (offline.m), except those to
// this Mac, which fail here. WebSockets, background sessions, web views and connections made with Network.framework or
// sockets aren't seen.
#import "http.h"
#import "hook.h"
#include "log/log.h"
#include <dlfcn.h>
#include <objc/runtime.h>
#include <os/lock.h>
#include <stdatomic.h>
#import "app.h"
#import "clock.h"

int gSRNetworkVerbose;
#define VLOG(fmt, ...) \
  do { \
    if (gSRNetworkVerbose) { \
      fprintf(stderr, "[network] " fmt "\n", ##__VA_ARGS__); \
    } \
  } while (0)

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static SRNetworkConditions *gConditions;
static SRNetworkRouter gRouter;
static NSMutableArray<NSMutableDictionary *> *gRequests;
static NSHashTable<NSURLSessionTask *> *gTasks;   // weak: those the app has resumed

@implementation SRNetworkConditions
@end

SRNetworkConditions *SRNetworkGetConditions(void) {
  os_unfair_lock_lock(&gLock);
  SRNetworkConditions *c = gConditions;
  os_unfair_lock_unlock(&gLock);
  return c;
}
void SRNetworkSetConditions(SRNetworkConditions *conditions) {
  os_unfair_lock_lock(&gLock);
  gConditions = conditions;
  os_unfair_lock_unlock(&gLock);
  SRNetworkSetOffline(conditions.offline);
}
static SRNetworkRouter Router(void) {
  os_unfair_lock_lock(&gLock);
  SRNetworkRouter r = gRouter;
  os_unfair_lock_unlock(&gLock);
  return r;
}
void SRNetworkSetRouter(SRNetworkRouter router) {
  os_unfair_lock_lock(&gLock);
  gRouter = [router copy];
  os_unfair_lock_unlock(&gLock);
}
static NSMutableDictionary *Note(NSURLRequest *request) {
  NSMutableDictionary *d = [@{ @"method": request.HTTPMethod ?: @"GET", @"url": request.URL.absoluteString ?: @"" } mutableCopy];
  os_unfair_lock_lock(&gLock);
  [gRequests addObject:d];
  if (gRequests.count > 2000) {
    [gRequests removeObjectAtIndex:0];
  }
  os_unfair_lock_unlock(&gLock);
  return d;
}
// What SDKs report about the app. No screen shows the answer, and it can take seconds.
static BOOL IsTelemetry(NSURL *url) {
  static NSArray *hosts;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    hosts = @[ @"firebaselogging-pa.googleapis.com", @"firebaselogging.googleapis.com", @"crashlyticsreports-pa.googleapis.com",
               @"app-measurement.com", @"app-analytics-services.com", @"sentry.io", @"api.mixpanel.com", @"amplitude.com", @"api.segment.io" ];
  });
  NSString *host = [@"." stringByAppendingString:url.host.lowercaseString ?: @""];
  for (NSString *h in hosts) {
    if ([host hasSuffix:[@"." stringByAppendingString:h]]) {
      return YES;
    }
  }
  return NO;
}
static void Complete(NSMutableDictionary *note, NSDictionary *outcome, NSString *from, double seconds) {
  os_unfair_lock_lock(&gLock);
  [note addEntriesFromDictionary:outcome];
  note[@"from"] = from;
  note[@"ms"] = @(round(seconds * 1000));
  os_unfair_lock_unlock(&gLock);
  VLOG("%s %s: %s from %s", [note[@"method"] UTF8String], [note[@"url"] UTF8String], [outcome.allValues.firstObject description].UTF8String, from.UTF8String);
}
// For skyroom eval, how a request ended for the app. Not one that the app cancelled, nor what a script or a recording made of it.
static void TellFailure(NSMutableDictionary *note) {
  os_unfair_lock_lock(&gLock);
  NSDictionary *d = [note copy];
  BOOL offline = gConditions.offline;
  os_unfair_lock_unlock(&gLock);
  int status = [d[@"status"] intValue], error = [d[@"error"] intValue];
  BOOL real = [d[@"from"] isEqual:@"network"] || ([d[@"from"] isEqual:@"none"] && !offline);
  if (real && (error ? error != NSURLErrorCancelled : status >= 400) && !IsTelemetry([NSURL URLWithString:d[@"url"]])) {
    SRLogTrouble([NSString stringWithFormat:@"a request of the app failed with %s %d: %@ %@", error ? "error" : "status", error ?: status, d[@"method"], d[@"url"]],
                 @"app.network.requests()");
  }
}
NSArray<NSDictionary *> *SRNetworkRequests(void) {
  os_unfair_lock_lock(&gLock);
  NSArray *all = [[NSArray alloc] initWithArray:gRequests copyItems:YES];
  os_unfair_lock_unlock(&gLock);
  return all;
}

@interface SRURLProtocol : NSURLProtocol
@end
@interface NSURLSessionTask (SRMetrics)
- (NSURLSessionTaskMetrics *)_incompleteTaskMetrics;
@end

// ---------------------------------------------------------------- what is on its way
static NSString *const kOurs = @"com.tabonx.skyroom.network.ours";   // a request SRURLProtocol makes
static NSString *const kFetched = @"com.tabonx.skyroom.network.fetched";   // one of SRNetworkFetch
static const char kStarted, kHold, kNote;
static const NSTimeInterval kPatience = 10;   // a request that takes longer is one that waits for events
static double Now(void) {   // real time, also in an app with a clock of its own
  static uint64_t (*now)(void);
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    now = dlsym(RTLD_DEFAULT, "SRClockRealNanoseconds");
  });
  return (now ? now() : clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9;
}
int SRNetworkInFlight(void) {
  if (SRNetworkGetConditions().offline) {   // what still runs waits for the network to come back
    return 0;
  }
  os_unfair_lock_lock(&gLock);
  NSArray<NSURLSessionTask *> *tasks = gTasks.allObjects;
  os_unfair_lock_unlock(&gLock);
  int n = 0;
  double now = Now();
  for (NSURLSessionTask *t in tasks) {
    if (t.state == NSURLSessionTaskStateRunning && now - [objc_getAssociatedObject(t, &kStarted) doubleValue] < kPatience) {
      n++;
    }
  }
  return n;
}
// Those that wait for a script or for the conditions' latency, so for the app's time: a manual clock mustn't wait for them.
static atomic_int gWaiting;
static int HoldingTheClock(void) {
  return MAX(SRNetworkInFlight() - atomic_load(&gWaiting), 0);
}
// A clock that jumps doesn't while a request is out, until it is done. Those SRURLProtocol takes go out as another one, or
// wait for the app's time.
static void HoldClockFor(NSURLSessionTask *task) {
  if (![SRURLProtocol canInitWithTask:task] && !SRNetworkGetConditions().offline) {
    objc_setAssociatedObject(task, &kHold, SRHoldClock("the network", kPatience), OBJC_ASSOCIATION_COPY);
  }
}
// How a request that took its usual way ended: a note for each response, as after a redirect there are several.
static void NoteOutcome(NSURLSessionTask *task) {
  NSMutableDictionary *note = objc_getAssociatedObject(task, &kNote);
  if (!note) {
    return;
  }
  objc_setAssociatedObject(task, &kNote, nil, OBJC_ASSOCIATION_RETAIN);
  NSArray<NSURLSessionTaskTransactionMetrics *> *all =
      [task respondsToSelector:@selector(_incompleteTaskMetrics)] ? task._incompleteTaskMetrics.transactionMetrics : nil;
  for (NSURLSessionTaskTransactionMetrics *t in all) {
    if (t != all.firstObject) {
      note = Note(t.request);
    }
    if ([t.response isKindOfClass:NSHTTPURLResponse.class]) {
      Complete(note, @{ @"status": @(((NSHTTPURLResponse *)t.response).statusCode) },
               t.resourceFetchType == NSURLSessionTaskMetricsResourceFetchTypeLocalCache ? @"cache" : @"network",
               [t.responseEndDate timeIntervalSinceDate:t.fetchStartDate]);
    }
  }
  if (task.error) {
    Complete(note, @{ @"error": @(task.error.code) }, task.error.code == NSURLErrorNotConnectedToInternet ? @"none" : @"network",
             Now() - [objc_getAssociatedObject(task, &kStarted) doubleValue]);
  }
  TellFailure(note);
}
static void WatchTasks(void) {
  Class class = NSClassFromString(@"__NSCFLocalSessionTask") ?: NSURLSessionTask.class;
  SRForward(class, @selector(setState:), setState, void (*)(id, SEL, NSInteger), ^(NSURLSessionTask *task, NSInteger state) {
    setState(task, @selector(setState:), state);
    if (state == NSURLSessionTaskStateCompleted) {
      NoteOutcome(task);
    }
    dispatch_block_t done = state == NSURLSessionTaskStateRunning ? nil : objc_getAssociatedObject(task, &kHold);
    if (done) {
      objc_setAssociatedObject(task, &kHold, nil, OBJC_ASSOCIATION_COPY);
      done();
    }
  });
  SRForward(class, @selector(resume), resume, void (*)(id, SEL), ^(NSURLSessionTask *task) {
    if (![task isKindOfClass:NSURLSessionWebSocketTask.class] && !objc_getAssociatedObject(task, &kStarted)) {
      objc_setAssociatedObject(task, &kStarted, @(Now()), OBJC_ASSOCIATION_RETAIN);
      if (![SRURLProtocol canInitWithTask:task] && ![NSURLProtocol propertyForKey:kOurs inRequest:task.currentRequest]) {
        objc_setAssociatedObject(task, &kNote, Note(task.currentRequest), OBJC_ASSOCIATION_RETAIN);
      }
      if (!IsTelemetry(task.originalRequest.URL)) {
        HoldClockFor(task);
        os_unfair_lock_lock(&gLock);
        [gTasks addObject:task];
        os_unfair_lock_unlock(&gLock);
      }
    }
    resume(task, @selector(resume));
  });
}

// ---------------------------------------------------------------- the protocol
// The session that makes the requests which go on, and whose they are.
@interface SRForwarder : NSObject <NSURLSessionDataDelegate>
@end

static NSMapTable<NSURLSessionTask *, SRURLProtocol *> *gProtocols;
static NSURLSession *Session(void) {
  static NSURLSession *session;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSURLSessionConfiguration *c = NSURLSessionConfiguration.defaultSessionConfiguration;
    c.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    c.URLCache = nil;
    session = [NSURLSession sessionWithConfiguration:c delegate:[SRForwarder new] delegateQueue:nil];
  });
  return session;
}

@implementation SRURLProtocol {
  NSRunLoop *_loop;            // the client is called where we were started
  NSArray<NSRunLoopMode> *_modes;
  NSMutableDictionary *_note;
  NSData *_sent;
  NSURLSessionTask *_task;
  NSMutableData *_received;    // when it is recorded
  NSHTTPURLResponse *_response;
  NSDate *_date;
  double _start;
  BOOL _stopped, _released;    // on _loop
  atomic_bool _waits;
}

static BOOL IsThisMac(NSString *host) {
  return [host isEqual:@"localhost"] || [host hasPrefix:@"127."] || [host isEqual:@"::1"];
}
+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
  NSString *scheme = request.URL.scheme.lowercaseString;
  if ((![scheme isEqual:@"http"] && ![scheme isEqual:@"https"]) || [NSURLProtocol propertyForKey:kOurs inRequest:request]) {
    return NO;
  }
  SRNetworkConditions *c = SRNetworkGetConditions();
  return [NSURLProtocol propertyForKey:kFetched inRequest:request] || SRNetworkRecords() || SRNetworkReplays() ||
         (c && (!c.offline || IsThisMac(request.URL.host.lowercaseString))) || Router();
}
+ (BOOL)canInitWithTask:(NSURLSessionTask *)task {
  return ![task isKindOfClass:NSURLSessionWebSocketTask.class] && [self canInitWithRequest:task.currentRequest];
}
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
  return request;
}

- (void)on:(dispatch_block_t)block {
  [_loop performInModes:_modes block:^{
    if (!self->_stopped) {
      block();
    }
  }];
  CFRunLoopWakeUp(_loop.getCFRunLoop);
}

static NSData *BodyOf(NSURLRequest *request) {
  if (request.HTTPBody || !request.HTTPBodyStream) {
    return request.HTTPBody;
  }
  NSInputStream *s = request.HTTPBodyStream;
  NSMutableData *d = [NSMutableData data];
  uint8_t buf[65536];
  NSInteger n;
  [s open];
  while ((n = [s read:buf maxLength:sizeof buf]) > 0) {
    [d appendBytes:buf length:n];
  }
  [s close];
  return d;
}

- (BOOL)fetched {
  return [NSURLProtocol propertyForKey:kFetched inRequest:self.request] != nil;
}
// What a script fetches waits for them only once, when the script answers with it.
- (SRNetworkConditions *)pace {
  return self.fetched ? nil : SRNetworkGetConditions();
}

- (void)waits:(BOOL)waits {
  if (atomic_exchange(&_waits, waits) != waits) {
    atomic_fetch_add(&gWaiting, waits ? 1 : -1);
  }
}

- (void)startLoading {
  _loop = NSRunLoop.currentRunLoop;
  NSRunLoopMode mode = _loop.currentMode;
  _modes = mode && ![mode isEqual:NSDefaultRunLoopMode] ? @[ NSDefaultRunLoopMode, mode ] : @[ NSDefaultRunLoopMode ];
  _date = [NSDate date];
  _start = Now();
  _sent = BodyOf(self.request);
  _note = self.fetched ? nil : Note(self.request);
  SRNetworkConditions *c = SRNetworkGetConditions();
  if (c.offline) {
    [self fail:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorNotConnectedToInternet userInfo:nil] from:@"none"];
    return;
  }
  SRNetworkRouter router = Router();
  if (!router || self.fetched) {
    [self proceed];
    return;
  }
  NSMutableURLRequest *asked = [self.request mutableCopy];
  asked.HTTPBody = _sent;
  [self waits:YES];
  dispatch_async(dispatch_get_main_queue(), ^{
    router(asked, ^(NSDictionary *answer) {
      [self waits:NO];
      [self on:^{
        [self routed:answer];
      }];
    });
  });
}

- (void)routed:(NSDictionary *)answer {
  if (!answer) {
    [self proceed];
  } else if (answer[@"error"]) {
    [self fail:[NSError errorWithDomain:NSURLErrorDomain code:[answer[@"error"] integerValue] userInfo:nil] from:@"route"];
  } else {
    SRNetworkAnswer *a = [SRNetworkAnswer new];
    a.body = answer[@"body"] ?: [NSData data];
    a.response = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:[answer[@"status"] integerValue] ?: 200
                                            HTTPVersion:@"HTTP/1.1" headerFields:answer[@"headers"]];
    [self give:a from:@"route"];
  }
}

// Not for a script to decide: from the recording, or from the network.
- (void)proceed {
  if (SRNetworkReplays()) {
    SRNetworkAnswer *a = SRNetworkRecorded(self.request, _sent);
    if (!a && SRNetworkAddsToReplay()) {
      [self send];
    } else if (!a) {
      fprintf(stderr, "[network] not in the recording: %s %s\n", self.request.HTTPMethod.UTF8String, self.request.URL.absoluteString.UTF8String);
      a = [SRNetworkAnswer new];
      a.error = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorNotConnectedToInternet userInfo:nil];
      [self fail:a.error from:@"none"];
    } else if (a.error) {
      [self fail:a.error from:@"recording"];
    } else {
      [self give:a from:@"recording"];
    }
    return;
  }
  [self send];
}
- (void)send {
  NSMutableURLRequest *request = [self.request mutableCopy];
  [NSURLProtocol setProperty:@YES forKey:kOurs inRequest:request];
  if (_sent) {
    request.HTTPBodyStream = nil;
    request.HTTPBody = _sent;
  }
  _received = [NSMutableData data];
  _task = [Session() dataTaskWithRequest:request];
  @synchronized (gProtocols) {
    [gProtocols setObject:self forKey:_task];
  }
  [_task resume];
}

// ---- answers
- (void)note:(NSDictionary *)outcome from:(NSString *)from {
  Complete(_note, outcome, from, Now() - _start);
  TellFailure(_note);
}
- (void)record:(SRNetworkAnswer *)a {
  BOOL failed = a.error || a.response.statusCode == 429 || a.response.statusCode >= 500;
  if (SRNetworkRecords() && !(failed && SRNetworkAddsToReplay())) {
    SRNetworkRecord(self.request, _sent, a, _date, (Now() - _start) * 1000);
  }
}
- (void)fail:(NSError *)error from:(NSString *)from {
  NSMutableDictionary *info = [error.userInfo mutableCopy];
  info[NSURLErrorFailingURLErrorKey] = self.request.URL;
  info[NSURLErrorFailingURLStringErrorKey] = self.request.URL.absoluteString;
  error = [NSError errorWithDomain:error.domain code:error.code userInfo:info];
  [self note:@{ @"error": @(error.code) } from:from];
  [self.client URLProtocol:self didFailWithError:error];
}
// The whole answer, after the conditions' latency and at their speed.
- (void)give:(SRNetworkAnswer *)a from:(NSString *)from {
  SRNetworkConditions *c = self.pace;
  double wait = c.latency + (c.bytesPerSecond > 0 ? a.body.length / c.bytesPerSecond : 0);
  dispatch_block_t finish = ^{
    [self note:@{ @"status": @(a.response.statusCode) } from:from];
    NSString *location = a.response.statusCode / 100 == 3 ? [a.response valueForHTTPHeaderField:@"Location"] : nil;
    NSURL *to = location ? [NSURL URLWithString:location relativeToURL:self.request.URL].absoluteURL : nil;
    if (to) {
      NSMutableURLRequest *next = [self.request mutableCopy];
      next.URL = to;
      if (a.response.statusCode == 303 || (a.response.statusCode < 303 && [next.HTTPMethod isEqual:@"POST"])) {
        next.HTTPMethod = @"GET";
        next.HTTPBody = nil;
        next.HTTPBodyStream = nil;
      }
      [self redirect:next response:a.response];
      return;
    }
    [self.client URLProtocol:self didReceiveResponse:a.response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    if (a.body.length) {
      [self.client URLProtocol:self didLoadData:a.body];
    }
    [self.client URLProtocolDidFinishLoading:self];
  };
  if (wait <= 0) {
    finish();
    return;
  }
  [self waits:YES];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    [self waits:NO];
    [self on:finish];
  });
}
- (void)redirect:(NSURLRequest *)request response:(NSHTTPURLResponse *)response {
  [self.client URLProtocol:self wasRedirectedToRequest:request redirectResponse:response];
  [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];   // for an app that declines
  [self.client URLProtocolDidFinishLoading:self];
}

// ---- from the network (SRForwarder, on its queue)
- (void)networkRedirect:(NSHTTPURLResponse *)response to:(NSURLRequest *)request {
  [self on:^{
    SRNetworkAnswer *a = [SRNetworkAnswer new];
    a.response = response;
    [self record:a];
    [self note:@{ @"status": @(response.statusCode) } from:@"network"];
    NSMutableURLRequest *next = [request mutableCopy];
    [NSURLProtocol removePropertyForKey:kOurs inRequest:next];
    [self redirect:next response:response];
  }];
}
- (void)networkResponse:(NSURLResponse *)response {
  _response = (NSHTTPURLResponse *)response;
}
- (void)networkData:(NSData *)data {
  // With latency or a speed the answer is given as a whole; else piece by piece, so that streams stream.
  [_received appendData:data];
  SRNetworkConditions *c = self.pace;
  if (c.latency || c.bytesPerSecond) {
    return;
  }
  [self on:^{
    [self respond];
    [self.client URLProtocol:self didLoadData:data];
  }];
}
- (void)respond {
  if (!_released) {
    _released = YES;
    [self.client URLProtocol:self didReceiveResponse:_response cacheStoragePolicy:NSURLCacheStorageAllowed];
  }
}
- (void)networkEnded:(NSError *)error {
  [self on:^{
    SRNetworkAnswer *a = [SRNetworkAnswer new];
    a.response = self->_response;
    a.body = self->_received;
    a.error = error;
    [self record:a];
    SRNetworkConditions *c = self.pace;
    if (error) {
      [self fail:error from:@"network"];
    } else if (!self->_released && (c.latency || c.bytesPerSecond)) {
      [self give:a from:@"network"];
    } else {
      [self respond];
      [self note:@{ @"status": @(self->_response.statusCode) } from:@"network"];
      [self.client URLProtocolDidFinishLoading:self];
    }
  }];
}

- (void)stopLoading {
  _stopped = YES;
  [self waits:NO];
  if (_task) {
    @synchronized (gProtocols) {
      [gProtocols removeObjectForKey:_task];
    }
    [_task cancel];
  }
}
@end

@implementation SRForwarder
static SRURLProtocol *ProtocolOf(NSURLSessionTask *task) {
  @synchronized (gProtocols) {
    return [gProtocols objectForKey:task];
  }
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))completion {
  SRURLProtocol *p = ProtocolOf(task);
  @synchronized (gProtocols) {   // what still comes of this task is the redirect's own page
    [gProtocols removeObjectForKey:task];
  }
  [p networkRedirect:response to:request];
  completion(p ? nil : request);
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completion {
  [ProtocolOf(task) networkResponse:response];
  completion(NSURLSessionResponseAllow);
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
  [ProtocolOf(task) networkData:data];
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
  SRURLProtocol *p = ProtocolOf(task);
  @synchronized (gProtocols) {
    [gProtocols removeObjectForKey:task];
  }
  [p networkEnded:error];
}
@end

void SRNetworkFetch(NSURLRequest *request, void (^done)(NSHTTPURLResponse *, NSData *, NSError *)) {
  NSMutableURLRequest *r = [request mutableCopy];
  [NSURLProtocol setProperty:@YES forKey:kFetched inRequest:r];
  [[Session() dataTaskWithRequest:r completionHandler:^(NSData *body, NSURLResponse *response, NSError *error) {
    dispatch_async(dispatch_get_main_queue(), ^{
      done((NSHTTPURLResponse *)response, body, error);
    });
  }] resume];
}

// ---------------------------------------------------------------- start
static void WatchConfigurations(void) {
  Class class = NSClassFromString(@"__NSCFURLSessionConfiguration") ?: NSURLSessionConfiguration.class;
  SRForward(class, @selector(protocolClasses), classes, NSArray *(*)(id, SEL), ^NSArray *(NSURLSessionConfiguration *c) {
    NSArray *own = classes(c, @selector(protocolClasses)) ?: @[];
    return [own containsObject:SRURLProtocol.class] ? own : [@[ SRURLProtocol.class ] arrayByAddingObjectsFromArray:own];
  });
  [NSURLProtocol registerClass:SRURLProtocol.class];
}

// NETWORK_CONDITIONS: offline, slow (a bad mobile connection) or latency=<ms>,rate=<kB/s>
static SRNetworkConditions *ParseConditions(const char *s) {
  NSString *spec = s ? @(s) : @"";
  if (!spec.length) {
    return nil;
  }
  SRNetworkConditions *c = [SRNetworkConditions new];
  c.offline = [spec isEqual:@"offline"];
  if ([spec isEqual:@"slow"]) {
    spec = @"latency=400,rate=50";
  }
  for (NSString *part in [spec componentsSeparatedByString:@","]) {
    NSArray *kv = [part componentsSeparatedByString:@"="];
    if ([kv[0] isEqual:@"latency"]) {
      c.latency = [kv.lastObject doubleValue] / 1e3;
    } else if ([kv[0] isEqual:@"rate"]) {
      c.bytesPerSecond = [kv.lastObject doubleValue] * 1e3;
    }
  }
  return c;
}

void SRNetworkStart(void) {
  gSRNetworkVerbose = getenv("NETWORK_VERBOSE") != NULL;
  gRequests = [NSMutableArray array];
  gTasks = [NSHashTable weakObjectsHashTable];
  gProtocols = [NSMapTable weakToStrongObjectsMapTable];
  SRNetworkSetConditions(ParseConditions(getenv("NETWORK_CONDITIONS")));
  WatchTasks();
  WatchConfigurations();
  void (*probe)(const char *, int (*)(void)) = dlsym(RTLD_DEFAULT, "SRClockAddProbe");
  if (probe) {
    probe("the network", HoldingTheClock);
  }
}
