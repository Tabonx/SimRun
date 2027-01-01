# What the system shows around an app (docs/springboard.md), and a Live Activity in its widget extension
Around_DIR   := tests/apps/around
Around_SRC   := $(wildcard $(Around_DIR)/*.swift)
Around_CC    := $(call IOS_SWIFT,18.0)
Around_DEPS  := $(Around_DIR)/Entitlements.plist
Around_FLAGS := -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __entitlements -Xlinker $(Around_DEPS)
Around_RESOURCES := $(BUILD)/around/Assets.car
$(Around_RESOURCES): $(wildcard $(Around_DIR)/*.icon/* $(Around_DIR)/*.icon/Assets/*) $(Around_DIR)/app.mk
	@mkdir -p $(@D)
	xcrun actool --output-format human-readable-text $(abspath $(Around_DIR))/Cake.icon $(abspath $(Around_DIR))/Night.icon --compile $(abspath $(@D)) \
	  --platform iphonesimulator --minimum-deployment-target 26.0 --app-icon Cake --alternate-app-icon Night --output-partial-info-plist $(abspath $(@D))/icon.plist
Around_PLUGINS := $(BUILD)/plugins/AroundWidgets.appex
Around_WIDGETS := $(Around_DIR)/Widgets/Widgets.swift $(Around_DIR)/Activity.swift
Around_INTENTS := $(BUILD)/intents/AroundWidgets/Metadata.appintents
$(Around_INTENTS): $(Around_WIDGETS) $(INTENT_PROTOCOLS) $(Around_DIR)/app.mk
	$(call extract_intents,AroundWidgets,$(Around_CC),$(Around_WIDGETS))
$(Around_PLUGINS): $(Around_WIDGETS) $(Around_DIR)/Widgets/Info.plist $(Around_INTENTS) $(Around_DEPS) $(Around_DIR)/app.mk
	@mkdir -p $@ && cp -R $(Around_INTENTS) $(Around_DIR)/Widgets/Info.plist $@/
	$(Around_CC) -application-extension -Xlinker -e -Xlinker _NSExtensionMain $(filter %.swift,$^) $(Around_FLAGS) -o $@/AroundWidgets
	@$(SIGN) $@
$(eval $(call test_app,Around))
