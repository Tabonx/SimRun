// data.m — what a person does with an app's data in the inspector of its run (server.h). Nothing replaces or deletes any before they have
// said yes to a question that names it, and what the question has said still holds.
#import "server.h"
#import "apps/builds.h"
#import "inspector/data.h"
#import "run/question.h"
#include "keychain.h"

static SRSession *WindowOf(SRRequest *r) {
  return r.session ?: r.endedSession;
}

@implementation SRServer (Data)
- (BOOL)mayChangeDataOf:(SRRequest *)r {
  return r.session ? r.session.attended && !r.session.terminated : r.endedSession.windowOpen;
}
- (void)changeData:(NSDictionary *)change of:(SRRequest *)r {
  NSString *what = change[@"do"], *state = change[@"state"];
  if (![self mayChangeDataOf:r] || WindowOf(r).window.attachedSheet) {
    [self refreshInspectors];
  } else if ([what isEqual:@"save"]) {
    [self saveStateOf:r];
  } else if ([what isEqual:@"delete"]) {
    [self askToDelete:state of:r];
  } else if ([what isEqual:@"forget"]) {
    [self deleteItem:change[@"item"] of:r];
  } else {
    [self replaceDataOf:r with:state];
  }
}
- (void)ask:(NSAlert *)alert of:(SRRequest *)r then:(dispatch_block_t)agreed {
  [alert beginSheetModalForWindow:WindowOf(r).window completionHandler:^(NSModalResponse response) {
    dispatch_async(dispatch_get_main_queue(), ^{   // the sheet has gone then
      if (response == NSAlertFirstButtonReturn && [self mayChangeDataOf:r]) {
        agreed();
        [self dataChanged];
      }
    });
  }];
}
- (void)dataChanged {
  for (SRRequest *r in self.requestsWithWindow) {
    [(SRDataView *)WindowOf(r).inspector.tabs[SRTabData] refresh];
  }
}

// ---------------------------------------------------------------- saved states
- (void)saveStateOf:(SRRequest *)r {
  NSAlert *alert = SRAlert(@"Save the data as it is now", @"Its files, preferences, app groups and keychain items, under a name. The app goes on.");
  [alert addButtonWithTitle:@"Save"];
  [alert addButtonWithTitle:@"Cancel"];
  NSTextField *name = [NSTextField textFieldWithString:@""];
  name.frame = NSMakeRect(0, 0, 230, 24);
  name.placeholderString = @"signed-in";
  name.accessibilityLabel = @"Name of the state";
  alert.accessoryView = name;
  alert.window.initialFirstResponder = name;
  [self ask:alert of:r then:^{
    [self save:[name.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] of:r over:nil];
  }];
}
- (NSString *)describe:(NSDictionary *)state {
  return [NSString stringWithFormat:@"It is from %@, saved %@.", SRShownProfile(state[@"profile"]), SRDescribeDate(state[@"savedAt"])];
}
// `agreed`: the state of that name that the person lets go for it, nil: none
- (void)save:(NSString *)name of:(SRRequest *)r over:(NSDictionary *)agreed {
  NSString *problem = name.length ? [SREnvironment problemWithProfileName:name] : @"";
  if (problem) {
    [self tell:@"Nothing was saved" why:@"A name has up to 64 letters, digits, spaces, dots, dashes and underscores, and doesn’t start with a dot." in:WindowOf(r)];
    return;
  }
  NSDictionary *there = SRStateNamed(name, r.identifier);
  if (there && ![there isEqual:agreed]) {
    [self ask:SRDeletingAlert([NSString stringWithFormat:@"Replace the state “%@”?", name], [self describe:there], @"Replace", nil) of:r then:^{
      [self save:name of:r over:there];
    }];
    return;
  }
  NSString *error = [self saveState:name of:r.identifier profile:r.profile][@"error"];
  if (error) {
    [self tell:@"Nothing was saved" why:error in:WindowOf(r)];
  } else {
    [WindowOf(r) say:[NSString stringWithFormat:@"Saved “%@”", name]];
  }
}
- (void)askToDelete:(NSString *)name of:(SRRequest *)r {
  NSDictionary *state = SRStateNamed(name, r.identifier);
  if (!state) {
    [self dataChanged];
    return;
  }
  [self ask:SRDeletingAlert([NSString stringWithFormat:@"Delete the state “%@”?", name], [self describe:state], @"Delete", nil) of:r then:^{
    if ([SRStateNamed(name, r.identifier) isEqual:state]) {
      NSString *why = [self deleteState:name of:r.identifier];
      if (why) {
        [self tell:@"The state wasn’t deleted" why:why in:WindowOf(r)];
      }
    } else {
      [self askToDelete:name of:r];
    }
  }];
}

// ---------------------------------------------------------------- keychain items
- (void)deleteItem:(NSDictionary *)item of:(SRRequest *)r {
  NSDictionary *d = SRDescribeKeychainItem(item);
  NSString *title = [NSString stringWithFormat:@"Delete the %@ “%@”?", [d[@"kind"] lowercaseString], d[@"name"]];
  [self ask:SRDeletingAlert(title, r.profile ? @"The app no longer finds it." : @"The app, and others in Default that share it, no longer find it.", @"Delete", nil) of:r then:^{
    NSMutableDictionary *whole = [item mutableCopy];
    whole[@"file"] = nil;
    NSPredicate *same = item[@"uuid"] ? [NSPredicate predicateWithFormat:@"uuid == %@", item[@"uuid"]] : [NSPredicate predicateWithFormat:@"SELF == %@", whole];
    BOOL written = srkc_transact(item[@"file"], YES, ^BOOL(NSMutableArray<NSMutableDictionary *> *items) {
      NSArray *gone = [items filteredArrayUsingPredicate:same];
      [items removeObjectsInArray:gone];
      return gone.count > 0;
    });
    if (!written) {
      [self tell:@"The item wasn’t deleted" why:@"The keychain file can’t be read or written." in:WindowOf(r)];
    }
  }];
}

// ---------------------------------------------------------------- the data itself
// With that of the saved state `name`, nil: none.
- (void)replaceDataOf:(SRRequest *)r with:(NSString *)name {
  SRDataQuestion *question = [SRDataQuestion new];
  question.identifier = r.identifier;
  question.name = r.title;
  question.profile = r.profile;
  question.state = name;
  question.socket = _socketPath;
  question.offersNewProfile = YES;
  __weak SRServer *weakSelf = self;
  question.stands = ^{
    return [weakSelf mayChangeDataOf:r];
  };
  [question askOn:WindowOf(r).window then:^(SRDataAnswer answer) {
    dispatch_async(dispatch_get_main_queue(), ^{   // the sheet has gone then
      if (answer == SRDataCancel || ![self mayChangeDataOf:r]) {
        return;
      }
      NSMutableDictionary *data = [@{ @"ends": question.ends } mutableCopy];
      data[@"state"] = name;
      if (answer == SRDataReplace) {
        [self start:r with:data];
      } else {
        [self startAnother:r with:name ? data : nil];
      }
    });
  }];
}
// In its own profile and window.
- (void)start:(SRRequest *)r with:(NSDictionary *)data {
  NSMutableDictionary *request = [[self requestAgain:r] mutableCopy];
  request[@"data"] = data;
  [WindowOf(r) showState:[[SRStateView alloc] initWithImage:nil title:[NSString stringWithFormat:@"Starting %@…", r.title] text:nil code:nil buttons:@[] card:YES]];
  [self start:request replacing:r opening:SROpeningNone then:^(SRRequest *again, NSString *problem) {
    if (problem && r.session) {   // it goes on
      [r.session showState:nil];
      [self tell:@"Nothing was changed" why:problem in:r.session];
    } else if (problem) {
      [self show:problem startingAgain:r];
    }
    [self dataChanged];
  }];
}
// Beside it, as a person's run in a profile of its own.
- (void)startAnother:(SRRequest *)r with:(NSDictionary *)data {
  NSMutableDictionary *request = [[self requestAgain:r] mutableCopy];
  request[@"profile"] = SRFreeProfile(r.identifier);
  request[@"owner"] = SR_OWN;
  request[@"data"] = data;
  request[@"headless"] = request[@"while"] = request[@"asLaunched"] = nil;
  [self start:request replacing:nil opening:SROpeningFront then:^(SRRequest *another, NSString *problem) {
    if (problem) {
      [self tell:@"No new run was started" why:problem in:WindowOf(r)];
    }
  }];
}
@end
