// ask — springboard=on (skyroom set): the runtime's own tccd puts the question to the user, in the app's SpringBoard
// (docs/springboard.md). It only asks: what the answer is worth later is for tcc.m to say.
#import <Foundation/Foundation.h>
#include <signal.h>
#include <sys/wait.h>
#include "springboard/springboard.h"
#include "spi.h"
#include "tcc.h"

#define TCCD "com.apple.tccd"

static pid_t gDaemon;
static xpc_connection_t gConnection;
static NSMutableSet<NSString *> *gAnswered;   // the services the daemon knows an answer for, and wouldn't ask about again

static dispatch_queue_t Queue(void) {
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    queue = dispatch_queue_create("com.tabonx.skyroom.tcc.ask", DISPATCH_QUEUE_SERIAL);
  });
  return queue;
}

static xpc_connection_t Daemon(NSString *service) {
  if (gConnection && [gAnswered containsObject:service] && SRTCCCurrentRight(service.UTF8String) == SRTCCUndetermined) {   // its answer was reset
    xpc_connection_cancel(gConnection);
    kill(gDaemon, SIGKILL);
    waitpid(gDaemon, NULL, 0);
    gConnection = NULL;
  }
  if (!gConnection) {
    gDaemon = SRSpringBoardDaemon(@TCCD);
    if (gDaemon < 0) {
      return NULL;
    }
    gAnswered = [NSMutableSet set];
    gConnection = sr_xpc_create_mach_service(TCCD, Queue(), 0);
    xpc_connection_set_event_handler(gConnection, ^(xpc_object_t event) {});
    xpc_connection_activate(gConnection);
  }
  return gConnection;
}

static xpc_object_t Question(const SRTCCService *service) {
  xpc_object_t message = xpc_dictionary_create(NULL, NULL, 0), subject = xpc_dictionary_create(NULL, NULL, 0);
  xpc_dictionary_set_uint64(subject, "TCCD_MSG_CREDENTIAL_AUTHENTICATOR_TYPE_KEY", 0);
  xpc_dictionary_set_string(message, "function", "TCCAccessRequest");
  xpc_dictionary_set_string(message, "service", service->service);
  if (service->wanted) {
    xpc_dictionary_set_uint64(message, "desired_auth_value", service->wanted);
  }
  xpc_dictionary_set_string(message, "TCCD_MSG_ID", "skyroom");
  xpc_dictionary_set_uint64(message, "TCCD_MSG_SPI_VERSION", 2);
  xpc_dictionary_set_uint64(message, "TCCD_MSG_REQUEST_TYPE_KEY", 0);
  xpc_dictionary_set_value(message, "TCC_MSG_REQUEST_AUTHORIZATION_SUBJECT_CREDENTIAL_DICTIONARY_KEY", subject);
  return message;
}

void SRTCCAskUser(const SRTCCService *service, xpc_object_t message, SRTCCDone answer) {
  NSString *name = @(service->service);
  SRSpringBoardAsks(YES);
  SRTCCDone done = ^(SRTCCRight right, xpc_object_t reply) {
    SRSpringBoardAsks(NO);
    answer(right, reply);
  };
  SRSpringBoardAsk(@"ready", @{}, ^(id value, NSString *error) {
    dispatch_async(Queue(), ^{
      xpc_connection_t daemon = error ? NULL : Daemon(name);
      if (!daemon) {
        fprintf(stderr, "[tcc] can't ask for %s: %s\n", service->service, error.UTF8String ?: "tccd didn't start");
        done(SRTCCUndetermined, NULL);
        return;
      }
      xpc_connection_send_message_with_reply(daemon, message ? xpc_copy(message) : Question(service), Queue(), ^(xpc_object_t reply) {
        BOOL answered = xpc_get_type(reply) == XPC_TYPE_DICTIONARY;
        SRTCCRight right = answered ? (SRTCCRight)xpc_dictionary_get_uint64(reply, "auth_value") : SRTCCUndetermined;
        if (right != SRTCCUndetermined) {
          [gAnswered addObject:name];
        }
        done(right, answered ? reply : NULL);
      });
    });
  });
}
