// requests.m — every request a client can send, one entry each: what answers it, its fields, and above it the reply. A new one
// is an entry here and a -<action>Request:client: in the file of its topic.
//
// A handler gets only the fields that are here, each of its type. "?": may be missing.
// tests/cli/test_requests.py reads this table.
#import "requests.h"

// A type is what it is called in an error.
typedef NSString *SRType NS_TYPED_ENUM;
static SRType const String = @"a string";
static SRType const Bool = @"true or false";
static SRType const Number = @"a number";
static SRType const Strings = @"a list of strings";
static SRType const TwoNumbers = @"two numbers";
static SRType const Variables = @"a dictionary of strings";
static SRType const JSON = @"a dictionary that JSON can hold";

static BOOL IsNumber(id value) {
  return [value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID();
}
static BOOL AreStrings(NSArray *values) {
  for (id value in values) {
    if (![value isKindOfClass:NSString.class]) {
      return NO;
    }
  }
  return YES;
}
static BOOL Is(id type, id value) {
  BOOL list = [value isKindOfClass:NSArray.class], dictionary = [value isKindOfClass:NSDictionary.class];
  return type == String     ? [value isKindOfClass:NSString.class]
         : type == Bool       ? value == (id)kCFBooleanTrue || value == (id)kCFBooleanFalse
         : type == Number     ? IsNumber(value)
         : type == Strings    ? list && AreStrings(value)
         : type == TwoNumbers ? list && [value count] == 2 && IsNumber(value[0]) && IsNumber(value[1])
         : type == Variables  ? dictionary && AreStrings([value allValues])
         : type == JSON       ? dictionary && [NSJSONSerialization isValidJSONObject:value]
                              : NO;
}

// The `fields` that are in `from`; or nil and what is wrong with them.
static NSDictionary *Read(NSDictionary *from, NSDictionary<NSString *, id> *fields, NSString **problem) {
  NSMutableDictionary *found = [NSMutableDictionary dictionary];
  for (NSString *field in fields) {
    BOOL optional = [field hasSuffix:@"?"];
    NSString *key = optional ? [field substringToIndex:field.length - 1] : field;
    id value = from[key], type = fields[field];
    if (!value && optional) {
      continue;
    }
    if ([type isKindOfClass:NSDictionary.class] && [value isKindOfClass:NSDictionary.class]) {
      value = Read(value, type, problem);
      if (!value) {
        *problem = [NSString stringWithFormat:@"%@.%@", key, *problem];
        return nil;
      }
    } else if (!Is(type, value)) {
      *problem = [NSString stringWithFormat:@"%@ has to be %@", key, [type isKindOfClass:NSDictionary.class] ? @"a dictionary" : type];
      return nil;
    }
    found[key] = value;
  }
  return found;
}

@interface SRAction : NSObject {
 @package
  SEL _handler;
  NSDictionary<NSString *, id> *_fields;   // an SRType each, or the fields of a dictionary
}
@end
@implementation SRAction
@end
static SRAction *Action(SEL handler, NSDictionary<NSString *, id> *fields) {
  SRAction *action = [SRAction new];
  action->_handler = handler;
  action->_fields = fields;
  return action;
}

// `instance`: a launch ID, a pid, or an app (name, bundle ID, executable name or path), among those in `profile` if that is given. An
// app that runs in several profiles needs one. `app`: the same, or one that ran, or that has data here.
// `owner`: the program behind the client (SROwnerOf()): unless it is a terminal or SkyRoom, an agent, whose windows open behind the others.
// `timeout`: in seconds.
static NSDictionary<NSString *, SRAction *> *Actions(void) {
  static NSDictionary *actions;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    actions = @{
      // Launches an app: argv[0], an .app or a sim executable, absolute or relative to cwd. The simulator environment is added to env,
      // and variables come after that. runtime: build, version, name or RuntimeRoot. defaultRuntime, without
      // that: the client's SKYROOM_RUNTIME_ROOT, or "". device: identifier or name. insert: a sim dylib.
      // headless: no window until someone opens it, and pasteboards of its own. pick: what its document pickers choose, with no
      // panel. writable: what it may write if confined. while: a pid, with which it ends.
      // Without detach the message carries the client's stdin, stdout and stderr (SCM_RIGHTS), which the app gets:
      //   { pid } it has started, { pid, lacks: string } what it runs without, { crash: string } why it crashed, { exit: wait(2) status }.
      //   Hanging up before that ends the app.
      // With detach the app outlives the connection and writes to a log:
      //   what `list` says of it, and seconds, once it has drawn, takes scripts, has got `launch` and shows waitFor (a locator, as
      //   JavaScript). Or an error: then no app is left running, unless it has its pid. Hanging up before that quits the app,
      //   unless SkyRoom itself asked. shown: true: the error is in the window that was to be taken over.
      // launch: the operation it is launched for (docs/system.md). replaces: a launch ID: that run ends, this one gets its window's place.
      // data: its profile gets that state first, or none, which ends its runs; with data.ends only those launch IDs, else already_running.
      // Nothing ends or is lost for a run that can't start, and until it has started no other run gets the profile.
      @"run": Action(@selector(runRequest:client:), @{
        @"argv": Strings, @"env?": Strings, @"variables?": Variables, @"cwd?": String, @"insert?": String,
        @"profile?": String, @"runtime?": String, @"defaultRuntime?": String, @"device?": String,
        @"headless?": Bool, @"pick?": Strings, @"writable?": Strings,
        @"owner?": String, @"while?": Number,
        @"detach?": Bool, @"waitFor?": String, @"timeout?": Number, @"replaces?": String,
        @"launch?": @{ @"name": String, @"args": JSON },
        @"data?": @{ @"state?": String, @"ends?": Strings },
      }),
      // Quits it if it runs, and repeats the request it came from. As run with detach, and replaced: the launch ID of the run it repeats.
      @"relaunch": Action(@selector(relaunchRequest:client:), @{
        @"instance": String, @"profile?": String, @"waitFor?": String, @"timeout?": Number, @"owner?": String,
      }),
      // { ok } once it has exited. ifUnused: only this launch ID, unused for so many seconds, unwatched and with no command waiting for it.
      // untold: with no word to the app.
      @"quit": Action(@selector(quitRequest:client:), @{
        @"instance": String, @"profile?": String, @"ifUnused?": Number, @"untold?": Bool,
      }),
      // { ok }: its window is in front. A launch ID also brings the window that a run which crashed has left.
      @"front": Action(@selector(frontRequest:client:), @{ @"instance": String, @"profile?": String, @"owner?": String }),
      // { instances: [ { launchID, pid, title, executable, app?, bundleID?, profile?, platform: iOS | macOS, runtime, device?, ready, headless?,
      //   suspended?, log?, cwd?, lacks?, owner, by: person | agent, attached, watched, started, lastUsed } ], runs, protocol }.
      // headless: it has no window now. attached: a client waits for its end. watched: a person looks at it. log: its output, unless
      // that goes to a terminal. lacks: what it runs without. runs: skyroomd_runs_dir().
      @"list": Action(@selector(listRequest:client:), @{}),
      // What `list` says of it, and `exit` as in an error if it has ended. no_log once a newer run has overwritten its log.
      @"logs": Action(@selector(logsRequest:client:), @{ @"instance": String, @"profile?": String }),

      // Runs JavaScript in the app, once that is usable: { log } and { warning } as they come, { snapshot } the screen as text at the end,
      // then { result: string }, as JSON with json, or { exception, code }. troubles: what went wrong in the app too, as warnings. timeout 0: none.
      // Hanging up ends the script. video, sheet: where to put a film of it and a sheet of its frames; the last reply then has
      // recording: { video?, sheet?, frames, seconds, warning? } or { error }.
      @"eval": Action(@selector(evalRequest:client:), @{
        @"instance": String, @"profile?": String, @"source": String, @"cwd?": String, @"timeout?": Number,
        @"json?": Bool, @"snapshot?": Bool, @"troubles?": Bool, @"video?": String, @"sheet?": String,
      }),
      // What iOS does to an app (docs/system.md): as eval, the result as JSON. As relaunch, if it is one that launches an app that has exited.
      @"system": Action(@selector(systemRequest:client:), @{
        @"instance": String, @"profile?": String, @"name": String, @"args?": JSON, @"timeout?": Number, @"owner?": String,
      }),
      // { state: foreground | background | locked, settings?, stays?, privacy?, location?, date? }: what it runs under, however that was set,
      // which doesn't count as using it. settings: those not at their default. stays: the orientation it keeps though the device is
      // held in another, "" if it turns or has asked for one. privacy: as it told last.
      @"conditions": Action(@selector(conditionsRequest:client:), @{ @"instance": String, @"profile?": String }),
      // { png, scale, moving? } once nothing moves or the wait for it ends, or at once with now. scale: pixels a point, at most and by default its own.
      @"screenshot": Action(@selector(screenshotRequest:client:), @{
        @"instance": String, @"profile?": String, @"scale?": Number, @"now?": Bool, @"clip?": String,
      }),
      // { jpeg?, drawn }: a picture `height` pixels high that doesn't count as using the app. { unchanged } if it is still the one drawn at `since`. {}: there is nothing to see yet.
      @"preview": Action(@selector(previewRequest:client:), @{ @"instance": String, @"height?": Number, @"since?": Number }),
      // The layer tree: { tree, png?, layers?, elements?, moving? }, at: only what is at that point, once nothing moves; with watch then { changes } until the client
      // hangs up; with check { tree, before }, before being SkyRoom's copy, tree a fresh one.
      @"inspect": Action(@selector(inspectRequest:client:), @{
        @"instance": String, @"profile?": String, @"at?": TwoNumbers, @"layers?": Bool, @"png?": Bool, @"3d?": Bool, @"watch?": Bool, @"check?": Bool,
      }),
      // Answers its document picker, the one that is open or the next within timeout: { chosen }. With neither paths (absolute) nor cancel:
      // { picker?: { panel, files, directories, multiple, types, extensions, name, description } }, what the open one asks for.
      @"pick": Action(@selector(pickRequest:client:), @{
        @"instance": String, @"profile?": String, @"paths?": Strings, @"cancel?": Bool, @"timeout?": Number,
      }),
      // { socket }: where WebKit's inspectors reach the web views on its runtime (docs/webkit.md).
      @"webinspector": Action(@selector(webinspectorRequest:client:), @{ @"instance": String, @"profile?": String }),

      // { apps: [ { id, profiles, lastUsed: { <profile>: date } } ] }. With delete (patterns): { id, deleted }, also in an error. With copy, a profile whose data new ones, `to`,
      // get: { id }. while: the pid of the capture that needs those.
      @"profiles": Action(@selector(profilesRequest:client:), @{
        @"app?": String, @"delete?": Strings, @"copy?": String, @"to?": Strings, @"while?": Number,
      }),
      // An app's data under a name (state.m). do: save, restore, delete or import (from simulator): { id, name, profile, savedAt }; list: { states }.
      // profile: by default the running app's. restore quits the app and holds the profile meanwhile.
      @"state": Action(@selector(stateRequest:client:), @{
        @"do": String, @"app?": String, @"name?": String, @"profile?": String, @"simulator?": String,
      }),

      // { runtimes: [ { name, version, build, root, current } ] }
      @"runtimes": Action(@selector(runtimesRequest:client:), @{ @"defaultRuntime?": String }),
      // { runtime, devices: [ { identifier, name, width, height, scale, default } ] }
      @"devices": Action(@selector(devicesRequest:client:), @{ @"runtime?": String, @"defaultRuntime?": String }),
      // { ok }: something was built in that folder.
      @"built": Action(@selector(builtRequest:client:), @{ @"products": String }),
      // { pid, runtime, instances: number, misfits: { system: strings }, protocol }. misfits: what of SkyRoom a system has no place for.
      @"status": Action(@selector(statusRequest:client:), @{}),
      // { ok }, then SkyRoom quits, and every app.
      @"stop": Action(@selector(stopRequest:client:), @{}),
      // The same if nobody uses it, else in_use.
      @"retire": Action(@selector(retireRequest:client:), @{}),
    };
  });
  return actions;
}

// The actions on an app that work only with an iOS one, as an error calls them.
static NSDictionary<NSString *, NSString *> *OfIOS(void) {
  return @{
    @"front": @"a window in SkyRoom", @"system": @"what iOS does to an app", @"conditions": @"what an app runs under",
    @"webinspector": @"the web inspector",
  };
}

@implementation SRServer (Requests)
- (void)answer:(NSDictionary *)request client:(SRClient *)client {
  NSString *name = SRString(request, @"action");
  SRAction *action = name ? Actions()[name] : nil;
  if (!action) {
    [client finish:SRError(@"failed", @"Unknown request \"%@\"", name ?: @"")];
    return;
  }
  NSString *problem = nil;
  NSDictionary *fields = Read(request, action->_fields, &problem);
  if (!fields) {
    [client finish:SRError(@"usage", @"%@: %@", name, problem)];
    return;
  }
  NSString *ofIOS = OfIOS()[name];
  if (ofIOS && !([name isEqual:@"system"] && [fields[@"name"] isEqual:@"layer"])) {
    SRRequest *ended = nil, *r = [self instanceToLookAt:SRString(fields, @"instance") profile:SRString(fields, @"profile") ended:&ended error:nil] ?: ended;
    if (r.mac) {
      [client finish:[self onlyForIOS:ofIOS app:r.title]];
      return;
    }
  }
  void (*handle)(id, SEL, NSDictionary *, SRClient *) = (void *)[self methodForSelector:action->_handler];
  handle(self, action->_handler, fields, client);
}
@end
