// capture.m — `skyroom capture`: pictures of an app in many states, on many devices and with many settings, side by side,
// and what differs from an earlier capture (docs/capture.md). Each picture is of a run of its own, in a profile of its
// own, several at once.
#import "../client.h"
#import "pictures.h"
#include "capture.h"
#import <JavaScriptCore/JavaScriptCore.h>
#include <dlfcn.h>
#include <fnmatch.h>

@interface Shot : NSObject
@property NSString *name, *label;           // its files are called <name>; the label is for people
@property NSString *state, *device, *size, *profile;
@property NSDictionary<NSString *, NSString *> *settings;
@property NSArray<NSString *> *args;
@property NSString *openURL, *waitFor, *script;
@property NSString *icon;                   // the alternate icon in the picture, "" for the primary one; nil: the picture is of a screen
@property NSString *error;                  // why there is no picture
@property BOOL timedOut;
@property BOOL moving, isNew;               // it never stood still; the earlier capture doesn't have it
@property NSArray<NSString *> *changes;     // from the earlier capture; nil: none, or there is nothing to compare with
@property NSArray<NSString *> *notes;       // what its script said
@end
@implementation Shot
@end

// ---------------------------------------------------------------- states
// Reads them in a context that has no app: only what a state's `run` does needs one. The app then evaluates the same
// text, so a `run` can use what stands around it.
static NSString *const kRead = @"(states => {"
  "  const known = ['args', 'openURL', 'waitFor', 'set', 'run'];"
  "  if (typeof states !== 'object' || !states) { throw new Error('it has to be an object, such as ({ home: {}, settings: { openURL: \"app://settings\" } })') }"
  "  return JSON.stringify(Object.entries(states).map(([name, state]) => {"
  "    const s = typeof state === 'function' || typeof state === 'string' ? { run: state } : state ?? {};"
  "    const odd = Object.keys(s).find(key => !known.includes(key));"
  "    if (odd) { throw new Error(`state ${name}: there is no ${odd}, only ${known.join(', ')}`) }"
  "    return { name, args: [s.args ?? []].flat().map(String), openURL: s.openURL ?? null, waitFor: s.waitFor ?? null, set: s.set ?? {},"
  "             script: typeof s.run === 'string' ? s.run : null, called: typeof s.run === 'function' ? typeof state === 'function' ? '' : '.run' : null };"
  "  }));"
  "})";

static NSArray<NSDictionary *> *ReadStates(NSString *file, NSString **problem) {
  NSData *data = Input(file);
  NSString *source = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
  if (!source) {
    *problem = [NSString stringWithFormat:@"cannot read %@", file];
    return nil;
  }
  source = [source stringByReplacingOccurrencesOfString:@"(?m)^(export default|module\\.exports *=)" withString:@"globalThis.states =" options:NSRegularExpressionSearch
                                                  range:NSMakeRange(0, source.length)];
  dlopen("/System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore", RTLD_LAZY);   // what no other command pays for
  JSContext *js = [NSClassFromString(@"JSContext") new];
  __block NSString *thrown = nil;
  js.exceptionHandler = ^(JSContext *c, JSValue *e) {
    thrown = [NSString stringWithFormat:@"line %@: %@", e[@"line"], e];
  };
  NSString *wanted = [NSString stringWithFormat:@"(%@\n)", source];   // an object, as in JSON
  JSValue *states = [js evaluateScript:wanted];
  if (thrown) {
    thrown = nil;
    wanted = source;   // statements, the last of which is one
    states = [js evaluateScript:source];
  }
  NSString *json = thrown ? nil : [[js evaluateScript:kRead] callWithArguments:@[ states ]].toString;
  if (thrown) {
    BOOL early = [thrown containsString:@"variable: app"];
    *problem = [NSString stringWithFormat:@"%@: %@%@", file, thrown, early ? @". Only what a state's run does has the app" : @""];
    return nil;
  }
  NSMutableArray *all = [NSMutableArray array];
  for (NSDictionary *read in [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil]) {
    NSMutableDictionary *state = [read mutableCopy];
    if (state[@"called"] != NSNull.null) {
      state[@"script"] = [NSString stringWithFormat:@"globalThis.console = console; await (0, eval)(%@)[%@]%@()", Quoted(wanted), Quoted(state[@"name"]), state[@"called"]];
    }
    [all addObject:state];
  }
  return all;
}

// ---------------------------------------------------------------- the matrix
static NSString *FileName(NSArray<NSString *> *parts) {
  NSMutableCharacterSet *plain = [NSCharacterSet.alphanumericCharacterSet mutableCopy];
  [plain addCharactersInString:@"._-"];
  NSArray *words = [[parts componentsJoinedByString:@" "] componentsSeparatedByCharactersInSet:plain.invertedSet];
  return [[words filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]] componentsJoinedByString:@"-"];
}

static NSArray<NSString *> *Once(NSArray<NSString *> *given) {
  return [NSOrderedSet orderedSetWithArray:given].array;
}

// Every combination of the screens, by `kind` devices or sizes of a window, and of the settings that have several values:
// { <kind>?, settings, parts }, where `parts` tell it from the others.
static NSArray<NSDictionary *> *Variants(NSString *kind, NSArray<NSString *> *screens, NSArray<NSString *> *set) {
  NSMutableArray<NSDictionary *> *variants = [NSMutableArray array];
  for (NSString *screen in Once(screens ?: @[])) {
    [variants addObject:@{ kind: screen, @"settings": @{}, @"parts": screens.count > 1 ? @[ screen ] : @[] }];
  }
  if (!variants.count) {
    [variants addObject:@{ @"settings": @{}, @"parts": @[] }];
  }
  for (NSString *pair in set) {
    NSUInteger eq = [pair rangeOfString:@"="].location;
    NSString *key = [pair substringToIndex:eq];
    NSArray<NSString *> *values = [[pair substringFromIndex:eq + 1] componentsSeparatedByString:@","];
    NSMutableArray *more = [NSMutableArray array];
    for (NSDictionary *variant in variants) {
      for (NSString *value in Once(values)) {
        NSMutableDictionary *v = [variant mutableCopy], *settings = [variant[@"settings"] mutableCopy];
        settings[key] = value;
        v[@"settings"] = settings;
        BOOL bare = [@[ @"on", @"off", @"default" ] containsObject:value];
        v[@"parts"] = values.count > 1 ? [variant[@"parts"] arrayByAddingObject:bare ? [NSString stringWithFormat:@"%@ %@", key, value] : value] : variant[@"parts"];
        [more addObject:v];
      }
    }
    variants = more;
  }
  return variants;
}

// ---------------------------------------------------------------- one picture
static NSString *Path(NSString *folder, Shot *shot, NSString *end) {
  return [folder stringByAppendingPathComponent:[shot.name stringByAppendingString:end]];
}
static NSArray<NSString *> *Ends(void) {
  return @[ @".png", @".txt", @"-failed.png", @"-diff.png" ];
}
static void RemoveFiles(NSString *folder, Shot *shot) {
  for (NSString *end in Ends()) {
    [NSFileManager.defaultManager removeItemAtPath:Path(folder, shot, end) error:nil];
  }
}
static BOOL IsSheet(NSString *file) {
  return [file rangeOfString:@"^sheet(-[0-9]+)?\\.png$" options:NSRegularExpressionSearch | NSCaseInsensitiveSearch].length > 0;
}

static NSString *NameProblem(NSArray<Shot *> *shots) {
  NSMutableDictionary<NSString *, NSString *> *taken = [NSMutableDictionary dictionary];
  for (Shot *shot in shots) {
    if (!shot.name.length) {
      return [NSString stringWithFormat:@"\"%@\" has no letter or digit to name a file by: rename it", shot.label];
    }
    for (NSString *end in Ends()) {
      NSString *file = [shot.name stringByAppendingString:end];
      NSString *same = [file.decomposedStringWithCanonicalMapping stringByFoldingWithOptions:NSCaseInsensitiveSearch locale:nil];
      if (IsSheet(file)) {
        return [NSString stringWithFormat:@"\"%@\" would be saved as %@, the name of the sheet with all pictures: rename it", shot.label, file];
      }
      if (taken[same]) {
        return [NSString stringWithFormat:@"\"%@\" and \"%@\" would both be saved as %@: rename one or leave it out", taken[same], shot.label, file];
      }
      taken[same] = shot.label;
    }
  }
  return nil;
}

// Runs the app for the picture. SkyRoom's answer
static NSDictionary *Launch(Shot *shot, NSDictionary *run, double timeout) {
  NSMutableDictionary *req = [run mutableCopy];
  NSMutableArray *env = [run[@"env"] mutableCopy], *settings = [NSMutableArray array];
  for (NSString *key in shot.settings) {
    [settings addObject:[NSString stringWithFormat:@"%@=%@", key, shot.settings[key]]];
  }
  SetVariables(env, @{ @"SKYROOM_SETTINGS": [settings componentsJoinedByString:@"\n"] });
  req[@"env"] = env;
  req[@"argv"] = [run[@"argv"] arrayByAddingObjectsFromArray:shot.args];
  req[@"device"] = shot.device;
  req[@"profile"] = shot.profile;
  req[@"launch"] = shot.openURL ? Opening(shot.openURL) : run[@"launch"];
  req[@"waitFor"] = shot.waitFor ? Target(shot.waitFor) : run[@"waitFor"];
  return Ask(req, YES, timeout + 60, nil);
}
static double Timeout(NSDictionary *run) {
  return run[@"timeout"] ? [run[@"timeout"] doubleValue] : 60;
}

// Runs the app and takes the picture, or sets shot.error.
static void Take(Shot *shot, NSDictionary *run, NSString *folder) {
  double timeout = Timeout(run);
  shot.error = nil;
  NSDictionary *app = Launch(shot, run, timeout), *done = app;
  if (!app[@"pid"]) {
    shot.timedOut = [app[@"code"] isEqual:@"timeout"];
    shot.error = [app[@"error"] stringByAppendingString:app[@"exit"] ? CrashText(app[@"exit"]) : @""];
    return;
  }
  NSString *pid = [app[@"pid"] description], *error = app[@"error"];
  if (!error) {
    NSArray *size = [shot.size componentsSeparatedByString:@"x"];
    NSString *resize = size ? [NSString stringWithFormat:@"await app.getByRole('window').first().resize({ width: %@, height: %@ });", size[0], size[1]] : @"";
    NSString *script = [NSString stringWithFormat:@"%@await (async () => {%@\n})();\nconst still = await app.waitForIdle({ quiet: 300, timeout: 10000 });\n"
                                                   "return { still, text: await app.snapshot() };", resize, shot.script ?: @""];
    NSMutableArray *notes = [NSMutableArray array];
    done = Ask(@{ @"action": @"eval", @"instance": pid, @"source": script, @"timeout": @(timeout), @"json": @YES,
                                @"cwd": run[@"cwd"] }, NO, timeout + 30, ^(NSDictionary *said) {
      [notes addObject:said[@"log"] ?: said[@"warning"] ?: @""];
    });
    NSData *json = [done[@"result"] dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *seen = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
    if (![seen isKindOfClass:NSDictionary.class] || ![seen[@"still"] isKindOfClass:NSNumber.class] || ![seen[@"text"] isKindOfClass:NSString.class]) {
      seen = nil;
    }
    shot.notes = notes;
    shot.moving = seen && ![seen[@"still"] boolValue];
    error = seen ? nil : done[@"exception"] ?: ErrorText(done) ?: @"Invalid capture result";
    NSString *text = [seen[@"text"] stringByReplacingOccurrencesOfString:@"(?m)^( *)e[0-9]+ " withString:@"$1" options:NSRegularExpressionSearch range:NSMakeRange(0, [seen[@"text"] length])];
    [[text stringByAppendingString:@"\n"] writeToFile:Path(folder, shot, @".txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
  }
  NSDictionary *picture = Request(@{ @"action": @"screenshot", @"instance": pid, @"now": @YES }, NO);
  NSData *png = picture[@"png"];
  NSString *path = Path(folder, shot, error ? @"-failed.png" : @".png");
  NSError *e = nil;
  if (![png writeToFile:path options:NSDataWritingAtomic error:&e] && !error) {
    error = e.localizedDescription ?: picture[@"error"] ?: @"the app has shown nothing";
  }
  shot.timedOut = [done[@"code"] isEqual:@"timeout"];
  shot.error = error;
  Request(@{ @"action": @"quit", @"instance": pid }, NO);
}

// ---------------------------------------------------------------- icons
static NSArray<NSDictionary *> *ReadIcons(NSString *app, NSString **problem) {   // as states, but with an icon and a look
  NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[app stringByAppendingPathComponent:@"Info.plist"]];
  NSString *primary = nil;
  NSMutableSet<NSString *> *others = [NSMutableSet set];
  for (NSString *key in @[ @"CFBundleIcons", @"CFBundleIcons~ipad" ]) {
    NSDictionary *icons = [info[key] isKindOfClass:NSDictionary.class] ? info[key] : nil, *first = icons[@"CFBundlePrimaryIcon"];
    if ([first isKindOfClass:NSDictionary.class]) {
      primary = first[@"CFBundleIconName"] ?: primary ?: @"AppIcon";
    }
    for (NSString *name in icons[@"CFBundleAlternateIcons"]) {   // a dictionary by name, or an array of names
      [others addObject:name];
    }
  }
  if (!primary) {
    *problem = [NSString stringWithFormat:@"%@ has no icon", app.lastPathComponent];
    return nil;
  }
  NSMutableArray *states = [NSMutableArray array];
  NSArray *names = [others.allObjects sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
  for (NSString *icon in [@[ @"" ] arrayByAddingObjectsFromArray:names]) {
    for (NSString *look in @[ @"default", @"dark", @"clear-light", @"clear-dark", @"tinted-light", @"tinted-dark" ]) {
      NSString *shown = icon.length ? icon : primary;
      [states addObject:@{ @"name": [NSString stringWithFormat:@"%@ %@", shown, look], @"icon": icon, @"set": @{ @"home-icons": look } }];
    }
  }
  return states;
}

static NSString *const kIcons = @"await system.background();"
  "const bundle = objc.send('NSBundle', 'mainBundle');"
  "const name = ['CFBundleDisplayName', 'CFBundleName'].map(key => objc.send(bundle, 'objectForInfoDictionaryKey:', key)).find(Boolean);"
  "const icon = springboard.getByRole('element', { name, exact: true }).first();"
  "const place = async () => { const { x, y, width } = (await icon.info({ timeout: 60000 })).frame; return [x, y, width] };"
  "const id = String(objc.send(bundle, 'bundleIdentifier'));"
  "const drawing = () => springboard.eval(`"   // SpringBoard shows a gray icon until iOS has drawn the look
  "  const icons = objc.send(objc.send('SBIconController', 'sharedInstance'), 'iconManager');"
  "  const icon = objc.send(objc.send(icons, 'iconModel'), 'applicationIconForBundleIdentifier:', '${id}');"
  "  const image = objc.send(objc.send(icons, 'firstIconViewForIcon:', icon), '_iconImageView');"
  "  return objc.send(objc.send(image, 'iconLayerView'), 'iconContentType') === 1`);"
  "let shown;"
  "for (const { name, look, path } of shots) {"
  "  if (name !== shown) { await system.perform('icon', name ? { name } : {}); shown = name }"
  "  await app.set({ 'home-icons': look });"
  "  for (let at, now = await place(); String(at) !== String(now); now = await place()) {"   // SpringBoard may still lay out
  "    at = now;"
  "    do {"
  "      while (await drawing()) { await sleep(50) }"
  "      await app.waitForIdle({ quiet: 500, timeout: 10000 });"
  "    } while (await drawing());"
  "    await app.screenshot({ path, clip: { x: at[0] - 4, y: at[1] - 4, width: at[2] + 8, height: at[2] + 8 } });"
  "  }"
  "}";

// One run of the app shows them all, one after another: SpringBoard takes seconds to start.
static void TakeIcons(NSArray<Shot *> *shots, NSDictionary *run, NSString *folder) {
  double timeout = Timeout(run) + 5 * shots.count;
  NSDictionary *app = Launch(shots[0], run, timeout), *done = app;
  if (app[@"pid"] && !app[@"error"]) {
    NSMutableArray *wanted = [NSMutableArray array];
    for (Shot *shot in shots) {
      [wanted addObject:@{ @"name": shot.icon, @"look": shot.settings[@"home-icons"], @"path": Path(folder, shot, @".png") }];
    }
    NSData *json = [NSJSONSerialization dataWithJSONObject:wanted options:0 error:nil];
    NSString *script = [NSString stringWithFormat:@"const shots = %@;\n%@", [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding], kIcons];
    done = Ask(@{ @"action": @"eval", @"instance": [app[@"pid"] description], @"source": script, @"timeout": @(timeout) }, NO, timeout + 30, nil);
  }
  for (Shot *shot in shots) {
    if (![NSFileManager.defaultManager fileExistsAtPath:Path(folder, shot, @".png")]) {
      shot.error = done[@"exception"] ?: ErrorText(done) ?: @"no picture";
    }
  }
  if (app[@"pid"]) {
    Request(@{ @"action": @"quit", @"instance": [app[@"pid"] description] }, NO);
  }
}

// ---------------------------------------------------------------- an earlier capture
static NSString *Read(NSString *path) {
  return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
}

static NSArray<NSString *> *Lines(NSString *text) {
  NSMutableArray *lines = [NSMutableArray array];
  for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
    NSString *bare = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (bare.length) {
      [lines addObject:bare];
    }
  }
  return lines;
}
static NSArray<NSString *> *Without(NSArray<NSString *> *lines, NSArray<NSString *> *others) {
  NSCountedSet *there = [NSCountedSet setWithArray:others];
  NSMutableArray *left = [NSMutableArray array];
  for (NSString *line in lines) {
    if ([there countForObject:line]) {
      [there removeObject:line];
    } else {
      [left addObject:line];
    }
  }
  return left;
}

// What the screen says differently, then where it looks different.
static void Compare(Shot *shot, NSString *folder, NSString *earlier) {
  NSString *before = Path(earlier, shot, @".png"), *after = Path(folder, shot, @".png");
  shot.changes = nil;
  shot.isNew = ![NSFileManager.defaultManager fileExistsAtPath:before];
  if (shot.isNew) {
    return;
  }
  NSArray *was = Lines(Read(Path(earlier, shot, @".txt"))), *is = Lines(Read(Path(folder, shot, @".txt")));
  NSMutableArray *changes = [NSMutableArray array];
  for (NSString *line in Without(was, is)) {
    [changes addObject:[@"- " stringByAppendingString:line]];
  }
  for (NSString *line in Without(is, was)) {
    [changes addObject:[@"+ " stringByAppendingString:line]];
  }
  if (changes.count > 12) {
    NSString *more = [NSString stringWithFormat:@"and %lu more", changes.count - 12];
    [changes replaceObjectsInRange:NSMakeRange(12, changes.count - 12) withObjectsFromArray:@[ more ]];
  }
  NSString *where = PictureDifference(before, after, Path(folder, shot, @"-diff.png"), shot.icon != nil);
  if (where) {
    [changes addObject:[@"the picture " stringByAppendingString:where]];
  }
  shot.changes = changes.count ? changes : nil;
}

static NSString *WritePage(NSString *folder, NSString *app, NSString *earlier, NSArray<Shot *> *shots) {
  NSMutableArray *items = [NSMutableArray array];
  for (Shot *shot in shots) {
    NSString *picture = Path(folder, shot, shot.error ? @"-failed.png" : @".png"), *diff = Path(folder, shot, @"-diff.png");
    NSMutableDictionary *item = [@{ @"label": [shot.label stringByReplacingOccurrencesOfString:@"  " withString:@" · "],
                                    @"moving": @(shot.moving), @"isNew": @(shot.isNew) } mutableCopy];
    item[@"error"] = shot.error;
    item[@"changes"] = shot.changes;
    if (shot.changes && [NSFileManager.defaultManager fileExistsAtPath:diff]) {
      item[@"diff"] = diff.lastPathComponent;
    } else if ([NSFileManager.defaultManager fileExistsAtPath:picture]) {
      item[@"picture"] = picture.lastPathComponent;
    }
    [items addObject:item];
  }
  NSDictionary *data = @{ @"app": app.lastPathComponent.stringByDeletingPathExtension ?: @"SkyRoom", @"earlier": earlier.lastPathComponent ?: @"",
                          @"date": @((long long)(NSDate.date.timeIntervalSince1970 * 1000)), @"gap": @(kDiffGap), @"shots": items };
  NSData *json = [NSJSONSerialization dataWithJSONObject:data options:0 error:nil];
  if (!json) {
    return nil;
  }
  NSString *text = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
  NSString *page = [[NSString alloc] initWithBytes:capture_html length:capture_html_len encoding:NSUTF8StringEncoding];
  page = [page stringByReplacingOccurrencesOfString:@"__CAPTURE__" withString:[text stringByReplacingOccurrencesOfString:@"<" withString:@"\\u003c"]];
  NSString *path = [folder stringByAppendingPathComponent:@"skyroom-capture.html"];
  return [page writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil] ? path : nil;
}

// ---------------------------------------------------------------- the command
static NSDictionary *ShotJSON(Shot *shot, NSString *folder) {
  NSMutableDictionary *d = [@{ @"name": shot.name, @"settings": shot.settings, @"moving": @(shot.moving) } mutableCopy];
  d[@"state"] = shot.state;
  d[@"device"] = shot.device;
  d[@"size"] = shot.size;
  d[@"error"] = shot.error;
  d[@"picture"] = Path(folder, shot, shot.error ? @"-failed.png" : @".png");
  d[@"changes"] = shot.changes;
  d[@"new"] = shot.isNew ? @YES : nil;
  d[@"notes"] = shot.notes.count ? shot.notes : nil;
  return d;
}

static int Capture(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSMutableDictionary *run = nil;
  NSString *problem = RunRequest(o, rest, YES, &run);
  if (!problem && !run[@"folder"]) {
    problem = @"-o <folder> says where the pictures go";
  }
  if (!problem && run[@"only"] && !run[@"states"]) {
    problem = @"--only goes with -f <states.js>, which names the states";
  }
  BOOL icons = [run[@"icons"] boolValue];
  if (!problem && icons && (run[@"states"] || run[@"profile"])) {
    problem = @"--icons takes the icons that the app declares: it goes with neither -f nor -p";
  }
  if (!problem && icons && [[run[@"set"] componentsJoinedByString:@"\n"] rangeOfString:@"(?m)^(home-icons|springboard)=" options:NSRegularExpressionSearch].length) {
    problem = @"--icons sets how the Home Screen looks and comes up: it goes with neither --set home-icons nor --set springboard";
  }
  NSArray<NSString *> *sizes = run[@"sizes"], *devices = run[@"devices"];
  NSString *app = [run[@"argv"] firstObject];
  BOOL mac = [app containsString:@".app/Contents/MacOS/"] || [NSFileManager.defaultManager fileExistsAtPath:[app stringByAppendingPathComponent:@"Contents/Info.plist"]];
  if (!problem && mac && icons) {
    problem = @"--icons is for iOS apps: a macOS app is on no Home Screen";
  }
  if (!problem && mac && devices) {
    problem = @"-d is for iOS apps: --size is for the window of a macOS app";
  }
  if (!problem && !mac && sizes) {
    problem = @"--size is for the window of a macOS app: -d picks a device";
  }
  for (NSString *size in problem ? nil : sizes) {
    if (![size rangeOfString:@"^[1-9][0-9]*x[1-9][0-9]*$" options:NSRegularExpressionSearch].length) {
      problem = [NSString stringWithFormat:@"--size takes <width>x<height> in points, not %@", size];
    }
  }
  NSArray<NSDictionary *> *states = problem ? nil : icons ? ReadIcons(app, &problem) : run[@"states"] ? ReadStates(run[@"states"], &problem) : @[ @{ @"name": NSNull.null } ];
  NSString *given = run[@"folder"], *folder = problem ? nil : AbsolutePath(given), *earlier = run[@"against"] ? AbsolutePath(run[@"against"]) : nil;
  if (earlier && [earlier isEqual:folder]) {
    problem = @"--against takes the folder of an earlier capture, not that of this one";
  }
  if (earlier && access(earlier.fileSystemRepresentation, R_OK)) {
    problem = [NSString stringWithFormat:@"there is no capture in %@", earlier];
  }
  NSArray<NSString *> *only = run[@"only"];
  NSUInteger jobs = run[@"jobs"] ? (NSUInteger)MAX([run[@"jobs"] integerValue], 1) : MIN(MAX(NSProcessInfo.processInfo.activeProcessorCount / 2, 1), 8);
  NSArray *variants = problem ? nil : Variants(mac ? @"size" : @"device", mac ? sizes : devices, run[@"set"]);
  NSString *from = run[@"profile"];
  [run removeObjectsForKeys:@[ @"folder", @"icons", @"states", @"only", @"devices", @"jobs", @"against", @"set", @"sizes", @"profile", @"device" ]];
  run[@"while"] = @(getpid());   // also when it is killed

  NSString *this = [@"capture-" stringByAppendingString:[NSUUID.UUID.UUIDString substringToIndex:8].lowercaseString];
  NSMutableArray<Shot *> *shots = [NSMutableArray array];
  for (NSDictionary *state in states) {
    NSString *name = state[@"name"] == NSNull.null ? nil : state[@"name"];
    BOOL wanted = !only.count;
    for (NSString *pattern in only) {
      wanted = wanted || (name && !fnmatch(pattern.UTF8String, name.UTF8String, 0));
    }
    for (NSDictionary *variant in wanted ? variants : @[]) {
      Shot *shot = [Shot new];
      NSArray *parts = name ? [@[ name ] arrayByAddingObjectsFromArray:variant[@"parts"]] : [variant[@"parts"] count] ? variant[@"parts"] : @[ @"screen" ];
      shot.name = FileName(parts);
      shot.label = [parts componentsJoinedByString:@"  "];
      shot.state = name;
      shot.device = variant[@"device"];
      shot.size = variant[@"size"];
      NSMutableDictionary *settings = [mac ? @{} : @{ @"time": @"9:41" } mutableCopy];   // or no two pictures are the same
      if (icons) {
        settings[@"home-wallpaper"] = @"#AFAEB3";
      }
      [settings addEntriesFromDictionary:state[@"set"] ?: @{}];
      [settings addEntriesFromDictionary:variant[@"settings"]];
      shot.settings = settings;
      shot.icon = state[@"icon"];
      shot.args = state[@"args"];
      shot.openURL = state[@"openURL"] == NSNull.null ? nil : state[@"openURL"];
      shot.waitFor = state[@"waitFor"] == NSNull.null ? nil : state[@"waitFor"];
      shot.script = state[@"script"] == NSNull.null ? nil : state[@"script"];
      shot.profile = [NSString stringWithFormat:@"%@-%lu", this, shots.count + 1];
      [shots addObject:shot];
    }
  }
  if (!problem && !shots.count) {
    problem = [NSString stringWithFormat:@"--only %@ matches no state. There are: %@", [only componentsJoinedByString:@" "], [[states valueForKey:@"name"] componentsJoinedByString:@", "]];
  }
  problem = problem ?: NameProblem(shots);
  if (problem) {
    return FailWith(Error(@"usage", @"%@", problem), nil);
  }
  NSError *e = nil;
  if (![NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:&e]) {
    return Fail(@"%@", e.localizedDescription);
  }
  NSString *seed = [this stringByAppendingString:@"-seed"];
  if (from) {
    NSArray *profiles = [[shots valueForKey:@"profile"] arrayByAddingObject:seed];
    NSDictionary *copied = Request(@{ @"action": @"profiles", @"app": app, @"copy": from, @"to": profiles, @"while": run[@"while"] }, YES);
    if (copied[@"error"]) {
      return FailWith(copied, nil);
    }
  }

  CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
  NSOperationQueue *queue = [NSOperationQueue new];
  queue.maxConcurrentOperationCount = (NSInteger)jobs;
  if (icons) {
    for (NSUInteger v = 0; v < variants.count; v++) {
      NSIndexSet *of = [shots indexesOfObjectsPassingTest:^BOOL(Shot *shot, NSUInteger i, BOOL *stop) {
        return i % variants.count == v;
      }];
      NSArray<Shot *> *taken = [shots objectsAtIndexes:of];
      for (Shot *shot in taken) {
        RemoveFiles(folder, shot);
      }
      TakeIcons(taken, run, folder);
      for (Shot *shot in taken) {
        if (!shot.error && earlier) {
          Compare(shot, folder, earlier);
        }
      }
    }
  }
  for (Shot *shot in icons ? @[] : shots) {
    [queue addOperationWithBlock:^{
      for (int try = 0; try < 2; try++) {   // what comes late, such as a photo, is there the second time
        if (try) {
          NSString *again = [shot.profile stringByAppendingString:@"-again"];
          NSDictionary *copied = from ? Request(@{ @"action": @"profiles", @"app": app, @"copy": seed, @"to": @[ again ], @"while": run[@"while"] }, NO) : @{};
          if (!copied || copied[@"error"]) {
            NSString *why = [@"not taken once more: " stringByAppendingString:copied[@"error"] ?: @"no answer from SkyRoom"];
            shot.notes = [shot.notes ?: @[] arrayByAddingObject:why];
            break;
          }
          shot.profile = again;
          shot.changes = nil;
        }
        RemoveFiles(folder, shot);
        Take(shot, run, folder);
        if (!shot.error && earlier) {
          Compare(shot, folder, earlier);
        }
        if (shot.error ? shot.timedOut : !shot.changes) {
          break;
        }
      }
    }];
  }
  [queue waitUntilAllOperationsAreFinished];
  Request(@{ @"action": @"profiles", @"app": app, @"delete": @[ [this stringByAppendingString:@"-*"] ], @"while": run[@"while"] }, NO);

  NSMutableArray *pictures = [NSMutableArray array], *rows = [NSMutableArray array];
  NSUInteger failed = 0, changed = 0;
  for (Shot *shot in shots) {
    [rows addObject:ShotJSON(shot, folder)];
    failed += shot.error != nil;
    changed += shot.changes != nil;
    [pictures addObject:@{ @"path": Path(folder, shot, shot.error ? @"-failed.png" : @".png"), @"label": shot.error ? [@"FAILED " stringByAppendingString:shot.label] : shot.label }];
  }
  for (NSString *old in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) {
    if (IsSheet(old)) {
      [NSFileManager.defaultManager removeItemAtPath:[folder stringByAppendingPathComponent:old] error:nil];
    }
  }
  NSArray *sheets = WriteSheets(pictures, icons ? 6 : variants.count > 1 ? variants.count : NSUIntegerMax, 0, [folder stringByAppendingPathComponent:@"sheet"]) ?: @[];
  double seconds = round((CFAbsoluteTimeGetCurrent() - start) * 10) / 10;
  int status = failed || changed ? kFailed : kOK;
  NSString *page = WritePage(folder, app, earlier, shots);
  if (gJSON) {
    NSMutableDictionary *result = [@{ @"folder": folder, @"sheets": sheets, @"pictures": rows, @"failed": @(failed), @"changed": @(changed), @"seconds": @(seconds) } mutableCopy];
    result[@"page"] = page;
    PrintJSON(result);
    return status;
  }
  for (Shot *shot in shots) {
    NSMutableArray *lines = [NSMutableArray arrayWithArray:shot.notes ?: @[]];
    if (shot.error) {
      [lines addObject:[@"failed: " stringByAppendingString:shot.error]];
      if ([NSFileManager.defaultManager fileExistsAtPath:Path(folder, shot, @"-failed.png")]) {
        [lines addObject:Path(given, shot, @"-failed.png")];
      }
    } else if (shot.changes) {
      [lines addObjectsFromArray:shot.changes];
      [lines addObject:Path(given, shot, @"-diff.png")];
    } else if (shot.moving) {
      [lines addObject:@"never stood still, so its picture is of a moment"];
    } else if (shot.isNew) {
      [lines addObject:@"new"];
    }
    if (lines.count) {
      Print([NSString stringWithFormat:@"%@:\n  %@", shot.name, [[lines componentsJoinedByString:@"\n"] stringByReplacingOccurrencesOfString:@"\n" withString:@"\n  "]]);
    }
  }
  NSMutableArray *shown = [NSMutableArray array];
  for (NSString *sheet in sheets) {
    [shown addObject:[given stringByAppendingPathComponent:sheet.lastPathComponent]];
  }
  NSString *compared = earlier ? [NSString stringWithFormat:@", %lu changed", changed] : @"";
  Print([NSString stringWithFormat:@"%lu pictures in %.1f s, %lu failed%@: %@", shots.count, seconds, failed, compared, [shown componentsJoinedByString:@", "]]);
  return status;
}
const Command CaptureCommand = {
  .name = @"capture",
  .does = @"pictures of many states, devices and settings at once; compare with earlier ones",
  .synopsis = @"-o <folder> [options] <App.app> [[--] args...]",
  .help = @"A picture of each state on each device (-d, repeatable), or of a macOS app in each size of its window (--size, repeatable), with each combination of settings (--set <key>=<value>,<value>..., repeatable), every one of a run of its own, headless and with no data (-p: with a copy of this profile's). Exits 1 if a state failed or differs.\n"
          @"Without -f there is one state, the first screen. The file has them as an object:\n"
          @"  ({ home: {},\n"
          @"     about: { openURL: 'app://about', waitFor: 'Version' },\n"
          @"     menu: { args: ['-demo'], run: async () => { await app.getByText('More').tap() } } })",
  .options = OPTIONS({ @"-o, --output", @"<folder>", @"folder", @"gets <state>.png, its text <state>.txt, sheet.png (or sheet-1.png and so on) with them all, and skyroom-capture.html to browse them" },
                     { @"-f, --file", @"<states.js>", @"states", @"the states" },
                     { @"--size", @"<width>x<height>", @"sizes", @"of a macOS app: its front window has this size, in points, before a state's run", kRepeated },
                     { @"--icons", nil, @"icons", @"instead of states: the app's icon and its alternate icons on the Home Screen, each default, dark, clear and tinted" },
                     { @"--only", @"<state>", @"only", @"just these ('menu-*', repeatable)", kRepeated },
                     { @"--against", @"<folder>", @"against", @"what differs from an earlier capture, in text and picture, with <state>-diff.png" },
                     { @"-j, --jobs", @"<n>", @"jobs", @"this many at once (default: 8 at most)", kNumber }),
  .extends = &RunCommand,
  .most = kAny,
  .stopsAtFirst = YES,
  .run = Capture,
};
