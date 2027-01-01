SUI_DIR := tests/apps/swiftui
SUI_SRC := $(SUI_DIR)/SUI.swift
SUI_CC  := $(call IOS_SWIFT,17.0)
$(eval $(call test_app,SUI))
