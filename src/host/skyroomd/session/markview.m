// markview.m — see markview.h.
#import "markview.h"

static const CGFloat kDrag = 3;      // points that the pointer moves before it is a drag
static const CGFloat kFinger = 44;   // the box around a click on no element
static const CGFloat kGap = 8, kNoteHeight = 40, kNoteWidth = 340;
static NSString *const kCopy = @"Copy";

CGRect SRSeenFrame(NSDictionary *element) {
  NSDictionary *f = element[@"visibleFrame"];
  return CGRectMake([f[@"x"] doubleValue], [f[@"y"] doubleValue], [f[@"width"] doubleValue], [f[@"height"] doubleValue]);
}
static CGFloat Area(CGRect r) {
  return CGRectIsNull(r) ? 0 : r.size.width * r.size.height;
}
static NSDictionary *SmallestAt(NSArray<NSDictionary *> *elements, CGPoint p) {
  NSDictionary *smallest = nil;
  for (NSDictionary *e in elements) {
    if (CGRectContainsPoint(SRSeenFrame(e), p) && (!smallest || Area(SRSeenFrame(e)) < Area(SRSeenFrame(smallest)))) {
      smallest = e;
    }
  }
  return smallest;
}
NSArray<NSDictionary *> *SRElementsIn(NSArray<NSDictionary *> *elements, CGRect box, BOOL *around) {
  NSArray *inside = [elements filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *e, NSDictionary *bindings) {
    CGRect f = SRSeenFrame(e);
    return Area(f) > 0 && Area(CGRectIntersection(f, box)) * 2 >= Area(f);
  }]];
  NSDictionary *one = inside.count ? nil : SmallestAt(elements, CGPointMake(CGRectGetMidX(box), CGRectGetMidY(box)));
  *around = one != nil;
  return one ? @[ one ] : inside;
}

static void DrawBox(CGRect box, CGFloat unit) {
  NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:CGRectInset(box, -unit, -unit) xRadius:4 * unit yRadius:4 * unit];
  path.lineWidth = 2 * unit;
  [NSColor.systemRedColor setStroke];
  [path stroke];
}
NSData *SRMarkedPicture(NSData *png, CGRect box, NSSize points) {
  CGImageRef image = [NSBitmapImageRep imageRepWithData:png].CGImage;
  size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
  CGContextRef context = CGBitmapContextCreate(NULL, width, height, 8, 0, CGImageGetColorSpace(image), (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
  if (!context) {
    return nil;
  }
  CGFloat s = width / points.width;
  CGContextDrawImage(context, CGRectMake(0, 0, width, height), image);
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:context flipped:NO];
  DrawBox(CGRectMake(box.origin.x * s, height - CGRectGetMaxY(box) * s, box.size.width * s, box.size.height * s), s);
  [NSGraphicsContext restoreGraphicsState];
  CGImageRef marked = CGBitmapContextCreateImage(context);
  NSData *data = [[[NSBitmapImageRep alloc] initWithCGImage:marked] representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
  CGImageRelease(marked);
  CGContextRelease(context);
  return data;
}

@interface SRMarkView () <NSTextFieldDelegate>
@end
@implementation SRMarkView {
  NSSize _points;
  CGPoint _down;
  BOOL _draws, _clicked, _done;
  CGRect _box, _hover;   // null: none
  NSView *_bar;          // with the note
  NSTextField *_note;
  NSButton *_copy;
}
- (instancetype)initWithScreen:(NSSize)points {
  if (!(self = [super initWithFrame:NSZeroRect])) {
    return nil;
  }
  _points = points;
  _box = _hover = CGRectNull;
  _note = [NSTextField textFieldWithString:@""];
  _note.placeholderString = @"Note (optional)";
  _note.accessibilityLabel = @"Note for the agent";
  _note.bezelStyle = NSTextFieldRoundedBezel;
  _note.delegate = self;
  [_note setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  [_note setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  _copy = [NSButton buttonWithTitle:kCopy target:self action:@selector(finish:)];
  _copy.toolTip = @"Copy the place and the note for an agent";
  _copy.keyEquivalent = @"\r";
  NSStackView *row = [NSStackView stackViewWithViews:@[ _note, _copy ]];
  row.edgeInsets = NSEdgeInsetsMake(0, kGap, 0, kGap);
  NSVisualEffectView *bar = [NSVisualEffectView new];
  bar.material = NSVisualEffectMaterialPopover;
  bar.blendingMode = NSVisualEffectBlendingModeWithinWindow;
  bar.state = NSVisualEffectStateActive;
  bar.wantsLayer = YES;
  bar.layer.cornerRadius = 10;
  [bar addSubview:row];
  [NSLayoutConstraint activateConstraints:@[ [row.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor], [row.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor],
                                             [row.topAnchor constraintEqualToAnchor:bar.topAnchor], [row.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor] ]];
  bar.hidden = YES;
  [self addSubview:_bar = bar];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                                       owner:self userInfo:nil]];
  return self;
}
- (BOOL)isFlipped {
  return YES;
}
- (BOOL)acceptsFirstResponder {
  return YES;
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e {
  return YES;
}
- (void)resetCursorRects {
  [self addCursorRect:self.bounds cursor:NSCursor.crosshairCursor];
}
- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  [self placeBar];
}

- (void)setPicture:(NSImage *)picture {
  _picture = picture;
  self.needsDisplay = YES;
  [self finishIfDone];
}
- (void)setElements:(NSArray<NSDictionary *> *)elements {
  _elements = elements;
  if (_clicked) {
    [self boxAt:_down];
  }
  [self finishIfDone];
}

// ---------------------------------------------------------------- what it shows
- (CGAffineTransform)scale {
  return CGAffineTransformMakeScale(NSWidth(self.bounds) / _points.width, NSHeight(self.bounds) / _points.height);
}
- (CGRect)onView:(CGRect)r {
  return CGRectApplyAffineTransform(r, self.scale);
}
- (void)drawRect:(NSRect)dirty {
  [_picture drawInRect:self.bounds fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:nil];
  NSBezierPath *shade = [NSBezierPath bezierPathWithRect:self.bounds];
  if (!CGRectIsNull(_box)) {
    [shade appendBezierPathWithRect:[self onView:_box]];
    shade.windingRule = NSWindingRuleEvenOdd;
  }
  [[NSColor colorWithWhite:0 alpha:0.25] setFill];
  [shade fill];
  if (!CGRectIsNull(_hover)) {
    [[NSColor.systemRedColor colorWithAlphaComponent:0.25] setFill];
    NSRectFillUsingOperation([self onView:_hover], NSCompositingOperationSourceOver);
  }
  if (!CGRectIsNull(_box)) {
    DrawBox([self onView:_box], 1);
  }
}
// Below the box, or above it, or at the bottom over it.
- (void)placeBar {
  if (CGRectIsNull(_box)) {
    return;
  }
  CGRect box = [self onView:_box];
  CGFloat width = MIN(kNoteWidth, NSWidth(self.bounds) - 2 * kGap), lowest = NSHeight(self.bounds) - kNoteHeight - kGap;
  CGFloat x = MAX(kGap, MIN(CGRectGetMidX(box) - width / 2, NSWidth(self.bounds) - width - kGap)), y = CGRectGetMaxY(box) + kGap;
  y = y <= lowest ? y : CGRectGetMinY(box) - kNoteHeight - kGap;
  _bar.frame = NSMakeRect(x, y >= kGap ? y : lowest, width, kNoteHeight);
}
- (void)show:(CGRect)box hover:(CGRect)hover {
  _box = box;
  _hover = hover;
  self.needsDisplay = YES;
}

// ---------------------------------------------------------------- the pointer and the keys
- (CGPoint)pointOf:(NSEvent *)e {   // on the app's screen
  CGPoint p = CGPointApplyAffineTransform([self convertPoint:e.locationInWindow fromView:nil], CGAffineTransformInvert(self.scale));
  return CGPointMake(MAX(0, MIN(p.x, _points.width)), MAX(0, MIN(p.y, _points.height)));
}
- (void)boxAt:(CGPoint)p {
  NSDictionary *e = SmallestAt(_elements, p);
  CGRect finger = CGRectMake(p.x - kFinger / 2, p.y - kFinger / 2, kFinger, kFinger);
  [self show:e ? SRSeenFrame(e) : CGRectIntersection(finger, CGRectMake(0, 0, _points.width, _points.height)) hover:CGRectNull];
  [self placeBar];
}
- (void)mouseMoved:(NSEvent *)e {
  NSDictionary *under = CGRectIsNull(_box) ? SmallestAt(_elements, [self pointOf:e]) : nil;
  [self show:_box hover:under ? SRSeenFrame(under) : CGRectNull];
}
- (void)mouseExited:(NSEvent *)e {
  [self show:_box hover:CGRectNull];
}
- (void)mouseDown:(NSEvent *)e {
  _draws = _bar.hidden || !NSPointInRect([self convertPoint:e.locationInWindow fromView:nil], _bar.frame);
  if (!_draws) {
    return;
  }
  _down = [self pointOf:e];
  _clicked = _done = NO;
  _copy.title = kCopy;
  _bar.hidden = YES;
  [self show:CGRectNull hover:CGRectNull];
}
- (void)mouseDragged:(NSEvent *)e {
  CGPoint p = [self pointOf:e];
  if (_draws && (!CGRectIsNull(_box) || hypot(p.x - _down.x, p.y - _down.y) >= kDrag)) {
    [self show:CGRectMake(MIN(p.x, _down.x), MIN(p.y, _down.y), fabs(p.x - _down.x), fabs(p.y - _down.y)) hover:CGRectNull];
  }
}
- (void)mouseUp:(NSEvent *)e {
  if (!_draws) {
    return;
  }
  _clicked = CGRectIsNull(_box);
  if (_clicked) {
    [self boxAt:_down];
  }
  _bar.hidden = NO;
  [self placeBar];
  [self.window makeFirstResponder:_note];
}
- (void)keyDown:(NSEvent *)e {
  if ([e.charactersIgnoringModifiers isEqual:@"\e"]) {
    self.onCancel();
  }
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)command {
  if (command == @selector(cancelOperation:)) {
    self.onCancel();
  } else if (command == @selector(insertNewline:)) {
    [self finish:nil];
  } else {
    return NO;
  }
  return YES;
}
- (void)finish:(id)sender {
  _done = YES;
  _copy.title = @"Copying…";   // the app may take a while to answer
  [self finishIfDone];
}
- (void)finishIfDone {
  if (_done && _picture && _elements) {
    _done = NO;
    self.onMark(_box, [_note.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]);
  }
}
@end
