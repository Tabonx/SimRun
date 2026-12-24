// determinism.m — the options of `run` that make two runs alike (docs/determinism.md), as the environment variables
// determinism.dylib and app.dylib's network module read.
#import "client.h"

NSDictionary *DeterminismOptions(void) {
  return @{ @"--clock": @"clock", @"--date": @"date", @"--time-zone": @"timeZone", @"--seed": @"seed",
            @"--record": @"record", @"--replay": @"replay", @"--network": @"network" };
}

static double Number(NSString *s) {   // NAN if it isn't one
  NSScanner *scanner = [NSScanner scannerWithString:s];
  double d;
  return [scanner scanDouble:&d] && scanner.atEnd ? d : NAN;
}

// "2026-01-31", "2026-01-31T09:30[:00]", also with a zone (Z, +01:00); without one it is meant in `zone`.
static NSDate *DateFrom(NSString *s, NSTimeZone *zone) {
  NSDateFormatter *f = [NSDateFormatter new];
  f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
  f.timeZone = zone;
  for (NSString *format in @[ @"yyyy-MM-dd", @"yyyy-MM-dd'T'HH:mm", @"yyyy-MM-dd'T'HH:mm:ss", @"yyyy-MM-dd'T'HH:mmXXXXX", @"yyyy-MM-dd'T'HH:mm:ssXXXXX" ]) {
    f.dateFormat = format;
    NSDate *d = [f dateFromString:s];
    if (d) {
      return d;
    }
  }
  return nil;
}

static BOOL IsNetwork(NSString *s) {
  if ([s isEqualToString:@"offline"] || [s isEqualToString:@"slow"]) {
    return YES;
  }
  for (NSString *part in [s componentsSeparatedByString:@","]) {
    NSArray *pair = [part componentsSeparatedByString:@"="];
    if (pair.count != 2 || ![@[ @"latency", @"rate" ] containsObject:pair[0]] || !(Number(pair[1]) >= 0)) {
      return NO;
    }
  }
  return YES;
}

NSString *DeterminismVariables(NSMutableDictionary *o, NSMutableDictionary<NSString *, NSString *> *vars) {
  NSString *clock = o[@"clock"], *date = o[@"date"], *zoneName = o[@"timeZone"], *seed = o[@"seed"], *network = o[@"network"];
  if (clock && ![@[ @"manual", @"jump" ] containsObject:clock] && !(Number(clock) > 0 && Number(clock) <= 100)) {
    return [NSString stringWithFormat:@"--clock takes manual, jump or how many times faster than real time (up to 100), not %@", clock];
  }
  vars[@"CLOCK_RATE"] = clock;
  NSTimeZone *zone = zoneName ? [NSTimeZone timeZoneWithName:zoneName] : NSTimeZone.localTimeZone;
  if (!zone) {
    return [NSString stringWithFormat:@"--time-zone takes a name such as Europe/Prague or UTC, not %@", zoneName];
  }
  vars[@"TZ"] = zoneName;
  if (date) {
    NSDate *d = DateFrom(date, zone);
    if (!d) {
      return [NSString stringWithFormat:@"--date takes a date such as 2026-01-31, 2026-01-31T09:30 or 2026-01-31T09:30:00Z, not %@", date];
    }
    vars[@"CLOCK_DATE"] = [NSString stringWithFormat:@"%.0f", d.timeIntervalSince1970];
  }
  if (seed) {
    NSCharacterSet *others = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet;
    if (!seed.length || seed.length > 19 || [seed rangeOfCharacterFromSet:others].length) {
      return [NSString stringWithFormat:@"--seed takes a whole number, not %@", seed];
    }
    vars[@"RANDOM_SEED"] = seed;
    vars[@"SWIFT_DETERMINISTIC_HASHING"] = @"1";
  }
  BOOL adds = o[@"record"] && o[@"replay"] && [AbsolutePath(o[@"record"]) isEqualToString:AbsolutePath(o[@"replay"])];
  if (o[@"record"] && o[@"replay"] && !adds) {
    return @"--record and --replay go together only on the same file, which then gets the requests it doesn't have yet";
  }
  if (o[@"record"]) {
    NSString *path = AbsolutePath(o[@"record"]);
    if (![NSFileManager.defaultManager isWritableFileAtPath:path.stringByDeletingLastPathComponent]) {
      return [NSString stringWithFormat:@"--record can't write %@", path];
    }
    vars[@"NETWORK_RECORD"] = path;
  }
  if (o[@"replay"]) {
    NSString *path = AbsolutePath(o[@"replay"]);
    if (!adds && ![NSFileManager.defaultManager isReadableFileAtPath:path]) {
      return [NSString stringWithFormat:@"--replay takes a recording; there is no file at %@", path];
    }
    vars[@"NETWORK_REPLAY"] = path;
  }
  if (network && !IsNetwork(network)) {
    return [NSString stringWithFormat:@"--network takes offline, slow or latency=<ms>,rate=<kB/s>, not %@", network];
  }
  vars[@"NETWORK_CONDITIONS"] = network;
  [o removeObjectsForKeys:DeterminismOptions().allValues];
  return nil;
}
