// texts.m — see texts.h. A layer only tells what it drew. It is a text if it is wide, three of its shapes stand on one line and
// they aren't all as wide, as those of a symbol, a chart or a dashed line are. It is cut if the last three are the dots of "…". Neither UIKit,
// AppKit nor SwiftUI has to tell anything for that.
#import "texts.h"
#import "contrast.h"
#import "session/screenshot.h"

typedef struct {
  int left, right, top, bottom;
} Box;
static int Width(Box b) {
  return b.right - b.left + 1;
}
static int Height(Box b) {
  return b.bottom - b.top + 1;
}

// The line is what tells them from the bullets of a hidden number.
static BOOL AreDots(const Box *b, int tallest, int line) {
  for (int i = 0; i < 3; i++) {
    if (Height(b[i]) * 3 > tallest || abs(Width(b[i]) - Width(b[0])) > 1 || abs(Height(b[i]) - Height(b[0])) > 1 || abs(b[i].bottom - line) * 8 > tallest) {
      return NO;
    }
  }
  return b[1].left > b[0].right && b[2].left > b[1].right && abs((b[1].left - b[0].left) - (b[2].left - b[1].left)) <= 1;
}

// `ends`: the first, the middle and the last shape
static BOOL IsText(NSData *mask, int width, Box ends[3], BOOL *cut) {
  NSMutableData *found = [NSMutableData data];
  SREachShape(mask, width, 40, ^(const size_t *at, size_t count) {
    Box b = { INT_MAX, 0, INT_MAX, 0 };
    for (size_t n = 0; n < count; n++) {
      int x = (int)(at[n] % width), y = (int)(at[n] / width);
      b = (Box){ MIN(b.left, x), MAX(b.right, x), MIN(b.top, y), MAX(b.bottom, y) };
    }
    [found appendBytes:&b length:sizeof b];
  });
  Box *boxes = found.mutableBytes, all = { INT_MAX, 0, INT_MAX, 0 };
  size_t count = found.length / sizeof(Box);
  qsort_b(boxes, count, sizeof(Box), ^int(const void *a, const void *b) {
    return ((const Box *)a)->left - ((const Box *)b)->left;
  });
  int tallest = 0;
  for (size_t i = 0; i < count; i++) {
    tallest = MAX(tallest, Height(boxes[i]));
    all = (Box){ MIN(all.left, boxes[i].left), MAX(all.right, boxes[i].right), MIN(all.top, boxes[i].top), MAX(all.bottom, boxes[i].bottom) };
  }
  // The ends of a dashed line are cut, so they don't count as other widths.
  size_t inner = count > 4;
  int narrowest = INT_MAX, widest = 0, line = 0;
  NSMutableData *lines = [NSMutableData dataWithLength:(all.bottom + 3) * sizeof(int)];   // how many shapes stand around each row
  int *standing = lines.mutableBytes;
  for (size_t i = 0; i < count; i++) {
    if (i >= inner && i < count - inner) {
      narrowest = MIN(narrowest, Width(boxes[i]));
      widest = MAX(widest, Width(boxes[i]));
    }
    for (int k = 0; k < 3 && Height(boxes[i]) * 3 > tallest; k++) {
      int row = boxes[i].bottom + k;
      standing[row]++;
      line = standing[row] > standing[line] ? row : line;
    }
  }
  for (int i = 0; i < 3 && count; i++) {
    ends[i] = boxes[(count - 1) * i / 2];
  }
  *cut = count > 3 && Height(all) < tallest * 2 && (AreDots(boxes + count - 3, tallest, line - 1) || AreDots(boxes, tallest, line - 1));
  return standing[line] >= 3 && widest - narrowest > 1 && Width(all) * 2 >= tallest * 3;
}

// A text below glass or a blur is still seen a little.
static BOOL IsInFront(SRLayerMirror *mirror, NSNumber *nid, CGRect r, CGSize size, const Box ends[3]) {
  for (int i = 0; i < 3; i++) {
    CGPoint p = { r.origin.x + (ends[i].left + ends[i].right + 1) / 2.0 / size.width * r.size.width, r.origin.y + (ends[i].top + ends[i].bottom + 1) / 2.0 / size.height * r.size.height };
    if (![[mirror nodesAtPoint:p].firstObject isEqual:nid]) {
      return NO;
    }
  }
  return YES;
}

static NSArray<NSDictionary *> *TextsOf(SRLayerMirror *mirror, CGImageRef picture) {
  NSMutableArray<NSDictionary *> *texts = [NSMutableArray array];
  NSData *pixels = SRPixelsOf(picture);
  [CATransaction begin];
  for (NSNumber *nid in mirror.nodes) {
    @autoreleasepool {
      CGImageRef drawn = [mirror imageNamed:mirror.nodes[nid].props[@"contentsImage"]];
      CGRect r = [mirror screenRectOfNode:nid];
      CGSize size = { CGImageGetWidth(drawn), CGImageGetHeight(drawn) };
      Box ends[3];
      BOOL cut = NO;
      if (!drawn || !CGRectIntersectsRect(r, mirror.rootLayer.bounds) || !IsText(SRPixelsOf(drawn), size.width, ends, &cut)) {
        continue;
      }
      NSDictionary *seen = SRContrastOf(mirror, nid, pixels, CGImageGetWidth(picture), nil);
      if (seen[@"contrast"] && IsInFront(mirror, nid, r, size, ends)) {
        NSMutableDictionary *text = [seen mutableCopy];
        [text addEntriesFromDictionary:@{ @"x": @(r.origin.x), @"y": @(r.origin.y), @"width": @(r.size.width), @"height": @(r.size.height), @"cut": @(cut) }];
        [texts addObject:text];
      }
    }
  }
  [CATransaction commit];
  return texts;
}

void SRTextsOn(SRSession *session, void (^done)(NSArray<NSDictionary *> *, NSString *)) {
  __weak SRSession *s = session;   // it holds the observer
  __block id token = nil;
  token = [session addLayerObserver:^(SRLayerMirror *mirror, NSDictionary *changes) {
    __block SRLayerMirror *held = changes ? [mirror clone] : nil;
    [s removeLayerObserver:token];
    token = nil;
    if (!held) {
      done(nil, @"the app went away");
      return;
    }
    [s takeScreenshot:@"public.png" scale:0 clip:CGRectNull then:^(NSData *data, double scale, NSString *why) {
      dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<NSDictionary *> *texts;
        @autoreleasepool {
          CGImageRef picture = [NSBitmapImageRep imageRepWithData:data].CGImage;
          texts = picture ? TextsOf(held, picture) : nil;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
          held = nil;   // layers that go on a thread without a run loop leak
          done(texts, why ?: @"there is no picture of the screen");
        });
      });
    }];
  }];
  if (!token) {
    done(nil, @"its layers can't be read");
  }
}
