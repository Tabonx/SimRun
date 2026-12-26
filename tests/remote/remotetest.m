// remotetest — the page of remote control without a browser (docs/remote.md), for test_remote.py and by hand.
//
//   remotetest <http://host:port/#key>
//
// Each line of its input is a message for SimRun, as the page sends it; each line of its output one from SimRun. {"t":"frames"} is answered here, with how
// many have come, and {"t":"stats"} with how they come. It leaves at the end of its input. Exits 1 if it can't connect.
#import <CommonCrypto/CommonCrypto.h>
#import <Foundation/Foundation.h>
#import <WebRTC/WebRTC.h>

@interface Viewer : NSObject <RTCPeerConnectionDelegate, RTCDataChannelDelegate, RTCVideoRenderer>
@property RTCPeerConnection *pc;
@property RTCDataChannel *channel;
@property dispatch_semaphore_t gathered, opened;
@property (atomic) NSUInteger frames;
@end

static void Say(NSDictionary *line) {
  @synchronized (Viewer.class) {
    puts([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:line options:0 error:NULL] encoding:NSUTF8StringEncoding].UTF8String);
    fflush(stdout);
  }
}

@implementation Viewer
- (void)setSize:(CGSize)size {}
- (void)renderFrame:(RTCVideoFrame *)frame {
  self.frames += frame != nil;
}
- (void)peerConnection:(RTCPeerConnection *)pc didChangeSignalingState:(RTCSignalingState)s {}
- (void)peerConnection:(RTCPeerConnection *)pc didAddStream:(RTCMediaStream *)s {}
- (void)peerConnection:(RTCPeerConnection *)pc didRemoveStream:(RTCMediaStream *)s {}
- (void)peerConnectionShouldNegotiate:(RTCPeerConnection *)pc {}
- (void)peerConnection:(RTCPeerConnection *)pc didChangeIceConnectionState:(RTCIceConnectionState)s {}
- (void)peerConnection:(RTCPeerConnection *)pc didChangeIceGatheringState:(RTCIceGatheringState)s {
  if (s == RTCIceGatheringStateComplete) {
    dispatch_semaphore_signal(self.gathered);
  }
}
- (void)peerConnection:(RTCPeerConnection *)pc didGenerateIceCandidate:(RTCIceCandidate *)c {}
- (void)peerConnection:(RTCPeerConnection *)pc didRemoveIceCandidates:(NSArray<RTCIceCandidate *> *)c {}
- (void)peerConnection:(RTCPeerConnection *)pc didOpenDataChannel:(RTCDataChannel *)c {}
- (void)peerConnection:(RTCPeerConnection *)pc didChangeConnectionState:(RTCPeerConnectionState)s {}
- (void)dataChannelDidChangeState:(RTCDataChannel *)c {
  if (c.readyState == RTCDataChannelStateOpen) {
    dispatch_semaphore_signal(self.opened);
  } else if (c.readyState == RTCDataChannelStateClosed) {
    Say(@{ @"t": @"closed" });
  }
}
- (void)dataChannel:(RTCDataChannel *)c didReceiveMessageWithBuffer:(RTCDataBuffer *)b {
  Say([NSJSONSerialization JSONObjectWithData:b.data options:0 error:NULL]);
}
@end

static NSDictionary *API(NSURL *link, NSString *path, NSDictionary *message) {
  NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:path relativeToURL:link]];
  NSData *body = message ? [NSJSONSerialization dataWithJSONObject:message options:0 error:NULL] : NSData.data;
  NSMutableData *text = [[path stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding].mutableCopy;
  [text appendData:body];
  uint8_t mac[CC_SHA256_DIGEST_LENGTH];
  const char *key = link.fragment.UTF8String ?: "";
  CCHmac(kCCHmacAlgSHA256, key, strlen(key), text.bytes, text.length, mac);
  NSMutableString *signature = [NSMutableString stringWithString:@"SimRun "];
  for (size_t i = 0; i < sizeof mac; i++) {
    [signature appendFormat:@"%02x", mac[i]];
  }
  [r setValue:signature forHTTPHeaderField:@"Authorization"];
  if (message) {
    r.HTTPMethod = @"POST";
    r.HTTPBody = body;
  }
  __block NSDictionary *out = nil;
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
  [[NSURLSession.sharedSession dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *answer, NSError *e) {
    if ([(NSHTTPURLResponse *)answer statusCode] == 200) {
      out = [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];
    } else {
      fprintf(stderr, "remotetest: %s: %s\n", path.UTF8String, (e.localizedDescription ?: [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding]).UTF8String);
    }
    dispatch_semaphore_signal(done);
  }] resume];
  dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
  if (!out) {
    exit(1);
  }
  return out;
}

static void Stats(RTCPeerConnection *pc) {
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
  [pc statisticsWithCompletionHandler:^(RTCStatisticsReport *report) {
    for (RTCStatistics *s in report.statistics.allValues) {
      if (![s.type isEqualToString:@"inbound-rtp"] || ![s.values[@"kind"] isEqual:@"video"]) {
        continue;
      }
      RTCStatistics *codec = report.statistics[(NSString *)s.values[@"codecId"]];
      Say(@{ @"t": @"stats", @"codec": codec.values[@"mimeType"] ?: @"", @"format": codec.values[@"sdpFmtpLine"] ?: @"", @"width": s.values[@"frameWidth"] ?: @0,
             @"height": s.values[@"frameHeight"] ?: @0, @"fps": s.values[@"framesPerSecond"] ?: @0, @"decoder": s.values[@"decoderImplementation"] ?: @"" });
    }
    dispatch_semaphore_signal(done);
  }];
  dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
}

int main(int argc, char **argv) {
  @autoreleasepool {
    if (argc != 2) {
      fprintf(stderr, "usage: remotetest <http://host:port/#key>\n");
      return 2;
    }
    NSURL *link = [NSURL URLWithString:@(argv[1])];
    RTCInitializeSSL();
    RTCPeerConnectionFactory *factory = [[RTCPeerConnectionFactory alloc] initWithEncoderFactory:[RTCDefaultVideoEncoderFactory new]
                                                                                 decoderFactory:[RTCDefaultVideoDecoderFactory new]];
    Viewer *v = [Viewer new];
    v.gathered = dispatch_semaphore_create(0);
    v.opened = dispatch_semaphore_create(0);
    RTCConfiguration *c = [RTCConfiguration new];
    c.sdpSemantics = RTCSdpSemanticsUnifiedPlan;
    c.bundlePolicy = RTCBundlePolicyMaxBundle;
    NSMutableArray *ice = [NSMutableArray array];
    for (NSDictionary *s in API(link, @"/api/ice", nil)[@"iceServers"]) {
      [ice addObject:[[RTCIceServer alloc] initWithURLStrings:s[@"urls"]]];
    }
    c.iceServers = ice;
    RTCMediaConstraints *none = [[RTCMediaConstraints alloc] initWithMandatoryConstraints:nil optionalConstraints:nil];
    v.pc = [factory peerConnectionWithConfiguration:c constraints:none delegate:v];
    RTCRtpTransceiverInit *ti = [RTCRtpTransceiverInit new];
    ti.direction = RTCRtpTransceiverDirectionRecvOnly;
    RTCRtpTransceiver *tr = [v.pc addTransceiverOfType:RTCRtpMediaTypeVideo init:ti];
    [(RTCVideoTrack *)tr.receiver.track addRenderer:v];
    v.channel = [v.pc dataChannelForLabel:@"simrun" configuration:[RTCDataChannelConfiguration new]];
    v.channel.delegate = v;

    dispatch_semaphore_t step = dispatch_semaphore_create(0);
    void (^next)(NSError *) = ^(NSError *e) {
      if (e) {
        fprintf(stderr, "remotetest: %s\n", e.localizedDescription.UTF8String);
        exit(1);
      }
      dispatch_semaphore_signal(step);
    };
    __block RTCSessionDescription *offer = nil;
    [v.pc offerForConstraints:none completionHandler:^(RTCSessionDescription *o, NSError *e) {
      offer = o;
      next(e);
    }];
    dispatch_semaphore_wait(step, DISPATCH_TIME_FOREVER);
    [v.pc setLocalDescription:offer completionHandler:next];
    dispatch_semaphore_wait(step, DISPATCH_TIME_FOREVER);
    dispatch_semaphore_wait(v.gathered, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    NSDictionary *answer = API(link, @"/api/connect", @{ @"sdp": v.pc.localDescription.sdp });
    [v.pc setRemoteDescription:[[RTCSessionDescription alloc] initWithType:RTCSdpTypeAnswer sdp:answer[@"sdp"]] completionHandler:next];
    dispatch_semaphore_wait(step, DISPATCH_TIME_FOREVER);
    if (dispatch_semaphore_wait(v.opened, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC))) {
      fprintf(stderr, "remotetest: the data channel didn't open\n");
      return 1;
    }

    char *line = NULL;
    size_t capacity = 0;
    ssize_t length;
    while ((length = getline(&line, &capacity, stdin)) > 0) {
      NSData *message = [NSData dataWithBytes:line length:(NSUInteger)length];
      NSString *t = [NSJSONSerialization JSONObjectWithData:message options:0 error:NULL][@"t"];
      if ([t isEqual:@"frames"]) {
        Say(@{ @"t": t, @"count": @(v.frames) });
      } else if ([t isEqual:@"stats"]) {
        Stats(v.pc);
      } else {
        [v.channel sendData:[[RTCDataBuffer alloc] initWithData:message isBinary:NO]];
      }
    }
    [v.pc close];
    return 0;
  }
}
