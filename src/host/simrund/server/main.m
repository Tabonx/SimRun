// main.m — starts the server (simrund.m).
#import "server.h"

int main(int argc, char **argv) {
  @autoreleasepool {
    if (!strcmp(strrchr(argv[0], '/') ? strrchr(argv[0], '/') + 1 : argv[0], "simrun")) {
      fprintf(stderr, "simrun: this is the app, which the disk finds under both names; the command is %s\n",
              [SRAppBundle().bundlePath stringByAppendingPathComponent:@"Contents/Helpers/simrun"].fileSystemRepresentation);
      return 2;
    }
    SRMode mode = SRModeGUI;
    NSMutableArray *rest = [NSMutableArray array];
    if (argc >= 2 && !strcmp(argv[1], "--serve")) {
      mode = SRModeServe;
      NSString *server = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/Helpers/SimRun.app/Contents/MacOS/SimRun"];
      if (access(server.fileSystemRepresentation, X_OK) == 0) {
        argv[0] = strdup(server.fileSystemRepresentation);
        execv(argv[0], argv);
      }
    } else {
      for (int i = 1; i < argc; i++) {   // GUI: app bundles to open; skip LaunchServices/AppKit flags (-psn_…, -NSFoo YES)
      if (argv[i][0] == '-') {
        if (strncmp(argv[i], "-psn_", 5) && i + 1 < argc && argv[i + 1][0] != '-') {
          i++;
        }
      }
      else {
        [rest addObject:[@(argv[i]) stringByStandardizingPath]];
      }
      }
    }
    // After a crash AppKit asks whether to reopen windows, in a modal alert that a headless server shows no one and
    // waits on forever (simrun then can't connect). -ApplePersistenceIgnoreState YES, as if passed on the command line.
    if (mode == SRModeServe) {   // added to the -Key value arguments there are (tests pass settings that way)
      NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
      NSMutableDictionary *args = [[d volatileDomainForName:NSArgumentDomain] mutableCopy] ?: [NSMutableDictionary dictionary];
      args[@"ApplePersistenceIgnoreState"] = @YES;
      [d setVolatileDomain:args forName:NSArgumentDomain];
    }
    NSApplication *app = [NSApplication sharedApplication];
    // --serve: an accessory app (no Dock icon, no menu bar, never activated) until a window is shown, when the window's
    // owner (SRSession, SRLauncher) makes it a regular one
    app.activationPolicy = mode == SRModeServe ? NSApplicationActivationPolicyAccessory : NSApplicationActivationPolicyRegular;
    SRServer *server = [[SRServer alloc] initWithMode:mode args:rest];
    app.delegate = server;
    [app run];
  }
}
