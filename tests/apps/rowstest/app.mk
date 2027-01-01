RowsTest_DIR := tests/apps/rowstest
RowsTest_SRC := $(RowsTest_DIR)/RowsTest.swift
RowsTest_CC  := $(call IOS_SWIFT,17.0)
$(eval $(call test_app,RowsTest))
