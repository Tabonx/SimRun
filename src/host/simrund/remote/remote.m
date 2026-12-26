// remote.m — see remote.h: the setting, the access key and the links, and the HTTP API. A peer per viewer (peer.m), and what the page
// says of the runs (overview.m).
//
//   GET  /             the page (remote.html)
//   GET  /api/ice      { iceServers: [...] }
//   POST /api/connect  { sdp } -> { sdp }: the browser's WebRTC offer and SimRun's answer
// API requests are signed with the access key, which so is never sent: "Authorization: SimRun <hex of HMAC-SHA256(key, path "\n" body)>".
// Else they get 401.
#import "remote.h"
#import "device/environment.h"
#import "http.h"
#import "overview.h"
#import "peer.h"
#import <CommonCrypto/CommonCrypto.h>
#import <Security/Security.h>
#import <SystemConfiguration/SystemConfiguration.h>
#import <WebRTC/WebRTC.h>

NSString *const SRRemoteEnabledKey = @"SRRemoteControlEnabled";
static NSString *const kTokenKey = @"SRRemoteControlToken";
static const NSUInteger kMaxPeers = 8;

static NSString *NewToken(void) {
  uint8_t b[16];
  if (SecRandomCopyBytes(kSecRandomDefault, sizeof b, b) != errSecSuccess) {
    arc4random_buf(b, sizeof b);
  }
  NSMutableString *s = [NSMutableString string];
  for (size_t i = 0; i < sizeof b; i++) {
    [s appendFormat:@"%02x", b[i]];
  }
  return s;
}

// H.264 from VideoToolbox (at the levels peer.m's offers are raised to), else what WebRTC's default factory has.
@interface SRRemoteEncoderFactory : NSObject <RTCVideoEncoderFactory>
@end
@implementation SRRemoteEncoderFactory {
  RTCDefaultVideoEncoderFactory *_default;
}
- (instancetype)init {
  if ((self = [super init])) {
    _default = [RTCDefaultVideoEncoderFactory new];
  }
  return self;
}
- (NSArray<RTCVideoCodecInfo *> *)supportedCodecs {
  NSMutableArray *codecs = [NSMutableArray array];
  for (NSString *plid in @[ @"640c33", @"42e033" ]) {   // constrained high, constrained baseline; level 5.1
    [codecs addObject:[[RTCVideoCodecInfo alloc] initWithName:kRTCVideoCodecH264Name parameters:@{
      @"profile-level-id": plid, @"level-asymmetry-allowed": @"1", @"packetization-mode": @"1" }]];
  }
  for (RTCVideoCodecInfo *c in RTCDefaultVideoEncoderFactory.supportedCodecs) {
    if (![c.name isEqualToString:kRTCVideoCodecH264Name]) {
      [codecs addObject:c];
    }
  }
  return codecs;
}
- (id<RTCVideoEncoder>)createEncoder:(RTCVideoCodecInfo *)info {
  if ([info.name isEqualToString:kRTCVideoCodecH264Name]) {
    return [[RTCVideoEncoderH264 alloc] initWithCodecInfo:info];
  }
  return [_default createEncoder:info];
}
@end

@implementation SRRemoteControl {
  __weak id<SRRemoteHost> _host;
  SRRemoteOverview *_overview;
  SRHTTPServer *_http;
  NSData *_token;                // the key the running server takes
  NSMutableSet<NSString *> *_offers;   // the signatures of those it has answered: nobody can use one again
  BOOL _running;
  RTCPeerConnectionFactory *_factory;    // made the first time it's turned on
  NSArray<RTCIceServer *> *_ice;
  NSArray *_iceJSON;
  NSMutableArray<SRRemotePeer *> *_peers;
}

- (instancetype)initWithHost:(id<SRRemoteHost>)host {
  if (!(self = [super init])) {
    return nil;
  }
  _host = host;
  _overview = [[SRRemoteOverview alloc] initWithHost:host];
  _peers = [NSMutableArray array];
  const char *p = getenv("SIMRUN_REMOTE_PORT");
  int port = p ? atoi(p) : 0;
  _port = port > 0 && port < 65536 ? (uint16_t)port : 7810;
  return self;
}

// ---------------------------------------------------------------- the setting, the key, the links
- (NSString *)token {
  NSUserDefaults *d = SRDefaults();
  NSString *t = [d stringForKey:kTokenKey];
  if (t.length < 32) {
    t = NewToken();
    [d setObject:t forKey:kTokenKey];
  }
  return t;
}

- (void)readToken {
  _token = [self.token dataUsingEncoding:NSUTF8StringEncoding];
  _offers = [NSMutableSet set];
}

- (BOOL)isEnabled {
  return _running;
}

- (void)startIfEnabled {
  if (_running || ![SRDefaults() boolForKey:SRRemoteEnabledKey]) {
    return;
  }
  NSString *err = nil;
  if (![self start:&err]) {
    NSLog(@"remote control: %@", err);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{   // the port may be free by then
      [self startIfEnabled];
    });
  }
}

- (BOOL)setEnabled:(BOOL)on error:(NSString **)error {
  if (on == _running) {
    return YES;
  }
  if (on && ![self start:error]) {
    return NO;
  }
  if (!on) {
    [self stop];
    NSLog(@"remote control: off");
  }
  [SRDefaults() setBool:on forKey:SRRemoteEnabledKey];
  return YES;
}

- (void)resetAccessKey {
  [SRDefaults() setObject:NewToken() forKey:kTokenKey];
  [self readToken];
  [self disconnect:@"There is a new link."];
}

- (NSString *)link {
  NSString *name = CFBridgingRelease(SCDynamicStoreCopyLocalHostName(NULL));
  NSString *host = name.length ? [name stringByAppendingString:@".local"] : NSProcessInfo.processInfo.hostName;
  return [NSString stringWithFormat:@"http://%@:%u/#%@", host, _port, self.token];
}
- (NSString *)localLink {
  return [NSString stringWithFormat:@"http://localhost:%u/#%@", _port, self.token];
}

- (NSUInteger)viewerCount {
  return _peers.count;
}

// ---------------------------------------------------------------- serving
- (BOOL)start:(NSString **)error {
  if (!_factory) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      RTCInitializeSSL();
      RTCSetMinDebugLogLevel(getenv("SIMRUN_REMOTE_LOG") ? RTCLoggingSeverityInfo : RTCLoggingSeverityError);
    });
    _factory = [[RTCPeerConnectionFactory alloc] initWithEncoderFactory:[SRRemoteEncoderFactory new]
                                                         decoderFactory:[RTCDefaultVideoDecoderFactory new]];
    [self loadIceServers];
    __weak SRRemoteControl *weakSelf = self;
    _http = [[SRHTTPServer alloc] initWithHandler:^(SRHTTPRequest *r, SRHTTPRespond respond) {
      [weakSelf handle:r respond:respond];
    }];
  }
  [self readToken];
  if (![_http startOnPort:_port error:error]) {
    return NO;
  }
  _running = YES;
  NSLog(@"remote control: on, port %u", _port);
  return YES;
}

- (void)stop {
  [_http stop];
  _running = NO;
  [self disconnect:@"Remote control was turned off."];
}
- (void)disconnect:(NSString *)reason {
  for (SRRemotePeer *p in [_peers copy]) {
    [p closeWithReason:reason];
  }
}

// SIMRUN_REMOTE_ICE: the STUN/TURN servers both ends use, as JSON (RTCIceServer dictionaries:
// [{"urls": ["turn:host:3478"], "username": "u", "credential": "p"}]); "[]" for none. Default: Google's public STUN.
- (void)loadIceServers {
  const char *env = getenv("SIMRUN_REMOTE_ICE");
  id list = env ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:env length:strlen(env)] options:0 error:NULL] : nil;
  if (env && ![list isKindOfClass:NSArray.class]) {
    NSLog(@"remote: SIMRUN_REMOTE_ICE isn't a JSON array; using the default");
  }
  if (![list isKindOfClass:NSArray.class]) {
    list = @[ @{ @"urls": @[ @"stun:stun.l.google.com:19302" ] } ];
  }
  NSMutableArray *ice = [NSMutableArray array], *json = [NSMutableArray array];
  for (NSDictionary *d in list) {
    if (![d isKindOfClass:NSDictionary.class]) {
      continue;
    }
    id urls = d[@"urls"];
    if ([urls isKindOfClass:NSString.class]) {
      urls = @[ urls ];
    }
    if (![urls isKindOfClass:NSArray.class]) {
      continue;
    }
    NSString *user = [d[@"username"] isKindOfClass:NSString.class] ? d[@"username"] : nil;
    NSString *cred = [d[@"credential"] isKindOfClass:NSString.class] ? d[@"credential"] : nil;
    [ice addObject:[[RTCIceServer alloc] initWithURLStrings:urls username:user credential:cred]];
    NSMutableDictionary *j = [@{ @"urls": urls } mutableCopy];
    if (user) {
      j[@"username"] = user;
    }
    if (cred) {
      j[@"credential"] = cred;
    }
    [json addObject:j];
  }
  _ice = ice;
  _iceJSON = json;
}

// ---------------------------------------------------------------- requests
- (BOOL)authorized:(SRHTTPRequest *)r {
  NSMutableData *signedText = [[r.path stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding].mutableCopy;
  [signedText appendData:r.body];
  uint8_t mac[CC_SHA256_DIGEST_LENGTH];
  CCHmac(kCCHmacAlgSHA256, _token.bytes, _token.length, signedText.bytes, signedText.length, mac);
  NSMutableString *right = [NSMutableString stringWithString:@"SimRun "];
  for (size_t i = 0; i < sizeof mac; i++) {
    [right appendFormat:@"%02x", mac[i]];
  }
  NSData *a = [r.headers[@"authorization"] dataUsingEncoding:NSUTF8StringEncoding], *b = [right dataUsingEncoding:NSUTF8StringEncoding];
  return _token.length && a.length == b.length && !timingsafe_bcmp(a.bytes, b.bytes, a.length);
}

static NSData *JSON(id obj) {
  return [NSJSONSerialization dataWithJSONObject:obj options:0 error:NULL];
}

- (void)handle:(SRHTTPRequest *)r respond:(SRHTTPRespond)respond {
  NSString *json = @"application/json";
  void (^error)(NSInteger, NSString *) = ^(NSInteger status, NSString *message) {
    respond(status, json, JSON(@{ @"error": message }));
  };
  if ([r.path isEqualToString:@"/"]) {
    if (![r.method isEqualToString:@"GET"]) {
      error(405, @"GET only");
      return;
    }
    // read each time, so that a page edited in the built app shows on reload
    NSString *path = [SRAppBundle() pathForResource:@"remote" ofType:@"html"];
    NSData *page = path ? [NSData dataWithContentsOfFile:path] : nil;
    if (!page) {
      respond(500, @"text/plain; charset=utf-8", [@"SimRun.app has no Contents/Resources/remote.html." dataUsingEncoding:NSUTF8StringEncoding]);
      return;
    }
    respond(200, @"text/html; charset=utf-8", page);
    return;
  }
  if (![r.path hasPrefix:@"/api/"]) {
    respond(404, @"text/plain", [@"Not found" dataUsingEncoding:NSUTF8StringEncoding]);
    return;
  }
  if (!_running) {
    error(503, @"Remote control is off.");
    return;
  }
  if (![self authorized:r]) {
    error(401, @"This link is out of date.");
    return;
  }
  if ([r.path isEqualToString:@"/api/ice"]) {
    respond(200, json, JSON(@{ @"iceServers": _iceJSON }));
    return;
  }
  if (![r.path isEqualToString:@"/api/connect"]) {
    error(404, @"No such API.");
    return;
  }
  if (![r.method isEqualToString:@"POST"]) {
    error(405, @"POST only");
    return;
  }
  NSDictionary *body = [NSJSONSerialization JSONObjectWithData:r.body options:0 error:NULL];
  NSString *sdp = [body isKindOfClass:NSDictionary.class] && [body[@"sdp"] isKindOfClass:NSString.class] ? body[@"sdp"] : nil;
  NSString *signature = r.headers[@"authorization"];
  if (!sdp || [_offers containsObject:signature]) {
    error(400, @"No new offer.");
    return;
  }
  [_offers addObject:signature];
  if (_peers.count >= kMaxPeers) {
    error(503, @"Too many viewers.");
    return;
  }
  [self connect:sdp respond:^(NSString *answer, NSString *why) {
    if (answer) {
      respond(200, json, JSON(@{ @"sdp": answer }));
    } else {
      error(500, why ?: @"WebRTC failed");
    }
  }];
}

// ---------------------------------------------------------------- viewers
- (void)connect:(NSString *)sdp respond:(void (^)(NSString *, NSString *))respond {
  SRRemotePeer *peer = [[SRRemotePeer alloc] initWithHost:_host factory:_factory iceServers:_ice];
  [_peers addObject:peer];
  __weak SRRemoteControl *weakSelf = self;
  peer.onOpen = ^(SRRemotePeer *p) {
    SRRemoteControl *me = weakSelf;
    [me->_overview add:p];
  };
  peer.onMessage = ^(SRRemotePeer *p, NSDictionary *message) {
    SRRemoteControl *me = weakSelf;
    [me->_overview handle:message from:p];
  };
  peer.onClose = ^(SRRemotePeer *p) {
    SRRemoteControl *me = weakSelf;
    [me->_peers removeObject:p];
    [me->_overview remove:p];
    NSLog(@"remote: a viewer left");
  };
  NSLog(@"remote: a viewer is connecting");
  [peer answerOffer:sdp completion:^(NSString *answer, NSString *why) {
    if (!answer) {
      NSLog(@"remote: %@", why);
      [peer close];
    }
    respond(answer, why);
  }];
}

- (void)runsChanged {
  for (SRRemotePeer *p in [_peers copy]) {
    [p leaveEndedRun];
  }
}
@end
