# What an iPhone Duo tells an app: its screen, size classes, hinge and the regions that something covers
Fold_DIR := tests/apps/fold
Fold_SRC := $(Fold_DIR)/Fold.swift
Fold_CC  := $(call IOS_SWIFT,27.1)
Fold_FLAGS := -suppress-warnings   # UIScreen.main, which apps still use
$(eval $(call test_app,Fold))
