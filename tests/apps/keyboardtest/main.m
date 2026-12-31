// KeyboardTest.app — text fields with the system keyboard, an inputView, an inputAccessoryView and both, over a button
// at the bottom that a keyboard would cover. The status label tells what the app sees of the keyboard: how far
// UIView.keyboardLayoutGuide reaches up from the bottom, and the height in the last keyboard frame notification.
// `-focus plain|inputView|accessory|both` focuses a field at launch, `-hold <s>` holds the keyboard after its first letter.
#import <UIKit/UIKit.h>

@interface NSObject (KeyboardTasks)
+ (id)activeInstance;
- (id)taskQueue;
- (void)addTask:(void (^)(id context))task;
- (void)returnExecutionToParent;
@end
@interface Probe : NSObject
@end
@implementation Probe
// The keyboard handles nothing else meanwhile, as when its daemon is slow to answer.
+ (void)holdKeyboardFor:(double)seconds {
  [[[NSClassFromString(@"UIKeyboardImpl") activeInstance] taskQueue] addTask:^(id context) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      [context returnExecutionToParent];
    });
  }];
}
@end

@interface VC : UIViewController
@property UILabel *status, *taps;
@property NSMutableDictionary<NSString *, UITextField *> *fields;
@property CGFloat notified;
@property NSInteger tapCount;
@end
@implementation VC
- (UIButton *)button:(NSString *)title action:(void (^)(void))action {
  UIButtonConfiguration *c = [UIButtonConfiguration filledButtonConfiguration];
  c.title = title;
  return [UIButton buttonWithConfiguration:c primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
    action();
  }]];
}
- (UIView *)bar:(CGFloat)height color:(UIColor *)color button:(UIButton *)b {
  UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 402, height)];
  v.backgroundColor = color;
  b.frame = CGRectMake(20, 5, 160, 40);
  [v addSubview:b];
  return v;
}
- (void)viewDidLoad {
  [super viewDidLoad];
  self.view.backgroundColor = UIColor.systemBackgroundColor;
  self.status = [UILabel new];
  self.status.accessibilityIdentifier = @"status";
  self.taps = [UILabel new];
  self.taps.accessibilityIdentifier = @"taps";
  self.taps.text = @"0 taps";
  UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[ self.status, self.taps ]];
  stack.axis = UILayoutConstraintAxisVertical;
  stack.spacing = 12;
  self.fields = [NSMutableDictionary dictionary];
  __weak VC *me = self;
  for (NSString *name in @[ @"plain", @"inputView", @"accessory", @"both" ]) {
    UITextField *f = [UITextField new];
    __weak UITextField *field = f;
    f.borderStyle = UITextBorderStyleRoundedRect;
    f.placeholder = f.accessibilityIdentifier = name;
    f.autocorrectionType = UITextAutocorrectionTypeNo;
    f.autocapitalizationType = UITextAutocapitalizationTypeNone;
    if ([@[ @"inputView", @"both" ] containsObject:name]) {
      f.inputView = [self bar:240 color:UIColor.systemTealColor button:[self button:@"Insert 7" action:^{
        [field insertText:@"7"];
      }]];
    }
    if ([@[ @"accessory", @"both" ] containsObject:name]) {
      f.inputAccessoryView = [self bar:50 color:UIColor.systemOrangeColor button:[self button:@"Done" action:^{
        [field resignFirstResponder];
      }]];
    }
    [f addAction:[UIAction actionWithHandler:^(UIAction *a) {
      double hold = [NSUserDefaults.standardUserDefaults doubleForKey:@"hold"];
      if (hold > 0 && field.text.length == 1) {
        [Probe holdKeyboardFor:hold];
      }
    }] forControlEvents:UIControlEventEditingChanged];
    self.fields[name] = f;
    [stack addArrangedSubview:f];
  }
  UIButton *bottom = [self button:@"Bottom" action:^{
    me.taps.text = [NSString stringWithFormat:@"%ld taps", (long)++me.tapCount];
  }];
  for (UIView *v in @[ stack, bottom ]) {
    v.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:v];
  }
  UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    [stack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:20],
    [stack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
    [stack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
    [bottom.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
    [bottom.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-60],
    [self.view.keyboardLayoutGuide.heightAnchor constraintGreaterThanOrEqualToConstant:0],
  ]];
  [NSNotificationCenter.defaultCenter addObserverForName:UIKeyboardDidChangeFrameNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    CGRect r = [n.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    me.notified = MAX(0, CGRectGetHeight(me.view.window.bounds) - CGRectGetMinY(r));
    [me.view setNeedsLayout];
  }];
}
- (void)viewDidLayoutSubviews {
  [super viewDidLayoutSubviews];
  CGFloat guide = CGRectGetHeight(self.view.bounds) - CGRectGetMinY(self.view.keyboardLayoutGuide.layoutFrame);
  self.status.text = [NSString stringWithFormat:@"guide %.0f, notified %.0f", guide, self.notified];
}
- (void)viewDidAppear:(BOOL)animated {
  [super viewDidAppear:animated];
  [self.fields[[NSUserDefaults.standardUserDefaults stringForKey:@"focus"] ?: @""] becomeFirstResponder];
}
@end

@interface SD : UIResponder <UIWindowSceneDelegate> @property (nonatomic, strong) UIWindow *window;
@end
@implementation SD
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)s options:(UISceneConnectionOptions *)o {
  self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
  self.window.rootViewController = [VC new];
  [self.window makeKeyAndVisible];
}
@end
@interface AD : UIResponder <UIApplicationDelegate> @end
@implementation AD
- (UISceneConfiguration *)application:(UIApplication *)a configurationForConnectingSceneSession:(UISceneSession *)s options:(UISceneConnectionOptions *)o {
  UISceneConfiguration *c = [UISceneConfiguration configurationWithName:@"Default" sessionRole:s.role];
  c.delegateClass = SD.class;
  return c;
}
@end
int main(int argc, char *argv[]) {
  @autoreleasepool {
    return UIApplicationMain(argc, argv, nil, NSStringFromClass(AD.class));
  }
}
