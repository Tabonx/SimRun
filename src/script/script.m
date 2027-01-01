// script — the engine of `skyroom eval`: runs JavaScript inside the app, on its main thread (see scripting.md). It is compiled
// into the library that SkyRoom inserts, and knows nothing of the platform but platform.h.
//
// SkyRoom sends a script over the app's session channel (protocol.h, SR_MSG_SCRIPT_*); console output and then the
// result or exception go back as they happen. JavaScriptCore isn't linked: it is loaded on the first script, so apps
// that never run one don't pay for it. Likewise accessibility support, on the first look at the screen.
//
//   script.m      this overview, shared helpers, the channel to SkyRoom
//   context.m     the JSContext: timers, loading the JS modules, compiling and running a script
//   clock.m       the clock scripts wait by
//   refs.m        the refs of the elements in a snapshot
//   objcbridge.m  sending Objective-C messages from JS
//   js/*.js       the API scripts use (app, expect, objc), built on the native functions; embedded at build time
//
// Env: SCRIPT_VERBOSE (log timings to stderr).
#include <QuartzCore/QuartzCore.h>
#include <mach/mach_time.h>
#include "platform.h"
#include "protocol.h"
#include "script.h"

int gSRVerbose;

double SRNowMS(void) {
  static mach_timebase_info_data_t tb;
  if (!tb.denom) {
    mach_timebase_info(&tb);
  }
  return (double)mach_absolute_time() * tb.numer / tb.denom / 1e6;
}

@protocol SRJSContextClass
+ (JSContext *)currentContext;
+ (NSArray<JSValue *> *)currentArguments;
@end
Class SRJSValueClass(void) {
  return NSClassFromString(@"JSValue");
}
JSContext *SRCurrentContext(void) {
  return [(Class<SRJSContextClass>)NSClassFromString(@"JSContext") currentContext];
}
NSArray<JSValue *> *SRCurrentArguments(void) {
  return [(Class<SRJSContextClass>)NSClassFromString(@"JSContext") currentArguments];
}
JSValue *SRThrow(NSString *msg) {
  JSContext *c = SRCurrentContext();
  c.exception = [SRJSValueClass() valueWithNewErrorFromMessage:msg inContext:c];
  return [SRJSValueClass() valueWithUndefinedInContext:c];
}
id SRTakeSettings(JSValue *changes, NSString *(*change)(NSDictionary<NSString *, NSString *> *)) {
  NSDictionary *pairs = changes.isObject ? [changes toDictionary] : nil;
  if (!pairs.count) {
    return SRThrow(@"app.set takes the settings and their values, such as { appearance: \"dark\" }");
  }
  NSMutableDictionary *strings = [NSMutableDictionary dictionary];
  [pairs enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
    strings[key] = [value description];
  }];
  NSString *problem = change(strings);
  return problem ? SRThrow(problem) : nil;
}

// ---------------------------------------------------------------- the channel to SkyRoom (protocol.h, SR_MSG_SCRIPT_*)
static mach_port_t gScriptPort;
static NSMutableSet<NSNumber *> *gFilmed;   // the same of all that are filmed
static NSMutableDictionary<NSNumber *, SRScript *> *gScripts;   // the running ones, by the port their output goes to

static void SRSendOutput(mach_port_t reply, uint32_t kind, NSString *text) {
  NSData *d = [text dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
  sr_script_msg_t m = sr_script_msg(SR_MSG_SCRIPT_OUTPUT, reply, MACH_MSG_TYPE_COPY_SEND, d.bytes, d.length);
  m.kind = kind;
  // SkyRoom drains replies off its main thread; the timeout only guards against a SkyRoom that stopped reading
  kern_return_t kr = mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, MACH_PORT_NULL, 5000, MACH_PORT_NULL);
  if (kr != KERN_SUCCESS) {
    LOG("couldn't send script output (kind %u): 0x%x", kind, kr);
  }
}

void SRScriptPointer(CGPoint p, BOOL down) {
  for (NSNumber *reply in gFilmed) {
    SRSendOutput(reply.unsignedIntValue, SR_SCRIPT_POINTER, [NSString stringWithFormat:@"%f %f %f %d", CACurrentMediaTime(), p.x, p.y, down]);
  }
}

// Runs a script whose output goes to `reply`, a send right that this uses up.
static void SRAnswer(NSString *source, uint32_t flags, mach_port_t reply) {
  SRScript *script = [[SRScript alloc] initWithSource:source flags:flags emit:^(uint32_t kind, NSString *text) {
    if (kind != SR_SCRIPT_RESULT && kind != SR_SCRIPT_EXCEPTION) {
      SRSendOutput(reply, kind, text);
      return;
    }
    SRScriptWhenAtRest(^{
      SRSendOutput(reply, kind, text);
      SRLifecycleScriptEnded();
      [gFilmed removeObject:@(reply)];
      @synchronized (gScripts) {
        [gScripts removeObjectForKey:@(reply)];
        mach_port_deallocate(mach_task_self(), reply);
      }
    });
  }];
  @synchronized (gScripts) {
    gScripts[@(reply)] = script;
  }
  SRLifecycleScriptStarted();
  SRRunOnMain(0, ^{
    SRScriptWhenAtRest(^{
      if (flags & SR_SCRIPT_FLAG_FILMED) {
        gFilmed = gFilmed ?: [NSMutableSet set];
        [gFilmed addObject:@(reply)];
      }
      [script start];
    });
  });
}

void SRScriptRun(NSString *source, void (^reply)(id value, NSString *error)) {
  static NSMutableSet<SRScript *> *running;
  running = running ?: [NSMutableSet set];
  __block __weak SRScript *weak;
  SRScript *script = [[SRScript alloc] initWithSource:source flags:SR_SCRIPT_FLAG_JSON emit:^(uint32_t kind, NSString *text) {
    if (kind != SR_SCRIPT_RESULT && kind != SR_SCRIPT_EXCEPTION) {
      return;
    }
    reply(kind == SR_SCRIPT_RESULT ? text : nil, kind == SR_SCRIPT_EXCEPTION ? text : nil);
    SRRunOnMain(0, ^{
      [running removeObject:weak];
    });
  }];
  weak = script;
  [running addObject:script];
  [script start];
}

NSData *SRMessageData(mach_msg_header_t *h) {
  sr_script_msg_t *m = (sr_script_msg_t *)h;
  if (!(h->msgh_bits & MACH_MSGH_BITS_COMPLEX) || h->msgh_size < sizeof *m || m->b.msgh_descriptor_count != 1 || m->data.type != MACH_MSG_OOL_DESCRIPTOR) {
    return nil;
  }
  NSData *d = [NSData dataWithBytes:m->data.address length:m->data.size];
  if (m->data.size) {
    vm_deallocate(mach_task_self(), (vm_address_t)m->data.address, m->data.size);
  }
  return d;
}

static void SRReceive(void) {
  union {
    sr_script_msg_t m;
    char buf[sizeof(sr_script_msg_t) + MAX_TRAILER_SIZE];
  } u;
  while (mach_msg(&u.m.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof u, gScriptPort, 0, MACH_PORT_NULL) == KERN_SUCCESS) {
    mach_msg_header_t *h = &u.m.h;
    BOOL isScript = h->msgh_id == SR_MSG_SCRIPT_EVAL || h->msgh_id == SR_MSG_SCRIPT_CANCEL || h->msgh_id == SR_MSG_SCRIPT_ANSWER;
    NSData *d = isScript && MACH_PORT_VALID(h->msgh_remote_port) ? SRMessageData(h) : nil;
    if (!d) {
      if (isScript || !SRHandleMessage(h)) {
        mach_msg_destroy(h);
      }
      continue;
    }
    NSString *src = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"";
    mach_port_t reply = h->msgh_remote_port;   // our send right for this script's output; its name says which script
    if (h->msgh_id != SR_MSG_SCRIPT_EVAL) {
      @synchronized (gScripts) {
        if (h->msgh_id == SR_MSG_SCRIPT_CANCEL) {
          [gScripts[@(reply)] cancel:src.length ? src : nil];
        } else {
          [gScripts[@(reply)] answer:src];
        }
      }
      mach_port_deallocate(mach_task_self(), reply);
      continue;
    }
    SRAnswer(src, u.m.flags, reply);
  }
}

// An app started again (settings/language.h) keeps its registered ports: SkyRoom's, and the reply port of the script that
// did it, which gets its answer once the new screen has settled.
void SRScriptWillRestart(mach_port_t host) {
  mach_port_t ports[] = { host, MACH_PORT_NULL };
  @synchronized (gScripts) {
    ports[SR_PORT_SLOT_REPLY] = [gScripts allKeysForObject:SRScriptRunning() ?: (id)NSNull.null].firstObject.unsignedIntValue;
  }
  mach_ports_register(mach_task_self(), ports, 2);
}
static void SRAnswerRestart(void) {
  mach_port_array_t ports = NULL;
  mach_msg_type_number_t count = 0;
  if (mach_ports_lookup(mach_task_self(), &ports, &count) != KERN_SUCCESS || count <= SR_PORT_SLOT_REPLY || !MACH_PORT_VALID(ports[SR_PORT_SLOT_REPLY])) {
    return;
  }
  mach_port_t reply = ports[SR_PORT_SLOT_REPLY];
  mach_ports_register(mach_task_self(), &ports[SR_PORT_SLOT_HOST], 1);
  SRAnswer(@"await app.waitForIdle();", 0, reply);
}

BOOL SRScriptServe(mach_port_t host) {
  gSRVerbose = getenv("SCRIPT_VERBOSE") != NULL;
  if (!host) {
    VLOG("no host port: scripts can't be run");
    return NO;
  }
  gScripts = [NSMutableDictionary dictionary];
  mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &gScriptPort);
  dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_RECV, gScriptPort, 0, dispatch_queue_create("com.tabonx.skyroom.script", DISPATCH_QUEUE_SERIAL));
  dispatch_source_set_event_handler(src, ^{
    SRReceive();
  });
  dispatch_resume(src);
  (void)CFBridgingRetain(src);
  sr_port_msg_t m = {0};
  m.h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0) | MACH_MSGH_BITS_COMPLEX;
  m.h.msgh_size = sizeof m;
  m.h.msgh_remote_port = host;
  m.h.msgh_id = SR_MSG_SCRIPT_HELLO;
  m.b.msgh_descriptor_count = 1;
  m.port.name = gScriptPort;
  m.port.disposition = MACH_MSG_TYPE_MAKE_SEND;
  m.port.type = MACH_MSG_PORT_DESCRIPTOR;
  kern_return_t kr = mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, MACH_PORT_NULL, 1000, MACH_PORT_NULL);
  VLOG("script port 0x%x, SR_MSG_SCRIPT_HELLO kr=0x%x", gScriptPort, kr);
  SRAnswerRestart();
  return YES;
}
