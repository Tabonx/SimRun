// screen.m — what a client sees of an app: its screen, its layers, and the file picker it has open (requests.m).
#import "server.h"
#import "closed/closed.h"
#import "inspector/contrast.h"
#import "inspector/layers.h"
#import "session/scriptrun.h"

@implementation SRServer (Screen)
- (void)screenshotRequest:(NSDictionary *)d client:(SRClient *)client {
  SRRequest *r = [self instanceFor:d client:client];
  if (r) {
    [self picture:r asked:d preview:NO client:client];
  }
}
// A look from outside: it doesn't count as using the app.
- (void)previewRequest:(NSDictionary *)d client:(SRClient *)client {
  NSDictionary *none = nil;
  SRRequest *r = [self instanceToLookAt:SRString(d, @"instance") profile:nil error:&none];
  if (r) {
    [self picture:r asked:d preview:YES client:client];
  } else {
    [client finish:none];
  }
}
- (void)picture:(SRRequest *)r asked:(NSDictionary *)d preview:(BOOL)preview client:(SRClient *)client {
  if (preview && r.mac) {
    [r.session takePreview:SRSeconds(d, @"height", 600) then:^(NSData *jpeg, NSString *why) {
      NSNumber *drawn = @(r.session.drawnAt);
      [client finish:why ? SRError(@"failed", @"No picture of %@: %@", r.title, why) : !jpeg ? @{} : [d[@"since"] isEqual:drawn] ? @{ @"unchanged": @YES } : @{ @"jpeg": jpeg, @"drawn": drawn }];
    }];
    return;
  }
  uint64_t drawn = r.session.drawnAt;
  if (preview && drawn && [d[@"since"] isEqual:@(drawn)]) {
    [client finish:@{ @"unchanged": @YES }];
    return;
  }
  double asked = preview ? SRSeconds(d, @"height", 600) / (r.session.screenSize.height ?: 600) : SRSeconds(d, @"scale", 0);
  void (^take)(BOOL, NSNumber *) = ^(BOOL gone, NSNumber *moving) {
    if (gone || r.exitStatus) {
      [self tell:client goneApp:r when:@"before its picture was taken"];
      return;
    }
    NSString *clip = SRString(d, @"clip");
    [r.session takeScreenshot:preview ? @"public.jpeg" : @"public.png" scale:asked clip:clip ? NSRectFromString(clip) : CGRectNull then:^(NSData *image, double scale, NSString *why) {
      if (preview) {
        [client finish:image ? @{ @"jpeg": image, @"drawn": @(drawn) } : @{}];
        return;
      }
      NSMutableDictionary *reply = image ? [@{ @"png": image, @"scale": @(scale) } mutableCopy] : nil;
      reply[@"moving"] = moving;
      [client finish:reply ?: SRError(@"failed", @"No picture of %@: %@", r.title, why)];
    }];
  };
  // A manual clock stands still between scripts: what there is to see is what the last one left.
  if (preview || [d[@"now"] isEqual:@YES] || r.session.suspended || [r.env containsObject:@"CLOCK_RATE=manual"]) {
    take(NO, nil);
  } else {
    [self whenSettled:r do:take];
  }
}

// Once nothing moves on the app's screen and no request is under way (app.waitForIdle()), or a second after that gives up:
// the main thread may be blocked.
- (void)whenSettled:(SRRequest *)r do:(void (^)(BOOL gone, NSNumber *moving))block {
  __block BOOL done = NO;
  __block SRScriptRun *run = nil;
  void (^once)(BOOL, BOOL) = ^(BOOL gone, BOOL moving) {
    if (!done) {
      done = YES;
      run = nil;
      block(gone, @(moving));
    }
  };
  run = [r.session runScript:@"return await app.waitForIdle({ resume: true })" flags:0 output:^(NSString *key, NSString *text) {
    dispatch_async(dispatch_get_main_queue(), ^{
      once([key isEqual:@"gone"], ![key isEqual:@"result"] || ![text isEqual:@"true"]);
    });
  }];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, run ? (int64_t)(([self longestWaitOf:r] + 1) * NSEC_PER_SEC) : 0), dispatch_get_main_queue(), ^{
    once(NO, YES);
  });
}

- (SRDocumentPickerHost *)docPicker {
  __weak SRServer *weakSelf = self;
  _docPicker = _docPicker ?: [[SRDocumentPickerHost alloc] initWithAppForPid:^SRPickerApp *(pid_t pid) {
    SRServer *s = weakSelf;
    for (SRRequest *r in s ? s->_runs.running : @[]) {
      if (r.pid == pid) {
        SRPickerApp *a = [SRPickerApp new];
        a.window = r.session.window;
        a.headless = !r.session.attended;
        a.presets = r.pickPresets;
        return a;
      }
    }
    return nil;
  }];
  return _docPicker;
}

// `pick`: answer the app's file picker (the one open, or the next within `timeout` s), or say what it asks for.
- (void)pickRequest:(NSDictionary *)d client:(SRClient *)client {
  SRRequest *r = [self instanceFor:d client:client];
  if (!r) {
    return;
  }
  pid_t pid = r.session.pid;
  NSArray<NSString *> *paths = d[@"paths"];
  for (NSString *p in paths) {
    if (!p.absolutePath) {
      [client finish:SRError(@"usage", @"%@ isn't an absolute path", p)];
      return;
    }
  }
  NSString *closed = SRProblemWithPaths(paths);
  if (closed) {
    [client finish:SRError(@"failed", @"%@", closed)];
    return;
  }
  if (!paths.count && ![d[@"cancel"] isEqual:@YES]) {   // what is open?
    NSDictionary *picker = [self.docPicker pickerOfPid:pid];
    [client finish:picker ? @{ @"picker": picker } : @{}];
    return;
  }
  NSTimeInterval timeout = d[@"timeout"] ? [d[@"timeout"] doubleValue] : 10;
  id token = [self.docPicker pickForPid:pid paths:paths.count ? paths : nil timeout:timeout done:^(NSArray<NSString *> *chosen, NSString *why) {
    [client finish:chosen ? @{ @"chosen": chosen } : SRError(@"failed", @"%@", why ?: @"Not picked")];
  }];
  if (!token) {
    return;   // answered at once
  }
  // the client going away (Ctrl-C) withdraws its answer
  __weak SRDocumentPickerHost *picker = _docPicker;
  client.onGone = ^{
    [picker withdrawPick:token];
  };
  __weak id waiter = token;
  __weak SRClient *waiting = client;
  [r afterExit:^{
    if (waiter) {
      SRClient *client = waiting;
      [picker withdrawPick:waiter];
      [self tell:client goneApp:r when:@"before it opened a file picker"];
    }
  }];
}

// `inspect`: the app's layer tree as text (and, with `png`, the Mac copy drawn as PNG, `3d` spread out in depth), then with `watch` a line per
// update until the client goes away. With `check`, the live copy's text and a fresh copy's, to compare: the app is
// asked for its whole tree again.
- (void)inspectRequest:(NSDictionary *)d client:(SRClient *)client {
  SRRequest *r = [self instanceFor:d client:client];
  if (!r) {
    return;
  }
  if (r.session.suspended) {
    [client finish:SRError(@"failed", @"%@ is suspended. Run skyroom foreground %d first", r.title, r.pid)];
    return;
  }
  if (!d[@"at"] || [r.env containsObject:@"CLOCK_RATE=manual"]) {
    [self inspect:r asked:d moving:nil client:client];
    return;
  }
  [self whenSettled:r do:^(BOOL gone, NSNumber *moving) {   // the colors are of a picture
    if (gone || r.exitStatus) {
      [self tell:client goneApp:r when:@"before it was inspected"];
    } else {
      [self inspect:r asked:d moving:moving client:client];
    }
  }];
}
- (void)inspect:(SRRequest *)r asked:(NSDictionary *)d moving:(NSNumber *)moving client:(SRClient *)client {
  __weak SRSession *s = r.session;   // it holds the observer, which holds finish
  __weak SRRequest *used = r;
  BOOL watch = [d[@"watch"] isEqual:@YES], png = [d[@"png"] isEqual:@YES], check = [d[@"check"] isEqual:@YES], explode = [d[@"3d"] isEqual:@YES];
  __block id token = nil;
  __block BOOL closed = NO;
  __block int stage = 0;   // 0: waiting for the tree; 1 (check): waiting for the fresh tree; 2: watching; 3 (at): waiting for the elements
  __block NSString *before = nil;
  void (^finish)(NSDictionary *) = ^(NSDictionary *last) {
    if (closed) {
      return;
    }
    closed = YES;
    used.inspectors--;
    [used askedFor];
    [s removeLayerObserver:token];
    token = nil;
    [client finish:last];
  };
  token = [s addLayerObserver:^(SRLayerMirror *m, NSDictionary *changes) {
    if (closed) {
      return;
    }
    if (!changes) {
      finish(SRError(@"app_exited", @"the app went away"));
      return;
    }
    if (stage == 0 && check) {
      before = m.treeDescription;
      stage = 1;
      [s resyncLayers];
      return;
    }
    if (stage == 1) {
      if ([changes[@"full"] isEqual:@YES]) {
        finish(@{ @"tree": m.treeDescription, @"before": before });
      }
      return;
    }
    if (stage == 0) {
      NSArray<NSNumber *> *at = d[@"at"];
      CGPoint point = CGPointMake(at.firstObject.doubleValue, at.lastObject.doubleValue);
      NSArray<NSNumber *> *there = at ? [m nodesAtPoint:point] : nil;
      NSMutableDictionary *reply = [NSMutableDictionary dictionaryWithObject:at ? @"" : m.treeDescription forKey:@"tree"];
      NSMutableArray<NSMutableDictionary *> *listed = [NSMutableArray array];
      if ([d[@"layers"] isEqual:@YES]) {
        NSArray<NSDictionary *> *layers = m.layerList;
        for (NSNumber *nid in there) {
          NSMutableDictionary *layer = [[layers filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"id == %@", nid]].firstObject mutableCopy] ?: [@{ @"id": nid } mutableCopy];   // none in a mask
          CGRect r = [m screenRectOfNode:nid];
          layer[@"screen"] = @{ @"x": @(r.origin.x), @"y": @(r.origin.y), @"width": @(r.size.width), @"height": @(r.size.height) };
          [listed addObject:layer];
        }
        reply[@"layers"] = at ? listed : layers;
      }
      if (png) {
        NSData *data = explode ? [SRLayerScene PNGOfMirror:m size:CGSizeMake(1400, 1400)] : [m PNGWithScale:2];
        if (data) {
          reply[@"png"] = data;
        }
      }
      if (at) {
        stage = 3;
        reply[@"moving"] = moving;
        __block SRLayerMirror *held = [m clone];
        [s takeScreenshot:@"public.png" scale:0 clip:CGRectNull then:^(NSData *data, double scale, NSString *why) {
          dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSMutableDictionary<NSNumber *, NSDictionary *> *contrasts = [NSMutableDictionary dictionary];
            @autoreleasepool {
              CGImageRef picture = [NSBitmapImageRep imageRepWithData:data].CGImage;
              NSData *pixels = picture ? SRPixelsOf(picture) : nil;
              for (NSNumber *nid in there) {
                contrasts[nid] = SRContrastOf(held, nid, pixels, CGImageGetWidth(picture), why);
              }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
              NSMutableString *lines = [NSMutableString string];
              [there enumerateObjectsUsingBlock:^(NSNumber *nid, NSUInteger i, BOOL *stop) {
                if (i < listed.count) {
                  listed[i][@"seen"] = contrasts[nid];
                }
                [lines appendFormat:@"%@%@\n", [held describeNode:nid], SRSaidOfContrast(contrasts[nid])];
              }];
              held = nil;   // layers that go on a thread without a run loop leak
              SRElementsAt(s, point, ^(NSArray *elements, NSString *text) {
                reply[@"elements"] = elements;
                reply[@"tree"] = [lines stringByAppendingFormat:@"%@\n", text];
                finish(reply);
              });
            });
          });
        }];
        return;
      }
      if (!watch) {
        finish(reply);
        return;
      }
      stage = 2;
      [client send:reply];
      return;
    }
    if (stage == 2 && changes.count) {
      [client send:@{ @"changes": [m describeChanges:changes] }];
    }
  }];
  if (!token) {
    [client finish:r.session.usable ? SRError(@"failed", @"%@ can't be inspected (launched with SCRIPT_DISABLE)", r.title)
                                  : SRError(@"timeout", @"%@ is still launching", r.title)];
    return;
  }
  r.inspectors += !closed;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    if (!closed && stage != 2) {
      finish(SRError(@"timeout", @"The app didn't answer the inspection request"));
    }
  });
  // the client going away (Ctrl-C on --watch) stops it
  client.onGone = ^{
    finish(nil);
  };
}
@end
