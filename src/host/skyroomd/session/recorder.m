// recorder.m — see recorder.h.
#import "recorder.h"
#import "framecopy.h"
#import "screenshot.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>

static const double kRefresh = 1.0 / 60;
static const NSUInteger kColumns = 8, kStills = 24;
static const CGFloat kStillWidth = 240, kGap = 8, kLabel = 18;
static const CGFloat kRoom = 400, kBehind = 0.5;   // for a macOS app
static NSString *const kNoPicture = @"No window of the app was on the display, or one didn't stop moving";

@implementation SRRecorder {
  SRSession *_session;
  id _observer;
  double _lastTime;               // of the newest frame, by the app's clock
  NSString *_video, *_sheet, *_file;
  dispatch_queue_t _queue;        // copies and encodes frames; owns what follows
  SRFrameCopier *_copier;
  AVAssetWriter *_writer;
  AVAssetWriterInput *_input;
  AVAssetWriterInputPixelBufferAdaptor *_adaptor;
  double _start;                  // the film's beginning, by the app's clock; before there is a second frame, NAN
  NSMutableArray<NSValue *> *_times;
  NSMutableArray<NSNumber *> *_changed;   // how much the picture had changed by each frame, since the first
  NSData *_look;                  // of the last frame
  // A macOS app sends no frames: it is asked for them. Its windows come and go and move, and a film has one size. When they no longer fit,
  // a new part with more room begins, and the parts are joined in the end.
  mach_port_t _app;
  dispatch_source_t _asking;
  CIContext *_painter;
  IOSurface *_windows;            // in the last frame, nil: none was open
  CGRect _where, _canvas, _seen;  // on the display, in pixels: theirs, the part's and that of all so far
  NSMutableArray<NSString *> *_parts;
  NSMutableArray<NSValue *> *_canvases;
  NSString *_problem;             // with a part
  double _missed;                 // for how long there was no picture, though a window was open
}

// A few of its pixels.
static NSData *Look(CVPixelBufferRef frame) {
  enum { kAcross = 64, kDown = 128 };
  NSMutableData *look = [NSMutableData dataWithLength:kAcross * kDown * 4];
  uint32_t *p = look.mutableBytes;
  CVPixelBufferLockBaseAddress(frame, kCVPixelBufferLock_ReadOnly);
  const uint8_t *pixels = CVPixelBufferGetBaseAddress(frame);
  size_t w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame), row = CVPixelBufferGetBytesPerRow(frame);
  for (size_t y = 0; y < kDown; y++) {
    for (size_t x = 0; x < kAcross; x++) {
      *p++ = ((const uint32_t *)(pixels + (y * h / kDown) * row))[x * w / kAcross];
    }
  }
  CVPixelBufferUnlockBaseAddress(frame, kCVPixelBufferLock_ReadOnly);
  return look;
}
static double Difference(NSData *a, NSData *b) {
  const uint8_t *p = a.bytes, *q = b.bytes;
  double sum = 0;
  for (size_t i = 0; i < MIN(a.length, b.length); i++) {
    sum += abs(p[i] - q[i]);
  }
  return sum;
}

static NSString *Unwritable(NSString *path) {
  BOOL dir = NO;
  NSFileManager *fm = NSFileManager.defaultManager;
  if ([fm fileExistsAtPath:path isDirectory:&dir] && dir) {
    return [NSString stringWithFormat:@"%@ is a folder", path];
  }
  return [fm isWritableFileAtPath:path.stringByDeletingLastPathComponent] ? nil : [NSString stringWithFormat:@"Can't write %@", path];
}

- (instancetype)initWithSession:(SRSession *)session video:(NSString *)video sheet:(NSString *)sheet error:(NSString **)error {
  if (!(self = [super init])) {
    return nil;
  }
  NSString *problem = (video ? Unwritable(video) : nil) ?: (sheet ? Unwritable(sheet) : nil);
  _video = video;
  _sheet = sheet;
  problem = problem ?: [self begin];
  if (problem) {
    *error = problem;
    return nil;
  }
  _session = session;
  _queue = dispatch_queue_create("com.tabonx.skyroom.recorder", DISPATCH_QUEUE_SERIAL);
  _copier = [SRFrameCopier new];
  _times = [NSMutableArray array];
  _changed = [NSMutableArray array];
  _start = NAN;
  _lastTime = -INFINITY;
  __weak SRRecorder *weakSelf = self;
  if (session.drawsItself) {
    _app = session.copyAppPort;
    _painter = [CIContext contextWithOptions:@{ kCIContextWorkingColorSpace: CFBridgingRelease(CGColorSpaceCreateWithName(kCGColorSpaceSRGB)),
                                                kCIContextCacheIntermediates: @NO }];
    _where = _canvas = _seen = CGRectNull;
    _parts = [NSMutableArray array];
    _canvases = [NSMutableArray array];
    _asking = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_asking, DISPATCH_TIME_NOW, (uint64_t)(kRefresh * NSEC_PER_SEC), 0);
    dispatch_source_set_event_handler(_asking, ^{
      [weakSelf filmWindows];
    });
    dispatch_resume(_asking);
    return self;
  }
  _observer = [session addFrameObserver:^(IOSurfaceRef surface, CGSize size, dispatch_block_t done) {
    SRRecorder *me = weakSelf;
    double time = me ? me->_session.frameTime : 0;
    if (!me || time <= me->_lastTime) {
      done();
      return;
    }
    me->_lastTime = time;
    dispatch_async(me->_queue, ^{
      CVPixelBufferRef copy = [me->_copier copySurface:surface size:size];
      done();
      if (copy) {
        [me append:copy at:time];
        CVPixelBufferRelease(copy);
      }
    });
  }];
  return self;
}

- (void)dealloc {
  if (_app) {
    mach_port_deallocate(mach_task_self(), _app);
  }
}

// A new file; why not, or nil.
- (NSString *)begin {
  BOOL mov = [_video.pathExtension caseInsensitiveCompare:@"mov"] == NSOrderedSame;
  _file = [_video.stringByDeletingLastPathComponent ?: NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:mov ? @"mov" : @"mp4"]];
  _input = nil;
  NSError *e = nil;
  _writer = [AVAssetWriter assetWriterWithURL:[NSURL fileURLWithPath:_file] fileType:mov ? AVFileTypeQuickTimeMovie : AVFileTypeMPEG4 error:&e];
  return _writer ? nil : e.localizedDescription;
}
- (NSString *)end {
  if (_writer.status == AVAssetWriterStatusWriting) {
    [_input markAsFinished];
    [_writer endSessionAtSourceTime:self.duration];
    dispatch_semaphore_t written = dispatch_semaphore_create(0);
    [_writer finishWritingWithCompletionHandler:^{
      dispatch_semaphore_signal(written);
    }];
    dispatch_semaphore_wait(written, DISPATCH_TIME_FOREVER);
  }
  return _writer.status == AVAssetWriterStatusCompleted ? nil : _writer.error.localizedDescription ?: @"unknown";
}
- (CMTime)duration {
  return CMTimeAdd(_times.lastObject.CMTimeValue, CMTimeMakeWithSeconds(kRefresh, 6000));
}

- (void)append:(CVPixelBufferRef)frame at:(double)time {
  if (_times.count && isnan(_start)) {
    _start = time - kRefresh;
  }
  [self write:frame at:isnan(_start) ? kCMTimeZero : CMTimeMakeWithSeconds(time - _start, 6000)];
}
- (void)write:(CVPixelBufferRef)frame at:(CMTime)at {
  if (_times.count && CMTimeCompare(at, _times.lastObject.CMTimeValue) <= 0) {
    return;
  }
  if (!_input) {
    _input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:@{
      AVVideoCodecKey: AVVideoCodecTypeH264, AVVideoWidthKey: @(CVPixelBufferGetWidth(frame)), AVVideoHeightKey: @(CVPixelBufferGetHeight(frame)),
      AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,   // frames of another size once the app has turned
    }];
    _input.expectsMediaDataInRealTime = YES;
    _adaptor = [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:_input sourcePixelBufferAttributes:nil];
    [_writer addInput:_input];
    [_writer startWriting];
    [_writer startSessionAtSourceTime:kCMTimeZero];
  }
  while (!_input.readyForMoreMediaData && _writer.status == AVAssetWriterStatusWriting) {
    usleep(1000);
  }
  if ([_adaptor appendPixelBuffer:frame withPresentationTime:at]) {
    NSData *look = Look(frame);
    [_times addObject:[NSValue valueWithCMTime:at]];
    [_changed addObject:@(_changed.lastObject.doubleValue + Difference(_look, look))];
    _look = look;
  }
}

// ---------------------------------------------------------------- the windows of a macOS app
static BOOL Same(IOSurface *a, IOSurface *b) {
  if (!a || !b || a.width != b.width || a.height != b.height) {
    return a == b;
  }
  [a lockWithOptions:kIOSurfaceLockReadOnly seed:NULL];
  [b lockWithOptions:kIOSurfaceLockReadOnly seed:NULL];
  NSInteger y = 0;
  while (y < a.height && !memcmp(a.baseAddress + y * a.bytesPerRow, b.baseAddress + y * b.bytesPerRow, a.width * a.bytesPerElement)) {
    y++;
  }
  [b unlockWithOptions:kIOSurfaceLockReadOnly seed:NULL];
  [a unlockWithOptions:kIOSurfaceLockReadOnly seed:NULL];
  return y == a.height;
}

- (void)filmWindows {
  IOSurface *windows;
  CGRect where = CGRectNull;
  BOOL seen = NO;
  double time = CACurrentMediaTime();
  if (SRCopyWindows(_app, &windows, &where, &seen) && !seen) {
    _missed += MAX(kRefresh, CACurrentMediaTime() - time);
  }
  if (!seen || (CGRectEqualToRect(where, _where) && Same(windows, _windows))) {
    return;
  }
  _windows = windows;
  _where = where;
  _seen = CGRectUnion(_seen, where);
  if (!CGRectContainsRect(_canvas, _seen)) {
    BOOL first = CGRectIsNull(_canvas);
    _canvas = first ? _seen : CGRectInset(_seen, -kRoom, -kRoom);
    if (!first) {
      _problem = _problem ?: [self end] ?: [self begin];
    }
    [_parts addObject:_file];
    [_canvases addObject:[NSValue valueWithRect:_canvas]];
  }
  CVPixelBufferRef frame = [self paint:windows ? [CIImage imageWithIOSurface:(__bridge IOSurfaceRef)windows] : nil at:where];
  [self append:frame at:time];
  CVPixelBufferRelease(frame);
}

- (CVPixelBufferRef)paint:(CIImage *)image at:(CGRect)where CF_RETURNS_RETAINED {
  size_t width = ((size_t)_canvas.size.width + 1) & ~(size_t)1, height = ((size_t)_canvas.size.height + 1) & ~(size_t)1;   // even, for the encoder's 4:2:0
  CVPixelBufferRef frame = NULL;
  CVPixelBufferCreate(NULL, width, height, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)@{ (id)kCVPixelBufferIOSurfacePropertiesKey: @{} }, &frame);
  CIImage *all = [CIImage imageWithColor:[CIColor colorWithRed:kBehind green:kBehind blue:kBehind]];
  if (image) {
    CGAffineTransform move = CGAffineTransformMakeTranslation(where.origin.x - _canvas.origin.x, height - (where.origin.y - _canvas.origin.y) - where.size.height);
    all = [[image imageByApplyingTransform:move] imageByCompositingOverImage:all];
  }
  CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  [_painter render:all toCVPixelBuffer:frame bounds:CGRectMake(0, 0, width, height) colorSpace:srgb];
  CGColorSpaceRelease(srgb);
  return frame;
}

// The parts as one film, of just the size that all windows needed.
- (NSString *)join {
  NSString *problem = [self begin];
  _canvas = _seen;
  _times = [NSMutableArray array];
  _changed = [NSMutableArray array];
  _look = nil;
  for (NSUInteger i = 0; i < _parts.count && !problem; i++) {
    AVURLAsset *part = [AVURLAsset assetWithURL:[NSURL fileURLWithPath:_parts[i]]];
    NSError *e = nil;
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:part error:&e];
    AVAssetReaderTrackOutput *frames = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:part.tracks.firstObject
                                                                                  outputSettings:@{ (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA) }];
    [reader addOutput:frames];
    [reader startReading];
    CMSampleBufferRef sample;
    while ((sample = [frames copyNextSampleBuffer])) {
      @autoreleasepool {
        CVImageBufferRef pixels = CMSampleBufferGetImageBuffer(sample);
        if (pixels) {
          CGRect where = { _canvases[i].rectValue.origin, CVImageBufferGetEncodedSize(pixels) };
          CVPixelBufferRef frame = [self paint:[CIImage imageWithCVPixelBuffer:pixels options:@{ kCIImageColorSpace: NSNull.null }] at:where];
          [self write:frame at:CMSampleBufferGetPresentationTimeStamp(sample)];
          CVPixelBufferRelease(frame);
        }
        CFRelease(sample);
      }
    }
    problem = reader.status == AVAssetReaderStatusCompleted ? nil : reader.error.localizedDescription ?: e.localizedDescription ?: @"unknown";
  }
  return problem ?: [self end];
}

- (void)stop:(void (^)(NSDictionary *))done {
  [_session removeFrameObserver:_observer];
  if (_asking) {
    dispatch_source_cancel(_asking);
  }
  dispatch_async(_queue, ^{
    if (self->_asking) {
      [self filmWindows];   // what the script did last
    }
    if (!self->_times.count) {
      [self->_writer cancelWriting];
      [NSFileManager.defaultManager removeItemAtPath:self->_file error:nil];
      done(@{ @"error": self->_writer.error.localizedDescription ?: self->_missed ? kNoPicture : @"The app has drawn nothing" });
      return;
    }
    NSString *problem = self->_problem ?: [self end];
    if (!problem && self->_parts.count > 1) {
      problem = [self join];
    }
    NSString *sheetProblem = !problem && self->_sheet ? [self drawSheet] : nil;
    if (!problem && self->_video && rename(self->_file.fileSystemRepresentation, self->_video.fileSystemRepresentation)) {
      problem = [NSString stringWithFormat:@"Can't write %@: %s", self->_video, strerror(errno)];
    }
    for (NSString *file in [@[ self->_file ] arrayByAddingObjectsFromArray:self->_parts ?: @[]]) {
      [NSFileManager.defaultManager removeItemAtPath:file error:nil];
    }
    problem = problem ?: sheetProblem;
    NSMutableDictionary *recording = [@{ @"frames": @(self->_times.count), @"seconds": @(CMTimeGetSeconds(self.duration)) } mutableCopy];
    recording[@"video"] = self->_video;
    recording[@"sheet"] = self->_sheet;
    recording[@"warning"] = self->_missed > 0.5 ? [NSString stringWithFormat:@"%@, for about %.1f s of the film", kNoPicture, self->_missed] : nil;
    done(problem ? @{ @"error": problem } : recording);
  });
}

// The frames between which the picture changed about equally much: an animation's long, still end has few.
- (NSIndexSet *)stills {
  NSMutableIndexSet *stills = [NSMutableIndexSet indexSetWithIndex:_times.count - 1];
  NSUInteger frame = 0;
  for (NSUInteger i = 0; i < kStills - 1; i++) {
    while (_changed[frame].doubleValue < _changed.lastObject.doubleValue * i / (kStills - 1)) {
      frame++;
    }
    [stills addIndex:frame];
  }
  return stills;
}

- (NSString *)drawSheet {
  NSIndexSet *stills = [self stills];
  NSUInteger n = stills.count, frame = stills.firstIndex, columns = MIN(n, kColumns), rows = (n + columns - 1) / columns;
  AVAssetImageGenerator *film = [AVAssetImageGenerator assetImageGeneratorWithAsset:[AVURLAsset assetWithURL:[NSURL fileURLWithPath:_file]]];
  film.requestedTimeToleranceBefore = film.requestedTimeToleranceAfter = kCMTimeZero;
  NSBitmapImageRep *sheet = nil;
  CGSize cell = CGSizeZero;
  for (NSUInteger i = 0; i < n; i++, frame = [stills indexGreaterThanIndex:frame]) {
    CMTime at = _times[frame].CMTimeValue;
    NSError *e = nil;
    CGImageRef still = [film copyCGImageAtTime:at actualTime:NULL error:&e];
    if (!still) {
      return e.localizedDescription ?: @"unknown";
    }
    if (!sheet) {
      cell = CGSizeMake(kStillWidth, round(kStillWidth * CGImageGetHeight(still) / CGImageGetWidth(still)));
      sheet = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)(columns * (cell.width + kGap) + kGap)
                                                      pixelsHigh:(NSInteger)(rows * (cell.height + kLabel + kGap) + kGap) bitsPerSample:8
                                                 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
      NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:sheet];
      [NSColor.darkGrayColor setFill];
      NSRectFill(NSMakeRect(0, 0, sheet.pixelsWide, sheet.pixelsHigh));
    }
    CGFloat x = kGap + (i % columns) * (cell.width + kGap), top = sheet.pixelsHigh - kGap - (i / columns) * (cell.height + kLabel + kGap);
    [[NSString stringWithFormat:@"%.0f ms", CMTimeGetSeconds(at) * 1000] drawAtPoint:NSMakePoint(x, top - kLabel + 3)
        withAttributes:@{ NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium], NSForegroundColorAttributeName: NSColor.whiteColor }];
    CGContextDrawImage(NSGraphicsContext.currentContext.CGContext, CGRectMake(x, top - kLabel - cell.height, cell.width, cell.height), still);
    CGImageRelease(still);
  }
  NSGraphicsContext.currentContext = nil;
  NSError *e = nil;
  return [[sheet representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:_sheet options:NSDataWritingAtomic error:&e] ? nil : e.localizedDescription;
}
@end
