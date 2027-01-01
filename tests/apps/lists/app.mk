# Lists, tables, grids and texts that are longer than the screen, for what app.snapshot() says about the rest of them
Lists_DIR := tests/apps/lists
Lists_SRC := $(Lists_DIR)/Lists.swift
Lists_CC  := $(call IOS_SWIFT,17.0)
$(eval $(call test_app,Lists))
