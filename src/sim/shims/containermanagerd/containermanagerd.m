// containermanagerd.dylib — loaded into containermanagerd, the container manager
// (simns inserts it: SIMNS_DAEMON_INSERT).
//
// SkyRoom keeps each app's data container in containermanagerd's folder for them (<data>/Containers/Data/Application/
// <bundle ID>, environment.m), none of them made by containermanagerd, which deletes such a directory (moves it to
// Library/Caches/com.apple.containermanagerd/Dead/, then removes it) in two places:
//   * when it starts (-[MCMClientConnection rebootContainerManagerSetup]), -_cleanupOrphanedDataForDirectories:
//     containerClass:forUserIdentity: deletes every directory in a container class's folder that it has no record of;
//   * when it scans a class's folder (-[MCMContainerClassCache _queue_syncWithDisk]), a container directory without its
//     metadata (.com.apple.mobile_container_manager.metadata.plist) is corrupt: -_handleUnrecoverableCorruptContainerPath:
//     deletes it.
// Every app's data was deleted whenever containermanagerd started, which an app group or an NSFileCoordinator
// (filecoordinationd) brings about. Both are skipped.
//
// Each runtime's containermanagerd also gets a database of its own (Library/MobileContainerManager/references.sqlite3, what
// it knows of code signatures): it opens it for itself alone, and with apps on two runtimes the second crashed at every start.
#import <Foundation/Foundation.h>
#import "../../common/hook.h"
#import <objc/runtime.h>

#define LOG(fmt, ...) fprintf(stderr, "[containermanagerd.dylib] " fmt "\n", ##__VA_ARGS__)

__attribute__((constructor)) static void Init(void) {
  // Without these methods nothing would keep containermanagerd from deleting apps' data: it doesn't run then, and app groups don't work.
  if (!SRReplace(objc_getClass("MCMClientConnection"), sel_registerName("_cleanupOrphanedDataForDirectories:containerClass:forUserIdentity:"),
                 ^id(id connection, id directories, unsigned long long containerClass, id user) {
                   LOG("not cleaning up orphaned data (container class %llu): SkyRoom's app containers are there", containerClass);
                   return nil;
                 }) ||
      !SRReplace(objc_getClass("MCMContainerClassCache"), sel_registerName("_handleUnrecoverableCorruptContainerPath:"), ^id(id cache, id path) {
        LOG("not deleting %s, which has no container metadata: a SkyRoom app container", [[path description] UTF8String]);
        return nil;
      })) {
    LOG("containermanagerd would delete apps' data, so it is not run");
    _exit(1);
  }

  NSString *build = NSProcessInfo.processInfo.environment[@"SIMULATOR_RUNTIME_BUILD_VERSION"];
  SEL open = sel_registerName("initWithURL:queue:error:");
  __block id (*original)(id, SEL, NSURL *, id, NSError **) = NULL;
  if (build) {
    SRInstall(objc_getClass("MCMSQLiteDB"), open, SRSave(original), ^id(id db, NSURL *url, id queue, NSError **error) {
      NSString *name = [NSString stringWithFormat:@"%@-%@", url.lastPathComponent.stringByDeletingPathExtension, build];
      NSURL *own = [[url.URLByDeletingLastPathComponent URLByAppendingPathComponent:name] URLByAppendingPathExtension:url.pathExtension];
      return original(db, open, own, queue, error);
    });
  }
  if (!original) {
    LOG("no database for this runtime alone: containermanagerd doesn't run on two runtimes at once");
  }
}
