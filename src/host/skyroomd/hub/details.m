#import "details.h"
#import "running/running.h"

static NSString *Tail(NSString *path) {
  NSFileHandle *file = [NSFileHandle fileHandleForReadingAtPath:path];
  unsigned long long size = 0;
  if (![file seekToEndReturningOffset:&size error:nil] || ![file seekToOffset:size > 8192 ? size - 8192 : 0 error:nil]) {
    return @"The log is unavailable.";
  }
  NSData *bytes = [file readDataUpToLength:8192 error:nil];
  if (!bytes.length) {
    return @"No output yet";
  }
  if (size > 8192) {
    const char *start = bytes.bytes;
    const char *newline = memchr(start, '\n', bytes.length);
    NSUInteger skip = 0;
    if (newline && newline + 1 < start + bytes.length) {
      skip = newline + 1 - start;
    } else {
      while (skip < 3 && (start[skip] & 0xC0) == 0x80) {
        skip++;
      }
    }
    bytes = [bytes subdataWithRange:NSMakeRange(skip, bytes.length - skip)];
  }
  NSString *log = [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:bytes encoding:NSISOLatin1StringEncoding];
  NSArray *lines = [[log stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsSeparatedByString:@"\n"];
  NSUInteger n = MIN(lines.count, 8);
  return log.length ? [[lines subarrayWithRange:NSMakeRange(lines.count - n, n)] componentsJoinedByString:@"\n"] : @"No output yet";
}

@interface SRDetailsDocument : NSView
@end
@implementation SRDetailsDocument
- (BOOL)isFlipped {
  return YES;
}
@end

@implementation SRRunDetails {
  NSStackView *_stack;
  NSTextField *_title, *_state, *_fields, *_log;
  NSImageView *_icon;
  NSButton *_openButton, *_quitButton, *_report;
  NSArray<SRThing *> *_runs;
  NSDate *_read;
  BOOL _reading;
}
- (void)loadView {
  _title = [NSTextField wrappingLabelWithString:@""];
  _title.font = [NSFont systemFontOfSize:16 weight:NSFontWeightSemibold];
  _state = [NSTextField wrappingLabelWithString:@""];
  _openButton = [NSButton buttonWithTitle:@"Open" target:self action:@selector(openRun:)];
  _quitButton = [NSButton buttonWithTitle:@"Quit" target:self action:@selector(quitRuns:)];
  _report = [NSButton buttonWithTitle:@"Report" target:self action:@selector(report:)];
  NSStackView *buttons = [NSStackView stackViewWithViews:@[ _openButton, _quitButton, _report ]];
  _fields = [NSTextField wrappingLabelWithString:@""];
  _log = [NSTextField wrappingLabelWithString:@""];
  _log.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
  _icon = [NSImageView new];
  NSStackView *status = [NSStackView stackViewWithViews:@[ _icon, _state ]];
  [status.widthAnchor constraintLessThanOrEqualToConstant:230].active = YES;
  _stack = [NSStackView stackViewWithViews:@[ _title, status, buttons, _fields, _log ]];
  _stack.orientation = NSUserInterfaceLayoutOrientationVertical;
  _stack.alignment = NSLayoutAttributeLeading;
  _stack.edgeInsets = NSEdgeInsetsMake(20, 20, 20, 20);
  _stack.spacing = 12;
  NSScrollView *scroll = [NSScrollView new];
  scroll.drawsBackground = NO;
  scroll.hasVerticalScroller = YES;
  NSView *document = [SRDetailsDocument new];
  scroll.documentView = document;
  _stack.translatesAutoresizingMaskIntoConstraints = NO;
  document.translatesAutoresizingMaskIntoConstraints = NO;
  [document addSubview:_stack];
  [NSLayoutConstraint activateConstraints:@[
    [document.widthAnchor constraintEqualToAnchor:scroll.contentView.widthAnchor],
    [document.topAnchor constraintEqualToAnchor:scroll.contentView.topAnchor],
    [_stack.topAnchor constraintEqualToAnchor:document.topAnchor],
    [_stack.bottomAnchor constraintEqualToAnchor:document.bottomAnchor],
    [_stack.leadingAnchor constraintEqualToAnchor:document.leadingAnchor],
    [_stack.trailingAnchor constraintEqualToAnchor:document.trailingAnchor],
  ]];
  for (NSTextField *field in @[ _title, _fields, _log ]) {
    field.selectable = YES;
    [field.widthAnchor constraintEqualToAnchor:document.widthAnchor constant:-40].active = YES;
  }
  self.view = scroll;
}
- (void)openRun:(id)sender {
  self.open(_runs.firstObject);
}
- (void)quitRuns:(id)sender {
  self.quit(_runs);
}
- (void)report:(id)sender {
  NSString *path = _runs.firstObject.info[@"exit"][@"report"];
  if (path && ![NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:path]]) {
    _state.stringValue = @"The report is no longer available.";
  }
}
- (void)show:(NSArray<SRThing *> *)runs {
  if (![_runs isEqual:runs]) {
    _read = nil;
    _log.stringValue = @"";
    _runs = runs;
  }
  SRThing *t = runs.count == 1 ? runs.firstObject : nil;
  NSDictionary *i = t.info;
  BOOL ended = runs.firstObject.state == SRThingEnded;
  _title.stringValue = t ? t.name : runs.count ? SRCount(runs.count, @"run")
                                               : @"Select a run";
  NSString *symbol;
  NSColor *tint;
  NSString *status = [t statusWithSymbol:&symbol tint:&tint];
  _state.stringValue = status ?: (runs.count && !ended ? SRTotal(runs) : @"");
  _icon.image = symbol ? [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil] : nil;
  _icon.contentTintColor = tint;
  _icon.hidden = !symbol;
  _openButton.hidden = !t || ended;
  _openButton.enabled = t.canOpen;
  _quitButton.hidden = !runs.count || ended;
  _quitButton.title = SRQuitLabel(runs);
  _quitButton.enabled = SRCanQuit(runs);
  _report.hidden = !i[@"exit"][@"report"];
  NSMutableAttributedString *body = [NSMutableAttributedString new];
  void (^row)(NSString *, NSString *) = ^(NSString *key, NSString *value) {
    if (!value.length) {
      return;
    }
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.headIndent = 71;
    style.tabStops = @[ [[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentLeft location:71 options:@{}] ];
    style.paragraphSpacing = 8;
    NSString *line = [NSString stringWithFormat:@"%@\t%@\n", key, value];
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:line attributes:@{NSParagraphStyleAttributeName : style, NSFontAttributeName : [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular], NSForegroundColorAttributeName : NSColor.labelColor}];
    [text addAttribute:NSForegroundColorAttributeName value:NSColor.secondaryLabelColor range:NSMakeRange(0, key.length)];
    [body appendAttributedString:text];
  };
  if (t) {
    if (!t.simulator) {
      row(@"Checkout", t.checkout);
      row(@"Profile", t.profile);
      row(@"Started", [NSString stringWithFormat:@"%@ ago by %@", SRDescribeDuration(-[i[@"started"] timeIntervalSinceNow]), t.ownerText]);
    }
    row(@"Device", t.device);
    row(@"Memory", ended ? nil : SRDescribeMemory(t.memory));
    row(@"Process", @(t.pid).stringValue);
    if (!t.simulator && (ended || !t.group.answers || !t.instance || self.showsServer)) {
      row(@"Server", [i[@"server"] ?: t.group.server[@"pid"] stringValue]);
    }
    row(@"Ended", i[@"ended"] ? [NSDateFormatter localizedStringFromDate:i[@"ended"] dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterMediumStyle] : nil);
    row(@"Reason", i[@"exit"][@"why"] ?: i[@"exit"][@"reason"]);
    row(@"Source", i[@"exit"][@"where"]);
    row(@"Problem", t.problem);
    if (!ended && !t.simulator && !t.instance) {
      row(@"", @"Another version of SkyRoom has it. Its runs are only listed.");
    }
  }
  if (![body isEqualToAttributedString:_fields.attributedStringValue]) {
    _fields.attributedStringValue = body;
  }
  if ([i[@"attached"] boolValue]) {
    _log.stringValue = @"Its output goes to the terminal that started it.";
  } else if ([i[@"logReused"] boolValue]) {
    _log.stringValue = @"The log now belongs to a newer run.";
  } else if (i[@"log"] && !_reading && (!_read || -_read.timeIntervalSinceNow > 2)) {
    _read = [NSDate date];
    _reading = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
      NSString *tail = Tail(i[@"log"]);
      dispatch_async(dispatch_get_main_queue(), ^{
        self->_reading = NO;
        if (self->_runs.firstObject == t && self->_runs.count == 1) {
          self->_log.stringValue = [@"Last log lines\n" stringByAppendingString:tail];
        }
      });
    });
  }
}
@end
