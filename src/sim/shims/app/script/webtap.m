// webtap.m — whether a web page is still to get the click of a tap. On a page that can be zoomed WebKit waits 350 ms for a second tap first,
// and the page's own process takes its time. Another tap before that takes the click away. Only on a clock that keeps pace with that process:
// on any other the script's patience ends after more or less of its time.
#import "app.h"
#import "clock.h"
#import "hook.h"
#include "bindings.h"
#include "script/script.h"

static __weak UIView *gPage;   // the one whose click a script's tap waits for
static dispatch_block_t gSent;   // ends the wait for that page's process
static int gEnded;
static void End(void) {
  gEnded++;
  gPage = nil;
  if (gSent) {
    gSent();
    gSent = nil;
  }
}
static void Answered(UIView *page) {
  if (page == gPage && gSent) {   // else it answers to an earlier tap that it took too long for
    End();
  }
}
BOOL SRWebTaps(void) {
  if (gPage && !SRScriptClockKeepsPace()) {   // also if it changes during the wait
    End();
  }
  return gPage != nil;
}

void SRWebTapStart(void) {
  SRWhenUsed("WKContentView", ^(Class view) {
    SEL identified = sel_registerName("_singleTapIdentified:"), reset = sel_registerName("_singleTapDidReset:");
    SEL recognized = sel_registerName("_singleTapRecognized:"), ignored = sel_registerName("_didNotHandleTapAsClick:");
    SRForward(view, identified, identify, void (*)(id, SEL, id), ^(id page, id recognizer) {
      End();
      gPage = page;
      identify(page, identified, recognizer);
    });
    SRForward(view, recognized, recognize, void (*)(id, SEL, id), ^(id page, id recognizer) {
      if (SRWebTaps()) {
        int ended = gEnded;
        gSent = SRHoldClock("a web page's click", 2);
        SRScriptAfterReal(1000, ^{   // a page that hangs, or asks the user something
          if (ended == gEnded) {
            End();
          }
        });
      }
      recognize(page, recognized, recognizer);
    });
    SRForward(view, reset, forget, void (*)(id, SEL, id), ^(id page, id recognizer) {
      if (!gSent) {
        End();
      }
      forget(page, reset, recognizer);
    });
    for (NSString *name in @[ @"_didCompleteSyntheticClick", @"_commitPotentialTapFailed", @"_didHandleTapAsHover", @"_processDidExit" ]) {
      SEL ended = NSSelectorFromString(name);
      SRForward(view, ended, end, void (*)(id, SEL), ^(id page) {
        Answered(page);
        end(page, ended);
      });
    }
    SRForward(view, ignored, ignore, void (*)(id, SEL, const void *), ^(id page, const void *point) {
      Answered(page);
      ignore(page, ignored, point);
    });
  });
}
