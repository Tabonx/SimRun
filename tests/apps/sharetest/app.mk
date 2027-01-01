# The share sheet of ShareLink and UIActivityViewController
ShareTest_DIR := tests/apps/sharetest
ShareTest_SRC := $(ShareTest_DIR)/ShareTest.swift
ShareTest_CC  := $(call IOS_SWIFT,17.0)
$(eval $(call test_app,ShareTest))
