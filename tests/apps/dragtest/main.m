// DragTest — drag & drop inside one app (exercises the drag module; see docs/dragdrop.md).
// By hand: long-press "Drag me" (or select text in the field and long-press it), drag it onto the yellow box.
#import <UIKit/UIKit.h>

#define L(...) NSLog(@"[app] " __VA_ARGS__)

@interface VC : UIViewController <UIDragInteractionDelegate, UIDropInteractionDelegate>
@property UILabel *source, *target;
@property UITextField *field;
@end

@implementation VC
- (void)viewDidLoad {
  [super viewDidLoad];
  self.view.backgroundColor = UIColor.systemBackgroundColor;
  self.source = [[UILabel alloc] initWithFrame:CGRectMake(100, 150, 200, 80)];
  self.source.text = @"Drag me";
  self.source.textAlignment = NSTextAlignmentCenter;
  self.source.backgroundColor = UIColor.systemTealColor;
  self.source.userInteractionEnabled = YES;
  UIDragInteraction *drag = [[UIDragInteraction alloc] initWithDelegate:self];
  drag.enabled = YES;   // off by default on iPhone
  [self.source addInteraction:drag];
  [self.view addSubview:self.source];

  self.field = [[UITextField alloc] initWithFrame:CGRectMake(40, 290, 320, 44)];
  self.field.borderStyle = UITextBorderStyleRoundedRect;
  self.field.text = @"Select me and drag";
  self.field.textDragInteraction.enabled = YES;
  [self.view addSubview:self.field];

  self.target = [[UILabel alloc] initWithFrame:CGRectMake(50, 550, 300, 150)];
  self.target.text = @"Drop here";
  self.target.textAlignment = NSTextAlignmentCenter;
  self.target.numberOfLines = 0;
  self.target.backgroundColor = UIColor.systemYellowColor;
  self.target.userInteractionEnabled = YES;
  [self.target addInteraction:[[UIDropInteraction alloc] initWithDelegate:self]];
  [self.view addSubview:self.target];
}

// ---- source
- (NSArray<UIDragItem *> *)dragInteraction:(UIDragInteraction *)i itemsForBeginningSession:(id<UIDragSession>)s {
  return @[ [[UIDragItem alloc] initWithItemProvider:[[NSItemProvider alloc] initWithObject:@"dragged text"]] ];
}
- (void)dragInteraction:(UIDragInteraction *)i sessionWillBegin:(id<UIDragSession>)s {
  L(@"source: began");
  self.target.text = @"Drop here";
}
- (void)dragInteraction:(UIDragInteraction *)i session:(id<UIDragSession>)s didEndWithOperation:(UIDropOperation)op {
  L(@"source: ended, operation %ld", (long)op);
  self.source.text = [self.target.text hasPrefix:@"Dropped"] ? @"Ended after the drop" : @"Ended before the drop";
}

// ---- destination
- (BOOL)dropInteraction:(UIDropInteraction *)i canHandleSession:(id<UIDropSession>)s {
  return [s canLoadObjectsOfClass:NSString.class];
}
- (UIDropProposal *)dropInteraction:(UIDropInteraction *)i sessionDidUpdate:(id<UIDropSession>)s {
  return [[UIDropProposal alloc] initWithDropOperation:UIDropOperationCopy];
}
- (void)dropInteraction:(UIDropInteraction *)i sessionDidEnter:(id<UIDropSession>)s {
  L(@"target: entered");
  self.target.backgroundColor = UIColor.systemOrangeColor;
}
- (void)dropInteraction:(UIDropInteraction *)i sessionDidExit:(id<UIDropSession>)s {
  self.target.backgroundColor = UIColor.systemYellowColor;
}
- (void)dropInteraction:(UIDropInteraction *)i sessionDidEnd:(id<UIDropSession>)s {
  self.target.backgroundColor = UIColor.systemYellowColor;
}
- (void)dropInteraction:(UIDropInteraction *)i performDrop:(id<UIDropSession>)s {
  [s loadObjectsOfClass:NSString.class completion:^(NSArray<NSString *> *objects) {
    L(@"target: dropped \"%@\"", objects.firstObject);
    self.target.text = [@"Dropped:\n" stringByAppendingString:objects.firstObject ?: @"?"];
  }];
}
@end

@interface SD : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end
@implementation SD
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)s options:(UISceneConnectionOptions *)o {
  self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
  self.window.rootViewController = [VC new];
  [self.window makeKeyAndVisible];
}
@end
@interface AD : UIResponder <UIApplicationDelegate>
@end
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
