// events — EventKit asks calaccessd whether the app may use the calendars or the reminders, and calaccessd asks tccd: so it
// gets what the app has been told (tccd/tccd.m). The question itself is asked here first, in the app, by the tcc module.
#import <EventKit/EventKit.h>
#import <mach-o/dyld.h>
#import "app.h"
#import "hook.h"
#import "system/system.h"
#import "tcc/tcc.h"

static const SRTCCService kCalendar = { .service = SR_CALENDAR_SERVICE }, kReminders = { .service = SR_REMINDERS_SERVICE };

static void Ask(SRTCCService question, const char *usageBefore17, BOOL sync, void (^done)(void)) {
  SRTCCRight right = SRTCCCurrentRight(question.service);
  if (right != SRTCCUndetermined && !(right == SRTCCWriteOnly && question.wanted == SRTCCAllowed)) {
    done();
    return;
  }
  SRTCCService *asked = malloc(sizeof *asked);   // the tcc module keeps it
  *asked = question;
  if ([NSBundle.mainBundle objectForInfoDictionaryKey:@(usageBefore17)]) {
    asked->usageKey = usageBefore17;
  }
  SRTCCDecide(asked->service, SRTCCUndetermined);
  SRTCCRegister(asked);
  SRTCCRequest(asked->service, sync, ^(SRTCCRight given) {
    if (given == SRTCCDenied && right == SRTCCWriteOnly) {
      SRTCCDecide(asked->service, right);
    }
    done();
  });
}

static void Hook(Class store) {
  SEL ask = @selector(requestAccessToEntityType:desiredFullAccess:testing:synchronous:reason:completion:);
  SRForward(store, ask, original, void (*)(id, SEL, EKEntityType, BOOL, BOOL, BOOL, NSUInteger, id),
            ^(id self, EKEntityType type, BOOL full, BOOL testing, BOOL sync, NSUInteger reason, id completion) {
    void (^go)(void) = ^{
      original(self, ask, type, full, testing, sync, reason, completion);
    };
    if (type == EKEntityTypeReminder) {
      Ask((SRTCCService){ SR_REMINDERS_SERVICE, "NSRemindersFullAccessUsageDescription", .wanted = SRTCCAllowed }, "NSRemindersUsageDescription", sync, go);
    } else if (full) {
      Ask((SRTCCService){ SR_CALENDAR_SERVICE, "NSCalendarsFullAccessUsageDescription", .wanted = SRTCCAllowed }, "NSCalendarsUsageDescription", sync, go);
    } else {
      Ask((SRTCCService){ SR_CALENDAR_SERVICE, "NSCalendarsWriteOnlyAccessUsageDescription", .wanted = SRTCCWriteOnly }, "NSCalendarsUsageDescription", sync, go);
    }
  });
}

// Its screens belong to an extension of iOS's Calendar, or to the app if they are made so.
static void HookScreens(Class factory) {
  SEL edit = sel_registerName("eventEditViewControllerImplWithRemoteUI:"), view = sel_registerName("eventViewControllerImplWithRemoteUI:isReminder:");
  SRForward(factory, edit, makeEditor, id (*)(id, SEL, BOOL), ^id(id self, BOOL remote) {
    return makeEditor(self, edit, NO);
  });
  SRForward(factory, view, makeView, id (*)(id, SEL, BOOL, BOOL), ^id(id self, BOOL remote, BOOL reminder) {
    return makeView(self, view, NO, reminder);
  });
  SEL choose = sel_registerName("calendarChooserImplWithRemoteUI:selectionStyle:displayStyle:entityType:forEvent:eventStore:limitedToSource:showIdentityChooser:showDelegateSetupCell:showAccountStatus:");
  SRForward(factory, choose, makeChooser, id (*)(id, SEL, BOOL, NSInteger, NSInteger, NSUInteger, id, id, id, BOOL, BOOL, BOOL),
            ^id(id self, BOOL remote, NSInteger selection, NSInteger display, NSUInteger type, id event, id store, id source, BOOL identity, BOOL delegate, BOOL status) {
    return makeChooser(self, choose, NO, selection, display, type, event, store, source, identity, delegate, status);
  });
}

// EventKit and EventKitUI are often loaded by the app's first use. Their classes may be registered only after the callback.
static void ImageLoaded(const struct mach_header *header, intptr_t slide) {
  static dispatch_once_t once[2];
  Class store = objc_getClass("EKEventStore"), screens = objc_getClass("SwappableViewControllerImplementationFactory");
  if (store) {
    dispatch_once(&once[0], ^{
      Hook(store);
    });
  }
  if (screens) {
    dispatch_once(&once[1], ^{
      HookScreens(object_getClass(screens));
    });
  }
}

void SREventsStart(void) {
  const SRTCCService *services[] = { &kCalendar, &kReminders };
  for (int i = 0; i < 2; i++) {
    SRTCCRegister(services[i]);
    if (SRTCCEntitled(services[i]) && SRTCCCurrentRight(services[i]->service) == SRTCCAllowed) {   // which calaccessd doesn't see
      SRTCCDecide(services[i]->service, SRTCCAllowed);
    }
  }
  _dyld_register_func_for_add_image(ImageLoaded);
}
