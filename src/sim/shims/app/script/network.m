// network.m — the app's HTTP requests as scripts see them (native.network, used by js/network.js): http/http.h.
#import "script.h"
#import "app.h"
#import "http/http.h"

// A request as JS has it, with its body as text.
static NSDictionary *ForScript(NSDictionary *request) {
  NSMutableDictionary *d = [request mutableCopy];
  NSData *body = d[@"body"];
  d[@"body"] = body ? [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] : nil;
  return d;
}

void SRInstallNetworkBindings(JSValue *native) {
  JSValue *network = [SRJSValueClass() valueWithNewObjectInContext:native.context];
  network[@"available"] = @(SRModuleOn(SRModuleNetwork));
  network[@"requests"] = ^NSArray *(void) {
    return SRNetworkRequests() ?: @[];
  };
  network[@"inFlight"] = ^int(void) {
    return SRModuleOn(SRModuleNetwork) ? SRNetworkInFlight() : 0;
  };
  // conditions({ offline, latency: ms, bytesPerSecond }), or null for none
  network[@"conditions"] = ^(NSDictionary *d) {
    SRNetworkConditions *c = nil;
    if ([d isKindOfClass:NSDictionary.class]) {
      c = [SRNetworkConditions new];
      c.offline = [d[@"offline"] boolValue];
      c.latency = [d[@"latency"] doubleValue] / 1e3;
      c.bytesPerSecond = [d[@"bytesPerSecond"] doubleValue];
    }
    SRNetworkSetConditions(c);
  };
  // router(ask): ask(request, decide) for each request, whose decide takes null (go on), { error: code } or
  // { status, headers, body, base64 }; router(null): none
  network[@"router"] = ^(JSValue *ask) {
    static NSMutableArray<dispatch_block_t> *scopes;   // of the scripts that asked, also once they have ended
    static dispatch_block_t body;
    if (!ask.isObject) {
      SRNetworkSetRouter(nil);
      scopes = nil;
      return;
    }
    scopes = scopes ?: [NSMutableArray array];
    [scopes addObject:SRInScript(^{
      body();
    })];
    SRNetworkSetRouter(^(NSDictionary *request, void (^decide)(NSDictionary *)) {
      void (^answer)(NSDictionary *) = ^(NSDictionary *a) {
        if (![a isKindOfClass:NSDictionary.class]) {
          decide(nil);
          return;
        }
        NSMutableDictionary *d = [a mutableCopy];
        NSString *body = [a[@"body"] isKindOfClass:NSString.class] ? a[@"body"] : @"";
        d[@"body"] = [a[@"base64"] boolValue] ? [[NSData alloc] initWithBase64EncodedString:body options:NSDataBase64DecodingIgnoreUnknownCharacters]
                                              : [body dataUsingEncoding:NSUTF8StringEncoding];
        decide(d);
      };
      __block BOOL asked = NO;
      body = ^{
        asked = YES;
        [ask callWithArguments:@[ ForScript(request), answer ]];
      };
      for (dispatch_block_t scope in scopes.reverseObjectEnumerator.allObjects) {   // that of a cancelled script does nothing
        if (!asked) {
          scope();
        }
      }
      body = nil;
      if (!asked) {
        decide(nil);
      }
    });
  };
  network[@"log"] = ^(NSString *line) {
    LOG("%s", line.UTF8String);
  };
  native[@"network"] = network;
}
