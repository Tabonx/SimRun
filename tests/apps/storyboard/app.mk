# An app without scenes, which UIKit starts only if it was linked with an SDK before 27
StoryboardTest_DIR       := tests/apps/storyboard
StoryboardTest_SRC       := $(StoryboardTest_DIR)/main.m
StoryboardTest_CC        := $(SIMCC)
StoryboardTest_FLAGS     := -framework UIKit -Wl,-platform_version,ios-simulator,17.0,18.0
StoryboardTest_RESOURCES := $(BUILD)/storyboard/Main.storyboardc
$(StoryboardTest_RESOURCES): $(StoryboardTest_DIR)/Main.storyboard $(StoryboardTest_DIR)/app.mk
	@mkdir -p $(@D)
	xcrun ibtool --compile $(abspath $@) --target-device iphone --target-device ipad --minimum-deployment-target 17.0 $(abspath $<)
$(eval $(call test_app,StoryboardTest))
