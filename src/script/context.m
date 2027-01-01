// context.m — the app's one JSContext (made on the first script) and running scripts in it, on the main thread.
//
// The JS modules (js/*.js, embedded by script.mk as script_js.h) are loaded in order, each as the body of
// `function (native, internal)`: `native` has the native functions (objcbridge.m, clock.m, the platform's), `internal` is what the
// modules share with each other and with this file (formatValue, formatError, afterScript, run). Neither is a global:
// scripts see only what app.js, system.js, web.js and springboard.js install, and the timers and console set up here.
#include <dlfcn.h>
#include "../log/log.h"
#include "platform.h"
#include "script.h"
#include "protocol.h"
#include "script_js.h"   // generated: xxd -i of each js/*.js

static const struct {
  const char *name;
  const unsigned char *source;
  const unsigned int *length;
} kModules[] = {
  { "core.js", core_js, &core_js_len },
  { "keyboard.js", keyboard_js, &keyboard_js_len },
  { "slider.js", slider_js, &slider_js_len },
  { "webpage.js", webpage_js, &webpage_js_len },
  { "snapshot.js", snapshot_js, &snapshot_js_len },
  { "locator.js", locator_js, &locator_js_len },
  { "expect.js", expect_js, &expect_js_len },
  { "playwright.js", playwright_js, &playwright_js_len },
  { "desktop.js", desktop_js, &desktop_js_len },
  { "run.js", run_js, &run_js_len },
  { "clock.js", clock_js, &clock_js_len },
  { "network.js", network_js, &network_js_len },
  { "springboard.js", springboard_js, &springboard_js_len },
  { "audit.js", audit_js, &audit_js_len },
  { "app.js", app_js, &app_js_len },
  { "system.js", system_js, &system_js_len },
  { "web.js", web_js, &web_js_len },
};

static JSContext *gContext;
static JSValue *gInternal;
static JSValue *gLastException;   // set by the context's exception handler; checked right after each call into JS
static SRScript *gScript;         // the script whose code is running now
static SRScript *gOwner;          // the script that the promises go on as, once the outermost call into JS returns
static double gEntered;           // when the outermost call into JS began
static NSMutableArray<NSArray *> *gLater;   // [a script, what it does once it may run]

// How long a call of a script that is over may take to return before another script takes its place. Some only turn the run
// loop for a moment, and what the script then still does must not go on as the other.
static const double kStuckMS = 500;

// How much CPU time a script may take between two awaits, while the app stands still.
static const double kMaxSliceMS = 10000;

@interface SRScript ()
@property (readonly) NSMutableSet *held;
// Runs `body`, a call into JS on behalf of this script. JSC drains the promises before the call returns, so what
// awaits what `body` settles runs in here too. That takes the outermost call: while another script is in a call that turns
// the run loop, `body` waits for it to return. Once that script is over and its call is stuck, one that waits takes its
// place, and can end the modal loop that keeps the call. Nothing happens once this script has been cancelled.
- (void)perform:(void (^)(void))body;
- (BOOL)shouldStop;
- (void)ask:(NSDictionary *)what then:(JSValue *)done;
- (void)sent:(NSString *)action took:(BOOL)took;
@end

void (^SRScriptScope(void))(dispatch_block_t body) {
  SRScript *script = gScript;
  return ^(dispatch_block_t body) {
    [script perform:body];
  };
}

SRScript *SRScriptRunning(void) {
  return gScript;
}

void SRScriptHolds(id what, BOOL down) {
  if (down) {
    [gScript.held addObject:what];
  } else {
    [gScript.held removeObject:what];
  }
}

dispatch_block_t SRInScript(dispatch_block_t body) {
  void (^perform)(dispatch_block_t) = SRScriptScope();
  return ^{
    perform(body);
  };
}

static double SRThreadCPUMS(void) {
  return (double)clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) / 1e6;
}

// JSC asks after this much CPU time in JS (JSContextRefPrivate.h): true ends it with an exception JS can't catch. It asks
// only once unless the limit is set again. While JSC turns an array or a dictionary into a JS value, true would crash the
// app: JSC gives up on the object and then uses it. SRToJS makes that wait.
typedef bool (*SRShouldTerminate)(JSContextRef ctx, void *info);
static void (*gSetTimeLimit)(JSContextGroupRef group, double seconds, SRShouldTerminate ask, void *info);
static JSContextGroupRef gGroup;
static BOOL gConverting;
static bool SRScriptShouldStop(JSContextRef ctx, void *info) {
  gSetTimeLimit(gGroup, gConverting ? 0.001 : 0.1, SRScriptShouldStop, NULL);
  return !gConverting && [gScript shouldStop];
}

JSValue *SRToJS(id object) {
  JSContext *ctx = SRCurrentContext();
  if ([gScript shouldStop]) {
    return [SRJSValueClass() valueWithUndefinedInContext:ctx];
  }
  gConverting = YES;
  JSValue *value = [SRJSValueClass() valueWithObject:object inContext:ctx];
  gConverting = NO;
  return value;
}

static void SRInstallTimers(JSContext *ctx) {
  static NSMutableSet<NSNumber *> *pending;
  static double lastID;
  pending = [NSMutableSet set];
  ctx[@"setTimeout"] = ^double(JSValue *fn, double ms) {
    NSNumber *ident = @(++lastID);
    [pending addObject:ident];
    dispatch_block_t call = SRInScript(^{
      [fn callWithArguments:@[]];
      if (gLastException) {
        LOG("uncaught in a setTimeout callback: %s", [gLastException toString].UTF8String);
      }
    });
    SRScriptAfter(ms, ^{
      if (![pending containsObject:ident]) {
        return;   // cleared
      }
      [pending removeObject:ident];
      call();
    });
    return ident.doubleValue;
  };
  ctx[@"clearTimeout"] = ^(JSValue *ident) {
    if (ident.isNumber) {
      [pending removeObject:@([ident toDouble])];
    }
  };
}

BOOL SRLoadJavaScriptCore(void) {   // asking dyld for a library that is there already waits for whatever it is loading
  return NSClassFromString(@"JSContext") || dlopen("/System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore", RTLD_NOW);
}

static JSContext *SRContext(void) {
  if (gContext) {
    return gContext;
  }
  double t0 = SRNowMS();
  if (!SRLoadJavaScriptCore()) {
    LOG("dlopen JavaScriptCore: %s", dlerror());
    return nil;
  }
  double t1 = SRNowMS();
  Class V = SRJSValueClass();
  JSContext *ctx = [NSClassFromString(@"JSContext") new];
  ctx.name = [NSString stringWithFormat:@"SkyRoom script (%s)", getprogname()];
  ctx.exceptionHandler = ^(JSContext *c, JSValue *e) {
    gLastException = e;
  };
  SRInstallTimers(ctx);
  gSetTimeLimit = dlsym(RTLD_DEFAULT, "JSContextGroupSetExecutionTimeLimit");
  JSContextGroupRef (*group)(JSContextRef) = dlsym(RTLD_DEFAULT, "JSContextGetGroup");
  if (gSetTimeLimit && group) {
    gGroup = group(ctx.JSGlobalContextRef);
  } else {
    LOG("no JSContextGroupSetExecutionTimeLimit: a script that never awaits can't be stopped");
  }
  JSValue *native = [V valueWithNewObjectInContext:ctx], *internal = [V valueWithNewObjectInContext:ctx];
  SRInstallObjCBindings(native);
  SRInstallClockBindings(native);
  native[@"ask"] = ^(NSDictionary *what, JSValue *done) {
    [gScript ask:what then:done];
  };
  native[@"sent"] = ^(NSString *action, BOOL took) {
    [gScript sent:action took:took];
  };
  SRInstallPlatformBindings(native);
  for (size_t i = 0; i < sizeof kModules / sizeof *kModules; i++) {
    NSString *body = [[NSString alloc] initWithBytes:kModules[i].source length:*kModules[i].length encoding:NSUTF8StringEncoding];
    NSURL *url = [NSURL URLWithString:[@"skyroom/" stringByAppendingString:@(kModules[i].name)]];
    gLastException = nil;
    JSValue *module = [ctx evaluateScript:[NSString stringWithFormat:@"(function (native, internal) { %@\n})", body] withSourceURL:url];
    if (!gLastException) {
      [module callWithArguments:@[ native, internal ]];
    }
    if (gLastException) {
      LOG("loading %s: %s (line %s)", kModules[i].name, [gLastException toString].UTF8String, [gLastException[@"line"] toString].UTF8String);
      gLastException = nil;
      return nil;
    }
  }
  gInternal = internal;
  gLater = [NSMutableArray array];
  VLOG("JavaScriptCore loaded in %.1f ms, context ready in %.1f ms", t1 - t0, SRNowMS() - t0);
  return gContext = ctx;
}

@implementation SRScript {
  NSString *_source;
  uint32_t _flags;
  void (^_emit)(uint32_t, NSString *);
  JSValue *_printed;           // the last snapshot, if this script has printed it (js/snapshot.js)
  JSValue *_state;             // internal.run while this script's code runs (js/run.js)
  double _sliceStart;
  double _ended;               // when its outcome was known: what it still prints goes to the app's stderr
  BOOL _looks;                 // it is the snapshot after a script: nothing stops it, so it takes no other's place
  BOOL _cancelled;             // nothing of it runs any more
  NSString *_cancelReason;     // under @synchronized
  BOOL _cancelRequested;
  NSMutableArray<void (^)(NSDictionary *)> *_asked;   // what waits for SkyRoom's answers; main thread
}

- (instancetype)initWithSource:(NSString *)source flags:(uint32_t)flags emit:(void (^)(uint32_t kind, NSString *text))emit {
  if ((self = [super init])) {
    _source = [source copy];
    _flags = flags;
    _emit = [emit copy];
    _held = [NSMutableSet set];
  }
  return self;
}

// done(answer), as protocol.h describes it for SR_SCRIPT_ASK
- (void)ask:(NSDictionary *)what then:(JSValue *)done {
  if (_ended) {   // so has the channel that carries the request
    [done callWithArguments:@[ @{ @"error": @"the script has finished" } ]];
    return;
  }
  _asked = _asked ?: [NSMutableArray array];
  [_asked addObject:^(NSDictionary *answer) {
    [done callWithArguments:@[ answer ]];
  }];
  NSMutableDictionary *ask = [what mutableCopy];
  ask[@"id"] = @(_asked.count - 1);
  _emit(SR_SCRIPT_ASK, [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:ask options:0 error:nil] encoding:NSUTF8StringEncoding]);
}
- (void)sent:(NSString *)action took:(BOOL)took {
  if (!_ended) {
    _emit(took ? SR_SCRIPT_SENT : SR_SCRIPT_UNSENT, action);
  }
}
- (void)answer:(NSString *)json {
  NSDictionary *answer = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  SRRunOnMain(0, ^{
    NSUInteger ident = [answer[@"id"] unsignedIntegerValue];
    if (ident < self->_asked.count) {
      [self perform:^{
        self->_asked[ident](answer);
      }];
    }
  });
}

- (void)cancel:(NSString *)reason {
  @synchronized (self) {
    if (_cancelRequested) {
      return;
    }
    _cancelRequested = YES;
    _cancelReason = [reason copy];
  }
  SRRunOnMain(0, ^{
    [self endCancelled];
  });
}
- (BOOL)cancelRequested {
  @synchronized (self) {
    return _cancelRequested;
  }
}
- (BOOL)shouldStop {
  if (SRThreadCPUMS() - _sliceStart > kMaxSliceMS) {
    [self cancel:[NSString stringWithFormat:@"The script ran for %.0f s without an await, and the app stands still meanwhile. "
                                             "Is there a loop with no await in it?", kMaxSliceMS / 1000]];
  }
  return self.cancelRequested;
}

- (void)perform:(void (^)(void))body {
  if (gOwner && gOwner != self) {
    [gLater addObject:@[ self, [body copy] ]];
    [SRScript runLater];
    [SRScript runLaterIfStuck];
  } else {
    [self run:body];
  }
}

- (void)run:(void (^)(void))body {
  if (_cancelled) {
    return;
  }
  SRScript *outer = gScript;
  BOOL outermost = !gOwner;
  if (outermost) {
    gOwner = self;
    gEntered = SRNowMS();
  } else if (gOwner == outer && outer != self) {   // one takes its place: what that one leaves must not go on as a third
    gOwner = self;
    [gInternal invokeMethod:@"queue" withArguments:@[ ^{   // after the promises that are still the other's
      [self enter];
    } ]];
  }
  [self enter];
  body();
  if (!outermost) {
    [outer enter];
    return;
  }
  gLastException = nil;
  gScript = gOwner = nil;
  gInternal[@"run"] = nil;
  [SRScript runLater];
}

- (void)enter {
  gScript = self;
  gInternal[@"run"] = _state;
  gLastException = nil;
  _sliceStart = SRThreadCPUMS();
  if (gGroup) {
    gSetTimeLimit(gGroup, 0.1, SRScriptShouldStop, NULL);
  }
}

- (BOOL)mayRun {
  return !gOwner || gOwner == self || (!_looks && gOwner->_ended && SRNowMS() - MAX(gEntered, gOwner->_ended) > kStuckMS);
}

+ (void)runLaterIfStuck {
  SRRunOnMain(kStuckMS + 50, ^{
    [SRScript runLater];
  });
}

+ (void)runLater {
  for (NSUInteger i = 0; i < gLater.count;) {
    NSArray *next = gLater[i];
    if (![next[0] mayRun]) {
      i++;
      continue;
    }
    [gLater removeObjectAtIndex:i];
    [next[0] run:next[1]];
    i = 0;
  }
}

// A promise's outcome, on behalf of this script. Once it is to be stopped, endCancelled says how it ended.
- (void)when:(JSValue *)promise then:(void (^)(JSValue *value))ok else:(void (^)(JSValue *error))failed {
  id (^unlessStopped)(void (^)(JSValue *)) = ^id(void (^outcome)(JSValue *)) {
    return ^(JSValue *v) {
      if (!self.cancelRequested) {
        outcome(v);
      }
    };
  };
  [promise invokeMethod:@"then" withArguments:@[ unlessStopped(ok), unlessStopped(failed) ]];
}

- (NSString *)describeError:(JSValue *)e {
  return [[gInternal invokeMethod:@"formatError" withArguments:@[ e ]] toString];
}

- (void)start {
  JSContext *ctx = SRContext();
  SRPreloadAccessibility();   // most scripts look at the screen
  if (!ctx) {
    _emit(SR_SCRIPT_EXCEPTION, @"Scripts can't run in this app: JavaScriptCore or SkyRoom's script library didn't load (see the app's stderr)");
    return;
  }
  _state = [gInternal invokeMethod:@"newRun" withArguments:@[]];
  if (self.cancelRequested) {
    return;   // endCancelled is on its way
  }
  [self perform:^{
    [self runIn:ctx];
  }];
}

- (void)runIn:(JSContext *)ctx {
  JSValue *internal = gInternal;
  JSValue *console = [SRJSValueClass() valueWithNewObjectInContext:ctx];
  void (^log)(void) = ^{
    NSMutableArray *parts = [NSMutableArray array];
    for (JSValue *v in SRCurrentArguments()) {
      [parts addObject:[[internal invokeMethod:@"formatValue" withArguments:@[ v ]] toString]];
    }
    NSString *line = [parts componentsJoinedByString:@" "];
    if (self->_ended) {
      LOG("console (after its script finished): %s", line.UTF8String);
    } else {
      [self printed:line];
      self->_emit(SR_SCRIPT_LOG, line);
    }
  };
  console[@"log"] = log;
  console[@"error"] = log;
  console[@"warn"] = log;
  console[@"info"] = log;

  // The script is the body of an async function: as `return (<script>)` when it is an expression (its value is the
  // result), else as statements, of which a last one that only takes a snapshot is returned too. Compiling only defines
  // the function, so trying them has no side effects. The wrapper starts on the script's first line, so line numbers in
  // errors are the script's; columns on line 1 are corrected by the wrapper's length.
  NSURL *url = [NSURL URLWithString:@"script.js"];
  NSString *statements = @"(async function (console) { ", *expression = [statements stringByAppendingString:@"return ("];
  NSString *returning = [_source stringByReplacingOccurrencesOfString:@"((?:^|[;}\n])\\s*)((await\\s+)?(app|page|springboard|web)\\.snapshot\\([^()]*\\)[;\\s]*)$"
                                                           withString:@"$1return $2" options:NSRegularExpressionSearch range:NSMakeRange(0, _source.length)];
  NSString *head = nil;
  JSValue *fn = nil;
  for (NSArray *form in @[ @[ expression, _source, @")" ], @[ statements, returning, @"" ], @[ statements, _source, @"" ] ]) {
    gLastException = nil;
    head = form[0];
    fn = [ctx evaluateScript:[NSString stringWithFormat:@"%@%@\n%@ })", head, form[1], form[2]] withSourceURL:url];
    if (!gLastException) {
      break;
    }
  }
  _state[@"prefix"] = @(head.length);
  if (gLastException) {   // a syntax error (an async function never throws when called)
    [self end:SR_SCRIPT_EXCEPTION text:[self describeError:gLastException]];
    return;
  }
  JSValue *p = [fn callWithArguments:@[ console ]];
  if (self.cancelRequested) {
    return;
  }
  [self when:p then:^(JSValue *v) {
    NSString *format = self->_flags & SR_SCRIPT_FLAG_JSON ? @"formatJSON" : @"formatValue";
    [self settleCallsThen:SR_SCRIPT_RESULT text:[[internal invokeMethod:format withArguments:@[ v ]] toString]];
  } else:^(JSValue *e) {
    [self settleCallsThen:SR_SCRIPT_EXCEPTION text:[self describeError:e]];
  }];
}

// The script has ended; the calls it didn't await may not have.
- (void)settleCallsThen:(uint32_t)kind text:(NSString *)text {
  JSValue *p = [gInternal invokeMethod:@"looseCalls" withArguments:@[ @(kind == SR_SCRIPT_RESULT) ]];
  [self when:p then:^(JSValue *loose) {
    for (NSString *warning in [loose[@"warnings"] toArray]) {
      self->_emit(SR_SCRIPT_WARNING, warning);
    }
    if ([loose[@"error"] isUndefined]) {
      [self end:kind text:text];
    } else {
      [self end:SR_SCRIPT_EXCEPTION text:[self describeError:loose[@"error"]]];
    }
  } else:^(JSValue *e) {
    [self end:kind text:text];
  }];
}

// Main thread: drops what the script still waits for, so none of it runs again.
- (void)endCancelled {
  if (_cancelled) {
    return;
  }
  NSString *text = _cancelReason;
  if (_state) {
    [gInternal[@"network"] invokeMethod:@"cancelled" withArguments:@[ _state ]];
  }
  if (_state && text) {
    gInternal[@"run"] = _state;
    NSString *doing = [[gInternal invokeMethod:@"pendingCall" withArguments:@[]] toString];
    gInternal[@"run"] = gScript ? gScript->_state : nil;
    if (!doing.length && gScript && gScript != self) {
      doing = @"another script, which is in a call that hasn't returned";
    }
    if (doing.length) {
      text = [text stringByAppendingFormat:@"\n    waiting for %@", doing];
    }
  }
  _cancelled = YES;
  if (text) {
    _emit(SR_SCRIPT_CANCELLING, @"");
  }
  if (_held.count) {
    SRCancelTouches();
  }
  if (!_ended) {
    [self end:SR_SCRIPT_EXCEPTION text:text ?: @"cancelled"];
  }
}

// With --json the screen has a field of its own, whatever the script prints.
- (void)printed:(NSString *)text {
  if (!(_flags & SR_SCRIPT_FLAG_JSON)) {
    JSValue *snapshot = [gInternal invokeMethod:@"printedSnapshot" withArguments:@[ text ]];
    _printed = snapshot.isObject ? snapshot : _printed;
  }
}

- (void)tellTroubles {
  if ((_flags & SR_SCRIPT_FLAG_TROUBLES) && !(_cancelled && !_cancelReason)) {
    for (NSString *line in SRLogTakeTroubles()) {
      _emit(SR_SCRIPT_WARNING, line);
    }
  }
}

// The script's outcome, after what the screen looks like once the UI has settled if that was asked for. The snapshot is
// a script of its own: this one may have been cancelled.
- (void)end:(uint32_t)kind text:(NSString *)text {
  _ended = SRNowMS();
  [SRScript runLaterIfStuck];
  [self printed:text];
  void (^emit)(uint32_t, NSString *) = _emit;
  JSValue *printed = _printed;
  if (!(_flags & SR_SCRIPT_FLAG_SNAPSHOT) || (_cancelled && !_cancelReason)) {
    [self tellTroubles];
    emit(kind, text);
    return;
  }
  SRScript *look = [[SRScript alloc] initWithSource:@"" flags:0 emit:^(uint32_t k, NSString *t) {}];
  look->_state = [gInternal invokeMethod:@"newRun" withArguments:@[]];
  look->_ended = SRNowMS();
  look->_looks = YES;
  SRRunOnMain(0, ^{
    [look perform:^{
      [look when:[gInternal invokeMethod:@"afterScript" withArguments:printed ? @[ printed ] : @[]] then:^(JSValue *snapshot) {
        if (snapshot.isString) {
          emit(SR_SCRIPT_SNAPSHOT, [snapshot toString]);
        }
        [self tellTroubles];
        emit(kind, text);
      } else:^(JSValue *e) {
        emit(SR_SCRIPT_SNAPSHOT, [NSString stringWithFormat:@"(no snapshot: %@)", [e toString]]);
        [self tellTroubles];
        emit(kind, text);
      }];
    }];
  });
}
@end
