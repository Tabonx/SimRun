# Alerts, dialogs, menus, sheets... on top of a page, for what app.snapshot() shows and where taps land
Overlays_DIR := tests/apps/overlays
Overlays_SRC := $(Overlays_DIR)/Overlays.swift
Overlays_CC  := $(call IOS_SWIFT,17.0)
$(eval $(call test_app,Overlays))
