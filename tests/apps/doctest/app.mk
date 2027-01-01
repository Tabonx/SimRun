DocTest_DIR := tests/apps/doctest
DocTest_SRC := $(DocTest_DIR)/DocTest.swift
DocTest_CC  := $(call IOS_SWIFT,18.0)
$(eval $(call test_app,DocTest))
