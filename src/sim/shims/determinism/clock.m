// clock.m — the app's clock (determinism.h): what every function that tells the time answers. Interposed at the bottom,
// where libSystem reads the kernel's clocks, so whatever sits on top (Date, CACurrentMediaTime, ContinuousClock) follows.
#import "internal.h"
#include <mach-o/dyld.h>
#include <stdatomic.h>
#include <sys/time.h>

extern kern_return_t mach_get_times(uint64_t *absolute, uint64_t *continuous, struct timespec *wall);

bool gClockOn;
int gDTVerbose;
static mach_timebase_info_data_t gBase = { 1, 1 };

// virtual = v0 + (real - r0) * rate. A sequence lock: odd while it changes.
static _Atomic uint32_t gSequence;
static _Atomic uint64_t gR0, gV0;
static _Atomic double gRate = 1;
static _Atomic int64_t gWallOffset;   // the wall clock, ns since 1970, is the virtual time in ns plus this
static _Atomic bool gHeld;            // Date() stands at gHeldWall
static _Atomic int64_t gHeldWall;
static uint64_t gContinuousOffset;
static pthread_mutex_t gChange = PTHREAD_MUTEX_INITIALIZER;

uint64_t SRTicks(double ns) {
  return ns <= 0 ? 0 : (uint64_t)(ns * gBase.denom / gBase.numer);
}
double SRNanoseconds(uint64_t ticks) {
  return (double)ticks * gBase.numer / gBase.denom;
}
static int64_t NS(uint64_t ticks) {   // exactly: a double has no room for ns since 1970
  return (int64_t)((__uint128_t)ticks * gBase.numer / gBase.denom);
}

uint64_t SRRealNow(void) {
  return mach_absolute_time();   // nothing in this library is interposed
}
static uint64_t RealContinuousNow(void) {
  return mach_continuous_time();
}

// Code that spins until some time has passed would never get out of it on a manual clock. So once the clock has been read
// this often without a step, it goes on by a tick with each read.
static const uint32_t kMostReads = 500000;
static uint64_t Creep(uint32_t sequence) {
  static _Atomic uint32_t reads, step;
  if (atomic_exchange_explicit(&step, sequence, memory_order_relaxed) != sequence) {
    atomic_store_explicit(&reads, 0, memory_order_relaxed);
  }
  uint32_t n = atomic_fetch_add_explicit(&reads, 1, memory_order_relaxed);
  return n > kMostReads ? n - kMostReads : 0;
}

// What the app's time is counted from: the Mac's, and what was jumped over.
static uint64_t Now(void) {
  return SRRealNow() + (gJumps ? SRJumped() : 0);
}
uint64_t SRVirtualNow(void) {
  for (;;) {
    uint32_t s = atomic_load_explicit(&gSequence, memory_order_acquire);
    uint64_t r0 = atomic_load_explicit(&gR0, memory_order_relaxed), v0 = atomic_load_explicit(&gV0, memory_order_relaxed);
    double rate = atomic_load_explicit(&gRate, memory_order_relaxed);
    uint64_t now = rate == 0 ? r0 : Now();
    atomic_thread_fence(memory_order_acquire);
    if (!(s & 1) && s == atomic_load_explicit(&gSequence, memory_order_relaxed)) {
      if (rate == 0) {
        return v0 + Creep(s);
      }
      uint64_t passed = now > r0 ? now - r0 : 0;
      return v0 + (rate == 1 ? passed : (uint64_t)(passed * rate));
    }
  }
}
uint64_t SRRealFor(uint64_t v) {
  uint64_t now = SRVirtualNow(), real = SRRealNow();
  double rate = atomic_load(&gRate);
  if (v <= now) {
    return real;
  }
  return rate == 0 ? UINT64_MAX : real + (uint64_t)((v - now) / rate);
}
uint64_t SRBaseFor(uint64_t v) {
  return v - atomic_load(&gV0) + atomic_load(&gR0);
}
uint64_t SRVirtualContinuousOffset(void) {
  return gContinuousOffset;
}
int64_t SRVirtualWallNow(void) {
  return NS(SRVirtualNow()) + atomic_load(&gWallOffset);
}
static int64_t DateNow(void) {   // ns since 1970, as Date() has it
  return atomic_load(&gHeld) ? atomic_load(&gHeldWall) : SRVirtualWallNow();
}

static void SetState(uint64_t r0, uint64_t v0, double rate) {
  atomic_fetch_add(&gSequence, 1);
  atomic_store(&gR0, r0);
  atomic_store(&gV0, v0);
  atomic_store(&gRate, rate);
  atomic_fetch_add(&gSequence, 1);
}
void SRVirtualSet(uint64_t v) {
  pthread_mutex_lock(&gChange);
  SetState(Now(), v, atomic_load(&gRate));
  pthread_mutex_unlock(&gChange);
}

// ---------------------------------------------------------------- determinism.h
double SRClockNow(void) {
  return DateNow() / 1e9;
}
uint64_t SRClockRealNanoseconds(void) {
  return NS(SRRealNow());
}
double SRClockRate(void) {
  return atomic_load(&gRate);
}
void SRClockSetRate(double rate) {
  if (!gClockOn) {
    return;
  }
  pthread_mutex_lock(&gChange);
  SetState(Now(), SRVirtualNow(), rate);
  pthread_mutex_unlock(&gChange);
  SRTimersClockChanged();
}
void SRClockJump(double seconds) {
  if (gClockOn && seconds > 0) {
    SRVirtualSet(SRVirtualNow() + SRTicks(seconds * 1e9));
    SRTimersClockChanged();
  }
}
void SRClockSetDate(double date, BOOL hold) {
  if (!gClockOn) {
    return;
  }
  int64_t to = (int64_t)(date * 1e9);
  atomic_store(&gWallOffset, to - NS(SRVirtualNow()));
  atomic_store(&gHeldWall, to);
  atomic_store(&gHeld, hold);
  SRTimersClockChanged();
  dispatch_async(dispatch_get_main_queue(), ^{   // as after the user sets the clock in Settings
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center postNotificationName:NSSystemClockDidChangeNotification object:nil];
    [center postNotificationName:NSCalendarDayChangedNotification object:nil];
    id app = [NSClassFromString(@"UIApplication") valueForKey:@"sharedApplication"];
    [center postNotificationName:@"UIApplicationSignificantTimeChangeNotification" object:app];
  });
}

// ---------------------------------------------------------------- the functions that tell the time
bool SRDateIsVirtual(const void *caller) {
  SRImageKind kind = gClockOn ? SRImageOf(caller) : SRImageOutside;
  if (kind != SRImageScripts) {
    return kind != SRImageOutside;
  }
  char name[64] = "";   // a script's Date(), unless it is one of JavaScriptCore's own threads, which time themselves by it
  pthread_getname_np(pthread_self(), name, sizeof name);
  return !SRIsScriptHelper(name);
}
static struct timespec Timespec(int64_t ns) {
  return (struct timespec){ ns / 1000000000, ns % 1000000000 };
}

// Durations: not JavaScriptCore's own.
static bool IsVirtualDuration(const void *caller) {
  return gClockOn && SRImageOf(caller) != SRImageOutside && SRImageOf(caller) != SRImageScripts;
}

static uint64_t MachAbsoluteTime(void) {
  return IsVirtualDuration(SR_CALLER) ? SRVirtualNow() : mach_absolute_time();
}
static uint64_t ApproximateTime(void) {
  return IsVirtualDuration(SR_CALLER) ? SRVirtualNow() : mach_approximate_time();
}
static uint64_t ContinuousTime(void) {
  return IsVirtualDuration(SR_CALLER) ? SRVirtualNow() + gContinuousOffset : mach_continuous_time();
}
static uint64_t ContinuousApproximateTime(void) {
  return IsVirtualDuration(SR_CALLER) ? SRVirtualNow() + gContinuousOffset : mach_continuous_approximate_time();
}
static kern_return_t GetTimes(uint64_t *absolute, uint64_t *continuous, struct timespec *wall) {
  if (!SRDateIsVirtual(SR_CALLER)) {
    return mach_get_times(absolute, continuous, wall);
  }
  uint64_t now = SRVirtualNow();
  if (absolute) {
    *absolute = now;
  }
  if (continuous) {
    *continuous = now + gContinuousOffset;
  }
  if (wall) {
    *wall = Timespec(DateNow());
  }
  return KERN_SUCCESS;
}
static int GetTimeOfDay(struct timeval *tv, void *zone) {
  int r = gettimeofday(tv, zone);
  if (tv && SRDateIsVirtual(SR_CALLER)) {
    int64_t now = DateNow();
    *tv = (struct timeval){ now / 1000000000, (suseconds_t)(now % 1000000000 / 1000) };
  }
  return r;
}
static time_t Time(time_t *t) {
  if (!gClockOn) {
    return time(t);
  }
  struct timeval tv;
  gettimeofday(&tv, NULL);   // time() would ask the interposed one
  time_t now = SRDateIsVirtual(SR_CALLER) ? DateNow() / 1000000000 : tv.tv_sec;
  if (t) {
    *t = now;
  }
  return now;
}
// ns on `clock`; false for the clocks of CPU time, which stay the kernel's.
static bool ClockNow(clockid_t clock, int64_t *ns) {
  switch (clock) {
    case CLOCK_REALTIME:
      *ns = DateNow();
      return true;
    case CLOCK_MONOTONIC:
    case CLOCK_MONOTONIC_RAW:
    case CLOCK_MONOTONIC_RAW_APPROX:
      *ns = NS(SRVirtualNow() + gContinuousOffset);
      return true;
    case CLOCK_UPTIME_RAW:
    case CLOCK_UPTIME_RAW_APPROX:
      *ns = NS(SRVirtualNow());
      return true;
    default:
      return false;
  }
}
static int ClockGetTime(clockid_t clock, struct timespec *t) {
  int64_t ns;
  if (clock == CLOCK_REALTIME ? SRDateIsVirtual(SR_CALLER) : IsVirtualDuration(SR_CALLER)) {
    if (t && ClockNow(clock, &ns)) {
      *t = Timespec(ns);
      return 0;
    }
    return clock_gettime(clock, t);
  }
  // libsystem_c's own reads look virtual: they come from an image that isn't outside
  if (gClockOn && t) {
    if (clock == CLOCK_REALTIME) {
      struct timeval tv;
      gettimeofday(&tv, NULL);
      *t = (struct timespec){ tv.tv_sec, tv.tv_usec * 1000 };
      return 0;
    }
    if (ClockNow(clock, &ns)) {
      bool uptime = clock == CLOCK_UPTIME_RAW || clock == CLOCK_UPTIME_RAW_APPROX;
      *t = Timespec(NS(uptime ? SRRealNow() : RealContinuousNow()));
      return 0;
    }
  }
  return clock_gettime(clock, t);
}
static uint64_t ClockGetTimeNsec(clockid_t clock) {
  int64_t ns;
  if (!gClockOn || !ClockNow(clock, &ns)) {
    return clock_gettime_nsec_np(clock);
  }
  if (clock == CLOCK_REALTIME ? SRDateIsVirtual(SR_CALLER) : IsVirtualDuration(SR_CALLER)) {
    return ns;
  }
  if (clock == CLOCK_REALTIME) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return tv.tv_sec * 1000000000ull + tv.tv_usec * 1000ull;
  }
  return NS(clock == CLOCK_UPTIME_RAW || clock == CLOCK_UPTIME_RAW_APPROX ? SRRealNow() : RealContinuousNow());
}
static CFAbsoluteTime AbsoluteTimeGetCurrent(void) {
  if (SRDateIsVirtual(SR_CALLER)) {
    return DateNow() / 1e9 - kCFAbsoluteTimeIntervalSince1970;
  }
  if (gClockOn) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return tv.tv_sec + tv.tv_usec / 1e6 - kCFAbsoluteTimeIntervalSince1970;
  }
  return CFAbsoluteTimeGetCurrent();
}

SR_INTERPOSERS interposers[] = {
  SR_INTERPOSE(MachAbsoluteTime, mach_absolute_time),
  SR_INTERPOSE(ApproximateTime, mach_approximate_time),
  SR_INTERPOSE(ContinuousTime, mach_continuous_time),
  SR_INTERPOSE(ContinuousApproximateTime, mach_continuous_approximate_time),
  SR_INTERPOSE(GetTimes, mach_get_times),
  SR_INTERPOSE(GetTimeOfDay, gettimeofday),
  SR_INTERPOSE(Time, time),
  SR_INTERPOSE(ClockGetTime, clock_gettime),
  SR_INTERPOSE(ClockGetTimeNsec, clock_gettime_nsec_np),
  SR_INTERPOSE(AbsoluteTimeGetCurrent, CFAbsoluteTimeGetCurrent),
};

// A manual clock starts here, so that what depends on the absolute time (the phase of the display's refresh) is the same
// each time.
static const double kManualUptime = 1e6;

void SRClockStart(void) {
  mach_timebase_info(&gBase);
  const char *rate = getenv("CLOCK_RATE"), *date = getenv("CLOCK_DATE");
  if (!rate && !date) {
    return;
  }
  bool manual = rate && !strcmp(rate, "manual");
  gJumps = rate && !strcmp(rate, "jump");
  double speed = manual ? 0 : rate && !gJumps ? atof(rate) : 1;
  if (gJumps) {
    SRJumpStart();
  }
  struct timeval tv;
  gettimeofday(&tv, NULL);
  int64_t wall = date ? (int64_t)(atof(date) * 1e9) : tv.tv_sec * 1000000000ll + tv.tv_usec * 1000ll + NS(gJumps ? SRJumped() : 0);
  uint64_t now = Now(), start = manual ? SRTicks(kManualUptime * 1e9) : now;
  uint64_t awake = SRRealNow();   // read first: on a Mac that hasn't slept both clocks say the same
  gContinuousOffset = manual ? 0 : RealContinuousNow() - awake;
  atomic_store(&gWallOffset, wall - NS(start));
  SetState(now, start, speed);
  gClockOn = true;
  VLOG("clock from %.3f at rate %g%s", wall / 1e9, speed, gJumps ? ", jumping" : "");
}

__attribute__((constructor)) static void Start(void) {
  const char *verbose = getenv("DETERMINISM_VERBOSE");
  gDTVerbose = verbose ? MAX(atoi(verbose), 1) : 0;
  SRImagesStart();
  SRClockStart();
  if (gClockOn) {
    if (SRClockRate() == 0) {   // else SwiftUI animates on a thread of its own, racing with the main thread to the next frame
      [NSUserDefaults.standardUserDefaults registerDefaults:@{ @"com.apple.SwiftUI.DisableAsyncRendering": @YES }];
    }
    SRRestStart();
    SRTimersStart();
  }
  SRRandomStart();
}
