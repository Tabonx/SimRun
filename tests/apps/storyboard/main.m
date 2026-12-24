// An app from before scenes: a main storyboard, the app delegate's window, UIAlertView and a window without a scene.
#import <UIKit/UIKit.h>

@interface Page : UIViewController <UIAlertViewDelegate>
@property(weak, nonatomic) IBOutlet UILabel *status;
@property(strong, nonatomic) UIWindow *above;
@end
@implementation Page
- (IBAction)showAlertView:(id)sender {
  [[[UIAlertView alloc] initWithTitle:@"Old title" message:@"Old message" delegate:self cancelButtonTitle:@"Cancel" otherButtonTitles:@"Go", nil] show];
}
- (void)alertView:(UIAlertView *)alertView clickedButtonAtIndex:(NSInteger)index {
  self.status.text = [@"alert view: " stringByAppendingString:[alertView buttonTitleAtIndex:index]];
}
- (IBAction)showWindow:(id)sender {
  UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
  [close setTitle:@"Close window" forState:UIControlStateNormal];
  [close addTarget:self action:@selector(closeWindow:) forControlEvents:UIControlEventTouchUpInside];
  close.frame = CGRectMake(40, 400, 200, 44);
  UIViewController *root = [UIViewController new];
  root.view.backgroundColor = UIColor.yellowColor;
  [root.view addSubview:close];
  self.above = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
  self.above.windowLevel = UIWindowLevelAlert;
  self.above.rootViewController = root;
  [self.above makeKeyAndVisible];
}
- (void)closeWindow:(id)sender {
  self.above.hidden = YES;
  self.above = nil;
  self.status.text = @"window closed";
}
@end

@interface Delegate : UIResponder <UIApplicationDelegate>
@property(strong, nonatomic) UIWindow *window;
@end
@implementation Delegate
@end

int main(int argc, char **argv) {
  @autoreleasepool {
    return UIApplicationMain(argc, argv, nil, NSStringFromClass(Delegate.class));
  }
}
