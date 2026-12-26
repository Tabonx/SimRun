#import "presentation.h"
#import "running/running.h"

NSString *SRCount(NSUInteger count, NSString *noun) {
  return [NSString stringWithFormat:@"%lu %@%@", (unsigned long)count, noun, count == 1 ? @"" : @"s"];
}
NSString *SRTotal(NSArray<SRThing *> *runs) {
  uint64_t bytes = 0;
  for (SRThing *t in runs) {
    bytes += t.memory;
  }
  return SRDescribeMemory(bytes);
}
BOOL SRCanQuit(NSArray<SRThing *> *runs) {
  for (SRThing *t in runs) {
    if (t.canQuit) {
      return YES;
    }
  }
  return NO;
}
NSString *SRQuitLabel(NSArray<SRThing *> *runs) {
  if (runs.count == 1) {
    return runs.firstObject.quitTitle;
  }
  for (SRThing *t in runs) {
    if (t.canQuit && (t.needsConfirmation || t.overdue)) {
      return @"Quit…";
    }
  }
  return @"Quit";
}
NSString *SRQuitTitle(NSArray<SRThing *> *runs) {
  NSUInteger simulators = 0;
  for (SRThing *t in runs) {
    simulators += t.simulator;
  }
  NSMutableArray *parts = [NSMutableArray array];
  if (runs.count > simulators) {
    [parts addObject:[@"Quit " stringByAppendingString:SRCount(runs.count - simulators, @"Run")]];
  }
  if (simulators) {
    [parts addObject:[@"Shut Down " stringByAppendingString:SRCount(simulators, @"Simulator")]];
  }
  return [parts componentsJoinedByString:@" and "];
}
NSArray *SRSortedRuns(NSArray *runs) {
  return [runs sortedArrayUsingDescriptors:@[
    [NSSortDescriptor sortDescriptorWithKey:@"simulator"
                                  ascending:YES],
    [NSSortDescriptor sortDescriptorWithKey:@"checkout"
                                  ascending:YES
                                   selector:@selector(localizedStandardCompare:)],
    [NSSortDescriptor sortDescriptorWithKey:@"checkoutKey"
                                  ascending:YES],
    [NSSortDescriptor sortDescriptorWithKey:@"name"
                                  ascending:YES
                                   selector:@selector(localizedStandardCompare:)],
    [NSSortDescriptor sortDescriptorWithKey:@"info.started"
                                  ascending:YES],
    [NSSortDescriptor sortDescriptorWithKey:@"identifier"
                                  ascending:YES],
  ]];
}

@implementation SRThing (Presentation)
- (NSString *)name {
  return self.info[@"title"] ?: self.info[@"name"] ?
                                                   : @"App";
}
- (NSString *)checkout {
  return self.simulator ? @"Simulator" : SRRunPlace(self.info, @[]) ?
                                                                    : @"No checkout";
}
- (NSString *)checkoutKey {
  return [NSString stringWithFormat:@"%@\n%@", self.checkout, self.info[@"folder"] ?: self.userFolder ?
                                                                                                      : @""];
}
- (NSString *)profile {
  return self.info[@"profile"] ?: @"Default";
}
- (NSString *)device {
  NSString *device = self.info[@"device"], *os = [self.info[@"runtime"] componentsSeparatedByString:@" ("].firstObject;
  return device && os ? [NSString stringWithFormat:@"%@, %@", device, os] : device ?
                                                                        : os       ?
                                                                                   : @"";
}
- (NSString *)ownerText {
  return self.agent ? @"an agent" : @"you";
}
- (NSString *)details {
  if (self.simulator) {
    return [NSString stringWithFormat:@"%@, %@, %@", self.name, self.device, self.info[@"udid"]];
  }
  NSNumber *server = self.info[@"server"] ?: self.group.server[@"pid"];
  return [NSString stringWithFormat:@"%@, %@ · %@ · %@ · Server %@", self.name, self.checkout, self.profile, self.device, server];
}
- (BOOL)matches:(NSString *)search {
  return !search.length || [self.details localizedCaseInsensitiveContainsString:search] || [self.userFolder localizedCaseInsensitiveContainsString:search];
}
- (NSString *)subtitleAmong:(NSArray<SRThing *> *)runs {
  if (self.simulator) {
    return self.device;
  }
  NSString *line = SRRunPlace(self.info, [runs valueForKey:@"info"]) ?: self.checkout;
  if (self.info[@"branch"] && [line hasPrefix:[self.checkout stringByAppendingString:@" · "]]) {
    return [self.info[@"branch"] stringByAppendingString:[line substringFromIndex:self.checkout.length]];
  }
  return line;
}
- (NSString *)quitTitle {
  return self.overdue ? @"Force Quit…" : self.simulator       ? @"Shut Down"
                                     : self.needsConfirmation ? @"Quit…"
                                                              : @"Quit";
}
- (NSString *)statusWithSymbol:(NSString **)symbol tint:(NSColor **)tint {
  *tint = NSColor.secondaryLabelColor;
  if (self.state == SRThingEnded) {
    if ([self.info[@"crashed"] boolValue]) {
      *symbol = @"xmark.octagon.fill";
      *tint = NSColor.systemRedColor;
      return @"Crashed";
    }
    *symbol = @"circle";
    return @"Ended";
  }
  if (!self.group.answers || self.overdue || self.problem) {
    *symbol = @"exclamationmark.triangle.fill";
    *tint = NSColor.systemRedColor;
    return !self.group.answers ? @"Doesn’t answer" : self.overdue ? @"Doesn’t quit"
                                                                  : self.problem;
  }
  *symbol = nil;
  if (self.state == SRThingStopping) {
    return self.simulator ? @"Shutting down…" : @"Quitting…";
  }
  if (self.state == SRThingBooting || [self.info[@"ready"] isEqual:@NO]) {
    return @"Starting…";
  }
  if (self.leftBehind) {
    *symbol = @"moon.zzz.fill";
    *tint = NSColor.systemOrangeColor;
    return [@"Unused " stringByAppendingString:SRDescribeDuration(self.unused)];
  }
  if ([self.info[@"suspended"] boolValue]) {
    *symbol = @"circle.lefthalf.filled";
    return @"In background";
  }
  if (self.inUse) {
    *symbol = @"circle.fill";
    *tint = NSColor.systemGreenColor;
    return @"In use";
  }
  *symbol = @"circle.dotted";
  return [@"Idle " stringByAppendingString:SRDescribeDuration(self.unused)];
}
@end
