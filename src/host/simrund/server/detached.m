// detached.m — the requests that take a while, and whose client may give up or go away meanwhile: `run --detach`,
// `relaunch` and `eval`; and what is left of an app once it has exited: its log, and why (server.h, simrund_proto.h).
#import "server.h"
#import "session/recorder.h"
#import "session/scriptrun.h"
#include "protocol.h"

NSDictionary *SRError(NSString *code, NSString *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
  va_end(ap);
  return @{ @"error": s, @"code": code };
}

@implementation SRClient {
  int _sock;
  dispatch_queue_t _queue;      // writes, off the main thread: the client may read slowly
  dispatch_source_t _hangup;
  BOOL _finished;               // on _queue
  void (^_reply)(NSDictionary *);
}
- (instancetype)initForPerson:(void (^)(NSDictionary *))reply {
  if ((self = [super init])) {
    _sock = -1;
    _queue = dispatch_queue_create("dev.simrun.client", DISPATCH_QUEUE_SERIAL);
    _reply = [reply copy];
  }
  return self;
}
- (BOOL)isPerson {
  return _reply != nil;
}
- (instancetype)initWithSocket:(int)sock {
  if ((self = [super init])) {
    _sock = sock;
    _queue = dispatch_queue_create("dev.simrun.client", DISPATCH_QUEUE_SERIAL);
    _hangup = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, sock, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_hangup, ^{   // keeps us until the answer has been sent
      char b;
      if (recv(sock, &b, 1, MSG_PEEK | MSG_DONTWAIT) != 0) {
        return;
      }
      __block BOOL answered;
      dispatch_sync(self->_queue, ^{
        answered = self->_finished;
      });
      dispatch_block_t gone = answered ? nil : self.onGone;
      [self finish:nil];
      if (gone) {
        gone();
      }
    });
    dispatch_source_set_cancel_handler(_hangup, ^{
      close(sock);
    });
    dispatch_resume(_hangup);
  }
  return self;
}
- (void)send:(NSDictionary *)message {
  dispatch_async(_queue, ^{
    if (!self->_finished && !self->_reply) {
      simrund_send(self->_sock, (__bridge CFDictionaryRef)message, NULL, 0);
    }
  });
}
- (void)finish:(NSDictionary *)message {
  dispatch_async(_queue, ^{
    if (self->_finished) {
      return;
    }
    if (message && !self->_reply) {
      simrund_send(self->_sock, (__bridge CFDictionaryRef)message, NULL, 0);
    }
    self->_finished = YES;
    if (self->_hangup) {
      dispatch_source_cancel(self->_hangup);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      self.onGone = nil;
      if (self->_reply) {
        self->_reply(message);
      }
    });
  });
}
- (void)flush {
  dispatch_sync(_queue, ^{});
}
@end

static void After(NSTimeInterval seconds, dispatch_block_t block) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(seconds, 0) * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}

// Where an app's output goes: next to SimRun's own log, by the app's name and profile, in a file no running app has.
static NSString *NewLogPath(SRRequest *r, NSArray<SRRequest *> *running) {
  char own[1024];
  simrund_log_path(own, sizeof own);
  NSString *name = r.profile ? [NSString stringWithFormat:@"%@-%@", r.title, r.profile] : r.title;
  NSMutableCharacterSet *plain = [NSCharacterSet.alphanumericCharacterSet mutableCopy];
  [plain addCharactersInString:@"._-"];
  name = [[name componentsSeparatedByCharactersInSet:plain.invertedSet] componentsJoinedByString:@"-"];
  NSString *dir = [@(own).stringByDeletingLastPathComponent stringByAppendingPathComponent:@"apps"];
  [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  NSSet *taken = [NSSet setWithArray:[running valueForKey:@"logPath"]];
  for (int i = 1;; i++) {
    NSString *path = [dir stringByAppendingPathComponent:i == 1 ? [name stringByAppendingString:@".log"] : [NSString stringWithFormat:@"%@-%d.log", name, i]];
    if (![taken containsObject:path]) {
      return path;
    }
  }
}

// Why SimRun's own code in the app ended it: the last line of its log. nil: the app ended by itself.
static NSString *LastWords(NSString *log) {
  NSData *d = log ? [NSData dataWithContentsOfFile:log options:NSDataReadingMappedAlways error:nil] : nil;
  NSUInteger most = MIN(d.length, 4096);
  NSString *end = [[NSString alloc] initWithData:[d subdataWithRange:NSMakeRange(d.length - most, most)] encoding:NSISOLatin1StringEncoding];
  NSString *last = [[end stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsSeparatedByString:@"\n"].lastObject;
  return [last hasPrefix:@SR_LAST_WORDS] ? [last substringFromIndex:strlen(SR_LAST_WORDS)] : nil;
}

@implementation SRServer (Detached)

- (NSString *)openLogOf:(SRRequest *)r {
  r.logPath = NewLogPath(r, [[_active arrayByAddingObjectsFromArray:_pending] arrayByAddingObjectsFromArray:_preparing]);
  int log = open(r.logPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND | O_CLOEXEC, 0644);
  if (log < 0) {
    return [NSString stringWithFormat:@"Can't write %@: %s", r.logPath, strerror(errno)];
  }
  r.fd0 = open("/dev/null", O_RDONLY | O_CLOEXEC);
  r.fd1 = log;
  r.fd2 = fcntl(log, F_DUPFD_CLOEXEC, 0);
  return nil;
}

// What is known of an app that has exited: { exit: { pid, process, reason, status | signal }, log? }.
- (NSDictionary *)describeExit:(SRRequest *)r {
  NSMutableDictionary *exit = [@{ @"pid": @(r.pid), @"process": r.argv.firstObject.lastPathComponent } mutableCopy];
  int st = r.exitStatus.intValue;
  if (r.wasQuit && WIFEXITED(st) && !WEXITSTATUS(st)) {
    exit[@"status"] = @0;
    exit[@"reason"] = @"was quit";
  } else if (WIFEXITED(st)) {
    exit[@"status"] = @(WEXITSTATUS(st));
    exit[@"reason"] = [NSString stringWithFormat:@"exited with status %d", WEXITSTATUS(st)];
  } else {
    int sig = WTERMSIG(st);
    NSString *name = sig < NSIG ? [@"SIG" stringByAppendingString:@(sys_signame[sig]).uppercaseString] : @(sig).stringValue;
    exit[@"signal"] = name;
    exit[@"reason"] = [NSString stringWithFormat:r.crash ? @"crashed (%@)" : @"was quit (%@)", name];
  }
  if (r.endedBecause) {
    exit[@"reason"] = [@"was ended: " stringByAppendingString:r.endedBecause];
  }
  [exit addEntriesFromDictionary:r.crash.details ?: @{}];
  NSMutableDictionary *d = [@{ @"exit": exit } mutableCopy];
  d[@"log"] = r.logPath;
  return d;
}

// Answers that `r`'s app has gone, once it is known why.
- (void)tell:(SRClient *)client goneApp:(SRRequest *)r when:(NSString *)when {
  __block BOOL told = NO;
  void (^tell)(void) = ^{
    if (told) {
      return;
    }
    told = YES;
    NSString *why = r.exitStatus ? LastWords(r.logPath) : nil;
    if (why) {
      [client finish:SRError(@"launch_failed", @"%@ can't start: %@", r.title, why)];
      return;
    }
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    if (r.exitStatus) {
      [d addEntriesFromDictionary:[self describeExit:r]];
    }
    d[@"launchID"] = r.launchID;
    [d addEntriesFromDictionary:SRError(@"app_exited", @"%@ %@ %@", r.title, d[@"exit"][@"reason"] ?: @"went away", when)];
    [client finish:d];
  };
  [r afterExit:^{
    if (r.crash) {
      [r.crash whenExplained:tell];
    } else {
      tell();
    }
  }];
  After(3, ^{
    if (!r.exitStatus) {
      tell();
    }
  });
}

// ---------------------------------------------------------------- run --detach, relaunch
// Quits `r`'s app when process `pid` ends. One that is gone already is one a relaunch outlives.
- (void)quit:(SRRequest *)r after:(pid_t)pid {
  if (pid <= 0 || (kill(pid, 0) && errno == ESRCH)) {
    return;
  }
  dispatch_source_t ended = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)pid, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
  dispatch_source_set_event_handler(ended, ^{
    dispatch_source_cancel(ended);
    if (!r.exitStatus) {
      r.endedBecause = r.endedBecause ?: [NSString stringWithFormat:@"process %d, which it ran for, has ended", pid];
      LOG(@"quitting %@ (pid %d): %@", r.title, r.pid, r.endedBecause);
      [r giveUp:r.endedBecause];
    }
  });
  dispatch_resume(ended);
  [r afterExit:^{
    dispatch_source_cancel(ended);
  }];
}

// A person's click in the interface isn't taken back when that quits.
static BOOL IsAskedByOwn(NSDictionary *d) {
  return [d[@"caller"] ?: d[@"owner"] isEqual:SR_OWN];
}
static NSDictionary *CouldNotLaunch(SRRequest *r, NSString *why) {
  NSMutableDictionary *reply = [SRError(@"launch_failed", @"%@", why) mutableCopy];
  reply[@"shown"] = r.showsProblem ? @YES : nil;
  return reply;
}

- (void)runDetached:(NSDictionary *)d client:(SRClient *)client after:(SRRequest *)before {
  __block BOOL gone = NO;
  client.onGone = ^{
    gone = YES;
  };
  [before afterExit:^{
    if (gone && !IsAskedByOwn(d)) {
      [before.endedSession closeWindow];
    } else {
      [self runDetached:d client:client replacing:before];
    }
  }];
}

- (void)runDetached:(NSDictionary *)d client:(SRClient *)client {
  NSString *replaced = SRString(d, @"replaces");
  SRRequest *before = nil;
  for (SRRequest *r in replaced ? [_active arrayByAddingObjectsFromArray:_ended] : @[]) {
    before = [r.launchID isEqual:replaced] ? r : before;
  }
  NSMutableDictionary *run = [d mutableCopy];
  run[@"replaces"] = run[@"data"] = nil;   // a relaunch repeats the rest
  if (!before && !d[@"data"]) {
    [self runDetached:run client:client replacing:nil];
    return;
  }
  SRRequest *r = [SRRequest new];
  NSString *name = [d[@"data"] isKindOfClass:NSDictionary.class] ? SRString(d[@"data"], @"state") : nil;
  NSString *problem = [self prepareClientRun:r request:run] ?: [self runtimeProblemFor:r runtime:[SRRuntime runtimeAtRoot:r.runtimeRoot]];
  NSDictionary *state = problem ? nil : name ? SRStateNamed(name, r.identifier) : @{ @"id": r.identifier };
  if (!state) {
    problem = problem ?: [NSString stringWithFormat:@"%@ has no state \"%@\" any more", r.title, name];
    LOG(@"launch failed: %@", problem);
    [client finish:SRError(@"launch_failed", @"%@", problem)];
    return;
  }
  before.session.keepsWindow = YES;
  if (d[@"data"]) {
    [self give:state to:r.profile client:[[SRClient alloc] initForPerson:^(NSDictionary *reply) {
      if (!reply[@"error"]) {
        [self runDetached:run client:client replacing:before];
        return;
      }
      before.session.keepsWindow = NO;   // it goes on
      r.replaces = before;
      [self couldNotStart:r because:reply[@"error"] told:YES];
      [client finish:CouldNotLaunch(r, reply[@"error"])];
    }]];
    return;
  }
  [self runDetached:run client:client after:before];
  [before.session terminate];
}
- (void)runDetached:(NSDictionary *)d client:(SRClient *)client replacing:(SRRequest *)before {
  CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
  double timeout = SRSeconds(d, @"timeout", 60);
  // what it is launched for (`launch`) has to have worked, then `waitFor` has to be on screen
  NSString *waitFor = SRString(d, @"waitFor"), *launch = d[@"launch"] ? @"await system.perform('launched');" : nil;
  SRRequest *r = [SRRequest new];
  r.replaces = before;
  NSString *err = [self prepareClientRun:r request:d];
  if (err) {
    [self couldNotStart:r because:err told:YES];
    [client finish:CouldNotLaunch(r, err)];
    return;
  }
  [r askedFor];

  __block BOOL answered = NO;
  __weak SRServer *weakSelf = self;
  client.onGone = ^{
    answered = YES;
    if (!IsAskedByOwn(d)) {
      [r giveUp:@"Its simrun went away"];
    }
  };
  void (^onLaunch)(NSString *) = ^(NSString *error) {
    if (answered) {
      return;
    }
    if (error) {
      answered = YES;
      [client finish:CouldNotLaunch(r, error)];
      return;
    }
    [r afterExit:^{
      if (!answered) {
        answered = YES;
        [weakSelf tell:client goneApp:r when:@"before it was usable"];
      }
    }];
    [r.session whenUsable:^{
      if (answered) {
        return;
      }
      NSMutableDictionary *app = [[weakSelf describeInstance:r] mutableCopy];
      void (^succeed)(void) = ^{
        app[@"seconds"] = @(round((CFAbsoluteTimeGetCurrent() - start) * 1000) / 1000);
        [client finish:app];
      };
      if (!waitFor && !launch) {
        answered = YES;
        succeed();
        return;
      }
      // from here on the app is there to look at, whatever becomes of the wait
      answered = YES;
      __block SRScriptRun *run = nil;
      double left = MAX(timeout - (CFAbsoluteTimeGetCurrent() - start), 1);
      NSString *script = [NSString stringWithFormat:@"%@ %@", launch ?: @"",
                                                    waitFor ? [NSString stringWithFormat:@"await (%@).first().waitFor({ timeout: %.0f })", waitFor, left * 1000] : @""];
      run = [r.session runScript:script flags:0 output:^(NSString *key, NSString *text) {
        if ([key isEqual:@"log"] || [key isEqual:@"warning"]) {
          return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
          run = nil;
          if ([key isEqual:@"result"]) {
            succeed();
          } else if ([key isEqual:@"gone"]) {
            [weakSelf tell:client goneApp:r when:@"while waiting for its UI"];
          } else {
            NSString *first = [text componentsSeparatedByString:@"\n"].firstObject;
            [app addEntriesFromDictionary:SRError([text containsString:@"timed out"] ? @"timeout" : @"script_failed",
                                                  @"%@ is running (pid %d), but %@", r.title, r.session.pid, first)];
            [client finish:app];
          }
        });
      }];
      if (!run) {
        [app addEntriesFromDictionary:SRError(@"script_failed", @"%@ is running (pid %d), but can't take scripts to wait for its UI", r.title, r.session.pid)];
        [client finish:app];
        return;
      }
      client.onGone = ^{
        [run cancel:nil];
        [r.session terminate];
      };
      After(left + 15, ^{   // the wait's own clock starts once the accessibility support has loaded
        [run cancel:[NSString stringWithFormat:@"timed out after %g s", timeout]];
      });
    }];
  };
  r.onLaunch = onLaunch;
  After(timeout, ^{
    if (answered) {
      return;
    }
    answered = YES;
    NSMutableDictionary *reply = [SRError(@"timeout", @"%@ hasn't drawn anything within %g s, so it was quit", r.title, timeout) mutableCopy];
    reply[@"log"] = r.logPath;
    [r giveUp:@"It took too long to start"];
    if (!r.session) {
      [client finish:reply];
      return;
    }
    [r afterExit:^{   // then it can be run again
      [client finish:reply];
    }];
  });
  [self prepare:r otherwise:^(SRRequest *other) {
    answered = YES;
    NSString *profile = r.profile ?: @"default";
    void (^fail)(NSDictionary *) = ^(NSDictionary *error) {
      [self couldNotStart:r because:error[@"error"] told:YES];
      [client finish:error];
    };
    if (other.pid <= 0) {
      fail(SRError(@"already_running", @"%@ is already being launched in profile %@. Another profile (-p) runs a second copy", r.title, profile));
      return;
    }
    NSString *from = [other.appPath isEqualToString:r.appPath] ? @"" : [@", from " stringByAppendingString:other.appPath ?: other.argv.firstObject];
    fail(SRError(@"already_running", @"%@ is already running in profile %@ (pid %d%@). `simrun relaunch %d` starts that one again as it was, "
                                      "`simrun quit %d` lets it run with other options and arguments; another profile (-p) runs a second copy", r.title, profile, other.pid, from, other.pid, other.pid));
  }];
}

- (void)relaunch:(NSDictionary *)d client:(SRClient *)client {
  NSDictionary *err = nil;
  SRRequest *r = [self instanceMatching:SRString(d, @"instance") profile:SRString(d, @"profile") error:&err]
      ?: [self endedInstanceMatching:SRString(d, @"instance") profile:SRString(d, @"profile")];
  if (!r) {
    [client finish:err];
    return;
  }
  NSMutableDictionary *again = [[self requestAsLaunched:r] mutableCopy];
  again[@"caller"] = d[@"owner"] ? SRString(d, @"owner") ?: @"" : nil;   // an older simrun doesn't say who asks
  again[@"waitFor"] = d[@"waitFor"];
  again[@"timeout"] = d[@"timeout"];
  again[@"launch"] = d[@"launch"];
  r.session.keepsWindow = YES;
  [self runDetached:again client:client after:r];
  [r.session terminate];
}

// ---------------------------------------------------------------- logs
- (SRRequest *)endedInstanceMatching:(NSString *)spec profile:(NSString *)profile {
  for (SRRequest *r in _ended.reverseObjectEnumerator) {
    if ([self instanceMatching:spec profile:profile among:@[ r ] error:nil]) {
      return r;
    }
  }
  return nil;
}

- (NSDictionary *)logsRequest:(NSDictionary *)d {
  NSDictionary *err = nil;
  SRRequest *r = [self instanceMatching:SRString(d, @"instance") profile:SRString(d, @"profile") error:&err];
  NSMutableDictionary *reply = [NSMutableDictionary dictionary];
  if (!r) {
    r = [self endedInstanceMatching:SRString(d, @"instance") profile:SRString(d, @"profile")];
    if (!r) {
      return err;
    }
    [reply addEntriesFromDictionary:[self describeExit:r]];
  }
  [reply addEntriesFromDictionary:[self describeInstance:r]];
  if (!reply[@"log"]) {
    return SRError(@"no_log", @"%@'s output goes to the terminal that ran it; `simrun run --detach` keeps it in a log", r.title);
  }
  return reply;
}

// ---------------------------------------------------------------- eval
// app.screenshot() in a script. The path comes from the app, so it can name nothing but a picture.
static void SaveScreenshot(NSString *json, NSString *cwd, SRSession *session, SRScriptRun *run) {
  NSDictionary *ask = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  if (![ask isKindOfClass:NSDictionary.class] || ![ask[@"id"] isKindOfClass:NSNumber.class]) {
    return;
  }
  NSString *path = SRString(ask, @"path");
  path = path.absolutePath || !cwd ? path : [cwd stringByAppendingPathComponent:path];
  path = path.stringByStandardizingPath;
  if (![path.pathExtension.lowercaseString isEqual:@"png"]) {
    [run answerScreenshot:ask[@"id"] path:nil error:@"the path has to end in .png"];
    return;
  }
  [session takeScreenshot:@"public.png" scale:session.screenScale ?: 1 then:^(NSData *png) {
    NSError *e = nil;
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    BOOL saved = [png writeToFile:path options:NSDataWritingAtomic error:&e];
    [run answerScreenshot:ask[@"id"] path:path error:saved ? nil : e.localizedDescription ?: @"the app hasn't shown anything yet"];
  }];
}

- (void)evalRequest:(NSDictionary *)d client:(SRClient *)client {
  NSDictionary *err = nil;
  SRRequest *r = [self instanceFor:d client:client error:&err];
  NSString *source = [d[@"source"] isKindOfClass:NSString.class] ? d[@"source"] : nil;
  if (!r || !source) {
    [client finish:r ? SRError(@"usage", @"No script") : err];
    return;
  }
  double timeout = SRSeconds(d, @"timeout", 60);
  uint32_t flags = ([d[@"snapshot"] isEqual:@YES] ? SR_SCRIPT_FLAG_SNAPSHOT : 0) | ([d[@"json"] isEqual:@YES] ? SR_SCRIPT_FLAG_JSON : 0);
  __block SRScriptRun *run = nil;
  __block BOOL over = NO, timedOut = NO;
  __block SRRecorder *recorder = nil;
  __weak SRServer *weakSelf = self;
  void (^finish)(NSDictionary *) = ^(NSDictionary *reply) {   // with the film, once it is written
    if (!recorder) {
      [client finish:reply];
      return;
    }
    [recorder stop:^(NSDictionary *recording) {
      NSMutableDictionary *all = [reply mutableCopy];
      all[@"recording"] = recording;
      [client finish:all];
    }];
    recorder = nil;
  };
  client.onGone = ^{
    over = YES;
    [run cancel:nil];
    finish(@{});
  };
  if (timeout > 0) {
    After(timeout, ^{
      if (over) {
        return;
      }
      timedOut = YES;
      if (run) {
        [run cancel:[NSString stringWithFormat:@"The script timed out after %g s", timeout]];
        return;
      }
      over = YES;
      [client finish:SRError(@"timeout", @"%@ is still launching after %g s (it hasn't drawn anything yet)", r.title, timeout)];
    });
  }
  if (!r.session.usable) {
    [r afterExit:^{   // while the script waits for it to launch; a running script says so itself
      if (!over && !run) {
        over = YES;
        [weakSelf tell:client goneApp:r when:@"before it was usable"];
      }
    }];
  }
  [r.session whenUsable:^{
    if (over) {
      return;
    }
    NSString *video = SRString(d, @"video"), *sheet = SRString(d, @"sheet"), *problem = nil;
    if (video || sheet) {
      recorder = [[SRRecorder alloc] initWithSession:r.session video:video sheet:sheet error:&problem];
      if (!recorder) {
        over = YES;
        [client finish:SRError(@"failed", @"%@", problem)];
        return;
      }
    }
    run = [r.session runScript:source flags:flags output:^(NSString *key, NSString *text) {
      if ([@[ @"log", @"warning", @"snapshot" ] containsObject:key]) {
        [client send:@{ key: text }];
        return;
      }
      if ([key isEqual:@"screenshot"]) {
        dispatch_async(dispatch_get_main_queue(), ^{
          SaveScreenshot(text, SRString(d, @"cwd"), r.session, run);
        });
        return;
      }
      dispatch_async(dispatch_get_main_queue(), ^{
        over = YES;
        run = nil;
        if ([key isEqual:@"gone"]) {
          [recorder stop:^(NSDictionary *recording) {}];
          [weakSelf tell:client goneApp:r when:@"before the script finished"];
        } else if ([key isEqual:@"stuck"]) {
          finish(SRError(@"timeout", @"%@, and can't be stopped: %@'s main thread is busy with something else. If it stays so, "
                                              "quit the app", text, r.title));
        } else if (timedOut && [key isEqual:@"exception"]) {
          finish(@{ key: text, @"code": @"timeout" });
        } else {
          finish([key isEqual:@"exception"] ? @{ key: text, @"code": @"script_failed" } : @{ key: text });
        }
      });
    }];
    if (!run && r.session.takesScripts) {   // killed a moment ago
      over = YES;
      [recorder stop:^(NSDictionary *recording) {}];
      [weakSelf tell:client goneApp:r when:@"before the script started"];
    } else if (!run) {
      over = YES;
      finish(SRError(@"script_failed", @"%@ can't run scripts (launched with SCRIPT_DISABLE)", r.title));
    }
  }];
}
@end
