// network.m — the app's HTTP requests as scripts see them (native.network, used by js/network.js): http/http.h.
#import "bindings.h"
#import "http/http.h"

// A request as JS has it, with its body as text.
static NSDictionary *ForScript(NSURLRequest *request) {
  NSMutableDictionary *d = [@{ @"url": request.URL.absoluteString, @"method": request.HTTPMethod ?: @"GET",
                               @"headers": request.allHTTPHeaderFields ?: @{} } mutableCopy];
  d[@"body"] = request.HTTPBody ? [[NSString alloc] initWithData:request.HTTPBody encoding:NSUTF8StringEncoding] : nil;
  return d;
}

// fetch({ url, method, headers, postData }, done): the request with these changed; done({ status, url, headers, text, base64 })
// or done({ error, code })
static void Fetch(NSURLRequest *request, NSDictionary *changes, JSValue *done) {
  NSMutableURLRequest *r = [request mutableCopy];
  if (changes[@"url"]) {
    r.URL = [NSURL URLWithString:changes[@"url"]];
  }
  r.HTTPMethod = changes[@"method"] ?: r.HTTPMethod;
  if (changes[@"headers"]) {
    for (NSString *name in r.allHTTPHeaderFields) {   // setting them all keeps those not named
      [r setValue:nil forHTTPHeaderField:name];
    }
    r.allHTTPHeaderFields = changes[@"headers"];
  }
  r.HTTPBody = [changes[@"postData"] dataUsingEncoding:NSUTF8StringEncoding] ?: r.HTTPBody;
  __block NSDictionary *answer;
  dispatch_block_t call = SRInScript(^{
    [done callWithArguments:@[ answer ]];
  });
  SRNetworkFetch(r, ^(NSHTTPURLResponse *response, NSData *body, NSError *error) {
    if (error) {
      answer = @{ @"error": error.localizedDescription, @"code": @(error.code) };
    } else {
      NSMutableDictionary *d = [@{ @"status": @(response.statusCode), @"url": response.URL.absoluteString, @"headers": response.allHeaderFields,
                                   @"base64": [body ?: [NSData data] base64EncodedStringWithOptions:0] } mutableCopy];
      d[@"text"] = [[NSString alloc] initWithData:body ?: [NSData data] encoding:NSUTF8StringEncoding];
      answer = d;
    }
    call();
  });
}

void SRInstallNetworkBindings(JSValue *native) {
  JSValue *network = [SRJSValueClass() valueWithNewObjectInContext:native.context];
  network[@"available"] = @(SRModuleOn(SRModuleNetwork));
  network[@"requests"] = ^JSValue *(void) {
    return SRToJS(SRNetworkRequests() ?: @[]);
  };
  network[@"peers"] = ^JSValue *(void) {
    return SRToJS(SRNetworkPeers());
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
  // router(ask): ask(request, decide, fetch) for each request, whose decide takes null (go on), { error: code } or
  // { status, headers, body, base64 }; router(null): none
  network[@"router"] = ^(JSValue *ask) {
    if (!ask.isObject) {
      SRNetworkSetRouter(nil);
      return;
    }
    SRNetworkSetRouter(^(NSURLRequest *request, void (^decide)(NSDictionary *)) {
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
      void (^fetch)(NSDictionary *, JSValue *) = ^(NSDictionary *changes, JSValue *done) {
        Fetch(request, changes, done);
      };
      [ask callWithArguments:@[ ForScript(request), answer, fetch ]];
    });
  };
  // A function that later runs another on behalf of the script that is running now. Not at once: JSC settles promises
  // only when it leaves the outermost call, which has to be that script's.
  network[@"scope"] = ^id(void) {
    void (^perform)(dispatch_block_t) = SRScriptScope();
    return ^(JSValue *f) {
      dispatch_async(dispatch_get_main_queue(), ^{
        perform(^{
          [f callWithArguments:@[]];
        });
      });
    };
  };
  network[@"log"] = ^(NSString *line) {
    LOG("%s", line.UTF8String);
  };
  native[@"network"] = network;
}
