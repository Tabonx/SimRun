// mcp.m — `simrun mcp`: the commands an agent needs as MCP tools (modelcontextprotocol.io), JSON-RPC over stdio, one
// message per line. Calls run one after another, in the order they came: a client may send a tap and the snapshot after
// it together. Reading goes on meanwhile, so a call can be cancelled. Apps launched without a window belong to the
// session and are quit with it.
#import "client.h"
#import "running/running.h"

typedef NSArray<NSDictionary *> Content;   // what a tool returns: text and images

@interface Session : NSObject
@end

@implementation Session {
  dispatch_queue_t _calls;
  NSString *_app;                      // the launch ID of the app launched last: what a tool acts on unless told otherwise
  NSMutableSet<NSString *> *_ours;     // launch IDs of the apps to quit at the end
  // under @synchronized (self):
  NSMutableSet *_waiting;              // ids of the calls that haven't been answered
  id _current;                         // the one that is running
  int _socket;                         // its connection to SimRun, -1 if none
}

- (instancetype)init {
  if ((self = [super init])) {
    _calls = dispatch_queue_create("simrun.mcp.calls", DISPATCH_QUEUE_SERIAL);
    _ours = [NSMutableSet set];
    _waiting = [NSMutableSet set];
    _socket = -1;
  }
  return self;
}

// ---------------------------------------------------------------- talking to SimRun
// Ask(), which cancelling the call ends.
- (NSDictionary *)ask:(NSDictionary *)req timeout:(double)timeout progress:(void (^)(NSDictionary *))progress {
  NSDictionary *reply = Ask(req, [req[@"action"] isEqual:@"run"], timeout, progress, ^(int sock) {
    @synchronized (self) {
      self->_socket = sock;
      if (![self->_waiting containsObject:self->_current]) {
        shutdown(sock, SHUT_RDWR);
      }
    }
  });
  @synchronized (self) {
    _socket = -1;
  }
  return reply;
}
- (void)cancel:(id)ident {
  @synchronized (self) {
    [_waiting removeObject:ident];
    if ([ident isEqual:_current] && _socket >= 0) {
      shutdown(_socket, SHUT_RDWR);
    }
  }
}

static NSDictionary *Text(NSString *s) {
  return @{ @"type": @"text", @"text": s };
}
static NSDictionary *Image(NSData *png) {
  return @{ @"type": @"image", @"data": [png base64EncodedStringWithOptions:0], @"mimeType": @"image/png" };
}

// Runs a script in `app`: its console lines, warnings and value, then with `look` the screen after it.
- (Content *)script:(NSString *)source in:(NSString *)app timeout:(double)timeout look:(BOOL)look error:(NSString **)error {
  return [self script:source in:app timeout:timeout look:look film:NO error:error];
}
- (Content *)script:(NSString *)source in:(NSString *)app timeout:(double)timeout look:(BOOL)look film:(BOOL)film error:(NSString **)error {
  NSMutableArray *lines = [NSMutableArray array];
  __block NSString *screen = nil;
  NSMutableDictionary *req = [@{ @"action": @"eval", @"instance": app, @"source": source, @"timeout": @(timeout), @"snapshot": @(look),
                                 @"cwd": NSFileManager.defaultManager.currentDirectoryPath } mutableCopy];
  NSString *sheet = film ? [NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".png"]] : nil;
  req[@"sheet"] = sheet;
  NSDictionary *last = [self ask:req timeout:timeout > 0 ? timeout + 30 : 0 progress:^(NSDictionary *msg) {
    screen = msg[@"snapshot"] ?: screen;
    if (msg[@"log"]) {
      [lines addObject:msg[@"log"]];
    }
    if (msg[@"warning"]) {
      [lines addObject:[@"Warning: " stringByAppendingString:msg[@"warning"]]];
    }
  }];
  if ([last[@"result"] length]) {
    [lines addObject:last[@"result"]];
  }
  if (!last[@"result"]) {
    *error = last[@"exception"] ?: ErrorText(last);
  }
  NSMutableArray *content = [NSMutableArray array];
  if (lines.count) {
    [content addObject:Text([lines componentsJoinedByString:@"\n"])];
  }
  if (screen) {
    [content addObject:Text([@"The screen now:\n" stringByAppendingString:screen])];
  }
  if (last[@"recording"][@"error"]) {
    [content addObject:Text([@"Can't film it: " stringByAppendingString:last[@"recording"][@"error"]])];
  }
  NSData *png = sheet ? [NSData dataWithContentsOfFile:sheet] : nil;
  if (png) {
    [NSFileManager.defaultManager removeItemAtPath:sheet error:nil];
    [content addObject:Image(png)];
  }
  return content;
}

// An action, and the screen after it.
- (Content *)act:(NSString *)source in:(NSString *)app error:(NSString **)error {
  return [self script:source in:app timeout:60 look:YES error:error];
}

// ---------------------------------------------------------------- the tools
- (void)started:(NSDictionary *)app ours:(BOOL)ours {
  NSString *launch = app[@"launchID"];
  if (launch && (ours || [_ours containsObject:app[@"replaced"] ?: @""])) {   // also one that has ended: it may be started again
    [_ours addObject:launch];
  }
  if (app[@"pid"]) {   // also if it is running but doesn't show what was waited for
    _app = launch;
  }
}

- (Content *)launched:(NSDictionary *)app ours:(BOOL)ours error:(NSString **)error {
  [self started:app ours:ours];
  if (app[@"error"]) {
    *error = ErrorText(app);
    return @[];
  }
  NSString *what = [NSString stringWithFormat:@"%@ is running: pid %@, profile %@, %@, %@, usable after %.1f s. Its log: %@", app[@"title"], app[@"pid"],
                                              app[@"profile"] ?: @"default", app[@"device"] ?: @"no device", app[@"runtime"], [app[@"seconds"] doubleValue], app[@"log"]];
  return [@[ Text(what) ] arrayByAddingObjectsFromArray:[self act:@"" in:_app error:error]];
}

- (Content *)launch:(NSDictionary *)a error:(NSString **)error {
  double timeout = a[@"timeout"] ? [a[@"timeout"] doubleValue] : 60;
  BOOL visible = [a[@"visible"] boolValue];
  NSMutableArray *args = [@[ @"--detach", @"--timeout", @(timeout).stringValue ] mutableCopy];
  if (!visible) {
    [args addObjectsFromArray:@[ @"--headless", @"--mute" ]];
  }
  if ([a[@"sandbox"] boolValue]) {
    [args addObject:@"--sandbox"];
  }
  for (NSArray *option in @[ @[ @"profile", @"-p" ], @[ @"device", @"-d" ], @[ @"waitFor", @"--wait-for" ],
                             @[ @"clock", @"--clock" ], @[ @"date", @"--date" ], @[ @"timeZone", @"--time-zone" ], @[ @"seed", @"--seed" ],
                             @[ @"record", @"--record" ], @[ @"replay", @"--replay" ], @[ @"network", @"--network" ] ]) {
    if (a[option[0]]) {
      [args addObjectsFromArray:@[ option[1], [a[option[0]] description] ]];
    }
  }
  [args addObject:a[@"app"]];
  [args addObjectsFromArray:a[@"arguments"] ?: @[]];
  NSMutableDictionary *req = nil;
  if ((*error = RunRequest(args, nil, &req))) {
    return @[];
  }
  NSDictionary *own = a[@"environment"] ?: @{};
  SetVariables(req[@"env"], own);
  req[@"named"] = own.allKeys;
  return [self launched:[self ask:req timeout:timeout + 60 progress:nil] ours:!visible error:error];
}

- (Content *)relaunch:(NSDictionary *)a app:(NSString *)app error:(NSString **)error {
  double timeout = a[@"timeout"] ? [a[@"timeout"] doubleValue] : 60;
  NSMutableDictionary *req = [@{ @"action": @"relaunch", @"instance": app, @"timeout": @(timeout) } mutableCopy];
  req[@"waitFor"] = a[@"waitFor"] ? Target(a[@"waitFor"]) : nil;
  return [self launched:[self ask:req timeout:timeout + 60 progress:nil] ours:NO error:error];
}

- (Content *)snapshot:(NSDictionary *)a app:(NSString *)app error:(NSString **)error {
  return [self script:[a[@"all"] boolValue] ? @"app.snapshot({ all: true })" : @"app.snapshot()" in:app timeout:60 look:NO error:error];
}

- (Content *)tap:(NSDictionary *)a app:(NSString *)app error:(NSString **)error {
  NSString *action = [a[@"long"] boolValue] ? @"longPress" : @"tap";
  if (a[@"target"]) {
    return [self act:[NSString stringWithFormat:@"await %@.%@()", Target(a[@"target"]), action] in:app error:error];
  }
  if (!a[@"x"] || !a[@"y"]) {
    *error = @"tap needs a target, or x and y";
    return @[];
  }
  return [self act:[NSString stringWithFormat:@"await app.%@(%@, %@)", action, a[@"x"], a[@"y"]] in:app error:error];
}

- (Content *)type:(NSDictionary *)a app:(NSString *)app error:(NSString **)error {
  NSString *text = Quoted(a[@"text"]), *source;
  if (a[@"target"]) {
    source = [NSString stringWithFormat:@"await %@.%@(%@)", Target(a[@"target"]), [a[@"append"] boolValue] ? @"type" : @"fill", text];
  } else {
    source = [NSString stringWithFormat:@"await app.type(%@)", text];
  }
  if ([a[@"submit"] boolValue]) {
    source = [source stringByAppendingString:@"; await app.press('Enter')"];
  }
  return [self act:source in:app error:error];
}

- (Content *)pressKey:(NSDictionary *)a app:(NSString *)app error:(NSString **)error {
  return [self act:[NSString stringWithFormat:@"await app.press(%@)", Quoted(a[@"key"])] in:app error:error];
}

- (Content *)swipe:(NSDictionary *)a app:(NSString *)app error:(NSString **)error {
  NSString *area = a[@"target"] ? [NSString stringWithFormat:@"(await %@.info()).visibleFrame", Target(a[@"target"])] : @"{ x: 0, y: 0, ...app.screen() }";
  NSString *source = [NSString stringWithFormat:
    @"const r = %@, [dx, dy] = { up: [0, -1], down: [0, 1], left: [-1, 0], right: [1, 0] }[%@];\n"
     "const x = r.x + r.width / 2, y = r.y + r.height / 2, w = dx * r.width / 4, h = dy * r.height / 4;\n"
     "await app.swipe(x - w, y - h, x + w, y + h)", area, Quoted(a[@"direction"])];
  return [self act:source in:app error:error];
}

- (Content *)screenshot:(NSDictionary *)a app:(NSString *)app error:(NSString **)error {
  NSDictionary *reply = [self ask:@{ @"action": @"screenshot", @"instance": app, @"scale": a[@"scale"] ?: @1 } timeout:60 progress:nil];
  if (!reply[@"png"]) {
    *error = ErrorText(reply);
    return @[];
  }
  return @[ Image(reply[@"png"]) ];
}

- (Content *)eval:(NSDictionary *)a app:(NSString *)app error:(NSString **)error {
  Content *content = [self script:a[@"script"] in:app timeout:a[@"timeout"] ? [a[@"timeout"] doubleValue] : 60 look:[a[@"snapshot"] boolValue]
                             film:[a[@"film"] boolValue] error:error];
  return content.count || *error ? content : @[ Text(@"(the script returned nothing)") ];
}

- (Content *)logs:(NSDictionary *)a app:(NSString *)app error:(NSString **)error {
  NSDictionary *reply = [self ask:@{ @"action": @"logs", @"instance": app } timeout:30 progress:nil];
  if (reply[@"error"]) {
    *error = ErrorText(reply);
    return @[];
  }
  NSUInteger lines = a[@"lines"] ? MAX([a[@"lines"] integerValue], 0) : 100;
  NSMutableString *s = [NSMutableString stringWithFormat:@"%@\n%@", reply[@"log"], [LogTail(reply[@"log"], lines) componentsJoinedByString:@"\n"]];
  if (reply[@"exit"]) {
    [s appendFormat:@"\n%@ %@%@", reply[@"title"], reply[@"exit"][@"reason"], CrashText(reply[@"exit"])];
  }
  return @[ Text(s) ];
}

- (Content *)pickFiles:(NSDictionary *)a app:(NSString *)app error:(NSString **)error {
  NSMutableDictionary *req = [@{ @"action": @"pick", @"instance": app, @"timeout": @10 } mutableCopy];
  if ([a[@"paths"] count]) {
    NSMutableArray *paths = [NSMutableArray array];
    for (NSString *p in a[@"paths"]) {
      [paths addObject:AbsolutePath(p)];
    }
    req[@"paths"] = paths;
  } else {
    req[@"cancel"] = @YES;
  }
  NSDictionary *reply = [self ask:req timeout:40 progress:nil];
  if (reply[@"error"]) {
    *error = ErrorText(reply);
    return @[];
  }
  return [self act:@"" in:app error:error];
}

- (Content *)listApps:(NSString **)error {
  NSDictionary *reply = [self ask:@{ @"action": @"list" } timeout:30 progress:nil];
  if (reply[@"error"] && ![reply[@"code"] isEqual:@"not_running"]) {
    *error = ErrorText(reply);
    return @[];
  }
  NSMutableString *s = [NSMutableString string];
  for (NSDictionary *i in reply[@"instances"]) {
    NSDictionary *app = AppJSON(i);
    [s appendFormat:@"%@ %@: profile %@, %@, %@%@%@\n", app[@"pid"], app[@"name"], app[@"profile"], app[@"device"] ?: @"no device", app[@"runtime"],
                    [app[@"headless"] boolValue] ? @", without a window" : @"", [app[@"ready"] boolValue] ? @"" : @", still launching"];
  }
  return @[ Text(s.length ? s : @"No apps are running.") ];
}

- (Content *)saveState:(NSDictionary *)a app:(NSString *)app error:(NSString **)error {
  NSDictionary *reply = [self ask:StateRequest(@"save", app, a[@"name"], nil) timeout:60 progress:nil];
  if (reply[@"error"]) {
    *error = ErrorText(reply);
    return @[];
  }
  return @[ Text([NSString stringWithFormat:@"Saved the data of %@ as %@.", reply[@"id"], reply[@"name"]]) ];
}

- (Content *)restoreState:(NSDictionary *)a app:(NSString *)app error:(NSString **)error {
  NSDictionary *reply = [self ask:StateRequest(@"restore", app, a[@"name"], nil) timeout:60 progress:nil];
  if (reply[@"error"]) {
    *error = ErrorText(reply);
    return @[];
  }
  return [self relaunch:a app:app error:error];
}

- (Content *)quit:(NSString *)app error:(NSString **)error {
  NSDictionary *reply = [self ask:@{ @"action": @"quit", @"instance": app } timeout:30 progress:nil];
  if (reply[@"error"]) {
    *error = ErrorText(reply);
    return @[];
  }
  return @[ Text(@"It has quit.") ];
}

- (Content *)system:(NSDictionary *)a app:(NSString *)app error:(NSString **)error {
  NSString *operation = [a[@"operation"] isEqual:@"unlock"] ? @"foreground" : a[@"operation"];
  NSDictionary *reply = System(operation, app, a[@"arguments"] ?: @{}, @{});
  [self started:reply ours:NO];
  if (reply[@"error"]) {
    *error = ErrorText(reply);
    return @[];
  }
  if (reply[@"pid"]) {   // of an app launched for it
    reply = AppJSON(reply);
  }
  NSData *json = [NSJSONSerialization dataWithJSONObject:reply options:NSJSONWritingSortedKeys | NSJSONWritingWithoutEscapingSlashes error:nil];
  return @[ Text(reply.count ? [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] : @"Done.") ];
}

- (Content *)call:(NSString *)tool with:(NSDictionary *)a error:(NSString **)error {
  if ([tool isEqualToString:@"launch"]) {
    return [self launch:a error:error];
  }
  if ([tool isEqualToString:@"list_apps"]) {
    return [self listApps:error];
  }
  NSString *app = a[@"app"] ?: _app;
  if (!app) {
    *error = @"No app has been launched here yet: launch one, or name one in `app` (list_apps shows those running)";
    return @[];
  }
  if ([tool isEqualToString:@"relaunch"]) {
    return [self relaunch:a app:app error:error];
  }
  if ([tool isEqualToString:@"snapshot"]) {
    return [self snapshot:a app:app error:error];
  }
  if ([tool isEqualToString:@"tap"]) {
    return [self tap:a app:app error:error];
  }
  if ([tool isEqualToString:@"type"]) {
    return [self type:a app:app error:error];
  }
  if ([tool isEqualToString:@"press_key"]) {
    return [self pressKey:a app:app error:error];
  }
  if ([tool isEqualToString:@"swipe"]) {
    return [self swipe:a app:app error:error];
  }
  if ([tool isEqualToString:@"screenshot"]) {
    return [self screenshot:a app:app error:error];
  }
  if ([tool isEqualToString:@"eval"]) {
    return [self eval:a app:app error:error];
  }
  if ([tool isEqualToString:@"logs"]) {
    return [self logs:a app:app error:error];
  }
  if ([tool isEqualToString:@"pick_files"]) {
    return [self pickFiles:a app:app error:error];
  }
  if ([tool isEqualToString:@"save_state"]) {
    return [self saveState:a app:app error:error];
  }
  if ([tool isEqualToString:@"restore_state"]) {
    return [self restoreState:a app:app error:error];
  }
  if ([tool isEqualToString:@"system"]) {
    return [self system:a app:app error:error];
  }
  return [self quit:app error:error];
}

// ---------------------------------------------------------------- what the client is told about them
static NSString *const kInstructions =
  @"SimRun runs iOS Simulator builds (.app from Debug-iphonesimulator) as Mac processes. Launch an app, read its screen with snapshot, act on "
   "what it lists by ref (e12), and check the snapshot every action returns. Prefer snapshots to screenshots: they are text and name what can be "
   "tapped. An app launched here has no window unless `visible` is set, and quits when this session ends.";

static NSDictionary *Property(NSString *type, NSString *description) {
  return @{ @"type": type, @"description": description };
}

static NSArray<NSDictionary *> *Tools(void) {
  static NSArray *tools;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSDictionary *strings = @{ @"type": @"string" };
    NSDictionary *app = Property(@"string", @"A running app: its pid, name or bundle ID. Default: the app launched last.");
    NSDictionary *target = Property(@"string", @"The element: a ref from a snapshot (e12), its text (Sign In), or a locator (getByRole(\"button\", { name: \"Save\" }), getByTestId(\"email\")).");
    NSDictionary *waitFor = Property(@"string", @"Return once this is on screen: a text (Welcome) or a locator (getByTestId(\"home\")).");
    NSDictionary *patience = Property(@"number", @"Seconds to wait for it to be usable. Default 60.");
    NSMutableArray *all = [NSMutableArray array];
    void (^tool)(NSString *, NSString *, BOOL, NSDictionary *, NSArray *) =
      ^(NSString *name, NSString *description, BOOL readOnly, NSDictionary *properties, NSArray *required) {
      [all addObject:@{
        @"name": name,
        @"description": description,
        @"inputSchema": @{ @"type": @"object", @"properties": properties, @"required": required, @"additionalProperties": @NO },
        @"annotations": @{ @"readOnlyHint": @(readOnly), @"openWorldHint": @NO },
      }];
    };
    tool(@"launch", @"Launch an iOS or watchOS Simulator build and wait until it is usable. Returns its pid, its log's path and a snapshot of its screen. "
                     "If it crashes or shows nothing, the error has the reason, where it crashed and the end of its log.", NO, @{
      @"app": Property(@"string", @"Path of the .app."),
      @"arguments": @{ @"type": @"array", @"items": strings, @"description": @"The app's launch arguments." },
      @"environment": @{ @"type": @"object", @"additionalProperties": strings, @"description": @"Environment variables for the app." },
      @"profile": Property(@"string", @"Name of a data container of its own, made on first use: a new name starts the app with no data. Default: the app's usual one, whose data persists."),
      @"device": Property(@"string", @"Device type, such as iPhone SE (3rd generation)."),
      @"clock": Property(@"string", @"manual: the app's time stands still but while a script or an action waits, so animations and timers never race with you; with seed, date and replay two runs give the same pixels. jump: as usual, but what an action and the app only wait for is skipped, for speed. Or a number: how many times faster than real time (0.1: ten times slower)."),
      @"date": Property(@"string", @"The date the app starts at: 2026-01-31, 2026-01-31T09:30 or with a zone. HTTPS keeps working."),
      @"timeZone": Property(@"string", @"The app's time zone, such as America/New_York."),
      @"seed": Property(@"integer", @"Makes the app's random numbers and UUIDs the same in every run."),
      @"record": Property(@"string", @"Record the app's HTTP traffic into this .har file. Usual credentials are redacted, others may remain: treat it as sensitive."),
      @"replay": Property(@"string", @"Answer the app's HTTP requests from this recording, offline."),
      @"network": Property(@"string", @"offline, slow, or latency=<ms>,rate=<kB/s>."),
      @"waitFor": waitFor,
      @"timeout": patience,
      @"sandbox": Property(@"boolean", @"Keep the app out of the Mac's files: for code you don't trust."),
      @"visible": Property(@"boolean", @"Open the app's window on the user's screen, behind the one they work in, with sound, and leave it running afterwards. Only if the user wants to watch it."),
    }, @[ @"app" ]);
    tool(@"relaunch", @"Quit an app, or take one that has exited, and launch it again as before, say after a rebuild. Returns what launch does.", NO,
         @{ @"app": app, @"waitFor": waitFor, @"timeout": patience }, @[]);
    tool(@"snapshot", @"The screen as text: its accessibility elements in reading order, each with role, name, value, state and a ref to act on it by. "
                       "The first one in a launch takes a few seconds.", YES,
         @{ @"app": app, @"all": Property(@"boolean", @"Also list what is off screen.") }, @[]);
    tool(@"tap", @"Tap an element, once it is there, enabled and still; it is scrolled into view. Returns a snapshot of the result.", NO, @{
      @"app": app, @"target": target,
      @"x": Property(@"number", @"Without a target: where to tap, in points (pixels of a screenshot at scale 1)."),
      @"y": Property(@"number", @"See x."),
      @"long": Property(@"boolean", @"A long press."),
    }, @[]);
    tool(@"type", @"Type text into a text field, replacing what it has, or set a slider or a picker wheel to a value (9). Returns a snapshot of the result.", NO, @{
      @"app": app, @"text": Property(@"string", @"The text."),
      @"target": Property(@"string", @"The text field, as for tap. Default: the one with the keyboard focus, at its cursor."),
      @"append": Property(@"boolean", @"With a target: type at the cursor instead of replacing."),
      @"submit": Property(@"boolean", @"Press Enter afterwards."),
    }, @[ @"text" ]);
    tool(@"press_key", @"Press a key of a hardware keyboard. Returns a snapshot of the result.", NO,
         @{ @"app": app, @"key": Property(@"string", @"Enter, Escape, Tab, Backspace, ArrowDown, a, Meta+a (⌘A), …") }, @[ @"key" ]);
    tool(@"swipe", @"Drag a finger over half of the screen, or of an element. Swipe up to scroll down. Returns a snapshot of the result.", NO, @{
      @"app": app, @"target": target,
      @"direction": @{ @"type": @"string", @"enum": @[ @"up", @"down", @"left", @"right" ], @"description": @"Where the finger moves." },
    }, @[ @"direction" ]);
    tool(@"screenshot", @"The screen as an image, for what a snapshot can't tell: layout, colors, images.", YES,
         @{ @"app": app, @"scale": Property(@"number", @"Pixels per point. Default 1, so that a pixel is where tap's x and y point; 3 shows detail.") }, @[]);
    tool(@"eval", @"Run JavaScript in the app, on its main thread: several steps at once, assertions, data, Objective-C. The script is the body of an async "
                   "function; its console lines and what it returns come back. Await every action.\n"
                   "Locators: app.getByRole(role, { name, exact }), getByText, getByLabel, getByTestId, app.ref(\"e12\"); .first(), .nth(i), .filter({ hasText }). "
                   "On them: tap(), longPress(), dragTo(locator), swipe(\"left\"), fill(text), type(text), press(key), scrollIntoView(), scrollToEnd(), value(), text(), info(), count(), isVisible(), waitFor({ state: \"hidden\" }).\n"
                   "Assertions retry: await expect(locator).toBeVisible(), toBeHidden(), toBeEnabled(), toHaveText(t), toContainText(t), toHaveValue(v), toHaveCount(n), .not.\n"
                   "Also app.swipe(x0, y0, x1, y1), app.scrollToEnd(), app.snapshot(), app.views() (the view hierarchy), app.ax.elements() (records), "
                   "objc.send(\"NSUserDefaults\", \"standardUserDefaults\").\n"
                   "`simrun skill` prints the full guide.", NO, @{
      @"app": app, @"script": Property(@"string", @"The JavaScript."),
      @"timeout": Property(@"number", @"Seconds after which the script is stopped. Default 60."),
      @"snapshot": Property(@"boolean", @"Also return a snapshot after the script."),
      @"film": Property(@"boolean", @"Also return what moved meanwhile: up to 24 frames in one image, each with its time. To judge an animation."),
    }, @[ @"script" ]);
    tool(@"logs", @"The end of an app's stdout and stderr, and for one that has exited, why. Launch with environment { \"OS_ACTIVITY_DT_MODE\": \"1\" } to have NSLog and os_log in it.", YES,
         @{ @"app": app, @"lines": Property(@"integer", @"How many lines. Default 100.") }, @[]);
    tool(@"pick_files", @"Answer the file picker an app has open, or opens within 10 s. Pickers show nothing in a snapshot. Returns a snapshot of the result.", NO,
         @{ @"app": app, @"paths": @{ @"type": @"array", @"items": strings, @"description": @"The files to choose, or the folder to save to. None: cancel the picker." } }, @[]);
    tool(@"save_state", @"Keep the app's data as it is now (files, preferences, keychain, app groups) under a name, to return to with restore_state: say, "
                         "once signed in.", NO, @{ @"app": app, @"name": Property(@"string", @"The state's name; one that exists is replaced.") }, @[ @"name" ]);
    tool(@"restore_state", @"Quit the app, make its data exactly what save_state kept, and launch it again as before. Returns what launch does.", NO,
         @{ @"app": app, @"name": Property(@"string", @"The state's name."), @"waitFor": waitFor, @"timeout": patience }, @[ @"name" ]);
    tool(@"system", @"Have iOS do something to an app. Take a snapshot afterwards to see what came of it. Operations and their arguments:\n"
                     "openurl { url }: open a URL in it, its own scheme or a universal link. background, foreground, lock, unlock, memory-warning: no arguments.\n"
                     "push { payload: { aps: … }, tap, action, text }: push a notification; tap: true also taps it. notifications: those scheduled and delivered; "
                     "notifications-tap { id, action, text }, notifications-deliver { id }, notifications-clear.\n"
                     "privacy { action: grant | revoke | reset, service }: its permissions; without arguments, how they are. "
                     "location { latitude, longitude } or { route: [places], speed }: where the device is; without arguments, nowhere.\n"
                     "widgets { kind, directory, family: small | medium | large | circular | rectangular | inline, limit, dark }: its widgets; with a "
                     "directory (absolute), each entry of their timelines drawn into a PNG there.\n"
                     "intents: its App Intents and their parameters. intent { name, parameters }: perform one as Shortcuts would; an entity is given by its id or a text that finds only it. "
                     "intent-options { name, parameter, text }: what the parameter's picker shows, or finds for the text.\n"
                     "background-tasks: the requests it has submitted to BGTaskScheduler. background-tasks-run { id, expireAfter }: run one now.\n"
                     "store: its products and purchases as a .storekit file has them. store { action: use, value: file (absolute) } chooses the file, "
                     "off, clear, buy, expire and renew { value: product }, refund, approve and decline { value: product or transaction }, ask-to-buy { value: on | off }, fail { value: on | cancel | off }, also of AppStore.sync. Each profile has its own; the app needn't run.\n"
                     "icloud { action: sign-in, value: account } or { action: sign-out }: profiles signed in to one account, any name, share "
                     "NSUbiquitousKeyValueStore; the app needn't run.\n"
                     "addmedia { paths }: puts images, videos and vCards (absolute) in the photo library and the contacts.\n"
                     "openurl, push and notifications-tap launch an app that has exited.", NO, @{
      @"app": app,
      @"operation": @{ @"type": @"string", @"description": @"What to do.", @"enum": @[ @"openurl", @"background", @"foreground", @"lock", @"unlock", @"memory-warning", @"push",
                       @"notifications", @"notifications-tap", @"notifications-deliver", @"notifications-clear", @"privacy", @"location", @"widgets", @"intents", @"intent", @"intent-options", @"background-tasks", @"background-tasks-run", @"store", @"icloud", @"addmedia" ] },
      @"arguments": Property(@"object", @"Its arguments."),
    }, @[ @"operation" ]);
    tool(@"list_apps", @"The apps running in SimRun, with pid, profile and device. They may be the user's or another agent's.", YES, @{}, @[]);
    tool(@"quit", @"Quit an app.", NO, @{ @"app": app }, @[]);
    tools = all;
  });
  return tools;
}

static BOOL IsBoolean(id v) {
  return CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID();
}
static BOOL Fits(id v, NSDictionary *schema) {
  NSString *type = schema[@"type"];
  if (schema[@"enum"]) {
    return [schema[@"enum"] containsObject:v];
  }
  if ([type isEqualToString:@"string"]) {
    return [v isKindOfClass:NSString.class];
  }
  if ([type isEqualToString:@"boolean"]) {
    return IsBoolean(v);
  }
  if ([type isEqualToString:@"number"] || [type isEqualToString:@"integer"]) {
    return [v isKindOfClass:NSNumber.class] && !IsBoolean(v);
  }
  BOOL list = [type isEqualToString:@"array"];
  if (![v isKindOfClass:list ? NSArray.class : NSDictionary.class]) {
    return NO;
  }
  for (id item in list ? v : [v allValues]) {
    NSDictionary *inside = schema[list ? @"items" : @"additionalProperties"];
    if (inside && !Fits(item, inside)) {
      return NO;
    }
  }
  return YES;
}
// What is wrong with a call's arguments, or nil.
static NSString *Misuse(NSDictionary *tool, NSDictionary *arguments) {
  NSDictionary *properties = tool[@"inputSchema"][@"properties"];
  for (NSString *name in tool[@"inputSchema"][@"required"]) {
    if (!arguments[name]) {
      return [NSString stringWithFormat:@"%@ needs `%@`", tool[@"name"], name];
    }
  }
  for (NSString *name in arguments) {
    NSDictionary *schema = properties[name];
    if (!schema) {
      return [NSString stringWithFormat:@"%@ has no argument `%@`; it takes %@", tool[@"name"], name,
                                        [[properties.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "]];
    }
    if (!Fits(arguments[name], schema)) {
      return [NSString stringWithFormat:@"`%@` has to be %@%@", name, schema[@"enum"] ? [schema[@"enum"] componentsJoinedByString:@", "] : [@"of type " stringByAppendingString:schema[@"type"]],
                                        schema[@"items"] || schema[@"additionalProperties"] ? @", its values strings" : @""];
    }
  }
  return nil;
}

// ---------------------------------------------------------------- JSON-RPC
- (void)send:(NSDictionary *)message {
  NSMutableDictionary *m = [message mutableCopy];
  m[@"jsonrpc"] = @"2.0";
  NSMutableData *line = [[NSJSONSerialization dataWithJSONObject:m options:NSJSONWritingWithoutEscapingSlashes error:nil] mutableCopy];
  [line appendBytes:"\n" length:1];
  @synchronized (_calls) {
    simrund_write_all(STDOUT_FILENO, line.bytes, line.length);
  }
}
- (void)refuse:(id)ident code:(int)code message:(NSString *)message {
  [self send:@{ @"id": ident ?: NSNull.null, @"error": @{ @"code": @(code), @"message": message } }];
}

- (void)callTool:(NSDictionary *)params id:(id)ident {
  NSDictionary *tool = nil;
  for (NSDictionary *t in Tools()) {
    if ([t[@"name"] isEqual:params[@"name"]]) {
      tool = t;
    }
  }
  if (!tool) {
    [self refuse:ident code:-32602 message:[NSString stringWithFormat:@"Unknown tool: %@", params[@"name"]]];
    return;
  }
  NSDictionary *arguments = [params[@"arguments"] isKindOfClass:NSDictionary.class] ? params[@"arguments"] : @{};
  @synchronized (self) {
    [_waiting addObject:ident];
  }
  dispatch_async(_calls, ^{
    @autoreleasepool {
      @synchronized (self) {
        if (![self->_waiting containsObject:ident]) {
          return;
        }
        self->_current = ident;
      }
      NSString *error = Misuse(tool, arguments);
      Content *content = error ? @[] : [self call:tool[@"name"] with:arguments error:&error];
      BOOL wanted;
      @synchronized (self) {
        wanted = [self->_waiting containsObject:ident];
        [self->_waiting removeObject:ident];
        self->_current = nil;
      }
      if (wanted) {
        [self send:@{ @"id": ident, @"result": @{ @"content": error ? [@[ Text(error) ] arrayByAddingObjectsFromArray:content] : content, @"isError": error ? @YES : @NO } }];
      }
    }
  });
}

- (void)receive:(NSData *)line {
  NSDictionary *m = [NSJSONSerialization JSONObjectWithData:line options:NSJSONReadingFragmentsAllowed error:nil];
  if (!m) {
    [self refuse:nil code:-32700 message:@"Not JSON"];
    return;
  }
  NSString *method = [m isKindOfClass:NSDictionary.class] ? m[@"method"] : nil;
  if (![method isKindOfClass:NSString.class]) {
    [self refuse:nil code:-32600 message:@"Not a request"];
    return;
  }
  id ident = m[@"id"];
  NSDictionary *params = [m[@"params"] isKindOfClass:NSDictionary.class] ? m[@"params"] : @{};
  if (!ident) {
    if ([method isEqualToString:@"notifications/cancelled"] && params[@"requestId"]) {
      [self cancel:params[@"requestId"]];
    }
    return;
  }
  if ([method isEqualToString:@"tools/call"]) {
    [self callTool:params id:ident];
  } else if ([method isEqualToString:@"tools/list"]) {
    [self send:@{ @"id": ident, @"result": @{ @"tools": Tools() } }];
  } else if ([method isEqualToString:@"ping"]) {
    [self send:@{ @"id": ident, @"result": @{} }];
  } else if ([method isEqualToString:@"initialize"]) {
    NSArray *versions = @[ @"2025-11-25", @"2025-06-18", @"2025-03-26", @"2024-11-05" ];
    NSString *wanted = params[@"protocolVersion"];
    [self send:@{ @"id": ident, @"result": @{
      @"protocolVersion": [versions containsObject:wanted] ? wanted : versions[0],
      @"capabilities": @{ @"tools": @{} },
      @"serverInfo": @{ @"name": @"simrun", @"title": @"SimRun", @"version": Version() },
      @"instructions": kInstructions,
    } }];
  } else {
    [self refuse:ident code:-32601 message:[@"No method " stringByAppendingString:method]];
  }
}

static NSString *Version(void) {
  NSString *app = SROwnApp();
  return (app ? [NSBundle bundleWithPath:app].infoDictionary[@"CFBundleShortVersionString"] : nil) ?: @"0";
}

// Drops what is still running, quits our apps and exits.
- (void)end {
  @synchronized (self) {
    [_waiting removeAllObjects];
    if (_socket >= 0) {
      shutdown(_socket, SHUT_RDWR);
    }
  }
  dispatch_async(_calls, ^{
    dispatch_apply(self->_ours.count, DISPATCH_APPLY_AUTO, ^(size_t i) {
      Ask(@{ @"action": @"quit", @"instance": self->_ours.allObjects[i] }, NO, 10, nil, nil);
    });
    exit(kOK);
  });
}
@end

int MCP(NSArray<NSString *> *args) {
  if (args.count) {
    return Usage();
  }
  Session *session = [Session new];
  static dispatch_source_t signals[3];
  const int ends[3] = { SIGTERM, SIGINT, SIGHUP };
  for (int i = 0; i < 3; i++) {
    signal(ends[i], SIG_IGN);
    signals[i] = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, (uintptr_t)ends[i], 0, dispatch_get_global_queue(0, 0));
    dispatch_source_set_event_handler(signals[i], ^{
      [session end];
    });
    dispatch_resume(signals[i]);
  }
  char *line = NULL;
  size_t size = 0;
  ssize_t n;
  while ((n = getline(&line, &size, stdin)) > 0) {
    @autoreleasepool {
      if (n > 1) {
        [session receive:[NSData dataWithBytes:line length:(NSUInteger)n]];
      }
    }
  }
  [session end];
  dispatch_main();
}
