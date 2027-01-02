#import <UIKit/UIKit.h>

static const CGFloat kTop = 120, kRow = 60;
static const int kRows = 200;

@interface Spoken : UIScrollView <UIScrollViewDelegate>
@property BOOL scrolledByIOS;
@end

@interface Canvas : UIView
@property (nonatomic) CGFloat offset;
@property NSString *title;
@property Spoken *spoken;
@property (nonatomic) CGFloat up, down;   // how far the finger has moved since it touched
@end

@implementation Spoken
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
  return nil;
}
- (BOOL)isAccessibilityElement {
  return NO;
}
- (void)setContentOffset:(CGPoint)offset {
  [super setContentOffset:offset];
  if (self.scrolledByIOS) {
    ((Canvas *)self.superview).offset = offset.y;
  }
}
- (void)scrollViewWillEndDragging:(UIScrollView *)s withVelocity:(CGPoint)velocity targetContentOffset:(inout CGPoint *)target {
  self.scrolledByIOS = YES;
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)s {
  self.scrolledByIOS = NO;
}
@end

@implementation Canvas
- (instancetype)initWithFrame:(CGRect)frame {
  self = [super initWithFrame:frame];
  self.backgroundColor = UIColor.whiteColor;
  self.title = @"Nothing tapped";
  self.spoken = [Spoken new];
  self.spoken.delegate = self.spoken;
  self.spoken.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
  [self addSubview:self.spoken];
  return self;
}
- (void)layoutSubviews {
  [super layoutSubviews];
  self.spoken.frame = CGRectMake(0, kTop, self.bounds.size.width, self.bounds.size.height - kTop);
  self.spoken.contentSize = CGSizeMake(self.bounds.size.width, kRows * kRow);
  [self speak];
}
- (void)setOffset:(CGFloat)offset {
  _offset = offset;
  [self speak];
}
- (CGRect)frameOfRow:(int)row {
  return CGRectMake(0, kTop + row * kRow - self.offset, self.bounds.size.width, kRow);
}
- (NSRange)rows {
  int first = MAX(0, self.offset / kRow), end = MIN(kRows, ceil((self.offset + self.bounds.size.height - kTop) / kRow));
  return NSMakeRange(first, end - first);
}
- (UIAccessibilityElement *)elementIn:(id)container saying:(NSString *)label at:(CGRect)frame traits:(UIAccessibilityTraits)traits {
  UIAccessibilityElement *e = [[UIAccessibilityElement alloc] initWithAccessibilityContainer:container];
  e.accessibilityLabel = label;
  e.accessibilityFrame = UIAccessibilityConvertFrameToScreenCoordinates(frame, self);
  e.accessibilityTraits = traits;
  return e;
}
- (void)speak {
  NSMutableArray *rows = [NSMutableArray array];
  for (NSUInteger i = self.rows.location; i < NSMaxRange(self.rows); i++) {
    [rows addObject:[self elementIn:self.spoken saying:[NSString stringWithFormat:@"Row %lu", i] at:[self frameOfRow:(int)i] traits:UIAccessibilityTraitButton]];
  }
  self.spoken.accessibilityElements = rows;
  self.accessibilityElements = @[ [self elementIn:self saying:self.title at:CGRectMake(20, 70, 300, 30) traits:UIAccessibilityTraitStaticText], self.spoken ];
  [self setNeedsDisplay];
}
- (void)drawRect:(CGRect)rect {
  NSDictionary *font = @{ NSFontAttributeName : [UIFont systemFontOfSize:20] };
  for (NSUInteger i = self.rows.location; i < NSMaxRange(self.rows); i++) {
    [[NSString stringWithFormat:@"Row %lu", i] drawAtPoint:CGPointMake(20, [self frameOfRow:(int)i].origin.y + 18) withAttributes:font];
  }
  [UIColor.whiteColor setFill];
  UIRectFill(CGRectMake(0, 0, self.bounds.size.width, kTop));
  [self.title drawAtPoint:CGPointMake(20, 70) withAttributes:font];
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
  self.up = self.down = 0;
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
  CGFloat by = [touches.anyObject previousLocationInView:self].y - [touches.anyObject locationInView:self].y;
  CGFloat end = self.spoken.contentSize.height - self.spoken.bounds.size.height;
  self.up += MAX(0, by);
  self.down += MAX(0, -by);
  self.offset = MAX(0, MIN(end, self.offset + by));
  self.spoken.contentOffset = CGPointMake(0, self.offset);
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
  CGFloat y = [touches.anyObject locationInView:self].y;
  if (self.up + self.down > 0) {
    self.title = [NSString stringWithFormat:@"Dragged %.0f up, %.0f down", self.up, self.down];
  } else if (y >= kTop) {
    self.title = [NSString stringWithFormat:@"Tapped row %d", (int)((y - kTop + self.offset) / kRow)];
  }
  [self speak];
}
@end

@interface SD : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end
@implementation SD
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
  self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
  self.window.rootViewController = [UIViewController new];
  self.window.rootViewController.view = [Canvas new];
  [self.window makeKeyAndVisible];
}
@end

@interface AD : UIResponder <UIApplicationDelegate>
@end
@implementation AD
- (UISceneConfiguration *)application:(UIApplication *)app configurationForConnectingSceneSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
  UISceneConfiguration *configuration = [UISceneConfiguration configurationWithName:@"Default" sessionRole:session.role];
  configuration.delegateClass = SD.class;
  return configuration;
}
@end

int main(int argc, char *argv[]) {
  @autoreleasepool {
    return UIApplicationMain(argc, argv, nil, NSStringFromClass(AD.class));
  }
}
