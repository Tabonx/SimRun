Hello_DIR   := tests/apps/hello
Hello_SRC   := $(Hello_DIR)/main.m
Hello_CC    := $(SIMCC)
Hello_FLAGS := -framework UIKit
$(eval $(call test_app,Hello))
