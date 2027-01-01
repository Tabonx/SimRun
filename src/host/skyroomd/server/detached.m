// detached.m — the requests that take a while, and whose client may give up or go away meanwhile: `run --detach`,
// `relaunch` and `eval`; and what is left of an app once it has exited: its log, and why (server.h, skyroomd_proto.h).
#import "server.h"
#import "closed/closed.h"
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

NSString *SRString(NSDictionary *d, NSString *key) {
  id v = d[key];
  return [v isKindOfClass:NSString.class] && [v length] ? v : nil;
}
double SRSeconds(NSDictionary *d, NSString *key, double otherwise) {
  id v = d[key];
  return [v isKindOfClass:NSNumber.class] ? MAX([v doubleValue], 0) : otherwise;
}

@implementation SRClient {
  int _sock;
  int _stdio[3];                // the client's, until a run has it; -1: none
  dispatch_queue_t _queue;      // writes, off the main thread: the client may read slowly
  dispatch_source_t _hangup;
  BOOL _finished;               // on _queue
  void (^_reply)(NSDictionary *);
}
- (instancetype)initForPerson:(void (^)(NSDictionary *))reply {
  if ((self = [super init])) {
    _sock = _stdio[0] = _stdio[1] = _stdio[2] = -1;
    _queue = dispatch_queue_create("com.tabonx.skyroom.client", DISPATCH_QUEUE_SERIAL);
    _reply = [reply copy];
  }
  return self;
}
- (BOOL)isPerson {
  return _reply != nil;
}
- (instancetype)initWithSocket:(int)sock stdio:(const int[3])fds {
  if ((self = [super init])) {
    _sock = sock;
    memcpy(_stdio, fds, sizeof _stdio);
    _queue = dispatch_queue_create("com.tabonx.skyroom.client", DISPATCH_QUEUE_SERIAL);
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
- (void)dealloc {
  for (int i = 0; i < 3; i++) {
    if (_stdio[i] >= 0) {
      close(_stdio[i]);
    }
  }
}
- (BOOL)giveStdioTo:(SRRequest *)r {
  if (_stdio[0] < 0 || _stdio[1] < 0 || _stdio[2] < 0) {
    return NO;
  }
  r.fd0 = _stdio[0];
  r.fd1 = _stdio[1];
  r.fd2 = _stdio[2];
  _stdio[0] = _stdio[1] = _stdio[2] = -1;
  return YES;
}
- (void)send:(NSDictionary *)message {
  dispatch_async(_queue, ^{
    if (!self->_finished && !self->_reply) {
      skyroomd_send(self->_sock, (__bridge CFDictionaryRef)message, NULL, 0);
    }
  });
}
- (void)finish:(NSDictionary *)last {
  NSMutableDictionary *message = [last mutableCopy];
  [message addEntriesFromDictionary:self.subject ?: @{}];
  dispatch_async(_queue, ^{
    if (self->_finished) {
      return;
    }
    if (message && !self->_reply) {
      skyroomd_send(self->_sock, (__bridge CFDictionaryRef)message, NULL, 0);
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

// Where an app's output goes: next to SkyRoom's own log, by the app's name and profile, in a file no running app has.
static NSString *NewLogPath(SRRequest *r, NSArray<SRRequest *> *running) {
  char own[1024];
  skyroomd_log_path(own, sizeof own);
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

// Why SkyRoom's own code in the app ended it: the last line of its log. nil: the app ended by itself.
static NSString *LastWords(NSString *log) {
  NSData *d = log ? [NSData dataWithContentsOfFile:log options:NSDataReadingMappedAlways error:nil] : nil;
  NSUInteger most = MIN(d.length, 4096);
  NSString *end = [[NSString alloc] initWithData:[d subdataWithRange:NSMakeRange(d.length - most, most)] encoding:NSISOLatin1StringEncoding];
  NSString *last = [[end stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsSeparatedByString:@"\n"].lastObject;
  return [last hasPrefix:@SR_LAST_WORDS] ? [last substringFromIndex:strlen(SR_LAST_WORDS)] : nil;
}

@implementation SRServer (Detached)

- (NSString *)openLogOf:(SRRequest *)r {
  r.logPath = NewLogPath(r, _runs.unfinished);
  int log = open(r.logPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND | O_CLOEXEC, 0644);
  if (log < 0) {
    return [NSString stringWithFormat:@"Can't write %@: %s", r.logPath, strerror(errno)];
  }
  for (SRRequest *old in _runs.ended) {
    if ([old.logPath isEqual:r.logPath]) {
      old.logPath = nil;
      old.logReplaced = YES;
    }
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

- (void)tell:(SRClient *)client goneApp:(SRRequest *)r when:(NSString *)when {
  [self tell:client goneApp:r when:when sent:nil];
}
// Answers that `r`'s app has gone, once it is known why. `sent`: what a script had done in it.
- (void)tell:(SRClient *)client goneApp:(SRRequest *)r when:(NSString *)when sent:(NSDictionary *)sent {
  __block BOOL told = NO;
  void (^tell)(void) = ^{
    if (told) {
      return;
    }
    told = YES;
    NSString *why = r.exitStatus ? LastWords(r.logPath) : nil;
    if (why) {
      NSMutableDictionary *reply = [SRError(@"launch_failed", @"%@ can't start: %@", r.title, why) mutableCopy];
      reply[@"lacks"] = [self lacksOf:r];
      [client finish:reply];
      return;
    }
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    if (r.exitStatus) {
      [d addEntriesFromDictionary:[self describeExit:r]];
    }
    d[@"launchID"] = r.launchID;
    d[@"lacks"] = [self lacksOf:r];
    d[@"sent"] = sent;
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
    NSString *why = [NSString stringWithFormat:@"process %d, which it ran for, has ended", pid];
    if (r.running) {
      r.endedBecause = r.endedBecause ?: why;
      LOG(@"quitting %@ (pid %d): %@", r.title, r.pid, r.endedBecause);
    }
    [self->_runs giveUp:r because:why];
  });
  dispatch_resume(ended);
  [r afterExit:^{
    dispatch_source_cancel(ended);
  }];
}

static NSDictionary *CouldNotLaunch(SRRequest *r, NSString *why) {
  NSMutableDictionary *reply = [SRError(r.refusedWith ?: @"launch_failed", @"%@", why) mutableCopy];
  reply[@"shown"] = r.showsProblem ? @YES : nil;
  return reply;
}

- (void)runDetached:(NSDictionary *)d client:(SRClient *)client replacing:(SRRequest *)before {
  CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
  double timeout = SRSeconds(d, @"timeout", 60);
  SRRequest *r = [SRRequest new];
  r.replaces = before;
  NSString *err = [self prepareClientRun:r request:d];
  if (err) {
    [self couldNotStart:r because:err];
    [client finish:CouldNotLaunch(r, err)];
    return;
  }
  [r askedFor];
  client.subject = before ? @{ @"launchID": r.launchID, @"replaced": before.launchID } : @{ @"launchID": r.launchID };
  SRClaim *other = [self prepare:r];
  if (other) {
    NSDictionary *error = [self alreadyRunning:other besides:r];
    [self couldNotStart:r because:error[@"error"]];
    [client finish:error];
    return;
  }

  __block SRScriptRun *wait = nil;
  client.onGone = ^{
    r.onMove = nil;
    [wait cancel:nil];
    if (!SRIsAskedByOwn(d)) {   // a person's click isn't taken back when the interface quits
      [self->_runs giveUp:r because:@"Its skyroom went away"];
    }
  };
  r.onMove = ^(SRRequest *moved) {
    if (moved.state == SRRunRefused) {
      [client finish:CouldNotLaunch(moved, moved.problem)];
    } else if (moved.state == SRRunEnded) {
      [self tell:client goneApp:moved when:@"before it was usable"];
    } else if (moved.state == SRRunUsable) {
      wait = [self waitFor:d in:moved seconds:MAX(timeout - (CFAbsoluteTimeGetCurrent() - start), 1) then:^(NSDictionary *reply) {
        wait = nil;
        [client finish:reply];
      } gone:^{
        wait = nil;
        [self tell:client goneApp:moved when:@"while waiting for its UI"];
      }];
    }
  };
  After(timeout, ^{
    if (!r.onMove) {   // answered, or nobody waits any more
      return;
    }
    r.onMove = nil;
    NSMutableDictionary *reply = [SRError(@"timeout", @"%@ hasn't %@ within %g s, so it was quit", r.title, r.mac ? @"finished launching" : @"drawn anything", timeout) mutableCopy];
    reply[@"log"] = r.logPath;
    reply[@"lacks"] = [self lacksOf:r];
    [self->_runs giveUp:r because:@"It took too long to start"];
    if (!r.running) {
      [client finish:reply];
      return;
    }
    [r afterExit:^{   // then it can be run again
      [client finish:reply];
    }];
  });
}
- (NSDictionary *)alreadyRunning:(SRClaim *)taken besides:(SRRequest *)r {
  SRRequest *other = taken.run;
  if (!other.running) {
    return SRError(@"already_running", @"%@. Another profile (-p) runs a second copy", [self whyNot:r besides:taken]);
  }
  NSString *from = [other.appPath isEqualToString:r.appPath] ? @"" : [@", from " stringByAppendingString:other.appPath ?: other.argv.firstObject];
  return SRError(@"already_running", @"%@ is already running in profile %@ (pid %d%@). `skyroom relaunch %d` starts that one again as it was, "
                                      "`skyroom quit %d` lets it run with other options and arguments; another profile (-p) runs a second copy", r.title, r.profile ?: @"default", other.pid, from, other.pid, other.pid);
}
// Has an app that is usable do what it is launched for (`launch`), then waits for `waitFor` to be on screen. It is there to look
// at, whatever becomes of that. nil: there is nothing to wait for, or it can't, and `done` has been called.
- (SRScriptRun *)waitFor:(NSDictionary *)d in:(SRRequest *)r seconds:(double)left then:(void (^)(NSDictionary *reply))done gone:(dispatch_block_t)gone {
  NSString *waitFor = SRString(d, @"waitFor"), *launch = d[@"launch"] ? @"await system.perform('launched');" : nil;
  NSMutableDictionary *app = [[self describeInstance:r] mutableCopy];
  void (^succeed)(void) = ^{
    app[@"seconds"] = @(round(-r.started.timeIntervalSinceNow * 1000) / 1000);
    done(app);
  };
  void (^fail)(NSString *, NSString *) = ^(NSString *code, NSString *why) {
    [app addEntriesFromDictionary:SRError(code, @"%@ is running (pid %d), but %@", r.title, r.pid, why)];
    done(app);
  };
  if (!waitFor && !launch) {
    succeed();
    return nil;
  }
  NSString *script = [NSString stringWithFormat:@"%@ %@", launch ?: @"",
                                                waitFor ? [NSString stringWithFormat:@"await (%@).first().waitFor({ timeout: %.0f })", waitFor, left * 1000] : @""];
  SRScriptRun *run = [r.session runScript:script flags:0 output:^(NSString *key, NSString *text) {
    if ([key isEqual:@"log"] || [key isEqual:@"warning"]) {
      return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      if ([key isEqual:@"result"]) {
        succeed();
      } else if ([key isEqual:@"gone"]) {
        gone();
      } else {
        fail([text containsString:@"timed out"] ? @"timeout" : @"script_failed", [text componentsSeparatedByString:@"\n"].firstObject);
      }
    });
  }];
  if (!run) {
    fail(@"script_failed", @"can't take scripts to wait for its UI");
    return nil;
  }
  __weak SRScriptRun *late = run;
  After(left + 15, ^{   // the wait's own clock starts once the accessibility support has loaded
    [late cancel:[NSString stringWithFormat:@"timed out after %g s", SRSeconds(d, @"timeout", 60)]];
  });
  return run;
}

- (void)relaunchRequest:(NSDictionary *)d client:(SRClient *)client {
  NSDictionary *err = nil;
  SRRequest *ended = nil, *r = [self instanceToLookAt:SRString(d, @"instance") profile:SRString(d, @"profile") ended:&ended error:&err] ?: ended;
  if (!r) {
    [client finish:err];
    return;
  }
  [r askedFor];
  NSMutableDictionary *again = [[self requestAsLaunched:r] mutableCopy];
  again[@"caller"] = SRString(d, @"owner") ?: @"";
  again[@"waitFor"] = d[@"waitFor"];
  again[@"timeout"] = d[@"timeout"];
  again[@"launch"] = d[@"launch"];
  [self runDetached:again client:client replacing:r];
}

// ---------------------------------------------------------------- logs
- (void)logsRequest:(NSDictionary *)d client:(SRClient *)client {
  NSDictionary *err = nil;
  SRRequest *ended = nil, *r = [self instanceToLookAt:SRString(d, @"instance") profile:SRString(d, @"profile") ended:&ended error:&err] ?: ended;
  if (!r) {
    [client finish:err];
    return;
  }
  [r askedFor];
  void (^answer)(void) = ^{
    NSMutableDictionary *reply = [[self describeInstance:r] mutableCopy];
    [reply addEntriesFromDictionary:ended ? [self describeExit:ended] : @{}];
    if (r.logReplaced) {
      [reply addEntriesFromDictionary:SRError(@"no_log", @"The log of %@ (pid %d) is gone, a newer run has taken its place. This one %@", r.title, r.pid, reply[@"exit"][@"reason"])];
    } else if (!r.logPath) {
      [reply addEntriesFromDictionary:SRError(@"no_log", @"%@'s output goes to the terminal that ran it; `skyroom run --detach` keeps it in a log", r.title)];
    }
    [client finish:reply];
  };
  if (r.crash) {
    [r.crash whenExplained:answer];
  } else {
    answer();
  }
}

// ---------------------------------------------------------------- eval
// What a script asks for. The path of app.screenshot() comes from the app, so it can name nothing but a picture.
static void AnswerScript(NSString *json, NSString *cwd, SRSession *session, SRScriptRun *run) {
  NSDictionary *ask = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  if (![ask isKindOfClass:NSDictionary.class] || ![ask[@"id"] isKindOfClass:NSNumber.class]) {
    return;
  }
  if (ask[@"texts"]) {
    SRTextsOn(session, ^(NSArray<NSDictionary *> *texts, NSString *why) {
      [run answer:ask[@"id"] with:texts ? @{ @"texts": texts } : @{ @"error": why }];
    });
    return;
  }
  NSString *path = SRString(ask, @"path");
  path = path.absolutePath || !cwd ? path : [cwd stringByAppendingPathComponent:path];
  path = path.stringByStandardizingPath;
  if (![path.pathExtension.lowercaseString isEqual:@"png"]) {
    [run answer:ask[@"id"] with:@{ @"error": @"the path has to end in .png" }];
    return;
  }
  NSString *closed = SRProblemWithPaths(@[ path ]);
  if (closed) {
    [run answer:ask[@"id"] with:@{ @"error": closed }];
    return;
  }
  NSString *clip = SRString(ask, @"clip");
  [session takeScreenshot:@"public.png" scale:SRSeconds(ask, @"scale", 0) clip:clip ? NSRectFromString(clip) : CGRectNull then:^(NSData *png, double scale, NSString *why) {
    NSError *e = nil;
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    BOOL saved = [png writeToFile:path options:NSDataWritingAtomic error:&e];
    [run answer:ask[@"id"] with:saved ? @{ @"path": path } : @{ @"error": e.localizedDescription ?: why }];
  }];
}

- (void)evalRequest:(NSDictionary *)d client:(SRClient *)client {
  SRRequest *r = [self instanceFor:d client:client];
  if (!r) {
    return;
  }
  NSString *closed = SRProblemWithPaths(@[ SRString(d, @"video") ?: @"", SRString(d, @"sheet") ?: @"" ]);
  if (closed) {
    [client finish:SRError(@"failed", @"%@", closed)];
    return;
  }
  NSString *source = d[@"source"];
  double timeout = SRSeconds(d, @"timeout", 60);
  uint32_t flags = ([d[@"snapshot"] isEqual:@YES] ? SR_SCRIPT_FLAG_SNAPSHOT : 0) | ([d[@"json"] isEqual:@YES] ? SR_SCRIPT_FLAG_JSON : 0) |
                   ([d[@"troubles"] isEqual:@YES] ? SR_SCRIPT_FLAG_TROUBLES : 0);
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
      [client finish:SRError(@"timeout", @"%@ is still launching after %g s%@", r.title, timeout, r.mac ? @"" : @" (it hasn't drawn anything yet)")];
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
    SRRecorder *film = recorder;
    run = [r.session runScript:source flags:flags | (film ? SR_SCRIPT_FLAG_FILMED : 0) output:^(NSString *key, NSString *text) {
      if ([key isEqual:@"pointer"]) {
        [film pointer:text];
        return;
      }
      if ([@[ @"log", @"warning", @"snapshot" ] containsObject:key]) {
        [client send:@{ key: text }];
        return;
      }
      if ([key isEqual:@"ask"]) {
        dispatch_async(dispatch_get_main_queue(), ^{
          AnswerScript(text, SRString(d, @"cwd"), r.session, run);
        });
        return;
      }
      dispatch_async(dispatch_get_main_queue(), ^{
        over = YES;
        NSDictionary *sent = run.sent;
        void (^fail)(NSDictionary *) = ^(NSDictionary *error) {
          NSMutableDictionary *reply = [error mutableCopy];
          reply[@"sent"] = sent;
          finish(reply);
        };
        run = nil;
        if ([key isEqual:@"gone"]) {
          [recorder stop:^(NSDictionary *recording) {}];
          [weakSelf tell:client goneApp:r when:@"before the script finished" sent:sent];
        } else if ([key isEqual:@"stuck"]) {
          fail(SRError(@"timeout", @"%@, and can't be stopped: %@ hangs, its main thread is busy with something else. If it stays "
                                            "so, quit the app", text, r.title));
        } else if (timedOut && [key isEqual:@"exception"]) {
          fail(@{ key: text, @"code": @"timeout" });
        } else if ([key isEqual:@"exception"]) {
          fail(@{ key: text, @"code": @"script_failed" });
        } else {
          finish(@{ key: text });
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
