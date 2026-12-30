#import "actions.h"
#import "running/running.h"

@interface SRRunList : NSView
@end
@implementation SRRunList
- (BOOL)isFlipped {
  return YES;
}
@end

@implementation SRRunActions {
  NSWindow *_window;
  SRWatch *_watch;
  NSAlert *_review;
  NSArray<SRThing *> *_reviewing;
  NSMutableIndexSet *_checked;
}
- (instancetype)initWithWatch:(SRWatch *)watch window:(NSWindow *)window {
  if ((self = [super init])) {
    _watch = watch;
    _window = window;
  }
  return self;
}
- (void)ask:(NSString *)question text:(NSString *)text lines:(NSArray<NSString *> *)lines button:(NSString *)button then:(dispatch_block_t)block {
  if (!_window.visible || _window.attachedSheet) {
    return;
  }
  NSAlert *alert = [NSAlert new];
  alert.messageText = question;
  alert.informativeText = text;
  if (lines.count) {
    NSTextField *names = [NSTextField wrappingLabelWithString:[lines componentsJoinedByString:@"\n"]];
    CGFloat height = ceil([names.cell cellSizeForBounds:NSMakeRect(0, 0, 436, CGFLOAT_MAX)].height);
    names.frame = NSMakeRect(4, 0, 440, height);
    SRRunList *list = [[SRRunList alloc] initWithFrame:NSMakeRect(0, 0, 444, height)];
    [list addSubview:names];
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 464, MIN(220, height))];
    scroll.drawsBackground = NO;
    scroll.hasVerticalScroller = YES;
    scroll.documentView = list;
    alert.accessoryView = scroll;
  }
  if (button) {
    [alert addButtonWithTitle:button].hasDestructiveAction = YES;
    [alert addButtonWithTitle:@"Cancel"];
  }
  alert.window.preventsApplicationTerminationWhenModal = NO;
  [alert beginSheetModalForWindow:_window
                completionHandler:^(NSModalResponse response) {
                  if (block && response == NSAlertFirstButtonReturn) {
                    block();
                  }
                }];
}
- (void)forceServer:(SRThings *)group {
  NSString *title = [NSString stringWithFormat:@"Force server %@ to quit?", group.server[@"pid"]];
  [self ask:title
        text:@"All its runs will end. These are the last known runs. There may be more."
       lines:[group.all valueForKey:@"details"]
      button:@"Force Quit"
        then:^{
          [self->_watch forceServer:group];
        }];
}
- (void)quit:(NSArray<SRThing *> *)runs {
  if (!runs.count || _window.attachedSheet) {
    return;
  }
  [_watch recheck:runs
             then:^{
               NSUInteger agents = 0, waiting = 0, simulators = 0, force = 0;
               NSMutableArray *live = [NSMutableArray array], *skipped = [NSMutableArray array];
               for (SRThing *t in runs) {
                 if (!t.canQuit) {
                   if (t.state != SRThingEnded) {
                     [skipped addObject:t.details];
                   }
                   continue;
                 }
                 [live addObject:t];
                 agents += t.agent && t.unused < kSRLeftBehind;
                 waiting += [t.info[@"attached"] boolValue];
                 simulators += t.simulator && t.usedNow;
                 force += t.overdue;
               }
               if (!self->_window.visible || self->_window.attachedSheet) {
                 return;
               }
               dispatch_block_t quit = ^{
                 for (SRThing *t in live) {
                   if (t.overdue) {
                     [self->_watch force:t];
                   } else {
                     [self->_watch stop:t];
                   }
                 }
               };
               NSMutableArray *lines = [NSMutableArray array];
               if (agents) {
                 [lines addObject:[NSString stringWithFormat:@"An agent used %lu of these runs in the last 15 minutes.", (unsigned long)agents]];
               }
               if (waiting) {
                 [lines addObject:[NSString stringWithFormat:@"A terminal is waiting for %lu. Its command will end too.", (unsigned long)waiting]];
               }
               if (simulators) {
                 [lines addObject:[NSString stringWithFormat:@"%@ in use.", SRCount(simulators, @"simulator")]];
               }
               if (force) {
                 [lines addObject:[NSString stringWithFormat:@"%@ will be forced to quit.", SRCount(force, @"run")]];
               }
               if (lines.count) {
                 NSString *verb = force == live.count ? @"Force Quit" : SRQuitTitle(live);
                 NSMutableArray *names = [[live valueForKey:@"details"] mutableCopy];
                 if (skipped.count) {
                   [names addObject:@"\nWill skip"];
                   [names addObjectsFromArray:skipped];
                 }
                 [self ask:[verb stringByAppendingString:@"?"] text:[lines componentsJoinedByString:@"\n"] lines:names button:verb then:quit];
               } else {
                 quit();
                 if (skipped.count) {
                   [self ask:@"Couldn’t quit these runs" text:@"They may already be quitting or their server can’t quit them." lines:skipped button:nil then:nil];
                 }
               }
             }];
}
- (void)quitUnused:(NSArray<SRThing *> *)runs {
  [_watch stopUnused:runs
                kept:^(NSArray *kept) {
                  if (kept.count) {
                    [self ask:@"Kept running" text:@"These were in use again or didn’t confirm that they quit." lines:[kept valueForKey:@"details"] button:nil then:nil];
                  }
                }];
}
- (void)check:(NSButton *)sender {
  if (sender) {
    if (sender.state == NSControlStateValueOn) {
      [_checked addIndex:sender.tag];
    } else {
      [_checked removeIndex:sender.tag];
    }
  }
  NSButton *quit = _review.buttons.firstObject;
  quit.enabled = _checked.count > 0;
  quit.title = _checked.count ? SRQuitTitle([_reviewing objectsAtIndexes:_checked]) : @"Quit";
}
- (void)review:(NSArray<SRThing *> *)runs {
  if (!runs.count || _window.attachedSheet) {
    return;
  }
  _reviewing = SRSortedRuns(runs);
  _checked = [NSMutableIndexSet indexSet];
  _review = [NSAlert new];
  _review.messageText = @"Review Unused";
  _review.informativeText = @"No one is watching these runs and nobody has used them for 15 minutes. Simulator use is estimated.";
  SRRunList *list = [SRRunList new];
  CGFloat y = 0;
  for (NSUInteger n = 0; n < _reviewing.count; n++) {
    SRThing *t = _reviewing[n];
    NSButton *box = [NSButton checkboxWithTitle:t.name target:self action:@selector(check:)];
    box.tag = n;
    if (!t.simulator) {
      [_checked addIndex:n];
      box.state = NSControlStateValueOn;
    }
    box.frame = NSMakeRect(0, y, 360, 20);
    NSTextField *memory = [NSTextField labelWithString:SRDescribeMemory(t.memory)];
    memory.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightRegular];
    memory.alignment = NSTextAlignmentRight;
    memory.frame = NSMakeRect(362, y + 2, 84, 16);
    NSString *line = t.simulator ? [NSString stringWithFormat:@"Simulator · %@ · %@", t.device, t.info[@"udid"]]
                                 : [NSString stringWithFormat:@"%@ · %@ · %@ · %@ · Server %@", t.checkout, t.profile, t.agent ? @"agent" : @"you", t.device, t.group.server[@"pid"]];
    NSString *detail = [NSString stringWithFormat:@"%@ · %@", line, SRDescribeDuration(t.unused)];
    box.accessibilityLabel = [NSString stringWithFormat:@"%@, %@, %@", t.name, detail, memory.stringValue];
    NSTextField *label = [NSTextField wrappingLabelWithString:detail];
    label.textColor = NSColor.secondaryLabelColor;
    label.font = [NSFont systemFontOfSize:11];
    label.frame = NSMakeRect(19, y + 20, 420, ceil([label.cell cellSizeForBounds:NSMakeRect(0, 0, 416, CGFLOAT_MAX)].height));
    [list addSubview:box];
    [list addSubview:memory];
    [list addSubview:label];
    y = NSMaxY(label.frame) + 10;
  }
  list.frame = NSMakeRect(0, 0, 448, y);
  NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 468, MIN(y, 260))];
  scroll.hasVerticalScroller = YES;
  scroll.drawsBackground = NO;
  scroll.documentView = list;
  _review.accessoryView = scroll;
  [_review addButtonWithTitle:@"Quit"];
  [_review addButtonWithTitle:@"Cancel"];
  [self check:nil];
  _review.window.preventsApplicationTerminationWhenModal = NO;
  [_review beginSheetModalForWindow:_window
                  completionHandler:^(NSModalResponse response) {
                    if (response == NSAlertFirstButtonReturn) {
                      [self quitUnused:[self->_reviewing objectsAtIndexes:self->_checked]];
                    }
                    self->_review = nil;
                    self->_reviewing = nil;
                    self->_checked = nil;
                  }];
}
@end
