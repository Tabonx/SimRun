// sheet.m — `skyroom sheet`: pictures side by side in one.
#import "../client.h"
#import "../diff.h"
#import "pictures.h"
#import <ImageIO/ImageIO.h>

// { path, label } of "path" or "label=path".
static NSDictionary *Named(NSString *argument) {
  NSRange equals = [argument rangeOfString:@"="];
  if (!equals.length || [NSFileManager.defaultManager fileExistsAtPath:argument]) {
    return @{ @"path": argument, @"label": argument.stringByDeletingPathExtension };
  }
  return @{ @"path": [argument substringFromIndex:NSMaxRange(equals)], @"label": [argument substringToIndex:equals.location] };
}

static CGSize SizeOf(NSString *path) {
  CGImageSourceRef file = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
  NSDictionary *is = file ? CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(file, 0, NULL)) : nil;
  if (file) {
    CFRelease(file);
  }
  return CGSizeMake([is[(id)kCGImagePropertyPixelWidth] doubleValue], [is[(id)kCGImagePropertyPixelHeight] doubleValue]);
}

static int Sheet(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSString *out = o[@"output"];
  if (![out.pathExtension.lowercaseString isEqual:@"png"]) {
    return FailWith(Error(@"usage", @"where to? Give -o <file.png>"), nil);
  }
  CGRect clip = CGRectNull;
  if (o[@"clip"] && !SRReadArea(o[@"clip"], &clip)) {
    return FailWith(Error(@"usage", @"--clip takes x,y,width,height in pixels of the pictures"), nil);
  }
  double height = [o[@"height"] doubleValue];
  if (o[@"height"] && height < 1) {
    return FailWith(Error(@"usage", @"--height takes the pixels that each picture is to be high"), nil);
  }
  NSMutableArray *pictures = [NSMutableArray array];
  for (NSString *argument in rest) {
    NSMutableDictionary *picture = [Named(argument) mutableCopy];
    CGRect all = { CGPointZero, SizeOf(picture[@"path"]) };
    if (CGRectIsEmpty(all)) {
      return FailWith(Error(@"usage", @"can't read %@", picture[@"path"]), nil);
    }
    if (o[@"clip"]) {
      CGRect part = CGRectIntersection(all, CGRectIntegral(clip));
      if (CGRectIsEmpty(part)) {
        return FailWith(Error(@"usage", @"nothing of %@ is in the clip, it has %.0fx%.0f pixels", picture[@"path"], all.size.width, all.size.height), nil);
      }
      picture[@"clip"] = [NSValue valueWithRect:part];
    }
    [pictures addObject:picture];
  }
  NSArray<NSString *> *sheets = WriteSheets(pictures, NSUIntegerMax, height, AbsolutePath(out).stringByDeletingPathExtension);
  if (!sheets) {
    return Fail(@"cannot write %@", out);
  }
  if (sheets.count > 1) {
    unlink(AbsolutePath(out).fileSystemRepresentation);   // of an earlier run, and not what the sheets are in now
  }
  if (gJSON) {
    PrintJSON(@{ @"sheets": sheets });
  } else {
    Print([sheets componentsJoinedByString:@"\n"]);
  }
  return kOK;
}
const Command SheetCommand = {
  .name = @"sheet",
  .does = @"pictures side by side in one, to look at them together",
  .synopsis = @"-o <file.png> [options] [<label>=]<picture>...",
  .help = @"Puts pictures side by side in one, in a new row when the next doesn't fit, with a label above each: its path, or what stands before the =. Those that don't fit into 2000x2000 pixels go to <file>-1.png, <file>-2.png and so on.",
  .options = OPTIONS({ @"-o, --output", @"<file.png>", @"output", @"where to" },
                     { @"--clip", @"<x,y,width,height>", @"clip", @"only this part of each, in its pixels" },
                     { @"--height", @"<pixels>", @"height", @"how high each is drawn, also enlarged (default: 620 at most)", kNumber }),
  .least = 1,
  .most = kAny,
  .run = Sheet,
};
