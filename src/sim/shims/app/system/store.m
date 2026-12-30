// store — `skyroom store` of the app itself (common/store.m).
#import <Foundation/Foundation.h>
#import "app.h"
#import "script/script.h"
#import "system/system.h"

// Transaction.updates asks storekitd at launch for what is new since StoreKit's last check, and then notes the time as the
// next one. What is bought while it asks is older than that and in no answer, so it is never heard of.
static NSString *const kLastChecked = @"SKTransactionUpdatesLastChecked";
static const int kPoll = 50, kPatience = 1000, kListenerPatience = 10000;   // ms; an app that never listened may not do so now

static double LastChecked(void) {
  return [NSUserDefaults.standardUserDefaults doubleForKey:kLastChecked];
}
static void ResumeOnceChecked(dispatch_queue_t queue, double before, int patience) {
  if (LastChecked() != before || patience <= 0) {
    dispatch_resume(queue);
    return;
  }
  SRScriptAfterReal(kPoll, ^{
    ResumeOnceChecked(queue, before, patience - kPoll);
  });
}

void SRStoreStart(void) {
  NSString *problem = SRStoreUseScheme();
  if (problem) {
    SYSLOG("can't test purchases with the scheme's StoreKit file: %s", problem.UTF8String);
  }
  dispatch_queue_t queue = dispatch_queue_create("com.tabonx.skyroom.store", DISPATCH_QUEUE_SERIAL);   // a session waits for storekitd
  dispatch_suspend(queue);
  double checked = LastChecked();
  if (checked) {   // on a clock that starts at the same date each time StoreKit may note the same time again: make it differ
    checked = nextafter(checked, 0);
    [NSUserDefaults.standardUserDefaults setDouble:checked forKey:kLastChecked];
  }
  dispatch_async(dispatch_get_main_queue(), ^{
    ResumeOnceChecked(queue, checked, checked ? kListenerPatience : kPatience);
  });
  SRSystemOn(@"store", ^(NSDictionary *args, SRSystemReply reply) {
    dispatch_async(queue, ^{
      NSString *problem = nil;
      NSDictionary *store = SRStore(args, YES, &problem);
      dispatch_async(dispatch_get_main_queue(), ^{
        reply(store, problem);
      });
    });
  });
}
