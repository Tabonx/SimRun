// docpickerhost.m — host side of the document picker bridge (see include/docpicker.h, docs/docpicker.md).
#import "docpickerhost.h"
#import "closed/closed.h"
#import "isolation/isolation.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <xpc/xpc.h>
#include <sys/stat.h>
#include "docpicker.h"

xpc_endpoint_t xpc_endpoint_create(xpc_connection_t);
mach_port_t xpc_endpoint_copy_listener_port_4sim(xpc_endpoint_t);
void xpc_connection_enable_sim2host_4sim(xpc_connection_t);   // sim clients speak the sim2host wire format (gpuhost.m)
pid_t xpc_connection_get_pid(xpc_connection_t);

static id Object(xpc_object_t value) {
  xpc_type_t type = xpc_get_type(value);
  if (type == XPC_TYPE_STRING) {
    return @(xpc_string_get_string_ptr(value));
  }
  if (type == XPC_TYPE_BOOL) {
    return @(xpc_bool_get_value(value));
  }
  if (type != XPC_TYPE_ARRAY) {
    return nil;
  }
  NSMutableArray *all = [NSMutableArray array];
  for (size_t i = 0; i < xpc_array_get_count(value); i++) {
    id one = Object(xpc_array_get_value(value, i));
    [all addObjectsFromArray:one ? @[ one ] : @[]];
  }
  return all;
}
static NSDictionary *Asked(xpc_object_t m) {
  NSMutableDictionary *asked = [NSMutableDictionary dictionary];
  xpc_dictionary_apply(m, ^bool(const char *key, xpc_object_t value) {
    [asked setValue:Object(value) forKey:@(key)];
    return true;
  });
  return asked;
}
static BOOL Saves(NSDictionary *asked) {
  return [asked[@"panel"] isEqual:@"save"];
}

// What an open panel may choose for the app's types: nil = any file. A type that stands for any file (public.item,
// public.data, public.content) means no filter; types the Mac doesn't know only count through their extensions.
static NSArray<UTType *> *AllowedTypes(NSArray<NSString *> *identifiers, NSArray<NSString *> *extensions) {
  NSMutableArray<UTType *> *types = [NSMutableArray array];
  for (NSString *i in identifiers) {
    UTType *t = [UTType typeWithIdentifier:i];
    if (!t || t.dynamic) {
      continue;
    }
    if ([t isEqual:UTTypeItem] || [t isEqual:UTTypeData] || [t isEqual:UTTypeContent]) {
      return nil;
    }
    if (![t conformsToType:UTTypeDirectory] || [t conformsToType:UTTypePackage]) {
      [types addObject:t];
    }
  }
  for (NSString *e in extensions) {
    UTType *t = [UTType typeWithFilenameExtension:e];
    if (t) {
      [types addObject:t];
    }
  }
  return types.count ? types : nil;
}

// ---------------------------------------------------------------- choosing without a panel
static BOOL IsFolder(NSString *path) {   // a directory that isn't a package (which panels treat as files)
  BOOL dir = NO;
  return [NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&dir] && dir && ![NSWorkspace.sharedWorkspace isFilePackageAtPath:path];
}

// Why an open picker can't take `path` (one item), or nil.
static NSString *OpenProblem(NSDictionary *asked, NSString *path) {
  if (![NSFileManager.defaultManager fileExistsAtPath:path]) {
    return [NSString stringWithFormat:@"No such file: %@", path];
  }
  if (IsFolder(path)) {
    return [asked[@"directories"] boolValue] ? nil : [NSString stringWithFormat:@"%@ is a folder, and the picker takes files", path];
  }
  if (![asked[@"files"] boolValue]) {
    return [NSString stringWithFormat:@"%@ is a file, and the picker takes folders", path];
  }
  NSArray<UTType *> *allowed = AllowedTypes(asked[@"types"], asked[@"extensions"]);
  if (!allowed) {
    return nil;
  }
  for (NSString *e in asked[@"extensions"]) {
    if ([path.pathExtension caseInsensitiveCompare:e] == NSOrderedSame) {
      return nil;
    }
  }
  UTType *t = nil;
  [[NSURL fileURLWithPath:path] getResourceValue:&t forKey:NSURLContentTypeKey error:NULL];
  if (!t && path.pathExtension.length) {
    t = [UTType typeWithFilenameExtension:path.pathExtension];
  }
  for (UTType *a in allowed) {
    if ([t conformsToType:a]) {
      return nil;
    }
  }
  return [NSString stringWithFormat:@"%@ (%@) isn't of a type the picker takes: %@", path.lastPathComponent, t.identifier ?: @"unknown type",
          [[allowed valueForKey:@"identifier"] componentsJoinedByString:@", "]];
}

// `name` in `dir`, numbered ("name 2.ext", …) if something is there already.
static NSString *UniquePath(NSString *dir, NSString *name) {
  NSString *p = [dir stringByAppendingPathComponent:name];
  for (int n = 2; [NSFileManager.defaultManager fileExistsAtPath:p]; n++) {
    NSString *base = [name.stringByDeletingPathExtension stringByAppendingFormat:@" %d", n];
    p = [dir stringByAppendingPathComponent:name.pathExtension.length ? [base stringByAppendingPathExtension:name.pathExtension] : base];
  }
  return p;
}
static NSString *SaveName(NSDictionary *asked) {
  return [asked[@"name"] length] ? asked[@"name"] : @"Untitled";
}

// What the app gets when `paths` are chosen (as a user could in its panel), or why they can't be: a save
// panel takes one path (a folder: the suggested name in it), an open panel what it can choose.
static NSArray<NSString *> *Answer(NSDictionary *asked, NSArray<NSString *> *paths, NSString **why) {
  NSMutableArray<NSString *> *out = [NSMutableArray array];
  for (NSString *p in paths) {
    [out addObject:p.stringByStandardizingPath];
  }
  if (Saves(asked)) {
    if (out.count != 1) {
      *why = @"A save picker takes one path: a file to write, or a folder to write into";
      return nil;
    }
    NSString *p = out[0];
    if (IsFolder(p)) {
      return @[ [p stringByAppendingPathComponent:SaveName(asked)] ];
    }
    if (!IsFolder(p.stringByDeletingLastPathComponent)) {
      *why = [NSString stringWithFormat:@"No such folder: %@", p.stringByDeletingLastPathComponent];
      return nil;
    }
    return out;
  }
  if (!out.count) {
    *why = @"Nothing to choose";
    return nil;
  }
  if (out.count > 1 && ![asked[@"multiple"] boolValue]) {
    *why = @"The picker takes one item";
    return nil;
  }
  for (NSString *p in out) {
    if ((*why = OpenProblem(asked, p))) {
      return nil;
    }
  }
  return out;
}

// What a picker gets from the app's presets (skyroom run --pick): an open picker the files it can take (the files
// given, and those directly in the folders given, by name), or the folders; just the first unless it takes several. A
// save picker writes into the first folder (numbered if the name is taken). nil (and why) if nothing fits.
static NSArray<NSString *> *FromPresets(NSDictionary *asked, NSArray<NSString *> *presets, NSString **why) {
  NSFileManager *fm = NSFileManager.defaultManager;
  if (Saves(asked)) {
    for (NSString *p in presets) {
      if (IsFolder(p)) {
        return @[ UniquePath(p, SaveName(asked)) ];
      }
    }
    *why = @"no folder to save into among the files given with --pick";
    return nil;
  }
  NSMutableArray<NSString *> *files = [NSMutableArray array], *folders = [NSMutableArray array];
  for (NSString *p in presets) {
    if (!IsFolder(p)) {
      [files addObject:p];
      continue;
    }
    [folders addObject:p];
    for (NSString *name in [[fm contentsOfDirectoryAtPath:p error:NULL] sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
      NSString *file = [p stringByAppendingPathComponent:name];
      if (![name hasPrefix:@"."] && !SRNeedsConsent(file) && !IsFolder(file)) {
        [files addObject:file];
      }
    }
  }
  NSMutableArray<NSString *> *fit = [NSMutableArray array];
  for (NSString *p in [files arrayByAddingObjectsFromArray:folders]) {
    if (!OpenProblem(asked, p)) {
      [fit addObject:p];
    }
  }
  if (!fit.count) {
    *why = @"none of the files given with --pick is of a kind the picker takes";
    return nil;
  }
  return [asked[@"multiple"] boolValue] ? fit : @[ fit[0] ];
}

// ---------------------------------------------------------------- picks
@implementation SRPickerApp
@end

// A picker the app has open: answered once, from its panel, the presets or skyroom pick.
@interface SRPickRequest : NSObject
@property pid_t pid;
@property NSDictionary *asked;
@property (copy) void (^answer)(NSDictionary *reply);
@property NSSavePanel *panel;   // nil: none shown
@property BOOL answered;
@end
@implementation SRPickRequest
@end

// A skyroom pick waiting for the app's next picker.
@interface SRPickWaiter : NSObject
@property pid_t pid;
@property NSArray<NSString *> *paths;
@property (copy) void (^done)(NSArray<NSString *> *, NSString *);
@end
@implementation SRPickWaiter
@end

@implementation SRDocumentPickerHost {
  SRPickerApp * (^_appForPid)(pid_t);
  xpc_connection_t _listener;
  NSMutableDictionary<NSNumber *, SRPickRequest *> *_requests;   // by app pid: the picker it has open
  NSMutableDictionary<NSNumber *, SRPickWaiter *> *_waiters;     // by app pid: a skyroom pick for its next picker
  struct stat _executable;                                       // SkyRoom's executable when it started
}

// Open and save panels run in a macOS service that checks the app asking for one against its bundle on disk. Once
// SkyRoom.app has been rebuilt under a running SkyRoom, the service turns that SkyRoom away (AppKit logs "an error occurred
// while attempting to obtain endpoint for listener 'com.apple.view-bridge'") and the app's picker sees its connection
// interrupted. Nothing short of reopening SkyRoom fixes that, so say so.
- (BOOL)bundleReplaced {
  struct stat now;
  return stat(NSBundle.mainBundle.executablePath.fileSystemRepresentation, &now) != 0
      || now.st_ino != _executable.st_ino || now.st_dev != _executable.st_dev;
}

- (instancetype)initWithAppForPid:(SRPickerApp * (^)(pid_t))appForPid {
  if ((self = [super init])) {
    _appForPid = [appForPid copy];
    _requests = [NSMutableDictionary dictionary];
    _waiters = [NSMutableDictionary dictionary];
    stat(NSBundle.mainBundle.executablePath.fileSystemRepresentation, &_executable);
  }
  return self;
}

// Everything runs on the main queue: panels are AppKit.
- (mach_port_t)start {
  _listener = xpc_connection_create(NULL, dispatch_get_main_queue());
  xpc_connection_enable_sim2host_4sim(_listener);
  xpc_connection_set_event_handler(_listener, ^(xpc_object_t peer) {
    if (xpc_get_type(peer) == XPC_TYPE_CONNECTION) {
      [self accept:peer];
    }
  });
  xpc_connection_activate(_listener);
  xpc_endpoint_t ep = xpc_endpoint_create(_listener);
  return ep ? xpc_endpoint_copy_listener_port_4sim(ep) : MACH_PORT_NULL;
}

- (void)accept:(xpc_connection_t)peer {
  pid_t pid = xpc_connection_get_pid(peer);
  xpc_connection_set_target_queue(peer, dispatch_get_main_queue());
  xpc_connection_set_event_handler(peer, ^(xpc_object_t m) {
    if (xpc_get_type(m) == XPC_TYPE_ERROR) {   // the app is gone: so is its picker, and no picker will come
      if (m == XPC_ERROR_CONNECTION_INVALID) {
        [self forgetPid:pid];
        xpc_connection_cancel(peer);
      }
      return;
    }
    if (xpc_get_type(m) != XPC_TYPE_DICTIONARY) {
      return;
    }
    const char *op = xpc_dictionary_get_string(m, "op");
    if (op && !strcmp(op, "cancel")) {   // the app dismissed its picker
      [self cancelForPid:pid];
      return;
    }
    xpc_object_t reply = xpc_dictionary_create_reply(m);
    if (!reply) {
      return;
    }
    if (!op || strcmp(op, "choose")) {
      xpc_dictionary_set_string(reply, "error", "unknown op");
      xpc_connection_send_message(peer, reply);
      return;
    }
    [self choose:Asked(m) forPid:pid answer:^(NSDictionary *answer) {
      if (answer[@"error"]) {
        xpc_dictionary_set_string(reply, "error", [answer[@"error"] UTF8String]);
      }
      for (NSString *key in @[ @"paths", @"tokens" ]) {
        xpc_object_t all = xpc_array_create(NULL, 0);
        for (NSString *one in answer[key]) {
          xpc_array_set_string(all, XPC_ARRAY_APPEND, one.UTF8String);
        }
        xpc_dictionary_set_value(reply, key.UTF8String, all);
      }
      xpc_connection_send_message(peer, reply);
    }];
  });
  xpc_connection_activate(peer);
}

- (void)cancelForPid:(pid_t)pid {
  [self finish:_requests[@(pid)] paths:@[]];
}
- (void)forgetPid:(pid_t)pid {
  [self cancelForPid:pid];
  SRPickWaiter *w = _waiters[@(pid)];
  if (w) {
    [_waiters removeObjectForKey:@(pid)];
    w.done(nil, @"the app went away");
  }
}

// Gives the app what was chosen (empty: cancelled), once, and takes its panel down if it is still up.
- (void)finish:(SRPickRequest *)r paths:(NSArray<NSString *> *)paths {
  if (!r || r.answered) {
    return;
  }
  r.answered = YES;
  if (_requests[@(r.pid)] == r) {
    [_requests removeObjectForKey:@(r.pid)];
  }
  NSMutableArray<NSString *> *tokens = [NSMutableArray array];
  for (NSString *p in paths) {
    NSString *token = [SRIsolation tokenForPath:p];
    [tokens addObjectsFromArray:token ? @[ token ] : @[]];
  }
  r.answer(@{ @"paths": paths, @"tokens": tokens });
  [r.panel cancel:nil];   // its completion then finds the picker answered
}

- (void)choose:(NSDictionary *)asked forPid:(pid_t)pid answer:(void (^)(NSDictionary *))answer {
  if (_requests[@(pid)]) {
    answer(@{ @"error": @"a panel is already open" });
    return;
  }
  SRPickRequest *r = [SRPickRequest new];
  r.pid = pid;
  r.asked = asked;
  r.answer = answer;
  _requests[@(pid)] = r;
  NSString *desc = [self describe:asked];

  // 1. a skyroom pick waiting for it
  SRPickWaiter *w = _waiters[@(pid)];
  if (w) {
    [_waiters removeObjectForKey:@(pid)];
    NSString *why = nil;
    NSArray *chosen = w.paths ? Answer(asked, w.paths, &why) : @[];
    w.done(chosen, why);
    if (chosen) {
      fprintf(stderr, "[skyroomd] pid %d: picker (%s) answered by skyroom pick\n", pid, desc.UTF8String);
      [self finish:r paths:chosen];
      return;
    }
  }
  // 2. the files it was launched with
  SRPickerApp *app = _appForPid ? _appForPid(pid) : nil;
  if (app.presets.count) {
    NSString *why = nil;
    NSArray *chosen = FromPresets(asked, app.presets, &why);
    if (chosen) {
      fprintf(stderr, "[skyroomd] pid %d: picker (%s) gets %s (--pick)\n", pid, desc.UTF8String, [chosen componentsJoinedByString:@", "].UTF8String);
      [self finish:r paths:chosen];
      return;
    }
    fprintf(stderr, "[skyroomd] pid %d: picker (%s): %s\n", pid, desc.UTF8String, why.UTF8String);
  }
  // 3. headless: it waits for skyroom pick (as a panel waits for the user)
  if (app.headless) {
    fprintf(stderr, "[skyroomd] pid %d: picker (%s) open, waiting for skyroom pick\n", pid, desc.UTF8String);
    return;
  }
  // 4. the Mac's panel
  if ([self bundleReplaced]) {
    NSString *why = @"SkyRoom.app was rebuilt or replaced after this SkyRoom started, and macOS no longer shows its "
                     "open and save panels: quit and reopen it, or run the app with --headless and pick with skyroom pick";
    fprintf(stderr, "[skyroomd] no file panel for pid %d: %s\n", pid, why.UTF8String);
    [_requests removeObjectForKey:@(pid)];
    answer(@{ @"error": why });
    return;
  }
  // The user is choosing for this app: bring it forward.
  [NSApp activateIgnoringOtherApps:YES];
  if (app.window.visible) {
    [app.window makeKeyAndOrderFront:nil];
  }
  [self showPanelFor:r of:app];
}
- (void)peopleChangedForPid:(pid_t)pid {
  SRPickRequest *r = _requests[@(pid)];
  SRPickerApp *app = r ? _appForPid(pid) : nil;
  if (app && !app.headless && !r.panel && ![self bundleReplaced]) {
    [self showPanelFor:r of:app];
  } else if (app.headless && r.panel) {
    NSSavePanel *panel = r.panel;
    r.panel = nil;
    [panel cancel:nil];
  }
}
- (void)showPanelFor:(SRPickRequest *)r of:(SRPickerApp *)app {
  NSDictionary *asked = r.asked;
  NSSavePanel *panel;
  if (Saves(asked)) {
    panel = [NSSavePanel savePanel];
    panel.nameFieldStringValue = SaveName(asked);
    panel.canCreateDirectories = YES;
  } else {
    NSOpenPanel *open = [NSOpenPanel openPanel];
    open.canChooseFiles = [asked[@"files"] boolValue];
    open.canChooseDirectories = [asked[@"directories"] boolValue];
    open.allowsMultipleSelection = [asked[@"multiple"] boolValue];
    open.canCreateDirectories = open.canChooseDirectories;
    open.resolvesAliases = YES;
    if (open.canChooseFiles) {
      NSArray<UTType *> *types = AllowedTypes(asked[@"types"], asked[@"extensions"]);
      if (types) {
        open.allowedContentTypes = types;
      }
    }
    panel = open;
  }
  if (asked[@"prompt"]) {
    panel.prompt = asked[@"prompt"];
  }
  if (asked[@"message"]) {
    panel.message = asked[@"message"];
  }
  if (asked[@"directory"]) {
    panel.directoryURL = [NSURL fileURLWithPath:asked[@"directory"] isDirectory:YES];
  }
  r.panel = panel;

  void (^done)(NSModalResponse) = ^(NSModalResponse response) {
    if (r.panel != panel) {
      return;   // it was taken away, not answered
    }
    NSArray<NSURL *> *urls = response != NSModalResponseOK ? @[]
                           : [panel isKindOfClass:NSOpenPanel.class] ? ((NSOpenPanel *)panel).URLs : (panel.URL ? @[ panel.URL ] : @[]);
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    for (NSURL *u in urls) {
      if (u.isFileURL) {
        [paths addObject:u.path];
      }
    }
    [self finish:r paths:paths];
  };
  if (app.window.visible && !app.window.attachedSheet) {
    [panel beginSheetModalForWindow:app.window completionHandler:done];
  } else {
    [panel beginWithCompletionHandler:done];
  }
}

// What the picker takes, for people: "one file of type public.plain-text, com.adobe.pdf", "saves \"Notes.txt\"".
- (NSString *)describe:(NSDictionary *)asked {
  NSDictionary *d = [self pickerFrom:asked];
  if (Saves(d)) {
    return [NSString stringWithFormat:@"saves \"%@\"", d[@"name"]];
  }
  BOOL files = [d[@"files"] boolValue], folders = [d[@"directories"] boolValue], multiple = [d[@"multiple"] boolValue];
  NSString *what = files && folders ? (multiple ? @"files or folders" : @"file or folder") : folders ? (multiple ? @"folders" : @"folder")
                                    : (multiple ? @"files" : @"file");
  NSArray *types = [d[@"types"] arrayByAddingObjectsFromArray:d[@"extensions"]];
  return [NSString stringWithFormat:@"takes %@ %@%@", multiple ? @"any number of" : @"one", what,
          files && types.count ? [@" of type " stringByAppendingString:[types componentsJoinedByString:@", "]] : @""];
}
- (NSDictionary *)pickerFrom:(NSDictionary *)asked {
  if (Saves(asked)) {
    return @{ @"panel": @"save", @"name": SaveName(asked) };
  }
  return @{ @"panel": @"open", @"files": @([asked[@"files"] boolValue]), @"directories": @([asked[@"directories"] boolValue]),
            @"multiple": @([asked[@"multiple"] boolValue]), @"types": asked[@"types"] ?: @[], @"extensions": asked[@"extensions"] ?: @[] };
}
- (NSDictionary *)pickerOfPid:(pid_t)pid {
  SRPickRequest *r = _requests[@(pid)];
  if (!r) {
    return nil;
  }
  NSMutableDictionary *d = [[self pickerFrom:r.asked] mutableCopy];
  d[@"description"] = [self describe:r.asked];
  return d;
}

- (id)pickForPid:(pid_t)pid paths:(NSArray<NSString *> *)paths timeout:(NSTimeInterval)timeout
            done:(void (^)(NSArray<NSString *> *, NSString *))done {
  SRPickRequest *r = _requests[@(pid)];
  if (r) {   // open now: answer it (its panel, if any, goes away)
    NSString *why = nil;
    NSArray *chosen = paths ? Answer(r.asked, paths, &why) : @[];
    if (chosen) {
      [self finish:r paths:chosen];
    }
    done(chosen, why);
    return nil;
  }
  if (timeout <= 0) {
    done(nil, @"The app has no file picker open");
    return nil;
  }
  SRPickWaiter *old = _waiters[@(pid)];
  if (old) {
    old.done(nil, @"Another skyroom pick took over");
  }
  SRPickWaiter *w = [SRPickWaiter new];
  w.pid = pid;
  w.paths = paths;
  w.done = done;
  _waiters[@(pid)] = w;
  __weak SRPickWaiter *weak = w;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    SRPickWaiter *w = weak;
    if (!w || self->_waiters[@(pid)] != w) {
      return;
    }
    [self->_waiters removeObjectForKey:@(pid)];
    w.done(nil, [NSString stringWithFormat:@"The app opened no file picker within %g s", timeout]);
  });
  return w;
}

- (void)withdrawPick:(SRPickWaiter *)w {
  if (w && _waiters[@(w.pid)] == w) {
    [_waiters removeObjectForKey:@(w.pid)];
  }
}
@end
