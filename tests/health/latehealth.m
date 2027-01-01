// latehealth — loads HealthKit as it runs and asks it at once. Exits with 0 when there is no Health.
#import <Foundation/Foundation.h>
#include <dlfcn.h>

@interface NSObject (HealthKit)
+ (BOOL)isHealthDataAvailable;
@end

int main(void) {
  @autoreleasepool {
    dlopen("/System/Library/Frameworks/HealthKit.framework/HealthKit", RTLD_NOW);
    Class store = NSClassFromString(@"HKHealthStore");
    return !store || [store isHealthDataAvailable];
  }
}
