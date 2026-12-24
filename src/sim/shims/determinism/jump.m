// jump.m — a clock that jumps (internal.h, docs/determinism.md): it runs as the Mac's, but while a script or a test waits
// and nobody has anything to do before the next timer, it goes straight to that.
//
// "Nobody" is every process on this clock. They share a page of memory with what each waits for and by how much the clock
// is ahead. The one with the script or the tests watches them all: the kernel says how many threads of a process run and
// how often it switched between them, in half a microsecond and without a port. A message or a signal makes the thread it
// is for runnable at once, so with no thread running and nothing awaited from outside (rest.m), only a timer can start
// anything.
#import "internal.h"
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <sys/mman.h>
#include <unistd.h>

// <libproc.h>, which the Simulator's SDK leaves out
struct proc_taskinfo {
  uint64_t memory[2], times[4];
  int32_t policy, counts[7], switches, threads, running, priority;
};
_Static_assert(sizeof(struct proc_taskinfo) == 96, "proc_taskinfo");
extern int proc_pidinfo(int pid, int flavor, uint64_t arg, void *buffer, int size);
enum { PROC_PIDTASKINFO = 4 };

const int kHolds = 256;
typedef struct {
  _Atomic pid_t pid;
  _Atomic uint32_t bell;
  _Atomic uint64_t next;
  _Atomic int32_t aside;
  _Atomic uint64_t holds[256];
} SRProcess;
typedef struct {
  _Atomic uint64_t jumped;
  SRProcess processes[31];
} SRShared;
static const int kProcesses = sizeof((SRShared *)0)->processes / sizeof(SRProcess);

bool gJumps;
static SRShared *gShared;
static SRProcess *gMine;
static _Atomic uint64_t gOwnHolds[256];
_Atomic uint64_t *gHolds = gOwnHolds;

// The kernel's futex, also between processes.
extern int __ulock_wait(uint32_t operation, void *address, uint64_t value, uint32_t microseconds);
extern int __ulock_wake(uint32_t operation, void *address, uint64_t value);
enum { kCompareAndWaitShared = 3, kWakeAll = 0x100, kNoErrno = 0x01000000 };

static SRProcess *Join(pid_t pid) {
  for (int i = 0; i < kProcesses; i++) {
    SRProcess *p = &gShared->processes[i];
    pid_t there = atomic_load(&p->pid);
    bool gone = there && kill(there, 0) && errno == ESRCH;
    if ((!there || gone) && atomic_compare_exchange_strong(&p->pid, &there, pid)) {
      atomic_store(&p->next, UINT64_MAX);
      atomic_store(&p->aside, 0);
      for (int h = 0; h < kHolds; h++) {
        atomic_store(&p->holds[h], 0);
      }
      return p;
    }
  }
  return NULL;
}
void SRJumpStart(void) {
  const char *path = getenv("CLOCK_SHARED");
  int fd = path ? open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0600) : -1;
  if (fd >= 0) {
    ftruncate(fd, sizeof(SRShared));
  }
  void *p = mmap(NULL, sizeof(SRShared), PROT_READ | PROT_WRITE, fd >= 0 ? MAP_SHARED : MAP_ANON | MAP_PRIVATE, fd, 0);
  if (fd >= 0) {
    close(fd);
  }
  if (p == MAP_FAILED) {
    gJumps = false;
    return;
  }
  gShared = p;
  gMine = Join(getpid());
  if (!gMine) {
    gJumps = false;
    return;
  }
  gHolds = gMine->holds;
}
void SRClockWatch(pid_t pid, BOOL on) {
  SRProcess *known = NULL;
  for (int i = 0; gMine && i < kProcesses && !known; i++) {
    known = atomic_load(&gShared->processes[i].pid) == pid ? &gShared->processes[i] : NULL;
  }
  if (known && !on) {
    atomic_store(&known->pid, 0);
  } else if (gMine && !known && on) {
    Join(pid);
  }
}

uint64_t SRJumped(void) {
  return atomic_load(&gShared->jumped);
}
void SRJumpNext(uint64_t due) {
  atomic_store(&gMine->next, due);
}
static void Ring(SRProcess *p) {
  atomic_fetch_add(&p->bell, 1);
  __ulock_wake(kCompareAndWaitShared | kWakeAll | kNoErrno, &p->bell, 0);
}
void SRJumpRing(void) {
  Ring(gMine);
}
uint32_t SRJumpBell(void) {
  return atomic_load(&gMine->bell);
}
void SRJumpWait(uint32_t bell, double ns) {
  __ulock_wait(kCompareAndWaitShared | kNoErrno, &gMine->bell, bell, (uint32_t)MIN(MAX(ns / 1e3, 1), 1e9));
}

// SwiftUI has AttributeGraph work out how to compare its views' types ahead of need, for a second or more after the launch.
// Nothing waits for that, so neither does the clock.
extern const struct mach_header *dyld_image_header_containing_address(const void *address);
static void AsyncF(dispatch_queue_t queue, void *context, dispatch_function_t work) {
  static const struct mach_header *graph;
  static dispatch_once_t once;
  if (!gMine) {
    dispatch_async_f(queue, context, work);
    return;
  }
  dispatch_once(&once, ^{
    void *f = dlsym(RTLD_DEFAULT, "AGGraphCreate");
    graph = f ? dyld_image_header_containing_address(f) : NULL;
  });
  if (!graph || dyld_image_header_containing_address((const void *)work) != graph) {
    dispatch_async_f(queue, context, work);
    return;
  }
  dispatch_async(queue, ^{
    atomic_fetch_add(&gMine->aside, 1);
    work(context);
    atomic_fetch_sub(&gMine->aside, 1);
  });
}
SR_INTERPOSERS interposers[] = {
  SR_INTERPOSE(AsyncF, dispatch_async_f),
};

// What kept the clock from jumping, for the log: how much real time each took.
static const char *gWhy;
static void Account(bool jumped, double ahead) {
  static NSMutableDictionary<NSString *, NSNumber *> *lost;
  static uint64_t last, printed;
  static double skipped;
  static int jumps;
  uint64_t now = SRRealNow();
  double passed = SRNanoseconds(now - last) / 1e6;
  last = now;
  if (passed > 50) {   // nobody was waiting
    return;
  }
  @autoreleasepool {
    lost = lost ?: [NSMutableDictionary dictionary];
    NSString *why = jumped ? @"jumping" : @(gWhy ?: "?");
    lost[why] = @(lost[why].doubleValue + passed);
    jumps += jumped;
    skipped += ahead / 1e6;
    if (SRNanoseconds(now - printed) > 0.5e9) {
      printed = now;
      NSMutableString *line = [NSMutableString string];
      for (NSString *k in [lost keysSortedByValueUsingComparator:^(id a, id b) { return [b compare:a]; }]) {
        [line appendFormat:@", %@ %.0f", k, lost[k].doubleValue];
      }
      VLOG("%d jumps over %.0f ms; ms%s", jumps, skipped, line.UTF8String);
      [lost removeAllObjects];
      jumps = 0;
      skipped = 0;
    }
  }
}

// Whether none of them runs or waits for an answer; *switches counts how often they did, *next is their first timer.
static bool AtRest(uint64_t *switches, uint64_t *next) {
  uint64_t now = SRRealNow();
  *switches = 0;
  *next = UINT64_MAX;
  for (int i = 0; i < kProcesses; i++) {
    SRProcess *p = &gShared->processes[i];
    pid_t pid = atomic_load(&p->pid);
    if (!pid) {
      continue;
    }
    struct proc_taskinfo info;
    if (proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, sizeof info) != sizeof info) {
      atomic_compare_exchange_strong(&p->pid, &pid, 0);   // it is gone
      continue;
    }
    if (info.running > atomic_load(&p->aside) + (p == gMine ? 1 : 0)) {   // this thread
      gWhy = p == gMine ? "running" : "another process running";
      return false;
    }
    for (int h = 0; h < kHolds; h++) {
      if (atomic_load(&p->holds[h]) > now) {
        gWhy = p == gMine ? SRHoldName(h) : "another process waiting";
        return false;
      }
    }
    *switches += (uint32_t)info.switches;
    *next = MIN(*next, atomic_load(&p->next));
  }
  return true;
}

// How long all must have been at rest: a hundredth of the jump. Work handed to a dispatch queue shows in no thread until
// the kernel has made one for it, which takes some 10 us, on a busy Mac more, and a long wait is often a timeout.
static const double kLeastStillness = 20e3, kMostStillness = 2e6;   // ns
static bool Jump(double *by) {
  uint64_t before, after, next, first;
  if (!AtRest(&before, &first) || first == UINT64_MAX) {
    return false;
  }
  uint64_t now = SRRealNow(), ahead = SRJumped();
  if (first <= now + ahead) {
    return false;
  }
  double most = MIN(MAX(SRNanoseconds(first - now - ahead) / 100, kLeastStillness), kMostStillness);
  do {   // without sleeping: that would be a switch too
    if (!AtRest(&after, &next) || after != before || next != first) {
      return false;
    }
  } while (SRNanoseconds(SRRealNow() - now) < most);
  now = SRRealNow();
  if (first > now + ahead) {
    atomic_fetch_add(&gShared->jumped, first - now - ahead);
    *by = SRNanoseconds(first - now - ahead);
  }
  for (int i = 0; i < kProcesses; i++) {
    if (atomic_load(&gShared->processes[i].pid)) {
      Ring(&gShared->processes[i]);
    }
  }
  return true;
}
bool SRJump(void) {
  double by = 0;
  gWhy = NULL;
  bool jumped = Jump(&by);
  if (gDTVerbose) {
    Account(jumped, by);
  }
  return jumped;
}
