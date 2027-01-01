# A list that the app draws in a single view, with a scroll view over it only for VoiceOver, as Flutter does it
Drawn_DIR   := tests/apps/drawn
Drawn_SRC   := $(Drawn_DIR)/main.m
Drawn_CC    := $(SIMCC)
Drawn_FLAGS := -framework UIKit
$(eval $(call test_app,Drawn))
