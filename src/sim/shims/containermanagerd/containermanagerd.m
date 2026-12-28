// containermanagerd.dylib — loaded into containermanagerd, the container manager, on SimRun's iPhone and Apple Watch
// (simns inserts it: SIMNS_DAEMON_INSERT).
//
// SimRun keeps each app's data container in containermanagerd's folder for them (<data>/Containers/Data/Application/
// <bundle ID>, environment.m), none of them made by containermanagerd, which deletes such a directory (moves it to
// Library/Caches/com.apple.containermanagerd/Dead/, then removes it) in two places:
//   * when it starts (-[MCMClientConnection rebootContainerManagerSetup]), -_cleanupOrphanedDataForDirectories:
//     containerClass:forUserIdentity: deletes every directory in a container class's folder that it has no record of;
//   * when it scans a class's folder (-[MCMContainerClassCache _queue_syncWithDisk]), a container directory without its
//     metadata (.com.apple.mobile_container_manager.metadata.plist) is corrupt: -_handleUnrecoverableCorruptContainerPath:
//     deletes it.
// Every app's data was deleted whenever containermanagerd started, which an app group, an NSFileCoordinator
// (filecoordinationd) or WatchConnectivity's wcd brings about. Both are skipped.
//
// Each runtime's containermanagerd also gets a database of its own (Library/MobileContainerManager/references.sqlite3, what
// it knows of code signatures): it opens it for itself alone, and with apps on two runtimes the second crashed at every start.
#import <Foundation/Foundation.h>
#import "../../common/hook.h"
#import <objc/runtime.h>

#define LOG(fmt, ...) fprintf(stderr, "[containermanagerd.dylib] " fmt "\n", ##__VA_ARGS__)

// Replaces `sel` of `cls` with `block` (which takes self first). Without that method nothing would keep containermanagerd from
// deleting apps' data: it doesn't run then, and app groups don't work.
static void Swizzle(const char *cls, const char *sel, id block) {
  Method m = SRMethod(objc_getClass(cls), sel_registerName(sel), SRBlockTypes(block));
  if (!m) {
    LOG("no -[%s %s] in this runtime: containermanagerd would delete apps' data, so it is not run", cls, sel);
    _exit(1);
  }
  method_setImplementation(m, imp_implementationWithBlock(block));
}

__attribute__((constructor)) static void Init(void) {
  Swizzle("MCMClientConnection", "_cleanupOrphanedDataForDirectories:containerClass:forUserIdentity:",
    ^id(id connection, id directories, unsigned long long containerClass, id user) {
      LOG("not cleaning up orphaned data (container class %llu): SimRun's app containers are there", containerClass);
      return nil;
    });
  Swizzle("MCMContainerClassCache", "_handleUnrecoverableCorruptContainerPath:", ^id(id cache, id path) {
    LOG("not deleting %s, which has no container metadata: a SimRun app container", [[path description] UTF8String]);
    return nil;
  });

  Method open = SRMethod(objc_getClass("MCMSQLiteDB"), sel_registerName("initWithURL:queue:error:"), "@@:@@^@");
  const char *build = getenv("SIMULATOR_RUNTIME_BUILD_VERSION");
  if (!open || !build) {
    LOG("no database for this runtime alone: containermanagerd doesn't run on two runtimes at once");
    return;
  }
  id (*original)(id, SEL, NSURL *, id, NSError **) = (void *)method_getImplementation(open);
  NSString *suffix = [@"-" stringByAppendingString:@(build)];
  method_setImplementation(open, imp_implementationWithBlock(^id(id db, NSURL *url, id queue, NSError **error) {
    NSString *name = [url.lastPathComponent.stringByDeletingPathExtension stringByAppendingString:suffix];
    NSURL *own = [[url.URLByDeletingLastPathComponent URLByAppendingPathComponent:name] URLByAppendingPathExtension:url.pathExtension];
    return original(db, sel_registerName("initWithURL:queue:error:"), own, queue, error);
  }));
}
