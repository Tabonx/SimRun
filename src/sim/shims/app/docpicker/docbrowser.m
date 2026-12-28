// docbrowser.m — UIDocumentBrowserViewController, and SwiftUI's DocumentGroup built on it, without DocumentManager's
// extension (docs/docpicker.md). The browser's remote UI is replaced with a list of the app's Documents; other files
// are chosen with a document picker. What the user does goes to DocumentManager's own methods, as from the extension.
#import <UIKit/UIKit.h>
#import "hook.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "docpicker_files.h"

@interface NSObject (SRDocumentCreationController)
- (void)setActiveDocumentCreationIntent:(NSString *)intent;
@end

@interface UIDocumentBrowserViewController (SRDocumentManager)
- (void)_embedViewController:(UIViewController *)controller;
- (NSObject *)documentCreationController;
- (void)_core_didRequestDocumentCreationWithHandler:(void (^)(NSURL *url, UIDocumentBrowserImportMode mode))handler;
- (void)_core_didImportDocumentAtURL:(NSURL *)source toDestinationURL:(NSURL *)destination;
- (void)_core_failedToImportDocumentAtURL:(NSURL *)url error:(NSError *)error;
- (BOOL)_canSendDocumentLandingDidPickDocumentsAtURLs;
- (void)_sendDocumentLandingDidPickDocumentsAtURLs:(NSArray<NSURL *> *)urls;
@end

static NSURL *Import(NSURL *source, NSURL *folder, UIDocumentBrowserImportMode mode, NSError **error) {
  NSFileManager *files = NSFileManager.defaultManager;
  if ([source.URLByDeletingLastPathComponent.URLByStandardizingPath isEqual:folder.URLByStandardizingPath]) {
    return source;
  }
  NSURL *destination = SRUniqueURL(folder, source.lastPathComponent);
  BOOL done = mode == UIDocumentBrowserImportModeMove ? [files moveItemAtURL:source toURL:destination error:error]
                                                      : [files copyItemAtURL:source toURL:destination error:error];
  return done ? destination : nil;
}

static NSURL *Documents(void) {
  return [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
}

static void Reload(UIDocumentBrowserViewController *browser);

static void Create(UIDocumentBrowserViewController *browser, NSURL *folder) {
  __weak UIDocumentBrowserViewController *weak = browser;
  [browser _core_didRequestDocumentCreationWithHandler:^(NSURL *source, UIDocumentBrowserImportMode mode) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (!source || mode == UIDocumentBrowserImportModeNone) {
        return;
      }
      NSError *error;
      NSURL *destination = Import(source, folder, mode, &error);
      Reload(weak);
      if (destination) {
        [weak _core_didImportDocumentAtURL:source toDestinationURL:destination];
      } else {
        [weak _core_failedToImportDocumentAtURL:source error:error];
      }
    });
  }];
}

static void Pick(UIDocumentBrowserViewController *browser, NSArray<NSURL *> *urls) {
  id<UIDocumentBrowserViewControllerDelegate> delegate = browser.delegate;
  if ([browser _canSendDocumentLandingDidPickDocumentsAtURLs]) {
    [browser _sendDocumentLandingDidPickDocumentsAtURLs:urls];
  }
  if ([delegate respondsToSelector:@selector(documentBrowser:didPickDocumentsAtURLs:)]) {
    [delegate documentBrowser:browser didPickDocumentsAtURLs:urls];
  } else if ([delegate respondsToSelector:@selector(documentBrowser:didPickDocumentURLs:)]) {
    [delegate documentBrowser:browser didPickDocumentURLs:urls];
  }
}

// What the browser opens: as it was made, else what the app says it opens.
static NSArray<NSString *> *Types(UIDocumentBrowserViewController *browser) {
  NSArray *types = browser.allowedContentTypes;
  if (types.count) {
    return types;
  }
  NSMutableArray *declared = [NSMutableArray array];
  for (NSDictionary *document in [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleDocumentTypes"]) {
    [declared addObjectsFromArray:document[@"LSItemContentTypes"] ?: @[]];
  }
  return declared;
}

static BOOL IsDirectory(NSURL *url) {
  BOOL directory = NO;
  return [NSFileManager.defaultManager fileExistsAtPath:url.path isDirectory:&directory] && directory;
}

// ---------------------------------------------------------------- the list
@interface SRDocumentList : UITableViewController <UIDocumentPickerDelegate>
@property (weak) UIDocumentBrowserViewController *browser;
@property NSURL *folder;
@property NSArray<NSURL *> *items;
@end

@implementation SRDocumentList

- (instancetype)initWithBrowser:(UIDocumentBrowserViewController *)browser folder:(NSURL *)folder {
  self = [super initWithStyle:UITableViewStylePlain];
  self.browser = browser;
  self.folder = folder;
  self.title = folder.lastPathComponent;
  return self;
}

- (void)viewWillAppear:(BOOL)animated {
  [super viewWillAppear:animated];
  UIBarButtonItem *browse = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"folder"] style:UIBarButtonItemStylePlain target:self action:@selector(browse)];
  browse.accessibilityLabel = @"Browse";
  NSMutableArray *trailing = [NSMutableArray arrayWithObject:browse];
  if (self.browser.allowsDocumentCreation) {
    UIBarButtonItem *create = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(create)];
    create.accessibilityLabel = self.browser.localizedCreateDocumentActionTitle;
    [trailing addObject:create];
  }
  [trailing addObjectsFromArray:self.browser.additionalTrailingNavigationBarButtonItems];
  self.navigationItem.rightBarButtonItems = trailing;
  self.navigationItem.leftItemsSupplementBackButton = YES;
  self.navigationItem.leftBarButtonItems = self.browser.additionalLeadingNavigationBarButtonItems;
  [self reload];
}

- (void)reload {
  NSArray *found = [NSFileManager.defaultManager contentsOfDirectoryAtURL:self.folder includingPropertiesForKeys:nil
                                                                  options:NSDirectoryEnumerationSkipsHiddenFiles error:NULL];
  self.items = [found sortedArrayUsingComparator:^(NSURL *a, NSURL *b) {
    return [a.lastPathComponent localizedStandardCompare:b.lastPathComponent];
  }];
  UIContentUnavailableConfiguration *empty;
  if (!self.items.count) {
    empty = UIContentUnavailableConfiguration.emptyConfiguration;
    empty.text = @"No Documents";
  }
  self.contentUnavailableConfiguration = empty;
  [self.tableView reloadData];
}

- (BOOL)isDocument:(NSURL *)url {
  NSArray<NSString *> *types = Types(self.browser);
  if (!types.count) {
    return !IsDirectory(url);
  }
  UTType *type;
  [url getResourceValue:&type forKey:NSURLContentTypeKey error:NULL];
  for (NSString *identifier in types) {
    UTType *allowed = [UTType typeWithIdentifier:identifier];
    if (allowed && [type conformsToType:allowed]) {
      return YES;
    }
  }
  return [SRDeclaredExtensions(types) containsObject:url.pathExtension];
}

- (BOOL)isFolder:(NSURL *)url {
  return IsDirectory(url) && ![self isDocument:url];
}

- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
  return self.items.count;
}

- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
  UITableViewCell *cell = [table dequeueReusableCellWithIdentifier:@"item"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"item"];
  NSURL *url = self.items[path.row];
  BOOL folder = [self isFolder:url];
  BOOL enabled = folder || [self isDocument:url];
  UIListContentConfiguration *content = cell.defaultContentConfiguration;
  content.text = url.lastPathComponent;
  content.textProperties.color = enabled ? UIColor.labelColor : UIColor.tertiaryLabelColor;
  content.image = [UIImage systemImageNamed:folder ? @"folder" : @"doc"];
  cell.contentConfiguration = content;
  cell.accessoryType = folder ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
  cell.userInteractionEnabled = enabled;
  cell.accessibilityTraits = enabled ? UIAccessibilityTraitButton : UIAccessibilityTraitButton | UIAccessibilityTraitNotEnabled;
  return cell;
}

- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
  [table deselectRowAtIndexPath:path animated:YES];
  NSURL *url = self.items[path.row];
  if ([self isFolder:url]) {
    [self.navigationController pushViewController:[[SRDocumentList alloc] initWithBrowser:self.browser folder:url] animated:YES];
  } else {
    Pick(self.browser, @[ url ]);
  }
}

- (void)create {
  Create(self.browser, self.folder);
}

- (void)browse {
  NSMutableArray<UTType *> *types = [NSMutableArray array];
  for (NSString *identifier in Types(self.browser)) {
    UTType *type = [UTType typeWithIdentifier:identifier];
    if (type) {
      [types addObject:type];
    }
  }
  UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types.count ? types : @[ UTTypeItem ]];
  picker.allowsMultipleSelection = self.browser.allowsPickingMultipleItems;
  picker.delegate = self;
  [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
  Pick(self.browser, urls);
}

@end

// ---------------------------------------------------------------- UIDocumentBrowserViewController
static void Reload(UIDocumentBrowserViewController *browser) {
  for (UINavigationController *navigation in browser.childViewControllers) {
    if ([navigation isKindOfClass:UINavigationController.class] && [navigation.topViewController isKindOfClass:SRDocumentList.class]) {
      [(SRDocumentList *)navigation.topViewController reload];
    }
  }
}

void SRDocBrowserStart(void) {
  Class c = UIDocumentBrowserViewController.class;
  for (NSString *selector in @[ @"_embedDocumentBrowserViewController", @"_embedViewController:", @"_initiateDocumentCreationWithIntent:", @"documentCreationController",
                                @"_core_didRequestDocumentCreationWithHandler:", @"_core_didImportDocumentAtURL:toDestinationURL:", @"_core_failedToImportDocumentAtURL:error:",
                                @"_canSendDocumentLandingDidPickDocumentsAtURLs", @"_sendDocumentLandingDidPickDocumentsAtURLs:" ]) {
    if (![c instancesRespondToSelector:NSSelectorFromString(selector)]) {
      SRNoHook(c, NSSelectorFromString(selector), NULL);
      return;
    }
  }
  SRReplace(c, sel_registerName("_embedDocumentBrowserViewController"), ^(UIDocumentBrowserViewController *self) {
    SRDocumentList *list = [[SRDocumentList alloc] initWithBrowser:self folder:Documents()];
    [self _embedViewController:[[UINavigationController alloc] initWithRootViewController:list]];
  });
  SRReplace(c, sel_registerName("_initiateDocumentCreationWithIntent:"), ^(UIDocumentBrowserViewController *self, NSString *intent) {
    [self.documentCreationController setActiveDocumentCreationIntent:intent];
    Create(self, Documents());
  });
  // Presenting anything from the browser first asks the extension to dismiss what it presents.
  SRReplace(c, sel_registerName("dismissAllPresentedViewControllers:completion:"), ^(id self, BOOL animated, void (^done)(void)) {
    done();
  });
  // The document grows out of its icon in the extension's list: here it fades in.
  SRReplace(c, sel_registerName("_requestAnimationInfoForDocumentAtURL:completion:"), ^(id self, NSURL *url, void (^done)(id)) {
    dispatch_async(dispatch_get_main_queue(), ^{
      done(nil);
    });
  });
  SRReplace(UIDocumentBrowserTransitionController.class, sel_registerName("animateTransition:"), ^(id self, id<UIViewControllerContextTransitioning> transition) {
    UIView *to = [transition viewForKey:UITransitionContextToViewKey];
    UIView *from = [transition viewForKey:UITransitionContextFromViewKey];
    if (to) {
      to.frame = [transition finalFrameForViewController:[transition viewControllerForKey:UITransitionContextToViewControllerKey]];
      [transition.containerView insertSubview:to atIndex:0];
    }
    to.alpha = from ? 1 : 0;
    [UIView animateWithDuration:0.25 animations:^{
      to.alpha = 1;
      from.alpha = 0;
    } completion:^(BOOL finished) {
      from.alpha = 1;
      [transition completeTransition:!transition.transitionWasCancelled];
    }];
  });
  // The extension answers these on a queue that waits for it.
  SRReplace(c, sel_registerName("importDocumentAtURL:nextToDocumentAtURL:mode:completionHandler:"),
            ^(UIDocumentBrowserViewController *self, NSURL *url, NSURL *neighbour, UIDocumentBrowserImportMode mode, void (^done)(NSURL *, NSError *)) {
              NSError *error;
              NSURL *imported = Import(url, neighbour.URLByDeletingLastPathComponent, mode, &error);
              Reload(self);
              done(imported, error);
            });
  SRReplace(c, sel_registerName("revealDocumentAtURL:importIfNeeded:completion:"),
            ^(UIDocumentBrowserViewController *self, NSURL *url, BOOL import, void (^done)(NSURL *, NSError *)) {
              NSError *error;
              NSURL *revealed = import ? Import(url, Documents(), UIDocumentBrowserImportModeCopy, &error) : url;
              Reload(self);
              if (done) {
                done(revealed, error);
              }
            });
  SRReplace(c, sel_registerName("renameDocumentAtURL:proposedName:completionHandler:"),
            ^(UIDocumentBrowserViewController *self, NSURL *url, NSString *name, void (^done)(NSURL *, NSError *)) {
              NSError *error;
              NSString *file = [name.pathExtension isEqual:url.pathExtension] || !url.pathExtension.length ? name : [name stringByAppendingPathExtension:url.pathExtension];
              NSURL *renamed = SRUniqueURL(url.URLByDeletingLastPathComponent, file);
              BOOL ok = [NSFileManager.defaultManager moveItemAtURL:url toURL:renamed error:&error];
              Reload(self);
              done(ok ? renamed : nil, error);
            });
}
