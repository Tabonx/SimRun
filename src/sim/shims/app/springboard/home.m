// home — in SpringBoard's process: its Home Screen, shown while the app is in the background, and what opens the app
// from there.
#import "springboard.h"

@interface NSObject (SRHome)
+ (id)targetWithPid:(pid_t)pid;
+ (id)grantWithNamespace:(NSString *)name endowment:(id)endowment;
- (instancetype)initWithExplanation:(NSString *)why target:(id)target attributes:(NSArray *)attributes;
- (BOOL)acquireWithError:(NSError **)error;
- (void)invalidate;
+ (instancetype)sharedInstance;
- (BOOL)needsToSendActivationResult;
- (void)sendActivationResultError:(NSError *)error;
- (void)setDisabled:(BOOL)disabled forReason:(NSString *)reason;
- (id)coverSheetPresentationManager;
- (void)setCoverSheetPresented:(BOOL)presented animated:(BOOL)animated withCompletion:(dispatch_block_t)done;
- (void)lockUIFromSource:(int)source withOptions:(NSDictionary *)options;
- (void)dismissAnimated:(BOOL)animated;
- (void)fetchDescriptorsForContainerBundleIdentifier:(NSString *)app completion:(void (^)(id found, NSError *error))done;
- (NSArray *)descriptors;
- (id)widgetExtensionContainerForContainerBundleIdentifier:(NSString *)app;
- (id)initWithAppBundleIdentifier:(NSString *)app extensionBundleIdentifier:(NSString *)extension appIntentIdentifier:(NSString *)intent serializedParameters:(NSDictionary *)values;
- (id)initWithIntent:(id)intent;
@end

static BOOL gHome;      // the Home Screen is shown, or is under the Lock Screen
static BOOL gCovered;   // the Notification Center or the Lock Screen is shown
static BOOL gLocked;    // by the app; what isn't its doing is the user's swipe

// The app's screen is under SpringBoard's, and these windows cover it. An island doesn't show what the app in front has
// put there. The Notification Center brings a wallpaper, and once it is there leaves the corners to the Home Screen's.
static void Cover(void) {
  NSArray *covers = @[ @"SBHomeScreenWindow", @"_SBWallpaperSecureWindow", @"SBSystemApertureWindow" ];
  for (UIWindow *w in SRShellAllWindows()) {
    NSString *name = NSStringFromClass(w.class);
    if ([covers containsObject:name]) {
      w.hidden = !gHome;
    } else if ([name isEqualToString:@"SBStatusBarWindow"]) {
      w.hidden = !gHome && !gCovered;
    } else if ([name isEqualToString:@"SBCoverSheetWindow"]) {
      w.backgroundColor = gCovered ? UIColor.blackColor : UIColor.clearColor;
    } else if ([w isKindOfClass:NSClassFromString(@"UIRootSceneWindow")]) {   // the display's, black under everything
      w.backgroundColor = UIColor.clearColor;
      w.opaque = NO;
    }
  }
}

// liveactivitiesd lets an app start an activity only while it can be seen.
static void SetVisible(BOOL visible) {
  static id assertion;
  [assertion invalidate];
  assertion = nil;
  if (visible) {
    id grant = [NSClassFromString(@"RBSEndowmentGrant") grantWithNamespace:@"com.apple.frontboard.visibility" endowment:@"app"];
    assertion = [[NSClassFromString(@"RBSAssertion") alloc] initWithExplanation:@"in front" target:[NSClassFromString(@"RBSTarget") targetWithPid:SRHelpedApp()]
                                                                     attributes:@[ grant ]];
    NSError *error = nil;
    if (![assertion acquireWithError:&error]) {
      SYSLOG("the app isn't visible to RunningBoard: %s", error.description.UTF8String);
    }
  }
}

static void Show(SRShown what) {
  gLocked = what == SRShownLock;
  if (gLocked) {
    [[NSClassFromString(@"SBLockScreenManager") sharedInstance] lockUIFromSource:1 withOptions:nil];
  } else {
    gHome = what == SRShownHome;
  }
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if ([scene isKindOfClass:NSClassFromString(@"SBWindowScene")]) {
      if (!gLocked) {
        [[(id)scene coverSheetPresentationManager] setCoverSheetPresented:NO animated:NO withCompletion:nil];
      }
      [[scene valueForKey:@"controlCenterController"] dismissAnimated:NO];
    }
  }
  Cover();
  SetVisible(what == SRShownApp);
}

static id IconManager(void) {
  return [[NSClassFromString(@"SBIconController") sharedInstance] valueForKey:@"iconManager"];
}
static BOOL gWidgetsSettled;   // the menu of the app's icon has their sizes, or it won't get any
static void WaitForWidgets(double seconds, dispatch_block_t done) {
  gWidgetsSettled |= seconds <= 0 || [[IconManager() valueForKey:@"widgetExtensionProvider"] widgetExtensionContainerForContainerBundleIdentifier:SRShellAppID()];
  if (gWidgetsSettled) {
    done();
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    WaitForWidgets(seconds - 0.02, done);
  });
}

void SRHomeStart(void) {
  [[NSClassFromString(@"SBCoverSheetParallaxContainerView") appearance] setBackgroundColor:UIColor.blackColor];
  for (NSString *name in @[ @"_beginTransitionFromAppeared:", @"_endTransitionToAppeared:" ]) {
    SRShellAround(@"SBCoverSheetSlidingViewController", name, ^id(IMP original, SEL selector) {
      return ^(id self, BOOL appeared) {
        ((void (*)(id, SEL, BOOL))original)(self, selector, appeared);
        BOOL ended = [name hasPrefix:@"_end"];
        gCovered = appeared && ended;
        Cover();
        if (gLocked && ended && !appeared) {
          gLocked = NO;
          SRShellAskApp(gHome ? @"background" : @"foreground", @{});
        }
      };
    });
  }
  Show(SRShownApp);
  SRSystemOn(@"show", ^(NSDictionary *args, SRSystemReply reply) {
    Show([args[@"what"] intValue]);
    if (!gHome || ![args[@"widgets"] boolValue]) {
      reply(nil, nil);
      return;
    }
    WaitForWidgets(15, ^{
      reply(nil, nil);
    });
  });
  // chronod finds out what widgets an app has when it is opened, which SpringBoard doesn't notice of this one.
  [[NSClassFromString(@"CHSChronoServicesConnection") sharedInstance] fetchDescriptorsForContainerBundleIdentifier:SRShellAppID() completion:^(id found, NSError *error) {
    dispatch_async(dispatch_get_main_queue(), ^{
      gWidgetsSettled |= ![found descriptors].count;
    });
  }];
  // chronod gets it from linkd, which on a new device still indexes the apps. With no values, for the intent's defaults.
  SRShellAround(@"CHSWidgetDescriptor", @"defaultIntentReference", ^id(IMP original, SEL selector) {
    return ^id(id self) {
      id known = ((id (*)(id, SEL))original)(self, selector);
      NSString *type = [self valueForKey:@"intentType"], *prefix = @"appintent:";
      if (known || ![type hasPrefix:prefix]) {
        return known;
      }
      id identity = [self valueForKey:@"extensionIdentity"];
      id intent = [[NSClassFromString(@"INAppIntent") alloc] initWithAppBundleIdentifier:[identity valueForKey:@"containerBundleIdentifier"]
                                                               extensionBundleIdentifier:[identity valueForKey:@"extensionBundleIdentifier"]
                                                                     appIntentIdentifier:[type substringFromIndex:prefix.length]
                                                                    serializedParameters:@{}];
      return [[NSClassFromString(@"CHSIntentReference") alloc] initWithIntent:intent];
    };
  });
  // Spotlight would find nothing: the daemons behind it don't run.
  [[IconManager() valueForKey:@"searchGesture"] setDisabled:YES forReason:@"SkyRoom"];
  SRShellReplace(@"SBRootFolderController", @"presentSpotlightAnimated:completionHandler:", ^(id self, BOOL animated, dispatch_block_t done) {});
  // Every way to an app ends here: its icon, a widget, the island, a link. It would start one of its own.
  SRShellAround(@"SBMainWorkspace", @"_executeTransitionRequest:options:validator:", ^id(IMP original, SEL selector) {
    return ^BOOL(id self, id request, NSUInteger options, id validator) {
      if ([request valueForKey:@"transientOverlayContext"]) {   // something over the screen, such as the rest of a question
        return ((BOOL (*)(id, SEL, id, NSUInteger, id))original)(self, selector, request, options, validator);
      }
      for (id entity in [request valueForKey:@"toApplicationSceneEntities"]) {
        if ([[entity valueForKeyPath:@"application.bundleIdentifier"] isEqual:SRShellAppID()]) {
          SRShellAskApp(@"foreground", @{ @"actions": [entity valueForKey:@"actions"] ?: [NSSet set] });
        }
      }
      id context = [request valueForKey:@"applicationContext"];
      if ([context needsToSendActivationResult]) {
        [context sendActivationResultError:nil];
      }
      return NO;
    };
  });
}
