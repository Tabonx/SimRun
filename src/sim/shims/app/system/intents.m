// intents — the app's App Intents, listed and performed as Shortcuts and Siri do (docs/system.md). They find them through
// Shortcuts' daemon (siriactionsd), which has indexed the installed apps, and connect to the app over XPC. Here they come
// from the app's own Metadata.appintents, and LinkServices, which Shortcuts uses too, performs them within the process.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "app.h"
#import "system/system.h"

enum { kIntentSeconds = 50 };   // less than `simrun intent` waits

// LinkMetadata and LinkServices, which have no headers
@interface NSObject (SRLink)
- (id)initWithType:(NSInteger)type bundleIdentifier:(NSString *)identifier url:(NSURL *)url;   // LNEffectiveBundleIdentifier
- (id)initWithMetadataFileURL:(NSURL *)file bundleURL:(NSURL *)bundle effectiveBundleIdentifier:(id)identifier error:(NSError **)error;   // LNBundleMetadata
- (NSDictionary<NSString *, id> *)actions;
- (NSDictionary<NSString *, id> *)enums;
- (NSArray *)cases;
- (NSArray *)parameters;
- (NSString *)name;
- (BOOL)isOptional;
- (BOOL)openAppWhenRun;
- (NSString *)localizedStringForLocaleIdentifier:(NSString *)locale;   // LNStaticDeferredLocalizedString
- (id)valueType;
- (id)memberValueType;
- (NSString *)enumerationIdentifier;
- (NSString *)typeIdentifier;
- (NSString *)instanceIdentifier;
- (Class)objectClass;
- (id)initWithValue:(id)value valueType:(id)type;   // LNValue
- (id)initWithValues:(NSArray *)values memberValueType:(id)type;
- (id)initWithIdentifier:(id)identifier;   // LNEntity
- (id)initWithIdentifier:(NSString *)identifier value:(id)value;   // LNProperty
- (id)initWithTypeIdentifier:(NSString *)type instanceIdentifier:(NSString *)identifier;   // LNEntityIdentifier
- (id)initWithMetadata:(id)metadata bundleIdentifier:(NSString *)identifier parameters:(NSArray *)parameters;   // LNAction
- (id)initWithEffectiveBundleIdentifier:(id)identifier
                    appBundleIdentifier:(NSString *)app
              processInstanceIdentifier:(id)instance
                  appIntentsEnabledOnly:(BOOL)enabled
                           userIdentity:(id)user
                                  error:(NSError **)error;   // LNInProcessConnection
- (id)initWithAction:(id)action connection:(id)connection options:(id)options;   // LNActionExecutor
- (void)perform;
- (id)output;   // LNSuccessResult
- (id)dialog;
- (NSString *)parameterName;   // LNNeedsValueRequest, LNDisambiguationRequest
- (void)respondWithConfirmation:(BOOL)confirmed;
- (void)respondWithError:(NSError *)error;
- (void)respondWithSuccess;
- (void)setCompletionHandler:(id)handler;
- (void)getResultWithCompletionHandler:(void (^)(id result, NSError *error))handler;   // LNDialog, a CATResult
- (NSArray<NSString *> *)print;
@end

static id SRAppIdentifier(void) {
  NSBundle *app = NSBundle.mainBundle;
  return [[NSClassFromString(@"LNEffectiveBundleIdentifier") alloc] initWithType:0 bundleIdentifier:app.bundleIdentifier url:app.bundleURL];
}

static id SRIntentMetadata(NSString **error) {
  NSURL *app = NSBundle.mainBundle.bundleURL, *file = [app URLByAppendingPathComponent:@"Metadata.appintents/extract.actionsdata"];
  if (![file checkResourceIsReachableAndReturnError:NULL]) {
    *error = @"The app has no App Intents";
    return nil;
  }
  NSError *e = nil;
  id metadata = [[NSClassFromString(@"LNBundleMetadata") alloc] initWithMetadataFileURL:file bundleURL:app effectiveBundleIdentifier:SRAppIdentifier() error:&e];
  if (!metadata) {
    *error = [@"The app's App Intents can't be read: " stringByAppendingString:e.localizedDescription ?: @"their metadata is of an unknown format"];
  }
  return metadata;
}

// ---------------------------------------------------------------- parameters and values
static id SRPrimitive(NSString *type) {
  return [NSClassFromString(@"LNPrimitiveValueType") valueForKey:[type stringByAppendingString:@"ValueType"]];
}

static NSArray<NSString *> *SREnumCases(id metadata, id type) {
  return [[[metadata enums][[type enumerationIdentifier]] cases] valueForKey:@"identifier"];
}

static NSString *SRTypeName(id type, id metadata) {
  if ([type isKindOfClass:NSClassFromString(@"LNArrayValueType")]) {
    return [NSString stringWithFormat:@"[%@]", SRTypeName([type memberValueType], metadata)];
  }
  if ([type isKindOfClass:NSClassFromString(@"LNEntityValueType")]) {
    return [type valueForKey:@"identifier"];
  }
  if ([type isKindOfClass:NSClassFromString(@"LNLinkEnumerationValueType")]) {
    return [SREnumCases(metadata, type) componentsJoinedByString:@" | "];
  }
  for (NSString *name in @[ @"string", @"bool", @"int", @"double", @"date", @"dateComponents", @"URL", @"attributedString", @"placemark" ]) {
    if ([SRPrimitive(name) isEqual:type]) {
      return name;
    }
  }
  return [type description];
}

static id SRDate(NSString *text) {
  NSISO8601DateFormatter *f = [NSISO8601DateFormatter new];
  id date = [f dateFromString:text];
  if (!date) {
    f.formatOptions |= NSISO8601DateFormatWithFractionalSeconds;
    date = [f dateFromString:text];
  }
  return date;
}

// The LNValue for JSON of `type`, or nil.
static id SRIntentValue(id json, id type, id metadata) {
  BOOL number = [type objectClass] == NSNumber.class, list = [type isKindOfClass:NSClassFromString(@"LNArrayValueType")];
  if ([json isKindOfClass:NSString.class] && (number || list)) {   // from the command line, which has only text
    json = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:NSJSONReadingFragmentsAllowed error:NULL];
  }
  if (list) {
    if (![json isKindOfClass:NSArray.class]) {
      return nil;
    }
    NSMutableArray *values = [NSMutableArray array];
    for (id item in json) {
      id value = SRIntentValue(item, [type memberValueType], metadata);
      if (!value) {
        return nil;
      }
      [values addObject:value];
    }
    return [[NSClassFromString(@"LNValue") alloc] initWithValues:values memberValueType:[type memberValueType]];
  }
  id value = json;
  if ([type isKindOfClass:NSClassFromString(@"LNEntityValueType")]) {
    id identifier = [json isKindOfClass:NSDictionary.class] ? json[@"id"] : json;   // as performing an intent returns it, too
    if (![identifier isKindOfClass:NSString.class]) {
      return nil;
    }
    identifier = [[NSClassFromString(@"LNEntityIdentifier") alloc] initWithTypeIdentifier:[type valueForKey:@"identifier"] instanceIdentifier:identifier];
    value = [[NSClassFromString(@"LNEntity") alloc] initWithIdentifier:identifier];
  } else if ([type isKindOfClass:NSClassFromString(@"LNLinkEnumerationValueType")]) {
    value = [SREnumCases(metadata, type) containsObject:json] ? json : nil;
  } else if ([json isKindOfClass:NSString.class] && [type isEqual:SRPrimitive(@"date")]) {
    value = SRDate(json);
  } else if ([json isKindOfClass:NSString.class] && [type isEqual:SRPrimitive(@"URL")]) {
    value = [NSURL URLWithString:json];
  } else if ([json isKindOfClass:NSNumber.class] && [type isEqual:SRPrimitive(@"bool")] != (CFGetTypeID((__bridge CFTypeRef)json) == CFBooleanGetTypeID())) {
    return nil;
  }
  return [value isKindOfClass:[type objectClass]] ? [[NSClassFromString(@"LNValue") alloc] initWithValue:value valueType:type] : nil;
}

static id SRPlain(id value) {
  if ([value isKindOfClass:NSClassFromString(@"LNValue")]) {
    return SRPlain([value valueForKey:@"value"]);
  }
  if (!value || [value isKindOfClass:NSString.class] || [value isKindOfClass:NSNumber.class]) {
    return value;
  }
  if ([value isKindOfClass:NSArray.class]) {
    NSMutableArray *items = [NSMutableArray array];
    for (id item in value) {
      [items addObject:SRPlain(item) ?: NSNull.null];
    }
    return items;
  }
  if ([value isKindOfClass:NSDate.class]) {
    return [[NSISO8601DateFormatter new] stringFromDate:value];
  }
  if ([value isKindOfClass:NSURL.class]) {
    return [value absoluteString];
  }
  if ([value isKindOfClass:NSClassFromString(@"LNEntity")]) {
    NSMutableDictionary *entity = [NSMutableDictionary dictionary];
    for (id property in [value valueForKey:@"properties"]) {
      entity[[property valueForKey:@"identifier"]] = SRPlain([property valueForKey:@"value"]);
    }
    id identifier = [value valueForKey:@"identifier"];
    entity[@"type"] = [identifier typeIdentifier];
    entity[@"id"] = [identifier instanceIdentifier];
    return entity;
  }
  return [value description];
}

static void SRSaid(id dialog, void (^done)(NSString *text)) {
  if (!dialog) {
    done(nil);
    return;
  }
  [dialog getResultWithCompletionHandler:^(id result, NSError *error) {
    done([[result print] componentsJoinedByString:@"\n"]);
  }];
}

// ---------------------------------------------------------------- performing
// What Shortcuts does while an intent runs: LNActionExecutor's delegate.
@interface SRIntentRun : NSObject
@property(nonatomic, copy) SRSystemReply reply;
@property(nonatomic) id executor;
@end

@implementation SRIntentRun
- (void)finish:(id)value error:(NSString *)error {
  dispatch_async(dispatch_get_main_queue(), ^{
    if (self.reply) {
      self.reply(value, error);
    }
    self.reply = nil;
    self.executor = nil;
  });
}
- (void)executor:(id)executor didCompleteExecutionWithResult:(id)result error:(NSError *)error {
  if (!result) {
    NSString *why = [error.userInfo[NSUnderlyingErrorKey] ?: error localizedDescription];
    [self finish:nil error:[@"The intent failed: " stringByAppendingString:why ?: @"it doesn't say why"]];
    return;
  }
  id output = [result output];
  SRSaid([output dialog], ^(NSString *text) {
    NSMutableDictionary *answer = [NSMutableDictionary dictionary];
    answer[@"value"] = SRPlain([output valueForKey:@"value"]);
    answer[@"dialog"] = text;
    [self finish:answer error:nil];
  });
}
- (void)executor:(id)executor needsConfirmationWithRequest:(id)request {
  [request respondWithConfirmation:YES];
}
- (void)executor:(id)executor needsActionConfirmationWithRequest:(id)request {
  [request respondWithConfirmation:YES];
}
- (void)refuse:(id)request {
  SRSaid([request dialog], ^(NSString *text) {
    NSString *why = [NSString stringWithFormat:@"it asks for the parameter %@%@", [request parameterName], text ? [@": " stringByAppendingString:text] : @""];
    [request respondWithError:[NSError errorWithDomain:@"SimRun" code:1 userInfo:@{ NSLocalizedDescriptionKey: why }]];
  });
}
- (void)executor:(id)executor needsValueWithRequest:(id)request {
  [self refuse:request];
}
- (void)executor:(id)executor needsDisambiguationWithRequest:(id)request {
  [self refuse:request];
}
@end

// Opening the app is left to a daemon's entitlement and FrontBoard.
static void sr_requestContinueInApp(id self, SEL _cmd, id request, id completion) {
  [request setCompletionHandler:completion];
  dispatch_async(dispatch_get_main_queue(), ^{
    SRDeliverAction(nil, YES, ^{
      [request respondWithSuccess];
    });
  });
}
static BOOL sr_validateEntitlement(id self, SEL _cmd, id entitlement, id validator) {
  return YES;
}
static BOOL sr_no(id self, SEL _cmd) {
  return NO;
}
static void SRPrepare(void) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    SRInstallApplicationRecord();   // AppIntents looks for the app's types only if it has one
    Method validate = class_getClassMethod(NSClassFromString(@"LNEntitlementsValidator"), NSSelectorFromString(@"validateEntitlement:forCurrentTaskWithValidator:"));
    Method open = class_getInstanceMethod(NSClassFromString(@"LNActionExecutor"), NSSelectorFromString(@"requestContinueInApp:completionHandler:"));
    if (validate && open) {
      method_setImplementation(validate, (IMP)sr_validateEntitlement);
      method_setImplementation(open, (IMP)sr_requestContinueInApp);
    }
  });
}

static void SRPerformIntent(NSDictionary *args, SRSystemReply reply) {
  NSString *problem = nil;
  id metadata = SRIntentMetadata(&problem), intent = [metadata actions][args[@"name"] ?: @""];
  if (!intent) {
    NSArray *names = [[metadata actions].allKeys sortedArrayUsingSelector:@selector(compare:)];
    reply(nil, problem ?: [NSString stringWithFormat:@"The app has no App Intent %@, only %@", args[@"name"], [names componentsJoinedByString:@", "]]);
    return;
  }
  NSMutableDictionary *given = [args[@"parameters"] ?: @{} mutableCopy];
  NSMutableArray *parameters = [NSMutableArray array];
  for (id p in [intent parameters]) {
    id json = given[[p name]];
    [given removeObjectForKey:[p name]];
    if (!json || json == NSNull.null) {
      continue;   // the intent has a default for it, or asks
    }
    id value = SRIntentValue(json, [p valueType], metadata);
    if (!value) {
      reply(nil, [NSString stringWithFormat:@"%@ isn't a value of %@: %@", json, [p name], SRTypeName([p valueType], metadata)]);
      return;
    }
    [parameters addObject:[[NSClassFromString(@"LNProperty") alloc] initWithIdentifier:[p name] value:value]];
  }
  if (given.count) {
    reply(nil, [NSString stringWithFormat:@"%@ has no parameter %@", args[@"name"], given.allKeys.firstObject]);
    return;
  }
  SRPrepare();
  NSString *app = NSBundle.mainBundle.bundleIdentifier;
  id action = [[NSClassFromString(@"LNAction") alloc] initWithMetadata:intent bundleIdentifier:app parameters:parameters];
  NSError *error = nil;
  id connection = [[NSClassFromString(@"LNInProcessConnection") alloc] initWithEffectiveBundleIdentifier:SRAppIdentifier()
                                                                                     appBundleIdentifier:app
                                                                               processInstanceIdentifier:nil
                                                                                   appIntentsEnabledOnly:NO
                                                                                            userIdentity:nil
                                                                                                   error:&error];
  if (!connection) {
    reply(nil, [@"App Intents can't run: " stringByAppendingString:error.localizedDescription ?: @"no connection"]);
    return;
  }
  SRIntentRun *run = [SRIntentRun new];
  run.reply = reply;
  run.executor = [[NSClassFromString(@"LNActionExecutor") alloc] initWithAction:action connection:connection options:[NSClassFromString(@"LNActionExecutorOptions") new]];
  [run.executor setValue:run forKey:@"delegate"];
  [run.executor perform];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kIntentSeconds * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    [run finish:nil error:[NSString stringWithFormat:@"The intent didn't finish in %d s", kIntentSeconds]];
  });
}

static void SRListIntents(SRSystemReply reply) {
  NSString *problem = nil;
  id metadata = SRIntentMetadata(&problem);
  if (!metadata) {
    reply(nil, problem);
    return;
  }
  NSString *locale = NSLocale.currentLocale.localeIdentifier;
  NSMutableArray *intents = [NSMutableArray array];
  for (NSString *name in [[metadata actions].allKeys sortedArrayUsingSelector:@selector(compare:)]) {
    id intent = [metadata actions][name];
    NSMutableArray *parameters = [NSMutableArray array];
    for (id p in [intent parameters]) {
      [parameters addObject:@{ @"name": [p name], @"type": SRTypeName([p valueType], metadata), @"optional": @([p isOptional]) }];
    }
    [intents addObject:@{ @"name": name, @"title": [[intent valueForKey:@"title"] localizedStringForLocaleIdentifier:locale] ?: name,
                          @"opensApp": @([intent openAppWhenRun]), @"parameters": parameters }];
  }
  reply(@{ @"intents": intents }, nil);
}

void SRIntentsStart(void) {
  // AppIntents would ask Shortcuts' indexer (linkd) which types the app has. Without it, it reads the app's metadata.
  Method viaXPC = class_getClassMethod(NSClassFromString(@"LNFeatureFlags"), NSSelectorFromString(@"isAppMetadataViaXPCEnabled"));
  if (viaXPC) {
    method_setImplementation(viaXPC, (IMP)sr_no);
  }
  SRSystemOn(@"intents", ^(NSDictionary *args, SRSystemReply reply) {
    SRListIntents(reply);
  });
  SRSystemOn(@"intent", ^(NSDictionary *args, SRSystemReply reply) {
    SRPerformIntent(args, reply);
  });
}
