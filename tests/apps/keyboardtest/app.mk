KeyboardTest_DIR   := tests/apps/keyboardtest
KeyboardTest_SRC   := $(KeyboardTest_DIR)/main.m
KeyboardTest_CC    := $(SIMCC)
KeyboardTest_FLAGS := -framework UIKit -framework CoreGraphics
$(eval $(call test_app,KeyboardTest))
