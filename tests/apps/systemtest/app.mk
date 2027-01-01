# What iOS does to an app (docs/system.md), as SwiftUI sees it
SystemTest_DIR     := tests/apps/systemtest
SystemTest_SRC     := $(wildcard $(SystemTest_DIR)/*.swift)
SystemTest_CC      := $(call IOS_SWIFT,17.0)
SystemTest_DEPS    := $(SystemTest_DIR)/Entitlements.plist
SystemTest_FLAGS   := -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __entitlements -Xlinker $(SystemTest_DEPS) \
  -Xlinker -no_exported_symbols
SystemTest_PLUGINS := $(BUILD)/plugins/SystemWidgets.appex
$(SystemTest_PLUGINS): $(wildcard $(SystemTest_DIR)/Widgets/*) $(SystemTest_DIR)/Shared.swift $(SystemTest_DEPS) $(SystemTest_DIR)/app.mk
	@mkdir -p $@ && cp $(SystemTest_DIR)/Widgets/Info.plist $(SystemTest_DIR)/Widgets/Intents.intentdefinition $@/
	$(SystemTest_CC) $(SystemTest_FLAGS) -application-extension -Xlinker -e -Xlinker _NSExtensionMain $(filter %.swift,$^) -o $@/SystemWidgets
	@$(SIGN) $@
SystemTest_RESOURCES := $(BUILD)/intents/SystemTest/Metadata.appintents
$(SystemTest_RESOURCES): $(SystemTest_SRC) $(INTENT_PROTOCOLS) $(SystemTest_DIR)/app.mk
	$(call extract_intents,SystemTest,$(SystemTest_CC),$(SystemTest_SRC))
$(eval $(call test_app,SystemTest))
