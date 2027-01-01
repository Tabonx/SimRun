// runwindow.m — what a run's window says of its run, and does with it (server.h).
#import "server.h"
#import "crash/foragent.h"
#import "hub/presentation.h"
#import "inspector/layers.h"

static NSImage *Symbol(NSString *name, NSColor *color) {
  NSImage *image = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
  return [image imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[ NSColor.whiteColor, color ]]];
}

@implementation SRServer (RunWindow)
- (void)prepareWindowOf:(SRRequest *)r {
  __weak SRServer *weakSelf = self;
  __weak SRRequest *weakRequest = r;
  SRSession *s = r.session;
  s.placeName = [NSString stringWithFormat:@"%@ %@", r.identifier, r.device.identifier];
  s.whileStarting = ^SRStateView * {
    SRRequest *run = weakRequest;
    NSImage *icon = run.appPath ? [SRAppInfo infoWithPath:run.appPath].icon : Symbol(@"app.dashed", NSColor.secondaryLabelColor);
    return [[SRStateView alloc] initWithImage:icon title:[NSString stringWithFormat:@"Starting %@…", run.title] text:@"It hasn’t shown anything yet." code:nil
                                      buttons:@[ SRBlockButton(@"Quit", ^{
      [weakSelf quitRun:weakRequest];
    }) ] card:NO];
  };
  __weak NSWindow *window = s.window;
  s.onInspector = ^(BOOL conditions) {
    SRRequest *run = [weakSelf requestForWindow:window];
    if (conditions) {
      [weakSelf toggle:SRTabConditions of:run];
    } else {
      [weakSelf toggleInspectorOf:run];
    }
  };
  s.onMark = ^{
    [weakSelf markOn:weakRequest];
  };
  s.menuForFrame = ^NSMenu * {
    return [weakSelf frameMenuFor:window];
  };
}

- (NSMenu *)frameMenuFor:(NSWindow *)window {
  SRRequest *r = [self requestForWindow:window];
  NSMenu *menu = [NSMenu new];
  if (r.session && !r.byPerson) {
    [self addItem:@"Take Over" action:@selector(changeControl:) key:@"" to:menu];
    [menu addItem:NSMenuItem.separatorItem];
  }
  [self addItem:@"Copy Screenshot" action:@selector(copyScreenshot:) key:@"s" to:menu];
  [self addItem:@"Save Screenshot…" action:@selector(saveScreenshot:) key:@"" to:menu];
  if (r.session) {
    [self addItem:@"Use the Mac’s Clipboard" action:@selector(toggleMacClipboard:) key:@"" to:menu];
    if (@available(macOS 14.4, *)) {
      menu.itemArray.lastObject.subtitle = !r.headless ? nil : r.macClipboard ? (r.byPerson ? @"For this run" : @"For this run, until you give it back") : @"It has one of its own now";
    }
  }
  [menu addItem:NSMenuItem.separatorItem];
  [self addTabsTo:menu];
  [self addItem:@"Mark for Agent" action:@selector(markForAgent:) key:@"a" to:menu];
  [self addItem:@"Hide Frame" action:@selector(toggleFrame:) key:@"" to:menu];
  [menu addItem:NSMenuItem.separatorItem];
  [self addItem:@"Relaunch" action:@selector(relaunchFrontApp:) key:@"r" to:menu];
  [self addItem:r.session ? [@"Quit " stringByAppendingString:r.title] : @"Close Window" action:@selector(quitFrontApp:) key:@"q" to:menu];
  for (NSMenuItem *item in menu.itemArray) {
    item.representedObject = window;
    if (item.action == @selector(relaunchFrontApp:) || item.action == @selector(quitFrontApp:)) {
      item.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    }
  }
  return menu;
}

- (void)nameWindows {
  NSMutableOrderedSet<SRRequest *> *runs = [NSMutableOrderedSet orderedSetWithArray:_runs.running];
  [runs addObjectsFromArray:self.requestsWithWindow];
  for (SRRequest *r in _runs.running) {
    if (r.replaces) {   // about to give it its window
      [runs removeObject:r.replaces];
    }
  }
  [runs filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(SRRequest *r, id b) {
    return r.record != nil;
  }]];
  NSMutableArray<SRThing *> *things = [NSMutableArray array];
  for (SRRequest *r in runs) {
    [things addObject:[SRThing ended:r.record]];
  }
  SRNameCheckouts(things, nil);
  for (NSUInteger i = 0; i < runs.count; i++) {
    [runs[i].session ?: runs[i].endedSession setFrameName:runs[i].title place:[things[i] placeAmong:things]];
  }
}

- (NSButton *)relaunchButtonFor:(SRRequest *)r {
  __weak SRServer *weakSelf = self;
  __weak SRRequest *weakRequest = r;
  NSButton *b = SRBlockButton(@"Relaunch", ^{
    [weakSelf relaunchRun:weakRequest];
  });
  b.keyEquivalent = @"\r";
  return b;
}

- (void)showEndOf:(SRRequest *)r {
  NSDictionary *exit = [self describeExit:r][@"exit"];
  NSMutableArray *buttons = [NSMutableArray arrayWithObject:[self relaunchButtonFor:r]];
  NSString *text = [NSString stringWithFormat:@"It %@.", exit[@"reason"]];
  if (r.crash) {
    __weak SRServer *weakSelf = self;
    __weak SRRequest *weakRequest = r;
    text = exit[@"why"] ?: [text stringByAppendingString:r.crash.text ? @"" : @" Looking for the crash report…"];
    [buttons addObject:SRBlockButton(@"Copy for Agent", ^{
      [weakSelf copyForAgentOf:weakRequest];
    })];
    if (exit[@"report"]) {
      [buttons addObject:SRBlockButton(@"Report", ^{
        [weakSelf openReportOf:weakRequest];
      })];
    }
  }
  [r.endedSession showState:[[SRStateView alloc] initWithImage:r.crash ? Symbol(@"xmark.octagon.fill", NSColor.systemRedColor) : Symbol(@"info.circle.fill", NSColor.secondaryLabelColor)
                                                 title:[NSString stringWithFormat:r.crash ? @"%@ crashed" : @"%@ ended", r.title]
                                                  text:text code:exit[@"where"] buttons:buttons card:YES]];
}

- (void)show:(NSString *)problem startingAgain:(SRRequest *)r {
  [r.endedSession showState:[[SRStateView alloc] initWithImage:Symbol(@"exclamationmark.triangle.fill", NSColor.systemRedColor) title:[NSString stringWithFormat:@"Couldn’t start %@", r.title]
                                                          text:problem code:nil buttons:@[ [self relaunchButtonFor:r] ] card:YES]];
}

- (NSString *)describeForAgent:(SRRequest *)r {
  return SRRunForAgent(r.record, r.request, [self conditionsOf:r], SRSkyroomCommand());
}
- (void)copyForAgentOf:(SRRequest *)r {
  [self copy:nil forAgentOf:r];
}
- (void)copy:(NSString *)mark forAgentOf:(SRRequest *)r {
  dispatch_block_t copy = ^{
    [self record:r];
    NSString *text = [mark ? [mark stringByAppendingString:@"\n"] : @"" stringByAppendingString:[self describeForAgent:r]];
    SRInspector *inspector = (r.session ?: r.endedSession).inspector;
    void (^put)(NSString *) = ^(NSString *layers) {
      [NSPasteboard.generalPasteboard clearContents];
      [NSPasteboard.generalPasteboard setString:layers ? [text stringByAppendingFormat:@"\n%@\n", layers] : text forType:NSPasteboardTypeString];
      [r.session ?: r.endedSession say:@"Copied for an agent"];
    };
    if (!mark && inspector && inspector.shows == SRTabLayers) {
      [(SRLayersView *)inspector.tabs[SRTabLayers] describeForAgent:put];
    } else {
      put(nil);
    }
  };
  if (r.crash) {
    [r.crash whenExplained:copy];
  } else if (r.session) {
    [r.session readConditions:copy];
  } else {
    copy();
  }
}
- (void)openReportOf:(SRRequest *)r {
  NSString *path = r.crash.details[@"report"];
  if (path) {
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:path]];
  }
}

// ---------------------------------------------------------------- the menus
- (void)copyForAgent:(id)s {
  [self copyForAgentOf:[self requestFor:s]];
}
- (void)openReport:(id)s {
  [self openReportOf:[self requestFor:s]];
}
- (void)changeControl:(id)s {
  SRSession *session = [self requestFor:s].session;
  if (session.inControl) {
    [session giveBack:nil];
  } else {
    [session takeOver:nil];
  }
}
- (void)copyScreenshot:(id)s {
  SRRequest *r = [self requestFor:s];
  [r.session ?: r.endedSession copyScreenshot];
}
- (void)saveScreenshot:(id)s {
  SRRequest *r = [self requestFor:s];
  [r.session ?: r.endedSession saveScreenshot];
}
- (void)toggleMacClipboard:(id)s {
  SRRequest *r = [self requestFor:s];
  r.macClipboard = !r.macClipboard;
  [_pasteboard setPid:r.pid has:r.macClipboard ? SRPasteboardsMacGeneral : SRPasteboardsOwn];
}
- (void)toggleFrame:(id)s {
  NSUserDefaults *defaults = SRDefaults();
  BOOL hidden = ![defaults boolForKey:SRFrameHidden];
  [defaults setBool:hidden forKey:SRFrameHidden];
  for (SRRequest *r in self.requestsWithWindow) {
    ((SRMirrorWindow *)(r.session ?: r.endedSession).window).frameHidden = hidden;
  }
}

// A person has come to a run or left it.
- (void)controlChanged:(NSNotification *)n {
  for (SRRequest *r in _runs.running) {
    if (r.session == n.object) {
      if (r.macClipboard && !r.session.inControl) {
        r.macClipboard = NO;
        [_pasteboard setPid:r.pid has:SRPasteboardsOwn];
      }
      [_docPicker peopleChangedForPid:r.pid];
    }
  }
  [self refreshInspectors];
}
@end
