// log.m — NSLog writes to stderr, Logger and os_log only to the system's log. Here what the app writes with them goes to its log in
// SkyRoom too, but not what frameworks of the system do. The host sets OS_ACTIVITY_TOOLS_PRIVACY and OS_ACTIVITY_TOOLS_OVERSIZE for it:
// without them libtrace has `<private>` for values and cuts a message after 1 KB, not always with a mark.
#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <os/log.h>
#include <pthread.h>
#include <sys/time.h>
#include "log.h"

typedef struct {
  uint64_t trace, time, thread;
  const char *imageUUID, *imagePath;
  struct timeval wall;
  struct timezone zone;
  uint64_t offset, traceOffset;
  uint32_t flags;
  const char *format;
  const void *buffer;
  size_t size;
  const void *privateData;
  size_t privateSize;
  const char *subsystem, *category;
} SRLogMessage;
_Static_assert(offsetof(SRLogMessage, format) == 0x58 && offsetof(SRLogMessage, subsystem) == 0x80, "libtrace's os_log_message_s");

typedef void (^SRLogHook)(os_log_type_t type, SRLogMessage *message);
extern SRLogHook os_log_set_hook(os_log_type_t least, SRLogHook hook);
extern char *os_log_copy_message_string(SRLogMessage *message);
extern const char *dyld_image_path_containing_address(const void *address);
extern void CFLog(int level, CFStringRef format, ...);

static int gLog = -1;   // stderr as the app got it: it may send its own elsewhere, or read it to log it
static _Thread_local const char *gPrinted;   // the format of what NSLog is printing itself

static BOOL IsSystems(const void *constant) {
  const char *path = dyld_image_path_containing_address(constant), *root = path ? strstr(path, "/RuntimeRoot/") : NULL;
  path = root ? strchr(root + 1, '/') : path;
  return path && ((!strncmp(path, "/System/", 8) && strncmp(path, "/System/Volumes/Data/", 21)) || !strncmp(path, "/usr/lib/", 9) ||
                  strstr(path, "/Contents/Developer/"));
}

static const char *LevelName(os_log_type_t type) {
  switch (type) {
    case OS_LOG_TYPE_DEBUG:
      return "debug: ";
    case OS_LOG_TYPE_INFO:
      return "info: ";
    case OS_LOG_TYPE_ERROR:
      return "error: ";
    case OS_LOG_TYPE_FAULT:
      return "fault: ";
    default:
      return "";
  }
}

static void Print(os_log_type_t type, SRLogMessage *m) {
  BOOL xcodes = m->subsystem && !strcmp(m->subsystem, "com.apple.Previews.StubExecutor");   // the main function of a debug build
  if (m->format == gPrinted || xcodes || IsSystems(m->format)) {
    return;
  }
  // not localtime and strftime: in the Simulator each would ask simns for the time zone, for every message
  CFTimeZoneRef zone = CFTimeZoneCopyDefault();
  CFGregorianDate d = CFAbsoluteTimeGetGregorianDate(CFAbsoluteTimeGetCurrent(), zone);
  CFRelease(zone);
  char from[256] = "";
  if (m->subsystem) {
    snprintf(from, sizeof from, "[%s:%s] ", m->subsystem, m->category ?: "");
  }
  uint64_t thread = 0;
  pthread_threadid_np(NULL, &thread);
  char *text = os_log_copy_message_string(m), *line = NULL;
  int length = asprintf(&line, "%d-%02d-%02d %02d:%02d:%06.3f %s[%d:%llu] %s%s%s\n", d.year, d.month, d.day, d.hour, d.minute, floor(d.second * 1e3) / 1e3,
                        getprogname(), getpid(), thread, from, LevelName(type), text ?: m->format);
  if (length > 0) {
    write(gLog, line, length);   // at once, so that no other thread's comes between
  }
  free(line);
  free(text);
}

void SRLogStart(void) {
  if (!getenv("OS_ACTIVITY_DT_MODE")) {   // else libtrace prints all there is
    gLog = fcntl(STDERR_FILENO, F_DUPFD_CLOEXEC, 200);   // not among the first, which an app may close
    os_log_set_hook(OS_LOG_TYPE_DEBUG, ^(os_log_type_t type, SRLogMessage *message) {
      Print(type, message);
    });
  }
}

// ---------------------------------------------------------------- NSLog and CFLog
// Frameworks of macOS complain with them about services that SkyRoom keeps from an app. The app's own words are never held back: the
// format has to be a constant of the system's.
static BOOL IsAboutService(CFStringRef format) {
  static NSString *const kComplaints[] = {
    @"Connection Invalid error for service %s.",
    @"Error received in message reply handler: %s",
    @"%s: an error occurred while attempting to obtain endpoint for listener",
    @"Spell server connection ",
  };
  if (!format || getenv("OS_ACTIVITY_DT_MODE") || !IsSystems(format)) {
    return NO;
  }
  for (size_t i = 0; i < sizeof kComplaints / sizeof *kComplaints; i++) {
    if ([(__bridge NSString *)format hasPrefix:kComplaints[i]]) {
      return YES;
    }
  }
  return NO;
}

static const char *Characters(CFStringRef format) {
  return format ? CFStringGetCStringPtr(format, kCFStringEncodingASCII) : NULL;
}

static void Logv(NSString *format, va_list values) {
  if (IsAboutService((__bridge CFStringRef)format)) {
    return;
  }
  const char *outer = gPrinted;   // a value's description may log too
  gPrinted = Characters((__bridge CFStringRef)format);
  NSLogv(format, values);
  gPrinted = outer;
}
static void Log(NSString *format, ...) {
  va_list values;
  va_start(values, format);
  Logv(format, values);
  va_end(values);
}
static void CLog(int level, CFStringRef format, ...) {
  if (IsAboutService(format)) {
    return;
  }
  va_list values;
  va_start(values, format);
  CFStringRef text = CFStringCreateWithFormatAndArguments(NULL, NULL, format, values);
  va_end(values);
  const char *outer = gPrinted;
  gPrinted = Characters(CFSTR("%@"));
  CFLog(level, CFSTR("%@"), text);
  gPrinted = outer;
  CFRelease(text);
}
__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *n, *o;
} interposers[] = {
  { (const void *)Log, (const void *)NSLog },
  { (const void *)Logv, (const void *)NSLogv },
  { (const void *)CLog, (const void *)CFLog },
};
