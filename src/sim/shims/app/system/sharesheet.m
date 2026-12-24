// sharesheet — UIActivityViewController and ShareLink. On iOS SharingUIService, an app, draws the sheet. ShareSheet.framework
// can do it in the app too, with what sharingd tells it to list. Save to Files, an extension on iOS, is an activity here
// that exports with the document picker (docpicker).
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "app.h"
#import "system/system.h"

// Closes with the sheet once the files are saved. When it closes by itself, the sheet takes it for cancelled and stays.
@interface SRSaveToFilesPicker : UIDocumentPickerViewController
@property (weak) UIActivity *activity;
@end
@implementation SRSaveToFilesPicker
- (void)documentBrowser:(id)browser didPickDocumentURLs:(NSArray<NSURL *> *)urls {
  [self.activity activityDidFinish:YES];
}
@end

static UIActivityType const kSaveToFiles = @"com.apple.DocumentManagerUICore.SaveToFiles";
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
  return kSaveToFiles;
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

static IMP gOrigActivities, gOrigTypes, gOrigUpdateSize;
static id sr_initWithActivities(id self, SEL _cmd, NSString *session, NSArray *activities) {
  activities = [activities ?: @[] arrayByAddingObject:[SRSaveToFilesActivity new]];
  return ((id (*)(id, SEL, id, id))gOrigActivities)(self, _cmd, session, activities);
}
// The sheet lists the app's activities before the system's, and this one is iOS's.
static NSArray *sr_applicationActivityTypes(id self, SEL _cmd) {
  NSArray *types = ((NSArray *(*)(id, SEL))gOrigTypes)(self, _cmd);
  return [types filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF != %@", kSaveToFiles]];
}
// The sheet's margins for its new size wait for the service to change its height, which has happened already here.
static void sr_updateWithCompactSize(id self, SEL _cmd, BOOL compact, BOOL immediately) {
  ((void (*)(id, SEL, BOOL, BOOL))gOrigUpdateSize)(self, _cmd, compact, YES);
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
  gOrigTypes = SRReplace(@"SHSheetContentDataSourceManager", @"applicationActivityTypes", (IMP)sr_applicationActivityTypes);
  gOrigUpdateSize = SRReplace(@"_UIActivityViewControllerPresentationController", @"updateWithCompactSize:applyImmediately:",
                              (IMP)sr_updateWithCompactSize);
}
