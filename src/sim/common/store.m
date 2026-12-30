// store — purchases from a .storekit file, as Xcode tests them (docs/system.md). The runtime's own storekitd plays the
// App Store, and StoreKitTest.framework's SKTestSession tells it what to sell and what to do: from the app itself, or
// from simstore, which stands in for one that doesn't run. The app's data container has a storekitd
// of its own on a runtime while there is Library/SkyRoom/StoreKit/<build>/on, and it keeps the file and the transactions there (simns/daemons.c).
#import <Foundation/Foundation.h>
#import "hook.h"
#import <objc/runtime.h>
#include <signal.h>
#include <sys/event.h>
#import "common.h"
#include "protocol.h"

@interface NSObject (SRStoreKitTest)
- (id)initWithContentsOfURL:(NSURL *)url error:(NSError **)error;
- (id)_synchronousRemoteObjectProxy;
- (void)configurationDataForBundleID:(NSString *)identifier completion:(void (^)(NSData *data, NSError *error))completion;
- (void)removeConfigurationForBundleID:(NSString *)identifier completion:(void (^)(NSError *error))completion;
- (void)setStoreKitError:(NSInteger)error forCategory:(NSInteger)api bundleID:(NSString *)identifier withReply:(void (^)(void))reply;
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

static id SRStoreSession(NSURL *file, NSString **problem) {
  static Class class;
  NSError *error = nil;
  if (!class) {
    NSString *root = NSProcessInfo.processInfo.environment[@"SIMULATOR_ROOT"];
    [[NSBundle bundleWithPath:[root stringByAppendingPathComponent:@"Developer/Library/Frameworks/StoreKitTest.framework"]] loadAndReturnError:&error];
    class = NSClassFromString(@"SKTestSession");
    SEL configure = sel_registerName("_configureWithURL:error:");
    __block BOOL (*original)(id, SEL, NSURL *, NSError **) = NULL;
    if (SRReplace(class, sel_registerName("bundleID"), ^NSString *(id session) { // the original asks XCTest
          return NSBundle.mainBundle.bundleIdentifier;
        })) {
      SRInstall(class, configure, SRSave(original), ^BOOL(id session, NSURL *url, NSError **error) { // a session with no file goes on with the last
        return [url isEqual:NSBundle.mainBundle.executableURL] || original(session, configure, url, error);
      });
    }
    if (!original) {
      class = nil;
      *problem = [@"This runtime can't test purchases: " stringByAppendingString:error.localizedDescription ?: @"its SKTestSession is another one"];
      return nil;
    }
  }
  id session = [[class alloc] initWithContentsOfURL:file ?: NSBundle.mainBundle.executableURL error:&error];
  if (!session) {
    *problem = error.localizedDescription ?: @"storekitd didn't take the file";
  }
  return session;
}

// storekitd decides once for each connection whether an app is tested, and may be the one that all apps share: it ends,
// and StoreKit in the app connects again.
static void SREndStorekitd(pid_t pid) {
  struct kevent exited;
  int queue = kqueue();
  EV_SET(&exited, pid, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);
  if (pid > 0 && !kevent(queue, &exited, 1, NULL, 0, NULL) && !kill(pid, SIGKILL)) {
    kevent(queue, NULL, 0, &exited, 1, &(struct timespec){ .tv_sec = 2 });
  }
  close(queue);
}

// What the app sells, from its file: subscriptions are in groups, the others in two lists.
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

// What SKTestSession's setSimulatedError(_:forAPI:) sends, which only Swift can call
enum { SRErrorUnknown = 1, SRErrorCancelled = 2 };
enum { SRPurchase = 1, SRSync = 3 };
static void SRSimulate(id session, NSInteger error, NSInteger api) {
  [[session _synchronousRemoteObjectProxy] setStoreKitError:error forCategory:api bundleID:NSBundle.mainBundle.bundleIdentifier withReply:^{
  }];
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
  } else if ([action isEqual:@"ask-to-buy"]) {
    if (![@[ @"on", @"off" ] containsObject:value ?: @""]) {
      return @"ask-to-buy is on or off";
    }
    [session setAskToBuyEnabled:[value isEqual:@"on"]];
  } else if ([action isEqual:@"fail"]) {
    if (![@[ @"on", @"cancel", @"off" ] containsObject:value ?: @""]) {
      return @"fail is on, cancel or off";
    }
    BOOL askToBuy = [session askToBuyEnabled];
    SRDefaults(session);   // iOS 26 goes on failing until it is reset
    [session setAskToBuyEnabled:askToBuy];
    if ([value isEqual:@"on"]) {
      [session setFailTransactionsEnabled:YES];
      SRSimulate(session, SRErrorUnknown, SRSync);
    } else if ([value isEqual:@"cancel"]) {
      SRSimulate(session, SRErrorCancelled, SRPurchase);
      SRSimulate(session, SRErrorCancelled, SRSync);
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

// Beside `on` while the file is the scheme's: what storekitd took of it, empty until it has.
static NSString *const kScheme = @"scheme";

static NSString *SRStoreDirectory(void) {
  return [NSString pathWithComponents:@[ NSHomeDirectory(), @"Library/SkyRoom/StoreKit", @(getenv("SIMULATOR_RUNTIME_BUILD_VERSION") ?: "") ]];
}

NSDictionary *SRStore(NSDictionary *args, BOOL running, NSString **problem) {
  NSString *action = args[@"action"], *value = args[@"value"], *directory = SRStoreDirectory();
  const char *on = [directory stringByAppendingPathComponent:@"on"].fileSystemRepresentation;
  BOOL use = [action isEqual:@"use"], off = [action isEqual:@"off"];
  if (use && ![NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:value ?: @""] ?: NSData.data options:0 error:NULL]) {
    *problem = [NSString stringWithFormat:@"%@ isn't a .storekit file", value];
    return nil;
  }
  if ((use || off) && ![args[@"scheme"] isEqual:@YES]) {   // chosen by hand: SRStoreUseScheme leaves it alone
    [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    unlink([directory stringByAppendingPathComponent:kScheme].fileSystemRepresentation);
  }
  if (!use && access(on, F_OK)) {
    *problem = off ? nil : @"The app has no .storekit file: skyroom store <app> use <file>";
    return off ? @{} : nil;
  }
  id session = nil;
  NSArray *products = nil;
  pid_t before = 0;
  if (running || !use) {   // else nothing may connect before `on` is there: the app's purchases would go to the shared storekitd
    session = SRStoreSession(nil, problem);
    if (!session) {
      return nil;
    }
    products = SRProducts(session);   // connects it
    before = [[session valueForKey:@"_connection"] processIdentifier];
  }
  if (off) {
    unlink(on);
    SREndStorekitd(before);
    return @{};
  }
  if (use) {
    [NSData.data writeToFile:@(on) atomically:NO];
    session = SRStoreSession([NSURL fileURLWithPath:value], problem);
    if (session) {
      SREndStorekitd(before ?: [[session valueForKey:@"_connection"] processIdentifier]);
      session = SRStoreSession(nil, problem);
    }
    if (!session) {
      return nil;
    }
    SRDefaults(session);
    products = SRProducts(session);
  }
  if (!products) {
    *problem = @"storekitd didn't answer";
    return nil;
  }
  if (action && !use) {
    *problem = SRAct(session, action, value, products);
    if (*problem) {
      return nil;
    }
  }
  NSMutableArray *transactions = [NSMutableArray array];
  for (id t in [session allTransactions]) {
    [transactions addObject:SRDescribeTransaction(t)];
  }
  return @{ @"products": products, @"transactions": transactions };
}

NSString *SRStoreUseScheme(void) {
  NSString *directory = SRStoreDirectory(), *file = [NSHomeDirectory() stringByAppendingPathComponent:@SR_SCHEME_STORE];
  NSString *on = [directory stringByAppendingPathComponent:@"on"], *marker = [directory stringByAppendingPathComponent:kScheme];
  NSData *scheme = [NSData dataWithContentsOfFile:file], *taken = [NSData dataWithContentsOfFile:marker];
  BOOL chosen = !taken && !access(directory.fileSystemRepresentation, F_OK);
  if (chosen || (!scheme && !taken) || [scheme isEqual:taken]) {
    return nil;
  }
  [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
  [NSData.data writeToFile:marker atomically:NO];
  NSString *problem = nil;
  if (scheme && SRStore(@{ @"action": @"use", @"value": file, @"scheme": @YES }, NO, &problem)) {
    [scheme writeToFile:marker atomically:YES];
  } else {
    unlink(on.fileSystemRepresentation);
  }
  return problem;
}
