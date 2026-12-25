// store — `simrun store` of the app itself (common/store.m).
#import <Foundation/Foundation.h>
#import "app.h"
#import "system/system.h"

void SRStoreStart(void) {
  dispatch_queue_t queue = dispatch_queue_create("dev.simrun.store", DISPATCH_QUEUE_SERIAL);   // a session waits for storekitd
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
