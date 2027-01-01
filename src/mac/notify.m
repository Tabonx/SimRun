#import "mac.h"
#include <notify.h>

// A Darwin notification reaches every process that listens for its name: an installed copy of the app would do what this one tells its
// widgets or extensions to. notifyd doesn't ask the sandbox about most of them, so the app's own names are others in each profile.
static char *InProfile(const char *name) {
  static const char *const kOfMacOS[] = { "com.apple.", "/com.apple.", "Apple", "_", "self.", "user.uid." };   // C, as libraries start with it
  const char *home = getenv("CFFIXED_USER_HOME");
  BOOL kept = !name || !home, lock = name && !strncmp(name, "com.apple.sessionagent.", 23);   // AppKit keeps windows from accessibility while the Mac is locked
  for (size_t i = 0; !kept && !lock && i < sizeof kOfMacOS / sizeof *kOfMacOS; i++) {
    kept = !strncmp(name, kOfMacOS[i], strlen(kOfMacOS[i]));
  }
  char *own = NULL;
  if (kept || asprintf(&own, "%s:%s", name, home) < 0) {
    return name ? strdup(name) : NULL;
  }
  return own;
}
static void Free(char **own) {
  free(*own);
}
#define IN_PROFILE(name) __attribute__((cleanup(Free))) char *own = InProfile(name)

static uint32_t Post(const char *name) {
  IN_PROFILE(name);
  return notify_post(own);
}
static uint32_t ToBlock(const char *name, int *token, dispatch_queue_t queue, notify_handler_t handler) {
  IN_PROFILE(name);
  return notify_register_dispatch(own, token, queue, handler);
}
static uint32_t ToCheck(const char *name, int *token) {
  IN_PROFILE(name);
  return notify_register_check(own, token);
}
static uint32_t ToPort(const char *name, mach_port_t *port, int flags, int *token) {
  IN_PROFILE(name);
  return notify_register_mach_port(own, port, flags, token);
}
static uint32_t ToFile(const char *name, int *file, int flags, int *token) {
  IN_PROFILE(name);
  return notify_register_file_descriptor(own, file, flags, token);
}
static uint32_t ToSignal(const char *name, int signal, int *token) {
  IN_PROFILE(name);
  return notify_register_signal(own, signal, token);
}
SR_INTERPOSE(Post, notify_post)
SR_INTERPOSE(ToBlock, notify_register_dispatch)
SR_INTERPOSE(ToCheck, notify_register_check)
SR_INTERPOSE(ToPort, notify_register_mach_port)
SR_INTERPOSE(ToFile, notify_register_file_descriptor)
SR_INTERPOSE(ToSignal, notify_register_signal)
