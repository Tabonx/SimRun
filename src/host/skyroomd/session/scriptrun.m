// scriptrun.m — see scriptrun.h.
#import "scriptrun.h"
#import "session.h"
#include "protocol.h"

// How long a cancelled script gets to say so: with a snapshot, what the UI and the accessibility support may take. One
// whose main thread doesn't take the request within kHangs gets no more.
static const double kHangs = 1.5, kGrace = 3, kSnapshotGrace = 15;

// How many of the actions of a script that fails are told, its last ones.
static const NSUInteger kLastSent = 3;

@implementation SRScriptRun {
  mach_port_t _app, _reply;    // send right to the app's script port; receive right for this script's output
  uint32_t _flags;
  BOOL _cancelling;   // the app's main thread has taken the request
  dispatch_queue_t _queue;
  dispatch_source_t _source;
  void (^_output)(NSString *, NSString *);   // nil once the outcome is known
  NSMutableArray<NSString *> *_sent;
}

- (instancetype)initWithSource:(NSString *)source flags:(uint32_t)flags scriptPort:(mach_port_t)scriptPort
                        output:(void (^)(NSString *key, NSString *text))output {
  if (!(self = [super init])) {
    return nil;
  }
  _flags = flags;
  _output = [output copy];
  _running = YES;
  _sent = [NSMutableArray array];
  _app = scriptPort;
  mach_port_t task = mach_task_self(), reply = MACH_PORT_NULL, prev = MACH_PORT_NULL;
  mach_port_mod_refs(task, _app, MACH_PORT_RIGHT_SEND, 1);
  mach_port_allocate(task, MACH_PORT_RIGHT_RECEIVE, &reply);
  _reply = reply;
  // a script can print faster than one message at a time is drained
  mach_port_limits_t limits = { .mpl_qlimit = MACH_PORT_QLIMIT_MAX };
  mach_port_set_attributes(task, reply, MACH_PORT_LIMITS_INFO, (mach_port_info_t)&limits, MACH_PORT_LIMITS_INFO_COUNT);
  // the app's send right goes away without a result if it exits (or crashes) mid-script
  mach_port_request_notification(task, reply, MACH_NOTIFY_NO_SENDERS, 1, reply, MACH_MSG_TYPE_MAKE_SEND_ONCE, &prev);
  _queue = dispatch_queue_create("com.tabonx.skyroom.script-output", DISPATCH_QUEUE_SERIAL);
  _source = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_RECV, reply, 0, _queue);
  dispatch_source_set_event_handler(_source, ^{   // keeps us until the outcome is known
    [self drain];
  });
  dispatch_source_set_cancel_handler(_source, ^{
    mach_port_mod_refs(task, reply, MACH_PORT_RIGHT_RECEIVE, -1);
  });
  dispatch_resume(_source);
  if (![self send:SR_MSG_SCRIPT_EVAL text:source]) {
    dispatch_sync(_queue, ^{
      [self end];
    });
    return nil;
  }
  return self;
}

- (NSDictionary *)sent {
  NSUInteger count = _sent.count, last = MIN(count, kLastSent);
  return count ? @{ @"count": @(count), @"last": [_sent subarrayWithRange:NSMakeRange(count - last, last)] } : nil;
}

- (void)dealloc {
  mach_port_deallocate(mach_task_self(), _app);
}

- (BOOL)send:(mach_msg_id_t)what text:(NSString *)text {
  NSData *d = [text dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
  sr_script_msg_t m = sr_script_msg(what, _app, MACH_MSG_TYPE_COPY_SEND, d.bytes, d.length);
  m.h.msgh_bits |= MACH_MSGH_BITS(0, MACH_MSG_TYPE_MAKE_SEND);
  m.h.msgh_local_port = _reply;
  m.kind = SR_SCRIPT_SOURCE;
  m.flags = _flags;
  return mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, MACH_PORT_NULL, 1000, MACH_PORT_NULL) == KERN_SUCCESS;
}

- (void)cancel:(NSString *)reason {
  dispatch_async(_queue, ^{
    if (!self->_output) {
      return;
    }
    [self send:SR_MSG_SCRIPT_CANCEL text:reason ?: @""];
    if (!reason) {   // nobody listens any more, but the reply port names the script: it stays until the app has answered
      self->_output = ^(NSString *key, NSString *text) {
      };
    }
    if (reason) {
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kHangs * NSEC_PER_SEC)), self->_queue, ^{
        if (!self->_cancelling) {
          [self end:@"stuck" text:reason];
        }
      });
    }
    double grace = reason && self->_flags & SR_SCRIPT_FLAG_SNAPSHOT ? kSnapshotGrace : kGrace;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(grace * NSEC_PER_SEC)), self->_queue, ^{
      [self end:@"stuck" text:reason];
    });
  });
}

- (void)answer:(id)ident with:(NSDictionary *)what {
  NSMutableDictionary *answer = [what mutableCopy];
  answer[@"id"] = ident;
  NSData *json = [NSJSONSerialization dataWithJSONObject:answer options:0 error:nil];
  dispatch_async(_queue, ^{
    if (self->_output) {
      [self send:SR_MSG_SCRIPT_ANSWER text:[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]];
    }
  });
}

// On _queue, as the rest.
- (void)end {
  _output = nil;
  _running = NO;
  if (_source) {
    dispatch_source_cancel(_source);
    _source = nil;
  }
}
- (void)end:(NSString *)key text:(NSString *)text {
  void (^output)(NSString *, NSString *) = _output;
  [self end];
  if (output) {
    output(key, text);
  }
}

- (void)drain {
  union {
    mach_msg_header_t h;
    sr_script_msg_t m;
    char buf[sizeof(sr_script_msg_t) + MAX_TRAILER_SIZE];
  } u;
  while (_output && mach_msg(&u.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof u, _reply, 0, 0) == KERN_SUCCESS) {
    if (u.h.msgh_id == MACH_NOTIFY_NO_SENDERS) {
      [self end:@"gone" text:@"the app went away before the script finished"];
      return;
    }
    if (u.h.msgh_id != SR_MSG_SCRIPT_OUTPUT || !(u.h.msgh_bits & MACH_MSGH_BITS_COMPLEX) || u.h.msgh_size < sizeof u.m ||
        u.m.b.msgh_descriptor_count != 1 || u.m.data.type != MACH_MSG_OOL_DESCRIPTOR) {
      mach_msg_destroy(&u.h);
      continue;
    }
    NSString *text = [[NSString alloc] initWithBytes:u.m.data.address length:u.m.data.size encoding:NSUTF8StringEncoding] ?: @"";
    if (u.m.data.size) {
      vm_deallocate(mach_task_self(), (vm_address_t)u.m.data.address, u.m.data.size);
    }
    switch (u.m.kind) {
      case SR_SCRIPT_LOG:
        _output(@"log", text);
        break;
      case SR_SCRIPT_WARNING:
        _output(@"warning", text);
        break;
      case SR_SCRIPT_SNAPSHOT:
        _output(@"snapshot", text);
        break;
      case SR_SCRIPT_ASK:
        _output(@"ask", text);
        break;
      case SR_SCRIPT_POINTER:
        _output(@"pointer", text);
        break;
      case SR_SCRIPT_SENT:
        [_sent addObject:text];
        break;
      case SR_SCRIPT_UNSENT: {
        NSUInteger i = [_sent indexOfObjectWithOptions:NSEnumerationReverse passingTest:^BOOL(NSString *other, NSUInteger at, BOOL *stop) {
          return [other isEqual:text];
        }];
        if (i != NSNotFound) {
          [_sent removeObjectAtIndex:i];
        }
        break;
      }
      case SR_SCRIPT_CANCELLING:
        _cancelling = YES;
        break;
      case SR_SCRIPT_RESULT:
        [self end:@"result" text:text];
        break;
      default:
        [self end:@"exception" text:text];
    }
  }
}
@end

void SRAskApp(SRSession *session, NSString *source, void (^done)(id answer)) {
  __block BOOL answered = NO;
  void (^answer)(NSString *) = ^(NSString *result) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (!answered) {
        answered = YES;
        done(result ? [NSJSONSerialization JSONObjectWithData:[result dataUsingEncoding:NSUTF8StringEncoding] options:NSJSONReadingFragmentsAllowed error:nil] : nil);
      }
    });
  };
  SRScriptRun *run = [session runScript:source flags:SR_SCRIPT_FLAG_JSON output:^(NSString *key, NSString *text) {
    if (![@[ @"log", @"warning" ] containsObject:key]) {
      answer([key isEqual:@"result"] ? text : nil);
    }
  }];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, run ? 8 * NSEC_PER_SEC : 0), dispatch_get_main_queue(), ^{
    [run cancel:nil];
    answer(nil);
  });
}
