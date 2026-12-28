// intents — the app's App Intents, listed and performed as Shortcuts and Siri do (docs/system.md). They find them through
// Shortcuts' daemon (siriactionsd), which has indexed the installed apps, and connect to the app over XPC. Here they come
// from the app's own Metadata.appintents, and LinkServices, which Shortcuts uses too, performs them within the process.
#import <UIKit/UIKit.h>
#import "hook.h"
#import <objc/runtime.h>
#import "app.h"
#import "system/system.h"

enum {
  kIntentSeconds = 50,   // less than `simrun intent` waits
  kListed = 20,   // entities an error lists
  kSearchableOptions = 2,   // LNActionParameterMetadata's dynamicOptionsSupport
  kStringQuery = 1 << 2,   // LNQueryMetadata's capabilities: an EntityStringQuery
};

// LinkMetadata and LinkServices, which have no headers
@interface NSObject (SRLink)
- (id)initWithType:(NSInteger)type bundleIdentifier:(NSString *)identifier url:(NSURL *)url;   // LNEffectiveBundleIdentifier
- (id)initWithMetadataFileURL:(NSURL *)file bundleURL:(NSURL *)bundle effectiveBundleIdentifier:(id)identifier error:(NSError **)error;   // LNBundleMetadata
- (NSDictionary<NSString *, id> *)actions;
- (NSString *)appIntentIdentifier;   // INAppIntent
- (NSDictionary<NSString *, id> *)enums;
- (NSDictionary<NSString *, id> *)entities;
- (NSDictionary<NSString *, id> *)queries;
- (BOOL)defaultQueryForEntity;   // LNQueryMetadata
- (NSUInteger)capabilities;
- (NSArray *)cases;
- (NSArray *)parameters;
- (NSString *)name;
- (BOOL)isOptional;
- (BOOL)openAppWhenRun;
- (NSString *)localizedStringForLocaleIdentifier:(NSString *)locale;   // LNStaticDeferredLocalizedString
- (id)valueType;
- (id)memberValueType;
- (NSArray *)memberValueTypes;   // LNAlternativeValueType, a @UnionValue
- (BOOL)hasDynamicOptions;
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
- (id)initWithEntityIdentifiers:(NSArray *)identifiers;   // LNEntityQueryRequestType
- (id)initWithQueryString:(NSString *)text;   // LNStringQueryRequestType
- (id)initWithEntityMetadata:(id)entity;   // LNQueryRequestDefaultQueryTarget
- (id)initWithQueryType:(id)type target:(id)target options:(id)options;   // LNConfigurableQueryRequest
- (void)performConfigurableQuery:(id)request completionHandler:(void (^)(id output, NSError *error))handler;
- (void)fetchOptionsForAction:(id)action
               actionMetadata:(id)intent
            parameterMetadata:(id)parameter
                   searchTerm:(NSString *)text
             localeIdentifier:(NSString *)locale
            completionHandler:(void (^)(id result, NSError *error))handler;
- (NSArray *)sections;   // LNDynamicOptionsResult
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
  if ([type isKindOfClass:NSClassFromString(@"LNAlternativeValueType")]) {
    NSMutableArray *names = [NSMutableArray array];
    for (id member in [type memberValueTypes]) {
      [names addObject:SRTypeName(member, metadata)];
    }
    return [names componentsJoinedByString:@" | "];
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

// What the system shows for a value: its title and subtitle, or nil.
static NSDictionary *SRDisplay(id value) {
  id shown = [value valueForKey:@"displayRepresentation"];
  NSString *locale = NSLocale.currentLocale.localeIdentifier;
  NSMutableDictionary *display = [NSMutableDictionary dictionary];
  display[@"title"] = [[shown valueForKey:@"title"] localizedStringForLocaleIdentifier:locale];
  display[@"subtitle"] = [[shown valueForKey:@"subtitle"] localizedStringForLocaleIdentifier:locale];
  return display.count ? display : nil;
}

static id SRPlain(id value) {
  if ([value isKindOfClass:NSClassFromString(@"LNValue")]) {
    id plain = SRPlain([value valueForKey:@"value"]);
    if ([[value valueForKey:@"value"] isKindOfClass:NSClassFromString(@"LNEntity")]) {
      plain[@"display"] = SRDisplay(value);
    }
    return plain;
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

// An intent and the values given for its parameters. It waits for the app's queries, on a thread of its own: they may need
// the main one.
@interface SRIntentCall : NSObject
@property(nonatomic) id metadata;
@property(nonatomic) id intent;   // LNActionMetadata
@property(nonatomic) id connection;
@property(nonatomic) NSMutableArray *parameters;   // LNProperty, those given
@property(nonatomic) dispatch_time_t end;
@property(nonatomic) NSString *problem;   // the first thing that went wrong
@end

@implementation SRIntentCall
- (id)action {
  return [[NSClassFromString(@"LNAction") alloc] initWithMetadata:self.intent bundleIdentifier:NSBundle.mainBundle.bundleIdentifier parameters:self.parameters];
}

// The outcome of `ask`, or nil and a problem.
- (id)wait:(void (^)(void (^handler)(id result, NSError *error)))ask {
  __block id outcome = nil;
  __block NSError *failure = nil;
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
  ask(^(id result, NSError *error) {
    outcome = result;
    failure = error;
    dispatch_semaphore_signal(done);
  });
  if (dispatch_semaphore_wait(done, self.end)) {
    self.problem = self.problem ?: [NSString stringWithFormat:@"The app's query didn't finish in %d s", kIntentSeconds];
    return nil;
  }
  if (!outcome) {
    self.problem = self.problem ?: [@"The app's query failed: " stringByAppendingString:failure.localizedDescription ?: @"it doesn't say why"];
  }
  return outcome;
}

// The LNValues that the default query of an entity's type finds.
- (NSArray *)query:(id)request ofType:(id)type {
  id entity = [self.metadata entities][[type valueForKey:@"identifier"]];
  if (!entity) {
    self.problem = self.problem ?: [@"The app's App Intents don't describe " stringByAppendingString:[type valueForKey:@"identifier"]];
    return nil;
  }
  id target = [[NSClassFromString(@"LNQueryRequestDefaultQueryTarget") alloc] initWithEntityMetadata:entity];
  id query = [[NSClassFromString(@"LNConfigurableQueryRequest") alloc] initWithQueryType:request target:target options:[NSClassFromString(@"LNQueryRequestOptions") new]];
  id output = [self wait:^(void (^handler)(id, NSError *)) {
    [self.connection performConfigurableQuery:query completionHandler:handler];
  }];
  return [[output valueForKey:@"value"] valueForKey:@"value"];
}

- (id)entity:(NSString *)identifier ofType:(id)type {
  id wanted = [[NSClassFromString(@"LNEntityIdentifier") alloc] initWithTypeIdentifier:[type valueForKey:@"identifier"] instanceIdentifier:identifier];
  return [self query:[[NSClassFromString(@"LNEntityQueryRequestType") alloc] initWithEntityIdentifiers:@[ wanted ]] ofType:type].firstObject;
}

// What the picker of a parameter lists, or finds for `text`, as LNValues.
- (NSArray *)options:(id)parameter text:(NSString *)text {
  NSMutableArray *found = [NSMutableArray array];
  void (^add)(NSArray *, BOOL) = ^(NSArray *values, BOOL searched) {
    for (id value in values) {
      if (!text || searched || [SRDisplay(value)[@"title"] localizedStandardContainsString:text]) {
        [found addObject:value];
      }
    }
  };
  BOOL either = [[parameter valueType] isKindOfClass:NSClassFromString(@"LNAlternativeValueType")];
  if (!either && ![parameter hasDynamicOptions] && ![[parameter valueType] isKindOfClass:NSClassFromString(@"LNLinkEnumerationValueType")]) {
    self.problem = [NSString stringWithFormat:@"%@ has no picker: %@", [parameter name], SRTypeName([parameter valueType], self.metadata)];
    return nil;
  }
  if (!either) {
    id result = [self wait:^(void (^handler)(id, NSError *)) {
      [self.connection fetchOptionsForAction:self.action
                              actionMetadata:self.intent
                           parameterMetadata:parameter
                                  searchTerm:text
                            localeIdentifier:NSLocale.currentLocale.localeIdentifier
                           completionHandler:handler];
    }];
    for (id section in [result sections]) {
      add([[section valueForKey:@"options"] valueForKey:@"value"], [[parameter valueForKey:@"dynamicOptionsSupport"] integerValue] == kSearchableOptions);
    }
    return found;
  }
  for (id type in [[parameter valueType] memberValueTypes]) {   // iOS asks which of them first
    if ([type isKindOfClass:NSClassFromString(@"LNEntityValueType")]) {
      BOOL searches = NO;
      for (id query in text ? [self.metadata queries].allValues : @[]) {
        BOOL its = [query defaultQueryForEntity] && [[query valueForKey:@"entityType"] isEqual:[type valueForKey:@"identifier"]];
        searches = searches || (its && ([query capabilities] & kStringQuery));
      }
      add([self query:searches ? [[NSClassFromString(@"LNStringQueryRequestType") alloc] initWithQueryString:text]
                               : [NSClassFromString(@"LNSuggestedEntitiesQueryRequestType") new] ofType:type], searches);
    }
  }
  return found;
}

// The only entity `text` finds, or nil and what there is.
- (id)search:(id)parameter text:(NSString *)text {
  NSArray *found = [self options:parameter text:text];
  if (found.count == 1 || self.problem) {
    return found.firstObject;
  }
  NSArray *listed = found.count ? found : [self options:parameter text:nil];
  NSMutableArray *lines = [NSMutableArray array];
  for (id value in [listed subarrayWithRange:NSMakeRange(0, MIN(listed.count, kListed))]) {
    NSDictionary *display = SRDisplay(value);
    NSMutableArray *shown = [NSMutableArray array];
    for (NSString *key in @[ @"title", @"subtitle" ]) {
      if (display[key]) {
        [shown addObject:display[key]];
      }
    }
    [lines addObject:[NSString stringWithFormat:@"%@ (%@)", SRPlain(value)[@"id"], [shown componentsJoinedByString:@", "]]];
  }
  if (listed.count > kListed) {
    [lines addObject:[NSString stringWithFormat:@"and %lu more", (unsigned long)(listed.count - kListed)]];
  }
  NSString *all = [lines componentsJoinedByString:@"; "];
  if (found.count) {
    self.problem = [NSString stringWithFormat:@"%@ matches several for %@, give an id: %@", text, [parameter name], all];
  } else {
    NSString *shown = listed.count ? [@", its picker shows: " stringByAppendingString:all] : @"";
    self.problem = [NSString stringWithFormat:@"%@ is no id for %@ and matches nothing%@", text, [parameter name], shown];
  }
  return nil;
}

// The entity whose id `json` is, or the one its text finds, for a parameter of `type`: an entity's, or a union.
- (id)chosen:(id)json ofType:(id)type parameter:(id)parameter {
  BOOL entities = NO;
  id value = nil, identifier = [json isKindOfClass:NSDictionary.class] ? json[@"id"] : json;   // as performing an intent returns it, too
  for (id member in [type isKindOfClass:NSClassFromString(@"LNAlternativeValueType")] ? [type memberValueTypes] : @[ type ]) {
    if (![member isKindOfClass:NSClassFromString(@"LNEntityValueType")]) {
      value = value ?: [self value:json ofType:member parameter:parameter];
      continue;
    }
    entities = YES;
    NSString *given = [json isKindOfClass:NSDictionary.class] ? json[@"type"] : nil;
    if (!value && [identifier isKindOfClass:NSString.class] && (!given || [given isEqual:[member valueForKey:@"identifier"]])) {
      value = [self entity:identifier ofType:member];
    }
  }
  if (!value && entities && json == identifier && [json isKindOfClass:NSString.class]) {
    self.problem = nil;   // a query may throw at what isn't an id
    value = [self search:parameter text:json];
  }
  if (value) {
    self.problem = nil;
  }
  return value;
}

// The LNValue for JSON of `type`, or nil.
- (id)value:(id)json ofType:(id)type parameter:(id)parameter {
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
      id value = [self value:item ofType:[type memberValueType] parameter:parameter];
      if (!value) {
        return nil;
      }
      [values addObject:value];
    }
    return [[NSClassFromString(@"LNValue") alloc] initWithValues:values memberValueType:[type memberValueType]];
  }
  if ([type isKindOfClass:NSClassFromString(@"LNEntityValueType")] || [type isKindOfClass:NSClassFromString(@"LNAlternativeValueType")]) {
    return [self chosen:json ofType:type parameter:parameter];
  }
  id value = json;
  if ([type isKindOfClass:NSClassFromString(@"LNLinkEnumerationValueType")]) {
    value = [SREnumCases(self.metadata, type) containsObject:json] ? json : nil;
  } else if ([json isKindOfClass:NSString.class] && [type isEqual:SRPrimitive(@"date")]) {
    value = SRDate(json);
  } else if ([json isKindOfClass:NSString.class] && [type isEqual:SRPrimitive(@"URL")]) {
    value = [NSURL URLWithString:json];
  } else if ([json isKindOfClass:NSNumber.class] && [type isEqual:SRPrimitive(@"bool")] != (CFGetTypeID((__bridge CFTypeRef)json) == CFBooleanGetTypeID())) {
    return nil;
  }
  return [value isKindOfClass:[type objectClass]] ? [[NSClassFromString(@"LNValue") alloc] initWithValue:value valueType:type] : nil;
}

- (void)take:(NSDictionary *)given {
  self.parameters = [NSMutableArray array];
  for (id p in [self.intent parameters]) {
    id json = given[[p name]];
    if (!json || json == NSNull.null) {
      continue;   // the intent has a default for it, or asks
    }
    id value = [self value:json ofType:[p valueType] parameter:p];
    if (!value) {
      self.problem = self.problem ?: [NSString stringWithFormat:@"%@ isn't a value of %@: %@", json, [p name], SRTypeName([p valueType], self.metadata)];
      return;
    }
    [self.parameters addObject:[[NSClassFromString(@"LNProperty") alloc] initWithIdentifier:[p name] value:value]];
  }
}
@end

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

// ---------------------------------------------------------------- in a widget extension
// The configuration intent of a widget gets its action from Shortcuts' daemon. With no values, for the intent's defaults.
static id sr_linkAction(id self, SEL _cmd) {
  NSString *intent = [self appIntentIdentifier], *problem = nil;
  id action = [SRIntentMetadata(&problem) actions][intent];
  if (!action) {
    SYSLOG("the widget isn't configured: %s", (problem ?: [intent stringByAppendingString:@" isn't in the extension's metadata"]).UTF8String);
    return nil;
  }
  return [[NSClassFromString(@"LNAction") alloc] initWithMetadata:action bundleIdentifier:NSBundle.mainBundle.bundleIdentifier parameters:@[]];
}
void SRExtensionIntents(void) {
  Method m = SRMethod(NSClassFromString(@"INAppIntent"), NSSelectorFromString(@"linkAction"), "@@:");
  if (m) {
    method_setImplementation(m, (IMP)sr_linkAction);
  }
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
    Method validate = SRMethod(object_getClass(NSClassFromString(@"LNEntitlementsValidator")), NSSelectorFromString(@"validateEntitlement:forCurrentTaskWithValidator:"), "B@:@@");
    Method open = SRMethod(NSClassFromString(@"LNActionExecutor"), NSSelectorFromString(@"requestContinueInApp:completionHandler:"), "v@:@@?");
    if (validate && open) {
      method_setImplementation(validate, (IMP)sr_validateEntitlement);
      method_setImplementation(open, (IMP)sr_requestContinueInApp);
    }
  });
}

// Finds the intent args[@"name"] with args[@"parameters"], for `ready` on a thread of its own.
static void SRCallIntent(NSDictionary *args, SRSystemReply reply, void (^ready)(SRIntentCall *call)) {
  NSString *problem = nil;
  SRIntentCall *call = [SRIntentCall new];
  call.metadata = SRIntentMetadata(&problem);
  call.intent = [call.metadata actions][args[@"name"] ?: @""];
  if (!call.intent) {
    NSArray *names = [[call.metadata actions].allKeys sortedArrayUsingSelector:@selector(compare:)];
    reply(nil, problem ?: [NSString stringWithFormat:@"The app has no App Intent %@, only %@", args[@"name"], [names componentsJoinedByString:@", "]]);
    return;
  }
  NSArray *known = [[call.intent parameters] valueForKey:@"name"];
  NSMutableArray *names = [NSMutableArray arrayWithArray:[args[@"parameters"] allKeys] ?: @[]];
  if (args[@"parameter"]) {
    [names addObject:args[@"parameter"]];
  }
  for (NSString *name in names) {
    if (![known containsObject:name]) {
      reply(nil, [NSString stringWithFormat:@"%@ has no parameter %@", args[@"name"], name]);
      return;
    }
  }
  SRPrepare();
  NSError *error = nil;
  call.connection = [[NSClassFromString(@"LNInProcessConnection") alloc] initWithEffectiveBundleIdentifier:SRAppIdentifier()
                                                                                       appBundleIdentifier:NSBundle.mainBundle.bundleIdentifier
                                                                                 processInstanceIdentifier:nil
                                                                                     appIntentsEnabledOnly:NO
                                                                                              userIdentity:nil
                                                                                                     error:&error];
  if (!call.connection) {
    reply(nil, [@"App Intents can't run: " stringByAppendingString:error.localizedDescription ?: @"no connection"]);
    return;
  }
  call.end = dispatch_time(DISPATCH_TIME_NOW, kIntentSeconds * NSEC_PER_SEC);
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    [call take:args[@"parameters"]];
    if (call.problem) {
      reply(nil, call.problem);
    } else {
      ready(call);
    }
  });
}

static void SRPerformIntent(NSDictionary *args, SRSystemReply reply) {
  SRCallIntent(args, reply, ^(SRIntentCall *call) {
    SRIntentRun *run = [SRIntentRun new];
    run.reply = reply;
    run.executor = [[NSClassFromString(@"LNActionExecutor") alloc] initWithAction:call.action
                                                                       connection:call.connection
                                                                          options:[NSClassFromString(@"LNActionExecutorOptions") new]];
    [run.executor setValue:run forKey:@"delegate"];
    dispatch_async(dispatch_get_main_queue(), ^{
      [run.executor perform];
    });
    dispatch_after(call.end, dispatch_get_main_queue(), ^{
      [run finish:nil error:[NSString stringWithFormat:@"The intent didn't finish in %d s", kIntentSeconds]];
    });
  });
}

static void SRListOptions(NSDictionary *args, SRSystemReply reply) {
  SRCallIntent(args, reply, ^(SRIntentCall *call) {
    NSArray *parameters = (NSArray *)[call.intent parameters];
    NSUInteger at = [[parameters valueForKey:@"name"] indexOfObject:args[@"parameter"] ?: @""];
    if (at == NSNotFound) {
      reply(nil, @"Which parameter's options?");
      return;
    }
    NSMutableArray *options = [NSMutableArray array];
    for (id value in [call options:parameters[at] text:args[@"text"]]) {
      NSMutableDictionary *option = [SRDisplay(value) ?: @{} mutableCopy];
      id plain = SRPlain(value);
      option[@"value"] = [plain isKindOfClass:NSDictionary.class] ? plain[@"id"] : plain;
      [options addObject:option];
    }
    reply(call.problem ? nil : @{ @"options": options }, call.problem);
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
  Class flags = object_getClass(NSClassFromString(@"LNFeatureFlags"));
  Method viaXPC = flags ? SRMethod(flags, NSSelectorFromString(@"isAppMetadataViaXPCEnabled"), "B@:") : NULL;
  if (viaXPC) {
    method_setImplementation(viaXPC, (IMP)sr_no);
  }
  SRSystemOn(@"intents", ^(NSDictionary *args, SRSystemReply reply) {
    SRListIntents(reply);
  });
  SRSystemOn(@"intent", ^(NSDictionary *args, SRSystemReply reply) {
    SRPerformIntent(args, reply);
  });
  SRSystemOn(@"intent-options", ^(NSDictionary *args, SRSystemReply reply) {
    SRListOptions(args, reply);
  });
}
