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
    count += [identifier isEqual:_identifier] && [run[@"profile"] ?: @"default" isEqual:_profile ?: @"default"];
  }
  return count;
}
- (NSString *)text {
  NSString *container = [SREnvironment containerPathForIdentifier:_identifier profile:_profile];
  NSDate *used = [NSFileManager.defaultManager attributesOfItemAtPath:container error:nil].fileModificationDate;
  NSDictionary *state = _state ? SRStateNamed(_state, _identifier) : nil;
  NSMutableArray *text = [NSMutableArray array];
  [text addObject:[NSString stringWithFormat:@"%@, last used %@, will be deleted.", SRDescribeMemory(SRSizeOf(container)), SRDescribeDate(used)]];
  [text addObject:state ? [NSString stringWithFormat:@"The state “%@” from %@, saved %@, takes its place.", _state, ShownProfile(state[@"profile"]), SRDescribeDate(state[@"savedAt"])] : @"The app starts without data."];
  NSMutableSet *groups = [NSMutableSet set];
  for (SRPlatform platform in _profile ? @[] : SRPlatforms()) {
    NSString *shared = [SREnvironment sharedDirectoryForIdentifier:_identifier profile:nil platform:platform];
    [groups addObjectsFromArray:SRAppGroupsIn([shared stringByAppendingPathComponent:SRAppGroupsFolder], SRMakersFor(_identifier, nil)).allKeys];
  }
  if (groups.count) {
    NSArray *names = [groups.allObjects sortedArrayUsingSelector:@selector(compare:)];
    [text addObject:[NSString stringWithFormat:@"Other apps that use %@ lose what is in there too.", [names componentsJoinedByString:@", "]]];
  }
  NSUInteger runs = self.runs;
  if (runs) {
    [text addObject:runs == 1 ? @"The run in this profile will end." : [NSString stringWithFormat:@"The %lu runs in this profile will end.", (unsigned long)runs]];
  }
  return [text componentsJoinedByString:@"\n\n"];
}
- (void)askOn:(NSWindow *)window then:(void (^)(SRDataAnswer))done {
  if (![NSFileManager.defaultManager fileExistsAtPath:[SREnvironment containerPathForIdentifier:_identifier profile:_profile]]) {
    done(SRDataReplace);
    return;
  }
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *text = self.text;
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
