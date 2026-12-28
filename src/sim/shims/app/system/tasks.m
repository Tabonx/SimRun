// tasks — the app's background tasks (BGTaskScheduler), kept and run in place of the system's scheduler (dasd). The
// Simulator's BackgroundTasks refuses every request. Here a request waits until `simrun background-tasks` runs it:
// iOS decides when by the user's habits, which there are none of (docs/system.md).
#import <BackgroundTasks/BackgroundTasks.h>
#import "hook.h"
#import <objc/runtime.h>
#import "app.h"
#import "system/system.h"

enum { kTaskSeconds = 30, kGraceSeconds = 5 };   // what iOS gives a refresh, and an expired task to end

@interface BGTask (SRPrivate)
- (instancetype)_initWithIdentifier:(NSString *)identifier activity:(id)activity;
@end
@interface BGTaskScheduler (SRPrivate)
- (id)_unsafe_registrationForIdentifier:(NSString *)identifier;
- (dispatch_queue_t)_queueForRegistration:(id)registration;
@end
@interface NSObject (SRTaskRegistration)
- (void (^)(BGTask *))launchHandler;   // _BGTaskSchedulerRegistration
@end

static NSMutableDictionary<NSString *, BGTaskRequest *> *gRequests;
static char kEndedKey;

static NSError *SRSubmit(BGTaskRequest *request) {
  NSArray *permitted = [NSBundle.mainBundle objectForInfoDictionaryKey:@"BGTaskSchedulerPermittedIdentifiers"];
  if (![permitted containsObject:request.identifier]) {
    return [NSError errorWithDomain:@"BGTaskSchedulerErrorDomain" code:BGTaskSchedulerErrorCodeNotPermitted userInfo:nil];
  }
  @synchronized(gRequests) {
    gRequests[request.identifier] = [request copy];   // in place of an earlier one
  }
  return nil;
}

// An app that doesn't link the framework has none of its classes.
static BOOL SRIsProcessing(BGTaskRequest *request) {
  return [request isKindOfClass:NSClassFromString(@"BGProcessingTaskRequest")];
}
static BOOL SRKeeps(BGTaskRequest *request) {
  return SRIsProcessing(request) || [request isKindOfClass:NSClassFromString(@"BGAppRefreshTaskRequest")];
}

static NSArray<BGTaskRequest *> *SRRequests(void) {
  @synchronized(gRequests) {
    return gRequests.allValues;
  }
}
static void SRCancel(NSString *identifier) {
  @synchronized(gRequests) {
    [gRequests removeObjectForKey:identifier];
  }
}

static NSDictionary *SRDescribeRequest(BGTaskRequest *request) {
  NSMutableDictionary *d = [@{ @"id": request.identifier } mutableCopy];
  d[@"kind"] = SRIsProcessing(request) ? @"processing" : @"refresh";
  if (request.earliestBeginDate) {
    d[@"earliest"] = [[NSISO8601DateFormatter new] stringFromDate:request.earliestBeginDate];
  }
  return d;
}

static void SRRunTask(NSDictionary *args, SRSystemReply reply) {
  NSString *identifier = args[@"id"] ?: @"";
  BGTaskRequest *request;
  @synchronized(gRequests) {
    request = gRequests[identifier];
  }
  if (!request) {
    NSArray *waiting = [SRRequests() valueForKey:@"identifier"];
    reply(nil, [NSString stringWithFormat:@"The app has submitted no request for %@, %@", identifier,
                         waiting.count ? [@"only for " stringByAppendingString:[waiting componentsJoinedByString:@", "]] : @"nor for another task"]);
    return;
  }
  BGTaskScheduler *scheduler = [NSClassFromString(@"BGTaskScheduler") sharedScheduler];
  id registration = [scheduler _unsafe_registrationForIdentifier:identifier];
  if (!registration) {
    reply(nil, [@"The app has registered no launch handler for " stringByAppendingString:identifier]);
    return;
  }
  SRCancel(identifier); // the handler may submit the next one
  Class class = NSClassFromString(SRIsProcessing(request) ? @"BGProcessingTask" : @"BGAppRefreshTask");
  BGTask *task = [[class alloc] _initWithIdentifier:identifier activity:nil];
  NSDate *start = NSDate.now;
  __block BOOL expired = NO, replied = NO;
  void (^answer)(id, NSString *) = ^(id value, NSString *error) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (!replied) {
        replied = YES;
        reply(value, error);
      }
    });
  };
  objc_setAssociatedObject(task, &kEndedKey, ^(BOOL success) {
    answer(@{ @"success": @(success), @"expired": @(expired), @"seconds": @(-start.timeIntervalSinceNow) }, nil);
  }, OBJC_ASSOCIATION_COPY);
  dispatch_async([scheduler _queueForRegistration:registration], ^{
    [registration launchHandler](task);
  });
  double seconds = args[@"expireAfter"] ? [args[@"expireAfter"] doubleValue] : kTaskSeconds;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    if (replied) {
      return;
    }
    expired = YES;
    if (task.expirationHandler) {
      task.expirationHandler();
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kGraceSeconds * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      answer(nil, [NSString stringWithFormat:@"%@ expired after %g s and didn't end: iOS would kill the app", identifier, seconds]);
    });
  });
}

static void SRReplaceScheduler(Class scheduler) {
  SEL submit = @selector(submitTaskRequest:error:);
  __block BOOL (*submitOriginal)(id, SEL, BGTaskRequest *, NSError **) = (void *)SRReplace(scheduler, submit, ^BOOL(id self, BGTaskRequest *request, NSError **error) {
    if (!SRKeeps(request)) {
      return submitOriginal(self, submit, request, error);
    }
    NSError *problem = SRSubmit(request);
    if (problem && error) {
      *error = problem;
    }
    return !problem;
  });
  if (@available(iOS 27, *)) {
    SEL submitAsync = sel_registerName("submitTaskRequest:completionHandler:");
    __block void (*asyncOriginal)(id, SEL, BGTaskRequest *, void (^)(NSError *));
    asyncOriginal = (void *)SRReplace(scheduler, submitAsync, ^(id self, BGTaskRequest *request, void (^done)(NSError *)) {
      if (!SRKeeps(request)) {
        asyncOriginal(self, submitAsync, request, done);
        return;
      }
      NSError *problem = SRSubmit(request);
      dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        if (done) {
          done(problem);
        }
      });
    });
  }
  SRReplace(scheduler, @selector(getPendingTaskRequestsWithCompletionHandler:), ^(id self, void (^done)(NSArray<BGTaskRequest *> *)) {
    NSArray *requests = SRRequests();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
      done(requests);
    });
  });
  SRReplace(scheduler, @selector(cancelTaskRequestWithIdentifier:), ^(id self, NSString *identifier) {
    SRCancel(identifier);
  });
  SRReplace(scheduler, @selector(cancelAllTaskRequests), ^(id self) {
    @synchronized(gRequests) {
      [gRequests removeAllObjects];
    }
  });
  // The Simulator's would tell the activity of a task, which there is none of.
  for (NSString *task in @[ @"BGTask", @"BGAppRefreshTask", @"BGProcessingTask" ]) {
    SRReplace(NSClassFromString(task), @selector(setTaskCompletedWithSuccess:), ^(id self, BOOL success) {
      void (^ended)(BOOL) = objc_getAssociatedObject(self, &kEndedKey);
      if (ended) {
        ended(success);
      }
    });
  }
}

void SRTasksStart(void) {
  Class scheduler = NSClassFromString(@"BGTaskScheduler");
  gRequests = [NSMutableDictionary dictionary];
  if (scheduler) {
    SRReplaceScheduler(scheduler);
  }
  SRSystemOn(@"background-tasks", ^(NSDictionary *args, SRSystemReply reply) {
    NSMutableArray *tasks = [NSMutableArray array];
    for (BGTaskRequest *request in SRRequests()) {
      [tasks addObject:SRDescribeRequest(request)];
    }
    reply(@{ @"tasks": tasks }, nil);
  });
  SRSystemOn(@"background-tasks-run", ^(NSDictionary *args, SRSystemReply reply) {
    SRRunTask(args, reply);
  });
}
