#include "groups.h"
#include <copyfile.h>
#include <mach-o/loader.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

extern uint32_t dyld_get_active_platform(void);

char *SRGroupContainer(const char *in, const char *path, const char *group) {
  static const char kProfiles[] = "/Containers/Data/Profiles/", kMetadata[] = ".com.apple.mobile_container_manager.metadata.plist";
  const char *profiles = in ? strstr(in, kProfiles) : NULL;
  if (!profiles || !group || !strstr(path, "/Containers/Shared/AppGroup/")) {
    return strdup(path);
  }
  const char *name = strchr(profiles + strlen(kProfiles), '/');   // <bundle id>/<name>
  if (!name) {
    return strdup(path);
  }
  size_t profile = name + 1 + strcspn(name + 1, "/") - in;
  char *own, *from, *to;
  asprintf(&own, "%.*s/Library/SimRun/Shared/%s/Containers/Shared/AppGroup/%s", (int)profile, in,
           dyld_get_active_platform() == PLATFORM_WATCHOSSIMULATOR ? "watchOS" : "iOS", group);
  static const char *const kMade[] = { "Caches", "Preferences" };   // as containermanagerd does
  for (size_t i = 0; i < sizeof kMade / sizeof *kMade; i++) {
    asprintf(&to, "%s/Library/%s", own, kMade[i]);
    mkpath_np(to, 0755);
    free(to);
  }
  asprintf(&from, "%s/%s", path, kMetadata);   // it names the group, for a saved state
  asprintf(&to, "%s/%s", own, kMetadata);
  copyfile(from, to, NULL, COPYFILE_DATA | COPYFILE_EXCL);
  free(from);
  free(to);
  return own;
}

extern const char *container_get_identifier(void *container);
const char *SRGroupContainerPath(const char *in, void *container) {
  static _Thread_local char *last;
  const char *path = container_get_path(container);
  free(last);
  return last = path ? SRGroupContainer(in, path, container_get_identifier(container)) : NULL;
}
