// simstore — `skyroom store` of an app that doesn't run (docs/system.md): SkyRoom runs a copy of it in a bundle that has the
// app's Info.plist, as storekitd tells its clients by theirs. `simstore <arguments, JSON>` prints { result } or
// { exception }, as a script in the app would answer.
#import <Foundation/Foundation.h>
#import "common.h"

int main(int argc, char **argv) {
  @autoreleasepool {
    NSDictionary *args = argc == 2 ? [NSJSONSerialization JSONObjectWithData:[@(argv[1]) dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL] : nil;
    if (!args) {
      fprintf(stderr, "usage: simstore <arguments>\n");
      return 2;
    }
    alarm(60);   // storekitd may not answer
    NSString *problem = nil;
    NSDictionary *store = SRStore(args, NO, &problem);
    NSData *result = store ? [NSJSONSerialization dataWithJSONObject:store options:0 error:NULL] : nil;
    NSDictionary *reply = result ? @{ @"result": [[NSString alloc] initWithData:result encoding:NSUTF8StringEncoding] }
                                 : @{ @"exception": [@"Error: " stringByAppendingString:problem ?: @"no answer"] };
    [NSFileHandle.fileHandleWithStandardOutput writeData:[NSJSONSerialization dataWithJSONObject:reply options:0 error:NULL]];
    return 0;
  }
}
