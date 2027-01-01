HIDTest_DIR   := tests/apps/hidtest
HIDTest_SRC   := $(HIDTest_DIR)/main.m
HIDTest_CC    := $(SIMCC)
HIDTest_FLAGS := -framework UIKit
$(eval $(call test_app,HIDTest))
