// stateview.m — see stateview.h.
#import "stateview.h"
#import <objc/runtime.h>

@interface SRBlockTarget : NSObject
@property (copy) dispatch_block_t press;
@end
@implementation SRBlockTarget
- (void)pressed:(id)sender {
  self.press();
}
@end

NSButton *SRBlockButton(NSString *title, dispatch_block_t press) {
  SRBlockTarget *target = [SRBlockTarget new];
  target.press = press;
  NSButton *b = [NSButton buttonWithTitle:title target:target action:@selector(pressed:)];
  objc_setAssociatedObject(b, @selector(pressed:), target, OBJC_ASSOCIATION_RETAIN);
  return b;
}

static NSTextField *Text(NSString *text, NSFont *font, NSColor *color, NSInteger lines) {
  NSTextField *l = [NSTextField wrappingLabelWithString:text];
  l.font = font;
  l.textColor = color;
  l.maximumNumberOfLines = lines;
  l.cell.truncatesLastVisibleLine = YES;
  l.toolTip = text;
  [l setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  return l;
}

@implementation SRStateView {
  NSStackView *_buttons;
  CGFloat _buttonsWidth, _inset;
}
- (instancetype)initWithImage:(NSImage *)image title:(NSString *)title text:(NSString *)text code:(NSString *)code
                      buttons:(NSArray<NSButton *> *)buttons card:(BOOL)card {
  if (!(self = [super initWithFrame:NSZeroRect])) {
    return nil;
  }
  _summary = [@[ title, text ?: @"", code ?: @"" ] componentsJoinedByString:@"\n"];
  _inset = card ? 16 : 0;
  self.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];   // on a dark screen, whatever the Mac's is
  NSView *panel = self;
  if (card) {
    NSBox *box = [NSBox new];
    box.boxType = NSBoxCustom;
    box.titlePosition = NSNoTitle;
    box.cornerRadius = 14;
    box.contentViewMargins = NSZeroSize;
    box.fillColor = NSColor.windowBackgroundColor;
    box.borderColor = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldIncreaseContrast ? NSColor.labelColor : NSColor.separatorColor;
    box.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:box];
    [NSLayoutConstraint activateConstraints:@[
      [box.topAnchor constraintEqualToAnchor:self.topAnchor], [box.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
      [box.leadingAnchor constraintEqualToAnchor:self.leadingAnchor], [box.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
    ]];
    panel = box.contentView;
  }
  NSImageView *picture = [NSImageView new];
  picture.image = image;
  picture.cell.accessibilityElement = NO;
  picture.hidden = !image;
  picture.imageScaling = NSImageScaleProportionallyUpOrDown;
  NSTextField *name = Text(title, [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold], NSColor.labelColor, 2);
  CGFloat size = card ? 18 : 64;
  [NSLayoutConstraint activateConstraints:@[ [picture.widthAnchor constraintEqualToConstant:size], [picture.heightAnchor constraintEqualToConstant:size] ]];
  NSStackView *stack = [NSStackView new];
  stack.orientation = NSUserInterfaceLayoutOrientationVertical;
  stack.alignment = card ? NSLayoutAttributeLeading : NSLayoutAttributeCenterX;
  stack.spacing = 6;
  if (card) {
    NSStackView *head = [NSStackView stackViewWithViews:@[ picture, name ]];
    head.spacing = 6;
    [stack addArrangedSubview:head];
  } else {
    [stack addArrangedSubview:picture];
    [stack setCustomSpacing:12 afterView:picture];
    [stack addArrangedSubview:name];
  }
  if (text.length) {
    [stack addArrangedSubview:Text(text, [NSFont systemFontOfSize:12], NSColor.labelColor, 5)];
  }
  if (code.length) {
    [stack addArrangedSubview:Text(code, [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular], NSColor.secondaryLabelColor, 2)];
  }
  [stack setCustomSpacing:14 afterView:stack.arrangedSubviews.lastObject];
  _buttons = [NSStackView stackViewWithViews:buttons];
  _buttons.spacing = 8;
  _buttonsWidth = _buttons.fittingSize.width;
  [stack addArrangedSubview:_buttons];
  stack.translatesAutoresizingMaskIntoConstraints = NO;
  [panel addSubview:stack];
  [NSLayoutConstraint activateConstraints:@[
    [stack.topAnchor constraintEqualToAnchor:panel.topAnchor constant:_inset], [stack.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor constant:-_inset],
    [stack.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:_inset], [stack.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-_inset],
  ]];
  self.translatesAutoresizingMaskIntoConstraints = NO;
  self.accessibilityElement = YES;
  self.accessibilityRole = NSAccessibilityGroupRole;
  self.accessibilityLabel = title;
  return self;
}
- (void)viewDidMoveToSuperview {
  NSView *screen = self.superview;
  if (!screen) {
    return;
  }
  NSLayoutConstraint *width = [self.widthAnchor constraintEqualToConstant:320];
  width.priority = NSLayoutPriorityDefaultHigh;
  [NSLayoutConstraint activateConstraints:@[
    width, [self.widthAnchor constraintLessThanOrEqualToAnchor:screen.widthAnchor constant:-24],
    [self.centerXAnchor constraintEqualToAnchor:screen.centerXAnchor], [self.centerYAnchor constraintEqualToAnchor:screen.centerYAnchor],
  ]];
}
- (void)updateConstraints {
  CGFloat room = MIN(320, NSWidth(self.superview.bounds) - 24) - 2 * _inset;
  BOOL fits = _buttonsWidth <= room;
  _buttons.orientation = fits ? NSUserInterfaceLayoutOrientationHorizontal : NSUserInterfaceLayoutOrientationVertical;
  _buttons.alignment = fits ? NSLayoutAttributeCenterY : NSLayoutAttributeLeading;
  [super updateConstraints];
}
- (void)resizeWithOldSuperviewSize:(NSSize)old {
  [super resizeWithOldSuperviewSize:old];
  self.needsUpdateConstraints = YES;
}
@end
