// Xcode's build service and what it is told. The two sides send each other a channel (64 bits), a length (32 bits) and
// that many bytes of msgpack: a name and the message (SWBProtocol in github.com/swiftlang/swift-build).
#import "build.h"
#include <spawn.h>
#include <sys/socket.h>
#include <sys/stat.h>

NSString *const SRRecorderName = @"SWBBuildService";
enum { IDLE = 10 * 60 };   // seconds the service is kept without a build

// ---------------------------------------------------------------- frames
static BOOL ReadAll(int fd, void *into, size_t length) {
  for (size_t done = 0; done < length;) {
    ssize_t n = read(fd, (char *)into + done, length - done);
    if (n <= 0 && errno != EINTR) {
      return NO;
    }
    done += MAX(n, 0);
  }
  return YES;
}

static BOOL WriteAll(int fd, const void *from, size_t length) {
  for (size_t done = 0; done < length;) {
    ssize_t n = write(fd, (const char *)from + done, length - done);
    if (n < 0 && errno != EINTR) {
      return NO;
    }
    done += MAX(n, 0);
  }
  return YES;
}

static NSData *ReadFrame(int fd, uint64_t *channel) {
  uint32_t length;
  if (!ReadAll(fd, channel, sizeof *channel) || !ReadAll(fd, &length, sizeof length)) {
    return nil;
  }
  NSMutableData *data = [NSMutableData dataWithLength:length];
  return ReadAll(fd, data.mutableBytes, length) ? data : nil;
}

static BOOL WriteFrame(int fd, uint64_t channel, NSData *payload) {
  uint32_t length = (uint32_t)payload.length;
  NSMutableData *frame = [NSMutableData dataWithBytes:&channel length:sizeof channel];
  [frame appendBytes:&length length:sizeof length];
  [frame appendData:payload];
  return WriteAll(fd, frame.bytes, frame.length);
}

// ---------------------------------------------------------------- msgpack
static uint64_t Number(const uint8_t **p, const uint8_t *end, int bytes) {
  uint64_t value = 0;
  for (; bytes && *p < end; bytes--) {
    value = value << 8 | *(*p)++;
  }
  return value;
}

static id Unpack(const uint8_t **p, const uint8_t *end) {
  if (*p >= end) {
    return nil;
  }
  uint8_t c = *(*p)++;
  uint64_t n = 0;
  enum { TEXT, DATA, ARRAY, MAP } kind;
  if (c < 0x80 || c >= 0xe0) {
    return @((int8_t)c);
  } else if (c < 0x90) {
    kind = MAP, n = c & 15;
  } else if (c < 0xa0) {
    kind = ARRAY, n = c & 15;
  } else if (c < 0xc0) {
    kind = TEXT, n = c & 31;
  } else if (c == 0xc2 || c == 0xc3) {
    return @(c == 0xc3);
  } else if (c >= 0xc4 && c <= 0xc6) {
    kind = DATA, n = Number(p, end, 1 << (c - 0xc4));
  } else if (c == 0xca || c == 0xcb) {
    union {
      uint64_t bits;
      double number;
    } value = {.bits = Number(p, end, c == 0xca ? 4 : 8)};
    return c == 0xca ? @0 : @(value.number);
  } else if (c >= 0xcc && c <= 0xcf) {
    return @(Number(p, end, 1 << (c - 0xcc)));
  } else if (c >= 0xd0 && c <= 0xd3) {
    int bytes = 1 << (c - 0xd0), unused = 64 - 8 * bytes;
    return @((int64_t)(Number(p, end, bytes) << unused) >> unused);
  } else if (c >= 0xd9 && c <= 0xdb) {
    kind = TEXT, n = Number(p, end, 1 << (c - 0xd9));
  } else if (c == 0xdc || c == 0xdd) {
    kind = ARRAY, n = Number(p, end, 2 << (c - 0xdc));
  } else if (c == 0xde || c == 0xdf) {
    kind = MAP, n = Number(p, end, 2 << (c - 0xde));
  } else {
    return NSNull.null;
  }
  if (kind == TEXT || kind == DATA) {
    n = MIN(n, (uint64_t)(end - *p));
    NSData *data = [NSData dataWithBytes:*p length:n];
    *p += n;
    return kind == DATA ? data : [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
  }
  NSMutableArray *items = [NSMutableArray array];
  for (uint64_t i = 0; i < (kind == MAP ? 2 * n : n) && *p < end; i++) {
    [items addObject:Unpack(p, end) ?: NSNull.null];
  }
  return items;
}

// The name and what follows it.
static NSArray *Message(NSData *payload) {
  const uint8_t *p = payload.bytes, *end = p + payload.length;
  NSMutableArray *parts = [NSMutableArray array];
  while (p < end) {
    [parts addObject:Unpack(&p, end) ?: NSNull.null];
  }
  return parts.count > 1 && [parts[0] isKindOfClass:NSString.class] ? parts : @[ @"", NSNull.null ];
}

static id JSON(NSArray *message) {
  return [message[1] isKindOfClass:NSData.class] ? [NSJSONSerialization JSONObjectWithData:message[1] options:0 error:nil] : nil;
}

// The service refuses a length that would fit into a shorter form.
static void Pack(NSMutableData *into, id value) {
  void (^number)(int, uint64_t, int) = ^(int type, uint64_t n, int bytes) {
    [into appendBytes:&(uint8_t){(uint8_t)type} length:1];
    for (int i = bytes - 1; i >= 0; i--) {
      [into appendBytes:&(uint8_t){(uint8_t)(n >> (8 * i))} length:1];
    }
  };
  if ([value isKindOfClass:NSString.class] || [value isKindOfClass:NSData.class]) {
    BOOL text = [value isKindOfClass:NSString.class];
    NSData *data = text ? [value dataUsingEncoding:NSUTF8StringEncoding] : value;
    if (text && data.length < 32) {
      number(0xa0 | (int)data.length, 0, 0);
    } else {
      int size = data.length < 1 << 8 ? 0 : data.length < 1 << 16 ? 1 : 2;
      number((text ? 0xd9 : 0xc4) + size, data.length, 1 << size);
    }
    [into appendData:data];
  } else if ([value isKindOfClass:NSArray.class]) {
    NSUInteger count = [value count];
    number(count < 16 ? 0x90 | (int)count : 0xdc, count, count < 16 ? 0 : 2);
    for (id item in value) {
      Pack(into, item);
    }
  } else if ([value isKindOfClass:NSNumber.class]) {
    number(0xd3, [value unsignedLongLongValue], 8);
  } else {
    number(0xc0, 0, 0);
  }
}

static NSData *Packed(NSString *name, id body) {
  NSMutableData *data = [NSMutableData data];
  Pack(data, name);
  Pack(data, [body isKindOfClass:NSDictionary.class] ? [NSJSONSerialization dataWithJSONObject:body options:0 error:nil] : body);
  return data;
}

// ---------------------------------------------------------------- recording
// A request for a target's signing is the same in each build but for its two identifiers.
static NSString *SigningKey(NSArray *request) {
  NSMutableArray *key = [request mutableCopy];
  key[1] = key[3] = @"";
  return key.description;
}

static BOOL Start(NSString *path, char **argv, pid_t *pid, int *input, int *output) {
  int in[2], out[2];
  if (pipe(in) || pipe(out)) {
    return NO;
  }
  posix_spawn_file_actions_t files;
  posix_spawnattr_t attributes;
  posix_spawn_file_actions_init(&files);
  posix_spawn_file_actions_adddup2(&files, in[0], 0);
  posix_spawn_file_actions_adddup2(&files, out[1], 1);
  posix_spawn_file_actions_addinherit_np(&files, 2);
  posix_spawnattr_init(&attributes);
  posix_spawnattr_setflags(&attributes, POSIX_SPAWN_CLOEXEC_DEFAULT);
  extern char **environ;
  int failed = posix_spawn(pid, path.fileSystemRepresentation, &files, &attributes, argv, environ);
  posix_spawn_file_actions_destroy(&files);
  posix_spawnattr_destroy(&attributes);
  close(in[0]);
  close(out[1]);
  *input = in[1];
  *output = out[0];
  return !failed;
}

// xcodebuild doesn't know that it talks to a recorder, and neither do the build's scripts, which get its environment.
static NSData *WithoutRecorder(NSData *payload) {
  NSArray *message = Message(payload);
  NSMutableDictionary *user = message[1] ? [NSJSONSerialization JSONObjectWithData:message[1] options:NSJSONReadingMutableContainers error:nil] : nil;
  if (!user) {
    return payload;
  }
  for (NSString *environment in @[ @"processEnvironment", @"buildSystemEnvironment" ]) {
    [user[environment] removeObjectForKey:@"SWBBUILDSERVICE_PATH"];
  }
  return Packed(message[0], user);
}

int SRRecordService(int argc, char **argv) {
  NSString *folder = @(argv[0]).stringByDeletingLastPathComponent;
  pid_t service;
  int input, output;
  unsetenv("SWBBUILDSERVICE_PATH");
  if (getenv("SCHEME_ACTION_NAME")) {   // of an xcodebuild that a script of the scheme runs
    execv(SRServicePath().fileSystemRepresentation, argv);
    return 1;
  }
  if (!Start(SRServicePath(), argv, &service, &input, &output)) {
    return 1;
  }
  NSMutableDictionary<NSString *, id> *messages = [NSMutableDictionary dictionary];
  NSMutableOrderedSet<NSData *> *setup = [NSMutableOrderedSet orderedSet];
  NSMutableDictionary<NSString *, NSString *> *targets = [NSMutableDictionary dictionary];   // identifier: SigningKey
  NSMutableDictionary<NSString *, NSArray *> *signing = [NSMutableDictionary dictionary];
  __block int builds = 0;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    uint64_t channel;
    NSData *payload;
    while ((payload = ReadFrame(0, &channel))) {
      @autoreleasepool {
        NSArray *message = Message(payload);
        NSString *name = message[0];
        if ([name isEqual:@"SET_SESSION_USER_INFO"]) {
          payload = WithoutRecorder(payload);
        }
        @synchronized(messages) {
          if ([name isEqual:@"CREATE_SESSION"]) {
            messages[@"session"] = message[1];
            [setup addObject:payload];
          } else if ([name isEqual:@"TRANSFER_SESSION_PIF_REQUEST"]) {
            messages[@"workspace"] = message[1][1];
            [setup addObject:payload];
          } else if ([name hasPrefix:@"SET_SESSION_"]) {
            [setup addObject:payload];
          } else if ([name isEqual:@"CREATE_BUILD"]) {
            messages[@"create"] = message[1];
            builds++;
          } else if ([name isEqual:@"PROVISIONING_TASK_INPUTS_RESPONSE"] && targets[message[1][2]]) {
            signing[targets[message[1][2]]] = @[ payload, message[1][1], message[1][2] ];
          }
        }
        if (!WriteFrame(input, channel, payload)) {
          break;
        }
      }
    }
    close(input);
  });
  uint64_t channel;
  NSData *payload;
  while ((payload = ReadFrame(output, &channel))) {
    @autoreleasepool {
      if (payload.length < 1 << 16) {
        NSArray *message = Message(payload);
        @synchronized(messages) {
          if ([message[0] isEqual:@"GET_PROVISIONING_TASK_INPUTS_REQUEST"]) {
            targets[message[1][3]] = SigningKey(message[1]);
          }
          if ([message[0] isEqual:@"BUILD_OPERATION_ENDED"]) {   // xcodebuild kills its service soon after
            NSString *file = [folder stringByAppendingPathComponent:@"messages.plist"];
            messages[@"setup"] = setup.array;
            messages[@"signing"] = signing;
            if (builds == 1) {
              [[NSPropertyListSerialization dataWithPropertyList:messages format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil] writeToFile:file atomically:YES];
            } else {
              [NSFileManager.defaultManager removeItemAtPath:file error:nil];
            }
          }
        }
      }
      WriteFrame(1, channel, payload);
    }
  }
  int status = 0;
  waitpid(service, &status, 0);
  return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}

// ---------------------------------------------------------------- building
@interface SRService : NSObject
@property (readonly) BOOL cancelled;
@end

@implementation SRService {
  NSDictionary<NSString *, id> *_messages;
  pid_t _pid;
  int _input, _output;
  uint64_t _channel;
  NSString *_session;
  NSNumber *_build;
}

- (instancetype)initWithMessages:(NSDictionary *)messages {
  self = [super init];
  _messages = messages;
  char *argv[] = {"SWBBuildService", NULL};
  if (!Start(SRServicePath(), argv, &_pid, &_input, &_output)) {
    return nil;
  }
  for (NSData *payload in messages[@"setup"]) {
    NSArray *reply = [self ask:payload];
    if ([reply[0] isEqual:@"SESSION_CREATED"]) {
      _session = reply[1][0];
    }
    BOOL lacks = [reply[0] isEqual:@"TRANSFER_SESSION_PIF_RESPONSE"] && [reply[1][0] count];
    if (!reply || [reply[0] isEqual:@"ERROR"] || lacks) {
      return nil;
    }
  }
  return _session ? self : nil;
}

- (uint64_t)tell:(NSData *)payload {
  @synchronized(self) {
    WriteFrame(_input, ++_channel, payload);
    return _channel;
  }
}

- (NSArray *)ask:(NSData *)payload {
  uint64_t mine = [self tell:payload], channel;
  NSData *reply;
  while ((reply = ReadFrame(_output, &channel)) && channel != mine) {
  }
  return reply ? Message(reply) : nil;
}

- (void)end {
  close(_input);
  close(_output);
  waitpid(_pid, NULL, 0);
}

- (void)cancel {
  @synchronized(self) {
    _cancelled = YES;
    if (_build) {
      [self tell:Packed(@"BUILD_CANCEL", @[ _session, _build ])];
    }
  }
}

- (BOOL)answerSigning:(NSArray *)request {
  NSArray *known = _messages[@"signing"][SigningKey(request)];
  if (!known) {
    return NO;
  }
  NSMutableData *payload = [known[0] mutableCopy];
  for (int i = 1; i <= 2; i++) {
    NSData *old = [known[i] dataUsingEncoding:NSUTF8StringEncoding], *new = [request[i == 1 ? 1 : 3] dataUsingEncoding:NSUTF8StringEncoding];
    NSRange place = [payload rangeOfData:old options:0 range:NSMakeRange(0, payload.length)];
    if (place.location != NSNotFound) {
      [payload replaceBytesInRange:place withBytes:new.bytes length:new.length];
    }
  }
  [self tell:payload];
  return YES;
}

static void AddDiagnostic(NSDictionary *message, NSMutableArray<NSDictionary *> *diagnostics) {
  NSInteger kind = [message[@"kind"] integerValue];
  NSDictionary *place = message[@"location"][@"path"];
  NSMutableDictionary *result = [@{ @"kind" : kind == 2 ? @"error" : kind == 1 ? @"warning" : @"note", @"message" : message[@"message"] ?: @"" } mutableCopy];
  result[@"path"] = place[@"_0"];
  result[@"line"] = place[@"fileLocation"][@"textual"][@"line"];
  result[@"column"] = place[@"fileLocation"][@"textual"][@"column"];
  [diagnostics addObject:result];
  for (NSDictionary *child in kind == 2 ? message[@"childDiagnostics"] : @[]) {
    AddDiagnostic(child, diagnostics);
  }
}

// What came of it: `status` as xcodebuild's, or `problem` when the service couldn't build at all.
- (NSDictionary *)buildOnlyPlan:(BOOL)planning {
  NSMutableDictionary *create = [NSJSONSerialization JSONObjectWithData:_messages[@"create"] options:NSJSONReadingMutableContainers error:nil];
  @synchronized(self) {
    create[@"responseChannel"] = @(++_channel);
  }
  create[@"onlyCreateBuildDescription"] = @(planning);
  create[@"sessionHandle"] = _session;
  NSArray *created = [self ask:Packed(@"CREATE_BUILD", create)];
  if (![created[0] isEqual:@"BUILD_CREATED"]) {
    return @{ @"problem" : @"the build service refused the build" };
  }
  @synchronized(self) {
    _build = created[1][0];
  }
  [self tell:Packed(@"BUILD_START", @[ _session, _build ])];
  NSMutableArray<NSDictionary *> *diagnostics = [NSMutableArray array];
  NSMutableDictionary<NSNumber *, NSMutableData *> *outputs = [NSMutableDictionary dictionary];
  NSMutableArray<NSString *> *failed = [NSMutableArray array];
  NSDictionary *result = nil;
  while (!result) {
    @autoreleasepool {
      uint64_t channel;
      NSData *payload = ReadFrame(_output, &channel);
      if (!payload) {
        result = @{ @"problem" : @"the build service ended" };
        break;
      }
      NSArray *message = Message(payload);
      NSString *name = message[0];
      if ([name isEqual:@"GET_PROVISIONING_TASK_INPUTS_REQUEST"]) {
        if (![self answerSigning:message[1]]) {
          result = @{ @"problem" : @"the targets are signed in another way" };
        }
      } else if ([name isEqual:@"EXTERNAL_TOOL_EXECUTION_REQUEST"]) {   // run it yourself, as xcodebuild answers
        [self tell:Packed(@"EXTERNAL_TOOL_EXECUTION_RESPONSE", @[ _session, message[1][1], @[ @0, @[ @0, NSNull.null ] ] ])];
      } else if ([name isEqual:@"BUILD_DIAGNOSTIC_EMITTED"]) {
        NSDictionary *diagnostic = JSON(message);
        if ([diagnostic[@"kind"] integerValue] > 0) {
          AddDiagnostic(diagnostic, diagnostics);
        }
        if ([diagnostic[@"kind"] integerValue] == 2 && diagnostic[@"locationContext"][@"global"]) {   // another build has its database: it ends with status 0
          _cancelled = YES;
        }
      } else if ([name isEqual:@"BUILD_CONSOLE_OUTPUT_EMITTED"]) {
        NSDictionary *output = JSON(message);
        if (output[@"taskID"] && output[@"data2"]) {
          outputs[output[@"taskID"]] = outputs[output[@"taskID"]] ?: [NSMutableData data];
          [outputs[output[@"taskID"]] appendData:[[NSData alloc] initWithBase64EncodedString:output[@"data2"] options:0] ?: NSData.data];
        }
      } else if ([name isEqual:@"BUILD_TASK_ENDED"]) {
        NSDictionary *ended = JSON(message);
        NSData *said = ended[@"id"] ? outputs[ended[@"id"]] : nil;
        if ([ended[@"status"] integerValue] && said) {
          [failed addObject:[[NSString alloc] initWithData:said encoding:NSUTF8StringEncoding] ?: @""];
        }
      } else if ([name isEqual:@"BUILD_OPERATION_ENDED"]) {
        result = @{ @"status" : _cancelled ? @1 : JSON(message)[@"status"] ?: @1, @"diagnostics" : SRExplainLinker(diagnostics, [failed componentsJoinedByString:@"\n"]),
                     @"failed" : failed };
      } else if ([name isEqual:@"ERROR"]) {
        result = @{ @"problem" : [NSString stringWithFormat:@"the build service says: %@", message[1]] };
      }
    }
  }
  @synchronized(self) {
    _build = nil;
  }
  return result;
}
@end

// A client sends one byte: 'b' builds and gets the result as JSON, 'q' ends the process. A client that goes away before
// the end of its build cancels it.
int SRServeBuilds(NSString *folder) {
  SRRecording *recording = [[SRRecording alloc] initWithFolder:folder];
  __block SRService *service = [[SRService alloc] initWithMessages:recording.messages];
  __block NSDate *built = nil;   // when the service last wrote what it knows about the build folder
  dispatch_source_t idle = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
  dispatch_source_t memory = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0, DISPATCH_MEMORYPRESSURE_CRITICAL, dispatch_get_main_queue());
  __block BOOL busy = NO;
  void (^leave)(void) = ^{
    if (!busy) {
      exit(0);
    }
  };
  [service buildOnlyPlan:YES];
  built = SRModified(recording.database);
  void (^wait)(void) = ^{
    dispatch_source_set_timer(idle, dispatch_time(DISPATCH_TIME_NOW, IDLE * NSEC_PER_SEC), DISPATCH_TIME_FOREVER, NSEC_PER_SEC);
  };
  dispatch_source_set_event_handler(idle, leave);
  dispatch_source_set_event_handler(memory, leave);
  wait();
  dispatch_resume(idle);
  dispatch_resume(memory);
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    for (;;) {
      @autoreleasepool {
        int client = accept(0, NULL, NULL);
        char wish = 0;
        if (client < 0 || read(client, &wish, 1) != 1 || wish != 'b') {
          if (wish == 'q' || client < 0) {
            exit(0);
          }
          close(client);
          continue;
        }
        dispatch_sync(dispatch_get_main_queue(), ^{
          busy = YES;
        });
        // The service trusts its memory. That is wrong after a build it didn't end, and wasted work after xcodebuild's.
        if (service.cancelled || ![SRModified(recording.database) isEqual:built]) {
          [service end];
          service = [[SRService alloc] initWithMessages:recording.messages];
        }
        dispatch_source_t gone = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, client, 0, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
        dispatch_source_set_event_handler(gone, ^{
          [service cancel];
          dispatch_source_cancel(gone);
        });
        dispatch_source_set_cancel_handler(gone, ^{
          close(client);
        });
        dispatch_resume(gone);
        NSDictionary *result = service ? [service buildOnlyPlan:NO] : @{ @"problem" : @"the build service doesn't know the project any more" };
        built = SRModified(recording.database);
        NSData *answer = [NSJSONSerialization dataWithJSONObject:result options:0 error:nil];
        WriteAll(client, answer.bytes, answer.length);
        dispatch_source_cancel(gone);
        if (result[@"problem"]) {
          exit(0);
        }
        dispatch_sync(dispatch_get_main_queue(), ^{
          busy = NO;
          wait();
        });
      }
    }
  });
  dispatch_main();
}
