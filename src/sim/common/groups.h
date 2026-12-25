// groups.h — where a named profile has its app groups (docs/architecture.md, "Data containers").
#pragma once

// The container of `group` for who has the directory `in`: `path`, the one of containermanagerd, which all default profiles
// share, or if `in` is in a named profile's data container, one there, made on first use. To be freed.
char *SRGroupContainer(const char *in, const char *path, const char *group);

// The same for libsystem_containermanager's container_get_path(). Valid until the thread's next call.
extern const char *container_get_path(void *container);
const char *SRGroupContainerPath(const char *in, void *container);
