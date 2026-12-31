// os_log doesn't ask simns anything for a message (app/system/oslog.m). With an argument: what of its words gets into its log (src/log).
#import <Foundation/Foundation.h>
#import <os/log.h>
#include <mach/mach.h>

static int MessagesSent(void) {
  task_events_info_data_t events;
  mach_msg_type_number_t count = TASK_EVENTS_INFO_COUNT;
  task_info(mach_task_self(), TASK_EVENTS_INFO, (task_info_t)&events, &count);
  return events.messages_sent;
}

extern void CFLog(int level, CFStringRef format, ...);
static os_log_t gLog;

@interface Talkative : NSObject
@end
@implementation Talkative
- (NSString *)description {
  static dispatch_once_t once;   // NSLog asks twice
  dispatch_once(&once, ^{
    os_log(gLog, "by a description");
  });
  return @"a value";
}
@end

static int Write(void) {
  gLog = os_log_create("com.example.words", "test");
  const char *secret = strdup("a secret");
  os_log(gLog, "by os_log: %{private}s", secret);
  os_log_debug(gLog, "at debug");
  os_log_info(gLog, "at info");
  os_log_error(gLog, "at error");
  os_log_fault(gLog, "at fault");
  os_log(OS_LOG_DEFAULT, "without a subsystem");
  os_log(gLog, "on two\nlines");
  NSString *much = [@"" stringByPaddingToLength:5000 withString:@"ž" startingAtIndex:0];
  os_log(gLog, "much: %{public}@ end, then %d", much, 42);
  NSLog(@"by NSLog");
  NSLog(@"by NSLog with %@", [Talkative new]);
  CFLog(4, CFSTR("by CFLog"));
  NSLog(@"Error received in message reply handler: %s", "the app's own");
  freopen("/dev/null", "w", stderr);
  os_log(gLog, "with stderr elsewhere");
  return 0;
}
int main(int argc, char **argv) {
  if (argc > 1) {
    return Write();
  }
  os_log_error(OS_LOG_DEFAULT, "the first message sets logging up");
  int before = MessagesSent();
  for (int i = 0; i < 100; i++) {
    os_log_error(OS_LOG_DEFAULT, "message %d", i);
  }
  int sent = MessagesSent() - before;
  printf("%d Mach messages for 100 log messages\n", sent);
  return sent >= 100;
}
