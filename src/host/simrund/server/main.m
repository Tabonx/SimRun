// main.m — starts the server (simrund.m), or the interface without --serve.
#import "server.h"
#include <libgen.h>
#include <mach-o/dyld.h>

int main(int argc, char **argv) {
  @autoreleasepool {
    char path[PATH_MAX], real[PATH_MAX];
    uint32_t size = sizeof path;
    if (!strcmp(basename(argv[0]), "simrun")) {
      fprintf(stderr, "simrun: this is the app, which the disk finds under both names; the command is %s\n",
              [SRAppBundle().bundlePath stringByAppendingPathComponent:@"Contents/Helpers/simrun"].fileSystemRepresentation);
      return 2;
    }
    if (argc < 2 || strcmp(argv[1], "--serve")) {
      // tools/publish keeps a version whose folder a running process names, and the login item goes through `current`
      if (!_NSGetExecutablePath(path, &size) && realpath(path, real) && strcmp(path, real)) {
        argv[0] = real;
        execv(real, argv);
      }
      return SRRunInterface(argc, argv);
    }
    NSString *server = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/Helpers/SimRun.app/Contents/MacOS/SimRun"];
    if (access(server.fileSystemRepresentation, X_OK) == 0) {
      argv[0] = strdup(server.fileSystemRepresentation);
      execv(argv[0], argv);
    }
    // After a crash AppKit asks whether to reopen windows, in a modal alert that a headless server shows no one and
    // waits on forever (simrun then can't connect). -ApplePersistenceIgnoreState YES, as if passed on the command line.
    // Added to the -Key value arguments there are (tests pass settings that way).
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *args = [[d volatileDomainForName:NSArgumentDomain] mutableCopy] ?: [NSMutableDictionary dictionary];
    args[@"ApplePersistenceIgnoreState"] = @YES;
    [d setVolatileDomain:args forName:NSArgumentDomain];
    NSApplication *app = [NSApplication sharedApplication];
    // no Dock icon, no menu bar, never activated, until a window is shown (window.h)
    app.activationPolicy = NSApplicationActivationPolicyAccessory;
    SRServer *delegate = [SRServer new];
    app.delegate = delegate;
    [app run];
  }
}
