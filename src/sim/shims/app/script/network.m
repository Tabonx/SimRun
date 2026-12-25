// network.m — the app's HTTP requests as scripts see them (native.network, used by js/network.js): http/http.h.
#import "script.h"
#import "app.h"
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
  // router(ask): ask(request, decide, fetch) for each request, whose decide takes null (go on), { error: code } or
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
      __block BOOL asked = NO;
      body = ^{
        asked = YES;
        [ask callWithArguments:@[ ForScript(request), answer, fetch ]];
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
