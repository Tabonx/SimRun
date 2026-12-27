// question.m — see question.h.
#import "question.h"
#import "apps/appdata.h"
#import "apps/builds.h"
#import "interface/interface.h"
#import "running/running.h"

NSString *SRShownProfile(NSString *profile) {
  return [SREnvironment normalizedProfile:profile] ?: @"Default";
}
NSString *SRFreeProfile(NSString *identifier) {
  for (int i = 2;; i++) {
    NSString *name = [NSString stringWithFormat:@"Profile %d", i];
    if (![NSFileManager.defaultManager fileExistsAtPath:[SREnvironment containerPathForIdentifier:identifier profile:name]]) {
      return name;
    }
  }
}

@implementation SRDataQuestion {
  NSDictionary *_saved;   // the state as the question has described it
}
- (NSArray<NSDictionary *> *)runs {   // nil: SimRun doesn't say
  NSArray *all = _socket ? SRAskServer(_socket, @{ @"action": @"list" }, 3)[@"instances"] : @[];
  NSMutableArray *runs = all ? [NSMutableArray array] : nil;
  for (NSDictionary *run in all) {
    NSString *identifier = [run[@"bundleID"] ?: [run[@"executable"] lastPathComponent] stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    if ([identifier isEqual:_identifier] && [SREnvironment profile:run[@"profile"] isProfile:_profile]) {
      [runs addObject:run];
    }
  }
  return runs;
}
- (SRDataLoss *)loss {
  return [[SRDataLoss alloc] initWithIdentifier:_identifier profile:_profile from:_state ? [SRStatesOf(_identifier) stringByAppendingPathComponent:_state] : nil];
}
- (NSString *)textFor:(SRDataLoss *)loss ending:(NSArray<NSDictionary *> *)runs {
  NSDictionary *state = _saved = _state ? SRStateNamed(_state, _identifier) : nil;
  NSMutableArray *text = [NSMutableArray array], *own = [NSMutableArray array];
  if (loss.container) {
    NSDate *used = [NSFileManager.defaultManager attributesOfItemAtPath:loss.container error:nil].fileModificationDate;
    [own addObject:[NSString stringWithFormat:@"%@, last used %@,", [NSByteCountFormatter stringFromByteCount:(long long)SRSizeOf(loss.container) countStyle:NSByteCountFormatterCountStyleFile], SRDescribeDate(used)]];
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
  [text addObject:state ? [NSString stringWithFormat:@"The state “%@” from %@, saved %@, takes its place.", _state, SRShownProfile(state[@"profile"]), SRDescribeDate(state[@"savedAt"])] : @"The app starts without data."];
  _ends = [runs valueForKey:@"launchID"];
  NSMutableArray *ending = [NSMutableArray array];
  for (NSDictionary *run in runs) {
    NSString *whose = [run[@"attached"] boolValue] ? @" (a command waits for it)" : [run[@"by"] isEqual:@"agent"] ? @" (an agent’s)" : @"";
    [ending addObject:[(SRRunPlace(run, runs) ?: run[@"title"] ?: @"") stringByAppendingString:whose]];
  }
  if (runs.count) {
    [text addObject:[NSString stringWithFormat:runs.count == 1 ? @"This run will end: %@." : @"These runs will end: %@.", [ending componentsJoinedByString:@"; "]]];
  }
  return [text componentsJoinedByString:@"\n\n"];
}
- (void)askOn:(NSWindow *)window then:(void (^)(SRDataAnswer))done {
  SRDataLoss *loss = self.loss;
  _ends = @[];
  if (loss.isNothing || (_state && !SRStateNamed(_state, _identifier))) {   // the server refuses a state that has gone
    done(SRDataReplace);
    return;
  }
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSArray *runs = self.runs;
    NSString *problem = loss.problem ?: (runs ? nil : @"SimRun doesn’t say which runs would end. Try again.");
    NSString *text = problem ? nil : [self textFor:loss ending:runs];
    dispatch_async(dispatch_get_main_queue(), ^{
      if (window.attachedSheet || (self.stands && !self.stands())) {
        done(SRDataCancel);
      } else if (problem) {
        [self show:SRAlert(@"Nothing was changed", problem) on:window then:^(NSModalResponse response) {
          done(SRDataCancel);
        }];
      } else {
        [self say:text on:window then:done];
      }
    });
  });
}
- (void)say:(NSString *)text on:(NSWindow *)window then:(void (^)(SRDataAnswer))done {
  NSAlert *alert = SRDeletingAlert([NSString stringWithFormat:@"%@ the data of %@ in %@?", _state ? @"Replace" : @"Delete", _name, SRShownProfile(_profile)], text,
                                   _state ? @"Replace Data" : @"Delete Data", _offersNewProfile ? @"Run in a New Profile" : nil);
  void (^answer)(NSModalResponse) = ^(NSModalResponse response) {
    SRDataAnswer chosen = response == NSAlertFirstButtonReturn ? SRDataReplace : response == NSAlertSecondButtonReturn && self->_offersNewProfile ? SRDataNewProfile : SRDataCancel;
    if (chosen == SRDataCancel || (self.stands && !self.stands())) {
      done(SRDataCancel);
    } else if (self->_saved && ![SRStateNamed(self->_state, self->_identifier) isEqual:self->_saved]) {
      dispatch_async(dispatch_get_main_queue(), ^{   // the sheet has gone then
        [self askOn:window then:done];
      });
    } else {
      done(chosen);
    }
  };
  [self show:alert on:window then:answer];
}
- (void)show:(NSAlert *)alert on:(NSWindow *)window then:(void (^)(NSModalResponse))answer {
  if (window) {
    [alert beginSheetModalForWindow:window completionHandler:answer];
  } else {
    [NSApp activate];
    answer([alert runModal]);
  }
}
@end
