#import "reload.h"
#include <CommonCrypto/CommonDigest.h>
#include <sys/stat.h>

int SRTool(NSArray<NSString *> *arguments, NSData **output, NSString **errors) {
  NSTask *task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:arguments[0]];
  task.arguments = [arguments subarrayWithRange:NSMakeRange(1, arguments.count - 1)];
  task.standardInput = NSFileHandle.fileHandleWithNullDevice;
  NSPipe *out = [NSPipe pipe], *err = [NSPipe pipe];
  task.standardOutput = out;
  task.standardError = err;
  NSError *error = nil;
  if (![task launchAndReturnError:&error]) {
    *errors = [NSString stringWithFormat:@"cannot run %@: %@", arguments[0], error.localizedDescription];
    return -1;
  }
  __block NSData *said = nil;
  dispatch_group_t group = dispatch_group_create();
  dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    said = [err.fileHandleForReading readDataToEndOfFile];
  });
  NSData *printed = [out.fileHandleForReading readDataToEndOfFile];
  dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
  [task waitUntilExit];
  if (output) {
    *output = printed;
  }
  *errors = [[NSString alloc] initWithData:said encoding:NSUTF8StringEncoding] ?: @"";
  return task.terminationStatus;
}

NSDate *SRModified(NSString *path) {
  struct stat info;
  if (stat(path.fileSystemRepresentation, &info)) {
    return nil;
  }
  return [NSDate dateWithTimeIntervalSince1970:info.st_mtimespec.tv_sec + info.st_mtimespec.tv_nsec / 1e9];
}

NSString *SRCacheDirectory(NSString *name) {
  uint8_t digest[CC_SHA256_DIGEST_LENGTH];
  CC_SHA256(name.UTF8String, (CC_LONG)strlen(name.UTF8String), digest);
  NSMutableString *hash = [NSMutableString string];
  for (int i = 0; i < 8; i++) {
    [hash appendFormat:@"%02x", digest[i]];
  }
  NSString *directory = [NSTemporaryDirectory() stringByAppendingFormat:@"simrun-reload/%@", hash];
  [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
  return directory;
}
