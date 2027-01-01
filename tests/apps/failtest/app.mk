FailTest_DIR   := tests/apps/failtest
FailTest_SRC   := $(FailTest_DIR)/main.m
FailTest_CC    := $(SIMCC)
FailTest_FLAGS := -framework UIKit
$(eval $(call test_app,FailTest))
