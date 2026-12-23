// recorder.m — see recorder.h.
#import "recorder.h"
#import "framecopy.h"
#import "session.h"
#import <AVFoundation/AVFoundation.h>

static const double kRefresh = 1.0 / 60;
static const NSUInteger kColumns = 8, kStills = 24;
static const CGFloat kStillWidth = 240, kGap = 8, kLabel = 18;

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
  _file = video ?: [NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".mp4"]];
  if (!problem) {
    [NSFileManager.defaultManager removeItemAtPath:_file error:nil];
    NSError *e = nil;
    BOOL mov = [_file.pathExtension caseInsensitiveCompare:@"mov"] == NSOrderedSame;
    _writer = [AVAssetWriter assetWriterWithURL:[NSURL fileURLWithPath:_file] fileType:mov ? AVFileTypeQuickTimeMovie : AVFileTypeMPEG4 error:&e];
    problem = _writer ? nil : e.localizedDescription;
  }
  if (problem) {
    *error = problem;
    return nil;
  }
  _session = session;
  _video = video;
  _sheet = sheet;
  _queue = dispatch_queue_create("dev.simrun.recorder", DISPATCH_QUEUE_SERIAL);
  _copier = [SRFrameCopier new];
  _times = [NSMutableArray array];
  _start = NAN;
  _lastTime = -INFINITY;
  __weak SRRecorder *weakSelf = self;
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

- (void)append:(CVPixelBufferRef)frame at:(double)time {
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
  } else if (isnan(_start)) {
    _start = time - kRefresh;
  }
  CMTime at = isnan(_start) ? kCMTimeZero : CMTimeMakeWithSeconds(time - _start, 6000);
  if (_times.count && CMTimeCompare(at, _times.lastObject.CMTimeValue) <= 0) {
    return;
  }
  while (!_input.readyForMoreMediaData && _writer.status == AVAssetWriterStatusWriting) {
    usleep(1000);
  }
  if ([_adaptor appendPixelBuffer:frame withPresentationTime:at]) {
    [_times addObject:[NSValue valueWithCMTime:at]];
  }
}

- (void)stop:(void (^)(NSDictionary *))done {
  [_session removeFrameObserver:_observer];
  dispatch_async(_queue, ^{
    if (!self->_times.count) {
      [self->_writer cancelWriting];
      done(@{ @"error": self->_writer.error.localizedDescription ?: @"The app has drawn nothing" });
      return;
    }
    CMTime end = CMTimeAdd(self->_times.lastObject.CMTimeValue, CMTimeMakeWithSeconds(kRefresh, 6000));
    [self->_input markAsFinished];
    [self->_writer endSessionAtSourceTime:end];
    [self->_writer finishWritingWithCompletionHandler:^{
      NSString *problem = self->_writer.status == AVAssetWriterStatusCompleted ? nil : self->_writer.error.localizedDescription ?: @"unknown";
      if (!problem && self->_sheet) {
        problem = [self drawSheet];
      }
      if (!self->_video) {
        [NSFileManager.defaultManager removeItemAtPath:self->_file error:nil];
      }
      NSMutableDictionary *recording = [@{ @"frames": @(self->_times.count), @"seconds": @(CMTimeGetSeconds(end)) } mutableCopy];
      recording[@"video"] = self->_video;
      recording[@"sheet"] = self->_sheet;
      done(problem ? @{ @"error": problem } : recording);
    }];
  });
}

// Stills evenly spread over the frames, not over the time: where nothing moves there are none.
- (NSString *)drawSheet {
  NSUInteger n = MIN(_times.count, kStills), columns = MIN(n, kColumns), rows = (n + columns - 1) / columns;
  AVAssetImageGenerator *film = [AVAssetImageGenerator assetImageGeneratorWithAsset:[AVURLAsset assetWithURL:[NSURL fileURLWithPath:_file]]];
  film.requestedTimeToleranceBefore = film.requestedTimeToleranceAfter = kCMTimeZero;
  NSBitmapImageRep *sheet = nil;
  CGSize cell = CGSizeZero;
  for (NSUInteger i = 0; i < n; i++) {
    CMTime at = _times[n > 1 ? i * (_times.count - 1) / (n - 1) : 0].CMTimeValue;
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
