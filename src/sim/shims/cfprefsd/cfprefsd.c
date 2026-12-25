// cfprefsd.dylib — loaded into cfprefsd (simns inserts it: SIMNS_DAEMON_INSERT). For the preferences of an app group
// cfprefsd itself asks containermanagerd where the group is. A named profile has its own (common/groups.h), and the message
// names the data container of the app it is from just before.
#include <stdlib.h>
#include <string.h>
#include <xpc/xpc.h>
#include "groups.h"

static _Thread_local char *gClient;

static const char *my_xpc_dictionary_get_string(xpc_object_t d, const char *key) {
  const char *value = xpc_dictionary_get_string(d, key);
  if (!strcmp(key, "CFPreferencesContainer")) {
    free(gClient);
    gClient = value ? strdup(value) : NULL;
  }
  return value;
}
static const char *my_container_get_path(void *container) {
  return SRGroupContainerPath(gClient, container);
}

__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *n, *o;
} interposers[] = {
  { (const void *)my_xpc_dictionary_get_string, (const void *)xpc_dictionary_get_string },
  { (const void *)my_container_get_path, (const void *)container_get_path },
};
