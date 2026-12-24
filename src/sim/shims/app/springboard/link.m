// link — what the app and its SpringBoard ask of each other: an operation (system/system.h) that the other one performs.
// Its arguments are plist values, but for "actions", a set of BSAction for UIKit.
#import "springboard.h"
#include <dlfcn.h>

static NSData *Encode(id value) {
  return value ? [NSPropertyListSerialization dataWithPropertyList:value format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL] : nil;
}
static id Decode(xpc_object_t message, const char *key) {
  size_t size = 0;
  const void *bytes = xpc_dictionary_get_data(message, key, &size);
  return bytes ? [NSPropertyListSerialization propertyListWithData:[NSData dataWithBytes:bytes length:size] options:0 format:NULL error:NULL] : nil;
}

static void EncodeActions(NSSet *actions, xpc_object_t message) {
  void (*encode)(NSSet *, xpc_object_t, const char *) = dlsym(RTLD_DEFAULT, "BSSerializeSetOfBSXPCEncodableObjectsToXPCDictionaryWithKey");
  if (actions.count && encode) {
    encode(actions, message, "actions");
  }
}
static NSSet *DecodeActions(xpc_object_t message) {
  CFTypeRef (*decode)(xpc_object_t, const char *) = dlsym(RTLD_DEFAULT, "BSCreateDeserializedSetOfBSXPCEncodableObjectsFromXPCDictionaryWithKey");
  return decode && xpc_dictionary_get_value(message, "actions") ? CFBridgingRelease(decode(message, "actions")) : nil;
}

void SRLinkAsk(xpc_connection_t peer, NSString *operation, NSDictionary *args, SRSystemReply reply) {
  NSMutableDictionary *values = [args mutableCopy];
  values[@"actions"] = nil;
  NSData *data = Encode(values);
  xpc_object_t message = xpc_dictionary_create(NULL, NULL, 0);
  xpc_dictionary_set_string(message, "operation", operation.UTF8String);
  xpc_dictionary_set_data(message, "args", data.bytes, data.length);
  EncodeActions(args[@"actions"], message);
  xpc_connection_send_message_with_reply(peer, message, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(xpc_object_t answer) {
    if (xpc_get_type(answer) != XPC_TYPE_DICTIONARY) {
      reply(nil, @"SpringBoard ended before it answered");
      return;
    }
    const char *error = xpc_dictionary_get_string(answer, "error");
    reply(Decode(answer, "value"), error ? @(error) : nil);
  });
}

void SRLinkPerform(xpc_connection_t peer, xpc_object_t message) {
  xpc_object_t answer = xpc_dictionary_create_reply(message);
  NSMutableDictionary *args = [Decode(message, "args") mutableCopy];
  args[@"actions"] = DecodeActions(message);
  SRSystemPerform(@(xpc_dictionary_get_string(message, "operation")), args, ^(id value, NSString *error) {
    NSData *data = Encode(value);
    if (data) {
      xpc_dictionary_set_data(answer, "value", data.bytes, data.length);
    }
    if (error) {
      xpc_dictionary_set_string(answer, "error", error.UTF8String);
    }
    xpc_connection_send_message(peer, answer);
  });
}
