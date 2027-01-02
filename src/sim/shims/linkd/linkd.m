// linkd.dylib — loaded into the linkd beside an app's SpringBoard (docs/springboard.md). It answers about the App Intents of
// widgets once it has indexed every app, extension and daemon of the device, and each has an index of its own.
#import <Foundation/Foundation.h>
#import "hook.h"
#import <objc/runtime.h>

@interface NSObject (SRPrivate)
- (id)initWithBundleIdentifier:(NSString *)identifier allowPlaceholder:(BOOL)placeholder error:(NSError **)error;   // LSApplicationRecord
- (NSSet *)applicationExtensionRecords;
- (void)waitForInitialIndexingWithReply:(void (^)(NSError *error))reply;
@end

__attribute__((constructor)) static void Init(void) {
  NSString *app = [NSDictionary dictionaryWithContentsOfFile:@(getenv("SKYROOM_SHELL_APP"))][@"CFBundleIdentifier"];
  Class apps = objc_getClass("LSApplicationRecord");
  id (^record)(void) = ^id {
    return [[apps alloc] initWithBundleIdentifier:app allowPlaceholder:NO error:NULL];
  };
  SEL enumerator = sel_registerName("enumeratorWithOptions:");
  SRReplace(object_getClass(apps), enumerator, ^NSEnumerator *(id class, NSUInteger options) {
    return [NSArray arrayWithObjects:record(), nil].objectEnumerator;
  });
  SRReplace(object_getClass(objc_getClass("LSApplicationExtensionRecord")), enumerator, ^NSEnumerator *(id class, NSUInteger options) {
    return [record() applicationExtensionRecords].objectEnumerator;
  });
  SEL contents = @selector(contentsOfDirectoryAtURL:includingPropertiesForKeys:options:error:);
  SRForward(NSFileManager.class, contents, original, NSArray *(*)(id, SEL, NSURL *, NSArray *, NSUInteger, NSError **),
            ^NSArray *(id self, NSURL *folder, NSArray *keys, NSUInteger options, NSError **error) {
    return [folder.path isEqualToString:@"/System/Library/AppIntents/Daemons"] ? @[] : original(self, contents, folder, keys, options, error);
  });
  if (@available(iOS 27, *)) {   // it gives up after half a second, and chronod leaves the widget a placeholder
    Class client = objc_getClass("_TtCC10LinkDaemon15RegistryService22MetadataProviderClient");
    for (NSString *name in @[ @"actionForBundleIdentifier:andActionIdentifier:waitForIndexing:reply:",
                              @"entityForBundleIdentifier:withEntityIdentifier:waitForIndexing:reply:" ]) {
      SEL lookup = NSSelectorFromString(name);
      SRForward(client, lookup, answer, void (*)(id, SEL, NSString *, NSString *, BOOL, dispatch_block_t),
                ^(id self, NSString *bundle, NSString *identifier, BOOL wait, dispatch_block_t reply) {
        if (!wait) {
          answer(self, lookup, bundle, identifier, wait, reply);
          return;
        }
        [self waitForInitialIndexingWithReply:^(NSError *error) {
          answer(self, lookup, bundle, identifier, wait, reply);
        }];
      });
    }
  }
}
