// log.m — see log.h.
#import "log.h"
#import "session/stateview.h"
#include <fcntl.h>
#include <sys/stat.h>

static const off_t kMost = 1 << 20;   // of a long log only its end is shown
static const NSUInteger kLongest = 1 << 16;   // line

@implementation SRLogView {
  NSString *_path;
  NSSearchField *_filter;
  NSButton *_follow, *_reveal;
  NSTextView *_text;
  NSScrollView *_scroll;
  NSTextField *_note;
  NSTimer *_timer;
  int _file;
  off_t _read;             // up to here
  BOOL _within;            // the first line that was read lacks its start
  NSMutableData *_rest;    // a line without its end yet
  NSUInteger _restShown;   // how much of the text it is
}

- (instancetype)initWithFrame:(NSRect)frame {
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _file = -1;
  _rest = [NSMutableData data];
  _filter = [NSSearchField new];
  _filter.placeholderString = @"Filter";
  _filter.target = self;
  _filter.action = @selector(readAll);
  _follow = [NSButton buttonWithTitle:@"Follow" image:[NSImage imageWithSystemSymbolName:@"arrow.down.to.line" accessibilityDescription:nil] target:self action:@selector(followChanged:)];
  _follow.buttonType = NSButtonTypePushOnPushOff;
  _follow.accessibilityLabel = _follow.title;   // not the symbol's
  _follow.state = NSControlStateValueOn;
  _follow.toolTip = @"Keep the newest line in view";
  _scroll = [NSTextView scrollableTextView];
  _scroll.drawsBackground = NO;
  _text = _scroll.documentView;
  _text.editable = NO;
  _text.drawsBackground = NO;
  _text.textContainerInset = NSMakeSize(SRInspectorMargin - 5, 4);
  _text.accessibilityLabel = @"Log";
  _note = SRInspectorNote(@"");
  __weak SRLogView *weakSelf = self;
  _reveal = SRBlockButton(@"Show in Finder", ^{
    SRLogView *s = weakSelf;
    [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ [NSURL fileURLWithPath:s->_path] ]];
  });
  for (NSView *v in @[ _filter, _follow, _note, _scroll, _reveal ]) {
    v.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:v];
  }
  [NSLayoutConstraint activateConstraints:@[
    [_filter.topAnchor constraintEqualToAnchor:self.topAnchor constant:14], [_filter.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:SRInspectorMargin],
    [_filter.trailingAnchor constraintEqualToAnchor:_follow.leadingAnchor constant:-8], [_follow.centerYAnchor constraintEqualToAnchor:_filter.centerYAnchor],
    [_follow.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-SRInspectorMargin],
    [_note.topAnchor constraintEqualToAnchor:_filter.bottomAnchor constant:14], [_note.leadingAnchor constraintEqualToAnchor:_filter.leadingAnchor],
    [_note.trailingAnchor constraintEqualToAnchor:_follow.trailingAnchor],
    [_scroll.topAnchor constraintEqualToAnchor:_filter.bottomAnchor constant:10], [_scroll.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
    [_scroll.trailingAnchor constraintEqualToAnchor:self.trailingAnchor], [_scroll.heightAnchor constraintGreaterThanOrEqualToConstant:200],
    [_reveal.topAnchor constraintEqualToAnchor:_scroll.bottomAnchor constant:12], [_reveal.leadingAnchor constraintEqualToAnchor:_filter.leadingAnchor],
    [_reveal.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-SRInspectorMargin],
  ]];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(scrolled:) name:NSScrollViewDidLiveScrollNotification object:_scroll];
  return self;
}
- (void)dealloc {
  [self stop];
}
- (BOOL)scrolls {
  return YES;
}

- (void)show:(NSString *)path why:(NSString *)why {
  _filter.enabled = _follow.enabled = _reveal.enabled = path != nil;
  if (path != _path && ![path isEqual:_path]) {
    _path = [path copy];
    [self readAll];
  }
  if (!path) {
    [self say:why];
  }
}
- (void)setShown:(BOOL)shown {
  [super setShown:shown];
  [self readAll];
}
- (void)say:(NSString *)what {
  _note.stringValue = what ?: @"";
}

// ---------------------------------------------------------------- the file
- (void)stop {
  [_timer invalidate];
  _timer = nil;
  if (_file >= 0) {
    close(_file);
  }
  _file = -1;
}
- (void)readAll {
  [self stop];
  _text.string = @"";
  _rest.length = _restShown = 0;
  if (!self.shown || !_path) {
    return;
  }
  _file = open(_path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
  if (_file < 0) {
    [self say:@"The file with its output is gone."];
    return;
  }
  off_t size = lseek(_file, 0, SEEK_END);
  _read = MAX(size - kMost, 0);
  _within = _read > 0;
  [self readOn];
  __weak SRLogView *weakSelf = self;
  _timer = [NSTimer timerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *t) {
    [weakSelf readOn];
  }];
  [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
}
- (void)readOn {
  struct stat st;
  if (fstat(_file, &st) || st.st_size == _read) {
    if (!_text.string.length) {
      [self say:_filter.stringValue.length && _read ? @"No line matches the filter." : @"It has printed nothing."];
    }
    return;
  }
  if (st.st_size < _read || st.st_size - _read > kMost) {   // emptied, or too much at once
    [self readAll];
    return;
  }
  NSMutableData *new = [NSMutableData dataWithLength:(NSUInteger)(st.st_size - _read)];
  ssize_t n = pread(_file, new.mutableBytes, new.length, _read);
  if (n <= 0) {
    return;
  }
  new.length = (NSUInteger)n;
  _read += n;
  [_rest appendData:new];
  NSData *newline = [NSData dataWithBytes:"\n" length:1];
  if (_within) {
    _within = NO;
    NSRange first = [_rest rangeOfData:newline options:0 range:NSMakeRange(0, _rest.length)];
    [_rest replaceBytesInRange:NSMakeRange(0, first.length ? NSMaxRange(first) : 0) withBytes:NULL length:0];
  }
  NSRange end = [_rest rangeOfData:newline options:NSDataSearchBackwards range:NSMakeRange(0, _rest.length)];
  NSUInteger whole = end.length ? NSMaxRange(end) : _rest.length > kLongest ? _rest.length : 0;
  NSTextStorage *text = _text.textStorage;
  [text beginEditing];
  [text deleteCharactersInRange:NSMakeRange(text.length - _restShown, _restShown)];
  NSString *lines = [self linesIn:[_rest subdataWithRange:NSMakeRange(0, whole)]];
  [_rest replaceBytesInRange:NSMakeRange(0, whole) withBytes:NULL length:0];
  NSString *last = [self linesIn:_rest];
  _restShown = last.length;
  NSDictionary *look = @{ NSFontAttributeName: [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular], NSForegroundColorAttributeName: NSColor.labelColor };
  [text appendAttributedString:[[NSAttributedString alloc] initWithString:[lines stringByAppendingString:last] attributes:look]];
  if (text.length > 2 * kMost) {
    NSRange cut = [text.string rangeOfString:@"\n" options:0 range:NSMakeRange(text.length - kMost, kMost - _restShown)];
    [text deleteCharactersInRange:NSMakeRange(0, cut.length ? NSMaxRange(cut) : text.length - kMost)];
  }
  [text endEditing];
  [self say:text.length ? nil : @"No line matches the filter."];
  if (_follow.state == NSControlStateValueOn) {
    [_text scrollToEndOfDocument:nil];
  }
}
// Those that match the filter.
- (NSString *)linesIn:(NSData *)data {
  NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
  NSString *filter = _filter.stringValue;
  if (!filter.length) {
    return text;
  }
  NSMutableString *matching = [NSMutableString string];
  [text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByLines usingBlock:^(NSString *line, NSRange r, NSRange whole, BOOL *stop) {
    if ([line localizedCaseInsensitiveContainsString:filter]) {
      [matching appendString:[text substringWithRange:whole]];
    }
  }];
  return matching;
}

// ---------------------------------------------------------------- following it
- (void)followChanged:(id)sender {
  if (_follow.state == NSControlStateValueOn) {
    [_text scrollToEndOfDocument:nil];
  }
}
- (void)scrolled:(NSNotification *)n {
  _follow.state = NSMaxY(_scroll.documentVisibleRect) >= NSMaxY(_text.frame) - 20 ? NSControlStateValueOn : NSControlStateValueOff;
}
@end
