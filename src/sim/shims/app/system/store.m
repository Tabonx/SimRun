// store — `simrun store` of the app itself (common/store.m).
#import <Foundation/Foundation.h>
#import "app.h"
#import "script/script.h"
#import "system/system.h"

void SRStoreStart(void) {
  dispatch_queue_t queue = dispatch_queue_create("dev.simrun.store", DISPATCH_QUEUE_SERIAL);   // a session waits for storekitd
  // Transaction.updates of iOS 27 misses what is bought in the first half second, until the next launch
  dispatch_suspend(queue);
  dispatch_async(dispatch_get_main_queue(), ^{
    SRScriptAfterReal(1000, ^{
      dispatch_resume(queue);
    });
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
