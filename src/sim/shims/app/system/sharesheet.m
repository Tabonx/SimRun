// sharesheet — UIActivityViewController and ShareLink. On iOS SharingUIService draws the sheet and sharingd tells it what
// to list. ShareSheet.framework can also draw the sheet in the app, and SimRun stands in for sharingd: it lists the
// activities the app itself offers (its own, Copy, Print, Save Image…). Save to Files, an extension on iOS, is an
// activity here that exports with the document picker (docpicker). There are no other apps, people or AirDrop.
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "app.h"
#import "system/system.h"

@interface UISUIActivityViewControllerConfiguration : NSObject
- (NSArray *)hostActivityConfigurations;
@end
@interface SUIHostActivityProxy : UIActivity
+ (instancetype)newWithActivityConfiguration:(id)configuration;
@end
@interface _UIActivityViewControllerPresentationController : UIPresentationController
@property UIEdgeInsets layoutMargins;
- (void)_update;
@end
@interface _UIHostActivityProxy : NSObject
- (instancetype)initWithActivity:(UIActivity *)activity;
@end
@interface UISDShareSheetSessionConfiguration : NSObject
@property NSArray *shareProxies, *actionProxies;
@end
@interface SFShareSheetSlotManager : NSObject
- (NSXPCInterface *)exportedInterface;
- (NSXPCInterface *)remoteObjectInterface;
- (void)performActivityInHostWithUUID:(NSUUID *)uuid;
@end

extern const char *_Block_signature(id block);   // libBlocksRuntime

@interface SRShareSheetDaemon : NSObject
@property Protocol *protocol;
@end
@implementation SRShareSheetDaemon
- (void)sendConfiguration:(UISUIActivityViewControllerConfiguration *)app completion:(void (^)(UISDShareSheetSessionConfiguration *))done {
  NSMutableArray *share = [NSMutableArray array], *action = [NSMutableArray array];
  for (id configuration in app.hostActivityConfigurations) {
    UIActivity *activity = [NSClassFromString(@"SUIHostActivityProxy") newWithActivityConfiguration:configuration];
    if ([activity.activityType isEqual:UIActivityTypeAirDrop]) {
      continue;
    }
    id proxy = [[NSClassFromString(@"_UIHostActivityProxy") alloc] initWithActivity:activity];
    [[activity.class activityCategory] == UIActivityCategoryShare ? share : action addObject:proxy];
  }
  UISDShareSheetSessionConfiguration *sheet = [NSClassFromString(@"UISDShareSheetSessionConfiguration") new];
  sheet.shareProxies = share;
  sheet.actionProxies = action;
  done(sheet);
}
- (void)activityViewControllerWithSessionID:(NSString *)session selectedActionWithIdentifier:(NSUUID *)activity {
  [NSXPCConnection.currentConnection.remoteObjectProxy performActivityInHostWithUUID:activity];
}
- (void)activityViewControllerWithSessionID:(NSString *)session selectedActivityWithIdentifier:(NSUUID *)activity {
  [NSXPCConnection.currentConnection.remoteObjectProxy performActivityInHostWithUUID:activity];
}
- (void)canShareFileURL:(NSURL *)url completionHandler:(void (^)(BOOL))done {
  done(YES);
}
// Everything else sharingd is told or asked: whoever waits gets nil, 0 or NO.
- (NSMethodSignature *)methodSignatureForSelector:(SEL)selector {
  NSMethodSignature *own = [super methodSignatureForSelector:selector];
  if (own) {
    return own;
  }
  struct objc_method_description asked = protocol_getMethodDescription(self.protocol, selector, YES, YES);
  return asked.types ? [NSMethodSignature signatureWithObjCTypes:asked.types] : nil;
}
- (void)forwardInvocation:(NSInvocation *)call {
  SYSVLOG("share sheet: %s", sel_getName(call.selector));
  NSUInteger last = call.methodSignature.numberOfArguments - 1;
  if (!strcmp([call.methodSignature getArgumentTypeAtIndex:last], "@?")) {
    __unsafe_unretained id reply;
    [call getArgument:&reply atIndex:last];
    [[NSInvocation invocationWithMethodSignature:[NSMethodSignature signatureWithObjCTypes:_Block_signature(reply)]] invokeWithTarget:reply];
  }
}
@end

// Closes with the sheet once the files are saved. When it closes by itself, the sheet takes it for cancelled and stays.
@interface SRSaveToFilesPicker : UIDocumentPickerViewController
@property (weak) UIActivity *activity;
@end
@implementation SRSaveToFilesPicker
- (void)documentBrowser:(id)browser didPickDocumentURLs:(NSArray<NSURL *> *)urls {
  [self.activity activityDidFinish:YES];
}
@end

@interface SRSaveToFilesActivity : UIActivity
@end
@implementation SRSaveToFilesActivity {
  SRSaveToFilesPicker *_picker;
}
// `item` as a file: itself, or a new one with its text, picture or data.
static NSURL *SRFileOf(id item, BOOL write) {
  if ([item isKindOfClass:NSURL.class]) {
    return [item isFileURL] ? item : nil;
  }
  BOOL text = [item isKindOfClass:NSString.class], picture = [item isKindOfClass:UIImage.class];
  if (!text && !picture && ![item isKindOfClass:NSData.class]) {
    return nil;
  }
  NSURL *dir = [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
  NSURL *file = [dir URLByAppendingPathComponent:text ? @"text.txt" : picture ? @"Image.png" : @"Data"];
  if (write) {
    NSData *data = text ? [item dataUsingEncoding:NSUTF8StringEncoding] : picture ? UIImagePNGRepresentation(item) : item;
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    [data writeToURL:file atomically:YES];
  }
  return file;
}
+ (UIActivityCategory)activityCategory {
  return UIActivityCategoryAction;
}
- (UIActivityType)activityType {
  return @"com.apple.DocumentManagerUICore.SaveToFiles";
}
- (NSString *)activityTitle {
  return @"Save to Files";
}
- (UIImage *)activityImage {
  return [UIImage systemImageNamed:@"folder"];
}
- (BOOL)canPerformWithActivityItems:(NSArray *)items {
  for (id item in items) {
    if (SRFileOf(item, NO)) {
      return YES;
    }
  }
  return NO;
}
- (void)prepareWithActivityItems:(NSArray *)items {
  NSMutableArray *files = [NSMutableArray array];
  for (id item in items) {
    NSURL *file = SRFileOf(item, YES);
    if (file) {
      [files addObject:file];
    }
  }
  _picker = [[SRSaveToFilesPicker alloc] initForExportingURLs:files asCopy:YES];
  _picker.activity = self;
}
- (UIViewController *)activityViewController {
  return _picker;
}
@end

static IMP gOrigActivities, gOrigTopActions, gOrigUpdateSize;
static id sr_initWithActivities(id self, SEL _cmd, NSString *session, NSArray *activities) {
  activities = [activities ?: @[] arrayByAddingObject:[SRSaveToFilesActivity new]];
  return ((id (*)(id, SEL, id, id))gOrigActivities)(self, _cmd, session, activities);
}
// The service isn't told which activities are the app's, which the sheet would list first.
static NSArray *sr_applicationActivityTypes(id self, SEL _cmd) {
  return nil;
}
// The sheet aligns its header with the row of apps; without one, with the row of actions.
static id sr_layoutForTopActions(id self, SEL _cmd, id context) {
  id section = ((id (*)(id, SEL, id))gOrigTopActions)(self, _cmd, context);
  id sheet = [self valueForKey:@"delegate"];
  if (![sheet valueForKey:@"cachedHorizontalLayoutSection"]) {
    [sheet setValue:section forKey:@"cachedHorizontalLayoutSection"];
  }
  return section;
}
// The sheet's margins for its new size wait for the service to change its height, which has happened already here. The
// service also keeps the full size sheet below the status bar.
static void sr_updateWithCompactSize(_UIActivityViewControllerPresentationController *self, SEL _cmd, BOOL compact,
                                     BOOL immediately) {
  ((void (*)(id, SEL, BOOL, BOOL))gOrigUpdateSize)(self, _cmd, compact, NO);
  if (!compact) {
    UIEdgeInsets margins = self.layoutMargins;
    margins.top = self.presentingViewController.view.window.safeAreaInsets.top;
    self.layoutMargins = margins;
  }
  [self _update];
}
// The rows behind View More have no name for accessibility, unlike the buttons above them.
static NSString *sr_rowLabel(id self, SEL _cmd) {
  return [self valueForKey:@"title"];
}
static IMP SRReplace(NSString *class, NSString *selector, IMP imp) {
  Method m = class_getInstanceMethod(NSClassFromString(class), NSSelectorFromString(selector));
  if (!m) {
    SYSVLOG("%s has no %s", class.UTF8String, selector.UTF8String);
    return NULL;
  }
  return method_setImplementation(m, imp);
}

static BOOL sr_useRemoteUIService(id self, SEL _cmd) {
  return NO;
}

void SRShareSheetStart(void) {
  if (!SRReplace(@"SHSheetSession", @"useRemoteUIService", (IMP)sr_useRemoteUIService)) {
    return;
  }
  gOrigActivities = SRReplace(@"SHSheetActivitiesManager", @"initWithSessionIdentifier:applicationActivities:", (IMP)sr_initWithActivities);
  SRReplace(@"SHSheetContentDataSourceManager", @"applicationActivityTypes", (IMP)sr_applicationActivityTypes);
  gOrigTopActions = SRReplace(@"SHSheetContentLayoutProvider", @"_layoutForTopActionSectionWithContext:", (IMP)sr_layoutForTopActions);
  gOrigUpdateSize = SRReplace(@"_UIActivityViewControllerPresentationController", @"updateWithCompactSize:applyImmediately:",
                              (IMP)sr_updateWithCompactSize);
  class_addMethod(NSClassFromString(@"UIActivityActionGroupCell"), @selector(accessibilityLabel), (IMP)sr_rowLabel, "@@:");
  SRStandInFor(@"com.apple.sharing.sharesheet", ^(NSXPCConnection *connection) {
    SFShareSheetSlotManager *client = [NSClassFromString(@"SFShareSheetSlotManager") new];
    NSXPCInterface *asked = client.remoteObjectInterface;
    SEL connect = NSSelectorFromString(@"connectToDaemonWithContext:completionHandler:");
    NSSet *context = [asked classesForSelector:connect argumentIndex:0 ofReply:NO];
    [asked setClasses:[context setByAddingObject:NSURL.class] forSelector:connect argumentIndex:0 ofReply:NO];
    connection.exportedInterface = asked;
    connection.remoteObjectInterface = client.exportedInterface;
    SRShareSheetDaemon *daemon = [SRShareSheetDaemon new];
    daemon.protocol = connection.exportedInterface.protocol;
    connection.exportedObject = daemon;
  });
}
