Glass_DIR := tests/apps/glass
Glass_SRC := $(Glass_DIR)/Glass.swift
Glass_CC  := $(call IOS_SWIFT,26.0)
$(eval $(call test_app,Glass))
