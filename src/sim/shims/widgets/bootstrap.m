// bootstrap — where a widget extension would wait for chronod, ours waits for the app that spawned it (widgets.swift).
#import <Foundation/Foundation.h>
#include <objc/runtime.h>
#include <xpc/xpc.h>
#include "common.h"

extern void SRWidgetsAnswer(id exported, NSData *json, void (^reply)(NSData *json, NSString *error));

extern void Bootstrap(id server) __asm__("_$sSo12_EXExtensionC19ExtensionFoundationE9bootstrap4withyAB_tFZ");

// SwiftUI reads a view back from an archive with the decoder registered for its type: it registers its own, and the
// process that shows widgets registers those of WidgetKit.
extern const void *swift_getTypeByMangledNameInContext(const char *name, size_t length, const void *context, const void *const *arguments);
extern const void *swift_conformsToProtocol(const void *type, const void *protocol);
extern const char ArchivableView[] __asm__("_$s7SwiftUI15_ArchivableViewMp");
extern const char ArchivableModifier[] __asm__("_$s7SwiftUI23_ArchivableViewModifierMp");
extern void RegisterView(const void *type, const void *conformance) __asm__("_$s7SwiftUI15_ArchivableViewPAAE15registerDecoderyyFZ");
extern void RegisterModifier(const void *type, const void *conformance) __asm__("_$s7SwiftUI23_ArchivableViewModifierPAAE15registerDecoderyyFZ");

void SRWidgetsRegisterDecoders(void) {
  static const char *const kTypes[] = {
    "9WidgetKit010_AccessoryA10BackgroundV", "9WidgetKit21AnimatingWaveformViewV", "9WidgetKit0A11URLModifierV",
    "9WidgetKit0A15ContentLayerTagV", "9WidgetKit0A31AccentedDesaturatedViewModifierV", "9WidgetKit24_ClockHandRotationEffectV",
    "9WidgetKit25HideViewInCarPlayModifierV", "9WidgetKit26HideViewOnSnapshotModifierV", "9WidgetKit28RevealViewOnSnapshotModifierV",
  };
  for (size_t i = 0; i < sizeof kTypes / sizeof *kTypes; i++) {
    const void *type = swift_getTypeByMangledNameInContext(kTypes[i], strlen(kTypes[i]), NULL, NULL);
    const void *view = type ? swift_conformsToProtocol(type, ArchivableView) : NULL;
    const void *modifier = type ? swift_conformsToProtocol(type, ArchivableModifier) : NULL;
    if (view) {
      RegisterView(type, view);
    } else if (modifier) {
      RegisterModifier(type, modifier);
    }
  }
}

// The action of an App Intent that configures a widget, which the daemon of Shortcuts looks up in what it has indexed of
// the installed apps: it is in the extension's metadata. With no values for its parameters, for their defaults.
@interface NSObject (SRIntents)
- (id)initWithType:(NSInteger)type bundleIdentifier:(NSString *)identifier url:(NSURL *)url;
- (id)initWithMetadataFileURL:(NSURL *)file bundleURL:(NSURL *)bundle effectiveBundleIdentifier:(id)identifier error:(NSError **)error;
- (id)initWithMetadata:(id)metadata bundleIdentifier:(NSString *)identifier parameters:(NSArray *)parameters;
- (NSDictionary<NSString *, id> *)actions;
@end

static id my_linkAction(id self, SEL _cmd, NSString *app, NSString *intent, NSDictionary *parameters, NSError **error) {
  NSBundle *bundle = NSBundle.mainBundle;
  NSURL *file = [bundle.bundleURL URLByAppendingPathComponent:@"Metadata.appintents/extract.actionsdata"];
  id identifier = [[NSClassFromString(@"LNEffectiveBundleIdentifier") alloc] initWithType:0 bundleIdentifier:bundle.bundleIdentifier url:bundle.bundleURL];
  id metadata = [[NSClassFromString(@"LNBundleMetadata") alloc] initWithMetadataFileURL:file bundleURL:bundle.bundleURL effectiveBundleIdentifier:identifier error:error];
  id action = [metadata actions][intent];
  return action ? [[NSClassFromString(@"LNAction") alloc] initWithMetadata:action bundleIdentifier:bundle.bundleIdentifier parameters:@[]] : nil;
}

static void HookShortcuts(void) {
  SEL lookup = NSSelectorFromString(@"linkActionWithAppBundleIdentifier:appIntentIdentifier:serializedParameterStates:error:");
  Method m = class_getInstanceMethod(NSClassFromString(@"VCVoiceShortcutClient"), lookup);
  if (m) {
    method_setImplementation(m, (IMP)my_linkAction);
  }
}

@interface NSObject (SRExtension)
- (BOOL)shouldAcceptConnection:(NSXPCConnection *)connection;
@end

// What the extension exports to a host that connects: to a connection that nothing is sent over.
static id Exported(id server) {
  static NSXPCListener *listener;
  static NSXPCConnection *connection;
  if (!connection) {
    listener = [NSXPCListener anonymousListener];
    connection = [[NSXPCConnection alloc] initWithListenerEndpoint:listener.endpoint];
    [server shouldAcceptConnection:connection];
  }
  return connection.exportedObject;
}

static void Answer(id server, xpc_connection_t peer, xpc_object_t message) {
  size_t size = 0;
  const void *json = xpc_dictionary_get_data(message, "request", &size);
  SRWidgetsAnswer(Exported(server), [NSData dataWithBytes:json length:size], ^(NSData *answer, NSString *error) {
    xpc_object_t reply = xpc_dictionary_create_reply(message);
    if (answer) {
      xpc_dictionary_set_data(reply, "answer", answer.bytes, answer.length);
    } else {
      xpc_dictionary_set_string(reply, "error", error.UTF8String);
    }
    xpc_connection_send_message(peer, reply);
  });
}

static void my_Bootstrap(id server) {
  if (SRProcessRole() != SRRoleExtension) {
    Bootstrap(server);
    return;
  }
  HookShortcuts();
  static xpc_connection_t listener;   // kept: it ends when it is released
  listener = xpc_connection_create(NULL, dispatch_get_main_queue());
  xpc_connection_set_event_handler(listener, ^(xpc_object_t peer) {
    if (xpc_get_type(peer) != XPC_TYPE_CONNECTION) {
      return;
    }
    xpc_connection_set_event_handler(peer, ^(xpc_object_t message) {
      if (xpc_get_type(message) == XPC_TYPE_DICTIONARY) {
        Answer(server, peer, message);
      }
    });
    xpc_connection_activate(peer);
  });
  xpc_connection_activate(listener);
  if (SRHelperCheckIn(listener)) {
    _exit(1);
  }
  for (;;) {
    CFRunLoopRun();
  }
}

__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *new, *old;
} interposers[] = {
  { (const void *)my_Bootstrap, (const void *)Bootstrap },
};
