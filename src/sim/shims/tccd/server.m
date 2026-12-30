// server — tccd's XPC protocol, as far as TCC.framework's questions go. All its functions send the same message, by
// different ways: TCCAccessRequest, TCCAccessPreflight, tcc_authorization_*. The connection they make to com.apple.tccd
// is made to a listener in this process.
#include <xpc/xpc.h>
#include "server.h"

extern int proc_pidpath(int pid, void *buf, uint32_t size);

extern XPC_RETURNS_RETAINED xpc_connection_t sr_create_mach_service(const char *name, dispatch_queue_t queue, uint64_t flags) __asm("_xpc_connection_create_mach_service");

static SRTCCAnswer gAnswer;
static xpc_endpoint_t gEndpoint;

pid_t SRTCCSubject(xpc_object_t message) {
  xpc_object_t credential = xpc_dictionary_get_dictionary(message, "TCC_MSG_REQUEST_AUTHORIZATION_SUBJECT_CREDENTIAL_DICTIONARY_KEY");
  size_t size = 0;
  const audit_token_t *token = credential ? xpc_dictionary_get_data(credential, "TCCD_MSG_CREDENTIAL_AUTHENTICATOR_AUDIT_TOKEN_KEY", &size) : NULL;
  return token && size == sizeof *token ? (pid_t)token->val[5] : 0;
}

// TCCGetIdentityForCredential: which app that is
static void identify(xpc_object_t message, xpc_object_t reply) {
  char path[4096] = "";
  proc_pidpath(SRTCCSubject(message), path, sizeof path);
  NSString *app = [NSBundle bundleWithPath:@(path).stringByDeletingLastPathComponent].bundleIdentifier;
  if (app) {
    xpc_dictionary_set_uint64(reply, "TCCD_MSG_IDENTITY_TYPE_KEY", 0);   // a bundle ID
    xpc_dictionary_set_string(reply, "TCCD_MSG_IDENTITY_ID_KEY", app.UTF8String);
  }
}

static void answer(xpc_connection_t peer, xpc_object_t message) {
  xpc_object_t reply = xpc_dictionary_create_reply(message);
  if (!reply) {
    return;
  }
  if (!strcmp(xpc_dictionary_get_string(message, "function") ?: "", "TCCGetIdentityForCredential")) {
    identify(message, reply);
    xpc_connection_send_message(peer, reply);
    return;
  }
  SRTCCDone done = ^(SRTCCRight right, xpc_object_t full) {
    if (full) {
      xpc_dictionary_apply(full, ^bool(const char *key, xpc_object_t value) {
        xpc_dictionary_set_value(reply, key, value);
        return true;
      });
    }
    xpc_dictionary_set_bool(reply, "result", right >= SRTCCAllowed);
    xpc_dictionary_set_bool(reply, "preflight_unknown", right == SRTCCUndetermined);
    xpc_dictionary_set_bool(reply, "do_not_cache", true);
    xpc_dictionary_set_uint64(reply, "auth_value", right);
    xpc_connection_send_message(peer, reply);
  };
  const char *service = xpc_dictionary_get_string(message, "service");
  // a status check: by TCCAccessPreflight, or with the options of tcc_authorization_preflight
  BOOL check = xpc_dictionary_get_bool(message, "preflight") ||
               xpc_dictionary_get_uint64(message, "TCCD_MSG_MESSAGE_OPTION_REQUEST_PROMPT_POLICY_KEY") == 2;
  if (service) {
    gAnswer(@(service), !check, message, done);
  } else {
    done(SRTCCDenied, NULL);
  }
}

void SRTCCServe(SRTCCAnswer how) {
  gAnswer = how;
  dispatch_queue_t queue = dispatch_queue_create("com.tabonx.skyroom.tccd", DISPATCH_QUEUE_CONCURRENT);
  xpc_connection_t listener = xpc_connection_create(NULL, queue);
  xpc_connection_set_event_handler(listener, ^(xpc_object_t peer) {
    if (xpc_get_type(peer) != XPC_TYPE_CONNECTION) {
      return;
    }
    xpc_connection_set_target_queue(peer, queue);
    xpc_connection_set_event_handler(peer, ^(xpc_object_t message) {
      if (xpc_get_type(message) == XPC_TYPE_DICTIONARY) {
        answer(peer, message);
      }
    });
    xpc_connection_resume(peer);
  });
  xpc_connection_resume(listener);
  static xpc_connection_t kept;
  kept = listener;
  gEndpoint = xpc_endpoint_create(listener);
}

static XPC_RETURNS_RETAINED xpc_connection_t my_create_mach_service(const char *name, dispatch_queue_t queue, uint64_t flags) {
  if (!gEndpoint || !name || strcmp(name, "com.apple.tccd")) {
    return sr_create_mach_service(name, queue, flags);
  }
  xpc_connection_t connection = xpc_connection_create_from_endpoint(gEndpoint);
  xpc_connection_set_target_queue(connection, queue);
  return connection;
}
__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *new, *old;
} interposers[] = {
  { (const void *)my_create_mach_service, (const void *)sr_create_mach_service },
};
