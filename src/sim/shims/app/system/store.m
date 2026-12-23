// store — purchases from a .storekit file, as Xcode tests them (docs/system.md). The runtime's own storekitd plays the
// App Store, and StoreKitTest.framework's SKTestSession tells it what to sell and what to do, here from the app itself.
// storekitd keeps the file and the transactions of an app, so they outlive its process.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <signal.h>
#import "app.h"
#import "system/system.h"

@interface NSObject (SRStoreKitTest)
- (id)initWithContentsOfURL:(NSURL *)url error:(NSError **)error;
- (id)_synchronousRemoteObjectProxy;
- (void)configurationDataForBundleID:(NSString *)identifier completion:(void (^)(NSData *data, NSError *error))completion;
- (void)removeConfigurationForBundleID:(NSString *)identifier completion:(void (^)(NSError *error))completion;
- (void)resetToDefaultState;
- (void)setDisableDialogs:(BOOL)disable;
- (BOOL)askToBuyEnabled;
- (void)setAskToBuyEnabled:(BOOL)enabled;
- (void)setFailTransactionsEnabled:(BOOL)enabled;
- (void)clearTransactions;
- (NSArray *)allTransactions;
- (NSString *)productIdentifier;
- (NSDate *)purchaseDate;
- (NSDate *)expirationDate;
- (NSDate *)cancelDate;
- (BOOL)pendingAskToBuyConfirmation;
- (BOOL)buyProductWithIdentifier:(NSString *)product error:(NSError **)error;
- (BOOL)expireSubscriptionWithProductIdentifier:(NSString *)product error:(NSError **)error;
- (BOOL)forceRenewalOfSubscriptionWithProductIdentifier:(NSString *)product error:(NSError **)error;
- (BOOL)refundTransactionWithIdentifier:(NSUInteger)transaction error:(NSError **)error;
- (BOOL)approveAskToBuyTransactionWithIdentifier:(NSUInteger)transaction error:(NSError **)error;
- (BOOL)declineAskToBuyTransactionWithIdentifier:(NSUInteger)transaction error:(NSError **)error;
@end

static id sr_bundleID(id self, SEL _cmd) {   // the original asks XCTest
  return NSBundle.mainBundle.bundleIdentifier;
}
static BOOL (*gOrigConfigure)(id, SEL, NSURL *, NSError **);
static BOOL sr_configure(id self, SEL _cmd, NSURL *url, NSError **error) {   // a session with no file goes on with the last
  return [url isEqual:NSBundle.mainBundle.executableURL] || gOrigConfigure(self, _cmd, url, error);
}

static id SRStoreSession(NSURL *file, NSString **problem) {
  static Class class;
  NSError *error = nil;
  if (!class) {
    NSString *root = NSProcessInfo.processInfo.environment[@"SIMULATOR_ROOT"];
    [[NSBundle bundleWithPath:[root stringByAppendingPathComponent:@"Developer/Library/Frameworks/StoreKitTest.framework"]] loadAndReturnError:&error];
    class = NSClassFromString(@"SKTestSession");
    Method bundleID = class_getInstanceMethod(class, NSSelectorFromString(@"bundleID"));
    Method configure = class_getInstanceMethod(class, NSSelectorFromString(@"_configureWithURL:error:"));
    if (!bundleID || !configure) {
      class = nil;
      *problem = [@"This runtime can't test purchases: " stringByAppendingString:error.localizedDescription ?: @"its SKTestSession is another one"];
      return nil;
    }
    method_setImplementation(bundleID, (IMP)sr_bundleID);
    gOrigConfigure = (void *)method_setImplementation(configure, (IMP)sr_configure);
  }
  id session = [[class alloc] initWithContentsOfURL:file ?: NSBundle.mainBundle.executableURL error:&error];
  if (!session) {
    *problem = error.localizedDescription ?: @"storekitd didn't take the file";
  }
  return session;
}

// storekitd decides once for each connection whether an app is tested, and the app may have asked it already: it starts
// anew, and StoreKit connects again.
static void SRRestartStore(id session) {
  pid_t pid = [[session valueForKey:@"_connection"] processIdentifier];
  if (pid <= 0 || kill(pid, SIGKILL)) {
    return;
  }
  for (int i = 0; i < 200 && !kill(pid, 0); i++) {   // until simns has reaped it, and starts the next one
    usleep(10000);
  }
}

// What the app sells, from its file: subscriptions are in groups, the others in two lists. nil without a file.
static NSArray *SRProducts(id session) {
  __block NSData *data = nil;
  [[session _synchronousRemoteObjectProxy] configurationDataForBundleID:NSBundle.mainBundle.bundleIdentifier completion:^(NSData *d, NSError *error) {
    data = d;
  }];
  NSDictionary *file = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
  if (![file isKindOfClass:NSDictionary.class]) {
    return nil;
  }
  NSMutableArray *all = [NSMutableArray arrayWithArray:file[@"products"] ?: @[]];
  [all addObjectsFromArray:file[@"nonRenewingSubscriptions"] ?: @[]];
  for (NSDictionary *group in file[@"subscriptionGroups"]) {
    [all addObjectsFromArray:group[@"subscriptions"] ?: @[]];
  }
  NSMutableArray *products = [NSMutableArray array];
  for (NSDictionary *p in all) {
    [products addObject:@{ @"id": p[@"productID"] ?: @"", @"type": p[@"type"] ?: @"", @"price": p[@"displayPrice"] ?: @"", @"name": p[@"referenceName"] ?: @"" }];
  }
  return products;
}

static NSDictionary *SRDescribeTransaction(id transaction) {
  NSISO8601DateFormatter *iso = [NSISO8601DateFormatter new];
  NSMutableDictionary *d = [@{ @"id": [transaction valueForKey:@"identifier"], @"product": [transaction productIdentifier] } mutableCopy];
  d[@"purchased"] = [transaction purchaseDate] ? [iso stringFromDate:[transaction purchaseDate]] : nil;
  d[@"expires"] = [transaction expirationDate] ? [iso stringFromDate:[transaction expirationDate]] : nil;
  d[@"refunded"] = [transaction cancelDate] ? [iso stringFromDate:[transaction cancelDate]] : nil;
  d[@"pending"] = [transaction pendingAskToBuyConfirmation] ? @YES : nil;
  return d;
}

// The transaction `value` names: its id, or its product, whose last one is meant.
static NSNumber *SRTransaction(id session, NSString *value, BOOL pending) {
  NSNumber *found = nil;   // the first one's is 0
  for (id t in [session allTransactions]) {
    NSNumber *identifier = [t valueForKey:@"identifier"];
    BOOL named = [value isEqual:[t productIdentifier]] || [value isEqual:identifier.stringValue];
    if (named && (!pending || [t pendingAskToBuyConfirmation])) {
      found = !found || [found compare:identifier] == NSOrderedAscending ? identifier : found;
    }
  }
  return found;
}

static void SRDefaults(id session) {
  [session resetToDefaultState];
  [session setDisableDialogs:YES];   // SpringBoard would show them
}

// nil, or what is wrong
static NSString *SRAct(id session, NSString *action, NSString *value, NSArray *products) {
  NSError *error = nil;
  BOOL done = YES;
  if ([@[ @"buy", @"expire", @"renew" ] containsObject:action]) {
    if (![[products valueForKey:@"id"] containsObject:value]) {
      return [NSString stringWithFormat:@"The .storekit file has no product %@, only %@", value, [[products valueForKey:@"id"] componentsJoinedByString:@", "]];
    }
    done = [action isEqual:@"buy"] ? [session buyProductWithIdentifier:value error:&error]
         : [action isEqual:@"expire"] ? [session expireSubscriptionWithProductIdentifier:value error:&error]
         : [session forceRenewalOfSubscriptionWithProductIdentifier:value error:&error];
  } else if ([@[ @"refund", @"approve", @"decline" ] containsObject:action]) {
    BOOL refund = [action isEqual:@"refund"];
    NSNumber *transaction = SRTransaction(session, value, !refund);
    if (!transaction) {
      return [NSString stringWithFormat:@"There is no transaction %@%@", value, refund ? @"" : @" that waits for an approval"];
    }
    done = refund ? [session refundTransactionWithIdentifier:transaction.unsignedIntegerValue error:&error]
         : [action isEqual:@"approve"] ? [session approveAskToBuyTransactionWithIdentifier:transaction.unsignedIntegerValue error:&error]
         : [session declineAskToBuyTransactionWithIdentifier:transaction.unsignedIntegerValue error:&error];
  } else if ([@[ @"ask-to-buy", @"fail" ] containsObject:action]) {
    if (![@[ @"on", @"off" ] containsObject:value ?: @""]) {
      return [action stringByAppendingString:@" is on or off"];
    }
    if ([action isEqual:@"fail"] && [value isEqual:@"off"]) {   // iOS 26 goes on failing until it is reset
      BOOL askToBuy = [session askToBuyEnabled];
      SRDefaults(session);
      [session setAskToBuyEnabled:askToBuy];
    } else if ([action isEqual:@"fail"]) {
      [session setFailTransactionsEnabled:YES];
    } else {
      [session setAskToBuyEnabled:[value isEqual:@"on"]];
    }
  } else if ([action isEqual:@"clear"]) {
    [session clearTransactions];
  } else {
    return [NSString stringWithFormat:@"store can't %@", action];
  }
  if (error && [action isEqual:@"buy"] && SRTransaction(session, value, NO)) {
    return [NSString stringWithFormat:@"buy failed, %@ is bought already: %@", value, error];
  }
  return done && !error ? nil : [NSString stringWithFormat:@"%@ failed: %@", action, error ?: @"storekitd didn't say why"];
}

static void SRStore(NSDictionary *args, SRSystemReply reply) {
  NSString *action = args[@"action"], *value = args[@"value"];
  __block NSString *problem = nil;
  BOOL use = [action isEqual:@"use"];
  if (use && ![NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:value ?: @""] ?: NSData.data options:0 error:NULL]) {
    reply(nil, [NSString stringWithFormat:@"%@ isn't a .storekit file", value]);
    return;
  }
  NSString *failure = nil;
  id session = SRStoreSession(use ? [NSURL fileURLWithPath:value] : nil, &failure);
  if (!session) {
    reply(nil, failure);
    return;
  }
  if ([action isEqual:@"off"]) {
    [[session _synchronousRemoteObjectProxy] removeConfigurationForBundleID:NSBundle.mainBundle.bundleIdentifier completion:^(NSError *error) {
      problem = error.localizedDescription;
    }];
    SRRestartStore(session);
    reply(@{}, problem);
    return;
  }
  NSArray *products = SRProducts(session);
  if (!products) {
    reply(nil, @"The app has no .storekit file: simrun store <app> use <file>");
    return;
  }
  if (use) {
    SRRestartStore(session);
    session = SRStoreSession(nil, &failure);   // iOS 26 forgets the settings with the old one
    if (!session) {
      reply(nil, failure);
      return;
    }
    SRDefaults(session);
  } else if (action) {
    problem = SRAct(session, action, value, products);
    if (problem) {
      reply(nil, problem);
      return;
    }
  }
  NSMutableArray *transactions = [NSMutableArray array];
  for (id t in [session allTransactions]) {
    [transactions addObject:SRDescribeTransaction(t)];
  }
  reply(@{ @"products": products, @"transactions": transactions }, nil);
}

void SRStoreStart(void) {
  dispatch_queue_t queue = dispatch_queue_create("dev.simrun.store", DISPATCH_QUEUE_SERIAL);   // a session waits for storekitd
  SRSystemOn(@"store", ^(NSDictionary *args, SRSystemReply reply) {
    dispatch_async(queue, ^{
      SRStore(args, ^(id value, NSString *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
          reply(value, error);
        });
      });
    });
  });
}
