// main.m — starts the server (skyroomd.m).
#import "server.h"

int main(int argc, char **argv) {
  @autoreleasepool {
    if (argc < 2 || strcmp(argv[1], "--serve")) {
      if (!NSBundle.mainBundle.bundleIdentifier) {
        fprintf(stderr, "skyroomd: this is SkyRoom's server without its app, and takes --serve\n");
        return 2;
      }
      SROpenInterface(@[]); // from its icon, kept in the Dock
      return 0;
    }
    // After a crash AppKit asks whether to reopen windows, in a modal alert that a headless server shows no one and
    // waits on forever (skyroom then can't connect). -ApplePersistenceIgnoreState YES, as if passed on the command line.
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
