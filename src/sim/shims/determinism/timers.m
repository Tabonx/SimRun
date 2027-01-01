// timers.m — the app's timers, on the app's clock (internal.h).
//
// None of them waits in the kernel, which knows only real time: each is noted here and handed on, due at once, when
// the virtual clock gets there. That covers mk_timer (run loops, the display's refresh and with it CADisplayLink and
// animations), dispatch timers and dispatch_after (Task.sleep too), and threads that sleep. Those of images outside the
// app's time (images.m) go on to libSystem as they are.
//
// One thread serves them. While the clock runs it waits for the next one, or jumps to it (jump.m). On a manual clock it
// moves the clock itself, from timer to timer, and only while something wants time to pass: a script (SRClockAfter), the
// launch, or a main thread that sleeps. Before each step it waits until the app is at rest (rest.m), so what a timer sets off always happens
// before the next one is due: that is what makes two runs the same.
#import "internal.h"
#include <dlfcn.h>
#include <math.h>
#include <unistd.h>

extern mach_port_t mk_timer_create(void);
extern kern_return_t mk_timer_destroy(mach_port_t name);
extern kern_return_t mk_timer_arm(mach_port_t name, uint64_t expire);
extern kern_return_t mk_timer_arm_leeway(mach_port_t name, uint64_t flags, uint64_t expire, uint64_t leeway);
extern kern_return_t mk_timer_cancel(mach_port_t name, uint64_t *result);

typedef NS_ENUM(int, SRTimerKind) {
  SRTimerPort,      // mk_timer
  SRTimerSource,    // dispatch_source_set_timer
  SRTimerAfter,     // dispatch_after
  SRTimerWait,      // a thread that sleeps, or waits with a timeout
  SRTimerScript,    // SRClockAfter
};

@interface SRTimer : NSObject {
 @public
  SRTimerKind kind;
  uint64_t due;                  // virtual
  int64_t wall;                  // due then by the wall clock, whatever is done to that; 0: not
  uint64_t order;                // of those due at the same time, the first made fires first (see Before)
  uint64_t interval;             // ticks; 0: once
  mach_port_t port;
  __weak dispatch_source_t source;
  const void *key;               // the source's address
  dispatch_queue_t queue;
  dispatch_block_t block;
  dispatch_semaphore_t wake;
  const void *caller;
}
@end
@implementation SRTimer
@end

static pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t gChanged = PTHREAD_COND_INITIALIZER;
static NSMutableArray<SRTimer *> *gTimers;   // soonest first
static uint64_t gOrder;
static int gScripts, gMainWaits;
static BOOL gAlwaysSkips;
static BOOL gLaunching;
static NSMutableArray<dispatch_block_t> *gLaunchWaiters;

// Run loops of several threads set their timers in any order, so among those the main thread's go first, then the older.
static NSMutableDictionary<NSNumber *, NSNumber *> *gPorts;   // mk_timer -> its place among them
static uint64_t gPortCount;
static BOOL Before(SRTimer *a, SRTimer *b) {
  if (a->due != b->due) {
    return a->due < b->due;
  }
  BOOL port = a->kind == SRTimerPort;
  return port != (b->kind == SRTimerPort) ? port : a->order < b->order;
}
// All of these with gLock held.
static void Changed(void) {   // the first timer is another one, or someone waits
  if (gJumps) {
    SRTimer *first = gTimers.firstObject;
    SRJumpNext(first ? SRBaseFor(first->due) : UINT64_MAX);
    SRJumpRing();
  }
  pthread_cond_signal(&gChanged);
}
static void RemoveAt(NSUInteger i) {
  [gTimers removeObjectAtIndex:i];
  if (i == 0 && gJumps) {
    SRTimer *first = gTimers.firstObject;
    SRJumpNext(first ? SRBaseFor(first->due) : UINT64_MAX);
  }
}
static void Insert(SRTimer *t) {
  if (t->kind == SRTimerPort) {
    NSNumber *known = gPorts[@(t->port)] ?: @((pthread_main_np() ? 0 : 1ull << 63) + ++gPortCount);
    gPorts[@(t->port)] = known;
    t->order = known.unsignedLongLongValue;
  } else {
    t->order = ++gOrder;
  }
  NSUInteger at = gTimers.count;
  while (at > 0 && Before(t, gTimers[at - 1])) {
    at--;
  }
  [gTimers insertObject:t atIndex:at];
  if (at == 0) {
    Changed();
  }
}
static SRTimer *TakePort(mach_port_t port) {
  for (NSUInteger i = 0; i < gTimers.count; i++) {
    SRTimer *t = gTimers[i];
    if (t->kind == SRTimerPort && t->port == port) {
      RemoveAt(i);
      return t;
    }
  }
  return nil;
}
static void DropSource(const void *key) {
  for (NSUInteger i = 0; i < gTimers.count; i++) {
    SRTimer *t = gTimers[i];
    if (t->kind == SRTimerSource && t->key == key) {
      RemoveAt(i);
      return;
    }
  }
}

static BOOL Jumping(void) {   // not while a script has given the clock another speed
  return gJumps && SRClockRate() == 1;
}
static bool IsVirtual(const void *caller) {
  SRImageKind kind = gClockOn ? SRImageOf(caller) : SRImageOutside;
  return kind == SRImageOther || kind == SRImageSkyRoom || kind == SRImageApp;
}

// ---------------------------------------------------------------- mk_timer
static kern_return_t ArmPort(mach_port_t port, uint64_t due, const void *caller) {
  @autoreleasepool {
    SRTimer *t = [SRTimer new];
    t->kind = SRTimerPort;
    t->port = port;
    t->due = due;
    t->caller = caller;
    pthread_mutex_lock(&gLock);
    TakePort(port);
    uint64_t was;
    kern_return_t kr = mk_timer_cancel(port, &was);   // one that is due but hasn't been sent yet
    if (kr == KERN_SUCCESS) {
      if (due <= SRVirtualNow()) {
        kr = mk_timer_arm(port, 1);
      } else {
        Insert(t);
      }
    }
    pthread_mutex_unlock(&gLock);
    return kr;
  }
}
static kern_return_t MKTimerArm(mach_port_t port, uint64_t expire) {
  return IsVirtual(SR_CALLER) ? ArmPort(port, expire, SR_CALLER) : mk_timer_arm(port, expire);
}
static kern_return_t MKTimerArmLeeway(mach_port_t port, uint64_t flags, uint64_t expire, uint64_t leeway) {
  return IsVirtual(SR_CALLER) ? ArmPort(port, expire, SR_CALLER) : mk_timer_arm_leeway(port, flags, expire, leeway);
}
static kern_return_t MKTimerCancel(mach_port_t port, uint64_t *result) {
  if (!gClockOn) {
    return mk_timer_cancel(port, result);
  }
  @autoreleasepool {
    pthread_mutex_lock(&gLock);
    SRTimer *t = TakePort(port);
    kern_return_t kr = mk_timer_cancel(port, result);
    if (t && result) {
      *result = t->due;
    }
    pthread_mutex_unlock(&gLock);
    return kr;
  }
}
static kern_return_t MKTimerDestroy(mach_port_t port) {
  if (gClockOn) {
    @autoreleasepool {
      pthread_mutex_lock(&gLock);
      TakePort(port);
      [gPorts removeObjectForKey:@(port)];
      pthread_mutex_unlock(&gLock);
    }
  }
  return mk_timer_destroy(port);
}

// ---------------------------------------------------------------- dispatch
// A dispatch_time_t: the top bits say by which clock. 00: mach_absolute_time ticks; 10: mach_continuous_time ticks;
// 11: minus the ns since 1970.
static const uint64_t kContinuousBit = 1ull << 63, kWallBits = 3ull << 62, kWallNow = ~1ull;

// The virtual time `when` stands for; *wall gets its ns since 1970 if it is on the wall clock.
static uint64_t Decode(dispatch_time_t when, int64_t *wall) {
  uint64_t now = SRVirtualNow();
  *wall = 0;
  if (when == DISPATCH_TIME_FOREVER) {
    return UINT64_MAX;
  }
  if ((when & kWallBits) == kWallBits) {
    int64_t at = when == kWallNow ? SRVirtualWallNow() : -(int64_t)when, left = at - SRVirtualWallNow();
    *wall = at;
    return left <= 0 ? now : now + SRTicks((double)left);
  }
  if (when & kContinuousBit) {
    uint64_t at = when & ~kContinuousBit, offset = SRVirtualContinuousOffset();
    return at == 0 ? now : at > offset ? at - offset : 0;
  }
  return when == DISPATCH_TIME_NOW ? now : when;
}
static dispatch_time_t DispatchTime(dispatch_time_t when, int64_t delta) {
  if (!IsVirtual(SR_CALLER) || when == DISPATCH_TIME_FOREVER) {
    return dispatch_time(when, delta);
  }
  // dispatch_time only reads the clock for "now": with a base of the app's time it does the rest
  if (when == DISPATCH_TIME_NOW) {
    when = SRVirtualNow();
  } else if (when == kContinuousBit) {
    when = kContinuousBit | (SRVirtualNow() + SRVirtualContinuousOffset());
  } else if (when == kWallNow) {
    when = (dispatch_time_t)-SRVirtualWallNow();
  }
  return dispatch_time(when, delta);
}
static dispatch_time_t DispatchWallTime(const struct timespec *when, int64_t delta) {
  if (when || !IsVirtual(SR_CALLER)) {
    return dispatch_walltime(when, delta);
  }
  int64_t now = SRVirtualWallNow();
  struct timespec ts = { now / 1000000000, now % 1000000000 };
  return dispatch_walltime(&ts, delta);
}

static void SetTimer(dispatch_source_t source, dispatch_time_t start, uint64_t interval, uint64_t leeway) {
  if (!IsVirtual(SR_CALLER)) {
    dispatch_source_set_timer(source, start, interval, leeway);
    return;
  }
  @autoreleasepool {
    int64_t wall;
    SRTimer *t = [SRTimer new];
    t->kind = SRTimerSource;
    t->due = Decode(start, &wall);
    t->wall = wall;
    t->interval = interval == DISPATCH_TIME_FOREVER ? 0 : MAX(SRTicks((double)interval), interval ? 1 : 0);
    t->source = source;
    t->key = (__bridge const void *)source;
    t->caller = SR_CALLER;
    pthread_mutex_lock(&gLock);
    DropSource(t->key);
    dispatch_source_set_timer(source, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
    if (t->due != UINT64_MAX) {
      Insert(t);
    }
    pthread_mutex_unlock(&gLock);
  }
}

static void After(dispatch_time_t when, dispatch_queue_t queue, dispatch_block_t block, const void *caller) {
  @autoreleasepool {
    int64_t wall;
    SRTimer *t = [SRTimer new];
    t->kind = SRTimerAfter;
    t->due = Decode(when, &wall);
    t->wall = wall;
    t->queue = queue;
    t->block = block;
    t->caller = caller;
    if (t->due == UINT64_MAX) {
      return;
    }
    if (t->due <= SRVirtualNow()) {
      dispatch_async(queue, block);
      return;
    }
    pthread_mutex_lock(&gLock);
    Insert(t);
    pthread_mutex_unlock(&gLock);
  }
}
static void DispatchAfter(dispatch_time_t when, dispatch_queue_t queue, dispatch_block_t block) {
  if (!IsVirtual(SR_CALLER)) {
    dispatch_after(when, queue, block);
    return;
  }
  After(when, queue, block, SR_CALLER);
}
static void DispatchAfterF(dispatch_time_t when, dispatch_queue_t queue, void *context, dispatch_function_t work) {
  if (!IsVirtual(SR_CALLER)) {
    dispatch_after_f(when, queue, context, work);
    return;
  }
  After(when, queue, ^{
    work(context);
  }, SR_CALLER);
}

// Waits until someone signals `wake`, or until the app's time is `due`: false. That signals it as well, so if both happen
// one signal is left for whoever waits next, as after a timeout.
static bool WaitUntilDue(dispatch_semaphore_t wake, uint64_t due, const void *caller) {
  @autoreleasepool {
    SRTimer *t = [SRTimer new];
    t->kind = SRTimerWait;
    t->due = due;
    t->wake = wake;
    t->caller = caller;
    int main = pthread_main_np();
    pthread_mutex_lock(&gLock);
    gMainWaits += main;
    Insert(t);
    Changed();
    pthread_mutex_unlock(&gLock);
    dispatch_semaphore_wait(wake, DISPATCH_TIME_FOREVER);
    pthread_mutex_lock(&gLock);
    gMainWaits -= main;
    NSUInteger at = [gTimers indexOfObjectIdenticalTo:t];
    if (at != NSNotFound) {
      RemoveAt(at);
    }
    pthread_mutex_unlock(&gLock);
    return at != NSNotFound;
  }
}
// Waits with a timeout, which are up when the app's time says so; SkyRoom's own in real time.
static bool TimesOutByHand(dispatch_time_t *when, const void *caller) {
  if (*when == DISPATCH_TIME_NOW || *when == DISPATCH_TIME_FOREVER || !IsVirtual(caller)) {
    return false;
  }
  int64_t wall;
  uint64_t due = Decode(*when, &wall), now = SRVirtualNow();
  if (due > now && SRImageOf(caller) != SRImageSkyRoom) {
    *when = due;
    return true;
  }
  *when = due <= now ? DISPATCH_TIME_NOW : dispatch_time(DISPATCH_TIME_NOW, (int64_t)SRNanoseconds(due - now));
  return false;
}
static intptr_t SemaphoreWait(dispatch_semaphore_t semaphore, dispatch_time_t timeout) {
  if (!TimesOutByHand(&timeout, SR_CALLER)) {
    return dispatch_semaphore_wait(semaphore, timeout);
  }
  return WaitUntilDue(semaphore, timeout, SR_CALLER) ? 0 : KERN_OPERATION_TIMED_OUT;
}
static intptr_t GroupWait(dispatch_group_t group, dispatch_time_t timeout) {
  if (!TimesOutByHand(&timeout, SR_CALLER)) {
    return dispatch_group_wait(group, timeout);
  }
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
  dispatch_group_notify(group, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
    dispatch_semaphore_signal(done);
  });
  return WaitUntilDue(done, timeout, SR_CALLER) ? 0 : KERN_OPERATION_TIMED_OUT;
}
static intptr_t BlockWait(dispatch_block_t block, dispatch_time_t timeout) {
  if (!TimesOutByHand(&timeout, SR_CALLER)) {
    return dispatch_block_wait(block, timeout);
  }
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
  dispatch_block_notify(block, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
    dispatch_semaphore_signal(done);
  });
  return WaitUntilDue(done, timeout, SR_CALLER) ? 0 : KERN_OPERATION_TIMED_OUT;
}

// ---------------------------------------------------------------- threads
static int CondTimedWait(pthread_cond_t *cond, pthread_mutex_t *mutex, const struct timespec *until) {
  if (!until || !SRDateIsVirtual(SR_CALLER)) {   // until: a date
    return pthread_cond_timedwait(cond, mutex, until);
  }
  int64_t left = until->tv_sec * 1000000000ll + until->tv_nsec - (int64_t)(SRClockNow() * 1e9);
  struct timespec relative = { MAX(left, 0) / 1000000000, MAX(left, 0) % 1000000000 };
  return pthread_cond_timedwait_relative_np(cond, mutex, &relative);
}

// The app's own sleeps take the app's time (Thread.sleep comes from Foundation); a library's take real time, and the
// clock waits for them. One that jumps skips those of a second or more: XCUIAutomation sleeps that long after each launch.
static bool SleepsVirtually(const void *caller, double ns) {
  static const void *foundation;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    foundation = (__bridge const void *)NSThread.class;
  });
  if (!gClockOn) {
    return false;
  }
  if (SRImageOf(caller) == SRImageApp || (ns >= 1e9 && Jumping() && IsVirtual(caller))) {
    return true;
  }
  Dl_info a, b;
  return dladdr(caller, &a) && dladdr(foundation, &b) && a.dli_fbase == b.dli_fbase;
}
// Foundation sleeps again for what is left, be it less than a nanosecond, until its time has come: so for a tick at least.
static void Sleep(uint64_t due, const void *caller) {
  uint64_t least = SRImageOf(caller) == SRImageApp ? 0 : SRVirtualNow() + 1;
  WaitUntilDue(dispatch_semaphore_create(0), MAX(due, least), caller);
}
static int NanoSleep(const struct timespec *time, struct timespec *left) {
  double ns = time ? time->tv_sec * 1e9 + time->tv_nsec : 0;
  if (time && SleepsVirtually(SR_CALLER, ns)) {
    Sleep(SRVirtualNow() + SRTicks(ns), SR_CALLER);
    return 0;
  }
  dispatch_block_t done = gClockOn && time && time->tv_sec < 1 ? SRClockHold("sleep", 1) : nil;
  int r = nanosleep(time, left);
  if (done) {
    done();
  }
  return r;
}
static int USleep(useconds_t us) {
  if (SleepsVirtually(SR_CALLER, us * 1e3)) {
    Sleep(SRVirtualNow() + SRTicks(us * 1e3), SR_CALLER);
    return 0;
  }
  dispatch_block_t done = gClockOn && us < 1000000 ? SRClockHold("sleep", 1) : nil;
  int r = usleep(us);
  if (done) {
    done();
  }
  return r;
}
static unsigned SleepSeconds(unsigned seconds) {
  if (SleepsVirtually(SR_CALLER, seconds * 1e9)) {
    Sleep(SRVirtualNow() + SRTicks(seconds * 1e9), SR_CALLER);
    return 0;
  }
  return sleep(seconds);
}
static kern_return_t WaitUntil(uint64_t deadline) {
  if (SleepsVirtually(SR_CALLER, SRNanoseconds(deadline - MIN(deadline, SRVirtualNow())))) {
    Sleep(deadline, SR_CALLER);
    return KERN_SUCCESS;
  }
  if (!IsVirtual(SR_CALLER)) {
    return mach_wait_until(deadline);
  }
  uint64_t now = SRVirtualNow();
  return mach_wait_until(SRRealNow() + (deadline > now ? deadline - now : 0));
}

SR_INTERPOSERS interposers[] = {
  SR_INTERPOSE(MKTimerArm, mk_timer_arm),
  SR_INTERPOSE(MKTimerArmLeeway, mk_timer_arm_leeway),
  SR_INTERPOSE(MKTimerCancel, mk_timer_cancel),
  SR_INTERPOSE(MKTimerDestroy, mk_timer_destroy),
  SR_INTERPOSE(DispatchTime, dispatch_time),
  SR_INTERPOSE(DispatchWallTime, dispatch_walltime),
  SR_INTERPOSE(SetTimer, dispatch_source_set_timer),
  SR_INTERPOSE(DispatchAfter, dispatch_after),
  SR_INTERPOSE(DispatchAfterF, dispatch_after_f),
  SR_INTERPOSE(SemaphoreWait, dispatch_semaphore_wait),
  SR_INTERPOSE(GroupWait, dispatch_group_wait),
  SR_INTERPOSE(BlockWait, dispatch_block_wait),
  SR_INTERPOSE(CondTimedWait, pthread_cond_timedwait),
  SR_INTERPOSE(NanoSleep, nanosleep),
  SR_INTERPOSE(USleep, usleep),
  SR_INTERPOSE(SleepSeconds, sleep),
  SR_INTERPOSE(WaitUntil, mach_wait_until),
};

// ---------------------------------------------------------------- firing
static void WaitForMessage(mach_port_t port, mach_port_seqno_t before) {   // the kernel sends it from a thread of its own
  for (int i = 0; i < 2000; i++) {
    mach_port_status_t s;
    mach_msg_type_number_t n = MACH_PORT_RECEIVE_STATUS_COUNT;
    if (mach_port_get_attributes(mach_task_self(), port, MACH_PORT_RECEIVE_STATUS, (mach_port_info_t)&s, &n) != KERN_SUCCESS ||
        s.mps_msgcount || s.mps_seqno != before) {
      return;
    }
    usleep(20);
  }
}
static void Fire(SRTimer *t) {   // with gLock held
  switch (t->kind) {
    case SRTimerPort: {
      mach_port_status_t s = { 0 };
      mach_msg_type_number_t n = MACH_PORT_RECEIVE_STATUS_COUNT;
      BOOL waits = SRClockSkipsWaits() &&
                    mach_port_get_attributes(mach_task_self(), t->port, MACH_PORT_RECEIVE_STATUS, (mach_port_info_t)&s, &n) == KERN_SUCCESS;
      mk_timer_arm(t->port, 1);
      if (waits) {
        WaitForMessage(t->port, s.mps_seqno);
      }
      break;
    }
    case SRTimerSource: {
      dispatch_source_t source = t->source;
      if (!source || dispatch_source_testcancel(source)) {
        break;
      }
      dispatch_source_set_timer(source, DISPATCH_TIME_NOW, DISPATCH_TIME_FOREVER, 0);
      if (t->interval) {
        uint64_t now = SRVirtualNow(), missed = now > t->due ? (now - t->due) / t->interval : 0;
        t->due += (missed + 1) * t->interval;
        t->wall = 0;
        Insert(t);
      }
      break;
    }
    case SRTimerAfter:
      dispatch_async(t->queue, t->block);
      // whatever the block holds may go with it, so the last reference goes where dispatch would let go of it
      dispatch_async_f(t->queue, (void *)CFBridgingRetain(t->block), (dispatch_function_t)CFRelease);
      break;
    case SRTimerWait:
      dispatch_semaphore_signal(t->wake);
      break;
    case SRTimerScript:
      gScripts--;
      dispatch_async(dispatch_get_main_queue(), t->block);
      break;
  }
}
static SRTimer *TakeFirst(void) {
  SRTimer *t = gTimers.firstObject;
  if (t) {
    RemoveAt(0);
  }
  return t;
}

// ---------------------------------------------------------------- the launch on a manual clock
// The clock passes by itself until the app has drawn something and then nothing new for a while. How far it got by then
// depends on how long the app waited for daemons, so it goes on to a round time, the same in every run.
static const double kLaunchQuiet = 0.5e9, kLaunchRound = 5e9, kLaunchMost = 20e9;   // ns
static uint64_t gLaunchStart, gLastFrameAt, gLastFrame;
static uint64_t FrameCount(void) {
  static uint64_t (*count)(void);
  if (!count) {
    const char *framework = getenv("SIMULATOR_FRAMEBUFFER_FRAMEWORK");
    void *h = framework ? dlopen(framework, RTLD_NOW | RTLD_NOLOAD) : NULL;
    count = h ? dlsym(h, "SkyRoomFBFrameCount") : NULL;
  }
  return count ? count() : 0;
}
// With gLock held and the app at rest: when the launch is over unless something is due before.
static uint64_t LaunchEnd(void) {
  uint64_t frames = FrameCount(), now = SRVirtualNow();
  if (frames != gLastFrame) {
    gLastFrame = frames;
    gLastFrameAt = now;
  }
  uint64_t most = gLaunchStart + SRTicks(kLaunchMost);
  double quiet = SRNanoseconds(gLastFrameAt - gLaunchStart) + kLaunchQuiet;
  return frames ? MIN(gLaunchStart + SRTicks(ceil(quiet / kLaunchRound) * kLaunchRound), most) : most;
}
static void EndLaunch(void) {
  gLaunching = NO;
  VLOG("launched: at rest after %.3f s of the app's time, %llu frames", SRNanoseconds(SRVirtualNow() - gLaunchStart) / 1e9, gLastFrame);
  for (dispatch_block_t block in gLaunchWaiters) {
    dispatch_async(dispatch_get_main_queue(), block);
  }
  gLaunchWaiters = nil;
}

// ---------------------------------------------------------------- the thread
// CoreAnimation isn't done with a deadline it is told of a rounding error too early, and run loops keep theirs as dates,
// doubles that are 0.1 to 0.25 us apart. Much more than that would add up where it counts its next frame from now.
static const double kLateness = 500;   // ns

static void Step(void) {   // a manual clock; gLock held, released while waiting
  if (!gScripts && !gLaunching && !gMainWaits) {
    SRTimer *first = gTimers.firstObject;
    if (first && first->due <= SRVirtualNow()) {
      Fire(TakeFirst());
    } else {
      pthread_cond_wait(&gChanged, &gLock);
    }
    return;
  }
  pthread_mutex_unlock(&gLock);
  bool moved = SRWaitForRest();
  pthread_mutex_lock(&gLock);
  SRTimer *next = gTimers.firstObject;
  if (gLaunching) {
    uint64_t end = LaunchEnd();
    // Until its first frame an app may be waiting for something we don't see (a daemon starting), so what is due later
    // than now also has to be due in real time, counted while it does nothing else.
    static uint64_t since;
    static SRTimer *waited;
    if (moved || next != waited) {
      waited = next;
      since = SRRealNow();
    }
    if (!gLastFrame && (!next || next->due > SRVirtualNow() + (SRRealNow() - since))) {
      struct timespec wait = { 0, 1000000 };
      pthread_cond_timedwait_relative_np(&gChanged, &gLock, &wait);
      return;
    }
    if (!next || next->due > end) {
      SRVirtualSet(MAX(end, SRVirtualNow()));
      EndLaunch();
      return;
    }
  }
  if (!next || (!gScripts && !gLaunching && !gMainWaits)) {
    return;
  }
  if (next->due > SRVirtualNow()) {
    SRVirtualSet(next->due + SRTicks(kLateness));
  }
  if (gDTVerbose > 1) {
    Dl_info d = { 0 };
    dladdr(next->caller, &d);
    VLOG("%.7f: kind %d, for %s, %llu frames", SRNanoseconds(SRVirtualNow()) / 1e9, next->kind, d.dli_sname ?: "?", FrameCount());
  }
  Fire(TakeFirst());
}
static const double kLeastPatience = 50e3, kMostPatience = 1e6;   // ns, between two looks at whether all are at rest
static void Pass(void) {   // a clock that runs; gLock held, released while waiting
  SRTimer *next = gTimers.firstObject;
  if (!next) {
    pthread_cond_wait(&gChanged, &gLock);
    return;
  }
  double ns = MIN(SRRealUntil(next->due), 1e15);
  if (ns > 0) {
    struct timespec wait = { (time_t)(ns / 1e9), (long)fmod(ns, 1e9) };
    pthread_cond_timedwait_relative_np(&gChanged, &gLock, &wait);
    return;
  }
  Fire(TakeFirst());
}
static void Leap(void) {   // a clock that jumps; gLock held, released while waiting
  static double patience;
  uint32_t bell = SRJumpBell();
  SRTimer *next = gTimers.firstObject;
  uint64_t now = SRVirtualNow();
  if (next && next->due <= now) {
    Fire(TakeFirst());
    return;
  }
  BOOL skips = gScripts || gAlwaysSkips;
  double ns = next ? SRNanoseconds(next->due - now) : 1e12;
  pthread_mutex_unlock(&gLock);
  if (skips && SRJump()) {
    patience = kLeastPatience;
  } else {
    patience = MIN(MAX(patience * 1.5, kLeastPatience), kMostPatience);
    SRJumpWait(bell, skips ? MIN(ns, patience) : ns);
  }
  pthread_mutex_lock(&gLock);
}
static void *Serve(void *unused) {
  pthread_setname_np("com.tabonx.skyroom.clock");
  pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
  pthread_mutex_lock(&gLock);
  for (;;) {
    @autoreleasepool {
      if (SRClockRate() == 0) {
        Step();
      } else {
        if (gLaunching) {
          EndLaunch();
        }
        Jumping() ? Leap() : Pass();
      }
    }
  }
}

void SRTimersClockChanged(void) {
  @autoreleasepool {
    pthread_mutex_lock(&gLock);
    NSArray<SRTimer *> *all = gTimers.copy;
    int64_t wallNow = SRVirtualWallNow();
    for (SRTimer *t in all) {   // those due by the wall clock, by what it says now
      if (t->wall) {
        int64_t left = t->wall - wallNow;
        t->due = SRVirtualNow() + (left > 0 ? SRTicks((double)left) : 0);
        [gTimers removeObjectIdenticalTo:t];
        Insert(t);
      }
    }
    Changed();
    pthread_mutex_unlock(&gLock);
  }
}

// ---------------------------------------------------------------- determinism.h
BOOL SRClockSkipsWaits(void) {
  return SRClockRate() == 0 || Jumping();
}
void SRClockAlwaysSkip(void) {
  pthread_mutex_lock(&gLock);
  gAlwaysSkips = YES;
  Changed();
  pthread_mutex_unlock(&gLock);
}
void SRClockAfter(double seconds, dispatch_block_t block) {
  SRTimer *t = [SRTimer new];
  t->kind = SRTimerScript;
  t->due = SRVirtualNow() + SRTicks(seconds * 1e9);
  t->block = block;
  t->caller = SR_CALLER;
  pthread_mutex_lock(&gLock);
  gScripts++;
  Insert(t);
  Changed();
  pthread_mutex_unlock(&gLock);
}
void SRClockAfterReal(double seconds, dispatch_block_t block) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}
void SRClockWhenAtRest(dispatch_block_t block) {
  pthread_mutex_lock(&gLock);
  BOOL wait = gLaunching;
  if (wait) {
    gLaunchWaiters = gLaunchWaiters ?: [NSMutableArray array];
    [gLaunchWaiters addObject:[block copy]];
  }
  pthread_mutex_unlock(&gLock);
  if (!wait && SRClockRate() == 0) {
    SRClockAfter(0, block);
  } else if (!wait) {
    block();
  }
}
NSArray<NSDictionary *> *SRClockTimers(double seconds) {
  NSMutableArray *out = [NSMutableArray array];
  pthread_mutex_lock(&gLock);
  uint64_t now = SRVirtualNow(), until = now + SRTicks(seconds * 1e9);
  for (SRTimer *t in gTimers) {
    if (t->due > until) {
      break;
    }
    if (t->kind == SRTimerScript || (t->kind == SRTimerSource && (!t->source || dispatch_source_testcancel(t->source)))) {
      continue;
    }
    Dl_info d = { 0 };
    dladdr(t->caller, &d);
    [out addObject:@{ @"in": @(t->due > now ? SRNanoseconds(t->due - now) / 1e9 : 0), @"repeats": @(t->interval != 0),
                      @"owner": d.dli_fname ? @(d.dli_fname).lastPathComponent : @"?" , @"function": d.dli_sname ? @(d.dli_sname) : @"?" }];
  }
  pthread_mutex_unlock(&gLock);
  return out;
}

void SRTimersStart(void) {
  gTimers = [NSMutableArray array];
  gPorts = [NSMutableDictionary dictionary];
  gLaunching = SRClockRate() == 0;
  gLaunchStart = gLastFrameAt = SRVirtualNow();
  pthread_t thread;
  pthread_create(&thread, NULL, Serve, NULL);
  pthread_detach(thread);
}
