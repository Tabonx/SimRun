// recording.m — a recording of the app's HTTP requests (http.h): a HAR 1.2 file (http://www.softwareishard.com/blog/har-12-spec),
// which browsers' developer tools and Playwright read and write too, with one request per line.
//
// The usual credentials don't go into it. Their values are replaced in the headers, query parameters and body fields that carry
// them, and looking a request up does the same, so it matches whatever they are by then.
#import "http.h"
#include <os/lock.h>
#include <sys/file.h>

static NSString *const kRedacted = @"REDACTED";

static NSString *const kSecretHeaders = @"authorization|cookie|api-?key|token|secret|credential|appcheck|installations-auth";
static NSString *const kSecretFields = @"access_token|refresh_token|id_token|auth_token|authtoken|accesstoken|refreshtoken|idtoken|"
                                        "client_secret|clientsecret|password|passwd|api_key|apikey|session_id|sessionid";

static BOOL KeepsSecrets(void) {
  return getenv("NETWORK_RECORD_SECRETS") != NULL;
}
static NSString *Replace(NSString *s, NSString *pattern, NSString *with) {
  NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive error:NULL];
  return [re stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:with];
}
// In a URL's query and in a form: name=value; there `key` and `token` are credentials as well.
static NSString *RedactQuery(NSString *s, NSString *end) {
  return KeepsSecrets() ? s : Replace(s, [NSString stringWithFormat:@"(^|[?&#])(%@|key|token|sig|signature)=[^&#%@]*", kSecretFields, end],
                                      [NSString stringWithFormat:@"$1$2=%@", kRedacted]);
}
static NSString *RedactURL(NSString *s) {
  return KeepsSecrets() ? s : RedactQuery(Replace(s, @"^((?:[a-z][a-z0-9+.-]*:)?//)[^/@?#]*@", @"$1"), @"");
}
static NSString *RedactBody(NSString *s, NSString *type) {
  if (KeepsSecrets()) {
    return s;
  }
  if ([type containsString:@"form-urlencoded"]) {
    return RedactQuery(s, @"");
  }
  return Replace(s, [NSString stringWithFormat:@"(\"(?:%@)\"\\s*:\\s*)\"(?:[^\"\\\\]|\\\\.)*\"", kSecretFields],
                 [NSString stringWithFormat:@"$1\"%@\"", kRedacted]);
}

// ---------------------------------------------------------------- writing
static NSString *const kEnd = @"\n]}}\n";

// Asked for as soon as the process connects anywhere, which can be before Foundation is there: C only.
static const char *PathIn(const char *variable) {
  const char *p = getenv(variable);
  return p && *p ? p : NULL;
}
BOOL SRNetworkRecords(void) {
  return PathIn("NETWORK_RECORD") != NULL;
}
BOOL SRNetworkReplays(void) {
  return PathIn("NETWORK_REPLAY") != NULL;
}
// Recording into the file that is replayed: what isn't in it yet comes from the network, and is from then on.
BOOL SRNetworkAddsToReplay(void) {
  const char *record = PathIn("NETWORK_RECORD"), *replay = PathIn("NETWORK_REPLAY");
  return record && replay && !strcmp(record, replay);
}
static NSString *RecordPath(void) {
  return SRNetworkRecords() ? @(PathIn("NETWORK_RECORD")) : nil;
}
static NSString *ReplayPath(void) {
  return SRNetworkReplays() ? @(PathIn("NETWORK_REPLAY")) : nil;
}

static NSArray *Headers(NSDictionary<NSString *, NSString *> *headers, BOOL response) {
  NSMutableArray *out = [NSMutableArray array];
  NSArray *names = [headers.allKeys sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)];
  for (NSString *name in names) {
    BOOL secret = !KeepsSecrets() && [name rangeOfString:kSecretHeaders options:NSRegularExpressionSearch | NSCaseInsensitiveSearch].location != NSNotFound;
    if (!KeepsSecrets() && response && [name.lowercaseString hasPrefix:@"set-cookie"]) {
      continue;   // the app would store and send a redacted one
    }
    NSString *value = secret ? kRedacted : [headers[name] description];
    if ([@[ @"location", @"content-location", @"referer" ] containsObject:name.lowercaseString]) {
      value = RedactURL(value);
    } else if ([name.lowercaseString isEqual:@"link"]) {   // <URL>; rel="next", <URL>; rel="last"
      value = RedactQuery(value, @">");
    }
    [out addObject:@{ @"name": name, @"value": value }];
  }
  return out;
}

static BOOL IsText(NSString *type) {
  type = type.lowercaseString;
  for (NSString *part in @[ @"text/", @"json", @"xml", @"javascript", @"form-urlencoded" ]) {
    if ([type containsString:part]) {
      return YES;
    }
  }
  return NO;
}
// { text, encoding: base64 } for bytes that aren't text.
static NSDictionary *Content(NSData *data, NSString *type) {
  NSString *text = IsText(type) || !type.length ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
  return text ? @{ @"text": RedactBody(text, type) } : @{ @"text": [data base64EncodedStringWithOptions:0], @"encoding": @"base64" };
}

static NSDictionary *Entry(NSURLRequest *request, NSData *body, SRNetworkAnswer *answer, NSDate *start, double ms) {
  NSMutableArray *query = [NSMutableArray array];
  NSString *url = RedactURL(request.URL.absoluteString ?: @"");
  for (NSURLQueryItem *item in [NSURLComponents componentsWithString:url].queryItems) {
    [query addObject:@{ @"name": item.name, @"value": item.value ?: @"" }];
  }
  NSMutableDictionary *req = [@{ @"method": request.HTTPMethod ?: @"GET", @"url": url, @"httpVersion": @"HTTP/1.1", @"cookies": @[],
                                 @"headers": Headers(request.allHTTPHeaderFields, NO), @"queryString": query, @"headersSize": @-1,
                                 @"bodySize": @(body.length) } mutableCopy];
  if (body.length) {
    NSString *type = [request valueForHTTPHeaderField:@"Content-Type"] ?: @"";
    NSMutableDictionary *post = [@{ @"mimeType": type } mutableCopy];
    NSDictionary *content = Content(body, type);
    post[@"text"] = content[@"text"];
    post[@"_encoding"] = content[@"encoding"];   // HAR has no place for a request's
    req[@"postData"] = post;
  }
  NSHTTPURLResponse *r = answer.response;
  NSString *type = r.MIMEType ?: @"";
  NSMutableDictionary *content = [@{ @"size": @(answer.body.length), @"mimeType": type } mutableCopy];
  [content addEntriesFromDictionary:Content(answer.body ?: [NSData data], type)];
  NSString *location = r.statusCode / 100 == 3 ? [r valueForHTTPHeaderField:@"Location"] : nil;
  NSMutableDictionary *resp = [@{ @"status": @(r.statusCode), @"statusText": r ? [NSHTTPURLResponse localizedStringForStatusCode:r.statusCode] : @"",
                                  @"httpVersion": @"HTTP/1.1", @"cookies": @[], @"headers": Headers(r.allHeaderFields, YES), @"content": content,
                                  @"redirectURL": RedactURL(location ?: @""), @"headersSize": @-1, @"bodySize": @-1 } mutableCopy];
  if (answer.error) {
    resp[@"_error"] = @{ @"domain": answer.error.domain, @"code": @(answer.error.code) };
  }
  NSISO8601DateFormatter *iso = [NSISO8601DateFormatter new];
  iso.formatOptions |= NSISO8601DateFormatWithFractionalSeconds;
  return @{ @"startedDateTime": [iso stringFromDate:start], @"time": @(round(ms)), @"request": req, @"response": resp, @"cache": @{},
            @"timings": @{ @"send": @0, @"wait": @(round(ms)), @"receive": @0 } };
}

static NSArray<NSDictionary *> *EntriesIn(NSString *path) {
  NSData *d = [NSData dataWithContentsOfFile:path];
  NSDictionary *har = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL] : nil;
  return [har isKindOfClass:NSDictionary.class] ? har[@"log"][@"entries"] : nil;
}
static NSData *Line(NSDictionary *entry) {
  return [NSJSONSerialization dataWithJSONObject:entry options:NSJSONWritingSortedKeys | NSJSONWritingWithoutEscapingSlashes error:NULL];
}

// A file to add to that is empty or that another tool wrote gets the form that entries are added to: kEnd at its end.
static void Prepare(void) {
  NSData *there = SRNetworkAddsToReplay() ? [NSData dataWithContentsOfFile:RecordPath()] : nil;
  NSData *end = [kEnd dataUsingEncoding:NSUTF8StringEncoding];
  if (there && [there rangeOfData:end options:NSDataSearchBackwards | NSDataSearchAnchored range:NSMakeRange(0, there.length)].length) {
    return;
  }
  NSMutableData *d = [[@"{\"log\":{\"version\":\"1.2\",\"creator\":{\"name\":\"SkyRoom\",\"version\":\"1\"},\"entries\":[" dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
  const char *separator = "\n";
  for (NSDictionary *entry in there ? EntriesIn(RecordPath()) : nil) {
    [d appendBytes:separator length:strlen(separator)];
    [d appendData:Line(entry)];
    separator = ",\n";
  }
  [d appendData:end];
  [d writeToFile:RecordPath() atomically:YES];
}

void SRNetworkRecord(NSURLRequest *request, NSData *body, SRNetworkAnswer *answer, NSDate *start, double ms) {
  static dispatch_queue_t queue;
  static NSFileHandle *file;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    queue = dispatch_queue_create("com.tabonx.skyroom.network.record", DISPATCH_QUEUE_SERIAL);
    [NSFileManager.defaultManager createDirectoryAtPath:RecordPath().stringByDeletingLastPathComponent withIntermediateDirectories:YES
                                             attributes:nil error:NULL];
    Prepare();
    file = [NSFileHandle fileHandleForUpdatingAtPath:RecordPath()];
    if (!file) {
      fprintf(stderr, "[network] can't write the recording %s\n", RecordPath().UTF8String);
    }
  });
  request = [request copy];
  dispatch_async(queue, ^{
    NSData *json = Line(Entry(request, body, answer, start, ms));
    if (!json || !file) {
      return;
    }
    // over the end, in one write: the file is whole after each request, and an app may be killed at any time. Others may
    // be adding to it as well.
    flock(file.fileDescriptor, LOCK_EX);
    unsigned long long end = [file seekToEndOfFile] - kEnd.length;
    [file seekToFileOffset:end - 1];
    BOOL first = [[file readDataOfLength:1] isEqual:[NSData dataWithBytes:"[" length:1]];
    NSMutableData *d = [[first ? @"\n" : @",\n" dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [d appendData:json];
    [d appendData:[kEnd dataUsingEncoding:NSUTF8StringEncoding]];
    [file writeData:d];
    flock(file.fileDescriptor, LOCK_UN);
  });
}

// ---------------------------------------------------------------- reading
@implementation SRNetworkAnswer
@end

static NSData *DataOf(NSDictionary *content, NSString *encodingKey) {
  NSString *text = content[@"text"];
  if (![text isKindOfClass:NSString.class]) {
    return [NSData data];
  }
  return [content[encodingKey] isEqual:@"base64"] ? [[NSData alloc] initWithBase64EncodedString:text options:NSDataBase64DecodingIgnoreUnknownCharacters]
                                                  : [text dataUsingEncoding:NSUTF8StringEncoding];
}

// Recorded answers by request, twice: with the request's body, and without, for one that is never the same (a time in it).
static NSString *Key(NSString *method, NSString *url, NSString *body) {
  return body ? [NSString stringWithFormat:@"%@ %@\n%@", method, url, body] : [NSString stringWithFormat:@"%@ %@", method, url];
}

SRNetworkAnswer *SRNetworkRecorded(NSURLRequest *request, NSData *body) {
  static NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *> *answers;
  static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    answers = [NSMutableDictionary dictionary];
    NSArray *entries = EntriesIn(ReplayPath());
    if (!entries && !SRNetworkAddsToReplay()) {
      fprintf(stderr, "[network] %s is no recording: every request will fail\n", ReplayPath().UTF8String);
    }
    for (NSDictionary *e in entries) {
      NSDictionary *q = e[@"request"], *post = q[@"postData"];
      NSString *url = RedactURL([NSURL URLWithString:q[@"url"] ?: @""].absoluteString ?: @"");
      for (NSString *key in @[ Key(q[@"method"], url, post[@"text"] ?: @""), Key(q[@"method"], url, nil) ]) {
        answers[key] = answers[key] ?: [NSMutableArray array];
        [answers[key] addObject:e[@"response"]];
      }
    }
  });
  NSString *method = request.HTTPMethod ?: @"GET", *url = RedactURL(request.URL.absoluteString ?: @"");
  NSString *text = body.length ? Content(body, [request valueForHTTPHeaderField:@"Content-Type"] ?: @"")[@"text"] : @"";
  NSDictionary *r = nil;
  os_unfair_lock_lock(&lock);
  for (NSString *key in @[ Key(method, url, text), Key(method, url, nil) ]) {
    NSMutableArray *list = answers[key];
    r = list.firstObject;
    if (list.count > 1) {
      [list removeObjectAtIndex:0];
    }
    if (r) {
      break;
    }
  }
  os_unfair_lock_unlock(&lock);
  if (!r) {
    return nil;
  }
  SRNetworkAnswer *answer = [SRNetworkAnswer new];
  if (r[@"_error"]) {
    answer.error = [NSError errorWithDomain:r[@"_error"][@"domain"] code:[r[@"_error"][@"code"] integerValue]
                                   userInfo:@{ NSURLErrorFailingURLErrorKey: request.URL }];
    return answer;
  }
  NSMutableDictionary *headers = [NSMutableDictionary dictionary];
  for (NSDictionary *h in r[@"headers"]) {   // the recorded body is what the app got: no longer compressed
    if (![@[ @"content-encoding", @"content-length", @"transfer-encoding" ] containsObject:[h[@"name"] lowercaseString]]) {
      headers[h[@"name"]] = h[@"value"];
    }
  }
  answer.body = DataOf(r[@"content"], @"encoding");
  headers[@"Content-Length"] = @(answer.body.length).stringValue;
  answer.response = [[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:[r[@"status"] integerValue] HTTPVersion:@"HTTP/1.1" headerFields:headers];
  return answer;
}
