// features — which of iOS's feature flags are other here than on a device.
#import "app.h"

extern bool _os_feature_enabled_impl(const char *domain, const char *feature);

static const struct {
  const char *domain, *feature;
  SRModuleID module;
  bool enabled;
} kFeatures[] = {
  // Each of these hands a part of the keyboard to SpringBoard or to the InputUI process.
  { "UIKit", "keyboard_frontboard_scenes", SRModuleKeyboard, false },
  { "UIKit", "kbarbiter_in_inputui", SRModuleKeyboard, false },
  { "TextInputUI", "inputui_candidate_generation_flow", SRModuleKeyboard, false },
  // Without it _SetUIAnimationDragCoefficient does nothing (settings.m).
  { "UIKit", "UIPreferences", SRModuleSettings, true },
};
static bool sr_feature_enabled(const char *domain, const char *feature) {
  for (size_t i = 0; i < sizeof kFeatures / sizeof *kFeatures; i++) {
    if (!strcmp(domain, kFeatures[i].domain) && !strcmp(feature, kFeatures[i].feature) && SRModuleOn(kFeatures[i].module)) {
      return kFeatures[i].enabled;
    }
  }
  return _os_feature_enabled_impl(domain, feature);
}
__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *n, *o;
} feature_interposers[] = {
  { (const void *)sr_feature_enabled, (const void *)_os_feature_enabled_impl },
};
