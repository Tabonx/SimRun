// question.m — see question.h.
#import "question.h"
#import "apps/appdata.h"
#import "apps/builds.h"
#import "interface/interface.h"
#import "running/running.h"

static NSString *ShownProfile(NSString *profile) {
  return [SREnvironment normalizedProfile:profile] ?: @"Default";
}

@implementation SRDataQuestion
- (NSUInteger)runs {
  NSUInteger count = 0;
  for (NSDictionary *run in SRAskServer(_socket, @{ @"action": @"list" }, 3)[@"instances"]) {
    NSString *identifier = [run[@"bundleID"] stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    count += [identifier isEqual:_identifier] && [SREnvironment profile:run[@"profile"] isProfile:_profile];
  }
  return count;
}
- (SRDataLoss *)loss {
  return [[SRDataLoss alloc] initWithIdentifier:_identifier profile:_profile from:_state ? [SRStatesOf(_identifier) stringByAppendingPathComponent:_state] : nil];
}
- (NSString *)textFor:(SRDataLoss *)loss {
  NSDictionary *state = _state ? SRStateNamed(_state, _identifier) : nil;
  NSMutableArray *text = [NSMutableArray array], *own = [NSMutableArray array];
  if (loss.container) {
    NSDate *used = [NSFileManager.defaultManager attributesOfItemAtPath:loss.container error:nil].fileModificationDate;
    [own addObject:[NSString stringWithFormat:@"%@, last used %@,", SRDescribeMemory(SRSizeOf(loss.container)), SRDescribeDate(used)]];
  }
  NSUInteger items = 0;
  NSMutableSet *groups = [NSMutableSet set];
  for (SRPlatform platform in SRPlatforms()) {
    items += loss.keychainItems[platform].count;
    [groups addObjectsFromArray:_profile ? @[] : loss.groups[platform].allKeys];   // those of a named profile are in its container
  }
  if (items) {
    [own addObject:items == 1 ? @"1 keychain item" : [NSString stringWithFormat:@"%lu keychain items", (unsigned long)items]];
  }
  if (own.count) {
    [text addObject:[[own componentsJoinedByString:@" and "] stringByAppendingString:@" will be deleted."]];
  }
  if (groups.count) {
    NSArray *names = [groups.allObjects sortedArrayUsingSelector:@selector(compare:)];
    [text addObject:[NSString stringWithFormat:@"What is in %@ will be deleted, also for other apps that use it.", [names componentsJoinedByString:@", "]]];
  }
  [text addObject:state ? [NSString stringWithFormat:@"The state “%@” from %@, saved %@, takes its place.", _state, ShownProfile(state[@"profile"]), SRDescribeDate(state[@"savedAt"])] : @"The app starts without data."];
  NSUInteger runs = self.runs;
  if (runs) {
    [text addObject:runs == 1 ? @"The run in this profile will end." : [NSString stringWithFormat:@"The %lu runs in this profile will end.", (unsigned long)runs]];
  }
  return [text componentsJoinedByString:@"\n\n"];
}
- (void)askOn:(NSWindow *)window then:(void (^)(SRDataAnswer))done {
  SRDataLoss *loss = self.loss;
  if (loss.isNothing || (_state && !SRStateNamed(_state, _identifier))) {   // the server refuses a state that has gone
    done(SRDataReplace);
    return;
  }
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *text = [self textFor:loss];
    dispatch_async(dispatch_get_main_queue(), ^{
      NSAlert *alert = SRDeletingAlert([NSString stringWithFormat:@"%@ the data of %@ in %@?", self->_state ? @"Replace" : @"Delete", self->_name, ShownProfile(self->_profile)], text,
                                       self->_state ? @"Replace Data" : @"Delete Data", self->_offersNewProfile ? @"Run in a New Profile" : nil);
      void (^answer)(NSModalResponse) = ^(NSModalResponse response) {
        done(response == NSAlertFirstButtonReturn ? SRDataReplace : response == NSAlertSecondButtonReturn && self->_offersNewProfile ? SRDataNewProfile : SRDataCancel);
      };
      if (window) {
        [alert beginSheetModalForWindow:window completionHandler:answer];
      } else {
        [NSApp activate];
        answer([alert runModal]);
      }
    });
  });
}
@end
