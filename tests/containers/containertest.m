// containertest: an app's data where SimRun and containermanagerd keep it: a file in its data container, written and read through
// NSFileCoordinator (filecoordinationd), one in its app group's container (containermanagerd) and the group's defaults.
//   containertest write <text>    writes them
//   containertest read <text>     exits 1 unless they hold <text>
#import <Foundation/Foundation.h>

static NSString *const kGroup = @"group.dev.simrun.containertest";

static int gFailures;
static void check(BOOL ok, NSString *what) {
  printf("%s %s\n", ok ? "ok  " : "FAIL", what.UTF8String);
  gFailures += !ok;
}

int main(int argc, char **argv) {
  @autoreleasepool {
    if (argc != 3) {
      fprintf(stderr, "usage: containertest write|read <text>\n");
      return 2;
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
