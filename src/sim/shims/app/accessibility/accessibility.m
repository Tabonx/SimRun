// accessibility — app.dylib module: accessibility and automation on from the start, as testmanagerd has them while UI
// tests run (docs/xctest.md). UIKit loads its accessibility support at launch, WebKit's web content process its own; the
// process then answers other processes' accessibility requests. In the app and its WebKit extensions. The settings are
// every app's (com.apple.Accessibility), so they are answered here instead of set.
// Env: SKYROOM_ACCESSIBILITY=1 (set by `skyroom test`), else nothing.
#include <stdlib.h>

extern int _AXSApplicationAccessibilityEnabled(void);
extern int _AXSAutomationEnabled(void);

static int my_AXSApplicationAccessibilityEnabled(void) {
  return getenv("SKYROOM_ACCESSIBILITY") ? 1 : _AXSApplicationAccessibilityEnabled();
}
static int my_AXSAutomationEnabled(void) {
  return getenv("SKYROOM_ACCESSIBILITY") ? 1 : _AXSAutomationEnabled();
}

__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *n, *o;
} interposers[] = {
  { (const void *)my_AXSApplicationAccessibilityEnabled, (const void *)_AXSApplicationAccessibilityEnabled },
  { (const void *)my_AXSAutomationEnabled, (const void *)_AXSAutomationEnabled },
};
