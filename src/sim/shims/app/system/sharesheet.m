// sharesheet — UIActivityViewController and ShareLink. On iOS SharingUIService, an app, draws the sheet. ShareSheet.framework
// can do it in the app too, with what sharingd tells it to list. Save to Files, an extension on iOS, is an activity here
// that exports with the document picker (docpicker).
#import <UIKit/UIKit.h>
#import "hook.h"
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

void SRShareSheetStart(void) {
  if (!SRReplace(NSClassFromString(@"SHSheetSession"), sel_registerName("useRemoteUIService"), ^BOOL(id self) {
        return NO;
      })) {
    return;
  }
  SEL activities = sel_registerName("initWithSessionIdentifier:applicationActivities:");
  __block id (*initWithActivities)(id, SEL, NSString *, NSArray *);
  initWithActivities = (void *)SRReplace(NSClassFromString(@"SHSheetActivitiesManager"), activities, ^id(id self, NSString *session, NSArray *own) {
    return initWithActivities(self, activities, session, [own ?: @[] arrayByAddingObject:[SRSaveToFilesActivity new]]);
  });
  // The sheet lists the app's activities before the system's, and this one is iOS's.
  SEL types = sel_registerName("applicationActivityTypes");
  __block NSArray *(*applicationTypes)(id, SEL) = (void *)SRReplace(NSClassFromString(@"SHSheetContentDataSourceManager"), types, ^NSArray *(id self) {
    return [applicationTypes(self, types) filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF != %@", kSaveToFiles]];
  });
  // The sheet's margins for its new size wait for the service to change its height, which has happened already here.
  SEL update = sel_registerName("updateWithCompactSize:applyImmediately:");
  __block void (*updateSize)(id, SEL, BOOL, BOOL);
  updateSize = (void *)SRReplace(NSClassFromString(@"_UIActivityViewControllerPresentationController"), update, ^(id self, BOOL compact, BOOL immediately) {
    updateSize(self, update, compact, YES);
  });
}
