# What tests/determinism drives; it needs an app group and keychain, so entitlements as BGDownload's.
RepeatTest_DIR   := tests/apps/repeattest
RepeatTest_SRC   := $(RepeatTest_DIR)/RepeatTest.swift
RepeatTest_CC    := $(call IOS_SWIFT,17.0)
RepeatTest_DEPS  := $(RepeatTest_DIR)/Entitlements.plist
RepeatTest_FLAGS := -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __entitlements -Xlinker $(RepeatTest_DEPS)
$(eval $(call test_app,RepeatTest))
