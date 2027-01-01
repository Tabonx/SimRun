# The network as an app sees it, offline too
NetTest_DIR := tests/apps/nettest
NetTest_SRC := $(NetTest_DIR)/NetTest.swift
NetTest_CC  := $(call IOS_SWIFT,17.0)
$(eval $(call test_app,NetTest))
