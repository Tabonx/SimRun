# A SwiftUI tour of what works under SkyRoom, with an Icon Composer icon compiled for it (Assets.car and the
# fallback PNGs) in build/showcase.
Showcase_DIR  := tests/apps/showcase
Showcase_OBJ  := $(BUILD)/showcase
Showcase_ICON := $(Showcase_DIR)/AppIcon.icon/icon.json $(wildcard $(Showcase_DIR)/AppIcon.icon/Assets/*)
$(Showcase_OBJ)/Showcase: $(wildcard $(Showcase_DIR)/*.swift) $(Showcase_DIR)/app.mk
	@mkdir -p $(@D)
	$(call IOS_SWIFT,26.0) -O $(filter %.swift,$^) -o $@
$(Showcase_OBJ)/icon/Assets.car: $(Showcase_ICON) $(Showcase_DIR)/app.mk
	@rm -rf $(@D) && mkdir -p $(@D)
	xcrun actool --output-format human-readable-text $(abspath $(Showcase_DIR)/AppIcon.icon) --compile $(abspath $(@D)) --platform iphonesimulator --minimum-deployment-target 26.0 \
	  --app-icon AppIcon --output-partial-info-plist $(abspath $(Showcase_OBJ))/icon.plist
$(APPS)/Showcase.app: $(Showcase_OBJ)/Showcase $(Showcase_OBJ)/icon/Assets.car $(Showcase_DIR)/Info.plist | $(APPS)
	@rm -rf $@ && mkdir -p $@
	@cp $(Showcase_DIR)/Info.plist $(Showcase_OBJ)/Showcase $@/ && cp $(Showcase_OBJ)/icon/* $@/
	@$(SIGN) $@
TEST_APPS += $(APPS)/Showcase.app
