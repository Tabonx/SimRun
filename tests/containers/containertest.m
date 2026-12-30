// containertest: an app's data where SkyRoom and containermanagerd keep it: a file in its data container, written and read through
// NSFileCoordinator (filecoordinationd), one in its app group's container (containermanagerd) and the group's defaults.
//   containertest write <text>    writes them
//   containertest read <text>     exits 1 unless they hold <text>
//   containertest record <path>   exits 1 unless LaunchServices' record of the app (SKYROOM_SHELL_APP) has <path> as its container
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const kGroup = @"group.com.tabonx.skyroom.containertest";

static int gFailures;
static void check(BOOL ok, NSString *what) {
  printf("%s %s\n", ok ? "ok  " : "FAIL", what.UTF8String);
  gFailures += !ok;
}

static id Identifier(id self, SEL _cmd) {
  return @"com.tabonx.skyroom.containertest";
}
static void checkRecord(NSString *path) {
  Class class = objc_allocateClassPair(objc_getClass("LSBundleRecord"), "Record", 0);
  class_addMethod(class, sel_registerName("bundleIdentifier"), (IMP)Identifier, "@@:");
  objc_registerClassPair(class);
  static id record;
  record = class_createInstance(class, 0);
  SEL plain = sel_registerName("dataContainerURL"), persona = sel_registerName("dataContainerURLForPersonaWithUniqueString:error:"), get = sel_registerName("getDataContainerURL:error:");
  NSURL *url = ((NSURL *(*)(id, SEL))objc_msgSend)(record, plain);
  check([url.path isEqual:path], [NSString stringWithFormat:@"%s: %@", sel_getName(plain), url]);
  BOOL has = [record respondsToSelector:persona], gets = [record respondsToSelector:get];
  check(has || gets, @"the record has one of the other two");
  if (has) {
    url = ((NSURL *(*)(id, SEL, id, NSError **))objc_msgSend)(record, persona, nil, NULL);
    check([url.path isEqual:path], [NSString stringWithFormat:@"%s: %@", sel_getName(persona), url]);
  }
  if (gets) {
    NSURL *__autoreleasing found = nil;
    ((BOOL (*)(id, SEL, NSURL *__autoreleasing *, NSError **))objc_msgSend)(record, get, &found, NULL);
    check([found.path isEqual:path], [NSString stringWithFormat:@"%s: %@", sel_getName(get), found]);
  }
}

int main(int argc, char **argv) {
  @autoreleasepool {
    if (argc != 3) {
      fprintf(stderr, "usage: containertest write|read <text> | record <path>\n");
      return 2;
    }
    if (!strcmp(argv[1], "record")) {
      checkRecord(@(argv[2]));
      return gFailures != 0;
    }
    BOOL writing = !strcmp(argv[1], "write");
    NSString *text = @(argv[2]);
    NSURL *documents = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *group = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:kGroup];
    check(group != nil, [NSString stringWithFormat:@"app group container %@", group.path]);
    if (!group) {
      return 1;
    }
    for (NSURL *dir in @[ documents, group ]) {
      NSURL *file = [dir URLByAppendingPathComponent:@"containertest.txt"];
      NSFileCoordinator *c = [NSFileCoordinator new];
      __block BOOL ok = NO;
      NSError *error = nil;
      if (writing) {
        [c coordinateWritingItemAtURL:file options:NSFileCoordinatorWritingForReplacing error:&error byAccessor:^(NSURL *url) {
          ok = [text writeToURL:url atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }];
      } else {
        [c coordinateReadingItemAtURL:file options:0 error:&error byAccessor:^(NSURL *url) {
          ok = [[NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil] isEqual:text];
        }];
      }
      check(ok && !error, [NSString stringWithFormat:@"coordinated %s of %@ %@", argv[1], file.path, error ?: @""]);
    }
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kGroup];
    if (writing) {
      [defaults setObject:text forKey:@"text"];
      check([defaults synchronize], @"group defaults written");
    } else {
      check([[defaults stringForKey:@"text"] isEqual:text], [NSString stringWithFormat:@"group defaults hold %@", [defaults stringForKey:@"text"]]);
    }
  }
  return gFailures != 0;
}
