// hosttest.m — whose pasteboards a connection reads and writes (SRPasteboardHost), also before SkyRoom knows the app and after its end.
// This process is the app too, and CoreFoundation's server in it stands in for the Mac's pboard: the user's copy is never touched.
#import "sim2host/pasteboardhost.h"
#include <xpc/xpc.h>
#include "pboard.h"

extern void __CFPasteboardStartInProcessServer(void);

@interface SRPasteboardHost (Test)
- (void)accept:(xpc_connection_t)connection;
@end

static int failures;
static void Expect(NSString *got, NSString *wanted, const char *what) {
  if (![got isEqual:wanted]) {
    fprintf(stderr, "FAIL %s: \"%s\", not \"%s\"\n", what, got.UTF8String, wanted.UTF8String);
    failures++;
  }
}

static xpc_connection_t Connect(SRPasteboardHost *host) {
  static NSMutableArray *listeners;
  listeners = listeners ?: [NSMutableArray array];
  dispatch_semaphore_t accepted = dispatch_semaphore_create(0);
  xpc_connection_t listener = xpc_connection_create(NULL, [host valueForKey:@"_q"]);
  xpc_connection_set_event_handler(listener, ^(xpc_object_t peer) {
    if (xpc_get_type(peer) == XPC_TYPE_CONNECTION) {
      [host accept:peer];
      dispatch_semaphore_signal(accepted);
    }
  });
  xpc_connection_activate(listener);
  [listeners addObject:listener];
  xpc_connection_t c = xpc_connection_create_from_endpoint(xpc_endpoint_create(listener));
  xpc_connection_set_event_handler(c, ^(xpc_object_t event) {});
  xpc_connection_activate(c);
  xpc_connection_send_message(c, xpc_dictionary_create(NULL, NULL, 0));
  dispatch_semaphore_wait(accepted, DISPATCH_TIME_FOREVER);
  return c;
}

static xpc_object_t Ask(xpc_connection_t c, const char *op, const char *name, xpc_object_t items) {
  xpc_object_t m = xpc_dictionary_create(NULL, NULL, 0);
  xpc_dictionary_set_string(m, "op", op);
  xpc_dictionary_set_string(m, "name", name);
  xpc_dictionary_set_string(m, "type", NSPasteboardTypeString.UTF8String);
  xpc_dictionary_set_value(m, "items", items);
  xpc_object_t reply = xpc_connection_send_message_with_reply_sync(c, m);
  if (xpc_get_type(reply) != XPC_TYPE_DICTIONARY || xpc_dictionary_get_string(reply, "error")) {
    fprintf(stderr, "FAIL %s %s: %s\n", op, name, xpc_copy_description(reply));
    exit(1);
  }
  return reply;
}
static void Copy(xpc_connection_t c, const char *name, NSString *text) {
  xpc_object_t rep = xpc_dictionary_create(NULL, NULL, 0), item = xpc_array_create(&rep, 1);
  xpc_dictionary_set_string(rep, "type", NSPasteboardTypeString.UTF8String);
  xpc_dictionary_set_data(rep, "data", text.UTF8String, strlen(text.UTF8String));
  Ask(c, "write", name, xpc_array_create(&item, 1));
}
static NSString *Paste(xpc_connection_t c, const char *name) {
  xpc_object_t data = xpc_dictionary_get_value(Ask(c, "data", name, NULL), "data");
  return data ? [[NSString alloc] initWithBytes:xpc_data_get_bytes_ptr(data) length:xpc_data_get_length(data) encoding:NSUTF8StringEncoding] : @"";
}
static NSString *OnMac(NSPasteboardName name) {
  return [[NSPasteboard pasteboardWithName:name] stringForType:NSPasteboardTypeString] ?: @"";
}

int main(void) {
  @autoreleasepool {
    __CFPasteboardStartInProcessServer();
    NSPasteboard *mac = NSPasteboard.generalPasteboard;
    if (mac.changeCount > 1 || mac.pasteboardItems.count) {
      fprintf(stderr, "FAIL this is the user's pasteboard\n");
      return 1;
    }
    [mac clearContents];
    [mac setString:@"user" forType:NSPasteboardTypeString];
    SRPasteboardHost *host = [SRPasteboardHost new];
    [host start];
    pid_t pid = getpid();

    xpc_connection_t hidden = Connect(host), early = Connect(host);
    Expect(Paste(hidden, SRPB_GENERAL), @"", "an app nobody has vouched for reads the Mac's");
    Copy(hidden, SRPB_GENERAL, @"hidden");
    Copy(hidden, SRPB_FIND, @"hidden");
    Copy(hidden, "named", @"hidden");
    Expect(Paste(early, SRPB_GENERAL), @"", "two apps share what is their own");
    [host setPid:pid has:SRPasteboardsMacGeneral];
    Expect(Paste(hidden, SRPB_GENERAL), @"user", "given the Mac's general one");
    [host setPid:pid has:SRPasteboardsOwn];
    Expect(Paste(hidden, SRPB_GENERAL), @"hidden", "its own again");
    [host forgetPid:pid];
    Copy(hidden, SRPB_GENERAL, @"late");
    Expect(Paste(hidden, SRPB_GENERAL), @"late", "a late copy of a hidden app");
    Expect(OnMac(NSPasteboardNameGeneral), @"user", "a hidden app's copy is on the Mac's");
    Expect(OnMac(NSPasteboardNameFind), @"", "a hidden app's search is on the Mac's");
    xpc_connection_cancel(hidden);

    [host setPid:pid has:SRPasteboardsShared];
    Expect(Paste(early, SRPB_GENERAL), @"user", "an app with a window that connected early");
    xpc_connection_t other = Connect(host);
    Copy(early, "named", @"shared");
    Copy(early, SRPB_FIND, @"search");
    Expect(Paste(other, "named"), @"shared", "a named one in another app");
    Expect(OnMac(NSPasteboardNameFind), @"search", "the one for Find");
    Expect(OnMac(@"com.tabonx.skyroom.pboard.named"), @"", "a named one is in pboard");
    [host forgetPid:pid];
    Copy(early, SRPB_GENERAL, @"late");
    Expect(Paste(early, SRPB_GENERAL), @"late", "a late copy of an app with a window");
    Expect(OnMac(NSPasteboardNameGeneral), @"late", "a late copy of an app with a window on the Mac's");
    Expect(Paste(Connect(host), SRPB_GENERAL), @"", "a new app with the pid of one that ended");
  }
  return failures != 0;
}
