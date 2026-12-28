// os_log doesn't ask simns anything for a message (app/system/oslog.m).
#import <Foundation/Foundation.h>
#import <os/log.h>
#include <mach/mach.h>

static int MessagesSent(void) {
  task_events_info_data_t events;
  mach_msg_type_number_t count = TASK_EVENTS_INFO_COUNT;
  task_info(mach_task_self(), TASK_EVENTS_INFO, (task_info_t)&events, &count);
  return events.messages_sent;
}
int main(void) {
  os_log_error(OS_LOG_DEFAULT, "the first message sets logging up");
  int before = MessagesSent();
  for (int i = 0; i < 100; i++) {
    os_log_error(OS_LOG_DEFAULT, "message %d", i);
  }
  int sent = MessagesSent() - before;
  printf("%d Mach messages for 100 log messages\n", sent);
  return sent >= 100;
}
