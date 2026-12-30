// shared.m — see shared.h.
#import "shared.h"
#import "device/environment.h"

NSString *const SRMenuBarKey = @"MenuBarItem", *const SRQuitUnusedKey = @"QuitUnusedRuns", *const SRWelcomedKey = @"Welcomed";

BOOL SRIsOn(NSString *key) {
  return ![SRDefaults() objectForKey:key] || [SRDefaults() boolForKey:key];
}

void SROpenApp(NSString *app, NSArray<NSString *> *args, void (^done)(BOOL opened)) {
  BOOL unseen = [args containsObject:@"--quiet"] || [args containsObject:@"--behind"];
  NSTask *open = [NSTask new];
  open.executableURL = [NSURL fileURLWithPath:@"/usr/bin/open"];
  open.arguments = [@[ unseen ? @"-gn" : @"-n", app, @"--args" ] arrayByAddingObjectsFromArray:args];
  const char *home = getenv("SKYROOM_PUBLISH_HOME");
  open.environment = home ? @{@"SKYROOM_PUBLISH_HOME" : @(home)} : @{};
  open.terminationHandler = ^(NSTask *task) {
    dispatch_async(dispatch_get_main_queue(), ^{
      done(!task.terminationStatus);
    });
  };
  if (![open launchAndReturnError:nil]) {
    done(NO);
  }
}
void SROpenInterface(NSArray<NSString *> *args) {
  SROpenApp(SRAppBundle().bundlePath, args, ^(BOOL opened){
                                      });
}

NSAlert *SRAlert(NSString *title, NSString *text) {
  NSAlert *alert = [NSAlert new];
  alert.messageText = title;
  alert.informativeText = text;
  alert.window.preventsApplicationTerminationWhenModal = NO;
  return alert;
}
NSAlert *SRDeletingAlert(NSString *title, NSString *text, NSString *verb, NSString *instead) {
  NSAlert *alert = SRAlert(title, text);
  NSButton *delete = [alert addButtonWithTitle:verb];
  delete.hasDestructiveAction = YES;
  delete.keyEquivalent = @"";
  if (instead) {
    [alert addButtonWithTitle:instead].keyEquivalent = @"\r";
  }
  NSButton *cancel = [alert addButtonWithTitle:@"Cancel"];
  if (!instead) {
    cancel.keyEquivalent = @"\r";
    NSButton *escape = [NSButton buttonWithTitle:@"" target:cancel action:@selector(performClick:)]; // a button has one key
    escape.keyEquivalent = @"\e";
    escape.frame = NSZeroRect;
    escape.accessibilityElement = NO;
    [alert.window.contentView addSubview:escape];
  }
  return alert;
}
