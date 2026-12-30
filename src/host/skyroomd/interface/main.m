// main.m — starts the interface (interface.m), or with --serve the server, which is an app of its own inside this one.
#import "interface.h"
#import "device/environment.h"
#include <libgen.h>
#include <mach-o/dyld.h>

int main(int argc, char **argv) {
  @autoreleasepool {
    NSString *helpers = [SRAppBundle().bundlePath stringByAppendingPathComponent:@"Contents/Helpers"];
    if (!strcmp(basename(argv[0]), "skyroom")) {
      fprintf(stderr, "skyroom: this is the app, which the disk finds under both names; the command is %s\n",
              [helpers stringByAppendingPathComponent:@"skyroom"].fileSystemRepresentation);
      return 2;
    }
    if (argc > 1 && !strcmp(argv[1], "--serve")) {
      argv[0] = strdup([helpers stringByAppendingPathComponent:@"SkyRoom.app/Contents/MacOS/SkyRoom"].fileSystemRepresentation);
      execv(argv[0], argv);
      perror(argv[0]);
      return 1;
    }
    // tools/publish keeps a version whose folder a running process names, and the login item goes through `current`
    char path[PATH_MAX], real[PATH_MAX];
    uint32_t size = sizeof path;
    if (!_NSGetExecutablePath(path, &size) && realpath(path, real) && strcmp(path, real)) {
      argv[0] = real;
      execv(real, argv);
    }
    return SRRunInterface(argc, argv);
  }
}
