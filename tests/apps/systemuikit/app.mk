# What iOS does to an app (docs/system.md), as a UIKit scene delegate sees it
SystemUIKit_DIR   := tests/apps/systemuikit
SystemUIKit_SRC   := $(SystemUIKit_DIR)/main.m
SystemUIKit_CC    := $(SIMCC)
SystemUIKit_DEPS  := tests/apps/systemtest/Entitlements.plist
SystemUIKit_FLAGS := -framework UIKit -Wl,-sectcreate,__TEXT,__entitlements,$(SystemUIKit_DEPS)
$(eval $(call test_app,SystemUIKit))
