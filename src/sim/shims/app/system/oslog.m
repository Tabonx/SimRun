// oslog — with every message, libtrace asks for diagnosticd, which would show it in Console. No diagnosticd runs here,
// and libtrace doesn't remember that, so each message of an app would cost a round trip to simns.
#include <string.h>
#include <xpc/xpc.h>

typedef struct _xpc_pipe_s *xpc_pipe_t;
extern xpc_pipe_t xpc_pipe_create(const char *name, uint64_t flags);

static xpc_pipe_t PipeCreate(const char *name, uint64_t flags) {
  return name && !strcmp(name, "com.apple.diagnosticd") ? NULL : xpc_pipe_create(name, flags);
}
__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *n, *o;
} interposers[] = {
  { (const void *)PipeCreate, (const void *)xpc_pipe_create },
};
