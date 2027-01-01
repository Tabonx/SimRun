WebTest_DIR   := tests/apps/webtest
WebTest_SRC   := $(WebTest_DIR)/main.m
WebTest_CC    := $(SIMCC)
WebTest_FLAGS := -framework UIKit -framework WebKit -framework QuartzCore
$(eval $(call test_app,WebTest))
