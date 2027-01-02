// devices.m — `skyroom runtimes` and `devices`: what apps can run on.
#import "client.h"

static int Runtimes(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSMutableDictionary *req = [@{ @"action": @"runtimes" } mutableCopy];
  AskForRuntime(req, o);
  NSDictionary *reply = Request(req, YES);
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  if (gJSON) {
    PrintJSON(@{ @"runtimes": reply[@"runtimes"] });
    return kOK;
  }
  NSMutableArray *rows = [NSMutableArray array];
  for (NSDictionary *r in reply[@"runtimes"]) {
    [rows addObject:@[ [r[@"current"] boolValue] ? @"*" : @" ", r[@"name"], r[@"root"] ]];
  }
  PrintTable(rows);
  return kOK;
}
const Command RuntimesCommand = {
  .name = @"runtimes",
  .does = @"the installed iOS runtimes",
  .help = @"The installed iOS runtimes (* = what apps run on by default).",
  .run = Runtimes,
};

static int Devices(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSMutableDictionary *req = [@{ @"action": @"devices" } mutableCopy];
  AskForRuntime(req, o);
  NSDictionary *reply = Request(req, YES);
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  if (gJSON) {
    PrintJSON(@{ @"runtime": reply[@"runtime"], @"devices": reply[@"devices"] });
    return kOK;
  }
  Print([NSString stringWithFormat:@"%@:", reply[@"runtime"]]);
  NSMutableArray *rows = [NSMutableArray array];
  for (NSDictionary *d in reply[@"devices"]) {
    [rows addObject:@[ [d[@"default"] boolValue] ? @"*" : @" ", d[@"name"],
                       [NSString stringWithFormat:@"%@x%@ @%gx", d[@"width"], d[@"height"], [d[@"scale"] doubleValue]], d[@"identifier"] ]];
  }
  PrintTable(rows);
  return kOK;
}
const Command DevicesCommand = {
  .name = @"devices",
  .does = @"the device types to run as",
  .synopsis = @"[options]",
  .help = @"A runtime's device types (* = the default).",
  .options = OPTIONS({ @"-r, --runtime", @"<spec>", @"runtime", @"a build, version or RuntimeRoot (default: SkyRoom's)" }),
  .run = Devices,
};
